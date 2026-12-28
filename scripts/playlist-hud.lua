-- =========================================================================
-- MPV Folder Playlist HUD (playlist-hud.lua)
-- Shows strictly the files in the current folder in pure Dark Glass style.
--  * Audio Player mode: docks cleanly into the empty left column below SPEAKER
--  * Video mode: opaque Dark Glass card anchored top-right
-- Keys: P (Shift+p) to toggle | Arrows / PgUp / PgDn / Wheel | Enter | ESC
-- =========================================================================

local mp = require("mp")
local assdraw = require("mp.assdraw")
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util = require("suite-util")

local cfg = theme.derive({
    bg_alpha = "12", -- High-opacity Dark Glass so text/bars never bleed through
})
local overlay = mp.create_osd_overlay("ass-events")

local is_visible = false
local selected_idx = 1
local scroll_top = 1
local current_max_vis = 14
local items_cache = {}
local folder_label = "Current Folder"
local playing_disp_idx = 0

-- Pure ASCII UTF-8 escapes
local SYM_PLAY   = "\226\150\182" -- play triangle
local SYM_ACTIVE = "\226\151\143" -- filled circle
local SYM_EMPTY  = "\226\151\139" -- empty circle
local SYM_BULLET = "\226\128\162" -- middle bullet
local SYM_DASH   = "\226\128\147" -- en dash
local SYM_UP     = "\226\150\178" -- up triangle
local SYM_DOWN   = "\226\150\188" -- down triangle

local function sanitize_ass(str)
    if not str then return "" end
    local s = tostring(str):gsub("[\r\n]+", " "):gsub("{", "("):gsub("}", ")")
    return s:match("^%s*(.-)%s*$") or ""
end

local function norm_dir(path)
    if not path or path == "" then return "" end
    local clean = path:gsub("\\", "/")
    local dir = clean:match("^(.*)/[^/]*$") or ""
    return dir:lower()
end

local function raw_dir(path)
    if not path or path == "" then return "" end
    local clean = path:gsub("\\", "/")
    return clean:match("^(.*)/[^/]*$") or ""
end

local function extract_filename(path)
    if not path or path == "" then return "Unknown" end
    return path:match("([^/\\]+)$") or path
end

local function extract_folder_name(dir)
    if not dir or dir == "" then return "Current Folder" end
    local clean = dir:gsub("[/\\]+$", "")
    return clean:match("([^/\\]+)$") or clean
end

local function parse_audio_slot()
    local raw = mp.get_property("user-data/audio-slot-rect") or ""
    local x1, y1, x2, y2 = raw:match("^(-?%d+),(-?%d+),(-?%d+),(-?%d+)$")
    if not x1 then return nil end
    x1, y1, x2, y2 = tonumber(x1), tonumber(y1), tonumber(x2), tonumber(y2)
    if (x2 - x1) < 180 or (y2 - y1) < 100 then return nil end
    return { x1 = x1, y1 = y1, x2 = x2, y2 = y2 }
end

local function refresh_items(snap_to_playing, max_vis, max_name_chars)
    local raw = mp.get_property_native("playlist") or {}
    local cur_path = mp.get_property("path") or ""
    local cur_pos_1 = mp.get_property_number("playlist-pos-1", 1)
    local cur_dir_norm = norm_dir(cur_path)
    local is_stream = cur_path:find("^%a+://") ~= nil

    if is_stream then
        folder_label = "Active Stream"
    else
        folder_label = sanitize_ass(util.truncate_string(extract_folder_name(raw_dir(cur_path)), 26))
    end

    items_cache = {}
    playing_disp_idx = 0

    for i, entry in ipairs(raw) do
        local fn = entry.filename or ""
        local same_folder = false
        if is_stream then
            same_folder = (i == cur_pos_1)
        elseif fn ~= "" and not fn:find("^%a+://") then
            local e_dir = norm_dir(fn)
            if cur_dir_norm == "" then
                same_folder = (e_dir == "")
            else
                same_folder = (e_dir == cur_dir_norm)
            end
        end

        if same_folder then
            local base = extract_filename(fn)
            local ext = (base:match("%.([^.]+)$") or ""):upper()
            local disp_i = #items_cache + 1
            local is_playing = (i == cur_pos_1)
            if is_playing then playing_disp_idx = disp_i end

            table.insert(items_cache, {
                disp_idx = disp_i,
                pl_idx   = i,
                name     = sanitize_ass(util.truncate_string(base, max_name_chars)),
                ext      = ext,
                playing  = is_playing,
            })
        end
    end

    local total = #items_cache
    if total == 0 then
        selected_idx = 1
        scroll_top = 1
        return
    end

    if snap_to_playing and playing_disp_idx > 0 then
        selected_idx = playing_disp_idx
        scroll_top = math.max(1, selected_idx - math.floor(max_vis / 2))
    else
        selected_idx = math.max(1, math.min(total, selected_idx))
    end

    local max_scroll = math.max(1, total - max_vis + 1)
    if selected_idx < scroll_top then
        scroll_top = selected_idx
    elseif selected_idx >= scroll_top + max_vis then
        scroll_top = selected_idx - max_vis + 1
    end
    scroll_top = math.max(1, math.min(max_scroll, scroll_top))
end

local function draw_rows(ass, scale, row_left, row_right, x2, pad_x, list_top, row_step, row_fs, badge_fs, max_vis)
    local total = #items_cache
    local has_sb = (total > max_vis)
    local eff_right = row_right - (has_sb and math.floor(9 * scale) or 0)
    local hl_t = math.floor(1.5 * scale)
    local hl_b = math.floor(2.5 * scale)
    local cur_y = list_top

    if total == 0 then
        ass:new_event()
        ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}No sibling files found",
            row_left + math.floor(6 * scale), cur_y, cfg.font_face, row_fs, cfg.color_gray))
        return cur_y + row_step
    end

    local last = math.min(total, scroll_top + max_vis - 1)
    for i = scroll_top, last do
        local it = items_cache[i]
        local is_sel = (i == selected_idx)

        if is_sel then
            ass:new_event()
            ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H48&}", cfg.color_dark_box))
            ass:pos(0, 0)
            ass:draw_start()
            ass:round_rect_cw(row_left, cur_y - hl_t, eff_right, cur_y + row_step - hl_b, 3.5 * scale)
            ass:draw_stop()
        elseif it.playing then
            ass:new_event()
            ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&HE0&}", cfg.color_green))
            ass:pos(0, 0)
            ass:draw_start()
            ass:round_rect_cw(row_left, cur_y - hl_t, eff_right, cur_y + row_step - hl_b, 3.5 * scale)
            ass:draw_stop()
        end

        local bullet = it.playing and SYM_ACTIVE or (is_sel and SYM_PLAY or SYM_EMPTY)
        local b_col  = it.playing and cfg.color_green or (is_sel and cfg.color_cyan or cfg.color_gray)
        local t_col  = is_sel and cfg.color_white or (it.playing and cfg.color_green or cfg.color_gray)

        local left_txt = string.format("{\\c&H%s&}%s {\\c&H%s&}%02d. %s", b_col, bullet, t_col, it.disp_idx, it.name)
        ass:new_event()
        ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b%d\\fs%d\\bord1\\3c&H000000&\\shad1}%s",
            row_left + math.floor(6 * scale), cur_y + math.floor(1 * scale), cfg.font_face, (is_sel or it.playing) and 1 or 0, row_fs, left_txt))

        local right_txt, r_col
        if it.playing then
            right_txt, r_col = "PLAYING", cfg.color_green
        elseif is_sel then
            right_txt, r_col = (it.ext ~= "") and it.ext or "OPEN", cfg.color_cyan
        else
            right_txt, r_col = it.ext, cfg.color_gray
        end

        if right_txt ~= "" then
            ass:new_event()
            ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
                eff_right - math.floor(5 * scale), cur_y + math.floor(2 * scale), cfg.font_face, badge_fs, r_col, right_txt))
        end

        cur_y = cur_y + row_step
    end

    if has_sb then
        local sb_w = math.max(3, math.floor(3 * scale))
        local sb_x1 = x2 - pad_x - sb_w
        local sb_x2 = x2 - pad_x
        local sb_y1 = list_top
        local sb_y2 = cur_y - math.floor(3 * scale)
        local sb_h  = math.max(10, sb_y2 - sb_y1)
        local thumb_h = math.max(math.floor(14 * scale), math.floor(sb_h * (max_vis / total)))
        local max_scroll = math.max(1, total - max_vis)
        local thumb_y = sb_y1 + math.floor((sb_h - thumb_h) * ((scroll_top - 1) / max_scroll))

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H85&}", cfg.color_dark_box))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(sb_x1, sb_y1, sb_x2, sb_y2, sb_w * 0.5)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H25&}", cfg.color_green))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(sb_x1, thumb_y, sb_x2, thumb_y + thumb_h, sb_w * 0.5)
        ass:draw_stop()
    end

    return cur_y
end

local function draw_docked_audio(d, scale, slot, snap_to_playing)
    local x1, y1, x2, y2 = slot.x1, slot.y1, slot.x2, slot.y2
    local box_w = x2 - x1
    local box_h = y2 - y1
    local pad_x = math.floor(10 * scale)
    local hdr_fs = math.floor(10 * scale)
    local row_fs = math.floor(9.8 * scale)
    local badge_fs = math.floor(8.2 * scale)
    local row_step = math.max(16, math.floor(17.0 * scale))
    local footer_fs = math.floor(8.0 * scale)

    local hdr_top = y1 + math.floor(8 * scale)
    local div_top = hdr_top + hdr_fs + math.floor(6 * scale)
    local list_top = div_top + math.floor(6 * scale)
    local footer_area = footer_fs + math.floor(12 * scale)
    local avail_list_h = math.max(row_step, (y2 - footer_area) - list_top)
    local max_vis = math.max(3, math.floor(avail_list_h / row_step))
    current_max_vis = max_vis

    -- Dynamically fit filename characters inside left column width (reserve room for PLAYING badge)
    local text_avail = math.max(80, box_w - (pad_x * 2) - math.floor(86 * scale))
    local max_chars = math.max(14, math.floor(text_avail / (5.1 * scale)))
    refresh_items(snap_to_playing, max_vis, max_chars)

    local total = #items_cache
    local ass = assdraw.ass_new()

    -- Compact Dark Glass container fitting exact empty space under SPEAKER
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H121212&\\alpha&H38&}"))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(x1, y1, x2, y2, 6 * scale)
    ass:draw_stop()

    -- Subtle top green accent bar
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H25&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(x1, y1, x2, y1 + math.max(1, math.floor(2 * scale)))
    ass:draw_stop()

    -- Diamond + compact single-line header
    local d_rad = math.max(3, math.floor(3 * scale))
    local d_cx = x1 + pad_x + d_rad
    local d_cy = hdr_top + math.floor(hdr_fs * 0.55)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:move_to(d_cx, d_cy - d_rad)
    ass:line_to(d_cx + d_rad, d_cy)
    ass:line_to(d_cx, d_cy + d_rad)
    ass:line_to(d_cx - d_rad, d_cy)
    ass:draw_stop()

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}PLAYLIST",
        d_cx + d_rad + math.floor(6 * scale), hdr_top, cfg.font_face, hdr_fs, cfg.color_green))

    local cnt_str = (total > 0) and string.format("%02d / %02d", playing_disp_idx, total) or "00 / 00"
    ass:new_event()
    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        x2 - pad_x, hdr_top, cfg.font_face, math.floor(8.8 * scale), cfg.color_cyan, cnt_str))

    -- Subtle divider under header
    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HD4&}")
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(x1 + pad_x, div_top, x2 - pad_x, div_top + 1)
    ass:draw_stop()

    -- Rows + scrollbar
    draw_rows(ass, scale, x1 + pad_x, x2 - pad_x, x2, pad_x, list_top, row_step, row_fs, badge_fs, max_vis)

    -- Compact footer
    local foot_y = y2 - footer_fs - math.floor(5 * scale)
    local hint = string.format("[%s/%s] Select  %s  [ENTER] Play  %s  [P/ESC] Close", SYM_UP, SYM_DOWN, SYM_BULLET, SYM_BULLET)
    ass:new_event()
    ass:append(string.format("{\\an8\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        math.floor((x1 + x2) / 2), foot_y, cfg.font_face, footer_fs, cfg.color_gray, hint))

    overlay.data = ass.text
    overlay:update()
end

local function draw_hud(snap_to_playing)
    if not is_visible then
        overlay:remove()
        return
    end

    local in_audio = (mp.get_property_native("user-data/audio-player-active") == true)
    local d, scale = glass.begin_frame(overlay, cfg, (not in_audio) and { anchor = "top-right", width = 430 } or nil)
    if not d then return end
    local slot = in_audio and parse_audio_slot() or nil
    if slot then
        draw_docked_audio(d, scale, slot, snap_to_playing == true)
        return
    end

    -- Video mode: opaque Dark Glass card anchored top-right
    local max_vis = 14
    current_max_vis = max_vis
    refresh_items(snap_to_playing == true, max_vis, 38)
    local total = #items_cache
    local vis_rows = math.max(1, math.min(total, max_vis))

    local footer_fs  = math.floor(8.8 * scale)
    local footer_gap = math.floor(10 * scale)
    local footer_pad = math.floor(8 * scale)
    local footer_h   = footer_gap + 1 + footer_pad + footer_fs

    local subtitle
    if total == 0 then
        subtitle = "No files in current folder"
    elseif total <= max_vis then
        subtitle = string.format("%s  %s  %d %s", folder_label, SYM_BULLET, total, (total == 1) and "File" or "Files")
    else
        subtitle = string.format("%s  %s  %d Files  %s  %d%s%d",
            folder_label, SYM_BULLET, total, SYM_BULLET, scroll_top, SYM_DASH, math.min(total, scroll_top + max_vis - 1))
    end

    local hint = string.format("[%s/%s] Select  %s  [ENTER] Play  %s  [l] Track Loop  %s  [L] Folder Loop  %s  [P/ESC] Close",
        SYM_UP, SYM_DOWN, SYM_BULLET, SYM_BULLET, SYM_BULLET, SYM_BULLET)

    glass.draw(overlay, cfg, {
        d           = d,
        scale       = scale,
        title       = "PLAYLIST",
        subtitle    = subtitle,
        sections    = {},
        width       = 430,
        anchor      = "top-right",
        bottom_pad  = 16,
        divider_gap = 10,
        block       = {
            height = function(g)
                return g.section_step + (vis_rows * g.row_step) + footer_h
            end,
            draw = function(ass, g, x1, x2, cur_y)
                glass.section_header(ass, cfg, g, x1, cur_y, "FILES", cfg.color_green)
                if playing_disp_idx > 0 then
                    ass:new_event()
                    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%02d / %02d",
                        x2 - g.pad_x, cur_y + math.floor(1 * scale), cfg.font_face, math.floor(9.2 * scale), cfg.color_cyan, playing_disp_idx, total))
                end
                cur_y = cur_y + g.section_step

                cur_y = draw_rows(ass, scale, x1 + g.pad_x, x2 - g.pad_x, x2, g.pad_x, cur_y, g.row_step, g.row_size, math.floor(9.0 * scale), max_vis)

                local div_y = cur_y + footer_gap
                ass:new_event()
                ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HD8&}")
                ass:pos(0, 0)
                ass:draw_start()
                ass:rect_cw(x1 + g.pad_x, div_y, x2 - g.pad_x, div_y + 1)
                ass:draw_stop()

                local cx = math.floor((x1 + x2) / 2)
                ass:new_event()
                ass:append(string.format("{\\an8\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
                    cx, div_y + 1 + footer_pad, cfg.font_face, footer_fs, cfg.color_gray, hint))
            end,
        },
    })
end

local BIND_KEYS = { "ESC", "P", "UP", "DOWN", "PGUP", "PGDWN", "WHEEL_UP", "WHEEL_DOWN", "ENTER", "KP_ENTER" }

local function hide_hud()
    if not is_visible then return end
    is_visible = false
    mp.set_property_native("user-data/playlist-hud-active", false)
    for _, k in ipairs(BIND_KEYS) do
        mp.remove_key_binding("plhud_" .. k)
    end
    overlay:remove()
end

local function move_sel(delta)
    local total = #items_cache
    if total == 0 then return end
    selected_idx = selected_idx + delta
    if selected_idx < 1 then selected_idx = total end
    if selected_idx > total then selected_idx = 1 end
    draw_hud(false)
end

local function show_hud()
    if is_visible then return end
    if mp.get_property_native("user-data/effects-hud-active") then
        mp.commandv("script-message", "hide-effects-hud")
    end
    is_visible = true
    mp.set_property_native("user-data/playlist-hud-active", true)

    mp.add_forced_key_binding("ESC", "plhud_ESC", hide_hud)
    mp.add_forced_key_binding("P", "plhud_P", hide_hud)
    mp.add_forced_key_binding("UP", "plhud_UP", function() move_sel(-1) end, { repeatable = true })
    mp.add_forced_key_binding("DOWN", "plhud_DOWN", function() move_sel(1) end, { repeatable = true })
    mp.add_forced_key_binding("WHEEL_UP", "plhud_WHEEL_UP", function() move_sel(-1) end)
    mp.add_forced_key_binding("WHEEL_DOWN", "plhud_WHEEL_DOWN", function() move_sel(1) end)
    mp.add_forced_key_binding("PGUP", "plhud_PGUP", function() move_sel(-current_max_vis) end, { repeatable = true })
    mp.add_forced_key_binding("PGDWN", "plhud_PGDWN", function() move_sel(current_max_vis) end, { repeatable = true })

    local function activate()
        local it = items_cache[selected_idx]
        if it and it.pl_idx then
            local target = it.pl_idx - 1
            hide_hud()
            mp.set_property_number("playlist-pos", target)
        end
    end
    mp.add_forced_key_binding("ENTER", "plhud_ENTER", activate)
    mp.add_forced_key_binding("KP_ENTER", "plhud_KP_ENTER", activate)

    draw_hud(true)
end

local function toggle_hud()
    if mp.get_property_native("user-data/audio-player-active") == true then
        mp.commandv("script-message", "audio-playlist-focus")
        return
    end
    if is_visible then hide_hud() else show_hud() end
end

mp.observe_property("playlist-pos-1", "number", function()
    if is_visible then draw_hud(false) end
end)
mp.observe_property("playlist-count", "number", function()
    if is_visible then draw_hud(false) end
end)
mp.observe_property("osd-dimensions", "native", function()
    if is_visible then draw_hud(false) end
end)
mp.observe_property("user-data/audio-slot-rect", "string", function()
    if is_visible then draw_hud(false) end
end)
mp.observe_property("user-data/sound-monitor-active", "bool", function()
    if is_visible then draw_hud(false) end
end)
mp.observe_property("user-data/disc-hud-active", "bool", function()
    if is_visible then draw_hud(false) end
end)
mp.observe_property("user-data/video-monitor-active", "bool", function()
    if is_visible then draw_hud(false) end
end)

mp.register_script_message("toggle-playlist-hud", toggle_hud)
mp.register_script_message("hide-playlist-hud", hide_hud)