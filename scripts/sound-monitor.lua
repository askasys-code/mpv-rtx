-- =========================================================================
-- MPV Studio Audio Player & Hi-Fi Telemetry Suite
-- Full-Window Dark Glass Audio Player (Auto-docked above custom-osc.lua)
-- Compact Floating HUD during Video Playback ('a' toggle)
-- Visualizer Engine: mfcc64/mpv-scripts/visualizer.lua style (showfreqs only)
--   * Single-init lavfi-complex per track -> ZERO audio stutter on a / c / f
--   * Unified single-graph af pipeline + 85ms skip-debounce on DSP changes
--   * Fast header-seeking SYLT parser (skips multi-MB APIC cover art)
--   * Keeps keepaspect=true + video-aspect-override so video-margin-ratio-*
--     locks the spectrum visualizer inside its card even without cover art
-- =========================================================================

local mp = require("mp")
local utils = require("mp.utils")
local mpopts = require("mp.options")
local assdraw = require("mp.assdraw")

-- Shared modules: <config>/script-modules/ (resolved from this script's folder, works in portable_config)
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util = require("suite-util")

-- Visualizer configuration (overridable via script-opts/sound_monitor.conf)
local vis_opts = {
    mode        = "novideo", -- "off" | "noalbumart" | "novideo" | "force"
    enabled     = true,      -- true = showfreqs active, false = off ('c' toggles)
    quality     = "medium",  -- "verylow" | "low" | "medium" | "high" | "veryhigh"
    forcewindow = true,      -- true: always run visualizer regardless of force-window
}
mpopts.read_options(vis_opts, "sound_monitor")

local cfg = theme.derive({
    poll_interval_video   = 0.50,  -- Refresh when compact HUD is open over video
    poll_interval_player  = 0.50,  -- Timeline / bitrate / cache refresh in Audio Player
    poll_interval_lyrics  = 0.05,  -- 20 FPS smooth sweep when synced lyrics play
})

-- Convert ASS &HBBGGRR& hex (from dark-glass.lua) to FFmpeg 0xRRGGBB hex
local function ass_to_ffmpeg_rgb(bbggrr)
    if type(bbggrr) ~= "string" or #bbggrr < 6 then return "0x76E600" end
    return "0x" .. bbggrr:sub(5, 6) .. bbggrr:sub(3, 4) .. bbggrr:sub(1, 2)
end

local VIS_BAR_COLOR  = ass_to_ffmpeg_rgb(cfg.color_green) -- Matches Dark Glass Green 1:1
local VIS_CARD_BG    = "0x0F0F0F"                         -- Matches #121212 @ &H48& over #080808
local VIS_OUTER_BG   = "0x080808"                         -- Matches #0A0A0A @ &H35& over #000000

local overlay = mp.create_osd_overlay("ass-events")
overlay.z = -10 -- Always render behind custom-notify toasts and popups (z=0)
local toast = util.toast

local hud_enabled = false
local audio_player_mode = false
local user_hud_dismissed = false
local lyrics_visible = true
local is_internal_af = false
local is_internal_vf = false
local is_internal_video_reset = false
local redraw_timer = nil
local af_apply_timer = nil
local active_interval = nil
local last_margins = { l = 0, r = 0, t = 0, b = 0 }
local last_aspect_override = nil
local last_audio_player_prop = nil
local last_sound_mon_prop = nil
local saved_sub_vis = nil
local last_loaded_path = nil
local lavfi_owned = false
local lavfi_global_set = false
local audio_layout_owned = false
local last_vf_cmd = nil
local vo_spec = nil       -- Fixed canonical composite geometry (top slice)
local blur_spec = nil     -- Fixed blur canvas geometry (bottom slice)

local function set_audio_player_prop(active)
    local b = (active == true)
    if b ~= last_audio_player_prop then
        last_audio_player_prop = b
        mp.set_property_native("user-data/audio-player-active", b)
    end
end

local function set_sound_mon_prop(active)
    local b = (active == true)
    if b ~= last_sound_mon_prop then
        last_sound_mon_prop = b
        mp.set_property_native("user-data/sound-monitor-active", b)
    end
end

-- =========================================================================
-- Self-Contained Video Keybinding & Feature Lock (Audio Mode Only)
-- =========================================================================

local VIDEO_BLOCKED_KEYS = {
    "F1", "Alt+F1", "F2", "F3", "F4", "F5", "g",
    "F6", "F7", "F8", "F9", "F10", "F11", "F12", "h",
    "D", "Alt+d",
    "BS", "m", "TAB", "i", "I", "n",
    "Ctrl+WHEEL_UP", "Ctrl+WHEEL_DOWN", "Ctrl++", "Ctrl+=", "Ctrl+-",
    "MBTN_MID", "Ctrl+BS",
    "Alt+LEFT", "Alt+RIGHT", "Alt+UP", "Alt+DOWN",
    "r", "R", "Alt+v",
    ".", ",", "d", "v", "j", "J", "E", "s", "S",
    "Ctrl+d", "Ctrl+m", "Ctrl+M",
}

local video_keys_blocked = false
local vis_cycle_bound = false
local toggle_visualizer -- forward declaration
local sync_audio_vf     -- forward declaration
local reset_vo_margins  -- forward declaration

local function is_mouse_over_osc_bar()
    local d = mp.get_property_native("osd-dimensions")
    if not d or d.w == 0 or d.h == 0 then return false end
    local mx, my = mp.get_mouse_pos()
    local scale = math.max(1.0, d.h / 1080) * (cfg.ui_scale or 1.0)
    local margin_x = math.floor(24 * scale)
    local margin_bottom = math.floor(18 * scale)
    local bar_h = math.floor(74 * scale)
    local x1, x2 = margin_x, d.w - margin_x
    local y2 = d.h - margin_bottom
    local y1 = y2 - bar_h
    return (mx >= x1 and mx <= x2 and my >= y1 and my <= y2)
end

local function sync_vis_cycle_key(enable)
    if enable == vis_cycle_bound then return end
    vis_cycle_bound = enable
    if enable then
        mp.add_forced_key_binding("c", "audio_mode_toggle_vis", function()
            toggle_visualizer()
        end)
    else
        mp.remove_key_binding("audio_mode_toggle_vis")
    end
end

local function sync_video_keyblock(enable)
    if enable == video_keys_blocked then return end
    video_keys_blocked = enable

    for idx, key in ipairs(VIDEO_BLOCKED_KEYS) do
        local name = "audio_mode_block_" .. idx
        if enable then
            mp.add_forced_key_binding(key, name, function() end)
        else
            mp.remove_key_binding(name)
        end
    end

    if enable then
        mp.add_forced_key_binding("WHEEL_UP", "audio_mode_block_wup", function()
            if is_mouse_over_osc_bar() then
                mp.commandv("add", "volume", 2)
                if mp.get_property_bool("mute", false) then mp.set_property_bool("mute", false) end
            end
        end)
        mp.add_forced_key_binding("WHEEL_DOWN", "audio_mode_block_wdn", function()
            if is_mouse_over_osc_bar() then
                mp.commandv("add", "volume", -2)
                if mp.get_property_bool("mute", false) then mp.set_property_bool("mute", false) end
            end
        end)
    else
        mp.remove_key_binding("audio_mode_block_wup")
        mp.remove_key_binding("audio_mode_block_wdn")
    end
end

local function set_keepaspect_safe(val)
    if mp.get_property_bool("keepaspect", true) ~= val then
        mp.set_property_bool("keepaspect", val)
    end
end

local function set_aspect_override_safe(val)
    if val == nil then val = -1 end
    if last_aspect_override ~= nil and math.abs(last_aspect_override - val) < 1e-4 then
        return
    end
    last_aspect_override = val
    mp.set_property_number("video-aspect-override", val)
end

local function set_panscan_safe(val)
    if math.abs(mp.get_property_number("panscan", 0) - val) > 1e-4 then
        mp.set_property_number("panscan", val)
    end
end

local function has_foreign_vf()
    for _, f in ipairs(mp.get_property_native("vf") or {}) do
        if type(f) == "table" and f.label ~= "aud_crop" then
            return true
        end
    end
    return false
end

local function strip_foreign_vf()
    local cur = mp.get_property_native("vf")
    if type(cur) ~= "table" or #cur == 0 then return end
    local kept, changed = {}, false
    for _, f in ipairs(cur) do
        if type(f) == "table" and f.label == "aud_crop" then
            table.insert(kept, f)
        else
            changed = true
        end
    end
    if changed then
        is_internal_vf = true
        mp.set_property_native("vf", kept)
        is_internal_vf = false
    end
end

local function clear_audio_vf()
    if not last_vf_cmd and not util.vf_has("@aud_crop") then
        last_vf_cmd = nil
        return
    end
    last_vf_cmd = nil
    if util.vf_has("@aud_crop") then
        is_internal_vf = true
        mp.commandv("vf", "remove", "@aud_crop")
        is_internal_vf = false
    end
end

local function set_audio_vf(cmd)
    if not cmd or cmd == "" then
        clear_audio_vf()
        return
    end
    if cmd == last_vf_cmd and util.vf_has("@aud_crop") then return end
    last_vf_cmd = cmd
    is_internal_vf = true
    if util.vf_has("@aud_crop") then
        mp.commandv("vf", "remove", "@aud_crop")
    end
    mp.commandv("vf", "append", cmd)
    is_internal_vf = false
end

local function release_audio_layout()
    clear_audio_vf()
    if audio_layout_owned then
        audio_layout_owned = false
        set_aspect_override_safe(-1)
        set_keepaspect_safe(true)
        set_panscan_safe(0)
        reset_vo_margins()
        last_aspect_override = nil
    end
end

local function clear_global_lavfi()
    if lavfi_global_set then
        lavfi_global_set = false
        if (mp.get_property("lavfi-complex", "") or "") ~= "" then
            mp.set_property("lavfi-complex", "")
        end
    end
end

-- =========================================================================
-- Track Detection Helpers (Needed early by sanitize_video_state)
-- =========================================================================

local function resolve_tracks()
    local atrack = mp.get_property_native("current-tracks/audio")
    local vtrack = mp.get_property_native("current-tracks/video")

    if atrack == nil or vtrack == nil then
        local fallback_art = nil
        for _, track in ipairs(mp.get_property_native("track-list") or {}) do
            if track.type == "video" and vtrack == nil then
                if track.albumart ~= true then
                    vtrack = track
                elseif fallback_art == nil then
                    fallback_art = track
                end
            elseif track.type == "audio" and atrack == nil then
                atrack = track
            end
        end
        if vtrack == nil then
            vtrack = fallback_art
        end
    end

    return vtrack, atrack
end

local function is_pure_audio_track()
    local vtrack, atrack = resolve_tracks()
    local is_audio = (atrack ~= nil) and (vtrack == nil or vtrack.albumart == true)
    local has_art  = (vtrack ~= nil) and (vtrack.albumart == true)
    return is_audio, has_art
end

local function sanitize_video_state()
    if is_internal_video_reset or not is_pure_audio_track() then return end
    is_internal_video_reset = true

    if mp.get_property_native("user-data/video-monitor-active") then
        mp.commandv("script-message", "set-video-monitor", "no")
    end
    if mp.get_property_native("user-data/gpu-monitor-active") then
        mp.commandv("script-message", "set-gpu-monitor", "no")
    end
    if mp.get_property_native("user-data/disc-hud-active") then
        mp.commandv("script-message", "set-disc-hud", "no")
    end
    if util.vf_has("@downscale") then
        mp.commandv("script-message", "downscale-disable")
    end
    if util.has_vsr() then
        mp.commandv("script-message", "autovsr-disable")
    end
    if util.has_truehdr() then
        mp.commandv("script-message", "autohdr-disable")
    end

    local shaders = mp.get_property_native("glsl-shaders") or {}
    if #shaders > 0 then
        mp.set_property_native("glsl-shaders", {})
    end

    if has_foreign_vf() then
        strip_foreign_vf()
    end

    if mp.get_property("scale") == "nearest" then
        mp.set_property("scale", "spline36")
    end

    if mp.get_property_number("video-zoom", 0) ~= 0 then mp.set_property_number("video-zoom", 0) end
    if mp.get_property_number("video-pan-x", 0) ~= 0 then mp.set_property_number("video-pan-x", 0) end
    if mp.get_property_number("video-pan-y", 0) ~= 0 then mp.set_property_number("video-pan-y", 0) end
    if mp.get_property_number("video-align-x", 0) ~= 0 then mp.set_property_number("video-align-x", 0) end
    if mp.get_property_number("video-align-y", 0) ~= 0 then mp.set_property_number("video-align-y", 0) end
    if not user_hud_dismissed and audio_layout_owned then
        set_panscan_safe(0)
    end
    if mp.get_property_number("video-rotate", 0) ~= 0 then mp.set_property_number("video-rotate", 0) end
    if mp.get_property_bool("video-hflip", false) then mp.set_property_bool("video-hflip", false) end
    if mp.get_property_bool("deband", false) then mp.set_property_bool("deband", false) end

    is_internal_video_reset = false
end

-- =========================================================================
-- Curated Studio Headphone DSP Presets (Low-Latency & Single-Graph)
-- =========================================================================

local dsp_presets = {
    { id = "direct",           label = "Direct / Bypass (OFF)",          chain = "" },
    { id = "spatial_expander", label = "7.1 Spatial Audio Expander",     chain = "surround=chl_out=7.1:win_size=2048" },
    { id = "bs2b",             label = "Bauer BS2B Headphone Crossfeed", chain = "bs2b=profile=default" },
    { id = "stereowiden",      label = "Stereo Soundstage Expander",     chain = "stereowiden" },
    { id = "dynaudnorm",       label = "Dynamic Normalizer (Night Mode)", chain = "dynaudnorm=f=120:g=7" },
}

-- =========================================================================
-- Zero-Clipping Audiophile Bass Boost Presets
-- =========================================================================

local bass_presets = {
    { id = "off",    label = "Off (Direct)",            chain = "" },
    { id = "warmth", label = "Clean Warmth (+4 dB)",    chain = "bass=f=80:g=4:w=0.6,volume=-4dB" },
    { id = "punch",  label = "Deep Punch (+7 dB)",      chain = "bass=f=65:g=7:w=0.7,volume=-7dB" },
    { id = "sub",    label = "Sub-Bass Club (+10 dB)",  chain = "bass=f=50:g=10:w=0.8,volume=-10dB" },
}

-- =========================================================================
-- Channel Soloing Definitions
-- =========================================================================

local solo_modes = {
    { id = "all",      label = "All Channels (Full)",              active_spk = { FL = true, FR = true, C = true, LFE = true, SL = true, SR = true, BL = true, BR = true } },
    { id = "center",   label = "Solo Center (Voice / Dialogue)",   active_spk = { C = true } },
    { id = "front",    label = "Solo Front L/R (Stereo Music)",    active_spk = { FL = true, FR = true } },
    { id = "surround", label = "Solo Surrounds (Side + Rear FX)",  active_spk = { SL = true, SR = true, BL = true, BR = true } },
    { id = "rear",     label = "Solo Rear Back (BL / BR)",         active_spk = { BL = true, BR = true } },
    { id = "side",     label = "Solo Side Surrounds (SL / SR)",    active_spk = { SL = true, SR = true } },
    { id = "lfe",      label = "Solo Subwoofer (LFE / Bass)",      active_spk = { LFE = true } },
}

local current_dsp_idx  = 1
local current_solo_idx = 1
local current_bass_idx = 1

-- =========================================================================
-- Lyrics State
-- =========================================================================

local lyrics_state = {
    has_lyrics = false,
    synced     = false,
    enhanced   = false,
    source     = "",
    lines      = {},
}

local draw_hud         -- forward declaration
local reschedule_timer -- forward declaration
local request_redraw   -- forward declaration

-- =========================================================================
-- Helpers, UTF-8 Width & Telemetry Formatters
-- =========================================================================

local truncate_string = util.truncate_string
local format_time     = util.format_time.mmss
local format_bitrate  = util.format_bitrate

local function clamp01(v)
    if not v or v ~= v or v < 0.0 then return 0.0 end
    if v > 1.0 then return 1.0 end
    return v
end

local function even_floor(n)
    return math.max(2, math.floor(n / 2) * 2)
end

local function sanitize_ass_text(str)
    if not str then return "" end
    str = tostring(str)
    str = str:gsub("[\r\n]+", " ")
    str = str:gsub("{", "("):gsub("}", ")")
    str = str:gsub("\\", "/")
    return str:match("^%s*(.-)%s*$") or ""
end

local function glyph_width_factor(str, i, step)
    if step == 1 then
        local ch = str:sub(i, i)
        if ch == " " then return 0.28
        elseif ch:match("[iIl1%.,'!|:;%`]") then return 0.26
        elseif ch:match("[mwMW@#%%&]") then return 0.78
        elseif ch:match("[A-Z]") then return 0.60
        else return 0.48 end
    elseif step >= 3 then
        return 1.00
    else
        return 0.50
    end
end

local function utf8_step(str, i)
    local b = str:byte(i)
    if not b then return 1 end
    if b >= 240 then return 4
    elseif b >= 224 then return 3
    elseif b >= 192 then return 2 end
    return 1
end

local function estimate_text_width(str, fs)
    if not str or str == "" then return 0 end
    local w = 0.0
    local i = 1
    local len = #str
    while i <= len do
        local step = utf8_step(str, i)
        w = w + glyph_width_factor(str, i, step)
        i = i + step
    end
    return w * fs
end

local function fit_text_width(str, fs, max_px)
    if not str or str == "" then return "" end
    if estimate_text_width(str, fs) <= max_px then return str end

    local dots_w = 3 * 0.26 * fs
    local limit = math.max(0, max_px - dots_w)
    local w = 0.0
    local i = 1
    local last_end = 0
    local len = #str

    while i <= len do
        local step = utf8_step(str, i)
        local next_i = math.min(len + 1, i + step)
        local gw = glyph_width_factor(str, i, step) * fs
        if (w + gw) > limit then break end
        w = w + gw
        last_end = next_i - 1
        i = next_i
    end

    if last_end <= 0 then return "..." end
    return str:sub(1, last_end) .. "..."
end

-- =========================================================================
-- Viewport Geometry & Single-Init Master Filtergraph
-- =========================================================================

local function get_display_dims()
    local dw = mp.get_property_number("display-width", 0)
    local dh = mp.get_property_number("display-height", 0)
    if dw > 0 and dh > 0 then return dw, dh end
    local d = mp.get_property_native("osd-dimensions")
    if d and d.w and d.w > 0 and d.h and d.h > 0 then return d.w, d.h end
    return 1920, 1080
end

local function is_visualizer_video_active()
    if not (hud_enabled and audio_player_mode) then return false end
    if vis_opts.mode == "off" or not vis_opts.enabled then return false end
    local vtrack, atrack = resolve_tracks()
    if atrack == nil then return false end
    if vis_opts.mode == "noalbumart" and vtrack ~= nil then return false end
    return (vtrack == nil or vtrack.albumart == true or vis_opts.mode == "force")
end

local function get_quality_params()
    if vis_opts.quality == "verylow" then
        return 640, 24, "0.25"
    elseif vis_opts.quality == "low" then
        return 960, 30, "0.5"
    elseif vis_opts.quality == "medium" then
        return 1280, 30, "0.5"
    elseif vis_opts.quality == "high" then
        return 1600, 60, "0.5"
    elseif vis_opts.quality == "veryhigh" then
        return 1920, 60, "0.75"
    end
    return 1280, 30, "0.5"
end

local function get_canonical_vo_spec(has_lyrics)
    local max_w, fps, overlap = get_quality_params()
    local cw = even_floor(math.min(max_w, 1600))
    local ch = even_floor(cw * 440 / 1600)
    local aw = ch
    local ah = ch
    local vx = even_floor(cw * 494 / 1600)
    local vw = even_floor(cw - vx)
    local vy = even_floor(ch * 148 / 440)
    local vh = has_lyrics and even_floor(ch * 152 / 440) or even_floor(ch * 282 / 440)
    return {
        cw = cw, ch = ch,
        aw = aw, ah = ah,
        vx = vx, vy = vy, vw = vw, vh = vh,
        fps = fps, overlap = overlap,
    }
end

local function build_audio_master_graph(vtrack, has_lyrics, atrack)
    local has_video_track = (vtrack ~= nil)
    local max_w, fps, overlap = get_quality_params()
    local aid = tostring((atrack and atrack.id) or 1)

    if not has_video_track then
        local vw = even_floor(math.min(max_w, 1280))
        local vh = even_floor(vw * 240 / 1280)
        local graph =
            "[aid" .. aid .. "] asplit [ao]," ..
            "aformat=channel_layouts=mono," ..
            "showfreqs=" ..
            "s=" .. vw .. "x" .. vh .. ":" ..
            "r=" .. fps .. ":" ..
            "mode=bar:" ..
            "ascale=cbrt:" ..
            "fscale=log:" ..
            "win_size=2048:" ..
            "win_func=hanning:" ..
            "overlap=" .. overlap .. ":" ..
            "averaging=3:" ..
            "colors=" .. VIS_BAR_COLOR .. "," ..
            "format=rgba," ..
            "split [sbg][sfg];" ..
            "[sbg] drawbox=x=0:y=0:w=iw:h=ih:color=" .. VIS_CARD_BG .. "@1.0:t=fill [sbg_f];" ..
            "[sbg_f][sfg] overlay=x=0:y=0:format=rgb,setsar=1,format=rgb0 [vo]"
        return graph, nil, nil
    end

    -- File WITH embedded album artwork [vid1]:
    -- Stack [top_hud] (artwork + spectrum) and [bot_blur] (ambient blurred fullscreen artwork)
    -- ONCE per track; switching between HUD / Art-Only ('c') / Fullscreen Blur ('a') only updates @aud_crop.
    local sp = get_canonical_vo_spec(has_lyrics)
    local mw, mh = get_display_dims()
    local bw = sp.cw
    local bh = even_floor(math.max(240, bw * mh / math.max(1, mw)))
    local qw = even_floor(math.max(48, bw / 8))
    local qh = even_floor(math.max(36, bh / 8))

    local graph =
        "[aid" .. aid .. "] asplit [ao]," ..
        "aformat=channel_layouts=mono," ..
        "showfreqs=" ..
        "s=" .. sp.vw .. "x" .. sp.vh .. ":" ..
        "r=" .. sp.fps .. ":" ..
        "mode=bar:" ..
        "ascale=cbrt:" ..
        "fscale=log:" ..
        "win_size=2048:" ..
        "win_func=hanning:" ..
        "overlap=" .. sp.overlap .. ":" ..
        "averaging=3:" ..
        "colors=" .. VIS_BAR_COLOR .. "," ..
        "format=rgba," ..
        "split [sbg][sfg];" ..
        "[sbg] drawbox=x=0:y=0:w=iw:h=ih:color=" .. VIS_CARD_BG .. "@1.0:t=fill [sbg_f];" ..
        "[sbg_f][sfg] overlay=x=0:y=0:format=rgb," ..
        "pad=w=" .. sp.cw .. ":h=" .. sp.ch .. ":x=" .. sp.vx .. ":y=" .. sp.vy .. ":color=" .. VIS_OUTER_BG .. " [hud_bg];" ..
        "[vid1] setsar=1,format=rgba,split=2 [art_hud_in][art_blur_in];" ..
        "[art_hud_in] scale=w=" .. sp.aw .. ":h=" .. sp.ah .. ":force_original_aspect_ratio=decrease," ..
        "pad=w=" .. sp.aw .. ":h=" .. sp.ah .. ":x=(ow-iw)/2:y=(oh-ih)/2:color=" .. VIS_OUTER_BG .. " [art_hud];" ..
        "[hud_bg][art_hud] overlay=x=0:y=0:format=rgb:eof_action=repeat,format=rgb0 [top_hud];" ..
        "[art_blur_in] split=2 [bg_src][fg_src];" ..
        "[bg_src] scale=w=" .. bw .. ":h=" .. bh .. ":force_original_aspect_ratio=increase," ..
        "crop=w=" .. bw .. ":h=" .. bh .. "," ..
        "scale=w=" .. qw .. ":h=" .. qh .. ":flags=bilinear," ..
        "gblur=sigma=10," ..
        "scale=w=" .. bw .. ":h=" .. bh .. ":flags=bilinear," ..
        "colorchannelmixer=rr=0.72:gg=0.72:bb=0.72 [blur_bg];" ..
        "[fg_src] scale=w=" .. bw .. ":h=" .. bh .. ":force_original_aspect_ratio=decrease:flags=lanczos [blur_fg];" ..
        "[blur_bg][blur_fg] overlay=x=(W-w)/2:y=(H-h)/2:format=rgb:eof_action=repeat,format=rgb0 [bot_blur];" ..
        "[top_hud][bot_blur] vstack=inputs=2:shortest=0 [vo]"

    return graph, sp, { w = bw, h = bh }
end

local function init_lavfi_master(is_preload)
    if lavfi_owned then
        return
    end
    if (mp.get_property("options/lavfi-complex", "") or "") ~= "" then
        return
    end
    if not vis_opts.forcewindow and mp.get_property("force-window") == "no" then
        return
    end

    local count = mp.get_property_number("track-list/count", -1)
    if count <= 0 then return end

    local vtrack, atrack = resolve_tracks()
    if atrack == nil or vis_opts.mode == "off" then return end
    if vis_opts.mode == "noalbumart" and vtrack ~= nil then return end
    if vis_opts.mode == "novideo" and vtrack ~= nil and not vtrack.albumart then return end

    local show_lyr = lyrics_state.has_lyrics and lyrics_visible
    local lavfi, sp, bspec = build_audio_master_graph(vtrack, show_lyr, atrack)
    vo_spec = sp
    blur_spec = bspec

    if lavfi ~= "" then
        lavfi_owned = true
        if is_preload then
            mp.set_property("file-local-options/lavfi-complex", lavfi)
        else
            lavfi_global_set = true
            mp.set_property("lavfi-complex", lavfi)
        end
    end
end

local function update_blur_panscan()
    if not (user_hud_dismissed and not hud_enabled) then return end
    local is_audio, has_art = is_pure_audio_track()
    if not (is_audio and has_art and blur_spec) then
        if audio_layout_owned then set_panscan_safe(0) end
        return
    end
    local d = mp.get_property_native("osd-dimensions")
    if not d or d.w <= 0 or d.h <= 0 then
        audio_layout_owned = true
        set_panscan_safe(1.0)
        return
    end
    audio_layout_owned = true
    local win_ar = d.w / d.h
    local blur_ar = blur_spec.w / blur_spec.h
    set_panscan_safe((win_ar <= blur_ar + 0.01) and 1.0 or 0.0)
end

-- Instantaneous zero-stutter view switching via video-only @aud_crop filter
sync_audio_vf = function()
    local is_audio, has_art = is_pure_audio_track()
    if not is_audio then
        release_audio_layout()
        return
    end

    if not lavfi_owned and not user_hud_dismissed and vis_opts.enabled then
        init_lavfi_master(false)
    end

    if not lavfi_owned then
        return
    end

    audio_layout_owned = true

    if has_art and vo_spec and blur_spec then
        set_aspect_override_safe(-1)
        if user_hud_dismissed or not hud_enabled then
            -- Mode 'a': Blurred Ambient Artwork filling viewport (bottom slice)
            set_audio_vf(string.format("@aud_crop:lavfi=[crop=w=%d:h=%d:x=0:y=%d]", blur_spec.w, blur_spec.h, vo_spec.ch))
            set_keepaspect_safe(true)
            update_blur_panscan()
        elseif vis_opts.enabled then
            -- Mode HUD + Visualizer + Artwork (top slice)
            set_audio_vf(string.format("@aud_crop:lavfi=[crop=w=%d:h=%d:x=0:y=0]", vo_spec.cw, vo_spec.ch))
            set_keepaspect_safe(true)
            set_panscan_safe(0)
        else
            -- Mode HUD + Artwork only ('c' off): left artwork square only
            set_audio_vf(string.format("@aud_crop:lavfi=[crop=w=%d:h=%d:x=0:y=0]", vo_spec.aw, vo_spec.ah))
            set_keepaspect_safe(true)
            set_panscan_safe(0)
        end
    else
        -- Audio track without embedded artwork:
        -- Keep keepaspect=true so video-margin-ratio-* stays active in mpv!
        if hud_enabled and not user_hud_dismissed and vis_opts.enabled then
            clear_audio_vf()
            set_keepaspect_safe(true)
            set_panscan_safe(0)
        else
            set_aspect_override_safe(-1)
            set_audio_vf("@aud_crop:lavfi=[drawbox=x=0:y=0:w=iw:h=ih:color=black@1.0:t=fill]")
            set_keepaspect_safe(true)
            set_panscan_safe(0)
        end
    end
end

local function format_channels_clean(ch)
    if not ch or ch == "" then return "" end
    ch = tostring(ch):lower()
    if ch:find("7.1") then return "7.1" end
    if ch:find("5.1") then return "5.1" end
    if ch == "stereo" or ch == "2" or ch == "2ch" then return "2.0" end
    if ch == "mono" or ch == "1" or ch == "1ch" then return "1.0" end
    if ch == "quad" or ch == "4" then return "4.0" end
    local num = ch:match("(%d+%.?%d*)")
    return num or ch
end

local function get_native_layout()
    local ch = mp.get_property("audio-params/channels") or ""
    local clean = format_channels_clean(ch)
    return clean ~= "" and clean or "2.0"
end

local function format_sample_rate_full(sr)
    if not sr or sr <= 0 then return "N/A" end
    local formatted = tostring(math.floor(sr))
    while true do
        local k
        formatted, k = formatted:gsub("^(-?%d+)(%d%d%d)", "%1.%2")
        if k == 0 then break end
    end
    return formatted .. " Hz"
end

local function get_meta_tag(keys)
    local meta = mp.get_property_native("metadata")
    if not meta then return "" end
    for _, key in ipairs(keys) do
        local val = meta[key] or meta[key:lower()] or meta[key:upper()]
        if val and val ~= "" then return tostring(val) end
    end
    return ""
end

local function format_clean_audio_codec(c)
    if not c or c == "" or c == "NONE" then return "NONE" end
    local lower = c:lower()
    if lower:find("opus") then return "OPUS"
    elseif lower:find("flac") then return "FLAC"
    elseif lower:find("mp3") then return "MP3"
    elseif lower:find("aac") then return "AAC"
    elseif lower:find("truehd") then return "TrueHD"
    elseif lower:find("dts-hd") then return "DTS-HD"
    elseif lower:find("dts") then return "DTS"
    elseif lower:find("eac3") then return "E-AC3"
    elseif lower:find("ac3") then return "AC3"
    elseif lower:find("vorbis") then return "Vorbis"
    elseif lower:find("alac") then return "ALAC"
    elseif lower:find("dsd") then return "DSD"
    elseif lower:find("ape") then return "APE"
    elseif lower:find("wavpack") or lower:find("wv") then return "WavPack"
    elseif lower:find("pcm") then return "PCM" end
    return c:upper()
end

local function get_bit_depth(fmt)
    if not fmt or fmt == "" then return "N/A" end
    if fmt:find("s16") or fmt:find("u16") then return "16-bit" end
    if fmt:find("s24") or fmt:find("u24") then return "24-bit" end
    if fmt:find("s32") or fmt:find("u32") then return "32-bit" end
    if fmt:find("float") or fmt:find("f32") or fmt:find("flt") then return "32-bit Float" end
    return fmt:upper()
end

local function get_audio_track_layout_string(has_audio)
    if not has_audio then return "None", cfg.color_gray end

    local atrack = mp.get_property_native("current-tracks/audio")
    local raw_codec = atrack and (atrack.codec or mp.get_property("audio-codec-name") or "") or ""
    local clean_c = format_clean_audio_codec(raw_codec)

    if current_solo_idx > 1 then
        return string.format("%s (%s)", clean_c, solo_modes[current_solo_idx].label), cfg.color_yellow
    end

    local layout = get_native_layout()
    local out_ch = mp.get_property("audio-out-params/channels") or ""
    local out_clean = format_channels_clean(out_ch)

    if out_clean ~= "" and out_clean ~= layout then
        return string.format("%s (%s -> %s)", clean_c, layout, out_clean), cfg.color_green
    else
        return string.format("%s (%s)", clean_c, layout), cfg.color_yellow
    end
end

-- =========================================================================
-- Audio Filter Pipeline (Single Unified lavfi Graph + Debounced Switching)
-- =========================================================================

local function get_adaptive_solo_chain(mode_id, layout)
    if mode_id == "all" then return "" end

    if layout == "7.1" or current_dsp_idx == 2 then
        if mode_id == "center"   then return "pan=7.1|c2=c2" end
        if mode_id == "front"    then return "pan=7.1|c0=c0|c1=c1" end
        if mode_id == "surround" then return "pan=7.1|c4=c4|c5=c5|c6=c6|c7=c7" end
        if mode_id == "rear"     then return "pan=7.1|c4=c4|c5=c5" end
        if mode_id == "side"     then return "pan=7.1|c6=c6|c7=c7" end
        if mode_id == "lfe"      then return "pan=7.1|c3=c3" end
    elseif layout == "5.1" then
        if mode_id == "center"   then return "pan=5.1|c2=c2" end
        if mode_id == "front"    then return "pan=5.1|c0=c0|c1=c1" end
        if mode_id == "surround" then return "pan=5.1|c4=c4|c5=c5" end
        if mode_id == "rear"     then return "pan=5.1|c4=c4|c5=c5" end
        if mode_id == "side"     then return "pan=5.1|c4=c4|c5=c5" end
        if mode_id == "lfe"      then return "pan=5.1|c3=c3" end
    else
        if mode_id == "center"   then return "pan=stereo|c0=0.5*c0+0.5*c1|c1=0.5*c0+0.5*c1" end
        if mode_id == "front"    then return "pan=stereo|c0=c0|c1=c1" end
        if mode_id == "surround" then return "pan=stereo|c0=0.5*c0-0.5*c1|c1=0.5*c1-0.5*c0" end
        if mode_id == "rear"     then return "pan=stereo|c0=0.5*c0-0.5*c1|c1=0.5*c1-0.5*c0" end
        if mode_id == "side"     then return "pan=stereo|c0=0.5*c0-0.5*c1|c1=0.5*c1-0.5*c0" end
        if mode_id == "lfe"      then return "lowpass=f=120" end
    end
    return ""
end

local function cancel_af_timer()
    if af_apply_timer then
        af_apply_timer:kill()
        af_apply_timer = nil
    end
end

local function apply_audio_filters_now()
    cancel_af_timer()
    local parts = {}
    local layout = get_native_layout()

    local dsp = dsp_presets[current_dsp_idx]
    if dsp and dsp.chain ~= "" then
        table.insert(parts, dsp.chain)
    end

    if current_solo_idx > 1 then
        local solo = solo_modes[current_solo_idx]
        local solo_chain = get_adaptive_solo_chain(solo.id, layout)
        if solo_chain ~= "" then
            table.insert(parts, solo_chain)
        end
    end

    if current_bass_idx > 1 then
        local bass = bass_presets[current_bass_idx]
        if bass and bass.chain ~= "" then
            table.insert(parts, bass.chain)
        end
    end

    local af_cmd = (#parts > 0) and ("lavfi=[" .. table.concat(parts, ",") .. "]") or ""
    if (mp.get_property("af") or "") ~= af_cmd then
        is_internal_af = true
        mp.set_property("af", af_cmd)
        is_internal_af = false
    end

    if request_redraw then request_redraw() end
end

-- Debounced 85ms apply: skipping through DSP presets skips initializing intermediate heavy graphs
local function schedule_audio_filters()
    cancel_af_timer()
    if request_redraw then request_redraw() end
    af_apply_timer = mp.add_timeout(0.085, function()
        af_apply_timer = nil
        apply_audio_filters_now()
    end)
end

local function set_channel_solo(mode_id)
    if current_solo_idx > 1 and solo_modes[current_solo_idx].id == mode_id then
        current_solo_idx = 1
        schedule_audio_filters()
        toast("AUDIO CHANNEL", "All Channels (Full)", "green", 2)
        return
    end
    for idx, mode in ipairs(solo_modes) do
        if mode.id == mode_id then
            current_solo_idx = idx
            schedule_audio_filters()
            toast("AUDIO CHANNEL", mode.label, "yellow", 2)
            return
        end
    end
end

local function cycle_channel_solo()
    current_solo_idx = (current_solo_idx % #solo_modes) + 1
    schedule_audio_filters()
    local mode = solo_modes[current_solo_idx]
    toast("AUDIO CHANNEL", mode.label, (current_solo_idx > 1) and "yellow" or "green", 2)
end

local function cycle_bass_boost()
    current_bass_idx = (current_bass_idx % #bass_presets) + 1
    schedule_audio_filters()
    local b = bass_presets[current_bass_idx]
    toast("BASS BOOST", b.label, (current_bass_idx > 1) and "cyan" or "yellow", 2)
end

local function cycle_audio_dsp()
    current_dsp_idx = (current_dsp_idx % #dsp_presets) + 1
    schedule_audio_filters()
    local selected = dsp_presets[current_dsp_idx]
    toast("AUDIO DSP", selected.label, (current_dsp_idx > 1) and "cyan" or "yellow", 2)
end

local function reset_audio_dsp()
    current_dsp_idx  = 1
    current_solo_idx = 1
    current_bass_idx = 1
    apply_audio_filters_now()
    toast("AUDIO DSP", "Direct / Bit-Perfect (OFF)", "yellow", 2)
end

toggle_visualizer = function()
    vis_opts.enabled = not vis_opts.enabled
    sync_audio_vf()
    toast("VISUALIZER", vis_opts.enabled and "Spectrum Analyzer ON (Press [C] to Disable)" or "OFF (Press [C] to Enable)", vis_opts.enabled and "green" or "yellow", 2.0)
    if draw_hud then draw_hud() end
end

-- =========================================================================
-- Lyrics Parsers (Metadata LRC / eLRC, Header-Seeking ID3v2 SYLT, Sidecar .lrc)
-- =========================================================================

local function parse_lrc_timestamp(ts)
    if not ts then return nil end
    local h, m, s, frac = ts:match("^(%d+):(%d+):(%d+)[%.:](%d+)$")
    if h then
        local f = tonumber(frac) or 0
        local div = (#frac >= 3) and 1000.0 or ((#frac == 2) and 100.0 or 10.0)
        return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s) + (f / div)
    end
    m, s, frac = ts:match("^(%d+):(%d+)[%.:](%d+)$")
    if m then
        local f = tonumber(frac) or 0
        local div = (#frac >= 3) and 1000.0 or ((#frac == 2) and 100.0 or 10.0)
        return tonumber(m) * 60 + tonumber(s) + (f / div)
    end
    m, s = ts:match("^(%d+):(%d+)$")
    if m then
        return tonumber(m) * 60 + tonumber(s)
    end
    return nil
end

local function parse_enhanced_words(raw_line, line_start_time)
    if not raw_line:find("<%d+:%d+") then return nil, raw_line end

    local words = {}
    local pos = 1
    local n = #raw_line
    local clean_parts = {}
    local cur_time = line_start_time

    while pos <= n do
        local ts_s, ts_e, ts_inner = raw_line:find("<([^>]+)>", pos)
        if not ts_s then
            local tail = raw_line:sub(pos)
            if tail ~= "" then
                table.insert(words, { time = cur_time, text = tail })
                table.insert(clean_parts, tail)
            end
            break
        end
        if ts_s > pos then
            local pre = raw_line:sub(pos, ts_s - 1)
            table.insert(words, { time = cur_time, text = pre })
            table.insert(clean_parts, pre)
        end
        local parsed = parse_lrc_timestamp(ts_inner)
        if parsed then
            cur_time = parsed
        else
            local lit = raw_line:sub(ts_s, ts_e)
            table.insert(words, { time = cur_time, text = lit })
            table.insert(clean_parts, lit)
        end
        pos = ts_e + 1
    end

    if #words >= 2 then
        return words, table.concat(clean_parts)
    end
    return nil, raw_line
end

local function parse_lyrics_text(raw_text, source_tag)
    if not raw_text or raw_text == "" then return nil end
    local text = raw_text:gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n")

    local offset_sec = 0.0
    local timed = {}
    local plain = {}
    local has_enhanced = false

    for line in text:gmatch("[^\n]+") do
        local trimmed = line:match("^%s*(.-)%s*$") or ""
        if trimmed ~= "" then
            local off_ms = trimmed:match("^%[[Oo][Ff][Ff][Ss][Ee][Tt]%s*:%s*([+-]?%d+)%]")
            if off_ms then
                offset_sec = (tonumber(off_ms) or 0) / 1000.0
            else
                local times = {}
                local rest = trimmed
                while true do
                    local inner, after = rest:match("^%[([^%]]+)%]%s*(.*)$")
                    if not inner then break end
                    local t = parse_lrc_timestamp(inner)
                    if t then
                        table.insert(times, t)
                        rest = after
                    else
                        if inner:match("^[%a][%a%s_-]*:") and after == "" then
                            rest = ""
                            times = {}
                        end
                        break
                    end
                end

                if #times > 0 then
                    local words, joined = parse_enhanced_words(rest, times[1])
                    local clean = sanitize_ass_text(joined)
                    if words then
                        has_enhanced = true
                        for _, w in ipairs(words) do
                            w.text = w.text:gsub("{", "("):gsub("}", ")"):gsub("\\", "/")
                            w.time = math.max(0.0, w.time - offset_sec)
                        end
                    end
                    for _, t in ipairs(times) do
                        table.insert(timed, {
                            time  = math.max(0.0, t - offset_sec),
                            text  = (clean ~= "") and clean or "♪",
                            words = words,
                        })
                    end
                else
                    if not trimmed:match("^%[[%a][%a%s_-]*:[^%]]*%]$") then
                        local clean = sanitize_ass_text(trimmed)
                        if clean ~= "" then
                            table.insert(plain, { text = clean })
                        end
                    end
                end
            end
        end
    end

    if #timed >= 2 then
        table.sort(timed, function(a, b) return a.time < b.time end)
        return {
            has_lyrics = true,
            synced     = true,
            enhanced   = has_enhanced,
            source     = source_tag,
            lines      = timed,
        }
    elseif #plain > 0 then
        return {
            has_lyrics = true,
            synced     = false,
            enhanced   = false,
            source     = source_tag,
            lines      = plain,
        }
    end
    return nil
end

local function utf8_from_codepoint(cp)
    if cp <= 0x7F then
        return string.char(cp)
    elseif cp <= 0x7FF then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    elseif cp <= 0xFFFF then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + (math.floor(cp / 64) % 64), 0x80 + (cp % 64))
    end
    return ""
end

local function decode_id3_string(raw, enc)
    if not raw or raw == "" then return "" end
    if enc == 3 then
        return raw
    elseif enc == 0 then
        local out = {}
        for i = 1, #raw do
            out[i] = utf8_from_codepoint(raw:byte(i))
        end
        return table.concat(out)
    elseif enc == 1 or enc == 2 then
        local le = false
        local start_i = 1
        if enc == 1 and #raw >= 2 then
            local b1, b2 = raw:byte(1, 2)
            if b1 == 0xFF and b2 == 0xFE then le = true; start_i = 3
            elseif b1 == 0xFE and b2 == 0xFF then le = false; start_i = 3 end
        end
        local out = {}
        for i = start_i, #raw - 1, 2 do
            local b1, b2 = raw:byte(i, i + 1)
            local cp = le and (b1 + b2 * 256) or (b1 * 256 + b2)
            if cp > 0 then table.insert(out, utf8_from_codepoint(cp)) end
        end
        return table.concat(out)
    end
    return raw
end

-- Fast header-seeking ID3v2 SYLT parser (seeks past APIC cover art instead of reading MBs)
local function extract_mp3_sylt(path)
    if not path or path == "" or path:find("^%a+://") then return nil end
    if not path:lower():match("%.mp3$") then return nil end

    local f = io.open(path, "rb")
    if not f then return nil end
    local hdr10 = f:read(10)
    if not hdr10 or #hdr10 < 10 or hdr10:sub(1, 3) ~= "ID3" then
        f:close()
        return nil
    end

    local ver = hdr10:byte(4)
    if ver ~= 3 and ver ~= 4 then
        f:close()
        return nil
    end
    local flags = hdr10:byte(6)
    local b1, b2, b3, b4 = hdr10:byte(7, 10)
    local tag_size = (b1 % 128) * 2097152 + (b2 % 128) * 16384 + (b3 % 128) * 128 + (b4 % 128)
    local tag_end = 10 + tag_size

    if math.floor(flags / 64) % 2 == 1 then
        local ext4 = f:read(4)
        if not ext4 or #ext4 < 4 then f:close(); return nil end
        local eb1, eb2, eb3, eb4 = ext4:byte(1, 4)
        local ext_sz = (ver == 4)
            and ((eb1 % 128) * 2097152 + (eb2 % 128) * 16384 + (eb3 % 128) * 128 + (eb4 % 128))
            or  (eb1 * 16777216 + eb2 * 65536 + eb3 * 256 + eb4)
        local skip = (ver == 4) and math.max(0, ext_sz - 4) or ext_sz
        if skip > 0 then f:seek("cur", skip) end
    end

    local result = nil
    while true do
        local cur = f:seek()
        if not cur or cur + 10 > tag_end then break end
        local fhdr = f:read(10)
        if not fhdr or #fhdr < 10 then break end
        local fid = fhdr:sub(1, 4)
        if fid:byte(1) == 0 then break end

        local s1, s2, s3, s4 = fhdr:byte(5, 8)
        local fsize = (ver == 4)
            and ((s1 % 128) * 2097152 + (s2 % 128) * 16384 + (s3 % 128) * 128 + (s4 % 128))
            or  (s1 * 16777216 + s2 * 65536 + s3 * 256 + s4)
        if fsize <= 0 or cur + 10 + fsize > tag_end then break end

        if fid == "SYLT" and fsize > 8 and fsize <= 524288 then
            local fdata = f:read(fsize)
            if not fdata or #fdata < fsize then break end
            local enc = fdata:byte(1)
            local ts_fmt = fdata:byte(5)
            if ts_fmt == 2 then
                local p = 7
                if enc == 1 or enc == 2 then
                    while p + 1 <= #fdata do
                        if fdata:byte(p) == 0 and fdata:byte(p + 1) == 0 then p = p + 2; break end
                        p = p + 2
                    end
                else
                    while p <= #fdata do
                        if fdata:byte(p) == 0 then p = p + 1; break end
                        p = p + 1
                    end
                end

                local timed = {}
                while p + 4 <= #fdata do
                    local t_start = p
                    local t_end = nil
                    if enc == 1 or enc == 2 then
                        while p + 1 <= #fdata - 4 do
                            if fdata:byte(p) == 0 and fdata:byte(p + 1) == 0 then
                                t_end = p - 1
                                p = p + 2
                                break
                            end
                            p = p + 2
                        end
                    else
                        while p <= #fdata - 4 do
                            if fdata:byte(p) == 0 then
                                t_end = p - 1
                                p = p + 1
                                break
                            end
                            p = p + 1
                        end
                    end
                    if not t_end or p + 3 > #fdata then break end
                    local ts1, ts2, ts3, ts4 = fdata:byte(p, p + 3)
                    local ms = ts1 * 16777216 + ts2 * 65536 + ts3 * 256 + ts4
                    p = p + 4

                    local txt = decode_id3_string(fdata:sub(t_start, t_end), enc)
                    local clean = sanitize_ass_text(txt)
                    if clean ~= "" then
                        table.insert(timed, { time = ms / 1000.0, text = clean })
                    end
                end

                if #timed >= 2 then
                    table.sort(timed, function(a, b) return a.time < b.time end)
                    result = {
                        has_lyrics = true,
                        synced     = true,
                        enhanced   = false,
                        source     = "SYLT",
                        lines      = timed,
                    }
                    break
                end
            end
        else
            -- Skip APIC / other frames without reading megabytes into Lua
            f:seek("cur", fsize)
        end
    end

    f:close()
    return result
end

local function load_lyrics_for_file()
    lyrics_state = { has_lyrics = false, synced = false, enhanced = false, source = "", lines = {} }

    local meta = mp.get_property_native("metadata")
    local best_plain = nil

    if type(meta) == "table" then
        local synced_candidates = {}
        local other_candidates  = {}

        for k, v in pairs(meta) do
            if type(k) == "string" and type(v) == "string" and v:match("%S") then
                local kl = k:lower()
                if kl:find("syncedlyric", 1, true) or kl == "sylt" then
                    table.insert(synced_candidates, v)
                elseif kl:find("lyric", 1, true) or kl == "uslt" then
                    table.insert(other_candidates, v)
                end
            end
        end

        for _, v in ipairs(synced_candidates) do
            local parsed = parse_lyrics_text(v, "TAG")
            if parsed and parsed.synced then
                lyrics_state = parsed
                return
            elseif parsed and not best_plain then
                best_plain = parsed
            end
        end

        for _, v in ipairs(other_candidates) do
            local parsed = parse_lyrics_text(v, "TAG")
            if parsed and parsed.synced then
                lyrics_state = parsed
                return
            elseif parsed and (not best_plain or #parsed.lines > #best_plain.lines) then
                best_plain = parsed
            end
        end
    end

    local path = mp.get_property("path") or ""
    local ok, sylt = pcall(extract_mp3_sylt, path)
    if ok and sylt and sylt.synced then
        lyrics_state = sylt
        return
    end

    local lrc_path = mp.get_property("current-tracks/sub/external-filename")
    if not (lrc_path and lrc_path:lower():match("%.lrc$")) then
        if path ~= "" and not path:find("^%a+://") then
            local candidate = path:gsub("%.[^./\\]+$", "") .. ".lrc"
            local info = utils.file_info(candidate)
            lrc_path = (info and info.is_file) and candidate or nil
        else
            lrc_path = nil
        end
    end

    if lrc_path then
        local f = io.open(lrc_path, "r")
        if f then
            local content = f:read("*a")
            f:close()
            local parsed = parse_lyrics_text(content, "LRC")
            if parsed and (parsed.synced or not best_plain) then
                lyrics_state = parsed
                return
            end
        end
    end

    if best_plain then
        lyrics_state = best_plain
    end
end

local function sync_native_sub_suppression(suppress)
    if suppress then
        local subtrack = mp.get_property_native("current-tracks/sub")
        local ext = (subtrack and subtrack["external-filename"]) or ""
        if subtrack and (ext:lower():match("%.lrc$") or lyrics_state.source == "LRC") then
            if saved_sub_vis == nil then
                saved_sub_vis = mp.get_property_bool("sub-visibility", true)
            end
            if mp.get_property_bool("sub-visibility", true) then
                mp.set_property_bool("sub-visibility", false)
            end
        end
    elseif saved_sub_vis ~= nil then
        mp.set_property_bool("sub-visibility", saved_sub_vis)
        saved_sub_vis = nil
    end
end

-- =========================================================================
-- Video Viewport Margins (Places [vo] inside Visualizer / Artwork / Composite)
-- =========================================================================

local function set_vo_margins(l, r, t, b)
    l = math.max(0.0, math.min(0.90, l))
    r = math.max(0.0, math.min(0.90, r))
    t = math.max(0.0, math.min(0.90, t))
    b = math.max(0.0, math.min(0.90, b))
    if (l + r) >= 0.95 or (t + b) >= 0.95 then return end

    if math.abs(last_margins.l - l) > 1e-4 then
        last_margins.l = l
        mp.set_property_number("video-margin-ratio-left", l)
    end
    if math.abs(last_margins.r - r) > 1e-4 then
        last_margins.r = r
        mp.set_property_number("video-margin-ratio-right", r)
    end
    if math.abs(last_margins.t - t) > 1e-4 then
        last_margins.t = t
        mp.set_property_number("video-margin-ratio-top", t)
    end
    if math.abs(last_margins.b - b) > 1e-4 then
        last_margins.b = b
        mp.set_property_number("video-margin-ratio-bottom", b)
    end
end

reset_vo_margins = function()
    if math.abs(last_margins.l) > 1e-4 then
        last_margins.l = 0
        mp.set_property_number("video-margin-ratio-left", 0)
    end
    if math.abs(last_margins.r) > 1e-4 then
        last_margins.r = 0
        mp.set_property_number("video-margin-ratio-right", 0)
    end
    if math.abs(last_margins.t) > 1e-4 then
        last_margins.t = 0
        mp.set_property_number("video-margin-ratio-top", 0)
    end
    if math.abs(last_margins.b) > 1e-4 then
        last_margins.b = 0
        mp.set_property_number("video-margin-ratio-bottom", 0)
    end
end

-- =========================================================================
-- Shared Audio Telemetry Collector
-- =========================================================================

local function collect_audio_telemetry(has_audio)
    local title = get_meta_tag({ "title", "TIT2" })
    if title == "" then
        title = mp.get_property("media-title") or mp.get_property("filename/no-ext") or "Unknown Track"
    end
    local artist = get_meta_tag({ "artist", "album_artist", "TPE1", "aART" })
    if artist == "" then artist = "Unknown Artist" end
    local album = get_meta_tag({ "album", "TALB" })
    local year = get_meta_tag({ "date", "year", "originalyear", "TYER" })
    if year and #year > 4 then year = year:sub(1, 4) end

    local track_num = get_meta_tag({ "track", "tracknumber", "TRCK" })
    local disc_num = get_meta_tag({ "disc", "discnumber", "TPOS" })
    local pl_pos = mp.get_property_number("playlist-pos-1", 1)
    local pl_count = mp.get_property_number("playlist-count", 1)

    local pos = mp.get_property_number("time-pos", 0)
    local dur = mp.get_property_number("duration", 0)
    local progress_pct = dur > 0 and math.floor((pos / dur) * 100) or 0
    local timeline_str = string.format("%s / %s (%d%%)", format_time(pos), format_time(dur), progress_pct)

    local dsp_engine_name = dsp_presets[current_dsp_idx].label
    local dsp_engine_col = (not has_audio or current_dsp_idx == 1) and cfg.color_gray or cfg.color_cyan
    if current_solo_idx > 1 then
        dsp_engine_name = "Channel Isolation (" .. solo_modes[current_solo_idx].id:upper() .. ")"
        dsp_engine_col = cfg.color_yellow
    end

    local layout = get_native_layout()
    local is_spatial_active = has_audio and (current_dsp_idx == 2 or layout == "7.1" or layout == "5.1")
    local spatial_text = has_audio and (is_spatial_active and "Spatial Audio" or "Off") or "N/A"
    local spatial_col = (has_audio and is_spatial_active) and cfg.color_yellow or cfg.color_gray

    local vol = mp.get_property_number("volume", 100)
    local is_mute = mp.get_property_bool("mute", false)
    local replaygain = get_meta_tag({ "replaygain_track_gain", "REPLAYGAIN_TRACK_GAIN" })
    local vol_str = has_audio and string.format("%d%% %s", math.floor(vol + 0.5), is_mute and "[MUTED]" or "") or "N/A"
    if has_audio and replaygain ~= "" then vol_str = vol_str .. " (RG: " .. replaygain .. ")" end

    local audio_track_str, audio_track_col = get_audio_track_layout_string(has_audio)
    local abr = mp.get_property_number("audio-bitrate", 0)
    local abr_str = (has_audio and abr > 0) and format_bitrate(abr) or "N/A"
    local in_sr = mp.get_property_number("audio-params/samplerate", 0)
    local sr_full_str = (has_audio and in_sr > 0) and format_sample_rate_full(in_sr) or "N/A"
    local in_fmt = mp.get_property("audio-params/format") or ""
    local bitdepth_str = has_audio and get_bit_depth(in_fmt) or "N/A"

    local av_sync_str, av_sync_col = "N/A", cfg.color_gray
    if has_audio then
        local av_sync = mp.get_property_number("avsync", 0)
        av_sync_str = string.format("%+.2f ms", av_sync * 1000)
        av_sync_col = (math.abs(av_sync) < 0.02) and cfg.color_green or cfg.color_yellow
    end

    local ao_dev = has_audio and (mp.get_property("current-ao") or "AUDIO"):upper() or "N/A"
    local ao_col = has_audio and cfg.color_yellow or cfg.color_gray

    local cache_secs = mp.get_property_number("demuxer-cache-duration", 0)
    local cache_state = mp.get_property_native("demuxer-cache-state") or {}
    local cache_bytes = type(cache_state) == "table" and (cache_state["total-bytes"] or 0) or 0
    local cache_str = string.format("%.1fs (%.1f MB)", cache_secs, cache_bytes / (1024 * 1024))

    local track_info_str = track_num ~= "" and ("Track " .. track_num) or string.format("Track %02d/%02d", pl_pos, pl_count)
    if disc_num ~= "" then track_info_str = track_info_str .. " (Disc " .. disc_num .. ")" end

    local album_full = album ~= "" and album or "Unknown Album"
    if year and year ~= "" then album_full = album_full .. " (" .. year .. ")" end

    local atrack = mp.get_property_native("current-tracks/audio")
    local clean_codec = atrack and format_clean_audio_codec(atrack.codec or mp.get_property("audio-codec-name") or "") or "AUDIO"

    return {
        title = title,
        artist = artist,
        album_full = album_full,
        track_info_str = track_info_str,
        timeline_str = timeline_str,
        clean_codec = clean_codec,
        sr_full_str = sr_full_str,
        bitdepth_str = bitdepth_str,
        abr_str = abr_str,
        layout = layout,
        signal_items = {
            { "DSP [Shift+A]", dsp_engine_name,                       dsp_engine_col },
            { "Bass [B]",      bass_presets[current_bass_idx].label,  (current_bass_idx > 1) and cfg.color_yellow or cfg.color_gray },
            { "Spatial Audio", spatial_text,                          spatial_col },
            { "Volume / RG",   vol_str,                               (not has_audio) and cfg.color_gray or (is_mute and cfg.color_red or cfg.color_white) },
        },
        audio_items = {
            { "Audio Track",   audio_track_str, audio_track_col },
            { "Bitrate",       abr_str,         has_audio and cfg.color_yellow or cfg.color_gray },
            { "Sample Rate",   sr_full_str,     has_audio and cfg.color_white or cfg.color_gray },
            { "Audio Depth",   bitdepth_str,    has_audio and cfg.color_yellow or cfg.color_gray },
            { "A/V Sync",      av_sync_str,     av_sync_col },
            { "Audio Output",  ao_dev,          ao_col },
        },
        meta_items = {
            { "Album",       album_full,     cfg.color_white },
            { "Index",       track_info_str, cfg.color_cyan },
            { "Timeline",    timeline_str,   cfg.color_white },
            { "Cache Ahead", cache_str,      cfg.color_cyan },
        },
    }
end

-- =========================================================================
-- Shared 7.1 Speaker Matrix Renderer
-- =========================================================================

local spk_grid = {
    { { id = "FL", label = "FL" }, { id = "C", label = "C" },     { id = "FR", label = "FR" } },
    { { id = "SL", label = "SL" }, { id = "LFE", label = "LFE" }, { id = "SR", label = "SR" } },
    { { id = "BL", label = "BL" }, nil,                           { id = "BR", label = "BR" } },
}

local function is_spk_active(spk_id, has_audio)
    if not has_audio then return false end
    if current_solo_idx > 1 then
        return solo_modes[current_solo_idx].active_spk[spk_id] == true
    end
    if current_dsp_idx == 2 then return true end

    local layout = get_native_layout()
    local out_ch = mp.get_property("audio-out-params/channels") or ""
    local effective = format_channels_clean(out_ch)
    if effective == "" then effective = layout end

    if effective == "7.1" then
        return true
    elseif effective == "5.1" then
        return (spk_id == "FL" or spk_id == "FR" or spk_id == "C" or spk_id == "LFE" or spk_id == "SL" or spk_id == "SR")
    elseif effective == "2.0" or effective == "2" then
        return (spk_id == "FL" or spk_id == "FR")
    elseif effective == "1.0" or effective == "1" then
        return (spk_id == "C" or spk_id == "FL")
    end
    return (spk_id == "FL" or spk_id == "FR")
end

local function draw_speaker_matrix(ass, scale, g, x1, x2, cur_y, spk_h, spk_gap_y, has_audio)
    local matrix_title = has_audio and (current_solo_idx > 1 and "SPEAKER [SOLO]" or "SPEAKER") or "SPEAKER [STANDBY]"
    local matrix_color = has_audio and (current_solo_idx > 1 and cfg.color_yellow or cfg.color_green) or cfg.color_gray

    glass.section_header(ass, cfg, g, x1, cur_y, matrix_title, matrix_color)
    if has_audio then
        ass:new_event()
        ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}Press [Shift+B] Solo",
            x2 - g.pad_x, cur_y, cfg.font_face, math.floor(8.5 * scale), cfg.color_gray))
    end
    cur_y = cur_y + g.section_step

    local avail_w = (x2 - g.pad_x) - (x1 + g.pad_x)
    local spk_gap_x = math.floor(10 * scale)
    local spk_w = math.floor((avail_w - (spk_gap_x * 2)) / 3)

    for r_idx, row in ipairs(spk_grid) do
        local ry = cur_y + (r_idx - 1) * (spk_h + spk_gap_y)
        for c_idx = 1, 3 do
            local spk = row[c_idx]
            if spk then
                local rx = (x1 + g.pad_x) + (c_idx - 1) * (spk_w + spk_gap_x)
                local active = is_spk_active(spk.id, has_audio)

                ass:new_event()
                ass:pos(0, 0)
                ass:draw_start()
                if active then
                    local bg_col = (current_solo_idx > 1) and cfg.color_yellow or ((current_dsp_idx == 2) and cfg.color_green or cfg.color_cyan)
                    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H40&}", bg_col))
                else
                    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H90&}", cfg.color_dark_box))
                end
                ass:round_rect_cw(rx, ry, rx + spk_w, ry + spk_h, 4 * scale)
                ass:draw_stop()

                local text_color = active and cfg.color_white or cfg.color_gray
                local font_weight = active and "\\b1" or "\\b0"
                ass:new_event()
                ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s%s\\fs%d\\c&H%s&\\bord0\\shad0}%s",
                    rx + math.floor(spk_w / 2), ry + math.floor(spk_h / 2), cfg.font_face, font_weight, math.floor(9.5 * scale), text_color, spk.label))
            end
        end
    end

    return cur_y + (3 * spk_h) + (2 * spk_gap_y)
end

-- =========================================================================
-- Lyrics Card Renderer (Auto-Enabled when Audio Has Lyrics)
-- =========================================================================

local function draw_lyrics_card(ass, scale, g, lx1, ly1, lx2, ly2)
    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&H121212&\\alpha&H48&}")
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(lx1, ly1, lx2, ly2, 6 * scale)
    ass:draw_stop()

    local accent_col = lyrics_state.synced and cfg.color_green or cfg.color_yellow
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H55&}", accent_col))
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(lx1, ly1, lx2, ly1 + math.max(1, math.floor(1.5 * scale)))
    ass:draw_stop()

    local pad = math.floor(14 * scale)
    local hdr_y = ly1 + math.floor(9 * scale)
    glass.section_header(ass, cfg, g, lx1 - g.pad_x + pad, hdr_y, "LYRICS", accent_col)

    local badge_txt = lyrics_state.synced
        and (lyrics_state.enhanced and "ENHANCED LRC • WORD SYNC" or ("SYNCED " .. lyrics_state.source .. " • AUTO"))
        or ("UNSYNCED " .. lyrics_state.source)
    ass:new_event()
    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        lx2 - pad, hdr_y, cfg.font_face, math.floor(9.0 * scale), lyrics_state.synced and cfg.color_cyan or cfg.color_gray, badge_txt))

    local inner_x1 = lx1 + pad
    local inner_x2 = lx2 - pad
    local inner_w  = inner_x2 - inner_x1
    local cx       = math.floor((inner_x1 + inner_x2) * 0.5)

    local stage_y1 = hdr_y + math.floor(19 * scale)
    local stage_y2 = ly2 - math.floor(10 * scale)
    local stage_h  = math.max(48, stage_y2 - stage_y1)
    local cy       = math.floor((stage_y1 + stage_y2) * 0.5)

    local pos = mp.get_property_number("time-pos", 0)
    local dur = mp.get_property_number("duration", 0)
    local lines = lyrics_state.lines
    local total_lines = #lines

    if lyrics_state.synced then
        local active_idx = 0
        for i = 1, total_lines do
            if lines[i].time <= pos then
                active_idx = i
            else
                break
            end
        end

        local fit     = math.min(1.12, stage_h / (172 * scale))
        local fs_far  = math.max(9,  math.floor(11.5 * scale * fit))
        local fs_near = math.max(10, math.floor(14.5 * scale * fit))
        local fs_act  = math.max(13, math.floor(21.5 * scale * fit))
        local step_1  = math.floor(35 * scale * fit)
        local step_2  = math.floor(63 * scale * fit)

        local active_text = "♪  Instrumental / Intro  ♪"
        local sweep_p = 0.0
        local is_intro = (active_idx == 0)

        if not is_intro then
            local cur = lines[active_idx]
            active_text = cur.text

            if cur.words and #cur.words >= 2 then
                local next_line_t = (active_idx < total_lines) and lines[active_idx + 1].time or math.max(cur.time + 4.0, dur)
                local total_w = math.max(1.0, estimate_text_width(active_text, fs_act))
                local sung_str = ""
                local word_frac = 0.0

                for wi, w in ipairs(cur.words) do
                    local w_next = (wi < #cur.words) and cur.words[wi + 1].time or next_line_t
                    if pos >= w_next then
                        sung_str = sung_str .. w.text
                    elseif pos >= w.time then
                        local seg_dur = math.max(0.05, w_next - w.time)
                        local local_p = clamp01((pos - w.time) / seg_dur)
                        local w_px = estimate_text_width(w.text, fs_act)
                        word_frac = (estimate_text_width(sung_str, fs_act) + w_px * local_p) / total_w
                        break
                    else
                        word_frac = estimate_text_width(sung_str, fs_act) / total_w
                        break
                    end
                    if wi == #cur.words then word_frac = 1.0 end
                end
                sweep_p = clamp01(word_frac)
            else
                local t_start = cur.time
                local t_end = (active_idx < total_lines) and lines[active_idx + 1].time or math.max(t_start + 4.5, dur)
                local line_dur = math.max(0.25, t_end - t_start)
                sweep_p = clamp01((pos - t_start) / line_dur)
            end
        else
            sweep_p = 0.5 + 0.5 * math.sin(pos * 3.0)
        end

        local ctx_max_px = inner_w - math.floor(16 * scale)
        local function draw_context_line(idx, y_off, fs, alpha_hex)
            if idx < 1 or idx > total_lines then return end
            local ly = cy + y_off
            if ly < stage_y1 + fs * 0.55 or ly > stage_y2 - fs * 0.55 then return end
            local txt = fit_text_width(lines[idx].text, fs, ctx_max_px)
            ass:new_event()
            ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\alpha&H%s&\\bord1\\3c&H000000&\\shad1}%s",
                cx, ly, cfg.font_face, fs, cfg.color_white, alpha_hex, txt))
        end

        draw_context_line(active_idx - 2, -step_2, fs_far,  "A8")
        draw_context_line(active_idx - 1, -step_1, fs_near, "58")

        local act_max_px = inner_w - math.floor(28 * scale)
        local disp_active = fit_text_width(active_text, fs_act, act_max_px)
        local est_w = math.min(act_max_px, estimate_text_width(disp_active, fs_act))
        local tx1 = math.floor(cx - est_w * 0.5) - math.floor(8 * scale)
        local tx2 = math.floor(cx + est_w * 0.5) + math.floor(8 * scale)
        local ly_top = cy - math.floor(fs_act * 0.95)
        local ly_bot = cy + math.floor(fs_act * 0.95)

        local pill_half = math.min(math.floor((inner_w - math.floor(16 * scale)) * 0.5), math.floor(est_w * 0.5) + math.floor(26 * scale))
        local pill_x1 = cx - pill_half
        local pill_x2 = cx + pill_half
        local pill_hh = math.floor(fs_act * 0.78)
        ass:new_event()
        ass:append("{\\an7\\bord0\\shad0\\c&H1C1C1C&\\alpha&H65&}")
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(pill_x1, cy - pill_hh, pill_x2, cy + pill_hh, 5 * scale)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\alpha&H30&\\bord1\\3c&H000000&\\shad1}%s",
            cx, cy, cfg.font_face, fs_act, is_intro and cfg.color_cyan or cfg.color_white, disp_active))

        if not is_intro and sweep_p > 0.005 then
            local sweep_x = math.floor(tx1 + (tx2 - tx1) * sweep_p)
            if sweep_x > tx1 then
                ass:new_event()
                ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1\\clip(%d,%d,%d,%d)}%s",
                    cx, cy, cfg.font_face, fs_act, cfg.color_green, tx1, ly_top, sweep_x, ly_bot, disp_active))
            end

            local bar_y1 = cy + pill_hh - math.max(2, math.floor(2.5 * scale))
            local bar_y2 = cy + pill_hh
            local bw_x1  = pill_x1 + math.floor(6 * scale)
            local bw_x2  = pill_x2 - math.floor(6 * scale)
            local fill_x = bw_x1 + math.floor((bw_x2 - bw_x1) * sweep_p)
            if fill_x > bw_x1 then
                ass:new_event()
                ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H25&}", cfg.color_cyan))
                ass:pos(0, 0)
                ass:draw_start()
                ass:rect_cw(bw_x1, bar_y1, fill_x, bar_y2)
                ass:draw_stop()
            end
        end

        draw_context_line(active_idx + 1, step_1, fs_near, "40")
        draw_context_line(active_idx + 2, step_2, fs_far,  "88")
    else
        local fs_plain = math.floor(14.0 * scale)
        local line_step = math.floor(25 * scale)
        local max_vis = math.max(3, math.min(7, math.floor(stage_h / line_step)))
        local max_px  = inner_w - math.floor(16 * scale)

        local prog = (dur > 0) and clamp01(pos / dur) or 0.0
        local max_start = math.max(1, total_lines - max_vis + 1)
        local start_i = math.max(1, math.min(max_start, 1 + math.floor(prog * (max_start - 1) + 0.5)))

        local block_h = math.min(total_lines, max_vis) * line_step
        local top_y = stage_y1 + math.floor((stage_h - block_h) * 0.5)

        for k = 0, max_vis - 1 do
            local idx = start_i + k
            if idx <= total_lines then
                local ly = top_y + k * line_step + math.floor(line_step * 0.5)
                local txt = fit_text_width(lines[idx].text, fs_plain, max_px)
                ass:new_event()
                ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\alpha&H20&\\bord1\\3c&H000000&\\shad1}%s",
                    cx, ly, cfg.font_face, fs_plain, cfg.color_white, txt))
            end
        end
    end
end

-- =========================================================================
-- Mode 1: Full-Window Dark Glass Audio Player (Auto-docked above custom-osc)
-- =========================================================================

local function draw_full_audio_player(d, scale, has_art)
    audio_layout_owned = true
    local info = collect_audio_telemetry(true)
    local g = glass.metrics(scale, { pad_x = 22 })

    local margin_x = math.floor(24 * scale)
    local margin_y = math.floor(18 * scale)
    local x1 = margin_x
    local x2 = d.w - margin_x
    local y1 = margin_y
    local y2 = d.h - math.floor(94 * scale)

    local win_w = x2 - x1
    local pad   = g.pad_x

    local hdr_h   = math.floor(42 * scale)
    local body_y1 = y1 + hdr_h + math.floor(14 * scale)
    local body_y2 = y2 - math.floor(16 * scale)
    local body_h  = body_y2 - body_y1

    local show_lyr = lyrics_state.has_lyrics and lyrics_visible
    local vis_vo_active = is_visualizer_video_active()

    local title_fs   = math.floor(22 * scale)
    local artist_fs  = math.floor(14 * scale)
    local album_fs   = math.floor(11 * scale)
    local hero_h     = title_fs + math.floor(5 * scale) + artist_fs + math.floor(4 * scale) + album_fs + math.floor(12 * scale)
    local sc_pad     = math.floor(14 * scale)
    local sc_hdr_h   = math.floor(26 * scale)
    local sc_bot_pad = math.floor(10 * scale)
    local mid_gap    = math.floor(10 * scale)

    local spk_h     = math.floor(20 * scale)
    local spk_gap_y = math.floor(6 * scale)
    local matrix_total_h = g.section_step + (3 * spk_h) + (2 * spk_gap_y) + math.floor(14 * scale)

    local left_telem_h  = (2 * g.section_step) + g.section_gap + (5 * g.row_step)
    local right_telem_h = (1 * g.section_step) + (6 * g.row_step)
    local telem_h       = math.max(left_telem_h, right_telem_h)

    local art_x1, art_y1, art_x2, art_y2, art_size
    local left_x1, left_x2
    local rx1, rx2, rw
    local sc_x1, sc_y1, sc_x2, sc_y2, sc_hdr_y
    local vis_x1, vis_y1, vis_x2, vis_y2
    local lyrics_card_h = 0

    local cutouts = {}

    if vis_vo_active and has_art and vo_spec then
        set_aspect_override_safe(-1)
        set_keepaspect_safe(true)
        set_panscan_safe(0)

        local sp = vo_spec
        local max_art_h = math.max(math.floor(120 * scale), body_h - matrix_total_h)
        local min_lyr_h = show_lyr and math.floor(120 * scale) or 0
        local max_vis_y2_rel = body_h - telem_h - min_lyr_h - math.floor(18 * scale)
        local max_fit_h_vis = math.floor(max_vis_y2_rel * (sp.ch / (sp.vy + sp.vh)))
        local max_fit_h = math.max(math.floor(100 * scale), math.min(max_art_h, max_fit_h_vis))

        local avail_fit_w = (x2 - pad - sc_pad) - (x1 + pad)
        local fit_w = avail_fit_w
        local fit_h = math.floor(fit_w * (sp.ch / sp.cw))
        if fit_h > max_fit_h then
            fit_h = max_fit_h
            fit_w = math.floor(fit_h * (sp.cw / sp.ch))
        end

        local box_x1 = x1 + pad
        local box_y1 = body_y1
        local box_x2 = box_x1 + fit_w
        local box_y2 = box_y1 + fit_h

        art_x1 = box_x1
        art_y1 = box_y1
        art_x2 = box_x1 + math.floor(fit_w * (sp.aw / sp.cw))
        art_y2 = box_y1 + math.floor(fit_h * (sp.ah / sp.ch))
        art_size = art_x2 - art_x1

        left_x1 = art_x1
        left_x2 = art_x2

        vis_x1 = box_x1 + math.floor(fit_w * (sp.vx / sp.cw))
        vis_y1 = box_y1 + math.floor(fit_h * (sp.vy / sp.ch))
        vis_x2 = box_x1 + math.floor(fit_w * ((sp.vx + sp.vw) / sp.cw))
        vis_y2 = box_y1 + math.floor(fit_h * ((sp.vy + sp.vh) / sp.ch))

        rx1 = vis_x1 - sc_pad
        rx2 = x2 - pad
        rw  = rx2 - rx1

        sc_x1 = rx1
        sc_x2 = vis_x2 + sc_pad
        sc_y1 = math.max(body_y1 + hero_h, vis_y1 - sc_hdr_h)
        sc_hdr_y = sc_y1 + math.floor(8 * scale)
        sc_y2 = vis_y2 + sc_bot_pad

        if show_lyr then
            lyrics_card_h = math.max(math.floor(110 * scale), body_y2 - (sc_y2 + mid_gap) - telem_h - math.floor(12 * scale))
        end

        set_vo_margins(box_x1 / d.w, (d.w - box_x2) / d.w, box_y1 / d.h, (d.h - box_y2) / d.h)
        cutouts = {
            { art_x1, art_y1, art_x2, art_y2 },
            { vis_x1, vis_y1, vis_x2, vis_y2 },
        }
    else
        local left_w = math.max(math.floor(250 * scale), math.min(math.floor(330 * scale), math.floor(win_w * 0.29)))
        local col_gap = math.floor(26 * scale)
        left_x1 = x1 + pad
        left_x2 = left_x1 + left_w

        local art_max_h = math.max(math.floor(140 * scale), body_h - matrix_total_h)
        art_size = math.min(left_w, art_max_h)
        art_x1 = left_x1 + math.floor((left_w - art_size) / 2)
        art_y1 = body_y1
        art_x2 = art_x1 + art_size
        art_y2 = art_y1 + art_size

        rx1 = left_x2 + col_gap
        rx2 = x2 - pad
        rw  = rx2 - rx1

        local hero_y_end = body_y1 + hero_h
        local mid_avail  = body_y2 - hero_y_end - telem_h - math.floor(12 * scale)
        local spec_card_h

        if show_lyr then
            local usable_mid = math.max(math.floor(230 * scale), mid_avail - mid_gap)
            spec_card_h   = math.max(math.floor(96 * scale), math.min(math.floor(136 * scale), math.floor(usable_mid * 0.36)))
            lyrics_card_h = math.max(math.floor(134 * scale), usable_mid - spec_card_h)
        else
            spec_card_h = math.max(math.floor(140 * scale), math.min(math.floor(245 * scale), math.floor(body_h * 0.38)))
        end

        sc_x1, sc_y1 = rx1, hero_y_end
        sc_x2, sc_y2 = rx2, hero_y_end + spec_card_h
        sc_hdr_y     = sc_y1 + math.floor(8 * scale)

        vis_x1 = sc_x1 + sc_pad
        vis_x2 = sc_x2 - sc_pad
        vis_y1 = sc_hdr_y + math.floor(18 * scale)
        vis_y2 = sc_y2 - sc_bot_pad

        if vis_vo_active then
            -- CRITICAL: mpv ignores video-margin-ratio-* when keepaspect=no!
            -- Keep keepaspect=true and match video-aspect-override to the card cutout.
            local vis_w = math.max(1, vis_x2 - vis_x1)
            local vis_h = math.max(1, vis_y2 - vis_y1)
            set_keepaspect_safe(true)
            set_aspect_override_safe(vis_w / vis_h)
            set_panscan_safe(0)
            set_vo_margins(vis_x1 / d.w, (d.w - vis_x2) / d.w, vis_y1 / d.h, (d.h - vis_y2) / d.h)
            cutouts = { { vis_x1, vis_y1, vis_x2, vis_y2 } }
        elseif has_art then
            set_aspect_override_safe(-1)
            set_keepaspect_safe(true)
            set_panscan_safe(0)
            set_vo_margins(art_x1 / d.w, (d.w - art_x2) / d.w, art_y1 / d.h, (d.h - art_y2) / d.h)
            cutouts = { { art_x1, art_y1, art_x2, art_y2 } }
        else
            set_aspect_override_safe(-1)
            set_keepaspect_safe(true)
            set_panscan_safe(0)
            reset_vo_margins()
        end
    end

    local ass = assdraw.ass_new()

    -- 1. Outer Dark Glass Container (cuts out active [vo] viewport(s) cleanly)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H%s&}", cfg.bg_alpha))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(x1, y1, x2, y2, 8 * scale)
    for _, c in ipairs(cutouts) do
        ass:move_to(c[1], c[2])
        ass:line_to(c[1], c[4])
        ass:line_to(c[3], c[4])
        ass:line_to(c[3], c[2])
    end
    ass:draw_stop()

    -- 2. Top NVIDIA Green Accent Bar
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H10&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(x1, y1, x2, y1 + math.floor(3 * scale))
    ass:draw_stop()

    -- 3. Top Header Row
    local d_rad = math.max(3, math.floor(3.5 * scale))
    local d_cx  = x1 + pad + d_rad
    local d_cy  = y1 + math.floor(hdr_h * 0.52)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:move_to(d_cx, d_cy - d_rad)
    ass:line_to(d_cx + d_rad, d_cy)
    ass:line_to(d_cx, d_cy + d_rad)
    ass:line_to(d_cx - d_rad, d_cy)
    ass:draw_stop()

    local hdr_fs = math.floor(11.5 * scale)
    local hdr_text_y = y1 + math.floor((hdr_h - hdr_fs) * 0.50)
    local hdr_title_x = d_cx + d_rad + math.floor(8 * scale)
    local art_hint = has_art and "Press [A] Artwork Fullscreen" or "Press [A] Hide Player HUD"
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}AUDIO PLAYER   {\\b0\\fs%d\\c&H%s&}•   %s   •   Press [F] Window Fullscreen",
        hdr_title_x, hdr_text_y, cfg.font_face, hdr_fs, cfg.color_green, math.floor(9.5 * scale), cfg.color_gray, art_hint))

    local is_paused = mp.get_property_bool("pause", false)
    local state_tag = is_paused and string.format("{\\c&H%s&}[PAUSED]", cfg.color_yellow) or string.format("{\\c&H%s&}[PLAYING]", cfg.color_green)
    local lyr_badge = ""
    if lyrics_state.has_lyrics and lyrics_visible then
        lyr_badge = string.format("{\\c&H%s&}[LYRICS]   ", lyrics_state.synced and cfg.color_green or cfg.color_yellow)
    end
    local hdr_badges = string.format("%s   %s{\\c&H%s&}[%s • %s • %s]   {\\c&H%s&}[%s]",
        state_tag, lyr_badge, cfg.color_cyan, info.clean_codec, info.bitdepth_str, info.sr_full_str, cfg.color_white, info.track_info_str:upper())

    ass:new_event()
    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord1\\3c&H000000&\\shad1}%s",
        x2 - pad, hdr_text_y, cfg.font_face, hdr_fs, hdr_badges))

    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HD0&}")
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(x1 + pad, y1 + hdr_h, x2 - pad, y1 + hdr_h + 1)
    ass:draw_stop()

    -- 4. Left Column: Artwork Card Frame & Effects
    local brd = math.max(1, math.floor(1.5 * scale))
    local crn_len = math.floor(16 * scale)
    local crn_th  = math.max(2, math.floor(2.5 * scale))

    if not has_art then
        ass:new_event()
        ass:append("{\\an7\\bord0\\shad0\\c&H121212&\\alpha&H30&}")
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(art_x1, art_y1, art_x2, art_y2, 6 * scale)
        ass:draw_stop()

        local cx = math.floor((art_x1 + art_x2) * 0.5)
        local cy = math.floor((art_y1 + art_y2) * 0.5)
        local r_out = math.floor(art_size * 0.34)
        local r_mid = math.floor(art_size * 0.22)
        local r_lbl = math.floor(art_size * 0.11)
        local r_pin = math.max(3, math.floor(art_size * 0.025))

        ass:new_event()
        ass:append("{\\an7\\bord0\\shad0\\c&H1E1E1E&\\alpha&H15&}")
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(cx - r_out, cy - r_out, cx + r_out, cy + r_out, r_out)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&HC0&}", cfg.color_cyan))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(cx - r_mid, cy - r_mid, cx + r_mid, cy + r_mid, r_mid)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H25&}", cfg.color_green))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(cx - r_lbl, cy - r_lbl, cx + r_lbl, cy + r_lbl, r_lbl)
        ass:draw_stop()

        ass:new_event()
        ass:append("{\\an7\\bord0\\shad0\\c&H0A0A0A&}")
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(cx - r_pin, cy - r_pin, cx + r_pin, cy + r_pin, r_pin)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}NO EMBEDDED ARTWORK",
            cx, art_y2 - math.floor(16 * scale), cfg.font_face, math.floor(8.5 * scale), cfg.color_gray))
    else
        ass:new_event()
        ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HF2&}")
        ass:pos(0, 0)
        ass:draw_start()
        ass:move_to(art_x1, art_y1)
        ass:line_to(art_x1 + math.floor(art_size * 0.45), art_y1)
        ass:line_to(art_x1, art_y1 + math.floor(art_size * 0.45))
        ass:draw_stop()
    end

    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HC8&}")
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(art_x1, art_y1, art_x2, art_y1 + brd)
    ass:rect_cw(art_x1, art_y2 - brd, art_x2, art_y2)
    ass:rect_cw(art_x1, art_y1, art_x1 + brd, art_y2)
    ass:rect_cw(art_x2 - brd, art_y1, art_x2, art_y2)
    ass:draw_stop()

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H15&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(art_x1 - crn_th, art_y1 - crn_th, art_x1 + crn_len, art_y1)
    ass:rect_cw(art_x1 - crn_th, art_y1 - crn_th, art_x1, art_y1 + crn_len)
    ass:rect_cw(art_x2 - crn_len, art_y1 - crn_th, art_x2 + crn_th, art_y1)
    ass:rect_cw(art_x2, art_y1 - crn_th, art_x2 + crn_th, art_y1 + crn_len)
    ass:rect_cw(art_x1 - crn_th, art_y2, art_x1 + crn_len, art_y2 + crn_th)
    ass:rect_cw(art_x1 - crn_th, art_y2 - crn_len, art_x1, art_y2 + crn_th)
    ass:rect_cw(art_x2 - crn_len, art_y2, art_x2 + crn_th, art_y2 + crn_th)
    ass:rect_cw(art_x2, art_y2 - crn_len, art_x2 + crn_th, art_y2 + crn_th)
    ass:draw_stop()

    if has_art then
        local vtrack = resolve_tracks()
        local aw = (vtrack and vtrack["demux-w"]) or mp.get_property_number("width", 0)
        local ah = (vtrack and vtrack["demux-h"]) or mp.get_property_number("height", 0)
        if aw > 0 and ah > 0 then
            local tag = string.format("%dx%d", aw, ah)
            local tw = math.floor((#tag * 5.8 + 12) * scale)
            local th = math.floor(15 * scale)
            local tx2 = art_x2 - math.floor(6 * scale)
            local tx1 = tx2 - tw
            local ty2 = art_y2 - math.floor(6 * scale)
            local ty1 = ty2 - th
            ass:new_event()
            ass:append("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H40&}")
            ass:pos(0, 0)
            ass:draw_start()
            ass:round_rect_cw(tx1, ty1, tx2, ty2, 3 * scale)
            ass:draw_stop()
            ass:new_event()
            ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
                tx1 + math.floor(tw / 2), ty1 + math.floor(th / 2), cfg.font_face, math.floor(8.2 * scale), cfg.color_cyan, tag))
        end
    end

    -- 5. Left Column Bottom: 7.1 Speaker Matrix + Controls Legend (if vertical space clears toast area)
    local spk_y = art_y2 + math.floor(18 * scale)
    local spk_end_y = draw_speaker_matrix(ass, scale, g, left_x1 - g.pad_x, left_x2 + g.pad_x, spk_y, spk_h, spk_gap_y, true)

    local toast_safe_top = d.h - math.floor(172 * scale)
    local ctrl_y = spk_end_y + math.floor(14 * scale)
    local ctrl_sections = {
        {
            title = "CONTROLS",
            items = {
                { "Press [A]",             has_art and "Artwork Fullscreen" or "Hide Player HUD", cfg.color_white },
                { "Press [C]",             vis_opts.enabled and "Disable Visualizer" or "Enable Visualizer", cfg.color_green },
                { "Press [Shift+A]",       "Change Audio DSP", cfg.color_cyan },
                { "Press [B] / [Shift+B]", "Bass Boost / Channel Solo", cfg.color_yellow },
            },
        },
    }
    local needed_ctrl_h = g.section_step + (4 * g.row_step) + math.floor(8 * scale)
    if (toast_safe_top - ctrl_y) >= needed_ctrl_h then
        glass.sections(ass, cfg, g, left_x1 - g.pad_x, left_x2 + g.pad_x, ctrl_y, ctrl_sections)
    end

    -- 6. Right Column: Track Hero
    local cur_y = body_y1
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        rx1, cur_y, cfg.font_face, title_fs, cfg.color_white, fit_text_width(info.title, title_fs, rw)))
    cur_y = cur_y + title_fs + math.floor(5 * scale)

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        rx1, cur_y, cfg.font_face, artist_fs, cfg.color_green, fit_text_width(info.artist, artist_fs, rw)))
    cur_y = cur_y + artist_fs + math.floor(4 * scale)

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s  {\\c&H%s&}•  %s",
        rx1, cur_y, cfg.font_face, album_fs, cfg.color_gray, fit_text_width(info.album_full, album_fs, rw * 0.72), cfg.color_cyan, info.timeline_str))

    -- 7. Dark Glass SPECTRUM ANALYZER Card (Hosts Dark Glass Green showfreqs [vo])
    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&H121212&\\alpha&H48&}")
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(sc_x1, sc_y1, sc_x2, sc_y2, 6 * scale)
    if vis_vo_active then
        ass:move_to(vis_x1, vis_y1)
        ass:line_to(vis_x1, vis_y2)
        ass:line_to(vis_x2, vis_y2)
        ass:line_to(vis_x2, vis_y1)
    end
    ass:draw_stop()

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H70&}", vis_vo_active and cfg.color_green or cfg.color_yellow))
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(sc_x1, sc_y1, sc_x2, sc_y1 + math.max(1, math.floor(1.5 * scale)))
    ass:draw_stop()

    glass.section_header(ass, cfg, g, sc_x1 - g.pad_x + sc_pad, sc_hdr_y, "SPECTRUM ANALYZER", cfg.color_green)

    local badge_txt = vis_vo_active
        and string.format("{\\c&H%s&}[LIVE FFT]{\\c&H%s&}  •  Press [C] to Disable Visualizer", cfg.color_green, cfg.color_gray)
        or  string.format("{\\c&H%s&}[OFF]{\\c&H%s&}  •  Press [C] to Enable Visualizer", cfg.color_yellow, cfg.color_gray)
    ass:new_event()
    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord1\\3c&H000000&\\shad1}%s",
        sc_x2 - sc_pad, sc_hdr_y, cfg.font_face, math.floor(9.0 * scale), badge_txt))

    if vis_vo_active then
        local vis_h = math.max(16, vis_y2 - vis_y1)
        ass:new_event()
        ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HEA&}")
        ass:pos(0, 0)
        ass:draw_start()
        for _, frac in ipairs({ 0.25, 0.50, 0.75 }) do
            local gy = math.floor(vis_y2 - vis_h * frac)
            ass:rect_cw(vis_x1, gy, vis_x2, gy + 1)
        end
        ass:rect_cw(vis_x1, vis_y2, vis_x2, vis_y2 + 1)
        ass:draw_stop()
    else
        local vcx = math.floor((vis_x1 + vis_x2) * 0.5)
        local vcy = math.floor((vis_y1 + vis_y2) * 0.5)
        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}Visualizer Disabled — Press [C] to Enable Visualizer",
            vcx, vcy, cfg.font_face, math.floor(11.0 * scale), cfg.color_gray))
    end

    cur_y = sc_y2 + mid_gap

    -- 8. Optional Lyrics Card (Auto-shown when lyrics are embedded)
    if show_lyr then
        local ly1 = cur_y
        local ly2 = ly1 + lyrics_card_h
        draw_lyrics_card(ass, scale, g, rx1, ly1, rx2, ly2)
        cur_y = ly2 + math.floor(12 * scale)
    else
        cur_y = sc_y2 + math.floor(16 * scale)
    end

    -- 9. Bottom Telemetry 2-Column Grid (SIGNAL | AUDIO STREAM)
    local sub_gap = math.floor(24 * scale)
    local sub_w   = math.floor((rw - sub_gap) / 2)
    local s1_x1, s1_x2 = rx1, rx1 + sub_w
    local s2_x1, s2_x2 = rx2 - sub_w, rx2

    local left_sections = {
        { title = "SIGNAL", items = info.signal_items },
        { title = "STREAM", items = { info.meta_items[4] } },
    }
    local right_sections = {
        { title = "AUDIO", items = info.audio_items },
    }

    glass.sections(ass, cfg, g, s1_x1 - g.pad_x, s1_x2 + g.pad_x, cur_y, left_sections)
    glass.sections(ass, cfg, g, s2_x1 - g.pad_x, s2_x2 + g.pad_x, cur_y, right_sections)

    overlay.z = -10
    overlay.data = ass.text
    overlay:update()
end

-- =========================================================================
-- Mode 2: Compact Floating AUDIO MONITOR Card (Used when opened over Video)
-- =========================================================================

local function draw_compact_audio_hud(d, scale)
    local atrack = mp.get_property_native("current-tracks/audio")
    local vtrack = mp.get_property_native("current-tracks/video")
    local is_pure_image = (vtrack and vtrack.image == true and vtrack.albumart ~= true)
    local has_audio = (atrack ~= nil and not is_pure_image)

    local info = collect_audio_telemetry(has_audio)
    local sections = {
        { title = "SIGNAL",   items = info.signal_items },
        { title = "AUDIO",    items = info.audio_items },
        { title = "METADATA", items = info.meta_items },
    }

    local spk_h      = math.floor(19 * scale)
    local spk_gap_y  = math.floor(5 * scale)
    local matrix_h   = (3 * spk_h) + (2 * spk_gap_y)
    local matrix_gap = math.floor(12 * scale)

    overlay.z = -10
    glass.draw(overlay, cfg, {
        d = d, scale = scale,
        title = "AUDIO MONITOR",
        subtitle = truncate_string(info.artist .. " — " .. info.title, 42),
        sections = sections,
        anchor = "top-center",
        header_gap = 10, bottom_pad = 20, pad_x = 20, divider_gap = 10,
        block = {
            height = function(g) return g.section_step + matrix_h + matrix_gap end,
            draw = function(ass, g, x1, x2, cur_y)
                draw_speaker_matrix(ass, scale, g, x1, x2, cur_y, spk_h, spk_gap_y, has_audio)
            end,
        },
    })
end

-- =========================================================================
-- Main Draw & Timer Lifecycle
-- =========================================================================

draw_hud = function()
    if not hud_enabled then
        overlay:remove()
        return
    end

    local d, scale = glass.begin_frame(overlay, cfg)
    if not d then return end

    local is_audio, has_art = is_pure_audio_track()
    audio_player_mode = is_audio
    set_audio_player_prop(is_audio)

    if is_audio then
        draw_full_audio_player(d, scale, has_art)
    else
        release_audio_layout()
        draw_compact_audio_hud(d, scale)
    end
end

local function current_interval()
    if not audio_player_mode then
        return cfg.poll_interval_video
    end
    if lyrics_state.has_lyrics and lyrics_state.synced and lyrics_visible and not mp.get_property_bool("pause", false) then
        return cfg.poll_interval_lyrics
    end
    return cfg.poll_interval_player
end

reschedule_timer = function()
    if not hud_enabled then
        if redraw_timer then
            redraw_timer:kill()
            redraw_timer = nil
        end
        active_interval = nil
        return
    end

    local iv = current_interval()
    if redraw_timer and active_interval == iv then return end

    if redraw_timer then
        redraw_timer:kill()
        redraw_timer = nil
    end

    active_interval = iv
    redraw_timer = mp.add_periodic_timer(iv, function()
        if hud_enabled then draw_hud() end
    end)
end

request_redraw = util.coalesce(function()
    if hud_enabled then draw_hud() end
end)

local function set_enabled(state, is_preload)
    hud_enabled = state
    local is_audio = is_pure_audio_track()
    audio_player_mode = is_audio

    local active_audio_player = state and is_audio
    set_sound_mon_prop(state)
    set_audio_player_prop(active_audio_player)
    sync_video_keyblock(is_audio)
    sync_vis_cycle_key(active_audio_player)

    if state then
        if active_audio_player then
            sanitize_video_state()
            init_lavfi_master(is_preload == true)
            sync_audio_vf()
        else
            release_audio_layout()
        end
        sync_native_sub_suppression(active_audio_player and lyrics_state.has_lyrics and lyrics_visible)
        draw_hud()
        reschedule_timer()
    else
        if redraw_timer then
            redraw_timer:kill()
            redraw_timer = nil
        end
        active_interval = nil
        sync_native_sub_suppression(false)
        if is_audio then
            set_aspect_override_safe(-1)
            reset_vo_margins()
            sync_audio_vf()
        else
            release_audio_layout()
        end
        overlay:remove()
    end
end

local function toggle_hud()
    local is_audio = is_pure_audio_track()
    if hud_enabled then
        if is_audio then user_hud_dismissed = true end
        set_enabled(false, false)
    else
        if is_audio then user_hud_dismissed = false end
        set_enabled(true, false)
    end
end

local function toggle_lyrics()
    if not lyrics_state.has_lyrics then
        toast("LYRICS", "No lyrics embedded in this track", "gray", 2)
        return
    end
    lyrics_visible = not lyrics_visible
    sync_native_sub_suppression(hud_enabled and audio_player_mode and lyrics_visible)
    toast("LYRICS", lyrics_visible and "Shown" or "Hidden", lyrics_visible and "green" or "yellow", 1.8)
    reschedule_timer()
    request_redraw()
end

-- =========================================================================
-- Script Messages, mfcc64 Visualizer Hooks & Property Observers
-- =========================================================================

mp.register_script_message("toggle-audio-hud", toggle_hud)
mp.register_script_message("toggle-lyrics", toggle_lyrics)
mp.register_script_message("toggle-visualizer", toggle_visualizer)
mp.register_script_message("cycle-audio-dsp", cycle_audio_dsp)
mp.register_script_message("reset-audio-dsp", reset_audio_dsp)
mp.register_script_message("cycle-channel-solo", cycle_channel_solo)
mp.register_script_message("set-channel-solo", set_channel_solo)
mp.register_script_message("cycle-bass-boost", cycle_bass_boost)

local function reset_track_audio_state()
    cancel_af_timer()
    current_dsp_idx  = 1
    current_solo_idx = 1
    current_bass_idx = 1
    lyrics_visible   = true
    sync_native_sub_suppression(false)
    if (mp.get_property("af") or "") ~= "" then
        is_internal_af = true
        mp.set_property("af", "")
        is_internal_af = false
    end
end

-- Mirrors mfcc64/visualizer.lua's visualizer_hook() lifecycle
local function visualizer_hook(is_preload)
    if not lavfi_owned and (mp.get_property("options/lavfi-complex", "") or "") ~= "" then
        return
    end
    if not vis_opts.forcewindow and mp.get_property("force-window") == "no" then
        return
    end

    local count = mp.get_property_number("track-list/count", -1)
    if count <= 0 then
        return
    end

    local cur_path = mp.get_property("path") or ""
    if cur_path ~= "" and cur_path ~= last_loaded_path then
        last_loaded_path = cur_path
        lavfi_owned = false
        clear_global_lavfi()
        last_vf_cmd = nil
        vo_spec = nil
        blur_spec = nil
        last_aspect_override = nil
        user_hud_dismissed = false
        reset_track_audio_state()
        if is_pure_audio_track() then
            load_lyrics_for_file()
        else
            lyrics_state = { has_lyrics = false, synced = false, enhanced = false, source = "", lines = {} }
        end
    end

    local vtrack, atrack = resolve_tracks()
    local is_audio = (atrack ~= nil) and (vtrack == nil or vtrack.albumart == true)

    sync_video_keyblock(is_audio)

    if is_audio then
        if user_hud_dismissed then
            return
        end
        if not hud_enabled or not audio_player_mode then
            set_enabled(true, is_preload)
        else
            if not lavfi_owned then
                init_lavfi_master(is_preload)
            end
            sync_audio_vf()
            request_redraw()
        end
    else
        clear_global_lavfi()
        release_audio_layout()
        if hud_enabled and audio_player_mode then
            set_enabled(false, false)
        end
    end
end

local function on_file_loaded()
    local cur_path = mp.get_property("path") or ""
    if cur_path ~= last_loaded_path then
        last_loaded_path = cur_path
        lavfi_owned = false
        clear_global_lavfi()
        last_vf_cmd = nil
        vo_spec = nil
        blur_spec = nil
        last_aspect_override = nil
        user_hud_dismissed = false
        reset_track_audio_state()
    end

    local is_audio = is_pure_audio_track()
    if is_audio and not lyrics_state.has_lyrics then
        load_lyrics_for_file()
    elseif not is_audio then
        lyrics_state = { has_lyrics = false, synced = false, enhanced = false, source = "", lines = {} }
    end

    if hud_enabled and audio_player_mode then
        if not lavfi_owned then
            init_lavfi_master(false)
            sync_audio_vf()
        end
        sync_native_sub_suppression(lyrics_state.has_lyrics and lyrics_visible)
        reschedule_timer()
        request_redraw()
    end
end

mp.add_hook("on_preloaded", 50, function() visualizer_hook(true) end)
mp.observe_property("current-tracks/audio", "native", function() visualizer_hook(false) end)
mp.observe_property("current-tracks/video", "native", function() visualizer_hook(false) end)

mp.register_event("file-loaded", on_file_loaded)
mp.register_event("end-file", function()
    cancel_af_timer()
    last_loaded_path = nil
    lavfi_owned = false
    clear_global_lavfi()
    vo_spec = nil
    blur_spec = nil
    user_hud_dismissed = false
    release_audio_layout()
    sync_video_keyblock(false)
    sync_vis_cycle_key(false)
    set_enabled(false, false)
end)
mp.register_event("shutdown", function()
    cancel_af_timer()
    clear_global_lavfi()
    release_audio_layout()
    sync_video_keyblock(false)
    sync_vis_cycle_key(false)
    sync_native_sub_suppression(false)
end)

-- Keep video functions locked out if triggered externally while on an audio track
local function enforce_video_lock_prop(_, val)
    if is_internal_video_reset or not is_pure_audio_track() then return end
    if val then
        sanitize_video_state()
    end
end

mp.observe_property("user-data/video-monitor-active", "bool", enforce_video_lock_prop)
mp.observe_property("user-data/gpu-monitor-active", "bool", enforce_video_lock_prop)
mp.observe_property("user-data/disc-hud-active", "bool", enforce_video_lock_prop)
mp.observe_property("glsl-shaders", "native", function(_, val)
    if is_internal_video_reset or not is_pure_audio_track() then return end
    if type(val) == "table" and #val > 0 then sanitize_video_state() end
end)
mp.observe_property("vf", "native", function()
    if is_internal_vf or is_internal_video_reset or not is_pure_audio_track() then return end
    if has_foreign_vf() then
        sanitize_video_state()
    end
end)
mp.observe_property("scale", "string", function(_, val)
    if is_internal_video_reset or not is_pure_audio_track() then return end
    if val == "nearest" then sanitize_video_state() end
end)
mp.observe_property("video-zoom", "number", function(_, val)
    if is_internal_video_reset or not is_pure_audio_track() then return end
    if val and val ~= 0 then sanitize_video_state() end
end)
mp.observe_property("video-rotate", "number", function(_, val)
    if is_internal_video_reset or not is_pure_audio_track() then return end
    if val and val ~= 0 then sanitize_video_state() end
end)
mp.observe_property("video-hflip", "bool", function(_, val)
    if is_internal_video_reset or not is_pure_audio_track() then return end
    if val then sanitize_video_state() end
end)
mp.observe_property("deband", "bool", function(_, val)
    if is_internal_video_reset or not is_pure_audio_track() then return end
    if val then sanitize_video_state() end
end)

mp.observe_property("af", "string", function(_, val)
    if is_internal_af then return end
    if not val or val == "" then
        current_dsp_idx  = 1
        current_solo_idx = 1
        current_bass_idx = 1
    end
    request_redraw()
end)

mp.observe_property("pause", "bool", function()
    reschedule_timer()
    request_redraw()
end)

local function on_viewport_change()
    if hud_enabled then
        request_redraw()
    elseif user_hud_dismissed and is_pure_audio_track() then
        update_blur_panscan()
    end
end

mp.observe_property("fullscreen", "bool", on_viewport_change)
mp.observe_property("osd-dimensions", "native", on_viewport_change)
mp.observe_property("volume", "number", request_redraw)
mp.observe_property("mute", "bool", request_redraw)
mp.observe_property("audio-params", "native", request_redraw)
mp.observe_property("audio-out-params", "native", request_redraw)