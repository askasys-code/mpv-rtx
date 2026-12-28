-- =========================================================================
-- MPV Dark Glass Vector Idle Screen (idle-screen.lua)
-- Renders a crisp, large vector emblem when mpv is opened without a file
-- (idle-active). Automatically hides on playback or overlapping HUDs.
-- =========================================================================

local mp = require("mp")
local assdraw = require("mp.assdraw")

-- Shared modules: <config>/script-modules/ (resolved from this script's folder)
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local util = require("suite-util")

local cfg = theme.derive({})
local overlay = mp.create_osd_overlay("ass-events")
overlay.z = -20

local SYM_BULLET = "\226\128\162"
local enabled = true
local is_idle = false

local BLOCKING_HUDS = {
    "user-data/keybinds-active",
    "user-data/disc-hud-active",
    "user-data/effects-hud-active",
    "user-data/sound-monitor-active",
    "user-data/playlist-hud-active",
    "user-data/clip-maker-active",
}

local function is_blocked_by_hud()
    for _, key in ipairs(BLOCKING_HUDS) do
        if mp.get_property_native(key) == true then
            return true
        end
    end
    return false
end

local function hide_idle()
    overlay:remove()
end

local function draw_circle(ass, cx, cy, r, color_hex, alpha_hex)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", color_hex, alpha_hex))
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(cx - r, cy - r, cx + r, cy + r, r)
    ass:draw_stop()
end

local function draw_kite(ass, cx, cy, rx, ry, color_hex, alpha_hex)
    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", color_hex, alpha_hex))
    ass:pos(0, 0)
    ass:draw_start()
    ass:move_to(cx, cy - ry)
    ass:line_to(cx + rx, cy)
    ass:line_to(cx, cy + ry)
    ass:line_to(cx - rx, cy)
    ass:draw_stop()
end

-- Multi-layered faceted Dark Glass diamond oriented radially on all 4 sides
local function draw_faceted_diamond(ass, cx, cy, s, radial_axis)
    local maj_gap = math.floor(9.2 * s)
    local min_gap = math.floor(6.6 * s)
    local maj_out = math.floor(7.2 * s)
    local min_out = math.floor(4.8 * s)
    local maj_mid = math.floor(4.7 * s)
    local min_mid = math.floor(3.0 * s)
    local maj_in  = math.max(2, math.floor(2.8 * s))
    local min_in  = math.max(1.5, math.floor(1.8 * s))

    if radial_axis == "v" then
        draw_kite(ass, cx, cy, min_gap, maj_gap, "0D0D0D", "02")
        draw_kite(ass, cx, cy, min_out, maj_out, cfg.color_green, "18")
        draw_kite(ass, cx, cy, min_mid, maj_mid, "0D0D0D", "05")
        draw_kite(ass, cx, cy, min_in,  maj_in,  cfg.color_green, "05")
    else
        draw_kite(ass, cx, cy, maj_gap, min_gap, "0D0D0D", "02")
        draw_kite(ass, cx, cy, maj_out, min_out, cfg.color_green, "18")
        draw_kite(ass, cx, cy, maj_mid, min_mid, "0D0D0D", "05")
        draw_kite(ass, cx, cy, maj_in,  min_in,  cfg.color_green, "05")
    end
end

local function draw_idle()
    if not enabled or not is_idle or is_blocked_by_hud() then
        hide_idle()
        return
    end

    local d = mp.get_property_native("osd-dimensions")
    if not d or d.w == 0 or d.h == 0 then return end

    overlay.res_x = d.w
    overlay.res_y = d.h

    -- Large, legible proportional scale fitted cleanly to window dimensions
    local s = math.max(0.75, math.min(d.w / 580, d.h / 430))
    local cx = math.floor(d.w * 0.5)
    local cy = math.floor(d.h * 0.41)

    local ass = assdraw.ass_new()

    -- 1. Subtle OLED-safe ambient green halo
    local r_halo = math.floor(64 * s)
    draw_circle(ass, cx, cy, r_halo, cfg.color_green, "EE")

    -- 2. Outer precision NVIDIA Green ring + Dark Glass disc interior
    local r_ring = math.floor(52 * s)
    local ring_w = math.max(2, math.floor(2.6 * s))
    draw_circle(ass, cx, cy, r_ring, cfg.color_green, "38")
    draw_circle(ass, cx, cy, r_ring - ring_w, "0D0D0D", "04")

    -- 3. Subtle inner technical hairline ring
    local r_tech = math.floor(40 * s)
    draw_circle(ass, cx, cy, r_tech, "FFFFFF", "EA")
    draw_circle(ass, cx, cy, r_tech - math.max(1, math.floor(1.1 * s)), "0D0D0D", "04")

    -- 4. Four matching faceted NVIDIA Green diamonds at N / S / W / E
    draw_faceted_diamond(ass, cx, cy - r_ring, s, "v")
    draw_faceted_diamond(ass, cx, cy + r_ring, s, "v")
    draw_faceted_diamond(ass, cx - r_ring, cy, s, "h")
    draw_faceted_diamond(ass, cx + r_ring, cy, s, "h")

    -- 5. Optically centered vector Play triangle + inner highlight facet
    local tri_l = cx - math.floor(11.0 * s)
    local tri_r = cx + math.floor(20.0 * s)
    local tri_h = math.floor(17.5 * s)

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H08&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:move_to(tri_l, cy - tri_h)
    ass:line_to(tri_r, cy)
    ass:line_to(tri_l, cy + tri_h)
    ass:draw_stop()

    local in_l = cx - math.floor(6.8 * s)
    local in_r = cx + math.floor(12.2 * s)
    local in_h = math.floor(10.8 * s)
    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HC6&}")
    ass:pos(0, 0)
    ass:draw_start()
    ass:move_to(in_l, cy - in_h)
    ass:line_to(in_r, cy)
    ass:line_to(in_l, cy + in_h)
    ass:draw_stop()

    -- 6. High-Contrast Title & Dark Glass Hint Pill
    local title_fs = math.max(13, math.floor(16.5 * s))
    local sub_fs   = math.max(10, math.floor(11.5 * s))
    local title_y  = cy + r_halo + math.floor(14 * s)
    local pill_y1  = title_y + title_fs + math.floor(10 * s)
    local pill_h   = math.floor(sub_fs * 1.95)
    local pill_w   = math.min(d.w - math.floor(32 * s), math.floor(sub_fs * 31.5))
    local pill_x1  = cx - math.floor(pill_w * 0.5)
    local pill_x2  = cx + math.floor(pill_w * 0.5)
    local pill_y2  = pill_y1 + pill_h

    ass:new_event()
    ass:append(string.format(
        "{\\an8\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord0\\shad0}{\\c&H%s&}MPV  {\\c&H%s&}%s  {\\c&H%s&}DARK GLASS SUITE",
        cx, title_y, cfg.font_face, title_fs, cfg.color_white, cfg.color_green, SYM_BULLET, cfg.color_cyan))

    ass:new_event()
    ass:append("{\\an7\\bord0\\shad0\\c&H121212&\\alpha&H30&}")
    ass:pos(0, 0)
    ass:draw_start()
    ass:round_rect_cw(pill_x1, pill_y1, pill_x2, pill_y2, math.floor(6 * s))
    ass:draw_stop()

    ass:new_event()
    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H55&}", cfg.color_green))
    ass:pos(0, 0)
    ass:draw_start()
    ass:rect_cw(pill_x1 + math.floor(8 * s), pill_y1, pill_x2 - math.floor(8 * s), pill_y1 + math.max(1, math.floor(1.4 * s)))
    ass:draw_stop()

    local sub_cy = pill_y1 + math.floor(pill_h * 0.5)
    ass:new_event()
    ass:append(string.format(
        "{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord0\\shad0}{\\c&HD8D8D8&}Drop media here  {\\c&H%s&}%s  {\\c&H%s&}[Ctrl+d] {\\c&HD8D8D8&}Disc Hub  {\\c&H%s&}%s  {\\c&H%s&}[?] {\\c&HD8D8D8&}Keybinds",
        cx, sub_cy, cfg.font_face, sub_fs, cfg.color_gray, SYM_BULLET, cfg.color_cyan, cfg.color_gray, SYM_BULLET, cfg.color_green))

    overlay.z = -20
    overlay.data = ass.text
    overlay:update()
end

local request_redraw = util.coalesce(draw_idle)

mp.observe_property("idle-active", "bool", function(_, active)
    is_idle = (active == true)
    if is_idle then
        request_redraw()
    else
        hide_idle()
    end
end)

mp.observe_property("osd-dimensions", "native", function()
    if is_idle then request_redraw() end
end)

for _, key in ipairs(BLOCKING_HUDS) do
    mp.observe_property(key, "bool", function()
        if is_idle then request_redraw() end
    end)
end

mp.register_event("start-file", function()
    is_idle = false
    hide_idle()
end)

mp.register_script_message("toggle-idle-screen", function()
    enabled = not enabled
    if enabled and is_idle then
        draw_idle()
    else
        hide_idle()
    end
end)