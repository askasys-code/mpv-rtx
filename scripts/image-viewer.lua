-- =========================================================================
-- MPV Dark Glass Image Viewer & EXIF Inspector (image-viewer.lua)
-- Cursor-Centric Zoom, Smart Drag-to-Pan, 1:1 Pixel Toggle, GPU Horizontal
-- Mirror (HFlip.glsl), Transparency Checkerboard, Persistent Gallery Bar
-- & Zero-Dependency Pure-Lua EXIF HUD
-- =========================================================================

local mp = require("mp")
local utils = require("mp.utils")
local assdraw = require("mp.assdraw")

-- Shared modules: <config>/script-modules/ (resolved from this script's folder, works in portable_config)
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util = require("suite-util")

local HFLIP_SHADER = "~~/scalers/HFlip.glsl"

local cfg = theme.derive({
    autohide_delay = 2.0,
    zoom_step      = 0.15,
    min_scale      = 0.10,
    max_scale      = 32.0,
})

local bar_overlay = mp.create_osd_overlay("ass-events")
local hud_overlay = mp.create_osd_overlay("ass-events")
local toast = util.toast

-- Viewer & UI State
local image_active        = false
local bindings_active     = false
local bar_visible         = false
local hud_visible         = false
local checkerboard_on     = false
local restore_bar_on_load = false
local hide_timer          = nil
local idle_check_timer    = nil
local deactivate_timer    = nil
local bar_render_pend     = false
local nav_lock_until      = 0
local last_image_path     = nil

-- Mouse & Pan State
local mouse_x, mouse_y  = -1, -1
local is_hover_bar      = false
local is_panning        = false
local pan_start_mx      = 0
local pan_start_my      = 0
local pan_start_x       = 0
local pan_start_y       = 0

-- Saved Background Properties (for transparent PNG/WebP checkerboard toggle)
local saved_bg = nil

-- Cached EXIF / Container Metadata for current file
local exif_cache_path = nil
local exif_cache_data = nil

-- Hitbox Layout for Gallery Bottom Bar
local bar_layout = {
    x1 = 0, y1 = 0, x2 = 0, y2 = 0,
    btn_prev  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_next  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_1to1  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_rot_l = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_rot_r = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_flip  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_bg    = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
    btn_exif  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
}

-- Forward Declarations
local draw_bar
local draw_hud
local hide_bar
local hide_hud

-- =========================================================================
-- Generic Helpers
-- =========================================================================

local function clamp(val, lo, hi)
    if val < lo then return lo end
    if val > hi then return hi end
    return val
end

local function is_still_image_track()
    local vtrack = mp.get_property_native("current-tracks/video")
    return vtrack ~= nil and vtrack.image == true and vtrack.albumart ~= true
end

local function sanitize_ass(str)
    if not str then return "" end
    str = tostring(str)
    str = str:gsub("[\r\n]+", " ")
    str = str:gsub("{", "("):gsub("}", ")")
    str = str:gsub("\\", "/")
    return str:match("^%s*(.-)%s*$") or ""
end

local function point_in_box(x, y, box)
    return x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2
end

local function cancel_idle_check()
    if idle_check_timer then
        idle_check_timer:kill()
        idle_check_timer = nil
    end
end

local function cancel_deactivate_timer()
    if deactivate_timer then
        deactivate_timer:kill()
        deactivate_timer = nil
    end
end

-- =========================================================================
-- Universal GPU Horizontal Mirror (HFlip.glsl)
-- =========================================================================

local function is_hflip_active()
    for _, s in ipairs(mp.get_property_native("glsl-shaders") or {}) do
        if type(s) == "string" and s:find("HFlip", 1, true) then
            return true
        end
    end
    return false
end

local function sync_hflip_axis()
    if not is_hflip_active() then return end
    local rot = mp.get_property_number("video-params/rotate", 0) or 0
    local axis = ((rot % 180) == 90) and 1 or 0
    util.set_shader_opts("HFlip", { FlipAxis = axis })
end

local function remove_hflip()
    if not is_hflip_active() then return end
    local out = {}
    for _, s in ipairs(mp.get_property_native("glsl-shaders") or {}) do
        if type(s) == "string" and s:match("%S") and not s:find("HFlip", 1, true) then
            table.insert(out, s)
        end
    end
    mp.set_property_native("glsl-shaders", out)
end

local function toggle_hflip()
    if is_hflip_active() then
        remove_hflip()
        toast("HORIZONTAL MIRROR", "OFF", "yellow", 1.8)
    else
        local rot = mp.get_property_number("video-params/rotate", 0) or 0
        local axis = ((rot % 180) == 90) and 1 or 0
        util.set_shader_opts("HFlip", { FlipAxis = axis })
        mp.commandv("change-list", "glsl-shaders", "append", HFLIP_SHADER)
        toast("HORIZONTAL MIRROR", "ON (Mirrored)", "cyan", 1.8)
    end
end

-- =========================================================================
-- Geometry, 1:1 Scale Math, Cursor-Centric Zoom & Pan Clamping
-- =========================================================================

local function get_display_image_size()
    local dw = mp.get_property_number("video-params/dw", 0)
    local dh = mp.get_property_number("video-params/dh", 0)
    if dw <= 0 or dh <= 0 then
        dw = mp.get_property_number("dwidth", 0)
        dh = mp.get_property_number("dheight", 0)
    end
    local rot = mp.get_property_number("video-params/rotate", 0) or 0
    if (rot % 180) == 90 then
        dw, dh = dh, dw
    end
    return dw, dh
end

local function get_viewport_metrics()
    local d = mp.get_property_native("osd-dimensions")
    if not d or d.w <= 0 or d.h <= 0 then return nil end

    local vid_w = d.w - (d.ml or 0) - (d.mr or 0)
    local vid_h = d.h - (d.mt or 0) - (d.mb or 0)
    if vid_w <= 0 or vid_h <= 0 then return nil end

    local disp_w, disp_h = get_display_image_size()
    local cur_zoom = mp.get_property_number("video-zoom", 0)
    local cur_scale = (disp_w > 0) and (vid_w / disp_w) or (2 ^ cur_zoom)

    return {
        d         = d,
        vid_w     = vid_w,
        vid_h     = vid_h,
        disp_w    = disp_w,
        disp_h    = disp_h,
        cur_zoom  = cur_zoom,
        cur_scale = cur_scale,
    }
end

local function compute_pan_bounds(win_w, win_h, vid_w, vid_h)
    local max_x = (vid_w > win_w + 0.5) and (0.5 - win_w / (2.0 * vid_w)) or 0.0
    local max_y = (vid_h > win_h + 0.5) and (0.5 - win_h / (2.0 * vid_h)) or 0.0
    return math.max(0.0, max_x), math.max(0.0, max_y)
end

local function clamp_pan_only()
    local m = get_viewport_metrics()
    if not m then return end
    local max_x, max_y = compute_pan_bounds(m.d.w, m.d.h, m.vid_w, m.vid_h)
    local px = mp.get_property_number("video-pan-x", 0)
    local py = mp.get_property_number("video-pan-y", 0)
    local cpx = (max_x == 0) and 0 or clamp(px, -max_x, max_x)
    local cpy = (max_y == 0) and 0 or clamp(py, -max_y, max_y)
    if math.abs(cpx - px) > 1e-5 then mp.set_property_number("video-pan-x", cpx) end
    if math.abs(cpy - py) > 1e-5 then mp.set_property_number("video-pan-y", cpy) end
end

local function apply_zoom_target(new_zoom, anchor_x, anchor_y, silent)
    local m = get_viewport_metrics()
    if not m then return end

    local fit_w = m.vid_w / (2 ^ m.cur_zoom)
    local min_zoom = -2.0
    local max_zoom = 5.0
    if m.disp_w > 0 and fit_w > 0 then
        min_zoom = math.min(0.0, math.log((cfg.min_scale * m.disp_w) / fit_w) / math.log(2))
        max_zoom = math.max(1.0, math.log((cfg.max_scale * m.disp_w) / fit_w) / math.log(2))
    end

    new_zoom = clamp(new_zoom, min_zoom, max_zoom)
    if math.abs(new_zoom) < 0.02 then
        new_zoom = 0.0
    end

    local dz = new_zoom - m.cur_zoom
    local factor = 2 ^ dz
    local vid_w_new = m.vid_w * factor
    local vid_h_new = m.vid_h * factor

    local cx_old = m.d.ml + m.vid_w * 0.5
    local cy_old = m.d.mt + m.vid_h * 0.5

    local ax = anchor_x
    local ay = anchor_y
    if not ax or not ay or ax < 0 or ay < 0 or ax > m.d.w or ay > m.d.h then
        ax = m.d.w * 0.5
        ay = m.d.h * 0.5
    end

    local cx_new = ax - (ax - cx_old) * factor
    local cy_new = ay - (ay - cy_old) * factor

    local max_x, max_y = compute_pan_bounds(m.d.w, m.d.h, vid_w_new, vid_h_new)
    local pan_x = (max_x == 0) and 0 or clamp((cx_new - m.d.w * 0.5) / vid_w_new, -max_x, max_x)
    local pan_y = (max_y == 0) and 0 or clamp((cy_new - m.d.h * 0.5) / vid_h_new, -max_y, max_y)

    mp.set_property_number("video-align-x", 0)
    mp.set_property_number("video-align-y", 0)
    mp.set_property_number("panscan", 0)
    mp.set_property_number("video-zoom", new_zoom)
    mp.set_property_number("video-pan-x", pan_x)
    mp.set_property_number("video-pan-y", pan_y)

    if not silent then
        local new_scale = (m.disp_w > 0) and (vid_w_new / m.disp_w) or (2 ^ new_zoom)
        local pct = math.floor(new_scale * 100 + 0.5)
        if math.abs(new_zoom) < 1e-4 then
            toast("ZOOM", string.format("%d%% (Fit Window)", pct), "green", 1.2)
        elseif math.abs(new_scale - 1.0) < 0.015 then
            toast("ZOOM", "100% (1:1 Native Pixels)", "green", 1.4)
        else
            toast("ZOOM", string.format("%d%% (Factor: %+.2f)", pct, new_zoom), "cyan", 1.2)
        end
    end
end

local function zoom_at_cursor(delta, use_cursor)
    local cur_zoom = mp.get_property_number("video-zoom", 0)
    if use_cursor then
        local mx, my = mp.get_mouse_pos()
        apply_zoom_target(cur_zoom + delta, mx, my, false)
    else
        apply_zoom_target(cur_zoom + delta, nil, nil, false)
    end
end

local function toggle_1to1(use_cursor)
    local m = get_viewport_metrics()
    if not m or m.disp_w <= 0 then return end

    if math.abs(m.cur_scale - 1.0) < 0.015 then
        apply_zoom_target(0.0, nil, nil, false)
    else
        local target_zoom = m.cur_zoom + (math.log(1.0 / m.cur_scale) / math.log(2))
        if use_cursor then
            local mx, my = mp.get_mouse_pos()
            apply_zoom_target(target_zoom, mx, my, false)
        else
            apply_zoom_target(target_zoom, nil, nil, false)
        end
    end
end

local function reset_geometry(full_reset)
    mp.set_property_number("video-zoom", 0)
    mp.set_property_number("video-pan-x", 0)
    mp.set_property_number("video-pan-y", 0)
    mp.set_property_number("video-align-x", 0)
    mp.set_property_number("video-align-y", 0)
    mp.set_property_number("panscan", 0)
    if full_reset then
        mp.set_property_number("video-rotate", 0)
        remove_hflip()
        toast("IMAGE RESET", "Fit Window • 0° • Unmirrored", "yellow", 1.8)
    else
        toast("GEOMETRY", "Zoom & Pan Reset (Fit Window)", "yellow", 1.6)
    end
end

-- =========================================================================
-- Transparency Background Toggle (OLED Pure Black <-> Dark Checkerboard)
-- =========================================================================

local function restore_background()
    if not saved_bg then return end
    checkerboard_on = false
    mp.set_property("background", saved_bg.mode)
    mp.set_property("background-color", saved_bg.color)
    mp.set_property("background-tile-color-0", saved_bg.t0)
    mp.set_property("background-tile-color-1", saved_bg.t1)
    mp.set_property_number("background-tile-size", saved_bg.tsize)
    saved_bg = nil
end

local function toggle_checkerboard()
    if not checkerboard_on then
        if not saved_bg then
            saved_bg = {
                mode  = mp.get_property("background") or "color",
                color = mp.get_property("background-color") or "#000000",
                t0    = mp.get_property("background-tile-color-0") or "#000000",
                t1    = mp.get_property("background-tile-color-1") or "#000000",
                tsize = mp.get_property_number("background-tile-size", 16),
            }
        end
        checkerboard_on = true
        mp.set_property("background", "tiles")
        mp.set_property("background-tile-color-0", "#161616")
        mp.set_property("background-tile-color-1", "#242424")
        mp.set_property_number("background-tile-size", 16)
        toast("TRANSPARENCY BG", "Dark Checkerboard (Alpha Grid)", "cyan", 1.8)
    else
        restore_background()
        toast("TRANSPARENCY BG", "Pure OLED Black (#000000)", "green", 1.8)
    end
end

-- =========================================================================
-- Gallery Navigation (Keeps Bottom Bar Alive When Browsing From Bar)
-- =========================================================================

local function step_gallery(dir, from_bar)
    local count = mp.get_property_number("playlist-count", 1)
    local pos1  = mp.get_property_number("playlist-pos-1", 1)

    if from_bar or bar_visible then
        nav_lock_until = mp.get_time() + 1.0
        restore_bar_on_load = true
    end

    if count <= 1 then
        toast("GALLERY", "Single image (1 / 1)", "gray", 1.4)
        return
    end

    if dir < 0 then
        if pos1 <= 1 then
            mp.set_property_number("playlist-pos", count - 1)
        else
            mp.commandv("playlist-prev")
        end
    else
        if pos1 >= count then
            mp.set_property_number("playlist-pos", 0)
        else
            mp.commandv("playlist-next")
        end
    end
end

-- =========================================================================
-- Zero-Dependency Pure-Lua EXIF & Image Header Parser
-- Supports: JPEG (APP1 Exif), PNG (IHDR + eXIf), WebP (RIFF EXIF), TIFF
-- =========================================================================

local function u16(buf, pos, le)
    if pos < 1 or pos + 1 > #buf then return nil end
    local b1, b2 = buf:byte(pos, pos + 1)
    return le and (b1 + b2 * 256) or (b1 * 256 + b2)
end

local function u32(buf, pos, le)
    if pos < 1 or pos + 3 > #buf then return nil end
    local b1, b2, b3, b4 = buf:byte(pos, pos + 3)
    return le and (b1 + b2 * 256 + b3 * 65536 + b4 * 16777216)
               or (b1 * 16777216 + b2 * 65536 + b3 * 256 + b4)
end

local function s32(buf, pos, le)
    local v = u32(buf, pos, le)
    if not v then return nil end
    return (v >= 2147483648) and (v - 4294967296) or v
end

local TYPE_SIZES = {
    [1] = 1, [2] = 1, [3] = 2, [4] = 4, [5] = 8,
    [6] = 1, [7] = 1, [8] = 2, [9] = 4, [10] = 8,
}

local function parse_tiff_exif(tiff)
    if not tiff or #tiff < 8 then return nil end
    local endian = tiff:sub(1, 2)
    local le
    if endian == "II" then
        le = true
    elseif endian == "MM" then
        le = false
    else
        return nil
    end

    if u16(tiff, 3, le) ~= 42 then return nil end
    local ifd0_off = u32(tiff, 5, le)
    if not ifd0_off then return nil end

    local raw = {}
    local visited = {}

    local function read_ifd(off)
        if not off or off <= 0 or visited[off] then return end
        visited[off] = true

        local base = 1 + off
        local count = u16(tiff, base, le)
        if not count or count == 0 then return end

        local limit = math.min(count, 128)
        for i = 0, limit - 1 do
            local ent = base + 2 + i * 12
            if ent + 11 > #tiff then break end

            local tag = u16(tiff, ent, le)
            local typ = u16(tiff, ent + 2, le)
            local cnt = u32(tiff, ent + 4, le)
            local esz = TYPE_SIZES[typ]

            if tag and esz and cnt and cnt > 0 and cnt <= 4096 then
                local total = cnt * esz
                local vpos
                if total <= 4 then
                    vpos = ent + 8
                else
                    local rel = u32(tiff, ent + 8, le)
                    vpos = rel and (1 + rel) or nil
                end

                if vpos and vpos >= 1 and vpos + total - 1 <= #tiff then
                    if typ == 2 then
                        local str = tiff:sub(vpos, vpos + total - 1):gsub("%z.*", "")
                        str = str:match("^%s*(.-)%s*$")
                        if str ~= "" then raw[tag] = str end
                    elseif typ == 3 then
                        raw[tag] = u16(tiff, vpos, le)
                    elseif typ == 4 then
                        raw[tag] = u32(tiff, vpos, le)
                    elseif typ == 5 then
                        local n = u32(tiff, vpos, le)
                        local d = u32(tiff, vpos + 4, le)
                        if n and d and d > 0 then raw[tag] = { n = n, d = d } end
                    elseif typ == 10 then
                        local n = s32(tiff, vpos, le)
                        local d = s32(tiff, vpos + 4, le)
                        if n and d and d ~= 0 then raw[tag] = { n = n, d = d } end
                    end
                end
            end
        end
    end

    read_ifd(ifd0_off)
    if type(raw[0x8769]) == "number" then
        read_ifd(raw[0x8769])
    end

    local out = {}

    local make  = type(raw[0x010F]) == "string" and raw[0x010F] or ""
    local model = type(raw[0x0110]) == "string" and raw[0x0110] or ""
    if make ~= "" and model ~= "" then
        if model:lower():find(make:lower(), 1, true) then
            out.camera = model
        else
            out.camera = make .. " " .. model
        end
    elseif model ~= "" then
        out.camera = model
    elseif make ~= "" then
        out.camera = make
    end

    if type(raw[0xA434]) == "string" then
        out.lens = raw[0xA434]
    end

    if type(raw[0x920A]) == "table" then
        local fl = raw[0x920A].n / raw[0x920A].d
        out.focal = (math.abs(fl - math.floor(fl + 0.5)) < 0.05)
            and string.format("%dmm", math.floor(fl + 0.5))
            or  string.format("%.1fmm", fl)
    end
    if type(raw[0xA405]) == "number" and raw[0xA405] > 0 then
        out.focal_35 = string.format("%dmm eq", raw[0xA405])
    end

    if type(raw[0x829D]) == "table" then
        local fn = raw[0x829D].n / raw[0x829D].d
        out.aperture = string.format("f/%.1f", fn):gsub("%.0$", "")
    end

    if type(raw[0x829A]) == "table" then
        local n, d = raw[0x829A].n, raw[0x829A].d
        if n > 0 and d > 0 then
            if n < d then
                out.shutter = string.format("1/%ds", math.floor(d / n + 0.5))
            else
                out.shutter = string.format("%.1fs", n / d):gsub("%.0s$", "s")
            end
        end
    end

    if type(raw[0x8827]) == "number" and raw[0x8827] > 0 then
        out.iso = "ISO " .. tostring(raw[0x8827])
    end

    local dt = (type(raw[0x9003]) == "string" and raw[0x9003])
            or (type(raw[0x0132]) == "string" and raw[0x0132])
    if dt then
        out.date = dt:gsub("^(%d%d%d%d):(%d%d):(%d%d)", "%1-%2-%3")
    end

    if type(raw[0x0131]) == "string" then
        out.software = raw[0x0131]
    end

    if type(raw[0xA001]) == "number" then
        if raw[0xA001] == 1 then out.colorspace = "sRGB"
        elseif raw[0xA001] == 2 or raw[0xA001] == 65535 then out.colorspace = "Uncalibrated / WCG" end
    end

    return out
end

local PNG_COLOR_TYPES = {
    [0] = "Grayscale",
    [2] = "RGB",
    [3] = "Indexed Palette",
    [4] = "Grayscale + Alpha",
    [6] = "RGBA (Alpha)",
}

local function read_image_exif(path)
    if not path or path == "" or path:find("^%a+://") then return nil end
    if exif_cache_path == path then return exif_cache_data end

    exif_cache_path = path
    exif_cache_data = nil

    local f = io.open(path, "rb")
    if not f then return nil end
    local head = f:read(524288) or ""
    f:close()
    if #head < 12 then return nil end

    local tiff_slice = nil
    local png_info = nil

    -- 1. TIFF
    local sig4 = head:sub(1, 4)
    if sig4 == "II*\0" or sig4 == "MM\0*" then
        tiff_slice = head

    -- 2. JPEG
    elseif head:byte(1) == 0xFF and head:byte(2) == 0xD8 then
        local pos = 3
        local iter = 0
        while pos + 3 <= #head and iter < 512 do
            iter = iter + 1
            while pos <= #head and head:byte(pos) ~= 0xFF do pos = pos + 1 end
            while pos <= #head and head:byte(pos) == 0xFF do pos = pos + 1 end
            if pos > #head then break end

            local marker = head:byte(pos)
            pos = pos + 1
            if marker == 0xDA or marker == 0xD9 then break end
            if marker == 0x00 or marker == 0x01 or (marker >= 0xD0 and marker <= 0xD7) then
                -- standalone marker without length
            else
                local seg_len = u16(head, pos, false)
                if not seg_len or seg_len < 2 then break end
                local seg_start = pos + 2
                local seg_end   = pos + seg_len - 1
                if marker == 0xE1 and seg_end <= #head and head:sub(seg_start, seg_start + 5) == "Exif\0\0" then
                    tiff_slice = head:sub(seg_start + 6, seg_end)
                    break
                end
                pos = pos + seg_len
            end
        end

    -- 3. PNG
    elseif head:sub(1, 8) == "\137PNG\r\n\026\n" then
        local pos = 9
        local iter = 0
        while pos + 11 <= #head and iter < 256 do
            iter = iter + 1
            local clen = u32(head, pos, false)
            if not clen then break end
            local ctype = head:sub(pos + 4, pos + 7)
            local dstart = pos + 8
            local dend   = dstart + clen - 1
            if ctype == "IHDR" and clen >= 13 and dend <= #head then
                local bpc = head:byte(dstart + 8)
                local ct  = head:byte(dstart + 9)
                png_info = string.format("%d-bit %s", bpc or 8, PNG_COLOR_TYPES[ct] or "PNG")
            elseif ctype == "eXIf" and clen >= 8 and dend <= #head then
                tiff_slice = head:sub(dstart, dend)
                break
            elseif ctype == "IEND" then
                break
            end
            pos = pos + 12 + clen
        end

    -- 4. WebP
    elseif head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then
        local pos = 13
        local iter = 0
        while pos + 7 <= #head and iter < 128 do
            iter = iter + 1
            local ctype = head:sub(pos, pos + 3)
            local clen  = u32(head, pos + 4, true)
            if not clen then break end
            local dstart = pos + 8
            local dend   = dstart + clen - 1
            if ctype == "EXIF" and dend <= #head then
                local sl = head:sub(dstart, dend)
                if sl:sub(1, 6) == "Exif\0\0" then sl = sl:sub(7) end
                tiff_slice = sl
                break
            end
            pos = pos + 8 + clen + (clen % 2)
        end
    end

    local parsed = tiff_slice and parse_tiff_exif(tiff_slice) or {}
    parsed.png_info = png_info
    exif_cache_data = parsed
    return parsed
end

-- =========================================================================
-- Badges & Telemetry Formatters
-- =========================================================================

local function get_image_format_label()
    local raw_vc  = (mp.get_property("video-codec") or mp.get_property("video-format") or ""):lower()
    local raw_fmt = (mp.get_property("file-format") or ""):lower()
    local path    = (mp.get_property("filename") or ""):lower()

    if raw_vc:find("jxl") or raw_fmt:find("jxl") or path:match("%.jxl$") then return "JPEG XL" end
    if raw_vc:find("avif") or raw_fmt:find("avif") or path:match("%.avif$") then return "AVIF" end
    if raw_vc:find("hevc") or path:match("%.heic$") or path:match("%.heif$") then return "HEIF / HEIC" end
    if raw_vc:find("webp") or raw_fmt:find("webp") or path:match("%.webp$") then return "WEBP" end
    if raw_vc:find("png") or path:match("%.png$") or path:match("%.apng$") then return "PNG" end
    if raw_vc:find("gif") or path:match("%.gif$") then return "GIF" end
    if raw_vc:find("jpeg") or raw_vc:find("mjpeg") or path:match("%.jpe?g$") then return "JPEG" end
    if raw_vc:find("tiff") or path:match("%.tiff?$") then return "TIFF" end
    if raw_vc:find("bmp") or path:match("%.bmp$") then return "BMP" end

    local ext = path:match("%.([^.]+)$")
    return ext and ext:upper() or "IMAGE"
end

local function get_upscaler_badge()
    local kind = util.upscaler_kind()
    if kind == "vsr"  then return "RTX VSR",  cfg.color_green end
    if kind == "nis"  then return "NIS",      cfg.color_cyan end
    if kind == "fsr"  then return "FSR 1.0",  cfg.color_cyan end
    if kind == "sgsr" then return "SGSR",     cfg.color_cyan end
    if kind == "glsl" then return "GLSL",     cfg.color_cyan end

    local base = (mp.get_property("scale") or "spline36"):upper()
    return base, (base == "NEAREST") and cfg.color_yellow or cfg.color_gray
end

local function get_dynamic_range_badge()
    local kind = util.dynamic_range_kind(1.05)
    if kind == "truehdr" then return "RTX TRUE HDR", cfg.color_green end
    if kind == "pq"      then return "HDR10 (PQ)",   cfg.color_cyan end
    if kind == "hlg"     then return "HDR (HLG)",    cfg.color_cyan end
    if kind == "bt2020"  then return "BT.2020",      cfg.color_cyan end
    return "SDR", cfg.color_gray
end

local function get_zoom_label()
    local m = get_viewport_metrics()
    if not m then return "FIT", cfg.color_gray end

    local pct = math.floor(m.cur_scale * 100 + 0.5)
    if math.abs(m.cur_zoom) < 1e-4 then
        return string.format("%d%% FIT", pct), cfg.color_gray
    elseif math.abs(m.cur_scale - 1.0) < 0.015 then
        return "100% 1:1", cfg.color_green
    end
    return string.format("%d%%", pct), cfg.color_cyan
end

-- =========================================================================
-- Dark Glass Image Gallery Bottom Bar (Replaces custom-osc.lua on Images)
-- =========================================================================

local function schedule_bar_autohide()
    if is_panning or is_hover_bar or mp.get_time() < nav_lock_until then return end
    if not hide_timer or not hide_timer:is_enabled() then
        hide_timer = mp.add_timeout(cfg.autohide_delay, function()
            if not is_panning and not is_hover_bar and mp.get_time() >= nav_lock_until then
                hide_bar()
            end
        end)
    end
end

local function request_bar_render()
    if not bar_visible or not image_active then
        bar_overlay:remove()
        return
    end
    if bar_render_pend then return end
    bar_render_pend = true
    mp.add_timeout(0.016, function()
        bar_render_pend = false
        if bar_visible and image_active then
            draw_bar()
        else
            bar_overlay:remove()
        end
    end)
end

hide_bar = function()
    cancel_idle_check()
    restore_bar_on_load = false
    if not bar_visible then return end
    bar_visible = false
    is_hover_bar = false
    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
    bar_overlay:remove()
end

local function show_bar()
    if not image_active or mp.get_property_native("user-data/clip-maker-active") then
        hide_bar()
        return
    end
    cancel_idle_check()
    bar_visible = true
    restore_bar_on_load = false
    request_bar_render()
    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
    schedule_bar_autohide()
end

draw_bar = function()
    if not bar_visible or not image_active then
        bar_overlay:remove()
        return
    end

    local d, scale = glass.begin_frame(bar_overlay, cfg)
    if not d then return end

    local pad_x = math.floor(20 * scale)
    local margin_x = math.floor(24 * scale)
    local margin_bottom = math.floor(18 * scale)

    local bar_w = d.w - (margin_x * 2)
    local bar_h = math.floor(66 * scale)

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

    -- 3. Top Header Row: Diamond + Filename + Right Live Badges
    local info_y = y1 + math.floor(10 * scale)
    local title_fs = math.floor(11.5 * scale)
    local filename = sanitize_ass(mp.get_property("filename") or mp.get_property("media-title") or "Image")

    local d_rad = math.max(3, math.floor(3 * scale))
    local d_cx  = x1 + pad_x + d_rad
    local d_cy  = info_y + math.floor(title_fs * 0.55)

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
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        d_cx + d_rad + math.floor(6 * scale), info_y, cfg.font_face, title_fs, cfg.color_white, util.truncate_string(filename, 46)))

    -- Right Telemetry Badges
    local disp_w, disp_h = get_display_image_size()
    local fmt_lbl = get_image_format_label()
    local zoom_lbl, zoom_col = get_zoom_label()
    local upsc_lbl, upsc_col = get_upscaler_badge()
    local hdr_lbl, hdr_col   = get_dynamic_range_badge()
    local badge_fs = math.floor(10 * scale)

    local badges = { string.format("{\\c&H%s&}[%s]", cfg.color_cyan, fmt_lbl) }
    if disp_w > 0 and disp_h > 0 then
        table.insert(badges, string.format("{\\c&H%s&}[%dx%d]", cfg.color_white, disp_w, disp_h))
    end
    table.insert(badges, string.format("{\\c&H%s&}[%s]", zoom_col, zoom_lbl))
    table.insert(badges, string.format("{\\c&H%s&}[%s]", upsc_col, upsc_lbl))
    table.insert(badges, string.format("{\\c&H%s&}[%s]", hdr_col, hdr_lbl))

    ass:new_event()
    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\bord1\\3c&H000000&\\shad1}%s",
        x2 - pad_x, info_y, cfg.font_face, badge_fs, table.concat(badges, "   ")))

    -- 4. Bottom Interactive Controls Row
    local ctrl_y = y1 + math.floor(34 * scale)
    local ctrl_h = math.floor(22 * scale)
    local btn_fs = math.floor(11 * scale)

    local function draw_btn(box, x_pos, w_px, label, active, default_col)
        box.x1, box.y1, box.x2, box.y2 = x_pos, ctrl_y, x_pos + w_px, ctrl_y + ctrl_h
        local hov = point_in_box(mouse_x, mouse_y, box)
        local bg_alpha = hov and "55" or (active and "85" or "B5")
        local bg_col   = active and cfg.color_green or cfg.color_dark_box
        local txt_col  = hov and cfg.color_cyan or (active and cfg.color_white or (default_col or cfg.color_white))

        ass:new_event()
        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H%s&}", bg_col, bg_alpha))
        ass:pos(0, 0)
        ass:draw_start()
        ass:round_rect_cw(box.x1, box.y1, box.x2, box.y2, 4 * scale)
        ass:draw_stop()

        ass:new_event()
        ass:append(string.format("{\\an5\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
            box.x1 + math.floor(w_px * 0.5), ctrl_y + math.floor(ctrl_h * 0.5), cfg.font_face, btn_fs, txt_col, label))
        return box.x2
    end

    local cx = x1 + pad_x
    local gap = math.floor(7 * scale)
    local nav_w = math.floor(28 * scale)

    cx = draw_btn(bar_layout.btn_prev, cx, nav_w, "|◀", false, cfg.color_white) + gap
    cx = draw_btn(bar_layout.btn_next, cx, nav_w, "▶|", false, cfg.color_white) + math.floor(12 * scale)

    -- Gallery Index Counter
    local pl_pos = mp.get_property_number("playlist-pos-1", 1)
    local pl_cnt = mp.get_property_number("playlist-count", 1)
    local idx_str = string.format("IMAGE %d / %d", pl_pos, pl_cnt)
    ass:new_event()
    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord1\\3c&H000000&\\shad1}%s",
        cx, ctrl_y + math.floor(3 * scale), cfg.font_face, math.floor(11 * scale), cfg.color_cyan, idx_str))

    -- Right Action Pills (right-to-left)
    local m = get_viewport_metrics()
    local is_1to1  = m and (math.abs(m.cur_scale - 1.0) < 0.015) or false
    local is_hflip = is_hflip_active()
    local rot_deg  = mp.get_property_number("video-rotate", 0) or 0

    local rx = x2 - pad_x

    local function place_right_btn(box, label, w_px, active, col)
        local bx1 = rx - w_px
        draw_btn(box, bx1, w_px, label, active, col)
        rx = bx1 - gap
    end

    place_right_btn(bar_layout.btn_exif,  "[X] EXIF", math.floor(68 * scale), hud_visible, cfg.color_white)
    place_right_btn(bar_layout.btn_bg,    checkerboard_on and "[T] GRID" or "[T] OLED", math.floor(72 * scale), checkerboard_on, cfg.color_white)
    place_right_btn(bar_layout.btn_flip,  "FLIP", math.floor(46 * scale), is_hflip, cfg.color_white)
    place_right_btn(bar_layout.btn_rot_r, "ROT +90°", math.floor(72 * scale), rot_deg ~= 0, cfg.color_white)
    place_right_btn(bar_layout.btn_rot_l, "ROT -90°", math.floor(72 * scale), false, cfg.color_white)
    place_right_btn(bar_layout.btn_1to1,  is_1to1 and "[1] FIT" or "[1] 1:1", math.floor(66 * scale), is_1to1, cfg.color_green)

    bar_overlay.data = ass.text
    bar_overlay:update()
end

-- =========================================================================
-- Dark Glass IMAGE & EXIF INSPECTOR HUD (Toggled via 'x' or [X] EXIF)
-- =========================================================================

draw_hud = function()
    if not hud_visible or not image_active then
        hud_overlay:remove()
        return
    end

    local d, scale = glass.begin_frame(hud_overlay, cfg, { anchor = "top-left", width = 390 })
    if not d then return end

    local path     = mp.get_property("path") or ""
    local filename = sanitize_ass(mp.get_property("filename") or "Unknown Image")
    local fmt_lbl  = get_image_format_label()
    local fsize_b  = mp.get_property_number("file-size", 0)
    local fsize_s  = (fsize_b > 0) and string.format("%.2f MB", fsize_b / (1024 * 1024)) or "N/A"

    local disp_w, disp_h = get_display_image_size()
    local raw_w = mp.get_property_number("width", disp_w)
    local raw_h = mp.get_property_number("height", disp_h)
    local res_s = (disp_w > 0 and disp_h > 0)
        and string.format("%dx%d (%.1f MP)", disp_w, disp_h, (raw_w * raw_h) / 1000000)
        or "N/A"

    local ar_s = "N/A"
    if disp_w > 0 and disp_h > 0 then
        local ar = disp_w / disp_h
        if math.abs(ar - 16/9) < 0.02 then ar_s = "16:9"
        elseif math.abs(ar - 3/2) < 0.02 then ar_s = "3:2"
        elseif math.abs(ar - 4/3) < 0.02 then ar_s = "4:3"
        elseif math.abs(ar - 1.0) < 0.02 then ar_s = "1:1 (Square)"
        else ar_s = string.format("%.2f:1", ar) end
    end

    local exif = read_image_exif(path) or {}
    local pixfmt = mp.get_property("video-params/pixelformat") or ""
    local depth_s = exif.png_info or ((pixfmt ~= "") and pixfmt:upper() or "N/A")

    local prim = mp.get_property("video-params/primaries") or ""
    local color_s = exif.colorspace or (prim ~= "" and prim:upper() or "sRGB")

    local pl_pos = mp.get_property_number("playlist-pos-1", 1)
    local pl_cnt = mp.get_property_number("playlist-count", 1)
    local zoom_lbl, zoom_col = get_zoom_label()
    local upsc_lbl, upsc_col = get_upscaler_badge()
    local rot_deg = mp.get_property_number("video-rotate", 0) or 0
    local hflip   = is_hflip_active()
    local orient_s = string.format("%d°%s", rot_deg, hflip and " (Mirrored)" or "")

    local image_items = {
        { "Format",      fmt_lbl,                              cfg.color_cyan },
        { "Resolution",  res_s,                                cfg.color_white },
        { "Aspect",      ar_s,                                 cfg.color_white },
        { "Pixel / Bit", depth_s,                              cfg.color_cyan },
        { "Color Space", color_s,                              cfg.color_yellow },
        { "File Size",   fsize_s,                              cfg.color_white },
        { "Gallery",     string.format("%d / %d", pl_pos, pl_cnt), cfg.color_cyan },
    }

    local view_items = {
        { "Zoom Scale",  zoom_lbl,                                           zoom_col },
        { "Orientation", orient_s,                                           (rot_deg ~= 0 or hflip) and cfg.color_yellow or cfg.color_white },
        { "Background",  checkerboard_on and "Dark Checkerboard" or "OLED Black", checkerboard_on and cfg.color_cyan or cfg.color_green },
        { "Scaler",      upsc_lbl,                                           upsc_col },
    }

    local exif_items = {}
    if exif.camera then
        table.insert(exif_items, { "Camera", sanitize_ass(exif.camera), cfg.color_white })
    end
    if exif.lens then
        table.insert(exif_items, { "Lens", sanitize_ass(util.truncate_string(exif.lens, 26)), cfg.color_cyan })
    end
    local exp_parts = {}
    if exif.focal then
        table.insert(exp_parts, exif.focal_35 and (exif.focal .. " (" .. exif.focal_35 .. ")") or exif.focal)
    end
    if exif.aperture then table.insert(exp_parts, exif.aperture) end
    if exif.shutter  then table.insert(exp_parts, exif.shutter) end
    if exif.iso      then table.insert(exp_parts, exif.iso) end
    if #exp_parts > 0 then
        table.insert(exif_items, { "Exposure", table.concat(exp_parts, " • "), cfg.color_green })
    end
    if exif.date then
        table.insert(exif_items, { "Date Taken", sanitize_ass(exif.date), cfg.color_white })
    end
    if exif.software and not exif.camera then
        table.insert(exif_items, { "Software", sanitize_ass(util.truncate_string(exif.software, 26)), cfg.color_gray })
    end
    if #exif_items == 0 then
        table.insert(exif_items, { "EXIF Tags", "None embedded", cfg.color_gray })
    end

    glass.draw(hud_overlay, cfg, {
        d        = d,
        scale    = scale,
        title    = "IMAGE & EXIF INSPECTOR",
        subtitle = util.truncate_string(filename, 34),
        width    = 390,
        anchor   = "top-left",
        sections = {
            { title = "IMAGE",         items = image_items },
            { title = "VIEWPORT",      items = view_items },
            { title = "EXIF / CAMERA", items = exif_items },
        },
    })
end

hide_hud = function()
    if not hud_visible then return end
    hud_visible = false
    mp.set_property_native("user-data/image-hud-active", false)
    hud_overlay:remove()
    if bar_visible then request_bar_render() end
end

local function toggle_hud()
    if not image_active then return end
    hud_visible = not hud_visible
    mp.set_property_native("user-data/image-hud-active", hud_visible)
    if hud_visible then
        if mp.get_property_native("user-data/video-monitor-active") then
            mp.commandv("script-message", "set-video-monitor", "no")
        end
        draw_hud()
    else
        hud_overlay:remove()
    end
    if bar_visible then request_bar_render() end
end

local request_hud_redraw = util.coalesce(function()
    if hud_visible and image_active then draw_hud() end
end)

-- =========================================================================
-- Mouse Interaction (Smart Drag-to-Pan vs Window Drag + Bottom Bar Clicks)
-- =========================================================================

local function handle_mouse_left(e)
    if not image_active then return end
    if mp.get_property_native("user-data/clip-maker-active") or mp.get_property_native("user-data/keybinds-active") then
        return
    end

    if e.event == "down" or e.event == "press" then
        local mx, my = mp.get_mouse_pos()
        mouse_x, mouse_y = mx, my

        -- 1. Bottom Gallery Bar Controls
        if bar_visible and point_in_box(mx, my, bar_layout) then
            is_hover_bar = true
            if point_in_box(mx, my, bar_layout.btn_prev) then
                step_gallery(-1, true)
            elseif point_in_box(mx, my, bar_layout.btn_next) then
                step_gallery(1, true)
            elseif point_in_box(mx, my, bar_layout.btn_1to1) then
                toggle_1to1(false)
            elseif point_in_box(mx, my, bar_layout.btn_rot_l) then
                mp.commandv("no-osd", "cycle-values", "video-rotate", "270", "180", "90", "0")
            elseif point_in_box(mx, my, bar_layout.btn_rot_r) then
                mp.commandv("no-osd", "cycle-values", "video-rotate", "90", "180", "270", "0")
            elseif point_in_box(mx, my, bar_layout.btn_flip) then
                toggle_hflip()
            elseif point_in_box(mx, my, bar_layout.btn_bg) then
                toggle_checkerboard()
            elseif point_in_box(mx, my, bar_layout.btn_exif) then
                toggle_hud()
            end
            show_bar()
            return
        end

        -- 2. Canvas Drag: Pan if image overflows viewport, otherwise drag OS window
        local m = get_viewport_metrics()
        if m and (m.vid_w > m.d.w + 1 or m.vid_h > m.d.h + 1) then
            is_panning   = true
            pan_start_mx = mx
            pan_start_my = my
            pan_start_x  = mp.get_property_number("video-pan-x", 0)
            pan_start_y  = mp.get_property_number("video-pan-y", 0)
        else
            pcall(mp.command, "begin-vo-dragging")
        end
    elseif e.event == "up" then
        if is_panning then
            is_panning = false
            schedule_bar_autohide()
        end
    end
end

local function handle_mouse_left_dbl()
    if not image_active then return end
    if mp.get_property_native("user-data/clip-maker-active") or mp.get_property_native("user-data/keybinds-active") then
        return
    end
    local mx, my = mp.get_mouse_pos()
    if bar_visible and (is_hover_bar or point_in_box(mx, my, bar_layout)) then
        return
    end
    mp.commandv("cycle", "fullscreen")
end

local function on_mouse_move()
    if not image_active then return end
    local mx, my = mp.get_mouse_pos()
    mouse_x, mouse_y = mx, my

    local d = mp.get_property_native("osd-dimensions")
    if not d or d.h == 0 then return end

    if is_panning then
        local m = get_viewport_metrics()
        if m then
            local max_x, max_y = compute_pan_bounds(m.d.w, m.d.h, m.vid_w, m.vid_h)
            local raw_x = pan_start_x + (mx - pan_start_mx) / m.vid_w
            local raw_y = pan_start_y + (my - pan_start_my) / m.vid_h
            local new_x = (max_x == 0) and 0 or clamp(raw_x, -max_x, max_x)
            local new_y = (max_y == 0) and 0 or clamp(raw_y, -max_y, max_y)

            -- Re-anchor when hitting boundary so reversing direction feels immediate
            if new_x ~= raw_x then
                pan_start_x  = new_x
                pan_start_mx = mx
            end
            if new_y ~= raw_y then
                pan_start_y  = new_y
                pan_start_my = my
            end

            mp.set_property_number("video-pan-x", new_x)
            mp.set_property_number("video-pan-y", new_y)
        end
        return
    end

    is_hover_bar = bar_visible and point_in_box(mx, my, bar_layout)
    local in_trigger_zone = (my >= d.h * 0.82)

    if in_trigger_zone or is_hover_bar then
        show_bar()
    elseif bar_visible then
        schedule_bar_autohide()
    end

    if is_hover_bar and hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end

    if bar_visible then
        request_bar_render()
    end
end

local function on_mouse_leave()
    mouse_x, mouse_y = -1, -1
    is_hover_bar = false
    is_panning = false
    if bar_visible then
        if hide_timer then
            hide_timer:kill()
            hide_timer = nil
        end
        schedule_bar_autohide()
        request_bar_render()
    end
end

-- =========================================================================
-- Dynamic Forced Keybindings (Active Strictly While Viewing Still Images)
-- =========================================================================

local function set_image_bindings(enable)
    if enable == bindings_active then return end
    bindings_active = enable

    local keys = {
        { "MOUSE_MOVE",      on_mouse_move, false },
        { "MOUSE_LEAVE",     on_mouse_leave, false },
        { "WHEEL_UP",        function() zoom_at_cursor( cfg.zoom_step, true) end,  true },
        { "WHEEL_DOWN",      function() zoom_at_cursor(-cfg.zoom_step, true) end,  true },
        { "Ctrl+WHEEL_UP",   function() zoom_at_cursor( cfg.zoom_step, true) end,  true },
        { "Ctrl+WHEEL_DOWN", function() zoom_at_cursor(-cfg.zoom_step, true) end,  true },
        { "Ctrl++",          function() zoom_at_cursor( cfg.zoom_step, false) end, true },
        { "Ctrl+=",          function() zoom_at_cursor( cfg.zoom_step, false) end, true },
        { "Ctrl+-",          function() zoom_at_cursor(-cfg.zoom_step, false) end, true },
        { "MBTN_MID",        function() reset_geometry(false) end, false },
        { "Ctrl+BS",         function() reset_geometry(false) end, false },
        { "LEFT",            function() step_gallery(-1, false) end, true },
        { "RIGHT",           function() step_gallery( 1, false) end, true },
        { "1",               function() toggle_1to1(true) end, false },
        { "0",               function() reset_geometry(true) end, false },
        { "t",               toggle_checkerboard, false },
        { "x",               toggle_hud, false },
    }

    if enable then
        mp.add_forced_key_binding("MBTN_LEFT", "imgv_mbtn_left", handle_mouse_left, { complex = true })
        mp.add_forced_key_binding("MBTN_LEFT_DBL", "imgv_mbtn_left_dbl", handle_mouse_left_dbl)
        for _, entry in ipairs(keys) do
            local k, fn, rep = entry[1], entry[2], entry[3]
            mp.add_forced_key_binding(k, "imgv_" .. k, fn, rep and { repeatable = true } or nil)
        end
    else
        mp.remove_key_binding("imgv_mbtn_left")
        mp.remove_key_binding("imgv_mbtn_left_dbl")
        for _, entry in ipairs(keys) do
            mp.remove_key_binding("imgv_" .. entry[1])
        end
    end
end

-- =========================================================================
-- Lifecycle & Property Observers
-- =========================================================================

local function deactivate_image_mode()
    cancel_deactivate_timer()
    cancel_idle_check()
    if not image_active then return end
    image_active = false
    is_panning = false
    set_image_bindings(false)
    hide_bar()
    hide_hud()
    restore_background()
    mp.set_property_native("user-data/image-viewer-active", false)
end

local function activate_image_mode()
    cancel_deactivate_timer()
    cancel_idle_check()
    if image_active then return end
    image_active = true
    mp.set_property_native("user-data/image-viewer-active", true)
    set_image_bindings(true)
end

local function refresh_image_mode(_, vtrack)
    if vtrack and vtrack.image == true and vtrack.albumart ~= true then
        activate_image_mode()
        request_bar_render()
        request_hud_redraw()
    elseif vtrack ~= nil then
        -- Switched immediately to video or audio with albumart
        deactivate_image_mode()
    elseif image_active then
        -- vtrack can briefly become nil between playlist files: defer deactivation briefly
        cancel_deactivate_timer()
        deactivate_timer = mp.add_timeout(0.25, function()
            deactivate_timer = nil
            if not is_still_image_track() then
                deactivate_image_mode()
            end
        end)
    end
end

local IMAGE_EXT_SET = {
    png  = true, apng = true, jpg  = true, jpeg = true,
    webp = true, gif  = true, bmp  = true, tif  = true,
    tiff = true, avif = true, jxl  = true, heic = true, heif = true,
}

local ANIM_IMAGE_EXT_SET = {
    gif  = true,
    apng = true,
}

-- Apply lightweight image options BEFORE decoder/VO initialization to avoid
-- mid-open hwdec/video-sync/interpolation reconfiguration races on cold PNGs.
mp.add_hook("on_load", 35, function()
    local path = mp.get_property("stream-open-filename") or ""
    if path == "" then return end
    local lower = path:lower()
    if lower:match("^[%a%d%+%-%.]+://") and not lower:match("^https?://") then return end
    local clean = lower:gsub("[?#].*$", "")
    local ext = clean:match("%.([%a%d]+)$")
    if not ext or not IMAGE_EXT_SET[ext] then return end

    mp.set_property("file-local-options/hwdec", "no")
    mp.set_property("file-local-options/interpolation", "no")
    mp.set_property("file-local-options/video-sync", "audio")
    mp.set_property("file-local-options/keep-open", "always")
    mp.set_property("file-local-options/image-display-duration", "inf")
    mp.set_property("file-local-options/audio-file-auto", "no")
    mp.set_property("file-local-options/pause", "no")
    mp.set_property("file-local-options/target-colorspace-hint", "no")
    if ANIM_IMAGE_EXT_SET[ext] then
        mp.set_property("file-local-options/loop-file", "inf")
    else
        mp.set_property("file-local-options/loop-file", "no")
    end
end)

mp.register_event("file-loaded", function()
    cancel_idle_check()
    cancel_deactivate_timer()

    local cur_path = mp.get_property("path") or ""
    local is_new = (cur_path ~= "" and cur_path ~= last_image_path)
    if is_new then
        last_image_path = cur_path
        exif_cache_path = nil
        exif_cache_data = nil
    end

    if is_still_image_track() then
        -- Prevent rotation/mirroring from leaking between gallery photos
        if is_new then
            mp.set_property_number("video-rotate", 0)
            remove_hflip()
        end
        activate_image_mode()
        if bar_visible or restore_bar_on_load or is_hover_bar then
            show_bar()
        end
        request_hud_redraw()
    else
        deactivate_image_mode()
    end
end)

mp.register_event("end-file", function()
    is_panning = false
    if image_active and (bar_visible or restore_bar_on_load) and (is_hover_bar or mp.get_time() < nav_lock_until) then
        restore_bar_on_load = true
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

mp.register_event("shutdown", function()
    restore_background()
    set_image_bindings(false)
end)

mp.observe_property("current-tracks/video", "native", refresh_image_mode)

mp.observe_property("osd-dimensions", "native", function()
    if not image_active then return end
    if not is_panning and mp.get_property("scale") ~= "nearest" then
        clamp_pan_only()
    end
    request_bar_render()
    request_hud_redraw()
end)

mp.observe_property("video-rotate", "number", function()
    sync_hflip_axis()
    if not image_active then return end
    request_bar_render()
    request_hud_redraw()
end)

for _, prop in ipairs({ "video-zoom", "video-pan-x", "video-pan-y", "scale", "glsl-shaders", "vf", "playlist-pos-1", "playlist-count" }) do
    mp.observe_property(prop, "native", function()
        if not image_active then return end
        request_bar_render()
        request_hud_redraw()
    end)
end

-- Auto-close EXIF HUD if video-monitor opens at top-left
mp.observe_property("user-data/video-monitor-active", "bool", function(_, active)
    if active and hud_visible then
        hide_hud()
    end
end)
mp.observe_property("user-data/sound-monitor-active", "bool", request_hud_redraw)
mp.observe_property("user-data/gpu-monitor-active", "bool", request_hud_redraw)
mp.observe_property("user-data/playlist-hud-active", "bool", request_hud_redraw)

-- Script Message API (toggle-hflip works on both Videos and Still Images)
mp.register_script_message("toggle-hflip", toggle_hflip)
mp.register_script_message("toggle-image-hud", toggle_hud)
mp.register_script_message("image-toggle-1to1", function() toggle_1to1(false) end)
mp.register_script_message("image-toggle-bg", toggle_checkerboard)
mp.register_script_message("image-reset", function() reset_geometry(true) end)