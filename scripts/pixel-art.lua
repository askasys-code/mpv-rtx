-- =========================================================================
-- MPV Pixel Art Mode (Key F9)
-- Cycle: OFF -> Nearest + Integer scale -> Nearest + Fit -> OFF
--  * Integer: nearest-neighbour at the largest whole-number zoom that fits the
--    window (perfectly even pixels, no shimmering / uneven pixel widths)
--  * Fit:     nearest-neighbour filling the window (uneven pixels at non-integer zoom)
-- Neural / spatial upscalers (VSR, NIS, FSR, SGSR) are disabled while active,
-- since they would smooth the pixels. Master Reset (Backspace) also ends the mode.
-- =========================================================================

local mp = require("mp")

local MODES = { "off", "integer", "fit" }
local mode = 1            -- index into MODES
local saved_scale = nil   -- scale value to restore when leaving the mode

local function notify(title, msg, color, secs)
    mp.commandv("script-message", "notify", title, msg, color or "cyan", tostring(secs or 2))
end

local function is_scaler_shader(s)
    return type(s) == "string" and (s:find("NVScaler", 1, true) or s:find("FSR", 1, true) or s:find("SGSR", 1, true))
end

-- Display size of the video (aspect applied, rotation & active @downscale honoured)
local function video_display_size()
    local dw = mp.get_property_number("video-params/dw", 0)
    local dh = mp.get_property_number("video-params/dh", 0)

    local vf_str = mp.get_property("vf") or ""
    if vf_str:find("@downscale", 1, true) then
        local ds_factor = mp.get_property_number("user-data/downscale-factor", 1.0)
        if ds_factor > 0 and ds_factor < 0.999 then
            dw = math.floor(dw * ds_factor + 0.5)
            dh = math.floor(dh * ds_factor + 0.5)
        end
    end

    local rot = mp.get_property_number("video-params/rotate", 0) or 0
    if rot % 180 == 90 then dw, dh = dh, dw end
    return dw, dh
end

-- Fit ratio (window px per video px) with zoom 0
local function fit_ratio()
    local ow = mp.get_property_number("osd-width", 0)
    local oh = mp.get_property_number("osd-height", 0)
    local dw, dh = video_display_size()
    if ow <= 0 or oh <= 0 or dw <= 0 or dh <= 0 then return nil end
    return math.min(ow / dw, oh / dh)
end

local function apply_zoom()
    if MODES[mode] ~= "integer" then return end
    local r = fit_ratio()
    if not r then return end
    local zoom = 0
    if r >= 1 then
        local n = math.floor(r + 1e-6)
        zoom = math.log(n / r) / math.log(2)
    end
    mp.set_property_number("video-zoom", zoom)
    mp.set_property_number("video-pan-x", 0)
    mp.set_property_number("video-pan-y", 0)
end

local function set_mode(idx)
    local prev = MODES[mode]
    mode = idx
    local m = MODES[mode]

    if m == "off" then
        if prev ~= "off" then
            mp.set_property("scale", saved_scale or "lanczos")
            mp.set_property_number("video-zoom", 0)
            mp.set_property_number("video-pan-x", 0)
            mp.set_property_number("video-pan-y", 0)
        end
        notify("PIXEL ART", "OFF", "yellow", 1.8)
        return
    end

    if prev == "off" then
        saved_scale = mp.get_property("scale") or "lanczos"
        -- Drop smoothing upscalers (keep grain / CRT effects)
        local kept = {}
        for _, s in ipairs(mp.get_property_native("glsl-shaders") or {}) do
            if type(s) == "string" and s:match("%S") and not is_scaler_shader(s) then table.insert(kept, s) end
        end
        mp.set_property_native("glsl-shaders", kept)
        mp.commandv("vf", "remove", "@vsr")
        mp.commandv("vf", "remove", "@vsr_fmt")
    end

    mp.set_property("scale", "nearest")
    if m == "integer" then
        apply_zoom()
        notify("PIXEL ART", "Nearest | Integer Scale", "green", 2.0)
    else
        mp.set_property_number("video-zoom", 0)
        notify("PIXEL ART", "Nearest | Fit Window", "green", 2.0)
    end
end

mp.register_script_message("pixelart-toggle", function()
    set_mode(mode % #MODES + 1)
end)

-- Re-snap on window / video / downscale size changes while Integer mode is active
local function on_geometry() if MODES[mode] == "integer" then apply_zoom() end end
mp.observe_property("osd-width", "number", on_geometry)
mp.observe_property("osd-height", "number", on_geometry)
mp.observe_property("video-params/dw", "number", on_geometry)
mp.observe_property("video-params/dh", "number", on_geometry)
mp.observe_property("user-data/downscale-factor", "number", on_geometry)

-- Master Reset (or anything else) restoring the scaler ends the mode silently
mp.observe_property("scale", "string", function(_, v)
    if mode ~= 1 and v ~= "nearest" then mode = 1 end
end)

mp.register_event("file-loaded", function()
    -- Mode persists across files (handy for browsing sprite sets); re-apply snapping
    if MODES[mode] == "integer" then mp.add_timeout(0.1, apply_zoom) end
end)