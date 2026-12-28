-- =========================================================================
-- MPV NVIDIA Dark Glass Custom Notification HUD (custom-notify.lua)
-- Unified OSD Toast System Matching Suite Aesthetic 1:1
-- Audio Player Mode: Docks centered cleanly directly over the cover art
-- Video/Image Mode: Docks cleanly top-center (or bottom-center with sound-monitor)
-- =========================================================================

local mp = require("mp")
local assdraw = require("mp.assdraw")

package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util = require("suite-util")

local cfg = theme.derive({
    bg_alpha = "30",
})

local overlay = mp.create_osd_overlay("ass-events")
local hide_timer = nil

local current_toast = {
    title = "",
    message = "",
    color = cfg.color_green,
    icon_color = cfg.color_green,
}

local function hide_toast()
    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
    overlay:remove()
end

local function truncate_utf8(str, max_chars)
    if not str or str == "" then return "" end
    local count, i, len = 0, 1, #str
    while i <= len do
        local b = str:byte(i)
        local step = (b >= 240 and 4) or (b >= 224 and 3) or (b >= 192 and 2) or 1
        count = count + 1
        if count > max_chars then
            local cut = i - 1
            if cut <= 0 then return "..." end
            return str:sub(1, cut) .. "..."
        end
        i = i + step
    end
    return str
end

local function gi(n)
    return math.floor((tonumber(n) or 0) + 0.5)
end

-- Audio Player Toast: Centered directly over the album cover art area (never covers lyrics)
local function draw_audio_toast(d)
    overlay.res_x = gi(d.w)
    overlay.res_y = gi(d.h)
    overlay.z = 50

    local is_wide = (d.w > d.h * 1.15)
    local s = is_wide and math.max(0.82, math.min(d.w / 1000, d.h / 680)) or math.max(0.72, math.min(d.w / 460, d.h / 820))
    local margin_x = gi((is_wide and 20 or 10) * s)
    local margin_y = gi((is_wide and 16 or 10) * s)
    local card_w = d.w - (margin_x * 2)
    if not is_wide then
        s = math.max(0.72, math.min(card_w / 440, (d.h - margin_y * 2) / 780))
    end

    local pad = gi(16 * s)
    local title_str = tostring(current_toast.title or "NOTIFICATION"):upper()
    local msg_str   = tostring(current_toast.message or "")
    local title_fs  = math.max(11, gi(12.0 * s))
    local msg_fs    = math.max(13, gi(15.5 * s))

    local max_chars = math.max(#title_str, #msg_str)
    local max_w = is_wide and math.min(gi(540 * s), card_w - pad * 2) or (card_w - pad * 2)
    local min_w = math.min(max_w, gi(270 * s))
    local banner_w = math.max(min_w, math.min(max_w, gi((max_chars * 9.0 + 88) * s)))
    local banner_h = math.max(54, gi(64 * s))

    local cov_raw = mp.get_property("user-data/audio-cover-rect") or ""
    local cx1, cy1, cx2, cy2 = cov_raw:match("^(-?%d+),(-?%d+),(-?%d+),(-?%d+)$")
    local banner_cx, banner_cy
    if cx1 and cy1 and cx2 and cy2 then
        banner_cx = gi((tonumber(cx1) + tonumber(cx2)) * 0.5)
        banner_cy = gi((tonumber(cy1) + tonumber(cy2)) * 0.5)
    else
        banner_cx = gi(d.w * 0.5)
        banner_cy = gi(d.h * 0.28)
    end

    local x1 = gi(banner_cx - banner_w * 0.5)
    local x2 = x1 + banner_w
    local y1 = gi(banner_cy - banner_h * 0.5)
    local y2 = y1 + banner_h

    local accent = current_toast.icon_color or cfg.color_green
    local r = math.max(5, gi(8 * s))
    local max_fit = math.max(16, math.floor((banner_w - gi(78 * s)) / (8.5 * s)))
    local disp_msg = truncate_utf8(msg_str, max_fit)
    local disp_title = truncate_utf8(title_str, math.max(14, max_fit + 4))

    local ass = assdraw.ass_new()

    -- 1. Frosted Dark Glass container (94% opaque for crisp contrast over cover art)
    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&H0B0D0C&\\alpha&H0E&}")
    ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(x1, y1, x2, y2, r); ass:draw_stop()

    -- 2. Colored 1px glass border
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H4A&}", accent))
    ass:pos(0, 0); ass:draw_start()
    ass:rect_cw(x1 + r, y1, x2 - r, y1 + 1)
    ass:rect_cw(x1 + r, y2 - 1, x2 - r, y2)
    ass:rect_cw(x1, y1 + r, x1 + 1, y2 - r)
    ass:rect_cw(x2 - 1, y1 + r, x2, y2 - r)
    ass:draw_stop()

    -- 3. Left accent bar
    local bar_w = math.max(3, gi(4.6 * s))
    local bar_pad_y = gi(8 * s)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H08&}", accent))
    ass:pos(0, 0); ass:draw_start()
    ass:round_rect_cw(x1 + gi(7 * s), y1 + bar_pad_y, x1 + gi(7 * s) + bar_w, y2 - bar_pad_y, math.max(1, gi(2 * s)))
    ass:draw_stop()

    -- 4. Vector diamond status icon
    local d_rad = math.max(4, gi(5.2 * s))
    local d_cx = x1 + gi(24 * s) + d_rad
    local d_cy = gi((y1 + y2) * 0.5)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", accent))
    ass:pos(0, 0); ass:draw_start()
    ass:move_to(d_cx, d_cy - d_rad); ass:line_to(d_cx + d_rad, d_cy); ass:line_to(d_cx, d_cy + d_rad); ass:line_to(d_cx - d_rad, d_cy)
    ass:draw_stop()

    -- 5. Crisp, large category header + value text
    local text_x = d_cx + d_rad + gi(13 * s)
    local text_gap = gi(3.5 * s)
    local block_h = title_fs + text_gap + msg_fs
    local line1_y = gi((y1 + y2 - block_h) * 0.5) - gi(1 * s)
    local line2_y = line1_y + title_fs + text_gap

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
        gi(text_x), gi(line1_y), cfg.font_face, title_fs, current_toast.color, disp_title))

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
        gi(text_x), gi(line2_y), cfg.font_face, msg_fs, cfg.color_white, disp_msg))

    overlay.data = ass.text
    overlay:update()
end

local function draw_toast()
    local d, scale = glass.begin_frame(overlay, cfg)
    if not d then return end
    if mp.get_property_native("user-data/audio-player-active") == true then
        draw_audio_toast(d)
        return
    end

    local title_size = math.floor(11.5 * scale)
    local msg_size   = math.floor(13 * scale)

    local t_len = current_toast.title and #current_toast.title or 0
    local m_len = current_toast.message and #current_toast.message or 0
    local max_chars = math.max(t_len, m_len)
    local box_w = math.max(math.floor(340 * scale), math.floor((max_chars * 7.5 + 64) * scale))
    local box_h = math.floor(54 * scale)

    local sound_mon_active = mp.get_property_native("user-data/sound-monitor-active") or false
    local x1, x2, y1, y2
    local disp_msg = current_toast.message

    if sound_mon_active then
        x1 = math.floor((d.w - box_w) / 2)
        x2 = x1 + box_w
        y1 = d.h - box_h - math.floor(96 * scale)
        y2 = y1 + box_h
    else
        x1 = math.floor((d.w - box_w) / 2)
        x2 = x1 + box_w
        y1 = math.floor(28 * scale)
        y2 = y1 + box_h
    end

    local pad_x = math.floor(16 * scale)
    local ass = assdraw.ass_new()

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H0A0A0A&\\alpha&H%s&}", cfg.bg_alpha))
    ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(x1, y1, x2, y2, 6 * scale); ass:draw_stop()

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H10&}", current_toast.icon_color))
    ass:pos(0, 0); ass:draw_start(); ass:rect_cw(x1, y1, x2, y1 + math.max(2, math.floor(2.5 * scale))); ass:draw_stop()

    local d_rad = math.max(3, math.floor(4 * scale))
    local d_cx = x1 + pad_x + d_rad
    local d_cy = y1 + math.floor(box_h / 2)

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", current_toast.icon_color))
    ass:pos(0, 0); ass:draw_start()
    ass:move_to(d_cx, d_cy - d_rad); ass:line_to(d_cx + d_rad, d_cy); ass:line_to(d_cx, d_cy + d_rad); ass:line_to(d_cx - d_rad, d_cy)
    ass:draw_stop()

    local text_x = d_cx + d_rad + math.floor(10 * scale)
    local line1_y = y1 + math.floor(8 * scale)
    local line2_y = line1_y + title_size + math.floor(3 * scale)

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        text_x, line1_y, cfg.font_face, title_size, current_toast.color, current_toast.title:upper()))

    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        text_x, line2_y, cfg.font_face, msg_size, cfg.color_white, disp_msg))

    overlay.data = ass.text
    overlay:update()
end

local function show_toast(title, message, color_tag, duration)
    title = tostring(title or "NOTIFICATION")
    message = tostring(message or "")
    duration = tonumber(duration) or 2.0

    local color = cfg.color_green
    local icon_color = cfg.color_green

    if color_tag == "cyan" then
        color = cfg.color_cyan; icon_color = cfg.color_cyan
    elseif color_tag == "yellow" then
        color = cfg.color_yellow; icon_color = cfg.color_yellow
    elseif color_tag == "red" then
        color = cfg.color_red; icon_color = cfg.color_red
    elseif color_tag == "gray" or color_tag == "off" then
        color = cfg.color_gray; icon_color = cfg.color_gray
    end

    current_toast.title = title
    current_toast.message = message
    current_toast.color = color
    current_toast.icon_color = icon_color

    draw_toast()

    if hide_timer then hide_timer:kill() end
    hide_timer = mp.add_timeout(duration, hide_toast)
end

mp.register_script_message("custom-notify-scaler", function(name, path)
    local cur_shaders = mp.get_property_native("glsl-shaders") or {}
    local is_active = false
    local shader_stem = path:match("([^/\\]+)%.glsl$") or path

    for _, s in ipairs(cur_shaders) do
        if type(s) == "string" and s:find(shader_stem, 1, true) then
            is_active = true
            break
        end
    end

    util.vf_remove("@vsr", "@vsr_fmt")

    local SCALER_NAMES = { "NVScaler", "FSR", "SGSR" }
    local new_shaders = {}

    if is_active then
        for _, s in ipairs(cur_shaders) do
            if type(s) == "string" and not s:find(shader_stem, 1, true) then
                table.insert(new_shaders, s)
            end
        end
        mp.set_property_native("glsl-shaders", new_shaders)
        show_toast("UPSCALER", "OFF (Native)", "yellow", 1.8)
    else
        for _, s in ipairs(cur_shaders) do
            if type(s) == "string" then
                local is_scaler = false
                for _, sc in ipairs(SCALER_NAMES) do
                    if s:find(sc, 1, true) then
                        is_scaler = true
                        break
                    end
                end
                if not is_scaler then
                    table.insert(new_shaders, s)
                end
            end
        end
        table.insert(new_shaders, path)
        mp.set_property_native("glsl-shaders", new_shaders)
        show_toast("UPSCALER", name, "cyan", 2.0)
    end
end)

mp.register_script_message("custom-notify-effect", function(name, path)
    local cur = mp.get_property_native("glsl-shaders") or {}
    local stem = path:match("([^/\\]+)%.glsl$") or path
    local out, was_active = {}, false
    for _, s in ipairs(cur) do
        if type(s) == "string" and s:match("%S") then
            if s:find(stem, 1, true) then was_active = true else table.insert(out, s) end
        end
    end
    if was_active then
        mp.set_property_native("glsl-shaders", out)
        show_toast(name, "OFF", "yellow", 1.8)
    else
        table.insert(out, path)
        mp.set_property_native("glsl-shaders", out)
        show_toast(name, "ON", "green", 2.0)
    end
end)

mp.register_script_message("custom-notify-zoom", function(delta)
    local step = tonumber(delta) or 0.10
    local z = mp.get_property_number("video-zoom", 0) + step
    z = math.floor(z * 100 + 0.5) / 100

    mp.set_property_number("video-zoom", z)

    local factor = math.floor((2 ^ z) * 100 + 0.5)
    local desc, col
    if z == 0 then
        desc = "100% (Native View)"; col = "green"
    else
        desc = string.format("%d%% (Factor: %+.2f)", factor, z); col = "cyan"
    end
    show_toast("ZOOM", desc, col, 1.2)
end)

mp.register_script_message("custom-notify-reset-geo", function()
    mp.set_property_number("video-zoom", 0)
    mp.set_property_number("video-pan-x", 0)
    mp.set_property_number("video-pan-y", 0)
    mp.set_property_number("video-align-x", 0)
    mp.set_property_number("video-align-y", 0)
    mp.set_property_number("panscan", 0)
    show_toast("GEOMETRY", "Zoom, Pan & Alignment Reset (100% Center)", "yellow", 1.8)
end)

mp.register_script_message("custom-notify-volume", function(delta)
    local step = tonumber(delta) or 2
    local vol = mp.get_property_number("volume", 100) + step
    vol = math.max(0, math.min(100, vol))

    mp.set_property_number("volume", vol)
    if mp.get_property_bool("mute", false) then
        mp.set_property_bool("mute", false)
    end
    show_toast("VOLUME", string.format("%d%%", math.floor(vol + 0.5)), "yellow", 1.2)
end)

mp.register_script_message("notify", show_toast)
mp.observe_property("osd-dimensions", "native", function()
    if hide_timer and hide_timer:is_enabled() then draw_toast() end
end)
mp.observe_property("user-data/audio-player-active", "bool", function()
    if hide_timer and hide_timer:is_enabled() then draw_toast() end
end)