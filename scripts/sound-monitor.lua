-- =========================================================================
-- MPV Spotify-Style Dark Glass Audio Player (sound-monitor.lua)
-- Dual Layout: Vertical Portrait Window & 2-Column Widescreen Fullscreen
-- Always-On LED-Grid Spectrum + Pixel-Exact 1:1 Cover Art Tracking
-- Large Vector Transport Controls + Segmented Dark Glass Tabs
-- =========================================================================

local mp = require("mp")
local msg = require("mp.msg")
local mpopts = require("mp.options")
local assdraw = require("mp.assdraw")

package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util = require("suite-util")
local lyrics_mod = require("audio-lyrics")
local core = require("audio-core")

local gi, clamp01, fit_width = core.gi, core.clamp01, core.fit_width

local vis_opts = { mode = "novideo", enabled = true, quality = "medium", forcewindow = true }
mpopts.read_options(vis_opts, "sound_monitor")

local cfg = theme.derive({
    poll_interval_video  = 0.50,
    poll_interval_player = 0.45,
    poll_interval_lyrics = 0.05,
})

local SYM_PLAY   = "\226\150\182"
local SYM_ACTIVE = "\226\151\143"
local SYM_EMPTY  = "\226\151\139"
local SYM_BULLET = "\226\128\162"
local SYM_NOTE   = "\226\153\170"
local VIS_BAR_COLOR = core.ass_to_ffmpeg_rgb(cfg.color_green)

local overlay = mp.create_osd_overlay("ass-events")
overlay.z = -10
local toast = util.toast

local hud_enabled, audio_player_mode = false, false
local active_tab = "player"
local lyrics_visible, lyrics_offset = true, 0.0
local lyrics_state = lyrics_mod.empty()
local is_internal_af, is_internal_vf, is_internal_video_reset = false, false, false
local redraw_timer, af_apply_timer, active_interval, end_grace_timer = nil, nil, nil, nil
local is_switching, switch_timer, settle_timer = false, nil, nil
local last_margins = { l = 0, r = 0, t = 0, b = 0 }
local last_aspect_override, last_ap_prop, last_sm_prop, last_pl_prop = nil, nil, nil, ""
local saved_sub_vis, last_loaded_path, last_reset_path = nil, nil, nil
local lavfi_owned, lavfi_global_set, audio_layout_owned = false, false, false
local last_vf_cmd, vo_spec, last_af_sig, last_ui_err = nil, nil, nil, nil
local meta_cache, slow_cache, slow_cache_time = nil, nil, -1

local ui_hits, hovered_id = {}, nil
local mouse_x, mouse_y, last_tip_mx = -1, -1, -1
local is_dragging_seek, is_dragging_vol = false, false
local drag_ratio, seek_pending_ratio, seek_pending_until, drag_vol, last_vol_send = 0.0, 0.0, 0.0, nil, 0
local sb_box  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0, hit_y1 = 0, hit_y2 = 0 }
local vol_box = { x1 = 0, y1 = 0, x2 = 0, y2 = 0, hit_y1 = 0, hit_y2 = 0 }

local pl_items, pl_playing_disp, pl_scroll_top, pl_selected = {}, 0, 1, 1
local pl_focused, pl_focus_bound, pl_dirty, pl_last_max_vis = false, false, true, 0
local pl_rect = { x1 = 0, y1 = 0, x2 = 0, y2 = 0, max_vis = 12 }
local pl_list_box = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 }
local current_dsp_idx, current_solo_idx, current_bass_idx = 1, 1, 1

local function cancel_end_grace() if end_grace_timer then end_grace_timer:kill(); end_grace_timer = nil end end
local function cancel_af_timer() if af_apply_timer then af_apply_timer:kill(); af_apply_timer = nil end end
local function cancel_switch_timer() if switch_timer then switch_timer:kill(); switch_timer = nil end end
local function cancel_settle_timer() if settle_timer then settle_timer:kill(); settle_timer = nil end end
local function invalidate_telem() slow_cache_time = -1 end
local function point_in(x, y, b) return b.x2 > b.x1 and x >= b.x1 and x <= b.x2 and y >= b.y1 and y <= b.y2 end
local function point_in_band(x, y, b) return b.x2 > b.x1 and x >= b.x1 and x <= b.x2 and y >= b.hit_y1 and y <= b.hit_y2 end
local function set_ap_prop(v) local b = (v == true); if b ~= last_ap_prop then last_ap_prop = b; mp.set_property_native("user-data/audio-player-active", b) end end
local function set_sm_prop(v) local b = (v == true); if b ~= last_sm_prop then last_sm_prop = b; mp.set_property_native("user-data/sound-monitor-active", b) end end
local function set_pl_prop(v) if v ~= last_pl_prop then last_pl_prop = v; mp.set_property("user-data/audio-playlist-rect", v) end end

local VIDEO_BLOCKED_KEYS = {
    "F1", "Alt+F1", "F2", "F3", "F4", "F5", "g", "F6", "F7", "F8", "F9", "F10", "F11", "F12", "h",
    "D", "Alt+d", "u", "e", "z", "Z", "Alt+z", "Ctrl+,", "Ctrl+.", "Ctrl+/", "BS", "m",
    "Ctrl+WHEEL_UP", "Ctrl+WHEEL_DOWN", "Ctrl++", "Ctrl+=", "Ctrl+-", "MBTN_MID", "Ctrl+BS",
    "Alt+LEFT", "Alt+RIGHT", "Alt+UP", "Alt+DOWN", "r", "R", "Alt+v", ".", ",", "d", "v", "j", "J", "E", "s", "S",
    "Ctrl+d", "Ctrl+m", "Ctrl+M", "c",
}

local video_keys_blocked, audio_extra_bound, mouse_bound = false, false, false
local sync_audio_vf, reset_vo_margins, draw_hud, reschedule_timer, request_redraw, set_pl_focus

local function begin_switch()
    is_switching = true; cancel_settle_timer(); cancel_switch_timer()
    switch_timer = mp.add_timeout(0.65, function() switch_timer = nil; is_switching = false; if hud_enabled then draw_hud() end end)
end

local function switch_tab(tab_name)
    if active_tab == tab_name then return end
    active_tab = tab_name
    if tab_name == "playlist" then pl_dirty = true; set_pl_focus(true) else set_pl_focus(false) end
    draw_hud()
end

local function toggle_stats_tab()
    if not audio_player_mode then return end
    switch_tab((active_tab == "stats") and "player" or "stats")
end

local function sync_video_keyblock(enable)
    if enable == video_keys_blocked then return end
    video_keys_blocked = enable
    for idx, key in ipairs(VIDEO_BLOCKED_KEYS) do
        local name = "audio_mode_block_" .. idx
        if enable then mp.add_forced_key_binding(key, name, function() end) else mp.remove_key_binding(name) end
    end
    if enable then
        mp.add_forced_key_binding("WHEEL_UP", "audio_mode_block_wup", function() end)
        mp.add_forced_key_binding("WHEEL_DOWN", "audio_mode_block_wdn", function() end)
    else
        mp.remove_key_binding("audio_mode_block_wup"); mp.remove_key_binding("audio_mode_block_wdn")
    end
end

local function sync_audio_extra_keys(enable)
    if enable == audio_extra_bound then return end
    audio_extra_bound = enable
    if enable then
        mp.add_forced_key_binding("i", "audio_mode_stats_i", toggle_stats_tab)
        mp.add_forced_key_binding("I", "audio_mode_stats_I", toggle_stats_tab)
        mp.add_forced_key_binding("n", "audio_mode_stats_n", toggle_stats_tab)
        mp.add_forced_key_binding("TAB", "audio_mode_stats_tab", toggle_stats_tab)
    else
        mp.remove_key_binding("audio_mode_stats_i"); mp.remove_key_binding("audio_mode_stats_I")
        mp.remove_key_binding("audio_mode_stats_n"); mp.remove_key_binding("audio_mode_stats_tab")
    end
end

local function find_hit(mx, my)
    for i = #ui_hits, 1, -1 do local h = ui_hits[i]; if mx >= h.x1 and mx <= h.x2 and my >= h.y1 and my <= h.y2 then return h end end
    return nil
end

local function scroll_pl(delta)
    if active_tab ~= "playlist" or #pl_items <= pl_rect.max_vis then return end
    local ms = math.max(1, #pl_items - pl_rect.max_vis + 1)
    local nt = math.max(1, math.min(ms, pl_scroll_top + delta))
    if nt ~= pl_scroll_top then pl_scroll_top = nt; draw_hud() end
end

local function on_mouse_left(e)
    if not (hud_enabled and audio_player_mode) then return end
    local mx, my = mp.get_mouse_pos(); mouse_x, mouse_y = mx, my
    if e.event == "down" or e.event == "press" then
        if point_in_band(mx, my, sb_box) and sb_box.x2 > sb_box.x1 then
            is_dragging_seek = true; drag_ratio = clamp01((mx - sb_box.x1) / (sb_box.x2 - sb_box.x1)); seek_pending_until = 0
            request_redraw(); return
        end
        if point_in_band(mx, my, vol_box) and vol_box.x2 > vol_box.x1 then
            is_dragging_vol = true; drag_vol = gi(clamp01((mx - vol_box.x1) / (vol_box.x2 - vol_box.x1)) * 100); last_vol_send = mp.get_time()
            mp.set_property_number("volume", drag_vol); if mp.get_property_bool("mute", false) then mp.set_property_bool("mute", false) end
            invalidate_telem(); request_redraw(); return
        end
        local h = find_hit(mx, my); if h and h.fn then h.fn(); return end
        pcall(mp.command, "begin-vo-dragging")
    elseif e.event == "up" then
        if is_dragging_seek then
            is_dragging_seek = false; seek_pending_ratio = drag_ratio; seek_pending_until = mp.get_time() + 0.25
            mp.commandv("seek", drag_ratio * 100, "absolute-percent", "keyframes"); request_redraw()
        elseif is_dragging_vol then
            is_dragging_vol = false; if drag_vol ~= nil then mp.set_property_number("volume", drag_vol) end; drag_vol = nil
            invalidate_telem(); request_redraw()
        end
    end
end

local function on_mouse_move()
    if not (hud_enabled and audio_player_mode) then return end
    local mx, my = mp.get_mouse_pos(); mouse_x, mouse_y = mx, my
    if is_dragging_seek and sb_box.x2 > sb_box.x1 then drag_ratio = clamp01((mx - sb_box.x1) / (sb_box.x2 - sb_box.x1)); request_redraw(); return end
    if is_dragging_vol and vol_box.x2 > vol_box.x1 then
        drag_vol = gi(clamp01((mx - vol_box.x1) / (vol_box.x2 - vol_box.x1)) * 100)
        local now = mp.get_time(); if (now - last_vol_send) >= 0.04 then last_vol_send = now; mp.set_property_number("volume", drag_vol); if mp.get_property_bool("mute", false) then mp.set_property_bool("mute", false) end end
        request_redraw(); return
    end
    local nid = point_in_band(mx, my, sb_box) and "seekbar" or (point_in_band(mx, my, vol_box) and "vol_slider" or ((find_hit(mx, my) or {}).id))
    if nid ~= hovered_id or (nid == "seekbar" and math.abs(mx - last_tip_mx) >= 3) then hovered_id = nid; last_tip_mx = mx; request_redraw() end
end

local function on_wheel(delta)
    if not (hud_enabled and audio_player_mode) then return end
    local mx, my = mp.get_mouse_pos()
    if active_tab == "playlist" and point_in(mx, my, pl_list_box) then scroll_pl((delta > 0) and -2 or 2)
    else mp.commandv("add", "volume", delta); if delta > 0 and mp.get_property_bool("mute", false) then mp.set_property_bool("mute", false) end; invalidate_telem() end
end

local function sync_mouse_bindings(enable)
    if enable == mouse_bound then return end; mouse_bound = enable
    if enable then
        mp.add_forced_key_binding("MBTN_LEFT", "aud_sp_mbtn_l", on_mouse_left, { complex = true })
        mp.add_forced_key_binding("MBTN_LEFT_DBL", "aud_sp_mbtn_dbl", function() local mx, my = mp.get_mouse_pos(); if not (point_in_band(mx, my, sb_box) or point_in_band(mx, my, vol_box) or find_hit(mx, my) ~= nil) then mp.commandv("cycle", "fullscreen") end end)
        mp.add_forced_key_binding("MOUSE_MOVE", "aud_sp_mmove", on_mouse_move)
        mp.add_forced_key_binding("MOUSE_LEAVE", "aud_sp_mleave", function() mouse_x, mouse_y = -1, -1; if hovered_id ~= nil then hovered_id = nil; request_redraw() end end)
        mp.add_forced_key_binding("WHEEL_UP", "aud_sp_wup", function() on_wheel(2) end)
        mp.add_forced_key_binding("WHEEL_DOWN", "aud_sp_wdn", function() on_wheel(-2) end)
    else
        is_dragging_seek, is_dragging_vol, hovered_id = false, false, nil
        for _, k in ipairs({ "aud_sp_mbtn_l", "aud_sp_mbtn_dbl", "aud_sp_mmove", "aud_sp_mleave", "aud_sp_wup", "aud_sp_wdn" }) do mp.remove_key_binding(k) end
    end
end

local function set_keepaspect_safe(v) if mp.get_property_bool("keepaspect", true) ~= v then mp.set_property_bool("keepaspect", v) end end
local function set_aspect_safe(v) v = v or -1; if last_aspect_override ~= nil and math.abs(last_aspect_override - v) < 1e-4 then return end; last_aspect_override = v; mp.set_property_number("video-aspect-override", v) end
local function set_panscan_safe(v) if math.abs(mp.get_property_number("panscan", 0) - v) > 1e-4 then mp.set_property_number("panscan", v) end end
local function set_vo_margins(l, r, t, b)
    l, r, t, b = math.max(0, math.min(0.90, l)), math.max(0, math.min(0.90, r)), math.max(0, math.min(0.90, t)), math.max(0, math.min(0.90, b))
    if (l + r) >= 0.95 or (t + b) >= 0.95 then return end
    if math.abs(last_margins.l - l) > 1e-4 then last_margins.l = l; mp.set_property_number("video-margin-ratio-left", l) end
    if math.abs(last_margins.r - r) > 1e-4 then last_margins.r = r; mp.set_property_number("video-margin-ratio-right", r) end
    if math.abs(last_margins.t - t) > 1e-4 then last_margins.t = t; mp.set_property_number("video-margin-ratio-top", t) end
    if math.abs(last_margins.b - b) > 1e-4 then last_margins.b = b; mp.set_property_number("video-margin-ratio-bottom", b) end
end
reset_vo_margins = function()
    for _, kv in ipairs({ { "l", "left" }, { "r", "right" }, { "t", "top" }, { "b", "bottom" } }) do
        if math.abs(last_margins[kv[1]]) > 1e-4 then last_margins[kv[1]] = 0; mp.set_property_number("video-margin-ratio-" .. kv[2], 0) end
    end
end
local function has_foreign_vf() for _, f in ipairs(mp.get_property_native("vf") or {}) do if type(f) == "table" and f.label ~= "aud_crop" then return true end end; return false end
local function clear_audio_vf() if last_vf_cmd or util.vf_has("@aud_crop") then last_vf_cmd = nil; is_internal_vf = true; mp.commandv("vf", "remove", "@aud_crop"); is_internal_vf = false end end
local function release_audio_layout()
    clear_audio_vf(); set_pl_prop(""); pl_rect.x1, pl_rect.y1, pl_rect.x2, pl_rect.y2 = 0, 0, 0, 0; ui_hits = {}
    if set_pl_focus then set_pl_focus(false) end
    if audio_layout_owned then audio_layout_owned = false; set_aspect_safe(-1); set_keepaspect_safe(true); set_panscan_safe(0); reset_vo_margins(); last_aspect_override = nil end
end
local function clear_global_lavfi() if lavfi_global_set then lavfi_global_set = false; if (mp.get_property("lavfi-complex", "") or "") ~= "" then mp.set_property("lavfi-complex", "") end end end

local function resolve_tracks()
    local atrack, vtrack = mp.get_property_native("current-tracks/audio"), mp.get_property_native("current-tracks/video")
    if atrack == nil or vtrack == nil then
        local fb = nil
        for _, t in ipairs(mp.get_property_native("track-list") or {}) do
            if t.type == "video" and vtrack == nil then if t.albumart ~= true then vtrack = t elseif fb == nil then fb = t end
            elseif t.type == "audio" and atrack == nil then atrack = t end
        end
        if vtrack == nil then vtrack = fb end
    end
    return vtrack, atrack
end
local function is_pure_audio_track() local vt, at = resolve_tracks(); return (at ~= nil) and (vt == nil or vt.albumart == true), (vt ~= nil) and (vt.albumart == true) end

local function sanitize_video_state()
    if is_internal_video_reset or not is_pure_audio_track() then return end; is_internal_video_reset = true
    for _, k in ipairs({ "video-monitor", "gpu-monitor", "disc-hud" }) do if mp.get_property_native("user-data/" .. k .. "-active") then mp.commandv("script-message", "set-" .. k, "no") end end
    if mp.get_property_native("user-data/playlist-hud-active") then mp.commandv("script-message", "hide-playlist-hud") end
    if mp.get_property_native("user-data/effects-hud-active") then mp.commandv("script-message", "hide-effects-hud") end
    if mp.get_property_native("user-data/keybinds-active") then mp.commandv("script-message", "hide-keybinds-hud") end
    if util.vf_has("@downscale") then mp.commandv("script-message", "downscale-disable") end
    if util.has_vsr() then mp.commandv("script-message", "autovsr-disable") end
    if util.has_truehdr() then mp.commandv("script-message", "autohdr-disable") end
    if #(mp.get_property_native("glsl-shaders") or {}) > 0 then mp.set_property_native("glsl-shaders", {}) end
    if has_foreign_vf() then
        local kept = {}; for _, f in ipairs(mp.get_property_native("vf") or {}) do if type(f) == "table" and f.label == "aud_crop" then table.insert(kept, f) end end
        is_internal_vf = true; mp.set_property_native("vf", kept); is_internal_vf = false
    end
    if mp.get_property("scale") == "nearest" then mp.set_property("scale", "spline36") end
    for _, p in ipairs({ "video-zoom", "video-pan-x", "video-pan-y", "video-align-x", "video-align-y", "video-rotate" }) do if mp.get_property_number(p, 0) ~= 0 then mp.set_property_number(p, 0) end end
    if mp.get_property_bool("video-hflip", false) then mp.set_property_bool("video-hflip", false) end
    if mp.get_property_bool("deband", false) then mp.set_property_bool("deband", false) end
    is_internal_video_reset = false
end

local function init_lavfi_master(is_preload)
    if lavfi_owned then return end
    if not lavfi_global_set and (mp.get_property("options/lavfi-complex", "") or "") ~= "" then return end
    if not vis_opts.forcewindow and mp.get_property("force-window") == "no" then return end
    if mp.get_property_number("track-list/count", -1) <= 0 then return end
    local vt, at = resolve_tracks(); if at == nil then return end; vis_opts.enabled = true
    if (vis_opts.mode == "noalbumart" and vt ~= nil) or (vis_opts.mode == "novideo" and vt ~= nil and not vt.albumart) then return end
    local lavfi, sp = core.build_master_graph(vt, at, vis_opts.quality, VIS_BAR_COLOR); vo_spec = sp
    if lavfi ~= "" then
        lavfi_owned = true
        if is_preload then
            clear_global_lavfi()
            mp.set_property("file-local-options/lavfi-complex", lavfi)
        else
            lavfi_global_set = true
            mp.set_property("lavfi-complex", lavfi)
        end
    end
end

sync_audio_vf = function()
    if not is_pure_audio_track() then release_audio_layout(); return end; vis_opts.enabled = true
    if not lavfi_owned then init_lavfi_master(false) end; if not lavfi_owned then return end
    audio_layout_owned = true; set_aspect_safe(-1); set_keepaspect_safe(true); clear_audio_vf(); set_panscan_safe(0)
end

local function apply_af_now()
    cancel_af_timer(); local lin, flt, sig, layout = {}, {}, {}, core.get_native_layout()
    if core.dsp_presets[current_dsp_idx].chain ~= "" then table.insert(lin, core.dsp_presets[current_dsp_idx].chain) end
    if current_solo_idx > 1 then local sc = core.get_solo_chain(core.solo_modes[current_solo_idx].id, layout, current_dsp_idx); if sc ~= "" then table.insert(lin, sc) end end
    if #lin > 0 then local gl = table.concat(lin, ","); table.insert(flt, { name = "lavfi", params = { graph = gl } }); table.insert(sig, gl) end
    if current_bass_idx > 1 and core.bass_presets[current_bass_idx].chain ~= "" then local gb = core.bass_presets[current_bass_idx].chain; table.insert(flt, { name = "lavfi", params = { graph = gb } }); table.insert(sig, gb) end
    local s = table.concat(sig, "||"); if s ~= last_af_sig then last_af_sig = s; is_internal_af = true; mp.set_property_native("af", flt); is_internal_af = false end
    invalidate_telem(); request_redraw()
end
local function sched_af() cancel_af_timer(); invalidate_telem(); request_redraw(); af_apply_timer = mp.add_timeout(0.085, apply_af_now) end
local function set_solo(id) if current_solo_idx > 1 and core.solo_modes[current_solo_idx].id == id then current_solo_idx = 1; sched_af(); toast("AUDIO CHANNEL", "All Channels (Full)", "green", 2); return end; for i, m in ipairs(core.solo_modes) do if m.id == id then current_solo_idx = i; sched_af(); toast("AUDIO CHANNEL", m.label, "yellow", 2); return end end end
local function cycle_solo() current_solo_idx = (current_solo_idx % #core.solo_modes) + 1; sched_af(); toast("AUDIO CHANNEL", core.solo_modes[current_solo_idx].label, (current_solo_idx > 1) and "yellow" or "green", 2) end
local function cycle_bass() current_bass_idx = (current_bass_idx % #core.bass_presets) + 1; sched_af(); toast("BASS BOOST", core.bass_presets[current_bass_idx].label, (current_bass_idx > 1) and "cyan" or "yellow", 2) end
local function cycle_dsp() current_dsp_idx = (current_dsp_idx % #core.dsp_presets) + 1; sched_af(); toast("AUDIO DSP", core.dsp_presets[current_dsp_idx].label, (current_dsp_idx > 1) and "cyan" or "yellow", 2) end
local function reset_dsp() current_dsp_idx, current_solo_idx, current_bass_idx = 1, 1, 1; apply_af_now(); toast("AUDIO DSP", "Direct / Bit-Perfect (OFF)", "yellow", 2) end

local function toggle_loop_trk()
    local lf = mp.get_property("loop-file") or "no"
    if lf == "inf" or lf == "yes" then
        mp.set_property("loop-file", "no"); toast("LOOP TRACK", "OFF", "yellow", 1.8)
    else
        mp.set_property("loop-playlist", "no"); mp.set_property("loop-file", "inf"); toast("LOOP TRACK", "ON (Repeat Single Track)", "green", 1.8)
    end
    invalidate_telem(); request_redraw()
end

local function toggle_loop_dir()
    local lp = mp.get_property("loop-playlist") or "no"
    if lp == "inf" or lp == "yes" then
        mp.set_property("loop-playlist", "no"); toast("LOOP PLAYLIST", "OFF", "yellow", 1.8)
    else
        mp.set_property("loop-file", "no"); mp.set_property("loop-playlist", "inf"); toast("LOOP PLAYLIST", "ON (Repeat Folder)", "cyan", 1.8)
    end
    invalidate_telem(); request_redraw()
end

local function cycle_loop()
    local lf, lp = mp.get_property("loop-file") or "no", mp.get_property("loop-playlist") or "no"
    if lf == "inf" or lf == "yes" then
        mp.set_property("loop-file", "no"); mp.set_property("loop-playlist", "inf"); toast("LOOP MODE", "ALL (Folder Playlist)", "cyan", 1.8)
    elseif lp == "inf" or lp == "yes" then
        mp.set_property("loop-file", "no"); mp.set_property("loop-playlist", "no"); toast("LOOP MODE", "OFF", "yellow", 1.8)
    else
        mp.set_property("loop-playlist", "no"); mp.set_property("loop-file", "inf"); toast("LOOP MODE", "1 (Single Track)", "green", 1.8)
    end
    invalidate_telem(); request_redraw()
end

local function sync_sub_supp(sup)
    if sup then
        local st = mp.get_property_native("current-tracks/sub"); local ext = (st and st["external-filename"]) or ""
        if st and (ext:lower():match("%.lrc$") or lyrics_state.source == "LRC") then if saved_sub_vis == nil then saved_sub_vis = mp.get_property_bool("sub-visibility", true) end; if mp.get_property_bool("sub-visibility", true) then mp.set_property_bool("sub-visibility", false) end end
    elseif saved_sub_vis ~= nil then mp.set_property_bool("sub-visibility", saved_sub_vis); saved_sub_vis = nil end
end
local function get_telem(has_a)
    local now = mp.get_time(); if slow_cache and (now - slow_cache_time) < 0.45 and slow_cache.has_audio == has_a then return slow_cache end
    if not meta_cache then meta_cache = core.read_static_meta() end; slow_cache_time = now
    slow_cache = core.collect_telemetry(cfg, meta_cache, has_a, current_dsp_idx, current_solo_idx, current_bass_idx); return slow_cache
end

local function add_hit(id, x1, y1, x2, y2, fn) table.insert(ui_hits, { id = id, x1 = x1, y1 = y1, x2 = x2, y2 = y2, fn = fn }) end
local function draw_border(ass, x1, y1, x2, y2, col, alpha, r)
    if x2 <= x1 or y2 <= y1 then return end; local rad = math.max(0, gi(r or 0)); local vi = math.max(1, rad)
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", col, alpha)); ass:pos(0, 0); ass:draw_start()
    ass:rect_cw(x1 + rad, y1, x2 - rad, y1 + 1); ass:rect_cw(x1 + rad, y2 - 1, x2 - rad, y2)
    if (y2 - vi) > (y1 + vi) then ass:rect_cw(x1, y1 + vi, x1 + 1, y2 - vi); ass:rect_cw(x2 - 1, y1 + vi, x2, y2 - vi) end; ass:draw_stop()
end
local function draw_circle(ass, cx, cy, r, col, alpha) if r <= 0 then return end; ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", col, alpha)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(cx - r, cy - r, cx + r, cy + r, r); ass:draw_stop() end
local function draw_pill(ass, s, id, x1, y1, x2, y2, label, is_active, accent_col, fs_base, is_tab, on_click)
    if x2 <= x1 or y2 <= y1 then return end; local hov = (hovered_id == id); local r = math.max(2, gi((is_tab and 7 or 5.5) * s))
    local bg, ba, bc, bca, tc
    if is_tab and is_active then bg, ba, bc, bca, tc = accent_col, hov and "08" or "18", accent_col, "10", "080808"
    elseif is_active then bg, ba, bc, bca, tc = accent_col, hov and "48" or "62", accent_col, "35", cfg.color_white
    else bg, ba, bc, bca, tc = "181818", hov and "28" or "4A", hov and accent_col or "FFFFFF", hov and "45" or "D8", hov and cfg.color_white or "D0D0D0" end
    ass:new_event(); ass:append(string.format("{\\an7\\bord1\\shad0\\c&H%s&\\1a&H%s&\\3c&H%s&\\3a&H%s&}", bg, ba, bc, bca)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(x1, y1, x2, y2, r); ass:draw_stop()
    ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi((x1 + x2) * 0.5), gi((y1 + y2) * 0.5), cfg.font_face, math.max(11, gi((fs_base or 14.5) * s)), tc, label))
    if on_click then add_hit(id, x1, y1, x2, y2, on_click) end
end

local spk_grid = {
    { { id = "FL", label = "FL", solo = "front" }, { id = "C",   label = "C",   solo = "center" }, { id = "FR", label = "FR", solo = "front" } },
    { { id = "SL", label = "SL", solo = "side" },  { id = "LFE", label = "LFE", solo = "lfe" },    { id = "SR", label = "SR", solo = "side" } },
    { { id = "BL", label = "BL", solo = "rear" },  nil,                                            { id = "BR", label = "BR", solo = "rear" } },
}
local function spk_active(spk_id, has_a)
    if not has_a then return false end
    if current_solo_idx > 1 then return core.solo_modes[current_solo_idx].active_spk[spk_id] == true end
    if current_dsp_idx == 2 then return true end
    local eff = core.format_channels(mp.get_property("audio-out-params/channels") or ""); if eff == "" then eff = core.get_native_layout() end
    if eff == "7.1" then return true elseif eff == "5.1" then return spk_id ~= "BL" and spk_id ~= "BR" elseif eff == "4.0" then return spk_id == "FL" or spk_id == "FR" or spk_id == "SL" or spk_id == "SR" elseif eff == "1.0" or eff == "1" then return spk_id == "C" or spk_id == "FL" end
    return spk_id == "FL" or spk_id == "FR"
end

local function draw_spk_matrix(ass, scale, g, x1, x2, cur_y, spk_h, spk_gap_y, has_a, inter)
    glass.section_header(ass, cfg, g, x1, cur_y, has_a and (current_solo_idx > 1 and "SPEAKER [SOLO]" or "SPEAKER") or "SPEAKER [STANDBY]", has_a and (current_solo_idx > 1 and cfg.color_yellow or cfg.color_green) or cfg.color_gray)
    if has_a then ass:new_event(); ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(x2 - g.pad_x), gi(cur_y), cfg.font_face, math.max(8, gi(8.5 * scale)), cfg.color_gray, inter and "Click Channel or [Shift+B]" or "Press [Shift+B] Solo")) end
    cur_y = cur_y + g.section_step; local gx = gi(10 * scale); local sw = math.floor(((x2 - g.pad_x) - (x1 + g.pad_x) - gx * 2) / 3)
    for r, row in ipairs(spk_grid) do
        local ry = cur_y + (r - 1) * (spk_h + spk_gap_y)
        for c = 1, 3 do
            local spk = row[c]
            if spk then
                local rx, rx2, ry2 = (x1 + g.pad_x) + (c - 1) * (sw + gx), (x1 + g.pad_x) + (c - 1) * (sw + gx) + sw, ry + spk_h
                local act, hid = spk_active(spk.id, has_a), "spk_" .. spk.id; local hov = inter and (hovered_id == hid)
                ass:new_event(); ass:pos(0, 0); ass:draw_start()
                ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", act and ((current_solo_idx > 1) and cfg.color_yellow or ((current_dsp_idx == 2) and cfg.color_green or cfg.color_cyan)) or cfg.color_dark_box, act and (hov and "22" or "40") or (hov and "60" or "90")))
                ass:round_rect_cw(rx, ry, rx2, ry2, math.max(2, gi(4 * scale))); ass:draw_stop()
                ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s%s\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(rx + sw * 0.5), gi(ry + spk_h * 0.5), cfg.font_face, act and "\\b1" or "\\b0", math.max(8, gi(9.5 * scale)), hov and cfg.color_cyan or (act and cfg.color_white or cfg.color_gray), spk.label))
                if inter then local st = spk.solo; add_hit(hid, rx, ry, rx2, ry2, function() set_solo(st) end) end
            end
        end
    end
    return cur_y + (3 * spk_h) + (2 * spk_gap_y)
end

local function draw_lyrics(ass, s, g, lx1, ly1, lx2, ly2, spc)
    if lx2 <= lx1 or ly2 <= ly1 then return end
    ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H5C&}"); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(lx1, ly1, lx2, ly2, math.max(2, gi(6 * s))); ass:draw_stop()
    local ac = (not lyrics_state.has_lyrics) and cfg.color_gray or (lyrics_state.synced and cfg.color_green or cfg.color_yellow)
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H55&}", ac)); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(lx1, ly1, lx2, ly1 + math.max(1, gi(1.4 * s))); ass:draw_stop()
    local pad, hy = gi(12 * s), ly1 + gi(7 * s); glass.section_header(ass, cfg, g, lx1 - g.pad_x + pad, hy, "LYRICS", ac)
    local btxt = (not lyrics_state.has_lyrics) and "NO LYRICS" or (lyrics_state.synced and ((lyrics_state.enhanced and "ENHANCED LRC" or ("SYNCED " .. lyrics_state.source)) .. ((math.abs(lyrics_offset) > 0.01) and string.format(" %s %+.1fs", SYM_BULLET, lyrics_offset) or "")) or ("UNSYNCED " .. lyrics_state.source))
    ass:new_event(); ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(lx2 - pad), gi(hy), cfg.font_face, math.max(10, gi(11.5 * s)), (lyrics_state.has_lyrics and lyrics_state.synced) and cfg.color_cyan or cfg.color_gray, btxt))
    local iw, cx, sy1, sy2 = (lx2 - pad) - (lx1 + pad), gi((lx1 + lx2) * 0.5), hy + gi(22 * s), ly2 - gi(6 * s); local sh, cy = math.max(32, sy2 - sy1), gi((sy1 + sy2) * 0.5)
    if not lyrics_state.has_lyrics or not lyrics_visible then ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord0\\shad0}%s", cx, cy, cfg.font_face, math.max(14, gi(19 * s)), cfg.color_gray, lyrics_state.has_lyrics and "Lyrics Hidden" or (SYM_NOTE .. "  No lyrics available  " .. SYM_NOTE))); return end
    local pos, dur, lines, n = mp.get_property_number("time-pos", 0) + lyrics_offset, mp.get_property_number("duration", 0), lyrics_state.lines, #lyrics_state.lines
    if lyrics_state.synced then
        local aidx = 0; for i = 1, n do if lines[i].time <= pos then aidx = i else break end end
        local fit = math.max(0.78, math.min(spc and 1.85 or 1.38, sh / (spc and (230 * s) or (134 * s))))
        local ff, fn, fa, s1, s2 = math.max(14, gi(19.0 * s * fit)), math.max(17, gi(23.0 * s * fit)), math.max(22, gi(33.0 * s * fit)), gi(48 * s * fit), gi(92 * s * fit)
        if not spc then fn = math.max(14, math.min(fn, gi(sh * 0.19))); fa = math.max(18, math.min(fa, gi(sh * 0.25))); s1 = math.max(gi(fa * 0.92), math.min(s1, gi(sh * 0.31))) end
        local atxt, spp, intro = SYM_NOTE .. "  Instrumental / Intro  " .. SYM_NOTE, 0.0, (aidx == 0)
        if not intro then
            local cur = lines[aidx]; atxt = cur.text
            if cur.words and #cur.words >= 2 then
                local nt, tw, ss, wf = (aidx < n) and lines[aidx + 1].time or math.max(cur.time + 4.0, dur), math.max(1.0, core.estimate_width(atxt, fa)), "", 0.0
                for wi, w in ipairs(cur.words) do
                    local wn = (wi < #cur.words) and cur.words[wi + 1].time or nt
                    if pos >= wn then ss = ss .. w.text elseif pos >= w.time then wf = (core.estimate_width(ss, fa) + core.estimate_width(w.text, fa) * clamp01((pos - w.time) / math.max(0.05, wn - w.time))) / tw; break else wf = core.estimate_width(ss, fa) / tw; break end
                    if wi == #cur.words then wf = 1.0 end
                end
                spp = clamp01(wf)
            else spp = clamp01((pos - cur.time) / math.max(0.25, ((aidx < n) and lines[aidx + 1].time or math.max(cur.time + 4.5, dur)) - cur.time)) end
        end
        local function ctx(idx, yo, fs, ah) if idx < 1 or idx > n then return end; local ly = cy + yo; if ly < sy1 + fs * 0.52 or ly > sy2 - fs * 0.52 then return end; ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\alpha&H%s&\\bord0\\shad0}%s", cx, gi(ly), cfg.font_face, gi(fs), cfg.color_white, ah, fit_width(lines[idx].text, fs, iw - gi(8 * s)))) end
        if spc then ctx(aidx - 2, -s2, ff, "A8") end; ctx(aidx - 1, -s1, fn, "62")
        local da = fit_width(atxt, fa, iw - gi(16 * s)); local ew = math.min(iw - gi(16 * s), core.estimate_width(da, fa)); local tx1, tx2 = gi(cx - ew * 0.5 - 6 * s), gi(cx + ew * 0.5 + 6 * s); local ph = math.min(gi((iw - 6 * s) * 0.5), gi(ew * 0.5 + 22 * s))
        ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&H1C1C1C&\\alpha&H55&}"); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(cx - ph, cy - gi(fa * 0.68), cx + ph, cy + gi(fa * 0.68), math.max(3, gi(6 * s))); ass:draw_stop()
        ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\alpha&H28&\\bord0\\shad0}%s", cx, cy, cfg.font_face, gi(fa), intro and cfg.color_cyan or cfg.color_white, da))
        if not intro and spp > 0.005 then local sx = gi(tx1 + (tx2 - tx1) * spp); if sx > tx1 then ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0\\clip(%d,%d,%d,%d)}%s", cx, cy, cfg.font_face, gi(fa), cfg.color_green, tx1, gi(cy - fa), sx, gi(cy + fa), da)) end end
        ctx(aidx + 1, s1, fn, "45"); if spc then ctx(aidx + 2, s2, ff, "88") end
    else
        local fp, ls = math.max(15, gi((spc and 27.0 or 22.0) * s)), math.max(24, gi((spc and 46 or 35) * s)); local mv = math.max(2, math.min(spc and 8 or 3, math.floor(sh / ls)))
        local si = math.max(1, math.min(math.max(1, n - mv + 1), 1 + gi(((dur > 0) and clamp01(pos / dur) or 0.0) * math.max(0, n - mv))))
        local ty = sy1 + math.floor((sh - math.min(n, mv) * ls) * 0.5)
        for k = 0, mv - 1 do local idx = si + k; if idx <= n then ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\alpha&H18&\\bord0\\shad0}%s", cx, gi(ty + k * ls + ls * 0.5), cfg.font_face, gi(fp), cfg.color_white, fit_width(lines[idx].text, fp, iw - gi(10 * s)))) end end
    end
end

local function draw_transport(ass, s, dx1, dy1, dx2, dy2)
    if dx2 <= dx1 or dy2 <= dy1 then return end; local cx, bx1, bx2, dr = gi((dx1 + dx2) * 0.5), dx1 - gi(4 * s), dx2 + gi(4 * s), math.max(3, gi(7 * s))
    ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H4A&}"); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(bx1, dy1, bx2, dy2, dr); ass:draw_stop()
    draw_border(ass, bx1, dy1, bx2, dy2, "FFFFFF", "DC", dr)
    local sx1, sx2 = dx1 + gi(10 * s), dx2 - gi(10 * s); local sb_y1, sb_h = dy1 + gi(16 * s), math.max(5, gi(6.4 * s)); local sb_y2 = sb_y1 + sb_h
    sb_box = { x1 = sx1, y1 = sb_y1, x2 = sx2, y2 = sb_y2, hit_y1 = sb_y1 - gi(13 * s), hit_y2 = sb_y2 + gi(13 * s) }
    local pos, dur, cs, now_t = mp.get_property_number("time-pos", 0), mp.get_property_number("duration", 0), mp.get_property_number("demuxer-cache-duration", 0), mp.get_time()
    local ratio, sbr = is_dragging_seek and drag_ratio or ((now_t < seek_pending_until) and seek_pending_ratio or ((dur > 0) and clamp01(pos / dur) or 0.0)), math.max(2, gi(3.2 * s))
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H55&}", cfg.color_dark_box)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sx1, sb_y1, sx2, sb_y2, sbr); ass:draw_stop()
    if dur > 0 and cs > 0 and not is_dragging_seek then local cb = sx1 + gi((sx2 - sx1) * clamp01((pos + cs) / dur)); if cb > sx1 then ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&HB0&}", cfg.color_cyan)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sx1, sb_y1, cb, sb_y2, sbr); ass:draw_stop() end end
    local px = sx1 + gi((sx2 - sx1) * ratio); if px > sx1 then ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_green)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sx1, sb_y1, px, sb_y2, sbr); ass:draw_stop() end
    local hot = (hovered_id == "seekbar") or is_dragging_seek; draw_circle(ass, px, gi((sb_y1 + sb_y2) * 0.5), math.max(4, gi((hot and 8.8 or 6.8) * s)), cfg.color_white, "00")
    if hot and dur > 0 then
        local tr = is_dragging_seek and drag_ratio or clamp01((mouse_x - sx1) / math.max(1, sx2 - sx1)); local ts = util.format_time.mmss(tr * dur)
        local tw, th = gi((#ts * 7.2 + 20) * s), gi(21 * s); local tx1 = math.max(sx1, math.min(sx2 - tw, sx1 + gi((sx2 - sx1) * tr - tw * 0.5))); local ty2 = sb_y1 - gi(8 * s)
        ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&H0D0D0D&\\alpha&H12&}"); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(tx1, ty2 - th, tx1 + tw, ty2, math.max(2, gi(4 * s))); ass:draw_stop()
        ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(tx1 + tw * 0.5), gi(ty2 - th * 0.5), cfg.font_face, math.max(9, gi(10.4 * s)), cfg.color_green, ts))
    end
    local tfs, ty = math.max(10, gi(11.4 * s)), sb_y2 + gi(7 * s); local disp_t = (is_dragging_seek or now_t < seek_pending_until) and (ratio * dur) or pos
    ass:new_event(); ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(sx1), gi(ty), cfg.font_face, tfs, cfg.color_white, util.format_time.mmss(disp_t)))
    ass:new_event(); ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(sx2), gi(ty), cfg.font_face, tfs, cfg.color_gray, util.format_time.mmss(dur)))
    local pr = math.max(16, gi(35 * s)); local rcy = math.min(dy2 - pr - gi(10 * s), gi(((ty + tfs) + dy2) * 0.50)); local paused = mp.get_property_bool("pause", false)
    local phov = (hovered_id == "tr_play"); if phov then draw_circle(ass, cx, rcy, pr + gi(5 * s), cfg.color_green, "B0") end
    draw_circle(ass, cx, rcy, pr + (phov and gi(2 * s) or 0), cfg.color_green, phov and "00" or "0A")
    ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&H080808&}"); ass:pos(0, 0); ass:draw_start()
    if paused then ass:move_to(cx - gi(9.5 * s), rcy - gi(15 * s)); ass:line_to(cx + gi(15.5 * s), rcy); ass:line_to(cx - gi(9.5 * s), rcy + gi(15 * s))
    else local bw, bh, bg = math.max(4, gi(6.2 * s)), gi(14 * s), gi(4.6 * s); ass:rect_cw(cx - bg - bw, rcy - bh, cx - bg, rcy + bh); ass:rect_cw(cx + bg, rcy - bh, cx + bg + bw, rcy + bh) end
    ass:draw_stop(); add_hit("tr_play", cx - pr, rcy - pr, cx + pr, rcy + pr, function() mp.commandv("cycle", "pause") end)
    local no, nh, bw, nav_h, tw = pr + gi(42 * s), gi(25 * s), math.max(3, gi(4.0 * s)), gi(13.0 * s), gi(16.0 * s)
    local px1, nx1 = cx - no, cx + no
    local pcol = (hovered_id == "tr_prev") and cfg.color_cyan or cfg.color_white; local p_l = px1 - math.floor((bw + tw) * 0.5); local p_m = p_l + bw; local p_r = p_m + tw
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", pcol)); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(p_l, rcy - nav_h, p_m, rcy + nav_h); ass:draw_stop()
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", pcol)); ass:pos(0, 0); ass:draw_start(); ass:move_to(p_r, rcy - nav_h); ass:line_to(p_m, rcy); ass:line_to(p_r, rcy + nav_h); ass:draw_stop()
    add_hit("tr_prev", px1 - nh, rcy - nh, px1 + nh, rcy + nh, function() mp.commandv("playlist-prev") end)
    local ncol = (hovered_id == "tr_next") and cfg.color_cyan or cfg.color_white; local n_l = nx1 - math.floor((bw + tw) * 0.5); local n_m = n_l + tw; local n_r = n_m + bw
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", ncol)); ass:pos(0, 0); ass:draw_start(); ass:move_to(n_l, rcy - nav_h); ass:line_to(n_m, rcy); ass:line_to(n_l, rcy + nav_h); ass:draw_stop()
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", ncol)); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(n_m, rcy - nav_h, n_r, rcy + nav_h); ass:draw_stop()
    add_hit("tr_next", nx1 - nh, rcy - nh, nx1 + nh, rcy + nh, function() mp.commandv("playlist-next") end)
    local lf, lp = mp.get_property("loop-file") or "no", mp.get_property("loop-playlist") or "no"
    local llbl = (lf == "inf" or lf == "yes") and "LOOP: 1" or ((lp == "inf" or lp == "yes") and "LOOP: ALL" or "LOOP: OFF")
    local lon, lcol = (lf == "inf" or lf == "yes" or lp == "inf" or lp == "yes"), (lf == "inf" or lf == "yes") and cfg.color_green or cfg.color_cyan
    local lpw, lph = math.min(gi(126 * s), math.max(gi(74 * s), (px1 - nh) - sx1 - gi(8 * s))), math.max(28, gi(38 * s))
    draw_pill(ass, s, "tr_loop", sx1, rcy - math.floor(lph * 0.5), sx1 + lpw, rcy + math.floor(lph * 0.5), llbl, lon, lcol, 15.5, false, cycle_loop)
    local vol, mute = (drag_vol ~= nil) and drag_vol or mp.get_property_number("volume", 100), (drag_vol == nil) and mp.get_property_bool("mute", false)
    local vk_max = math.max(3, gi(7.0 * s)); local vkr = math.max(3, gi(((hovered_id == "vol_slider" or is_dragging_vol) and 7.0 or 5.5) * s))
    local vsx2 = sx2 - vk_max; local vsw = math.max(gi(38 * s), math.min(gi(104 * s), math.floor(vsx2 - (nx1 + nh) - gi(48 * s))))
    local vsh = math.max(5, gi(6.0 * s)); local vsx1, vsy1 = vsx2 - vsw, rcy - math.floor(vsh * 0.5)
    vol_box = { x1 = vsx1, y1 = vsy1, x2 = vsx2, y2 = vsy1 + vsh, hit_y1 = rcy - gi(15 * s), hit_y2 = rcy + gi(15 * s) }
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H55&}", cfg.color_dark_box)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(vsx1, vsy1, vsx2, vsy1 + vsh, sbr); ass:draw_stop()
    local vx = vsx1 + gi(vsw * clamp01((mute and 0 or vol) / 100)); if vx > vsx1 then ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", mute and cfg.color_red or cfg.color_yellow)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(vsx1, vsy1, vx, vsy1 + vsh, sbr); ass:draw_stop() end
    draw_circle(ass, vx, rcy, vkr, cfg.color_white, "00")
    local vfs, vtx2 = math.max(11, gi(12.8 * s)), vsx1 - gi(10 * s)
    ass:new_event(); ass:append(string.format("{\\an6\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(vtx2), gi(rcy), cfg.font_face, vfs, (hovered_id == "tr_mute") and cfg.color_cyan or (mute and cfg.color_red or cfg.color_yellow), mute and "MUTE" or string.format("%d%%", gi(vol))))
    add_hit("tr_mute", vtx2 - gi(42 * s), rcy - gi(15 * s), vtx2, rcy + gi(15 * s), function() mp.commandv("cycle", "mute") end)
end

local function draw_playlist_tab(ass, s, g, px1, py1, px2, py2, trans)
    if px2 <= px1 or py2 <= py1 then return end
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H080808&\\alpha&H%s&}", trans and "4A" or "06")); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(px1, py1, px2, py2, math.max(2, gi(6 * s))); ass:draw_stop()
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H40&}", cfg.color_cyan)); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(px1, py1, px2, py1 + math.max(1, gi(1.5 * s))); ass:draw_stop()
    local pad, hy = gi(14 * s), py1 + gi(10 * s); local ltop, fh = hy + gi(32 * s), gi(56 * s); local lbot = py2 - fh - gi(6 * s)
    local rstep, rfs, bfs = math.max(28, gi(37.0 * s)), math.max(14, gi(18.5 * s)), math.max(11, gi(13.5 * s))
    local mv = math.max(4, math.floor((lbot - ltop) / rstep)); local mvc = (mv ~= pl_last_max_vis); pl_last_max_vis = mv; pl_rect.max_vis = mv
    pl_list_box = { x1 = px1, y1 = ltop, x2 = px2, y2 = lbot }
    if pl_dirty then pl_dirty = false; pl_items, pl_playing_disp = core.rebuild_folder_playlist(); if #pl_items > 0 then local ms = math.max(1, #pl_items - mv + 1); pl_selected = math.max(1, math.min(#pl_items, pl_selected)); if (not pl_focused) and pl_playing_disp > 0 then pl_selected = pl_playing_disp; pl_scroll_top = math.max(1, math.min(ms, pl_playing_disp - math.floor(mv / 2))) else pl_scroll_top = math.max(1, math.min(ms, pl_scroll_top)) end end
    elseif mvc and #pl_items > 0 then local ai = pl_focused and pl_selected or pl_playing_disp; if ai > 0 and (ai < pl_scroll_top or ai >= pl_scroll_top + mv) then pl_scroll_top = math.max(1, math.min(math.max(1, #pl_items - mv + 1), ai - math.floor(mv / 2))) end end
    glass.section_header(ass, cfg, g, px1 - g.pad_x + pad, hy, "FOLDER QUEUE", cfg.color_cyan)
    ass:new_event(); ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%02d / %02d  TRACKS", gi(px2 - pad), gi(hy), cfg.font_face, math.max(11, gi(13.0 * s)), cfg.color_cyan, gi(pl_playing_disp), gi(#pl_items)))
    local dy = py2 - fh; ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HDA&}"); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(px1 + pad, dy, px2 - pad, dy + 1); ass:draw_stop()
    local lf, lp = mp.get_property("loop-file") or "no", mp.get_property("loop-playlist") or "no"; local lto, lpo = (lf == "inf" or lf == "yes"), (lp == "inf" or lp == "yes")
    local pw = math.floor(((px2 - px1) - (pad * 2) - gi(10 * s)) * 0.5)
    draw_pill(ass, s, "pl_loop_trk", px1 + pad, dy + gi(8 * s), px1 + pad + pw, py2 - gi(6 * s), "[l] Loop Track" .. (lto and " (ON)" or ""), lto, cfg.color_green, 16.5, false, toggle_loop_trk)
    draw_pill(ass, s, "pl_loop_dir", px2 - pad - pw, dy + gi(8 * s), px2 - pad, py2 - gi(6 * s), "[L] Loop Folder" .. (lpo and " (ON)" or ""), lpo, cfg.color_cyan, 16.5, false, toggle_loop_dir)
    local total = #pl_items; if total == 0 then ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord0\\shad0}No sibling audio files in folder", gi((px1 + px2) * 0.5), gi((ltop + lbot) * 0.5), cfg.font_face, math.max(13, gi(17 * s)), cfg.color_gray)); return end
    local ms = math.max(1, total - mv + 1); pl_scroll_top = math.max(1, math.min(ms, pl_scroll_top))
    local hsb, rl = (total > mv), px1 + pad; local rr = px2 - pad - (hsb and gi(12 * s) or 0); local nmp, cy, last = math.max(80, (rr - rl) - gi(114 * s)), ltop, math.min(total, pl_scroll_top + mv - 1)
    for i = pl_scroll_top, last do
        local it = pl_items[i]; local ry1, ry2 = cy, cy + rstep - gi(3 * s); local rcy = gi((ry1 + ry2) * 0.5); local act = (pl_focused and i == pl_selected) or (hovered_id == ("pl_row_" .. i))
        local rpi, ri = it.pl_idx, i; add_hit("pl_row_" .. i, rl, ry1, rr, ry2, function() pl_selected = ri; mp.set_property_number("playlist-pos", rpi - 1) end)
        if act or it.playing then ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", act and cfg.color_dark_box or cfg.color_green, act and "48" or "E2")); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(rl, ry1, rr, ry2, math.max(3, gi(5 * s))); ass:draw_stop() end
        ass:new_event(); ass:append(string.format("{\\an4\\pos(%d,%d)\\fn%s\\b%d\\fs%d\\bord0\\shad0}{\\c&H%s&}%s  {\\c&H%s&}%s", gi(rl + 8 * s), rcy, cfg.font_face, (act or it.playing) and 1 or 0, rfs, it.playing and cfg.color_green or (act and cfg.color_cyan or cfg.color_gray), it.playing and SYM_ACTIVE or (act and SYM_PLAY or SYM_EMPTY), act and cfg.color_white or (it.playing and cfg.color_green or cfg.color_gray), fit_width(string.format("%02d. %s", it.disp_idx, it.raw_name), rfs, nmp)))
        local rt = it.playing and "PLAYING" or it.ext; if rt ~= "" then ass:new_event(); ass:append(string.format("{\\an6\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(rr - 8 * s), rcy, cfg.font_face, bfs, it.playing and cfg.color_green or (act and cfg.color_cyan or cfg.color_gray), rt)) end; cy = cy + rstep
    end
    if hsb then local sw = math.max(4, gi(4.5 * s)); local sb1, sb2, sy2 = px2 - pad - sw, px2 - pad, cy - gi(3 * s); local sh = math.max(12, sy2 - ltop); local th = math.max(gi(18 * s), math.floor(sh * (mv / total))); local ty = ltop + math.floor((sh - th) * ((pl_scroll_top - 1) / ms)); ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H85&}", cfg.color_dark_box)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sb1, ltop, sb2, sy2, sw * 0.5); ass:draw_stop(); ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H25&}", cfg.color_green)); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sb1, ty, sb2, ty + th, sw * 0.5); ass:draw_stop() end
end

local function draw_stats_tab(ass, s, info, sx1, sy1, sx2, sy2, trans)
    if sx2 <= sx1 or sy2 <= sy1 then return end
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H080808&\\alpha&H%s&}", trans and "4A" or "06")); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sx1, sy1, sx2, sy2, math.max(2, gi(6 * s))); ass:draw_stop()
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H40&}", cfg.color_green)); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(sx1, sy1, sx2, sy1 + math.max(1, gi(1.5 * s))); ass:draw_stop()
    local sg = glass.metrics(s, { pad_x = 14 }); local eh = gi(18 * s) + (sg.section_step + 3 * gi(19 * s) + 2 * gi(5 * s) + gi(10 * s)) + (3 * sg.section_step) + (2 * sg.section_gap) + (14 * sg.row_step) + gi(22 * s)
    local fit = math.min(1.06, ((sy2 - sy1) - gi(10 * s)) / math.max(1, eh)); local ts = s * fit; sg = glass.metrics(ts, { pad_x = gi(14 / fit) }); local cy = sy1 + gi(9 * ts)
    ass:new_event(); ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(sx1 + sg.pad_x), gi(cy), cfg.font_face, math.max(9, gi(10.5 * ts)), cfg.color_white, fit_width(info.artist .. " - " .. info.title, math.max(9, gi(10.5 * ts)), (sx2 - sx1) - sg.pad_x * 2)))
    cy = draw_spk_matrix(ass, ts, sg, sx1, sx2, cy + gi(17 * ts), math.max(14, gi(19 * ts)), math.max(3, gi(5 * ts)), true, true) + gi(9 * ts)
    glass.sections(ass, cfg, sg, sx1, sx2, cy, { { title = "SIGNAL", items = info.signal_items }, { title = "AUDIO", items = info.audio_items }, { title = "METADATA", items = info.meta_items } })
    ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord0\\shad0}[i/TAB] Player  %s  [Shift+A] DSP  %s  [B] Bass  %s  [Shift+B] Solo", gi((sx1 + sx2) * 0.5), gi(sy2 - 14 * ts), cfg.font_face, math.max(8, gi(8.4 * ts)), cfg.color_gray, SYM_BULLET, SYM_BULLET, SYM_BULLET))
end

local function draw_cover_block(ass, s, info, has_art, cx1, cx2, ax1, ay1, ax2, ay2, ylim, slot_bot)
    local cx, cw = gi((cx1 + cx2) * 0.5), cx2 - cx1; local cl, ct = gi(14 * s), math.max(2, gi(2.2 * s))
    if not has_art then
        local sz, acx, acy = ax2 - ax1, gi((ax1 + ax2) * 0.5), gi((ay1 + ay2) * 0.5)
        ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&H101010&\\alpha&H48&}"); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(ax1, ay1, ax2, ay2, math.max(3, gi(8 * s))); ass:draw_stop()
        draw_circle(ass, acx, acy, gi(sz * 0.36), cfg.color_green, "E4"); draw_circle(ass, acx, acy, gi(sz * 0.33), "1C1C1C", "14")
        draw_circle(ass, acx, acy, gi(sz * 0.21), cfg.color_cyan, "C8"); draw_circle(ass, acx, acy, gi(sz * 0.20), "151515", "14")
        draw_circle(ass, acx, acy, gi(sz * 0.11), cfg.color_green, "20"); draw_circle(ass, acx, acy, math.max(3, gi(sz * 0.028)), "0A0A0A", "00")
        ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s  NO COVER ART", acx, gi(ay2 - 14 * s), cfg.font_face, math.max(8, gi(8.6 * s)), cfg.color_gray, SYM_NOTE))
    else
        local vt = resolve_tracks()
        local rw = (vt and vt["demux-w"]) or mp.get_property_number("video-params/w", 0) or mp.get_property_number("width", 0) or 0
        local rh = (vt and vt["demux-h"]) or mp.get_property_number("video-params/h", 0) or mp.get_property_number("height", 0) or 0
        if rw > 0 and rh > 0 then
            local tag = string.format("%dx%d", gi(rw), gi(rh)); local bfs = math.max(8, gi(9.0 * s))
            local tw, th = gi(#tag * 5.8 * (bfs / 9.0) + 14 * s), math.max(16, gi(18 * s)); local tx2, ty2 = ax2 - gi(8 * s), ay2 - gi(8 * s)
            ass:new_event(); ass:append("{\\an7\\bord1\\shad0\\c&H0A0A0A&\\1a&H30&\\3c&HFFFFFF&\\3a&HD0&}"); ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(tx2 - tw, ty2 - th, tx2, ty2, math.max(2, gi(3.5 * s))); ass:draw_stop()
            ass:new_event(); ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(tx2 - tw * 0.5), gi(ty2 - th * 0.5), cfg.font_face, bfs, cfg.color_cyan, tag))
        end
    end
    draw_border(ass, ax1, ay1, ax2, ay2, "FFFFFF", "C8")
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H18&}", cfg.color_green)); ass:pos(0, 0); ass:draw_start()
    ass:rect_cw(ax1 - ct, ay1 - ct, ax1 + cl, ay1); ass:rect_cw(ax1 - ct, ay1, ax1, ay1 + cl)
    ass:rect_cw(ax2 - cl, ay1 - ct, ax2 + ct, ay1); ass:rect_cw(ax2, ay1, ax2 + ct, ay1 + cl)
    ass:rect_cw(ax1 - ct, ay2, ax1 + cl, ay2 + ct); ass:rect_cw(ax1 - ct, ay2 - cl, ax1, ay2)
    ass:rect_cw(ax2 - cl, ay2, ax2 + ct, ay2 + ct); ass:rect_cw(ax2, ay2 - cl, ax2 + ct, ay2); ass:draw_stop()
    local cy = math.min(ylim - gi(74 * s), math.max(ay2, slot_bot or ay2) + gi(10 * s)); local tfs, afs = math.max(13, gi(17 * s)), math.max(10, gi(12 * s))
    ass:new_event(); ass:append(string.format("{\\an8\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s", cx, gi(cy), cfg.font_face, tfs, cfg.color_white, fit_width(info.title, tfs, cw - gi(8 * s))))
    cy = cy + tfs + gi(4 * s)
    ass:new_event(); ass:append(string.format("{\\an8\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s", cx, gi(cy), cfg.font_face, afs, cfg.color_green, fit_width((info.album_full ~= "") and (info.artist .. "  " .. SYM_BULLET .. "  " .. info.album_full) or info.artist, afs, cw - gi(8 * s))))
    cy = cy + afs + gi(10 * s)
    local qh, qg = math.max(26, gi(34 * s)), gi(6 * s); local qy2 = math.min(ylim, cy + qh)
    local pills = {
        { id = "qp_dsp",  lbl = "DSP: "  .. core.dsp_presets[current_dsp_idx].short,   on = current_dsp_idx > 1,  col = cfg.color_cyan,   fn = cycle_dsp },
        { id = "qp_bass", lbl = "BASS: " .. core.bass_presets[current_bass_idx].short, on = current_bass_idx > 1, col = cfg.color_yellow, fn = cycle_bass },
        { id = "qp_solo", lbl = "CH: "   .. core.solo_modes[current_solo_idx].short,   on = current_solo_idx > 1, col = cfg.color_yellow, fn = cycle_solo },
    }
    local pwe, px = math.floor((cw - (qg * (#pills - 1))) / #pills), cx1
    for _, p in ipairs(pills) do draw_pill(ass, s, p.id, px, cy, px + pwe, qy2, p.lbl, p.on, p.col, 15.0, false, p.fn); px = px + pwe + qg end
    return qy2
end

local function draw_spotify_ui(d, has_art)
    audio_layout_owned = true; ui_hits = {}; local info = get_telem(true)
    local is_wide = (d.w > d.h * 1.15)
    local s = is_wide and math.max(0.82, math.min(d.w / 1000, d.h / 680)) or math.max(0.72, math.min(d.w / 460, d.h / 820))
    local mx, my = gi((is_wide and 20 or 10) * s), gi((is_wide and 16 or 10) * s)
    local x1, y1, x2, y2 = mx, my, d.w - mx, d.h - my
    if not is_wide then s = math.max(0.72, math.min((x2 - x1) / 440, (y2 - y1) / 780)) end
    pl_rect.x1, pl_rect.y1, pl_rect.x2, pl_rect.y2 = x1, y1, x2, y2
    set_pl_prop(string.format("%d,%d,%d,%d", gi(x1), gi(y1), gi(x2), gi(y2)))

    local pad = gi(16 * s); local g = glass.metrics(s, { pad_x = pad })
    local hdr_h, dock_h = gi(is_wide and (56 * s) or (72 * s)), gi(is_wide and (148 * s) or (162 * s))
    local by1, by2 = y1 + hdr_h + gi(8 * s), y2 - dock_h - gi(8 * s)
    local col_w = (x2 - pad) - (x1 + pad)
    local sp = vo_spec or core.get_vo_spec(vis_opts.quality)

    local lx1, lx2, rx1, rx2, vo_x1, vo_y1, vo_x2, vo_y2, box_vx1, box_vy1, box_vw, box_vh
    if is_wide then
        local vo_top = y1 + gi(12 * s)
        local vo_h = math.max(120, by2 - vo_top)
        local lw = math.min(gi(col_w * 0.40), gi(vo_h * 0.58))
        lx1, lx2 = x1 + pad, x1 + pad + lw
        rx1, rx2 = lx2 + gi(18 * s), x2 - pad
        box_vx1, box_vy1, box_vw, box_vh = lx1, vo_top, lw, vo_h
        if has_art then
            vo_x1, vo_y1, vo_x2, vo_y2 = lx1, vo_top, lx2, by2
        else
            vo_x1, vo_y1, vo_x2, vo_y2 = x1, y1, x2, y2
        end
    else
        lx1, lx2 = x1 + pad, x2 - pad
        vo_x1, vo_y1, vo_x2, vo_y2 = x1, y1, x2, y2
        box_vx1, box_vy1, box_vw, box_vh = x1, y1, x2 - x1, y2 - y1
    end

    local vo_w, vo_h_px = math.max(1, vo_x2 - vo_x1), math.max(1, vo_y2 - vo_y1)
    if is_wide and not has_art then
        set_aspect_safe(vo_w / vo_h_px); set_keepaspect_safe(true); set_panscan_safe(1.0)
    else
        set_aspect_safe(-1); set_keepaspect_safe(true); set_panscan_safe(0)
    end
    set_vo_margins(vo_x1 / d.w, (d.w - vo_x2) / d.w, vo_y1 / d.h, (d.h - vo_y2) / d.h)

    local sf_exp = math.min(box_vw / sp.cw, box_vh / sp.ch)
    local exp_w, exp_h = sp.cw * sf_exp, sp.ch * sf_exp
    local rnd_x1, rnd_y1 = box_vx1 + (box_vw - exp_w) * 0.5, box_vy1 + (box_vh - exp_h) * 0.5
    local sf = sf_exp
    if has_art and d.ml and d.mr and d.mt and d.mb then
        local ren_w, ren_h = d.w - d.ml - d.mr, d.h - d.mt - d.mb
        if math.abs(d.ml - rnd_x1) <= 4 and math.abs(d.mt - rnd_y1) <= 4 and math.abs(ren_w - exp_w) <= 4 and math.abs(ren_h - exp_h) <= 4 then
            rnd_x1, rnd_y1 = d.ml, d.mt
            sf = math.min(ren_w / sp.cw, ren_h / sp.ch)
        end
    end

    local ax1 = gi(rnd_x1 + sp.ax * sf)
    local ay1 = gi(rnd_y1 + sp.ay * sf)
    local ax2 = gi(rnd_x1 + (sp.ax + sp.aw) * sf)
    local ay2 = gi(rnd_y1 + (sp.ay + sp.ah) * sf)

    mp.set_property("user-data/audio-cover-rect", string.format("%d,%d,%d,%d", ax1, ay1, ax2, ay2))

    local vis_on = hud_enabled and audio_player_mode; local cutouts = {}
    if has_art and (is_wide or active_tab == "player") then
        cutouts = { { ax1, ay1, ax2, ay2 } }
    end

    local ass = assdraw.ass_new(); local cr = math.max(3, gi(8 * s))
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H080A09&\\alpha&H%s&}", ((is_wide or active_tab == "player") and vis_on) and "88" or cfg.bg_alpha))
    ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(x1, y1, x2, y2, cr)
    for _, c in ipairs(cutouts) do ass:move_to(c[1], c[2]); ass:line_to(c[1], c[4]); ass:line_to(c[3], c[4]); ass:line_to(c[3], c[2]) end; ass:draw_stop()
    draw_border(ass, x1, y1, x2, y2, "FFFFFF", "E0", cr)
    ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H10&}", cfg.color_green)); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(x1 + cr, y1, x2 - cr, y1 + math.max(2, gi(2.5 * s))); ass:draw_stop()
    local qp = { info.clean_codec }; if info.abr_short and info.abr_short ~= "" then table.insert(qp, info.abr_short) end; if info.sr_short and info.sr_short ~= "" then table.insert(qp, info.sr_short) end; if info.ch_label and info.ch_label ~= "" then table.insert(qp, info.ch_label) end
    local qstr, hfs, dr = table.concat(qp, " " .. SYM_BULLET .. " "), math.max(9, gi(10.2 * s)), math.max(3, gi(3.4 * s))
    if is_wide then
        local dcx, dcy = x1 + pad + dr, y1 + gi(hdr_h * 0.52); ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_green)); ass:pos(0, 0); ass:draw_start(); ass:move_to(dcx, dcy - dr); ass:line_to(dcx + dr, dcy); ass:line_to(dcx, dcy + dr); ass:line_to(dcx - dr, dcy); ass:draw_stop()
        ass:new_event(); ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord0\\shad0}{\\c&H%s&}%s  {\\c&H%s&}[%s]", gi(dcx + dr + 8 * s), gi(y1 + (hdr_h - hfs) * 0.52), cfg.font_face, hfs, cfg.color_white, fit_width(info.track_info_str:upper(), hfs, col_w * 0.25), cfg.color_cyan, qstr))
        local th, tg, tw = gi(38 * s), gi(8 * s), math.min(gi(148 * s), math.floor(col_w * 0.17)); local ty1, xs2 = y1 + gi((hdr_h - th) * 0.52), x2 - pad; local xl2, xp2 = xs2 - tw - tg, xs2 - tw * 2 - tg * 2
        draw_pill(ass, s, "tab_play", xp2 - tw, ty1, xp2, ty1 + th, "NOW PLAYING", active_tab == "player", cfg.color_green, 15.2, true, function() switch_tab("player") end)
        draw_pill(ass, s, "tab_list", xl2 - tw, ty1, xl2, ty1 + th, "PLAYLIST", active_tab == "playlist", cfg.color_cyan, 15.2, true, function() switch_tab("playlist") end)
        draw_pill(ass, s, "tab_stats", xs2 - tw, ty1, xs2, ty1 + th, "TELEMETRY", active_tab == "stats", cfg.color_yellow, 15.2, true, function() switch_tab("stats") end)
    else
        local ty = y1 + gi(9 * s); local dcx, dcy = x1 + pad + dr, ty + gi(hfs * 0.55); ass:new_event(); ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_green)); ass:pos(0, 0); ass:draw_start(); ass:move_to(dcx, dcy - dr); ass:line_to(dcx + dr, dcy); ass:line_to(dcx, dcy + dr); ass:line_to(dcx - dr, dcy); ass:draw_stop()
        ass:new_event(); ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s", gi(dcx + dr + 7 * s), gi(ty), cfg.font_face, hfs, cfg.color_white, fit_width(info.track_info_str:upper(), hfs, col_w * 0.38)))
        ass:new_event(); ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}[%s]", gi(x2 - pad), gi(ty), cfg.font_face, hfs, cfg.color_cyan, qstr))
        local ty1, ty2, tg = ty + hfs + gi(8 * s), y1 + hdr_h - gi(5 * s), gi(7 * s); local tw = math.floor((col_w - tg * 2) / 3)
        draw_pill(ass, s, "tab_play", x1 + pad, ty1, x1 + pad + tw, ty2, "NOW PLAYING", active_tab == "player", cfg.color_green, 14.8, true, function() switch_tab("player") end)
        draw_pill(ass, s, "tab_list", x1 + pad + tw + tg, ty1, x1 + pad + tw * 2 + tg, ty2, "PLAYLIST", active_tab == "playlist", cfg.color_cyan, 14.8, true, function() switch_tab("playlist") end)
        draw_pill(ass, s, "tab_stats", x2 - pad - tw, ty1, x2 - pad, ty2, "TELEMETRY", active_tab == "stats", cfg.color_yellow, 14.8, true, function() switch_tab("stats") end)
    end
    ass:new_event(); ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HD0&}"); ass:pos(0, 0); ass:draw_start(); ass:rect_cw(x1 + pad, y1 + hdr_h, x2 - pad, y1 + hdr_h + 1); ass:draw_stop()
    draw_transport(ass, s, x1 + pad, y2 - dock_h, x2 - pad, y2 - gi(6 * s))
    if is_wide then
        draw_cover_block(ass, s, info, has_art, lx1, lx2, ax1, ay1, ax2, ay2, by2, ay2)
        if active_tab == "playlist" then draw_playlist_tab(ass, s, g, rx1, by1, rx2, by2, true) elseif active_tab == "stats" then draw_stats_tab(ass, s, info, rx1, by1, rx2, by2, true) else draw_lyrics(ass, s, g, rx1, by1, rx2, by2, true) end
    else
        if active_tab == "playlist" then draw_playlist_tab(ass, s, g, x1 + pad, by1, x2 - pad, by2, false)
        elseif active_tab == "stats" then draw_stats_tab(ass, s, info, x1 + pad, by1, x2 - pad, by2, false)
        else local qy2 = draw_cover_block(ass, s, info, has_art, lx1, lx2, ax1, ay1, ax2, ay2, by2, ay2); local ly1, ly2 = qy2 + gi(10 * s), by2; if (ly2 - ly1) >= gi(60 * s) then draw_lyrics(ass, s, g, x1 + pad, ly1, x2 - pad, ly2, false) end end
    end
    overlay.z = -10; overlay.data = ass.text; overlay:update()
end

local function draw_compact_audio_hud()
    local d, scale = glass.begin_frame(overlay, cfg, { anchor = "top-center", width = 368 }); if not d then return end
    local at, vt = mp.get_property_native("current-tracks/audio"), mp.get_property_native("current-tracks/video")
    local has_a = (at ~= nil and not (vt and vt.image == true and vt.albumart ~= true)); local info = get_telem(has_a); local sh, sg = gi(19 * scale), gi(5 * scale); overlay.z = -10
    glass.draw(overlay, cfg, { d = d, scale = scale, title = "AUDIO MONITOR", subtitle = util.truncate_string(info.artist .. " - " .. info.title, 34), sections = { { title = "SIGNAL", items = info.signal_items }, { title = "AUDIO", items = info.audio_items }, { title = "METADATA", items = info.meta_items } }, width = 368, anchor = "top-center", header_gap = 10, bottom_pad = 20, pad_x = 16, divider_gap = 10, block = { height = function(g) return g.section_step + (3 * sh) + (2 * sg) + gi(12 * scale) end, draw = function(ass, g, x1, x2, cy) draw_spk_matrix(ass, scale, g, x1, x2, cy, sh, sg, has_a, false) end } })
end

local function ensure_pl_vis(idx) if #pl_items == 0 then return end; local mv = math.max(1, pl_rect.max_vis); if idx < pl_scroll_top then pl_scroll_top = idx elseif idx >= pl_scroll_top + mv then pl_scroll_top = idx - mv + 1 end; pl_scroll_top = math.max(1, math.min(math.max(1, #pl_items - mv + 1), pl_scroll_top)) end
local function move_pl(delta) if #pl_items == 0 then return end; pl_selected = ((pl_selected - 1 + delta) % #pl_items) + 1; ensure_pl_vis(pl_selected); draw_hud() end
local PL_KEYS = { "ESC", "P", "UP", "DOWN", "PGUP", "PGDWN", "ENTER", "KP_ENTER" }
set_pl_focus = function(enable)
    if enable == pl_focused and enable == pl_focus_bound then return end; pl_focused = (enable == true)
    if pl_focused then
        if pl_dirty then pl_dirty = false; pl_items, pl_playing_disp = core.rebuild_folder_playlist() end
        if pl_playing_disp > 0 then pl_selected = pl_playing_disp; ensure_pl_vis(pl_selected) end
        if not pl_focus_bound then
            pl_focus_bound = true; mp.add_forced_key_binding("ESC", "aud_pl_ESC", function() switch_tab("player") end); mp.add_forced_key_binding("P", "aud_pl_P", function() switch_tab("player") end)
            mp.add_forced_key_binding("UP", "aud_pl_UP", function() move_pl(-1) end, { repeatable = true }); mp.add_forced_key_binding("DOWN", "aud_pl_DOWN", function() move_pl(1) end, { repeatable = true })
            mp.add_forced_key_binding("PGUP", "aud_pl_PGUP", function() move_pl(-math.max(1, pl_rect.max_vis)) end, { repeatable = true }); mp.add_forced_key_binding("PGDWN", "aud_pl_PGDWN", function() move_pl(math.max(1, pl_rect.max_vis)) end, { repeatable = true })
            local function act() local it = pl_items[pl_selected]; if it and it.pl_idx then mp.set_property_number("playlist-pos", it.pl_idx - 1) end end; mp.add_forced_key_binding("ENTER", "aud_pl_ENTER", act); mp.add_forced_key_binding("KP_ENTER", "aud_pl_KP_ENTER", act)
        end
    elseif pl_focus_bound then pl_focus_bound = false; for _, k in ipairs(PL_KEYS) do mp.remove_key_binding("aud_pl_" .. k) end end
end

local function draw_hud_inner()
    if not hud_enabled then overlay:remove(); return end; local d = mp.get_property_native("osd-dimensions"); if not d or d.w == 0 or d.h == 0 then return end
    local is_a, has_art = is_pure_audio_track(); if not is_a and (end_grace_timer ~= nil or (hud_enabled and audio_player_mode)) then local vt = resolve_tracks(); if vt == nil or vt.albumart == true then return end end
    audio_player_mode = is_a; set_ap_prop(is_a); if is_a then overlay.res_x, overlay.res_y = gi(d.w), gi(d.h); draw_spotify_ui(d, has_art) else release_audio_layout(); draw_compact_audio_hud() end
end
draw_hud = function() local ok, err = xpcall(draw_hud_inner, debug.traceback); if not ok then local se = tostring(err):match("^[^\r\n]+") or tostring(err); if se ~= last_ui_err then last_ui_err = se; msg.error(err); mp.osd_message("AUDIO UI ERROR: " .. se, 8) end end end
local function cur_iv() return (not audio_player_mode) and cfg.poll_interval_video or ((active_tab == "player" and lyrics_state.has_lyrics and lyrics_state.synced and lyrics_visible and not mp.get_property_bool("pause", false)) and cfg.poll_interval_lyrics or cfg.poll_interval_player) end
reschedule_timer = function() if not hud_enabled then if redraw_timer then redraw_timer:kill(); redraw_timer = nil end; active_interval = nil; return end; local iv = cur_iv(); if redraw_timer and active_interval == iv then return end; if redraw_timer then redraw_timer:kill() end; active_interval = iv; redraw_timer = mp.add_periodic_timer(iv, function() if hud_enabled and not is_switching then draw_hud() end end) end
request_redraw = util.coalesce(function() if hud_enabled and not is_switching then draw_hud() end end)

local function set_enabled(state, is_preload)
    hud_enabled = state; local is_a = is_pure_audio_track(); audio_player_mode = is_a; local ap = state and is_a
    set_sm_prop(state); set_ap_prop(ap); sync_video_keyblock(is_a); sync_audio_extra_keys(ap); sync_mouse_bindings(ap)
    if state then if ap then sanitize_video_state(); init_lavfi_master(is_preload == true); sync_audio_vf(); pl_dirty = true; set_pl_focus(active_tab == "playlist") else release_audio_layout() end; sync_sub_supp(ap and lyrics_state.has_lyrics and lyrics_visible); draw_hud(); reschedule_timer()
    else if redraw_timer then redraw_timer:kill(); redraw_timer = nil end; active_interval = nil; sync_sub_supp(false); set_pl_focus(false); set_pl_prop(""); if is_a then set_aspect_safe(-1); reset_vo_margins(); sync_audio_vf() else release_audio_layout() end; overlay:remove() end
end

mp.register_script_message("audio-playlist-focus", function() if hud_enabled and audio_player_mode then switch_tab((active_tab == "playlist") and "player" or "playlist") end end)
mp.register_script_message("toggle-audio-hud", function() if is_pure_audio_track() then if not hud_enabled then set_enabled(true, false) end; return end; if hud_enabled then set_enabled(false, false) else set_enabled(true, false) end end)
mp.register_script_message("toggle-lyrics", function() if not lyrics_state.has_lyrics then toast("LYRICS", "No lyrics embedded in this track", "gray", 2); return end; lyrics_visible = not lyrics_visible; sync_sub_supp(hud_enabled and audio_player_mode and lyrics_visible); toast("LYRICS", lyrics_visible and "Shown" or "Hidden", lyrics_visible and "green" or "yellow", 1.8); reschedule_timer(); request_redraw() end)
mp.register_script_message("lyrics-offset-step", function(d) if not lyrics_state.has_lyrics or not lyrics_state.synced then toast("LYRICS SYNC", "No synced lyrics loaded", "gray", 1.8); return end; lyrics_offset = gi((lyrics_offset + (tonumber(d) or 0)) * 10) / 10; toast("LYRICS SYNC", string.format("Offset: %+.1fs", lyrics_offset), "cyan", 1.6); request_redraw() end)
mp.register_script_message("lyrics-offset-reset", function() lyrics_offset = 0.0; toast("LYRICS SYNC", "Offset: 0.0s (Reset)", "yellow", 1.6); request_redraw() end)
mp.register_script_message("toggle-loop-track", toggle_loop_trk); mp.register_script_message("toggle-loop-playlist", toggle_loop_dir)
mp.register_script_message("toggle-visualizer", function() vis_opts.enabled = true; sync_audio_vf() end)
mp.register_script_message("cycle-audio-dsp", cycle_dsp); mp.register_script_message("reset-audio-dsp", reset_dsp)
mp.register_script_message("cycle-channel-solo", cycle_solo); mp.register_script_message("set-channel-solo", set_solo); mp.register_script_message("cycle-bass-boost", cycle_bass)

local function reset_track() cancel_af_timer(); current_dsp_idx, current_solo_idx, current_bass_idx = 1, 1, 1; lyrics_visible, lyrics_offset, hovered_id, last_ui_err = true, 0.0, nil, nil; invalidate_telem(); sync_sub_supp(false); if (mp.get_property("af") or "") ~= "" or last_af_sig ~= nil then last_af_sig = nil; is_internal_af = true; mp.set_property("af", ""); is_internal_af = false end end

local function vis_hook(is_preload)
    cancel_end_grace(); if not lavfi_owned and not lavfi_global_set and (mp.get_property("options/lavfi-complex", "") or "") ~= "" then return end
    if not vis_opts.forcewindow and mp.get_property("force-window") == "no" then return end; if mp.get_property_number("track-list/count", -1) <= 0 then return end
    local cp = mp.get_property("path") or ""; if cp ~= "" and cp ~= last_loaded_path then last_loaded_path = cp; lavfi_owned = false; last_vf_cmd = nil; if hud_enabled and audio_player_mode then begin_switch() end end
    local vt, at = resolve_tracks(); local real_v = (vt ~= nil and vt.albumart ~= true); local is_a = (at ~= nil) and (not real_v); if not is_a and not real_v then return end
    sync_video_keyblock(is_a)
    if is_a then if not hud_enabled or not audio_player_mode then set_enabled(true, is_preload) else if not lavfi_owned then init_lavfi_master(is_preload) end; sync_audio_vf(); if not is_switching and not is_preload then request_redraw() end end
    else cancel_settle_timer(); cancel_switch_timer(); is_switching = false; clear_global_lavfi(); release_audio_layout(); if hud_enabled and audio_player_mode then set_enabled(false, false) end end
end

local function apply_settled_track()
    settle_timer = nil; cancel_switch_timer(); is_switching = false; local cp, is_a = mp.get_property("path") or "", is_pure_audio_track()
    if cp ~= "" and cp ~= last_reset_path then last_reset_path = cp; reset_track(); lyrics_state = is_a and lyrics_mod.load_for_file() or lyrics_mod.empty() end
    meta_cache = core.read_static_meta(); invalidate_telem(); pl_dirty = true
    if hud_enabled and audio_player_mode and is_a then if not lavfi_owned then init_lavfi_master(false) end; sync_audio_vf(); sync_sub_supp(lyrics_state.has_lyrics and lyrics_visible); reschedule_timer(); draw_hud() end
end

mp.add_hook("on_preloaded", 50, function() vis_hook(true) end)
mp.observe_property("current-tracks/audio", "native", function() vis_hook(false) end)
mp.observe_property("current-tracks/video", "native", function() vis_hook(false) end)
mp.register_event("start-file", function() if hud_enabled and audio_player_mode then begin_switch() end end)
mp.register_event("file-loaded", function() cancel_end_grace(); if hud_enabled and audio_player_mode then begin_switch(); settle_timer = mp.add_timeout(0.08, apply_settled_track) else apply_settled_track() end end)
mp.register_event("end-file", function(e)
    cancel_af_timer(); cancel_end_grace()
    local function cleanup() cancel_settle_timer(); cancel_switch_timer(); is_switching = false; lavfi_owned = false; last_loaded_path = nil; last_reset_path = nil; clear_global_lavfi(); vo_spec, active_tab = nil, "player"; release_audio_layout(); sync_video_keyblock(false); sync_audio_extra_keys(false); sync_mouse_bindings(false); set_enabled(false, false) end
    if hud_enabled and audio_player_mode and e and e.reason ~= "quit" and mp.get_property_number("playlist-count", 0) >= 1 then begin_switch(); end_grace_timer = mp.add_timeout(0.45, function() end_grace_timer = nil; if not mp.get_property("path") then cleanup() end end) else cleanup() end
end)
mp.register_event("shutdown", function() cancel_af_timer(); cancel_end_grace(); cancel_settle_timer(); cancel_switch_timer(); clear_global_lavfi(); release_audio_layout(); sync_video_keyblock(false); sync_audio_extra_keys(false); sync_mouse_bindings(false); sync_sub_supp(false) end)

local function enforce(_, v) if not is_internal_video_reset and is_pure_audio_track() and v then sanitize_video_state() end end
local function on_nb(n, v) enforce(n, v); if hud_enabled and not audio_player_mode then request_redraw() end end
mp.observe_property("user-data/video-monitor-active", "bool", on_nb); mp.observe_property("user-data/gpu-monitor-active", "bool", on_nb); mp.observe_property("user-data/disc-hud-active", "bool", on_nb)
mp.observe_property("user-data/image-hud-active", "bool", function() if hud_enabled and not audio_player_mode then request_redraw() end end)
mp.observe_property("user-data/playlist-hud-active", "bool", function() if hud_enabled and not audio_player_mode then request_redraw() end end)
mp.observe_property("glsl-shaders", "native", function(_, v) if not is_internal_video_reset and is_pure_audio_track() and type(v) == "table" and #v > 0 then sanitize_video_state() end end)
mp.observe_property("vf", "native", function() if not is_internal_vf and not is_internal_video_reset and is_pure_audio_track() and has_foreign_vf() then sanitize_video_state() end end)
mp.observe_property("scale", "string", function(_, v) if not is_internal_video_reset and is_pure_audio_track() and v == "nearest" then sanitize_video_state() end end)
for _, p in ipairs({ "video-zoom", "video-rotate" }) do mp.observe_property(p, "number", function(_, v) if not is_internal_video_reset and is_pure_audio_track() and v and v ~= 0 then sanitize_video_state() end end) end
mp.observe_property("video-hflip", "bool", function(_, v) if not is_internal_video_reset and is_pure_audio_track() and v then sanitize_video_state() end end)
mp.observe_property("deband", "bool", function(_, v) if not is_internal_video_reset and is_pure_audio_track() and v then sanitize_video_state() end end)
mp.observe_property("af", "string", function(_, v) if is_internal_af then return end; if not v or v == "" then current_dsp_idx, current_solo_idx, current_bass_idx = 1, 1, 1; last_af_sig = nil end; invalidate_telem(); request_redraw() end)
mp.register_event("playback-restart", function() seek_pending_until = 0; request_redraw() end)
mp.observe_property("pause", "bool", function() reschedule_timer(); request_redraw() end)
mp.observe_property("metadata", "native", function() meta_cache = nil; invalidate_telem(); if hud_enabled and not is_switching then request_redraw() end end)
mp.observe_property("media-title", "string", function() meta_cache = nil; invalidate_telem(); if hud_enabled and not is_switching then request_redraw() end end)
mp.observe_property("playlist-count", "number", function() pl_dirty = true; meta_cache = nil; invalidate_telem(); if hud_enabled and audio_player_mode and not is_switching then request_redraw() end end)
mp.observe_property("playlist-pos-1", "number", function() pl_dirty = true; meta_cache = nil; invalidate_telem(); if hud_enabled and audio_player_mode then begin_switch() end end)
mp.observe_property("fullscreen", "bool", request_redraw); mp.observe_property("osd-dimensions", "native", request_redraw)
for _, p in ipairs({ "volume", "mute", "audio-params", "audio-out-params", "loop-file", "loop-playlist" }) do mp.observe_property(p, "native", function() invalidate_telem(); request_redraw() end) end