-- =========================================================================
-- MPV Compact Video Diagnostics Suite (Container, Stream & Color Science)
-- Real-time Reactive HUD: Dynamic Upscaled Resolution & AV1 Film Grain
-- =========================================================================

local mp = require("mp")
local utils = require("mp.utils")
-- Shared modules: <config>/script-modules/ (resolved from this script's folder, works in portable_config)
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util = require("suite-util")

local hud -- monitor controller (created below)

-- Visual Configuration & Styling (Matches sound-monitor & nvidia-monitor palette)
local cfg = theme.derive({
    poll_interval   = 0.5,         -- Refresh interval while visible (seconds)
})

local overlay = mp.create_osd_overlay("ass-events")

-- Format seconds into clean HH:MM:SS
local format_time = util.format_time.hms

-- Truncate long strings with ellipsis for compact display
local truncate_string = util.truncate_string

-- Clean container / demuxer format representation
local function format_clean_container(raw_fmt)
    if not raw_fmt or raw_fmt == "" then return "N/A" end
    local f = raw_fmt:lower()
    if f:find("jpegxl") or f:find("jxl") then return "JPEG XL" end
    if f:find("image2") or f:find("png") then return "PNG" end
    if f:find("jpeg") or f:find("mjpeg") then return "JPG" end
    if f:find("webp") then return "WEBP" end
    if f:find("avif") then return "AVIF" end
    if f:find("mp4") or f:find("mov") or f:find("m4a") then return "MP4" end
    if f:find("matroska") or f:find("mkv") then return "MKV" end
    if f:find("webm") then return "WEBM" end
    if f:find("flac") then return "FLAC" end
    if f:find("ogg") then return "OGG" end
    if f:find("avi") then return "AVI" end

    local first = raw_fmt:match("^([^,]+)")
    return first and first:upper() or raw_fmt:upper()
end

-- Clean long and redundant video codec descriptions
local function format_clean_codec(c)
    if not c or c == "" or c == "NONE" then return "NONE" end
    local lower = c:lower()
    if lower:find("h264") or lower:find("avc") then return "H.264 / AVC"
    elseif lower:find("hevc") or lower:find("h265") then return "H.265 / HEVC"
    elseif lower:find("av1") then return "AV1"
    elseif lower:find("vp9") then return "VP9"
    elseif lower:find("vp8") then return "VP8"
    elseif lower:find("jpegxl") or lower:find("jxl") then return "JPEG XL"
    elseif lower:find("mjpeg") or lower:find("jpeg") then return "JPEG"
    elseif lower:find("png") then return "PNG"
    elseif lower:find("webp") then return "WEBP"
    elseif lower:find("avif") then return "AVIF"
    elseif lower:find("mpeg2") then return "MPEG-2"
    elseif lower:find("mpeg4") then return "MPEG-4"
    elseif lower:find("vc1") then return "VC-1"
    end

    local first = c:match("^([^/]+)")
    return first and first:match("^%s*(.-)%s*$"):upper() or c:upper()
end

-- Clean and standardize gamma transfer curves
local function format_clean_gamma(g)
    if not g or g == "" then return "Unknown" end
    local lower = g:lower()
    if lower:find("bt.1886") or lower:find("1886") then return "BT.1886" end
    if lower == "pq" or lower:find("smpte2084") then return "HDR10 (PQ)" end
    if lower == "hlg" or lower:find("arib") then return "HLG" end
    if lower:find("709") then return "Rec.709" end
    if lower:find("srgb") then return "sRGB" end
    if lower:find("gamma28") or lower:find("2.8") then return "Gamma 2.8" end
    if lower:find("gamma22") or lower:find("2.2") then return "Gamma 2.2" end
    return g:upper()
end

-- Format bitrates into clean Mbps / kbps
local format_bitrate = util.format_bitrate

-- Resolve dynamic effective resolution (Detects active Downscale, RTX VSR & GLSL upscalers in real-time)
local function get_resolution_info()
    local src_w = mp.get_property_number("video-params/w", 0)
    local src_h = mp.get_property_number("video-params/h", 0)
    if src_w <= 0 or src_h <= 0 then
        src_w = mp.get_property_number("width", 0)
        src_h = mp.get_property_number("height", 0)
    end
    if src_w <= 0 or src_h <= 0 then return "N/A", cfg.color_white end

    local has_ds = util.vf_has("@downscale")
    local ds_w = mp.get_property_number("user-data/downscale-w", 0)
    local ds_h = mp.get_property_number("user-data/downscale-h", 0)
    local ds_pct = mp.get_property_number("user-data/downscale-pct", 100)
    local eff_w = (has_ds and ds_w > 0) and ds_w or src_w
    local eff_h = (has_ds and ds_h > 0) and ds_h or src_h

    local out_w = eff_w
    local out_h = eff_h

    -- Check hardware RTX VSR / d3d11vpp video filters
    local has_vsr = util.has_vsr()

    local vop = mp.get_property_native("video-out-params")
    local vop_w = (vop and vop.w) and vop.w or eff_w
    local vop_h = (vop and vop.h) and vop.h or eff_h

    -- Check neural & spatial GLSL upscalers (NIS, FSR, SGSR)
    -- FilmGrain.glsl is NOT a scaler: scaler_shaders() ignores it
    local has_shaders = #util.scaler_shaders() > 0

    if has_vsr and vop_h > eff_h then
        out_w = vop_w
        out_h = vop_h
    elseif has_shaders then
        local dims = mp.get_property_native("osd-dimensions")
        if dims and dims.w and dims.w > 0 and eff_w > 0 then
            local vid_w = dims.w - (dims.ml or 0) - (dims.mr or 0)
            local scale_factor = vid_w / eff_w
            if scale_factor > 1.05 then
                out_w = math.floor(eff_w * scale_factor + 0.5)
                out_h = math.floor(eff_h * scale_factor + 0.5)
            end
        end
    end

    -- Normalize common 4K / 1440p / 1080p targets
    if out_h > (eff_h + 10) then
        if math.abs(out_h - 2160) <= 25 then
            out_h = 2160
            out_w = math.floor(2160 * (eff_w / eff_h) + 0.5)
        elseif math.abs(out_h - 1440) <= 20 then
            out_h = 1440
            out_w = math.floor(1440 * (eff_w / eff_h) + 0.5)
        elseif math.abs(out_h - 1080) <= 15 then
            out_h = 1080
            out_w = math.floor(1080 * (eff_w / eff_h) + 0.5)
        end
        if has_ds and ds_w > 0 and ds_h > 0 then
            return string.format("%dx%d -> %dx%d (DS %d%%)", eff_w, eff_h, out_w, out_h, ds_pct), cfg.color_green
        end
        return string.format("%dx%d -> %dx%d", src_w, src_h, out_w, out_h), cfg.color_green
    elseif has_ds and ds_w > 0 and ds_h > 0 then
        return string.format("%dx%d -> %dx%d (%d%%)", src_w, src_h, ds_w, ds_h, ds_pct), cfg.color_yellow
    else
        return string.format("%dx%d", src_w, src_h), cfg.color_white
    end
end

-- Collect strictly video & file parameters (No audio redundancy)
local function get_diagnostics_data()
    -- ======================== 1. FILE & CONTAINER ========================
    local filename = mp.get_property("filename") or mp.get_property("media-title") or "Unknown Media"
    local raw_format = mp.get_property("file-format") or ""
    local file_format = format_clean_container(raw_format)

    local file_size_num = mp.get_property_number("file-size", 0)
    local file_size_str = (file_size_num > 0) and string.format("%.1f MB", file_size_num / (1024 * 1024)) or "N/A"

    local pos = mp.get_property_number("time-pos", 0)
    local dur = mp.get_property_number("duration", 0)
    local playback_str = string.format("%s / %s", format_time(pos), format_time(dur))

    -- Chapters metadata
    local chap = mp.get_property_number("chapter", -1)
    local total_chaps = mp.get_property_number("chapters", 0)
    local chap_str = "None"
    if total_chaps > 0 then
        local chap_title = mp.get_property("chapter-metadata/by-key/title")
        if chap_title and chap_title ~= "" then
            chap_str = string.format("%02d/%02d (%s)", chap + 1, total_chaps, truncate_string(chap_title, 14))
        else
            chap_str = string.format("%02d / %02d", chap + 1, total_chaps)
        end
    end

    local cache_secs = mp.get_property_number("demuxer-cache-duration", 0)
    local cache_state = mp.get_property_native("demuxer-cache-state") or {}
    local cache_bytes = type(cache_state) == "table" and (cache_state["total-bytes"] or 0) or 0
    local cache_str = "0.0s (0 MB)"
    if cache_secs > 0 or cache_bytes > 0 then
        cache_str = string.format("%.1fs (%.0f MB)", cache_secs, cache_bytes / (1024 * 1024))
    end

    -- ======================== 2. VIDEO STREAM ========================
    local raw_vc = mp.get_property("video-codec") or mp.get_property("video-format") or "NONE"
    local clean_codec = format_clean_codec(raw_vc)

    local hwdec = mp.get_property("hwdec-current") or "no"
    local hw_tag, hw_col
    if hwdec ~= "" and hwdec ~= "no" then
        hw_tag = string.format("%s (HW)", hwdec)
        hw_col = cfg.color_green
    else
        hw_tag = "Software (SW)"
        hw_col = cfg.color_gray
    end

    local v_bitrate = mp.get_property_number("video-bitrate", 0)
    local v_bitrate_str = format_bitrate(v_bitrate)

    local res_str, res_col = get_resolution_info()

    -- Aspect Ratio (SAR / DAR)
    local w = mp.get_property_number("video-params/w", 0)
    local h = mp.get_property_number("video-params/h", 0)
    if w <= 0 or h <= 0 then
        w = mp.get_property_number("width", 0)
        h = mp.get_property_number("height", 0)
    end
    local ar_str = "N/A"
    if w > 0 and h > 0 then
        local ar = w / h
        if math.abs(ar - 16/9) < 0.02 then ar_str = "16:9 (1.78:1)"
        elseif math.abs(ar - 4/3) < 0.02 then ar_str = "4:3 (1.33:1)"
        elseif math.abs(ar - 2.35) < 0.03 then ar_str = "21:9 (2.35:1)"
        elseif math.abs(ar - 2.39) < 0.03 or math.abs(ar - 2.40) < 0.03 then ar_str = "2.39:1 (Scope)"
        elseif math.abs(ar - 1.85) < 0.02 then ar_str = "1.85:1 (Flat)"
        else ar_str = string.format("%.2f:1", ar) end
    end

    -- Color bit depth and pixel format
    local pixfmt = mp.get_property("video-params/pixelformat") or ""
    local hw_pix = mp.get_property("video-params/hw-pixelformat") or ""
    local depth_tag = "8-bit"
    if pixfmt:find("10") or hw_pix:find("10") or pixfmt:find("p010") then
        depth_tag = "10-bit"
    elseif pixfmt:find("12") then
        depth_tag = "12-bit"
    end
    local depth_str = (pixfmt ~= "") and string.format("%s (%s)", depth_tag, pixfmt) or "N/A"

    -- Color Primaries / Gamut
    local prim = mp.get_property("video-params/primaries") or ""
    local matrix = mp.get_property("video-params/colormatrix") or ""
    local gamut_str = "BT.709"
    if prim:find("2020") or matrix:find("2020") then
        gamut_str = "BT.2020 (WCG)"
    elseif prim:find("dci-p3") or prim:find("p3") then
        gamut_str = "DCI-P3"
    elseif prim:find("601") or matrix:find("601") then
        gamut_str = "BT.601"
    elseif prim ~= "" then
        gamut_str = prim:upper()
    end

    local gamma = mp.get_property("video-params/gamma") or "sdr"
    local clean_gamma = format_clean_gamma(gamma)

    -- Dynamic RTX True HDR Detection (Color space & transfer curve progression)
    local has_truehdr = util.has_truehdr()

    local gamut_col = cfg.color_yellow
    local gamma_col = cfg.color_yellow

    if has_truehdr and not (prim:find("2020") or gamma == "pq" or gamma == "hlg") then
        gamut_str = string.format("%s -> BT.2020 (WCG)", gamut_str)
        gamut_col = cfg.color_green
        clean_gamma = string.format("%s -> HDR10 (PQ)", clean_gamma)
        gamma_col = cfg.color_green
    end

    -- Film Grain row: native AV1 FGS, GLSL grain, both, or N/A when nothing is active
    local grain_parts = {}
    local grain_col = cfg.color_gray

    local fgs_tier = mp.get_property_native("user-data/av1-fgs-tier")
    local has_native = type(fgs_tier) == "string" and fgs_tier ~= "" and fgs_tier ~= "None"
    if util.fgs_stripped() then
        table.insert(grain_parts, "Stripped / OFF")
        grain_col = cfg.color_yellow
    elseif has_native then
        table.insert(grain_parts, (fgs_tier == "Present") and "AV1 FGS" or string.format("AV1 FGS (%s)", fgs_tier))
        grain_col = cfg.color_green
    end

    -- GLSL grain: the tag is only trusted while FilmGrain.glsl is really loaded
    local glsl_tag = mp.get_property_native("user-data/film-grain-tag")
    local glsl_active = false
    for _, sh in ipairs(mp.get_property_native("glsl-shaders") or {}) do
        if type(sh) == "string" and sh:find("FilmGrain", 1, true) then glsl_active = true break end
    end
    if glsl_active and type(glsl_tag) == "string" and glsl_tag:find("^GRAIN: ") then
        table.insert(grain_parts, "GLSL " .. glsl_tag:gsub("^GRAIN: ", ""))
        grain_col = cfg.color_green
    end

    local grain_str = (#grain_parts > 0) and table.concat(grain_parts, " + ") or "N/A"

    return {
        filename = filename,
        file_items = {
            { "Container", file_format, cfg.color_cyan },
            { "File Size", file_size_str, cfg.color_white },
            { "Timeline", playback_str, cfg.color_white },
            { "Chapters", chap_str, cfg.color_white },
            { "Cache Ahead", cache_str, cfg.color_cyan }
        },
        video_items = {
            { "Video Codec", clean_codec, cfg.color_cyan },
            { "Hardware Dec", hw_tag, hw_col },
            { "Film Grain", grain_str, grain_col },
            { "Video Bitrate", v_bitrate_str, cfg.color_yellow },
            { "Resolution", res_str, res_col },
            { "Aspect Ratio", ar_str, cfg.color_white },
            { "Pixel Depth", depth_str, cfg.color_cyan },
            { "Color Gamut", gamut_str, gamut_col },
            { "Gamma Curve", clean_gamma, gamma_col }
        }
    }
end

-- Render ASS Video Diagnostics Box
local function draw_hud()
    if not hud.enabled then
        overlay:remove()
        return
    end

    local d, scale = glass.begin_frame(overlay, cfg, { anchor = "top-left", width = 368 })
    if not d then return end

    local data = get_diagnostics_data()

    local sections = {
        { title = "FILE",  items = data.file_items },
        { title = "VIDEO", items = data.video_items }
    }

    glass.draw(overlay, cfg, {
        d = d, scale = scale,
        title = "VIDEO MONITOR",
        subtitle = util.truncate_string(data.filename, 34),
        sections = sections,
        width = 368,
        anchor = "top-left",
    })
end

-- Enable/disable state, user-data flags, refresh timer and coalesced redraws
hud = util.monitor({
    overlay   = overlay,
    draw      = draw_hud,
    interval  = cfg.poll_interval,
    user_data = { "user-data/video-monitor-active", "user-data/media-monitor-active" }, -- 2nd: backwards compatibility
})
local set_enabled = hud.set
local toggle_stats = hud.toggle

-- Master toggle to open/close both overlays synchronously without desync
local function toggle_both()
    local video_active = mp.get_property_native("user-data/video-monitor-active") or false
    local gpu_active = mp.get_property_native("user-data/gpu-monitor-active") or false

    local target_state = not (video_active or gpu_active)
    set_enabled(target_state)
    mp.commandv("script-message", "set-gpu-monitor", target_state and "yes" or "no")
end

-- Keybindings and script messages
mp.add_forced_key_binding("i", "toggle-video-monitor-forced", toggle_stats)
mp.add_forced_key_binding("I", "toggle-video-monitor-I-forced", toggle_stats)
mp.add_forced_key_binding("TAB", "toggle-both-monitors-forced", toggle_both)

mp.register_script_message("toggle-both-monitors", toggle_both)
mp.register_script_message("toggle-both-overlays", toggle_both)
mp.register_script_message("toggle-video-monitor", toggle_stats)
mp.register_script_message("toggle-media-monitor", toggle_stats)
mp.register_script_message("toggle-media-stats", toggle_stats)

mp.register_script_message("set-video-monitor", hud.switch)

mp.observe_property("osd-dimensions", "native", hud.request_redraw)
mp.observe_property("pause", "bool", hud.request_redraw)
mp.observe_property("vf", "native", hud.request_redraw)
mp.observe_property("glsl-shaders", "native", hud.request_redraw)
mp.observe_property("video-out-params", "native", hud.request_redraw)
mp.observe_property("user-data/downscale-factor", "native", hud.request_redraw)
mp.observe_property("user-data/av1-fgs-tier", "native", hud.request_redraw)
mp.observe_property("user-data/film-grain-tag", "native", hud.request_redraw)
mp.observe_property("user-data/sound-monitor-active", "bool", hud.request_redraw)
mp.observe_property("user-data/disc-hud-active", "bool", hud.request_redraw)
mp.observe_property("user-data/gpu-monitor-active", "bool", hud.request_redraw)
mp.observe_property("user-data/playlist-hud-active", "bool", hud.request_redraw)