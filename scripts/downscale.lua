-- =========================================================================
-- MPV Step-Down Resolution Scaler (downscale.lua)
-- Hardware zero-copy D3D11VPP downscaling with percentage-based presets
-- Atomic vf pipeline update (single filtergraph reinit per step)
-- Keeps downscale locked so VSR (F1), NIS (F2), FSR (F3) & SGSR (F4)
-- can upscale from lower resolutions cleanly.
-- =========================================================================

local mp = require("mp")

package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local util = require("suite-util")

local ds_label = "@downscale"
local fmt_label = "@downscale_fmt"
local toast = util.toast

-- Standard target height tiers (short-side aware for vertical videos)
local TIERS = { 1440, 1080, 720, 480, 360 }

local current_step_idx = 0   -- 0 = OFF (Native), 1..N = active step index
local last_source_key = nil
local is_internal_vf = false

local function even_round(n)
    return math.max(2, math.floor(n / 2 + 0.5) * 2)
end

local function clear_user_data()
    mp.set_property_native("user-data/downscale-factor", 1.0)
    mp.set_property_native("user-data/downscale-w", 0)
    mp.set_property_native("user-data/downscale-h", 0)
    mp.set_property_native("user-data/downscale-pct", 100)
end

local function set_user_data(factor, w, h, pct)
    mp.set_property_native("user-data/downscale-factor", factor)
    mp.set_property_native("user-data/downscale-w", w)
    mp.set_property_native("user-data/downscale-h", h)
    mp.set_property_native("user-data/downscale-pct", pct)
end

local function get_source_dims()
    local src_w = mp.get_property_native("video-params/w") or mp.get_property_native("width")
    local src_h = mp.get_property_native("video-params/h") or mp.get_property_native("height")
    return src_w, src_h
end

local function is_downscale_active()
    return util.vf_has(ds_label)
end

local function remove_downscale_filter()
    util.vf_remove(ds_label, fmt_label)
end

local function build_steps(src_w, src_h)
    local steps = {}
    if not src_w or not src_h or src_w <= 0 or src_h <= 0 then
        return steps
    end

    local short_side = math.min(src_w, src_h)
    local is_landscape = (src_w >= src_h)

    for _, tier in ipairs(TIERS) do
        local ratio = tier / short_side
        -- Only include steps noticeably smaller than source (<= 89%)
        if ratio <= 0.89 then
            local factor = math.floor(ratio * 10000 + 0.5) / 10000
            local tw, th
            if is_landscape then
                th = even_round(tier)
                tw = even_round(src_w * factor)
            else
                tw = even_round(tier)
                th = even_round(src_h * factor)
            end
            local pct = math.floor(factor * 100 + 0.5)
            table.insert(steps, {
                w = tw,
                h = th,
                factor = factor,
                pct = pct,
                tier = tier,
            })
        end
    end

    return steps
end

local function apply_downscale_step(step, src_w, src_h)
    local cur_vf = mp.get_property_native("vf") or {}
    local was_vsr = false

    local front_filters = {}
    local mid_filters = {}
    local tail_filters = {}

    for _, f in ipairs(cur_vf) do
        if type(f) == "table" then
            local lbl = f.label or ""
            if lbl == "downscale" or lbl == "downscale_fmt" then
                -- Replaced below
            elseif lbl == "vsr" or lbl == "vsr_fmt" then
                was_vsr = true
            elseif lbl == "filmgrain" then
                table.insert(front_filters, f)
            elseif lbl == "truehdr_fmt" or lbl == "truehdr" then
                table.insert(tail_filters, f)
            else
                table.insert(mid_filters, f)
            end
        end
    end

    local new_vf = {}
    for _, f in ipairs(front_filters) do table.insert(new_vf, f) end

    if step then
        local pixfmt = mp.get_property_native("video-params/hw-pixelformat")
                    or mp.get_property_native("video-params/pixelformat")
        if util.is_rtx_pixfmt(pixfmt, true) then
            table.insert(new_vf, {
                name = "d3d11vpp",
                label = "downscale",
                params = {
                    ["scaling-mode"] = "standard",
                    ["scale"] = string.format("%.4f", step.factor),
                },
            })
        else
            table.insert(new_vf, {
                name = "lavfi",
                label = "downscale",
                params = {
                    ["graph"] = string.format("scale=%d:%d:flags=lanczos", step.w, step.h),
                },
            })
        end
    end

    for _, f in ipairs(mid_filters) do table.insert(new_vf, f) end
    for _, f in ipairs(tail_filters) do table.insert(new_vf, f) end

    -- Single atomic filtergraph commit (instead of 6-8 separate remove/prepend/append calls)
    is_internal_vf = true
    mp.set_property_native("vf", new_vf)
    if step then
        set_user_data(step.factor, step.w, step.h, step.pct)
    else
        clear_user_data()
    end
    is_internal_vf = false

    if was_vsr then
        mp.commandv("script-message", "autovsr-update")
    end

    if step then
        toast("DOWNSCALE", string.format("%dx%d (%d%% of %dx%d)", step.w, step.h, step.pct, src_w, src_h), "cyan", 2.2)
    else
        toast("DOWNSCALE", string.format("OFF (Native: %dx%d)", src_w or 0, src_h or 0), "yellow", 2.0)
    end
end

local function disable_downscale(silent)
    if not is_downscale_active() and current_step_idx == 0 then
        clear_user_data()
        return
    end

    local src_w, src_h = get_source_dims()
    current_step_idx = 0

    if silent then
        is_internal_vf = true
        remove_downscale_filter()
        clear_user_data()
        is_internal_vf = false
    else
        apply_downscale_step(nil, src_w or 0, src_h or 0)
    end
end

local function cycle_downscale()
    local vtrack = mp.get_property_native("current-tracks/video")
    if not vtrack or vtrack.albumart then
        toast("DOWNSCALE", "Not applicable for audio tracks", "yellow", 2.0)
        return
    end
    if vtrack.image then
        toast("DOWNSCALE", "Available for moving video only", "yellow", 2.0)
        return
    end

    local src_w, src_h = get_source_dims()
    if not src_w or not src_h or src_w <= 0 or src_h <= 0 then
        toast("DOWNSCALE", "No video stream loaded", "red", 2.0)
        return
    end

    local src_key = string.format("%dx%d", src_w, src_h)
    if src_key ~= last_source_key then
        last_source_key = src_key
        current_step_idx = 0
    end

    local steps = build_steps(src_w, src_h)
    if #steps == 0 then
        toast("DOWNSCALE", string.format("Source too small (%dx%d)", src_w, src_h), "gray", 2.0)
        return
    end

    -- Cycle: OFF (0) -> step 1 -> step 2 -> ... -> step N -> OFF (0)
    current_step_idx = current_step_idx + 1
    if current_step_idx > #steps then
        current_step_idx = 0
        apply_downscale_step(nil, src_w, src_h)
    else
        apply_downscale_step(steps[current_step_idx], src_w, src_h)
    end
end

mp.register_event("file-loaded", function()
    last_source_key = nil
    current_step_idx = 0
    is_internal_vf = true
    remove_downscale_filter()
    clear_user_data()
    is_internal_vf = false
end)

-- Keep state in sync if @downscale is removed externally (Master Reset, etc.)
mp.observe_property("vf", "native", function()
    if is_internal_vf then return end
    if (current_step_idx ~= 0 or mp.get_property_number("user-data/downscale-factor", 1.0) < 0.999)
        and not is_downscale_active() then
        current_step_idx = 0
        clear_user_data()
    end
end)

mp.register_script_message("cycle-downscale", cycle_downscale)
mp.register_script_message("downscale-reset", function() disable_downscale(false) end)
mp.register_script_message("downscale-disable", function() disable_downscale(true) end)