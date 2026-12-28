-- =========================================================================
-- MPV Dynamic Proportional Startup & Mode-Aware Window Sizing (auto-geometry.lua)
--  * Video / Image / Idle: 4:3 (~55.56% display height, 1600x1200 on 4K)
--  * Pure Audio (Spotify mode): Vertical portrait (~72% display height)
-- Holds current mode across transient gaps between playlist tracks.
-- =========================================================================

local mp = require("mp")

local VIDEO_ASPECT     = 4 / 3
local VIDEO_H_FRAC     = 1200 / 2160
local VIDEO_MAX_W_FRAC = 0.85

local AUDIO_ASPECT     = 0.58
local AUDIO_H_FRAC     = 0.72
local AUDIO_MIN_W      = 450

local DEFAULT_CONF_GEO = "42%x56%"

local applied_mode = nil
local pending_timer = nil
local cli_geo_override = false

local function cancel_timer()
    if pending_timer then
        pending_timer:kill()
        pending_timer = nil
    end
end

local function desired_mode()
    local atrack = mp.get_property_native("current-tracks/audio")
    local vtrack = mp.get_property_native("current-tracks/video")
    if atrack == nil and vtrack == nil then
        for _, t in ipairs(mp.get_property_native("track-list") or {}) do
            if t.type == "audio" and atrack == nil then
                atrack = t
            elseif t.type == "video" and vtrack == nil and t.albumart ~= true then
                vtrack = t
            end
        end
    end
    if vtrack ~= nil and vtrack.albumart ~= true then
        return "video"
    end
    if atrack ~= nil then
        return "audio"
    end
    if mp.get_property_bool("idle-active", false) then
        return "video"
    end
    return applied_mode or "video"
end

local function compute_target_size(mode)
    local dw = mp.get_property_number("display-width", 0)
    local dh = mp.get_property_number("display-height", 0)
    if dw <= 0 or dh <= 0 then return nil, nil end

    local dpi = mp.get_property_number("display-hidpi-scale", 1.0)
    if not dpi or dpi <= 0 then dpi = 1.0 end

    local max_safe_h = math.max(240, dh - math.floor(96 * dpi + 0.5))
    local max_safe_w = math.max(320, dw - math.floor(24 * dpi + 0.5))

    local target_w, target_h
    if mode == "audio" then
        target_h = math.min(math.floor(dh * AUDIO_H_FRAC + 0.5), max_safe_h)
        target_w = math.floor(target_h * AUDIO_ASPECT + 0.5)
        if target_w < AUDIO_MIN_W and max_safe_w >= AUDIO_MIN_W then
            target_w = AUDIO_MIN_W
            target_h = math.min(max_safe_h, math.floor(target_w / AUDIO_ASPECT + 0.5))
        end
        if target_w > max_safe_w then
            target_w = max_safe_w
            target_h = math.min(max_safe_h, math.floor(target_w / AUDIO_ASPECT + 0.5))
        end
    else
        local cap_w = math.min(math.floor(dw * VIDEO_MAX_W_FRAC + 0.5), max_safe_w)
        target_h = math.min(math.floor(dh * VIDEO_H_FRAC + 0.5), max_safe_h)
        target_w = math.floor(target_h * VIDEO_ASPECT + 0.5)
        if target_w > cap_w then
            target_w = cap_w
            target_h = math.floor(target_w / VIDEO_ASPECT + 0.5)
        end
    end

    if mp.get_property_bool("hidpi-window-scale", false) then
        target_w = math.floor(target_w / dpi + 0.5)
        target_h = math.floor(target_h / dpi + 0.5)
    end

    target_w = math.max(320, target_w - (target_w % 2))
    target_h = math.max(240, target_h - (target_h % 2))
    return target_w, target_h
end

local function try_apply_geometry()
    if cli_geo_override then return end
    if applied_mode == nil then
        local cur_geo = mp.get_property("geometry") or ""
        if cur_geo ~= "" and cur_geo ~= DEFAULT_CONF_GEO then
            cli_geo_override = true
            return
        end
    end
    if mp.get_property_bool("fullscreen", false) or mp.get_property_bool("window-maximized", false) then
        return
    end
    local mode = desired_mode()
    local target_w, target_h = compute_target_size(mode)
    if not target_w or not target_h then return end
    mp.set_property("user-data/auto-geo-target", (mode == "audio") and string.format("%dx%d", target_w, target_h) or "")
    if applied_mode == mode then return end
    applied_mode = mode

    local cur_w = mp.get_property_number("osd-width", 0)
    local cur_h = mp.get_property_number("osd-height", 0)
    if math.abs(cur_w - target_w) <= 4 and math.abs(cur_h - target_h) <= 4 then
        return
    end
    mp.set_property("geometry", string.format("%dx%d", target_w, target_h))
end

local function schedule_apply(delay)
    cancel_timer()
    pending_timer = mp.add_timeout(delay or 0.04, function()
        pending_timer = nil
        try_apply_geometry()
    end)
end

mp.add_hook("on_preloaded", 40, function()
    cancel_timer()
    try_apply_geometry()
end)
mp.observe_property("osd-dimensions", "native", function()
    if applied_mode == nil then schedule_apply(0.03) end
end)
mp.observe_property("display-width", "number", function()
    if applied_mode == nil then schedule_apply(0.03) end
end)
mp.observe_property("current-tracks/audio", "native", function() schedule_apply(0.12) end)
mp.observe_property("current-tracks/video", "native", function() schedule_apply(0.12) end)
mp.observe_property("idle-active", "bool", function(_, idle) if idle then schedule_apply(0.15) end end)
mp.observe_property("fullscreen", "bool", function(_, is_fs)
    if not is_fs then schedule_apply(0.06) end
end)