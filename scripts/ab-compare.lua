-- =========================================================================
-- MPV Instant A/B Scaler & HDR Comparison (ab-compare.lua)
-- Toggles between active upscalers / True HDR (A) and native bypass (B)
-- Keeps @downscale and @filmgrain active for apples-to-apples comparison.
-- Key: u
-- =========================================================================

local mp = require("mp")
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local util = require("suite-util")

local toast = util.toast
local is_bypass = false
local is_internal = false
local snapshot = nil

local function is_scaler_shader(s)
    if type(s) ~= "string" or not s:match("%S") then return false end
    return not (
        s:find("FilmGrain", 1, true)
        or s:find("CRT", 1, true)
        or s:find("LCD", 1, true)
        or s:find("VHS", 1, true)
        or s:find("RetroDither", 1, true)
        or s:find("HFlip", 1, true)
    )
end

local function is_ab_vf_entry(f)
    if type(f) ~= "table" then return false end
    local lbl = f.label or ""
    return lbl == "vsr" or lbl == "vsr_fmt" or lbl == "truehdr" or lbl == "truehdr_fmt"
end

local function describe_snapshot(snap)
    local parts = {}
    local has_vsr, has_hdr = false, false
    for _, f in ipairs(snap.vf_entries) do
        if f.label == "vsr" then has_vsr = true end
        if f.label == "truehdr" then has_hdr = true end
    end
    if has_vsr then table.insert(parts, "RTX VSR") end
    for _, s in ipairs(snap.shaders) do
        if s:find("NVScaler", 1, true) then table.insert(parts, "NIS")
        elseif s:find("FSR", 1, true) then table.insert(parts, "FSR")
        elseif s:find("SGSR", 1, true) then table.insert(parts, "SGSR")
        else table.insert(parts, "GLSL") end
    end
    if has_hdr then table.insert(parts, "True HDR") end
    return (#parts > 0) and table.concat(parts, " + ") or "Processed"
end

local function clear_state()
    is_bypass = false
    snapshot = nil
    mp.set_property_native("user-data/ab-bypass-active", false)
end

local function toggle_ab()
    local vtrack = mp.get_property_native("current-tracks/video")
    if not vtrack or vtrack.albumart then
        toast("A/B COMPARE", "Not applicable for audio tracks", "yellow", 1.8)
        return
    end

    if not is_bypass then
        local cur_vf = mp.get_property_native("vf") or {}
        local cur_sh = mp.get_property_native("glsl-shaders") or {}

        local saved_vf, keep_vf = {}, {}
        for _, f in ipairs(cur_vf) do
            if is_ab_vf_entry(f) then
                table.insert(saved_vf, f)
            else
                table.insert(keep_vf, f)
            end
        end

        local saved_sh, keep_sh = {}, {}
        for _, s in ipairs(cur_sh) do
            if is_scaler_shader(s) then
                table.insert(saved_sh, s)
            elseif type(s) == "string" and s:match("%S") then
                table.insert(keep_sh, s)
            end
        end

        if #saved_vf == 0 and #saved_sh == 0 then
            toast("A/B COMPARE", "No active upscaler or True HDR to compare", "gray", 1.8)
            return
        end

        snapshot = { vf_entries = saved_vf, shaders = saved_sh }
        is_bypass = true
        mp.set_property_native("user-data/ab-bypass-active", true)

        is_internal = true
        if #saved_vf > 0 then mp.set_property_native("vf", keep_vf) end
        if #saved_sh > 0 then mp.set_property_native("glsl-shaders", keep_sh) end
        is_internal = false

        toast("A/B COMPARE", "B: BYPASS (Native Lanczos)", "yellow", 1.8)
    else
        if not snapshot then
            clear_state()
            return
        end

        is_internal = true
        if #snapshot.vf_entries > 0 then
            local cur_vf = mp.get_property_native("vf") or {}
            local new_vf = {}
            for _, f in ipairs(cur_vf) do
                if not is_ab_vf_entry(f) then
                    table.insert(new_vf, f)
                end
            end
            for _, f in ipairs(snapshot.vf_entries) do
                table.insert(new_vf, f)
            end
            mp.set_property_native("vf", new_vf)
        end
        if #snapshot.shaders > 0 then
            local cur_sh = mp.get_property_native("glsl-shaders") or {}
            for _, s in ipairs(snapshot.shaders) do
                table.insert(cur_sh, s)
            end
            mp.set_property_native("glsl-shaders", cur_sh)
        end
        is_internal = false

        local desc = describe_snapshot(snapshot)
        clear_state()
        toast("A/B COMPARE", "A: RESTORED (" .. desc .. ")", "green", 1.8)
    end
end

mp.register_event("file-loaded", clear_state)

-- Clear snapshot if user manually changes scalers while in B bypass mode
mp.observe_property("glsl-shaders", "native", function(_, list)
    if is_internal or not is_bypass then return end
    for _, s in ipairs(list or {}) do
        if is_scaler_shader(s) then
            clear_state()
            return
        end
    end
end)

mp.observe_property("vf", "native", function(_, list)
    if is_internal or not is_bypass then return end
    for _, f in ipairs(list or {}) do
        if is_ab_vf_entry(f) then
            clear_state()
            return
        end
    end
end)

mp.register_script_message("ab-toggle", toggle_ab)