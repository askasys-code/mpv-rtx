-- =========================================================================
-- NVIDIA RTX Video True HDR Controller for MPV
-- Prevents double tone-mapping on native HDR and handles SDR-to-HDR cleanly
-- Uses a clean vid reopen when changing vd-lavc-film-grain so d3d11va (HW)
-- initializes from a clean keyframe without falling back to SW (libdav1d).
-- =========================================================================

-- Shared modules: <config>/script-modules/ (resolved from this script's folder, works in portable_config)
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local util = require("suite-util")

local hdr_label = "@truehdr"
local fmt_label = "@truehdr_fmt"
local force_sw_av1_for_hdr = false -- Set true only if NVDEC FGS looks too strong on your driver

local hdr_enabled = false
local is_internal_vf = false
local is_swapping_vid = false
local pending_saved_vid = nil
local swap_timer = nil
local finish_timer = nil
local reapply_timer = nil
local saved_film_grain_mode = nil
local switched_fgs_to_cpu = false
local saved_hwdec_mode = nil
local switched_hwdec_sw = false

local toast = util.toast

local function set_hdr_desired(state)
    hdr_enabled = (state == true)
    mp.set_property_native("user-data/truehdr-desired", hdr_enabled)
end

local function cancel_reapply_timer()
    if reapply_timer then
        reapply_timer:kill()
        reapply_timer = nil
    end
end

local function cancel_swap_timers()
    if swap_timer then
        swap_timer:kill()
        swap_timer = nil
    end
    if finish_timer then
        finish_timer:kill()
        finish_timer = nil
    end
end

-- Sync FilmGrain GLSL shader HDR/PQ tuning without wiping other grain params
local function sync_grain_hdr_flag(hdr_on)
    util.set_shader_opts("FilmGrain", { HdrMode = hdr_on and "1" or "0" }, true)
end

-- Detect whether the active stream is AV1 with native Film Grain Synthesis enabled
local function has_active_av1_fgs()
    local vc = tostring(mp.get_property("video-codec") or mp.get_property("video-format") or ""):lower()
    if not vc:find("av1", 1, true) then return false end
    return not util.fgs_stripped()
end

-- Inspect video filter pipeline to determine if True HDR is currently active
local function is_hdr_active()
    return util.vf_has(hdr_label)
end

-- Check whether @truehdr is present and strictly last in the vf list
local function is_hdr_last(vf_list)
    if type(vf_list) ~= "table" or #vf_list == 0 then return false end
    local last = vf_list[#vf_list]
    return type(last) == "table" and last.label == "truehdr"
end

-- Check if pixel format is directly accepted by D3D11VPP True HDR (includes zero-copy d3d11)
local function is_format_supported(pixfmt)
    return util.is_rtx_pixfmt(pixfmt, true)
end

-- Atomically build and commit vf keeping @filmgrain first and @truehdr strictly last
local function commit_truehdr_chain(include_hdr)
    local cur_vf = mp.get_property_native("vf") or {}
    local front = {}
    local middle = {}

    for _, f in ipairs(cur_vf) do
        if type(f) == "table" then
            local lbl = f.label or ""
            if lbl == "truehdr" or lbl == "truehdr_fmt" then
                -- Rebuilt below if include_hdr is true
            elseif lbl == "filmgrain" then
                table.insert(front, f)
            else
                table.insert(middle, f)
            end
        end
    end

    local out = {}
    for _, f in ipairs(front) do table.insert(out, f) end
    for _, f in ipairs(middle) do table.insert(out, f) end

    if include_hdr then
        local pixfmt = mp.get_property_native("video-params/hw-pixelformat")
                    or mp.get_property_native("video-params/pixelformat")
        if not is_format_supported(pixfmt) then
            table.insert(out, {
                name = "format",
                label = "truehdr_fmt",
                params = { fmt = "nv12" },
            })
        end
        table.insert(out, {
            name = "d3d11vpp",
            label = "truehdr",
            params = { ["nvidia-true-hdr"] = "yes" },
        })
    end

    is_internal_vf = true
    mp.set_property_native("vf", out)
    is_internal_vf = false
end

-- Cleanly detach the video decoder (vid=no), apply decoder/filter settings,
-- seek the demuxer to a clean keyframe, then reopen vid. This mirrors cold
-- CLI startup so d3d11va (HW) never falls back to software (libdav1d).
local function reopen_video_with_config(target_fg, target_hw, want_hdr)
    cancel_reapply_timer()
    cancel_swap_timers()

    if not pending_saved_vid then
        local cur_vid = mp.get_property("vid")
        if cur_vid and cur_vid ~= "no" then
            pending_saved_vid = cur_vid
        else
            pending_saved_vid = "1"
        end
    end

    local pos = mp.get_property_number("time-pos", nil)
    local can_seek = mp.get_property_bool("seekable", false) and pos ~= nil and pos >= 0

    is_swapping_vid = true
    mp.set_property("vid", "no")

    swap_timer = mp.add_timeout(0.06, function()
        swap_timer = nil
        if target_fg then
            mp.set_property("vd-lavc-film-grain", target_fg)
        end
        if target_hw then
            mp.set_property("hwdec", target_hw)
        end
        commit_truehdr_chain(want_hdr)
        sync_grain_hdr_flag(want_hdr)

        if can_seek then
            mp.commandv("seek", pos, "absolute", "exact")
        end

        local restore_vid = pending_saved_vid or "1"
        pending_saved_vid = nil
        mp.set_property("vid", restore_vid)

        finish_timer = mp.add_timeout(0.08, function()
            finish_timer = nil
            is_swapping_vid = false
        end)
    end)
end

-- Restore decoder properties when leaving True HDR
local function reset_fgs_flags()
    local fg_to_restore = switched_fgs_to_cpu and (saved_film_grain_mode or "auto") or nil
    local hw_to_restore = switched_hwdec_sw and (saved_hwdec_mode or "d3d11va") or nil
    saved_film_grain_mode = nil
    switched_fgs_to_cpu = false
    saved_hwdec_mode = nil
    switched_hwdec_sw = false
    return fg_to_restore, hw_to_restore
end

-- Safely remove existing True HDR filter instance and restore state
local function remove_hdr_filter(do_reopen)
    cancel_reapply_timer()
    set_hdr_desired(false)
    local fg_restore, hw_restore = reset_fgs_flags()

    if do_reopen and (fg_restore or hw_restore) then
        reopen_video_with_config(fg_restore, hw_restore, false)
        return
    end

    cancel_swap_timers()
    is_swapping_vid = false
    if pending_saved_vid then
        local restore_vid = pending_saved_vid
        pending_saved_vid = nil
        mp.set_property("vid", restore_vid)
    end
    if fg_restore then mp.set_property("vd-lavc-film-grain", fg_restore) end
    if hw_restore then mp.set_property("hwdec", hw_restore) end

    is_internal_vf = true
    util.vf_remove(hdr_label, fmt_label)
    is_internal_vf = false
    sync_grain_hdr_flag(false)
end

-- Simple vf tail reorder (used when another script alters vf without changing decoder options)
local function schedule_truehdr_reorder(delay_sec)
    if not hdr_enabled or is_swapping_vid then return end
    cancel_reapply_timer()
    reapply_timer = mp.add_timeout(delay_sec or 0.06, function()
        reapply_timer = nil
        if hdr_enabled and not is_swapping_vid then
            commit_truehdr_chain(true)
            sync_grain_hdr_flag(true)
        end
    end)
end

-- Inspect video metadata to determine if content is already native HDR
local function is_native_hdr()
    local gamma = tostring(mp.get_property("video-params/gamma") or ""):lower()
    local colormatrix = tostring(mp.get_property("video-params/colormatrix") or ""):lower()
    local primaries = tostring(mp.get_property("video-params/primaries") or ""):lower()
    local sig_peak = mp.get_property_number("video-params/sig-peak", 1.0)

    -- Detect PQ (HDR10 / Dolby Vision), HLG, or Wide Color Gamut with high luminance
    if gamma:find("pq") or gamma:find("smpte2084") or gamma:find("hlg") or gamma:find("arib") then
        return true
    end

    if colormatrix:find("2020") or primaries:find("2020") or primaries:find("dci-p3") then
        if sig_peak > 1.05 or gamma:find("pq") or gamma:find("hlg") then
            return true
        end
    end

    if sig_peak > 1.05 then
        return true
    end

    return false
end

-- Main toggle and hardware filter dispatcher
local function toggle_hdr()
    -- Guard: Prevent running on pure audio tracks or album art
    local vtrack = mp.get_property_native("current-tracks/video")
    if (not vtrack and not pending_saved_vid) or (vtrack and vtrack.albumart) then
        toast("NVIDIA TRUE HDR", "Not applicable for audio tracks", "yellow", 2)
        return
    end

    local video_w = mp.get_property_native("width")
    if (not video_w or video_w <= 0) and not pending_saved_vid then
        toast("NVIDIA TRUE HDR", "No media stream loaded", "red", 2)
        return
    end

    -- 1. If True HDR is currently active or desired, turn it OFF
    if hdr_enabled or is_hdr_active() then
        remove_hdr_filter(true)
        toast("NVIDIA TRUE HDR", "OFF (Native SDR)", "yellow", 2)
        return
    end

    -- 2. Abort if the media already contains native HDR mastering
    if is_native_hdr() then
        toast("NVIDIA TRUE HDR", "Skipped (Already Native HDR)", "cyan", 2.5)
        return
    end

    set_hdr_desired(true)

    -- 3. Keep native AV1 FGS ON by applying it in SDR BT.709 BEFORE True HDR
    local fgs_note = ""
    local target_fg = nil
    local target_hw = nil
    local cur_hw_opt = mp.get_property("hwdec") or "d3d11va"

    if has_active_av1_fgs() then
        local cur_fg = mp.get_property("vd-lavc-film-grain") or "auto"
        if cur_fg ~= "cpu" then
            saved_film_grain_mode = cur_fg
            switched_fgs_to_cpu = true
            target_fg = "cpu"
        end
        if force_sw_av1_for_hdr then
            if cur_hw_opt ~= "no" then
                saved_hwdec_mode = cur_hw_opt
                switched_hwdec_sw = true
                target_hw = "no"
            end
            fgs_note = " | AV1 FGS: SW pre-HDR"
        else
            fgs_note = " | AV1 FGS: pre-HDR"
        end
    end

    -- 4. Clean vid reopen if decoder options changed, otherwise instant vf append
    if target_fg or target_hw then
        reopen_video_with_config(target_fg, target_hw, true)
    else
        commit_truehdr_chain(true)
        sync_grain_hdr_flag(true)
    end

    local target_type = (vtrack and vtrack.image) and "Image" or "Video"
    toast("NVIDIA TRUE HDR", string.format("Active (%s SDR -> HDR%s)", target_type, fgs_note), "green", 2.6)
end

-- Keep @truehdr last if another script alters vf; respect external removal (Master Reset)
-- while ignoring temporary bypass swaps performed by ab-compare.lua ('u') and vid swaps.
mp.observe_property("vf", "native", function(_, vf_list)
    if is_internal_vf or is_swapping_vid or not hdr_enabled then return end
    if mp.get_property_native("user-data/ab-bypass-active") == true then return end
    local found = false
    if type(vf_list) == "table" then
        for _, f in ipairs(vf_list) do
            if type(f) == "table" and f.label == "truehdr" then
                found = true
                break
            end
        end
    end
    if not found then
        cancel_reapply_timer()
        set_hdr_desired(false)
        sync_grain_hdr_flag(false)
        local fg_restore, hw_restore = reset_fgs_flags()
        if fg_restore then mp.set_property("vd-lavc-film-grain", fg_restore) end
        if hw_restore then mp.set_property("hwdec", hw_restore) end
    elseif not is_hdr_last(vf_list) then
        schedule_truehdr_reorder(0.06)
    end
end)

mp.observe_property("user-data/ab-bypass-active", "bool", function(_, bypassing)
    if bypassing or not hdr_enabled or is_swapping_vid then return end
    local vf_list = mp.get_property_native("vf") or {}
    if not is_hdr_active() then
        cancel_reapply_timer()
        set_hdr_desired(false)
        sync_grain_hdr_flag(false)
        reset_fgs_flags()
    elseif not is_hdr_last(vf_list) then
        sync_grain_hdr_flag(true)
        schedule_truehdr_reorder(0.06)
    else
        sync_grain_hdr_flag(true)
    end
end)

-- Automatically clean filter when loading a new file
mp.register_event("file-loaded", function()
    remove_hdr_filter(false)
end)

-- Script Message API Handlers
mp.register_script_message("autohdr-toggle", toggle_hdr)
mp.register_script_message("autohdr-enable", function()
    if not hdr_enabled and not is_hdr_active() and not is_native_hdr() then
        toggle_hdr()
    end
end)
mp.register_script_message("autohdr-swap-fgs", function(fg_mode)
    if hdr_enabled and (fg_mode == "cpu" or fg_mode == "gpu" or fg_mode == "auto") then
        reopen_video_with_config(fg_mode, nil, true)
    end
end)
mp.register_script_message("autohdr-reapply", function()
    if hdr_enabled then
        schedule_truehdr_reorder(0.06)
    end
end)
mp.register_script_message("autohdr-disable", function()
    remove_hdr_filter(true)
end)