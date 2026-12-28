-- =========================================================================
-- MPV Modern Bottom Bar & Interactive Controller (V4.0 Unified Suite)
-- NVIDIA Dark Glass Aesthetic, Live Badges & Zero-Conflict Window Dragging
-- Controls: |◀ (Prev), ▶ / ❚❚ (Play), ▶| (Next), Seekbar, Rotate, Flip & Vol
-- Auto-pinned seamlessly beneath sound-monitor.lua during Audio Player mode
-- =========================================================================

local mp = require("mp")
local assdraw = require("mp.assdraw")
-- Shared modules: <config>/script-modules/ (resolved from this script's folder, works in portable_config)
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local util = require("suite-util")

-- Visual Configuration & Styling (Matches suite monitors 1:1)
local cfg = theme.derive({
    autohide_delay  = 2.0,         -- Seconds of mouse inactivity before hiding
})

local overlay = mp.create_osd_overlay("ass-events")
local toast = util.toast
local is_visible = false
local hide_timer = nil
local idle_check_timer = nil

-- Decoupled Render Engine State
local render_pending = false
local is_dragging_seek = false
local is_dragging_vol = false
local is_hover_bar = false
local drag_ratio = 0.0
local last_seek_ratio = -1
local last_seek_time = 0
local last_disp_sec = -1
local last_prog_px = -1
local nav_lock_until = 0
local mouse_x, mouse_y = -1, -1

-- Popup Menu State ("audio" | "sub" | nil)
local active_menu = nil

-- Wheel Scroll Bindings State
local wheel_bound = false

-- Reactive Property Cache (Eliminates per-frame IPC stalls in draw_bar / MOUSE_MOVE)
local cache = {
    d              = nil,
    vf_str         = "",
    shaders        = {},
    flip_on        = false,
    has_film_grain = false,
    shader_kind    = nil,
    has_ds         = false,
    has_vsr        = false,
    has_truehdr    = false,
    fgs_stripped   = false,
    chapters       = {},
    media_title    = "No Media",
    dur            = 0,
    pos            = 0,
    is_paused      = false,
    vol            = 100,
    is_mute        = false,
    cache_secs     = 0,
    scale_prop     = "lanczos",
    rot_deg        = 0,
    hwdec          = "no",
    syn_tag        = nil,
    ds_w           = 0,
    ds_h           = 0,
    ds_pct         = 100,
    badge_str      = "",
    audio_label    = "No Audio",
    sub_label      = "Sub Off",
    audio_pinned   = false,
    aud_pl_rect    = nil,
    was_in_aud_pl  = false,
    clip_active    = false,
    image_active   = false,
    active_disc    = false,
    disc_active    = false,
    disc_force     = false,
    disc_hud       = false,
}

-- Geometry Hitbox Tracking
local bar_layout = {
    x1 = 0, y1 = 0, x2 = 0, y2 = 0,
    sb_x1 = 0, sb_y1 = 0, sb_x2 = 0, sb_y2 = 0,
    btn_prev  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_play  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_next  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_rot_l = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_rot_r = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_hub   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_menu  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_pop   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_back  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_left  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_up    = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_down  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_right = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_ok    = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_d_nav   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_flip    = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_audio   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_sub   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_vol   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    vol_slider = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
}

local menu_layout = {
    x1 = 0, y1 = 0, x2 = 0, y2 = 0,
    items = {}
}

-- Forward declarations
local draw_bar
local rebuild_badges

local function sanitize_ass(str)
    if not str then return "" end
    local s = tostring(str):gsub("[\r\n]+", " "):gsub("{", "("):gsub("}", ")")
    return s:match("^%s*(.-)%s*$") or ""
end

local function point_in_box(x, y, box)
    return box.x2 > box.x1 and x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2
end

local function is_audio_player_pinned()
    return cache.audio_pinned
end

local function is_osc_suppressed()
    return cache.clip_active or cache.image_active or cache.audio_pinned
end

local function is_disc_menu_interactive()
    return cache.disc_force and (not cache.disc_hud)
end

local function in_audio_playlist_rect(x, y)
    local r = cache.aud_pl_rect
    return cache.audio_pinned and r ~= nil and x >= r.x1 and x <= r.x2 and y >= r.y1 and y <= r.y2
end
local function cancel_idle_check()
    if idle_check_timer then
        idle_check_timer:kill()
        idle_check_timer = nil
    end
end

local function set_wheel_bindings(enable)
    if enable and not wheel_bound then
        wheel_bound = true
        mp.add_forced_key_binding("WHEEL_UP", "mbb_wheel_up", function()
            if is_visible and is_hover_bar and not is_osc_suppressed() then
                mp.commandv("add", "volume", 2)
            end
        end)
        mp.add_forced_key_binding("WHEEL_DOWN", "mbb_wheel_down", function()
            if is_visible and is_hover_bar and not is_osc_suppressed() then
                mp.commandv("add", "volume", -2)
            end
        end)
    elseif not enable and wheel_bound then
        wheel_bound = false
        mp.remove_key_binding("mbb_wheel_up")
        mp.remove_key_binding("mbb_wheel_down")
    end
end

-- Direct & Guaranteed Overlay Removal
local function hide_bar()
    cancel_idle_check()
    set_wheel_bindings(false)
    if not is_visible then return end
    is_visible = false
    is_hover_bar = false
    is_dragging_seek = false
    is_dragging_vol = false
    active_menu = nil
    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
    overlay:remove()
end

local function schedule_autohide()
    if is_audio_player_pinned() or is_dragging_seek or is_dragging_vol or active_menu or is_hover_bar then
        return
    end
    if not hide_timer or not hide_timer:is_enabled() then
        hide_timer = mp.add_timeout(cfg.autohide_delay, function()
            if not is_audio_player_pinned() and not is_dragging_seek and not is_dragging_vol and not active_menu and not is_hover_bar then
                hide_bar()
            end
        end)
    end
end

-- Decoupled Render Dispatcher (60fps interactive, 30fps smooth passive seekbar)
local function request_render(delay)
    if not is_visible or is_osc_suppressed() or is_disc_menu_interactive() then
        overlay:remove()
        return
    end
    if render_pending then return end
    render_pending = true
    mp.add_timeout(delay or 0.016, function()
        render_pending = false
        if is_visible and not is_osc_suppressed() and not is_disc_menu_interactive() then
            draw_bar()
        else
            overlay:remove()
        end
    end)
end

-- Format seconds into clean HH:MM:SS or MM:SS
local format_time = util.format_time.auto
local truncate_string = util.truncate_string

-- Parse vf string once whenever vf changes
local function update_vf_cache(val)
    local vf_str = type(val) == "string" and val or (mp.get_property("vf") or "")
    cache.vf_str       = vf_str
    cache.has_ds       = vf_str:find("@downscale", 1, true) ~= nil
    cache.has_vsr      = (vf_str:find("@vsr", 1, true) or vf_str:find("scaling-mode=nvidia", 1, true)) ~= nil
    cache.has_truehdr  = (vf_str:find("@truehdr", 1, true) or vf_str:find("nvidia-true-hdr", 1, true)) ~= nil
    cache.fgs_stripped = (vf_str:find("@filmgrain", 1, true) or vf_str:find("film-grain=no", 1, true)) ~= nil
end

-- Parse glsl-shaders once whenever shader list changes
local function update_shader_cache(list)
    local shaders = type(list) == "table" and list or (mp.get_property_native("glsl-shaders") or {})
    cache.shaders = shaders

    local flip = false
    local grain = false
    local kind = nil
    for _, s in ipairs(shaders) do
        if type(s) == "string" and s:match("%S") then
            if s:find("HFlip", 1, true) then
                flip = true
            elseif s:find("FilmGrain", 1, true) then
                grain = true
            elseif not s:find("CRT", 1, true)
                and not s:find("LCD", 1, true)
                and not s:find("VHS", 1, true)
                and not s:find("RetroDither", 1, true) then
                if not kind then
                    if s:find("NVScaler", 1, true) then kind = "nis"
                    elseif s:find("FSR", 1, true) then kind = "fsr"
                    elseif s:find("SGSR", 1, true) then kind = "sgsr"
                    else kind = "glsl" end
                end
            end
        end
    end
    cache.flip_on = flip
    cache.has_film_grain = grain
    cache.shader_kind = kind
end

-- Format audio channels cleanly
local function format_channels(ch)
    if not ch then return "Stereo 2.0" end
    local s = tostring(ch):lower()
    if ch == 8 or s:find("7.1") or s:find("8ch") or s:find("octagonal") then
        return "7.1"
    elseif ch == 6 or s:find("5.1") or s:find("6ch") or s:find("hexagonal") then
        return "5.1"
    elseif ch == 2 or s:find("stereo") or s:find("2ch") then
        return "Stereo 2.0"
    elseif ch == 1 or s:find("mono") or s:find("1ch") then
        return "Mono 1.0"
    end
    return s
end

-- Refresh cached audio track label
local function refresh_audio_label()
    local atrack = mp.get_property_native("current-tracks/audio")
    if not atrack then
        cache.audio_label = "No Audio"
        return
    end
    local ch = atrack["audio-channels"] or atrack.demux_channel_count or mp.get_property("audio-params/channels")
    local ch_str = format_channels(ch)
    local lang = (atrack.lang or ""):match("^%s*(.-)%s*$"):upper()
    if lang == "UND" or lang == "UNK" or lang == "UNKNOWN" then lang = "" end
    cache.audio_label = sanitize_ass(truncate_string((lang ~= "") and (lang .. " • " .. ch_str) or ch_str, 26))
end

-- Refresh cached subtitle track label
local function refresh_sub_label()
    local subtrack = mp.get_property_native("current-tracks/sub")
    local sid = mp.get_property("sid")
    if not subtrack or sid == "no" or sid == nil then
        cache.sub_label = "Sub Off"
        return
    end
    local lang = (subtrack.lang or ""):match("^%s*(.-)%s*$"):upper()
    if lang == "UND" or lang == "UNK" or lang == "UNKNOWN" then lang = "" end
    local title = (subtrack.title or ""):match("^%s*(.-)%s*$")
    if subtrack.forced and not title:lower():find("forced") then
        title = (title ~= "") and (title .. " (Forced)") or "Forced"
    end
    local out
    if lang ~= "" then
        out = (title ~= "") and (lang .. " • " .. title) or lang
    else
        out = (title ~= "") and title or ("Sub " .. tostring(subtrack.id or 1))
    end
    cache.sub_label = sanitize_ass(truncate_string(out, 26))
end

local DYNAMIC_RANGE_BADGES = {
    truehdr = { "RTX TRUE HDR", "color_green" },
    pq      = { "HDR10 (PQ)",   "color_cyan" },
    hlg     = { "HDR (HLG)",    "color_cyan" },
    bt2020  = { "BT.2020",      "color_cyan" },
    sdr     = { "SDR",          "color_gray" },
}

local UPSCALER_BADGES = {
    vsr  = { "RTX VSR", "color_green" },
    nis  = { "NIS",     "color_cyan" },
    fsr  = { "FSR 1.0", "color_cyan" },
    sgsr = { "SGSR",    "color_cyan" },
    glsl = { "GLSL",    "color_cyan" },
}

-- Rebuild telemetry badge string only when an underlying property changes
rebuild_badges = function()
    if cache.audio_pinned then
        local sr = mp.get_property_number("audio-params/samplerate", 0)
        local sr_tag = (sr > 0) and string.format("%.1f kHz", sr / 1000) or "AUDIO"
        cache.badge_str = string.format("{\\c&H%s&}[%s]", cfg.color_cyan, sr_tag)
        return
    end

    local badge_parts = {}

    local vtrack = mp.get_property_native("current-tracks/video")
    if vtrack and not vtrack.albumart then
        local src_w = mp.get_property_number("video-params/w", 0)
        local src_h = mp.get_property_number("video-params/h", 0)
        if src_w <= 0 or src_h <= 0 then
            src_w = mp.get_property_number("width", 0)
            src_h = mp.get_property_number("height", 0)
        end
        if src_w > 0 and src_h > 0 then
            local eff_w = (cache.has_ds and cache.ds_w > 0) and cache.ds_w or src_w
            local eff_h = (cache.has_ds and cache.ds_h > 0) and cache.ds_h or src_h
            local vop = mp.get_property_native("video-out-params")
            local vop_w = (vop and vop.w) and vop.w or eff_w
            local vop_h = (vop and vop.h) and vop.h or eff_h

            local out_w, out_h = eff_w, eff_h
            if cache.has_vsr and vop_h > (eff_h + 10) then
                out_w, out_h = vop_w, vop_h
            elseif cache.shader_kind and cache.d and cache.d.w and cache.d.w > 0 then
                local vid_w = cache.d.w - (cache.d.ml or 0) - (cache.d.mr or 0)
                local scale_factor = vid_w / eff_w
                if scale_factor > 1.05 then
                    out_w = math.floor(eff_w * scale_factor + 0.5)
                    out_h = math.floor(eff_h * scale_factor + 0.5)
                end
            end

            local res_tag, res_col
            if out_h > (eff_h + 10) then
                if math.abs(out_h - 2160) <= 25 then
                    out_h = 2160
                    out_w = math.floor(2160 * (eff_w / eff_h) + 0.5)
                elseif math.abs(out_h - 1440) <= 20 then
                    out_h = 1440
                    out_w = math.floor(1440 * (eff_w / eff_h) + 0.5)
                elseif math.abs(out_h - 1080) <= 15 then
                    out_h = 1080
                    out_w = math.floor(1080 * (eff_w / eff_h) + 0.5)
                end
                res_tag, res_col = string.format("%dx%d -> %dx%d", eff_w, eff_h, out_w, out_h), cfg.color_green
            elseif cache.has_ds and cache.ds_w > 0 and cache.ds_h > 0 then
                res_tag, res_col = string.format("%dx%d -> %dx%d", src_w, src_h, cache.ds_w, cache.ds_h), cfg.color_yellow
            else
                res_tag, res_col = string.format("%dx%d", src_w, src_h), cfg.color_cyan
            end
            table.insert(badge_parts, string.format("{\\c&H%s&}[%s]", res_col, res_tag))
        end

        if cache.has_ds then
            table.insert(badge_parts, string.format("{\\c&H%s&}[DS %d%%]", cfg.color_yellow, cache.ds_pct))
        end
    end

    if cache.rot_deg ~= 0 then
        table.insert(badge_parts, string.format("{\\c&H%s&}[ROT %d°]", cfg.color_yellow, cache.rot_deg))
    end
    if cache.flip_on then
        table.insert(badge_parts, string.format("{\\c&H%s&}[FLIP]", cfg.color_green))
    end

    local hw_on = (cache.hwdec ~= "" and cache.hwdec ~= "no")
    table.insert(badge_parts, string.format("{\\c&H%s&}[%s]", hw_on and cfg.color_green or cfg.color_gray, hw_on and "HW" or "SW"))

    if cache.fgs_stripped then
        table.insert(badge_parts, string.format("{\\c&H%s&}[AV1 FGS OFF]", cfg.color_yellow))
    end
    if cache.has_film_grain and type(cache.syn_tag) == "string" and cache.syn_tag ~= "" and cache.syn_tag ~= "OFF" then
        table.insert(badge_parts, string.format("{\\c&H%s&}[GPU GRAIN %s]", cfg.color_green, sanitize_ass(cache.syn_tag:upper())))
    end

    local u_kind = cache.has_vsr and "vsr" or cache.shader_kind
    local u_entry = UPSCALER_BADGES[u_kind or ""]
    if u_entry then
        table.insert(badge_parts, string.format("{\\c&H%s&}[%s]", cfg[u_entry[2]], u_entry[1]))
    else
        table.insert(badge_parts, string.format("{\\c&H%s&}[%s]", cfg.color_gray, (cache.scale_prop or "LANCZOS"):upper()))
    end

    local dr_kind = "sdr"
    if cache.has_truehdr then
        dr_kind = "truehdr"
    else
        local gamma = mp.get_property("video-params/gamma") or ""
        local sig_peak = mp.get_property_number("video-params/sig-peak", 1.0)
        local colormatrix = mp.get_property("video-params/colormatrix") or ""
        if gamma == "pq" then dr_kind = "pq"
        elseif gamma == "hlg" then dr_kind = "hlg"
        elseif sig_peak > 1.05 or colormatrix:find("bt.2020") then dr_kind = "bt2020" end
    end
    local dr_entry = DYNAMIC_RANGE_BADGES[dr_kind]
    table.insert(badge_parts, string.format("{\\c&H%s&}[%s]", cfg[dr_entry[2]], dr_entry[1]))

    cache.badge_str = table.concat(badge_parts, "   ")
end

-- Coalesced rebuilds eliminate 10-15x observer storms on file-loaded / vf updates
local schedule_badge_rebuild = util.coalesce(function()
    rebuild_badges()
    if is_visible then request_render() end
end)

local schedule_track_labels = util.coalesce(function()
    refresh_audio_label()
    refresh_sub_label()
    if is_visible then request_render() end
end)

-- Find chapter name at given timestamp (uses cached chapter list)
local function get_chapter_title_at(time_sec)
    local chapters = cache.chapters
    if not chapters or #chapters == 0 then return nil end
    local current_title = nil
    for _, ch in ipairs(chapters) do
        if ch.time and ch.time <= time_sec then
            current_title = ch.title
        else
            break
        end
    end
    return current_title
end

local function refresh_all_caches()
    cache.d            = mp.get_property_native("osd-dimensions")
    cache.chapters     = mp.get_property_native("chapter-list") or {}
    cache.media_title  = sanitize_ass(truncate_string(mp.get_property("media-title") or mp.get_property("filename/no-ext") or "No Media", 42))
    cache.dur          = mp.get_property_number("duration", 0)
    cache.pos          = mp.get_property_number("time-pos", 0)
    cache.is_paused    = mp.get_property_bool("pause", false)
    cache.vol          = mp.get_property_number("volume", 100)
    cache.is_mute      = mp.get_property_bool("mute", false)
    cache.cache_secs   = mp.get_property_number("demuxer-cache-duration", 0)
    cache.scale_prop   = mp.get_property("scale") or "lanczos"
    cache.rot_deg      = mp.get_property_number("video-rotate", 0) or 0
    cache.hwdec        = mp.get_property("hwdec-current") or "no"
    cache.syn_tag      = mp.get_property_native("user-data/film-grain-tag")
    cache.ds_w         = mp.get_property_number("user-data/downscale-w", 0)
    cache.ds_h         = mp.get_property_number("user-data/downscale-h", 0)
    cache.ds_pct       = mp.get_property_number("user-data/downscale-pct", 100)
    cache.audio_pinned = mp.get_property_native("user-data/audio-player-active") == true
    cache.clip_active  = mp.get_property_native("user-data/clip-maker-active") == true
    cache.image_active = mp.get_property_native("user-data/image-viewer-active") == true
    local cur_path_l   = (mp.get_property("path") or ""):lower()
    local disc_raw     = mp.get_property_native("disc-menu-active")
    cache.disc_active  = (disc_raw == true or disc_raw == "yes")
    cache.active_disc  = (
        cache.disc_active
        or cur_path_l:match("^bd://") ~= nil
        or cur_path_l:match("^bluray://") ~= nil
        or cur_path_l:match("^dvd://") ~= nil
        or cur_path_l:match("^dvdnav://") ~= nil
        or cur_path_l:match("^dvda://") ~= nil
        or cur_path_l:match("%.iso$") ~= nil
    )
    cache.disc_force   = mp.get_property_native("user-data/disc-menu-force") == true
    cache.disc_hud     = mp.get_property_native("user-data/disc-hud-active") == true

    update_vf_cache()
    update_shader_cache()
    refresh_audio_label()
    refresh_sub_label()
    rebuild_badges()
end

-- =========================================================================
-- Render Loop Engine (Zero heavy IPC calls inside draw_bar!)
-- =========================================================================

draw_bar = function()
    if not is_visible or is_osc_suppressed() or is_disc_menu_interactive() then
        overlay:remove()
        return
    end

    local d = cache.d
    if not d or d.w == 0 or d.h == 0 then
        d = mp.get_property_native("osd-dimensions")
        cache.d = d
        if not d or d.w == 0 or d.h == 0 then return end
    end

    overlay.res_x = d.w
    overlay.res_y = d.h
    local scale = math.max(0.62, math.min(d.h / 1080, d.w / 1440)) * (cfg.ui_scale or 1.0)
    local is_narrow = (d.w < 760) or (d.w < d.h)
    if is_narrow then
        scale = math.min(scale, math.max(0.74, d.w / 490))
    end

    local pad_x = math.floor((is_narrow and 14 or 20) * scale)
    local margin_x = math.floor((is_narrow and 12 or 24) * scale)
    local margin_bottom = math.floor((is_narrow and 12 or 18) * scale)

    local bar_w = d.w - (margin_x * 2)
    local bar_h = math.floor((is_narrow and 68 or 74) * scale)
    local is_narrow_bar = (bar_w < math.floor(660 * scale))

    local x1 = margin_x
    local x2 = x1 + bar_w
    local y2 = d.h - margin_bottom
    local y1 = y2 - bar_h

    bar_layout.x1, bar_layout.y1 = x1, y1
    bar_layout.x2, bar_layout.y2 = x2, y2

    local ass = assdraw.ass_new()

    -- 1. Outer Translucent Glass Container
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H%s&}", cfg.bg_alpha))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(x1, y1, x2, y2, 8 * scale)
    ass:draw_stop()

    -- 2. Top Accent Border (NVIDIA Green)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H10&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(x1, y1, x2, y1 + math.max(2, math.floor(2.5 * scale)))
    ass:draw_stop()

    -- Media Title & Telemetry Header Row
    local title_fs = math.floor(11.5 * scale)
    local info_y = y1 + math.floor(10 * scale)

    local d_rad = math.max(3, math.floor(3 * scale))
    local d_cx = x1 + pad_x + d_rad
    local d_cy = info_y + math.floor(title_fs * 0.55)

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:move_to(d_cx, d_cy - d_rad)
    ass:line_to(d_cx + d_rad, d_cy)
    ass:line_to(d_cx, d_cy + d_rad)
    ass:line_to(d_cx - d_rad, d_cy)
    ass:draw_stop()

    local disp_title = is_narrow_bar and truncate_string(cache.media_title, 22) or cache.media_title
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        d_cx + d_rad + math.floor(6 * scale), info_y, cfg.font_face, title_fs, cfg.color_white, disp_title))

    ass:new_event()
    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord1\\3c&H000000&\\shad1}%s",
        x2 - pad_x, info_y, cfg.font_face, math.floor(10 * scale), cache.badge_str))

    -- 3. Interactive Seekbar Geometry
    local sb_x1 = x1 + pad_x
    local sb_x2 = x2 - pad_x
    local sb_h = math.max(4, math.floor(5 * scale))
    local sb_y1 = y1 + math.floor(32 * scale)
    local sb_y2 = sb_y1 + sb_h

    bar_layout.sb_x1, bar_layout.sb_y1 = sb_x1, sb_y1
    bar_layout.sb_x2, bar_layout.sb_y2 = sb_x2, sb_y2

    local pos = cache.pos
    local dur = cache.dur
    local effective_ratio = is_dragging_seek and drag_ratio or ((dur > 0) and math.min(1.0, math.max(0.0, pos / dur)) or 0)

    -- Background Track
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H80&}", cfg.color_dark_box))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(sb_x1, sb_y1, sb_x2, sb_y2, 2 * scale)
    ass:draw_stop()

    -- Cache Ahead Buffer Line (Cyan)
    local cache_secs = cache.cache_secs
    if dur > 0 and cache_secs > 0 and not is_dragging_seek then
        local cache_prog = math.min(1.0, (pos + cache_secs) / dur)
        local cache_x = sb_x1 + math.floor((sb_x2 - sb_x1) * cache_prog)
        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&HB0&}", cfg.color_cyan))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(sb_x1, sb_y1, cache_x, sb_y2, 2 * scale)
        ass:draw_stop()
    end

    -- Active Progress Line (NVIDIA Green, smooth sub-pixel position)
    local cur_prog_x = sb_x1 + ((sb_x2 - sb_x1) * effective_ratio)
    last_prog_px = math.floor(cur_prog_x + 0.5)
    if cur_prog_x > sb_x1 then
        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_green))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(sb_x1, sb_y1, cur_prog_x, sb_y2, 2 * scale)
        ass:draw_stop()
    end

    -- Seek Handle Knob
    local handle_r = math.floor(4.5 * scale)
    local handle_cy = math.floor((sb_y1 + sb_y2) / 2)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_white))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(cur_prog_x - handle_r, handle_cy - handle_r, cur_prog_x + handle_r, handle_cy + handle_r, handle_r)
    ass:draw_stop()

    -- Chapter Markers
    local chapters = cache.chapters
    if dur > 0 and #chapters > 0 then
        for _, ch in ipairs(chapters) do
            if ch.time and ch.time > 0 and ch.time < dur then
                local ch_x = sb_x1 + math.floor((sb_x2 - sb_x1) * (ch.time / dur))
                ass:new_event()
                ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H30&}", cfg.color_white))
                ass:pos(0, 0)
                ass:draw_start()
                ass:rect_cw(ch_x - 1, sb_y1 - 1, ch_x + 1, sb_y2 + 1)
                ass:draw_stop()
            end
        end
    end

    -- 4. Playback Controls & Status Row
    local ctrl_y = y1 + math.floor(46 * scale)
    local ctrl_h = math.floor(22 * scale)
    local is_paused = cache.is_paused
    local play_symbol = is_paused and "▶" or "❚❚"
    local play_col = is_paused and cfg.color_yellow or cfg.color_green

    local btn_w = math.floor(22 * scale)
    local btn_gap = math.floor(6 * scale)

    -- 4a. Previous Track Button (|◀)
    bar_layout.btn_prev.x1 = sb_x1
    bar_layout.btn_prev.y1 = ctrl_y
    bar_layout.btn_prev.x2 = sb_x1 + btn_w
    bar_layout.btn_prev.y2 = ctrl_y + ctrl_h

    local prev_col = point_in_box(mouse_x, mouse_y, bar_layout.btn_prev) and cfg.color_cyan or cfg.color_white
    ass:new_event()
    ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}|◀",
        bar_layout.btn_prev.x1 + math.floor(btn_w / 2), ctrl_y + math.floor(ctrl_h / 2), cfg.font_face, math.floor(12 * scale), prev_col))

    -- 4b. Play/Pause Button
    bar_layout.btn_play.x1 = bar_layout.btn_prev.x2 + btn_gap
    bar_layout.btn_play.y1 = ctrl_y
    bar_layout.btn_play.x2 = bar_layout.btn_play.x1 + btn_w
    bar_layout.btn_play.y2 = ctrl_y + ctrl_h

    local effective_play_col = point_in_box(mouse_x, mouse_y, bar_layout.btn_play) and cfg.color_cyan or play_col
    ass:new_event()
    ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        bar_layout.btn_play.x1 + math.floor(btn_w / 2), ctrl_y + math.floor(ctrl_h / 2), cfg.font_face, math.floor(13 * scale), effective_play_col, play_symbol))

    -- 4c. Next Track Button (▶|)
    bar_layout.btn_next.x1 = bar_layout.btn_play.x2 + btn_gap
    bar_layout.btn_next.y1 = ctrl_y
    bar_layout.btn_next.x2 = bar_layout.btn_next.x1 + btn_w
    bar_layout.btn_next.y2 = ctrl_y + ctrl_h

    local next_col = point_in_box(mouse_x, mouse_y, bar_layout.btn_next) and cfg.color_cyan or cfg.color_white
    ass:new_event()
    ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}▶|",
        bar_layout.btn_next.x1 + math.floor(btn_w / 2), ctrl_y + math.floor(ctrl_h / 2), cfg.font_face, math.floor(12 * scale), next_col))

    -- 4d. Real-time Timestamps
    local display_time = is_dragging_seek and (effective_ratio * dur) or pos
    local time_str = string.format("%s / %s", format_time(display_time), format_time(dur))
    if dur > 0 and not is_narrow_bar then
        time_str = time_str .. string.format("  {\\c&H%s&}[-%s]{\\c&H%s&}", cfg.color_gray, format_time(dur - display_time), cfg.color_cyan)
    end

    local time_x = bar_layout.btn_next.x2 + math.floor(14 * scale)
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        time_x, ctrl_y + math.floor(1 * scale), cfg.font_face, math.floor(11.5 * scale), cfg.color_cyan, time_str))

    local left_end_x = time_x + math.floor(((dur >= 3600) and 215 or 185) * scale)

    -- Right Controls: Clickable Volume Slider, Track Selectors & Video Transform Pills
    local vol = cache.vol
    local is_mute = cache.is_mute
    local vol_col = is_mute and cfg.color_red or cfg.color_yellow
    local vol_str = is_narrow_bar
        and (is_mute and "MUTE" or string.format("%d%%", math.floor(vol + 0.5)))
        or  (is_mute and "[MUTED]" or string.format("VOL %d%%", math.floor(vol + 0.5)))

    local vs_w = math.floor((is_narrow_bar and 44 or 62) * scale)
    local vs_h = math.max(3, math.floor(4.5 * scale))
    local vs_x2 = sb_x2
    local vs_x1 = vs_x2 - vs_w
    local vs_y1 = ctrl_y + math.floor(8 * scale)
    local vs_y2 = vs_y1 + vs_h

    bar_layout.vol_slider.x1 = vs_x1
    bar_layout.vol_slider.x2 = vs_x2
    bar_layout.vol_slider.y1 = vs_y1 - math.floor(8 * scale)
    bar_layout.vol_slider.y2 = vs_y2 + math.floor(8 * scale)

    local vt_w = math.floor((is_narrow_bar and 38 or 64) * scale)
    local vt_x2 = vs_x1 - math.floor(6 * scale)
    local vt_x1 = vt_x2 - vt_w
    bar_layout.btn_vol.x1 = vt_x1
    bar_layout.btn_vol.x2 = vt_x2
    bar_layout.btn_vol.y1 = ctrl_y
    bar_layout.btn_vol.y2 = ctrl_y + ctrl_h

    local is_hover_vol = point_in_box(mouse_x, mouse_y, bar_layout.btn_vol)
    ass:new_event()
    ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        vt_x1 + math.floor(vt_w / 2), ctrl_y + math.floor(10 * scale), cfg.font_face, math.floor(10.5 * scale), is_hover_vol and cfg.color_cyan or vol_col, vol_str))

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H80&}", cfg.color_dark_box))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(vs_x1, vs_y1, vs_x2, vs_y2, 2 * scale)
    ass:draw_stop()

    local vol_ratio = math.max(0.0, math.min(1.0, (is_mute and 0 or vol) / 100))
    local cur_vol_x = vs_x1 + math.floor((vs_x2 - vs_x1) * vol_ratio)
    if cur_vol_x > vs_x1 then
        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", is_mute and cfg.color_red or cfg.color_yellow))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(vs_x1, vs_y1, cur_vol_x, vs_y2, 2 * scale)
        ass:draw_stop()
    end

    local v_knob_r = math.floor(3.5 * scale)
    local v_knob_cy = math.floor((vs_y1 + vs_y2) / 2)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_white))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(cur_vol_x - v_knob_r, v_knob_cy - v_knob_r, cur_vol_x + v_knob_r, v_knob_cy + v_knob_r, v_knob_r)
    ass:draw_stop()

    local audio_label = is_narrow_bar and truncate_string(cache.audio_label, 12) or cache.audio_label
    local sub_label   = is_narrow_bar and truncate_string(cache.sub_label, 10) or cache.sub_label
    local show_sub_btn = not (is_narrow_bar and cache.audio_pinned and cache.sub_label == "Sub Off")

    local sub_btn_w = show_sub_btn and math.max(math.floor((is_narrow_bar and 52 or 70) * scale), math.floor((#sub_label * 6.2 + 14) * scale)) or 0
    if show_sub_btn then
        bar_layout.btn_sub.x2 = vt_x1 - math.floor(8 * scale)
        bar_layout.btn_sub.x1 = bar_layout.btn_sub.x2 - sub_btn_w
        bar_layout.btn_sub.y1 = ctrl_y
        bar_layout.btn_sub.y2 = ctrl_y + ctrl_h
    else
        bar_layout.btn_sub = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
    end

    local audio_btn_w = math.max(math.floor((is_narrow_bar and 52 or 75) * scale), math.floor((#audio_label * 6.2 + 14) * scale))
    bar_layout.btn_audio.x2 = show_sub_btn and (bar_layout.btn_sub.x1 - math.floor(6 * scale)) or (vt_x1 - math.floor(8 * scale))
    bar_layout.btn_audio.x1 = bar_layout.btn_audio.x2 - audio_btn_w
    bar_layout.btn_audio.y1 = ctrl_y
    bar_layout.btn_audio.y2 = ctrl_y + ctrl_h

    local sub_btn_col   = point_in_box(mouse_x, mouse_y, bar_layout.btn_sub) and cfg.color_cyan or ((active_menu == "sub") and cfg.color_green or cfg.color_white)
    local audio_btn_col = point_in_box(mouse_x, mouse_y, bar_layout.btn_audio) and cfg.color_cyan or ((active_menu == "audio") and cfg.color_green or cfg.color_white)

    if show_sub_btn then
        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}[%s]",
            bar_layout.btn_sub.x1 + math.floor(sub_btn_w / 2), ctrl_y + math.floor(10 * scale), cfg.font_face, math.floor(10 * scale), sub_btn_col, sub_label))
    end

    ass:new_event()
    ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        bar_layout.btn_audio.x1 + math.floor(audio_btn_w / 2), ctrl_y + math.floor(10 * scale), cfg.font_face, math.floor(10 * scale), audio_btn_col, audio_label))

    -- Video Transform Pills: [-90°], [+90°], [FLIP]
    local pill_h = math.floor(20 * scale)
    local pill_y1 = ctrl_y
    local pill_y2 = pill_y1 + pill_h
    local pill_gap = math.floor(6 * scale)
    local flip_w = math.floor(44 * scale)
    local rot_w  = math.floor(46 * scale)
    local needed_w = flip_w + (rot_w * 2) + (pill_gap * 3) + math.floor(14 * scale)

    local function draw_pill_btn(box, bx2, bw, label, is_active, active_col)
        box.x2 = bx2
        box.x1 = bx2 - bw
        box.y1 = pill_y1
        box.y2 = pill_y2

        local hov = point_in_box(mouse_x, mouse_y, box)
        local bg_alpha = hov and "55" or (is_active and "85" or "B5")
        local bg_col   = is_active and active_col or cfg.color_dark_box
        local txt_col  = hov and cfg.color_cyan or (is_active and cfg.color_white or cfg.color_gray)

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", bg_col, bg_alpha))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(box.x1, box.y1, box.x2, box.y2, 4 * scale)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
            box.x1 + math.floor(bw * 0.5), pill_y1 + math.floor(pill_h * 0.5), cfg.font_face, math.floor(9.5 * scale), txt_col, label))
        return box.x1
    end

    local function clear_disc_pills()
        local z = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_hub   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_menu  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_pop   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_back  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_left  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_up    = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_down  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_right = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_ok    = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_d_nav   = z
    end

    local show_disc_strip = (not is_audio_player_pinned()) and (cache.active_disc or cache.disc_active or cache.disc_force)
    local avail_mid = bar_layout.btn_audio.x1 - left_end_x

    if show_disc_strip then
        bar_layout.btn_flip  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_rot_r = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_rot_l = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        clear_disc_pills()

        local dgap    = math.floor(4 * scale)
        local grp_gap = math.floor(10 * scale)
        local w_hub   = math.floor(36 * scale)
        local w_menu  = math.floor(44 * scale)
        local w_pop   = math.floor(36 * scale)
        local w_back  = math.floor(42 * scale)
        local w_arr   = math.floor(24 * scale)
        local w_ok    = math.floor(32 * scale)
        local w_nav   = math.floor(38 * scale)

        local full_w = w_hub + w_menu + w_pop + w_back + (w_arr * 4) + w_ok + w_nav + (dgap * 7) + (grp_gap * 2) + math.floor(16 * scale)
        local mini_w = w_hub + w_menu + w_pop + w_nav + (dgap * 3) + math.floor(16 * scale)

        local rx = bar_layout.btn_audio.x1 - math.floor(10 * scale)
        local nav_active = cache.disc_force or cache.disc_active
        local nav_col = cache.disc_force and cfg.color_green or cfg.color_cyan

        if avail_mid >= full_w then
            rx = draw_pill_btn(bar_layout.btn_d_nav,   rx, w_nav,  "NAV",            nav_active,        nav_col)        - grp_gap
            rx = draw_pill_btn(bar_layout.btn_d_ok,    rx, w_ok,   "OK",             cache.disc_active, cfg.color_green) - dgap
            rx = draw_pill_btn(bar_layout.btn_d_right, rx, w_arr,  "\226\150\182",   false,             cfg.color_cyan)  - dgap
            rx = draw_pill_btn(bar_layout.btn_d_down,  rx, w_arr,  "\226\150\188",   false,             cfg.color_cyan)  - dgap
            rx = draw_pill_btn(bar_layout.btn_d_up,    rx, w_arr,  "\226\150\178",   false,             cfg.color_cyan)  - dgap
            rx = draw_pill_btn(bar_layout.btn_d_left,  rx, w_arr,  "\226\151\128",   false,             cfg.color_cyan)  - grp_gap
            rx = draw_pill_btn(bar_layout.btn_d_back,  rx, w_back, "BACK",           false,             cfg.color_yellow) - dgap
            rx = draw_pill_btn(bar_layout.btn_d_pop,   rx, w_pop,  "POP",            false,             cfg.color_cyan)  - dgap
            rx = draw_pill_btn(bar_layout.btn_d_menu,  rx, w_menu, "MENU",           cache.disc_active, cfg.color_cyan)  - dgap
            draw_pill_btn(     bar_layout.btn_d_hub,   rx, w_hub,  "HUB",            false,             cfg.color_white)
        elseif avail_mid >= mini_w then
            rx = draw_pill_btn(bar_layout.btn_d_nav,   rx, w_nav,  "NAV",            nav_active,        nav_col)       - dgap
            rx = draw_pill_btn(bar_layout.btn_d_pop,   rx, w_pop,  "POP",            false,             cfg.color_cyan)  - dgap
            rx = draw_pill_btn(bar_layout.btn_d_menu,  rx, w_menu, "MENU",           cache.disc_active, cfg.color_cyan)  - dgap
            draw_pill_btn(     bar_layout.btn_d_hub,   rx, w_hub,  "HUB",            false,             cfg.color_white)
        end
    elseif not is_audio_player_pinned() and avail_mid >= needed_w then
        clear_disc_pills()
        local rx = bar_layout.btn_audio.x1 - math.floor(10 * scale)
        rx = draw_pill_btn(bar_layout.btn_flip,  rx, flip_w, "FLIP",        cache.flip_on,      cfg.color_green)  - pill_gap
        rx = draw_pill_btn(bar_layout.btn_rot_r, rx, rot_w,  "+90\194\176", cache.rot_deg ~= 0, cfg.color_yellow) - pill_gap
        draw_pill_btn(     bar_layout.btn_rot_l, rx, rot_w,  "-90\194\176", false,              cfg.color_yellow)
    else
        clear_disc_pills()
        bar_layout.btn_flip  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_rot_r = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
        bar_layout.btn_rot_l = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
    end

    -- 5. Floating Tooltip Tag above Seekbar
    local is_hover_sb = (mouse_x >= sb_x1 and mouse_x <= sb_x2 and mouse_y >= (sb_y1 - math.floor(14 * scale)) and mouse_y <= (sb_y2 + math.floor(14 * scale)))
    if (is_hover_sb or is_dragging_seek) and dur > 0 and not active_menu then
        local target_ratio = is_dragging_seek and drag_ratio or math.max(0.0, math.min(1.0, (mouse_x - sb_x1) / (sb_x2 - sb_x1)))
        local hover_time = target_ratio * dur
        local tip_str = format_time(hover_time)

        local chapter_title = get_chapter_title_at(hover_time)
        if chapter_title and chapter_title ~= "" then
            tip_str = tip_str .. " • " .. sanitize_ass(truncate_string(chapter_title, 22))
        end

        local tip_w = math.floor((#tip_str * 6.5 + 20) * scale)
        local tip_h = math.floor(20 * scale)
        local tip_x1 = math.max(sb_x1, math.min(sb_x2 - tip_w, (sb_x1 + math.floor((sb_x2 - sb_x1) * target_ratio)) - math.floor(tip_w / 2)))
        local tip_x2 = tip_x1 + tip_w
        local tip_y2 = sb_y1 - math.floor(8 * scale)
        local tip_y1 = tip_y2 - tip_h

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H%s&}", cfg.bg_alpha))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(tip_x1, tip_y1, tip_x2, tip_y2, 4 * scale)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H20&}", cfg.color_green))
        ass:pos(0, 0)
        ass:draw_start()
        ass:rect_cw(tip_x1, tip_y1, tip_x2, tip_y1 + 1)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
            tip_x1 + math.floor(tip_w / 2), tip_y1 + math.floor(tip_h / 2), cfg.font_face, math.floor(9.5 * scale), cfg.color_green, tip_str))
    end

    -- 6. Interactive Popup Menu (Audio / Subtitles Track Selector)
    menu_layout.items = {}
    if active_menu then
        local track_type = active_menu
        local menu_title = (track_type == "audio") and "SELECT AUDIO TRACK" or "SELECT SUBTITLE TRACK"
        local current_track = mp.get_property_native("current-tracks/" .. track_type)
        local current_id = current_track and current_track.id or "no"

        local raw_tracks = mp.get_property_native("track-list") or {}
        local track_items = {}

        if track_type == "sub" then
            table.insert(track_items, {
                id = "no",
                label = "Off / Disabled",
                is_active = (current_id == "no" or current_id == nil)
            })
        end

        for _, t in ipairs(raw_tracks) do
            if t.type == track_type then
                local lang = (t.lang and t.lang ~= "") and t.lang:upper() or ""
                if lang == "UND" or lang == "UNK" then lang = "" end

                local title = t.title or ""
                local codec = (t.codec and t.codec ~= "") and t.codec:upper() or ""
                local details = {}

                if track_type == "audio" then
                    local ch = format_channels(t["audio-channels"] or t.demux_channel_count)
                    if ch ~= "" then table.insert(details, ch) end
                    if codec ~= "" then table.insert(details, codec) end
                elseif track_type == "sub" then
                    if t.forced then table.insert(details, "Forced") end
                    if codec ~= "" then table.insert(details, codec) end
                end

                local detail_str = (#details > 0) and (" (" .. table.concat(details, " • ") .. ")") or ""
                local full_label
                if lang ~= "" then
                    full_label = (title ~= "") and (lang .. " • " .. title .. detail_str) or (lang .. detail_str)
                else
                    full_label = (title ~= "") and (title .. detail_str) or ((#details > 0) and table.concat(details, " • ") or ("Track " .. tostring(t.id)))
                end

                table.insert(track_items, {
                    id = t.id,
                    label = full_label,
                    is_active = (current_id == t.id)
                })
            end
        end

        local item_h = math.floor(22 * scale)
        local header_h = math.floor(30 * scale)
        local menu_pad = math.floor(12 * scale)
        local menu_w = math.min(d.w - (margin_x * 2), math.floor(340 * scale))
        local menu_h = header_h + (#track_items * item_h) + (menu_pad * 2)

        local anchor_btn = (track_type == "audio") and bar_layout.btn_audio or bar_layout.btn_sub
        local mx2 = math.min(d.w - margin_x, math.max(margin_x + menu_w, anchor_btn.x2 + math.floor(110 * scale)))
        local mx1 = mx2 - menu_w
        local my2 = y1 - math.floor(8 * scale)
        local my1 = my2 - menu_h

        menu_layout.x1, menu_layout.y1 = mx1, my1
        menu_layout.x2, menu_layout.y2 = mx2, my2

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H%s&}", cfg.bg_alpha))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(mx1, my1, mx2, my2, 6 * scale)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H10&}", cfg.color_green))
        ass:pos(0, 0)
        ass:draw_start()
        ass:rect_cw(mx1, my1, mx2, my1 + math.max(2, math.floor(2.5 * scale)))
        ass:draw_stop()

        local m_cur_y = my1 + menu_pad
        ass:new_event()
        ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
            mx1 + menu_pad, m_cur_y, cfg.font_face, math.floor(11 * scale), cfg.color_green, menu_title))

        m_cur_y = m_cur_y + math.floor(16 * scale)
        ass:new_event()
        ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HD0&}")
        ass:pos(0, 0)
        ass:draw_start()
        ass:rect_cw(mx1 + menu_pad, m_cur_y, mx2 - menu_pad, m_cur_y + 1)
        ass:draw_stop()

        m_cur_y = m_cur_y + math.floor(6 * scale)

        for _, item in ipairs(track_items) do
            local iy1 = m_cur_y
            local iy2 = iy1 + item_h
            local is_hover = (mouse_x >= mx1 and mouse_x <= mx2 and mouse_y >= iy1 and mouse_y <= iy2)

            table.insert(menu_layout.items, {
                id = item.id,
                x1 = mx1, y1 = iy1, x2 = mx2, y2 = iy2
            })

            if is_hover then
                ass:new_event()
                ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H60&}", cfg.color_dark_box))
                ass:pos(0, 0)
                ass:draw_start()
                ass:round_rect_cw(mx1 + math.floor(4 * scale), iy1, mx2 - math.floor(4 * scale), iy2, 3 * scale)
                ass:draw_stop()
            end

            local bullet = item.is_active and "● " or "○ "
            local bullet_col = item.is_active and cfg.color_green or cfg.color_gray
            local text_col = item.is_active and cfg.color_white or (is_hover and cfg.color_cyan or cfg.color_gray)
            local item_str = sanitize_ass(truncate_string(item.label, 36))

            ass:new_event()
            ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s{\\c&H%s&}%s",
                mx1 + menu_pad + math.floor(4 * scale), iy1 + math.floor(3 * scale), cfg.font_face, math.floor(10 * scale), bullet_col, bullet, text_col, item_str))

            m_cur_y = m_cur_y + item_h
        end
    end

    overlay.data = ass.text
    overlay:update()
end

-- =========================================================================
-- Visibility & Input Handlers
-- =========================================================================

local function show_bar()
    if is_osc_suppressed() or is_disc_menu_interactive() then
        hide_bar()
        return
    end

    cancel_idle_check()
    local was_hidden = not is_visible
    is_visible = true

    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end

    if was_hidden then
        draw_bar()       -- Instant open on first frame (no 16ms delay)
    else
        request_render()
    end

    schedule_autohide()
end

local function on_mouse_press()
    if not is_visible or is_osc_suppressed() then return end

    if active_menu then
        local clicked_item = false
        for _, item in ipairs(menu_layout.items) do
            if mouse_x >= item.x1 and mouse_x <= item.x2 and mouse_y >= item.y1 and mouse_y <= item.y2 then
                if active_menu == "audio" then
                    mp.set_property("aid", item.id)
                elseif active_menu == "sub" then
                    mp.set_property("sid", item.id)
                end
                active_menu = nil
                clicked_item = true
                show_bar()
                return
            end
        end

        if not clicked_item then
            active_menu = nil
            show_bar()
            if not (mouse_x >= bar_layout.x1 and mouse_x <= bar_layout.x2 and mouse_y >= bar_layout.y1 and mouse_y <= bar_layout.y2) then
                return
            end
        end
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_prev) then
        nav_lock_until = mp.get_time() + 1.0
        is_hover_bar = true
        mp.commandv("playlist-prev")
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_play) then
        mp.commandv("cycle", "pause")
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_next) then
        nav_lock_until = mp.get_time() + 1.0
        is_hover_bar = true
        mp.commandv("playlist-next")
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_rot_l) then
        mp.commandv("no-osd", "cycle-values", "video-rotate", "270", "180", "90", "0")
        toast("ROTATION", string.format("%d°", mp.get_property_number("video-rotate", 0) or 0), "cyan", 1.8)
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_rot_r) then
        mp.commandv("no-osd", "cycle-values", "video-rotate", "90", "180", "270", "0")
        toast("ROTATION", string.format("%d°", mp.get_property_number("video-rotate", 0) or 0), "cyan", 1.8)
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_left)  then pcall(mp.commandv, "discnav", "left");   show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_up)    then pcall(mp.commandv, "discnav", "up");     show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_down)  then pcall(mp.commandv, "discnav", "down");   show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_right) then pcall(mp.commandv, "discnav", "right");  show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_ok)    then pcall(mp.commandv, "discnav", "select"); show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_back)  then mp.commandv("script-message", "disc-prev-menu");  show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_menu)  then mp.commandv("script-message", "disc-root-menu");  show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_pop)   then mp.commandv("script-message", "disc-popup-menu"); show_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_hub)   then mp.commandv("script-message", "toggle-disc-hud"); hide_bar(); return end
    if point_in_box(mouse_x, mouse_y, bar_layout.btn_d_nav)   then mp.commandv("script-message", "disc-force-menu"); hide_bar(); return end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_flip) then
        mp.commandv("script-message", "toggle-hflip")
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_vol) then
        mp.commandv("cycle", "mute")
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.vol_slider) then
        local vs = bar_layout.vol_slider
        is_dragging_vol = true
        local v_ratio = math.max(0.0, math.min(1.0, (mouse_x - vs.x1) / (vs.x2 - vs.x1)))
        mp.commandv("set", "volume", math.floor(v_ratio * 100 + 0.5))
        if cache.is_mute then
            mp.set_property_bool("mute", false)
        end
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_audio) then
        active_menu = (active_menu == "audio") and nil or "audio"
        show_bar()
        return
    end

    if point_in_box(mouse_x, mouse_y, bar_layout.btn_sub) then
        active_menu = (active_menu == "sub") and nil or "sub"
        show_bar()
        return
    end

    local sb = bar_layout
    if mouse_x >= sb.sb_x1 and mouse_x <= sb.sb_x2 and mouse_y >= (sb.sb_y1 - 14) and mouse_y <= (sb.sb_y2 + 14) then
        active_menu = nil
        is_dragging_seek = true
        drag_ratio = math.max(0.0, math.min(1.0, (mouse_x - sb.sb_x1) / (sb.sb_x2 - sb.sb_x1)))
        last_seek_ratio = drag_ratio
        last_seek_time = mp.get_time()

        mp.commandv("seek", drag_ratio * 100, "absolute-percent", "keyframes")
        show_bar()
    end
end

local function on_mouse_release()
    if is_dragging_seek then
        is_dragging_seek = false
        last_seek_ratio = -1
        mp.commandv("seek", drag_ratio * 100, "absolute-percent", "keyframes")
        show_bar()
    end

    if is_dragging_vol then
        is_dragging_vol = false
        show_bar()
    end

    if is_visible then
        schedule_autohide()
    end
end

local function handle_mouse_left(e)
    if is_osc_suppressed() then return end

    if is_disc_menu_interactive() then
        if e.event == "down" or e.event == "press" then
            mp.commandv("discnav", "mouse-click")
        end
        return
    end

    if e.event == "down" or e.event == "press" then
        if is_visible and (is_hover_bar or is_dragging_seek or is_dragging_vol or active_menu) then
            on_mouse_press()
        else
            local mx, my = mp.get_mouse_pos(); if in_audio_playlist_rect(mx, my) then mp.commandv("script-message", "audio-playlist-click", mx, my) else pcall(mp.command, "begin-vo-dragging") end
        end
    elseif e.event == "up" then
        on_mouse_release()
    end
end

local function handle_mouse_left_dbl()
    if is_osc_suppressed() then
        if cache.clip_active then
            mp.commandv("cycle", "fullscreen")
        end
        return
    end

    if is_disc_menu_interactive() then
        mp.commandv("discnav", "mouse-click")
        return
    end

    if is_visible then
        local mx, my = mp.get_mouse_pos()
        if in_audio_playlist_rect(mx, my) then return end
        local in_bar = (mx >= bar_layout.x1 and mx <= bar_layout.x2 and my >= (bar_layout.y1 - 6) and my <= bar_layout.y2)
        local in_menu = active_menu and (mx >= menu_layout.x1 and mx <= menu_layout.x2 and my >= menu_layout.y1 and my <= menu_layout.y2)
        if is_hover_bar or in_bar or in_menu or is_dragging_seek or is_dragging_vol then
            return
        end
    end

    mp.commandv("cycle", "fullscreen")
end

local function on_mouse_move()
    if is_osc_suppressed() then
        hide_bar()
        return
    end

    if is_disc_menu_interactive() then
        hide_bar()
        mp.commandv("discnav", "mouse-move")
        return
    end

    local d = cache.d
    if not d or d.h == 0 then
        d = mp.get_property_native("osd-dimensions")
        cache.d = d
        if not d or d.h == 0 then return end
    end

    local x, y = mp.get_mouse_pos()
    mouse_x, mouse_y = x, y

    local was_hover = is_hover_bar
    local in_bar = is_visible and (x >= bar_layout.x1 and x <= bar_layout.x2 and y >= bar_layout.y1 and y <= bar_layout.y2)
    local in_menu = active_menu and (x >= menu_layout.x1 and x <= menu_layout.x2 and y >= menu_layout.y1 and y <= menu_layout.y2)
    is_hover_bar = (in_bar or in_menu)

    local in_trigger_zone = (y >= (d.h * 0.82))
    if cache.audio_pinned and cache.aud_pl_rect then
        local in_pl = in_audio_playlist_rect(x, y)
        if in_pl or cache.was_in_aud_pl then
            cache.was_in_aud_pl = in_pl
            mp.commandv("script-message", "audio-playlist-hover", x, y)
        end
    end

    if in_trigger_zone or is_dragging_seek or is_dragging_vol or active_menu or is_audio_player_pinned() then
        show_bar()
    elseif is_visible then
        schedule_autohide()
    end

    if is_hover_bar or is_dragging_seek or is_dragging_vol or active_menu or is_audio_player_pinned() then
        if hide_timer then
            hide_timer:kill()
            hide_timer = nil
        end
    end

    if is_hover_bar or is_dragging_seek or is_dragging_vol or active_menu then
        set_wheel_bindings(true)
    else
        set_wheel_bindings(false)
    end

    if is_dragging_seek and bar_layout.sb_x2 > bar_layout.sb_x1 then
        drag_ratio = math.max(0.0, math.min(1.0, (x - bar_layout.sb_x1) / (bar_layout.sb_x2 - bar_layout.sb_x1)))
        local now = mp.get_time()
        if (now - last_seek_time >= 0.04) and (math.abs(drag_ratio - last_seek_ratio) >= 0.002) then
            last_seek_time = now
            last_seek_ratio = drag_ratio
            mp.commandv("seek", drag_ratio * 100, "absolute-percent", "keyframes")
        end
        request_render()
        return
    end

    if is_dragging_vol and bar_layout.vol_slider.x2 > bar_layout.vol_slider.x1 then
        local vs_x1 = bar_layout.vol_slider.x1
        local vs_x2 = bar_layout.vol_slider.x2
        local v_ratio = math.max(0.0, math.min(1.0, (x - vs_x1) / (vs_x2 - vs_x1)))
        mp.commandv("set", "volume", math.floor(v_ratio * 100 + 0.5))
        if cache.is_mute then
            mp.set_property_bool("mute", false)
        end
        request_render()
        return
    end

    if is_visible and (is_hover_bar or was_hover) then
        request_render()
    end
end

local function on_mouse_leave()
    mouse_x, mouse_y = -1, -1
    is_hover_bar = false
    set_wheel_bindings(false)

    if is_osc_suppressed() then
        hide_bar()
        return
    end

    if not is_audio_player_pinned() and not is_dragging_seek and not is_dragging_vol and not active_menu then
        if is_visible then
            if hide_timer then
                hide_timer:kill()
                hide_timer = nil
            end
            schedule_autohide()
            request_render()
        end
    elseif is_visible then
        request_render()
    end
end

-- =========================================================================
-- Observers & Permanent Bindings
-- =========================================================================

mp.add_forced_key_binding("MBTN_LEFT", "mbb_mouse_left", handle_mouse_left, { complex = true })
mp.add_forced_key_binding("MBTN_LEFT_DBL", "mbb_mouse_left_dbl", handle_mouse_left_dbl)

mp.observe_property("time-pos", "number", function(_, v)
    cache.pos = v or 0
    if not is_visible or is_dragging_seek then return end
    local sec = math.floor(cache.pos)
    local prog_changed = false
    if cache.dur > 0 and bar_layout.sb_x2 > bar_layout.sb_x1 then
        local ratio = math.min(1.0, math.max(0.0, cache.pos / cache.dur))
        local px = math.floor(bar_layout.sb_x1 + ((bar_layout.sb_x2 - bar_layout.sb_x1) * ratio) + 0.5)
        if px ~= last_prog_px then
            prog_changed = true
        end
    end
    if sec ~= last_disp_sec or prog_changed then
        last_disp_sec = sec
        request_render(0.033)
    end
end)

mp.observe_property("duration", "number", function(_, v)
    cache.dur = v or 0
    if is_visible then request_render() end
end)

mp.observe_property("media-title", "string", function(_, v)
    cache.media_title = sanitize_ass(truncate_string(v or mp.get_property("filename/no-ext") or "No Media", 42))
    if is_visible then request_render() end
end)

mp.observe_property("chapter-list", "native", function(_, v)
    cache.chapters = v or {}
    if is_visible then request_render() end
end)

mp.observe_property("pause", "bool", function(_, v)
    cache.is_paused = (v == true)
    if is_visible then request_render() end
end)

mp.observe_property("volume", "number", function(_, v)
    cache.vol = v or 100
    if is_visible then request_render() end
end)

mp.observe_property("mute", "bool", function(_, v)
    cache.is_mute = (v == true)
    if is_visible then request_render() end
end)

mp.observe_property("demuxer-cache-duration", "number", function(_, v)
    cache.cache_secs = v or 0
    if is_visible then request_render() end
end)

mp.observe_property("osd-dimensions", "native", function(_, v)
    cache.d = v
    last_prog_px = -1
    if cache.shader_kind then
        schedule_badge_rebuild()
    elseif is_visible then
        request_render()
    end
end)

mp.observe_property("current-tracks/audio", "native", schedule_track_labels)
mp.observe_property("current-tracks/sub", "native", schedule_track_labels)
mp.observe_property("sid", "string", schedule_track_labels)
mp.observe_property("track-list", "native", schedule_track_labels)

-- Coalesced Reactive Badges (recomputed at most once per tick, never per frame)
mp.observe_property("vf", "string", function(_, v)
    update_vf_cache(v)
    schedule_badge_rebuild()
end)

mp.observe_property("glsl-shaders", "native", function(_, v)
    update_shader_cache(v)
    schedule_badge_rebuild()
end)

mp.observe_property("scale", "string", function(_, v)
    cache.scale_prop = v or "lanczos"
    schedule_badge_rebuild()
end)

mp.observe_property("video-rotate", "number", function(_, v)
    cache.rot_deg = v or 0
    schedule_badge_rebuild()
end)

mp.observe_property("hwdec-current", "string", function(_, v)
    cache.hwdec = v or "no"
    schedule_badge_rebuild()
end)

mp.observe_property("user-data/film-grain-tag", "native", function(_, v)
    cache.syn_tag = v
    schedule_badge_rebuild()
end)

mp.observe_property("user-data/downscale-w", "number", function(_, v)
    cache.ds_w = v or 0
    schedule_badge_rebuild()
end)

mp.observe_property("user-data/downscale-h", "number", function(_, v)
    cache.ds_h = v or 0
    schedule_badge_rebuild()
end)

mp.observe_property("user-data/downscale-pct", "number", function(_, v)
    cache.ds_pct = v or 100
    schedule_badge_rebuild()
end)

for _, prop in ipairs({ "current-tracks/video", "video-out-params", "video-params/w", "video-params/h", "video-params/gamma", "video-params/sig-peak", "video-params/colormatrix" }) do
    mp.observe_property(prop, "native", schedule_badge_rebuild)
end

-- Observe external UI overlays (Clip Maker / Image Viewer)
local function on_suppress_change()
    if is_osc_suppressed() then
        hide_bar()
    elseif is_audio_player_pinned() then
        show_bar()
    end
end

mp.observe_property("user-data/clip-maker-active", "bool", function(_, v)
    local b = (v == true)
    if b == cache.clip_active then return end
    cache.clip_active = b
    on_suppress_change()
end)

mp.observe_property("user-data/image-viewer-active", "bool", function(_, v)
    local b = (v == true)
    if b == cache.image_active then return end
    cache.image_active = b
    on_suppress_change()
end)

mp.observe_property("disc-menu-active", "native", function(_, active)
    local b = (active == true or active == "yes")
    if b == cache.disc_active then return end
    cache.disc_active = b
    if is_visible then request_render() end
end)

mp.observe_property("user-data/disc-menu-force", "bool", function(_, forced)
    local b = (forced == true)
    if b == cache.disc_force then return end
    cache.disc_force = b
    if b then hide_bar() end
end)

mp.observe_property("user-data/disc-hud-active", "bool", function(_, v)
    cache.disc_hud = (v == true)
end)

mp.observe_property("user-data/audio-player-active", "bool", function(_, active)
    local b = (active == true)
    if b == cache.audio_pinned then return end
    cache.audio_pinned = b
    on_suppress_change()
end)

mp.register_event("end-file", function()
    is_dragging_seek = false
    is_dragging_vol = false
    active_menu = nil
    last_seek_ratio = -1
    last_disp_sec = -1
    last_prog_px = -1
    cache.active_disc = false
    if is_visible and not is_osc_suppressed() and (is_hover_bar or cache.audio_pinned or mp.get_time() < nav_lock_until) then
        cancel_idle_check()
        idle_check_timer = mp.add_timeout(0.6, function()
            idle_check_timer = nil
            if not mp.get_property("path") then
                hide_bar()
            end
        end)
    else
        hide_bar()
    end
end)

mp.register_event("file-loaded", function()
    cancel_idle_check()
    last_seek_ratio = -1
    last_disp_sec = -1
    last_prog_px = -1
    refresh_all_caches()
    if is_osc_suppressed() then
        hide_bar()
        return
    end
    if is_visible then
        show_bar()
    end
end)

mp.add_forced_key_binding("MOUSE_MOVE", "mbb_mouse_move", on_mouse_move)
mp.add_forced_key_binding("MOUSE_LEAVE", "mbb_mouse_leave", on_mouse_leave)

mp.register_script_message("toggle-bottom-bar", function()
    if is_visible then
        hide_bar()
    else
        show_bar()
    end
end)

refresh_all_caches()

mp.observe_property("user-data/audio-playlist-rect", "string", function(_, v)
    if type(v) == "string" then
        local x1, y1, x2, y2 = v:match("^(-?%d+),(-?%d+),(-?%d+),(-?%d+)$")
        if x1 then cache.aud_pl_rect = { x1 = tonumber(x1), y1 = tonumber(y1), x2 = tonumber(x2), y2 = tonumber(y2) }; return end
    end
    cache.aud_pl_rect = nil
    cache.was_in_aud_pl = false
end)
