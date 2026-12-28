-- =========================================================================
-- Audio Core Helpers (audio-core.lua)
-- DSP/Bass/Solo presets, LED-grid spectrum + fixed 1:1 square cover builder,
-- telemetry cache, folder playlist filtering and UTF-8 width utilities.
-- =========================================================================

local mp = require("mp")
local util = require("suite-util")

local M = {}

M.VIS_OUTER_BG = "0x070908"

function M.gi(n) return math.floor((tonumber(n) or 0) + 0.5) end
function M.clamp01(v) return (not v or v ~= v or v < 0.0) and 0.0 or ((v > 1.0) and 1.0 or v) end
function M.even_floor(n) return math.max(2, math.floor(n / 2) * 2) end
function M.ass_to_ffmpeg_rgb(bbggrr)
    if type(bbggrr) ~= "string" or #bbggrr < 6 then return "0x76E600" end
    return "0x" .. bbggrr:sub(5, 6) .. bbggrr:sub(3, 4) .. bbggrr:sub(1, 2)
end
function M.sanitize(str)
    if not str then return "" end
    local s = tostring(str):gsub("[\r\n]+", " "):gsub("{", "("):gsub("}", ")"):gsub("\\", "/")
    return s:match("^%s*(.-)%s*$") or ""
end

local function norm_dir(path) return (not path or path == "") and "" or (path:gsub("\\", "/"):match("^(.*)/[^/]*$") or ""):lower() end
local function extract_filename(path) return (not path or path == "") and "Unknown" or (path:match("([^/\\]+)$") or path) end
local function utf8_step(str, i) local b = str:byte(i); if not b then return 1 end; return (b >= 240) and 4 or ((b >= 224) and 3 or ((b >= 192) and 2 or 1)) end

local function glyph_width_factor(str, i, step)
    if step == 1 then
        local ch = str:sub(i, i)
        if ch == " " then return 0.28 elseif ch:match("[iIl1%.,'!|:;%`]") then return 0.26
        elseif ch:match("[mwMW@#%%&]") then return 0.78 elseif ch:match("[A-Z]") then return 0.60 else return 0.48 end
    elseif step >= 3 then return 1.00 else return 0.50 end
end

function M.estimate_width(str, fs)
    if not str or str == "" then return 0 end
    local w, i, len = 0.0, 1, #str
    while i <= len do local step = utf8_step(str, i); w = w + glyph_width_factor(str, i, step); i = i + step end
    return w * fs
end

function M.fit_width(str, fs, max_px)
    if not str or str == "" then return "" end
    if M.estimate_width(str, fs) <= max_px then return str end
    local limit, w, i, last_end, len = math.max(0, max_px - (3 * 0.26 * fs)), 0.0, 1, 0, #str
    while i <= len do
        local step = utf8_step(str, i); local next_i = math.min(len + 1, i + step); local gw = glyph_width_factor(str, i, step) * fs
        if (w + gw) > limit then break end
        w = w + gw; last_end = next_i - 1; i = next_i
    end
    return (last_end <= 0) and "..." or (str:sub(1, last_end) .. "...")
end

M.dsp_presets = {
    { id = "direct",           short = "Direct",    label = "Direct / Bypass (OFF)",          chain = "" },
    { id = "spatial_expander", short = "7.1 Space", label = "7.1 Spatial Audio Expander",     chain = "surround=chl_out=7.1:win_size=2048" },
    { id = "bs2b",             short = "BS2B",      label = "Bauer BS2B Headphone Crossfeed", chain = "bs2b=profile=default" },
    { id = "stereowiden",      short = "Wide",      label = "Stereo Soundstage Expander",     chain = "stereowiden" },
    { id = "dynaudnorm",       short = "Night",     label = "Dynamic Normalizer (Night Mode)", chain = "dynaudnorm=f=120:g=7" },
}

M.bass_presets = {
    { id = "off",    short = "Off",    label = "Off (Direct)",           chain = "" },
    { id = "warmth", short = "Warmth", label = "Clean Warmth (Smart)",   chain = "highpass=f=24:p=2,acrossover=split=120:order=4th[L][H];[L]acompressor=threshold=0.35:ratio=2.5:attack=12:release=120:knee=6:makeup=1.55:detection=peak[LC];[LC][H]amix=inputs=2:normalize=0:dropout_transition=0,alimiter=limit=0.95:attack=5:release=60:level=disabled:latency=1" },
    { id = "punch",  short = "Punch",  label = "Deep Punch (Smart)",     chain = "highpass=f=24:p=2,acrossover=split=125:order=4th[L][H];[L]acompressor=threshold=0.32:ratio=3.2:attack=10:release=115:knee=6:makeup=1.85:detection=peak[LC];[LC][H]amix=inputs=2:normalize=0:dropout_transition=0,alimiter=limit=0.95:attack=5:release=60:level=disabled:latency=1" },
    { id = "sub",    short = "Sub",    label = "Rich Sub-Bass (Smart)",  chain = "highpass=f=24:p=2,acrossover=split=130:order=4th[L][H];[L]acompressor=threshold=0.28:ratio=4.0:attack=9:release=120:knee=6:makeup=2.15:detection=peak[LC];[LC][H]amix=inputs=2:normalize=0:dropout_transition=0,alimiter=limit=0.95:attack=5:release=65:level=disabled:latency=1" },
    { id = "max",    short = "Max",    label = "Max Clean Bass (Smart)", chain = "highpass=f=24:p=2,acrossover=split=140:order=4th[L][H];[L]acompressor=threshold=0.25:ratio=5.5:attack=8:release=125:knee=6:makeup=2.55:detection=peak[LC];[LC][H]amix=inputs=2:normalize=0:dropout_transition=0,alimiter=limit=0.95:attack=5:release=65:level=disabled:latency=1" },
}

M.solo_modes = {
    { id = "all",      short = "All",      label = "All Channels (Full)",             active_spk = { FL = true, FR = true, C = true, LFE = true, SL = true, SR = true, BL = true, BR = true } },
    { id = "center",   short = "Center",   label = "Solo Center (Voice / Dialogue)",  active_spk = { C = true } },
    { id = "front",    short = "Front",    label = "Solo Front L/R (Stereo Music)",   active_spk = { FL = true, FR = true } },
    { id = "surround", short = "Surround", label = "Solo Surrounds (Side + Rear FX)", active_spk = { SL = true, SR = true, BL = true, BR = true } },
    { id = "rear",     short = "Rear",     label = "Solo Rear Back (BL / BR)",        active_spk = { BL = true, BR = true } },
    { id = "side",     short = "Side",     label = "Solo Side Surrounds (SL / SR)",   active_spk = { SL = true, SR = true } },
    { id = "lfe",      short = "LFE",      label = "Solo Subwoofer (LFE / Bass)",     active_spk = { LFE = true } },
}

function M.format_channels(ch)
    if not ch or ch == "" then return "" end
    ch = tostring(ch):lower()
    if ch:find("7.1") then return "7.1" elseif ch:find("5.1") then return "5.1"
    elseif ch == "stereo" or ch == "2" or ch == "2ch" then return "2.0"
    elseif ch == "mono" or ch == "1" or ch == "1ch" then return "1.0"
    elseif ch == "quad" or ch == "4" then return "4.0" end
    return ch:match("(%d+%.?%d*)") or ch
end

function M.get_native_layout() local c = M.format_channels(mp.get_property("audio-params/channels") or ""); return (c ~= "") and c or "2.0" end

function M.get_solo_chain(mode_id, layout, dsp_idx)
    if mode_id == "all" then return "" end
    if layout == "7.1" or dsp_idx == 2 then
        if mode_id == "center" then return "pan=7.1|c2=c2" elseif mode_id == "front" then return "pan=7.1|c0=c0|c1=c1" elseif mode_id == "surround" then return "pan=7.1|c4=c4|c5=c5|c6=c6|c7=c7"
        elseif mode_id == "rear" then return "pan=7.1|c4=c4|c5=c5" elseif mode_id == "side" then return "pan=7.1|c6=c6|c7=c7" elseif mode_id == "lfe" then return "pan=7.1|c3=c3" end
    elseif layout == "5.1" then
        if mode_id == "center" then return "pan=5.1|c2=c2" elseif mode_id == "front" then return "pan=5.1|c0=c0|c1=c1" elseif mode_id == "surround" or mode_id == "rear" or mode_id == "side" then return "pan=5.1|c4=c4|c5=c5" elseif mode_id == "lfe" then return "pan=5.1|c3=c3" end
    else
        if mode_id == "center" then return "pan=stereo|c0=0.5*c0+0.5*c1|c1=0.5*c0+0.5*c1" elseif mode_id == "front" then return "pan=stereo|c0=c0|c1=c1" elseif mode_id == "surround" or mode_id == "rear" or mode_id == "side" then return "pan=stereo|c0=0.5*c0-0.5*c1|c1=0.5*c1-0.5*c0" elseif mode_id == "lfe" then return "lowpass=f=120" end
    end
    return ""
end

local function format_sr_full(sr)
    if not sr or sr <= 0 then return "N/A" end
    local f = tostring(math.floor(sr))
    while true do local k; f, k = f:gsub("^(-?%d+)(%d%d%d)", "%1.%2"); if k == 0 then break end end
    return f .. " Hz"
end

local function get_meta_tag(keys)
    local meta = mp.get_property_native("metadata"); if not meta then return "" end
    for _, key in ipairs(keys) do local v = meta[key] or meta[key:lower()] or meta[key:upper()]; if v and v ~= "" then return tostring(v) end end
    return ""
end

local function format_codec(c)
    if not c or c == "" or c == "NONE" then return "NONE" end
    local l = c:lower()
    if l:find("opus") then return "OPUS" elseif l:find("flac") then return "FLAC" elseif l:find("mp3") then return "MP3"
    elseif l:find("aac") then return "AAC" elseif l:find("truehd") then return "TrueHD" elseif l:find("dts-hd") then return "DTS-HD"
    elseif l:find("dts") then return "DTS" elseif l:find("eac3") then return "E-AC3" elseif l:find("ac3") then return "AC3"
    elseif l:find("vorbis") then return "Vorbis" elseif l:find("alac") then return "ALAC" elseif l:find("dsd") then return "DSD"
    elseif l:find("ape") then return "APE" elseif l:find("wavpack") or l:find("wv") then return "WavPack" elseif l:find("pcm") then return "PCM" end
    return c:upper()
end

local function get_bit_depth(fmt)
    if not fmt or fmt == "" then return "N/A", "" end
    if fmt:find("s16") or fmt:find("u16") then return "16-bit", "16b" elseif fmt:find("s24") or fmt:find("u24") then return "24-bit", "24b"
    elseif fmt:find("s32") or fmt:find("u32") then return "32-bit", "32b" elseif fmt:find("float") or fmt:find("f32") or fmt:find("flt") then return "32-bit Float", "32f" end
    return fmt:upper(), ""
end

function M.read_static_meta()
    local title = get_meta_tag({ "title", "TIT2" })
    if title == "" then title = mp.get_property("media-title") or mp.get_property("filename/no-ext") or "Unknown Track" end
    local artist = get_meta_tag({ "artist", "album_artist", "TPE1", "aART" })
    if artist == "" then artist = "Unknown Artist" end
    local album = get_meta_tag({ "album", "TALB" })
    local year = get_meta_tag({ "date", "year", "originalyear", "TYER" })
    if year and #year > 4 then year = year:sub(1, 4) end
    local track_num, disc_num = get_meta_tag({ "track", "tracknumber", "TRCK" }), get_meta_tag({ "disc", "discnumber", "TPOS" })
    local track_total = get_meta_tag({ "tracktotal", "totaltracks", "TOTALTRACKS" })
    local pl_pos, pl_count = M.gi(mp.get_property_number("playlist-pos-1", 1)), M.gi(mp.get_property_number("playlist-count", 1))
    local track_info_str
    local tn_a, tn_b = track_num:match("^(%d+)%s*/%s*(%d+)$")
    if tn_a and tn_b then
        track_info_str = string.format("Track %02d/%02d", tonumber(tn_a), tonumber(tn_b))
    elseif tonumber(track_num) and tonumber(track_total) then
        track_info_str = string.format("Track %02d/%02d", tonumber(track_num), tonumber(track_total))
    elseif tonumber(track_num) then
        local tn = tonumber(track_num)
        if pl_count > 1 and tn == pl_pos then
            track_info_str = string.format("Track %02d/%02d", tn, pl_count)
        elseif pl_count > 1 then
            track_info_str = string.format("Track %02d \226\128\162 %02d/%02d", tn, pl_pos, pl_count)
        else
            track_info_str = string.format("Track %02d", tn)
        end
    elseif track_num ~= "" then
        track_info_str = "Track " .. M.sanitize(track_num)
    else
        track_info_str = string.format("Track %02d/%02d", pl_pos, pl_count)
    end
    if disc_num ~= "" then track_info_str = track_info_str .. " (Disc " .. M.sanitize(disc_num) .. ")" end
    local album_full = (album ~= "" and year ~= "") and (album .. " (" .. year .. ")") or album
    return {
        title = M.sanitize(title),
        artist = M.sanitize(artist),
        album_full = M.sanitize(album_full),
        track_info_str = M.sanitize(track_info_str),
        rg = get_meta_tag({ "replaygain_track_gain", "REPLAYGAIN_TRACK_GAIN" }),
    }
end

function M.collect_telemetry(cfg, mc, has_audio, dsp_idx, solo_idx, bass_idx)
    local pos, dur = mp.get_property_number("time-pos", 0), mp.get_property_number("duration", 0)
    local timeline_str = string.format("%s / %s (%d%%)", util.format_time.mmss(pos), util.format_time.mmss(dur), dur > 0 and M.gi((pos / dur) * 100) or 0)
    local dsp_name = M.dsp_presets[dsp_idx].label
    local dsp_col = (not has_audio or dsp_idx == 1) and cfg.color_gray or cfg.color_cyan
    if solo_idx > 1 then dsp_name = "Channel Isolation (" .. M.solo_modes[solo_idx].id:upper() .. ")"; dsp_col = cfg.color_yellow end
    local layout = M.get_native_layout(); local is_sp = has_audio and (dsp_idx == 2 or layout == "7.1" or layout == "5.1")
    local vol, is_mute = mp.get_property_number("volume", 100), mp.get_property_bool("mute", false)
    local vol_str = has_audio and string.format("%d%% %s", M.gi(vol), is_mute and "[MUTED]" or "") or "N/A"
    if has_audio and mc.rg ~= "" then vol_str = vol_str .. " (RG: " .. mc.rg .. ")" end
    local atrack = mp.get_property_native("current-tracks/audio")
    local clean_codec = atrack and format_codec(atrack.codec or mp.get_property("audio-codec-name") or "") or "AUDIO"
    local at_str, at_col = "None", cfg.color_gray
    if has_audio then
        if solo_idx > 1 then at_str, at_col = string.format("%s (%s)", clean_codec, M.solo_modes[solo_idx].label), cfg.color_yellow
        else
            local out_clean = M.format_channels(mp.get_property("audio-out-params/channels") or "")
            if out_clean ~= "" and out_clean ~= layout then at_str, at_col = string.format("%s (%s -> %s)", clean_codec, layout, out_clean), cfg.color_green
            else at_str, at_col = string.format("%s (%s)", clean_codec, layout), cfg.color_yellow end
        end
    end
    local abr, sr_num = mp.get_property_number("audio-bitrate", 0), mp.get_property_number("audio-params/samplerate", 0)
    local sr_str = (has_audio and sr_num > 0) and format_sr_full(sr_num) or "N/A"
    local sr_short = (has_audio and sr_num > 0) and string.format("%.1f kHz", sr_num / 1000) or ""
    local abr_short = (has_audio and abr > 0) and util.format_bitrate(abr) or ""
    local ch_label = ""
    if has_audio then
        if layout == "1.0" then ch_label = "Mono" elseif layout == "2.0" then ch_label = "Stereo"
        elseif layout == "4.0" then ch_label = "Quad" else ch_label = layout end
    end
    local bd_str, bd_short = get_bit_depth(mp.get_property("audio-params/format") or ""); if not has_audio then bd_str, bd_short = "N/A", "" end
    local av_str, av_col = "N/A", cfg.color_gray
    if has_audio then local av = mp.get_property_number("avsync", 0); av_str = string.format("%+.2f ms", av * 1000); av_col = (math.abs(av) < 0.02) and cfg.color_green or cfg.color_yellow end
    local cache_secs = mp.get_property_number("demuxer-cache-duration", 0); local cs = mp.get_property_native("demuxer-cache-state") or {}
    local cache_str = string.format("%.1fs (%.1f MB)", cache_secs, (type(cs) == "table" and (cs["total-bytes"] or 0) or 0) / (1024 * 1024))
    return {
        has_audio = has_audio, title = mc.title, artist = mc.artist, album_full = mc.album_full,
        track_info_str = mc.track_info_str, clean_codec = clean_codec, sr_short = sr_short, bd_short = bd_short,
        abr_short = abr_short, ch_label = ch_label,
        signal_items = { { "DSP [Shift+A]", dsp_name, dsp_col }, { "Bass [B]", M.bass_presets[bass_idx].label, (bass_idx > 1) and cfg.color_yellow or cfg.color_gray }, { "Spatial Audio", has_audio and (is_sp and "Spatial Audio" or "Off") or "N/A", (has_audio and is_sp) and cfg.color_yellow or cfg.color_gray }, { "Volume / RG", vol_str, (not has_audio) and cfg.color_gray or (is_mute and cfg.color_red or cfg.color_white) } },
        audio_items  = { { "Audio Track", at_str, at_col }, { "Bitrate", (has_audio and abr > 0) and util.format_bitrate(abr) or "N/A", has_audio and cfg.color_yellow or cfg.color_gray }, { "Sample Rate", sr_str, has_audio and cfg.color_white or cfg.color_gray }, { "Audio Depth", bd_str, has_audio and cfg.color_yellow or cfg.color_gray }, { "A/V Sync", av_str, av_col }, { "Audio Output", has_audio and (mp.get_property("current-ao") or "AUDIO"):upper() or "N/A", has_audio and cfg.color_yellow or cfg.color_gray } },
        meta_items   = { { "Album", (mc.album_full ~= "") and mc.album_full or "Unknown Album", cfg.color_white }, { "Index", mc.track_info_str, cfg.color_cyan }, { "Timeline", timeline_str, cfg.color_white }, { "Cache Ahead", cache_str, cfg.color_cyan } },
    }
end

function M.rebuild_folder_playlist()
    local raw, cur_path, cur_pos_1 = mp.get_property_native("playlist") or {}, mp.get_property("path") or "", mp.get_property_number("playlist-pos-1", 1)
    local cur_dir, is_stream = norm_dir(cur_path), cur_path:find("^%a+://") ~= nil
    local items, playing_disp = {}, 0
    for i, entry in ipairs(raw) do
        local fn = entry.filename or ""
        if (is_stream and i == cur_pos_1) or (not is_stream and fn ~= "" and not fn:find("^%a+://") and norm_dir(fn) == cur_dir) then
            local base = extract_filename(fn); local disp_i = #items + 1; local is_play = (i == cur_pos_1)
            if is_play then playing_disp = disp_i end
            table.insert(items, { disp_idx = disp_i, pl_idx = i, raw_name = M.sanitize(base), ext = (base:match("%.([^.]+)$") or ""):upper(), playing = is_play })
        end
    end
    return items, playing_disp
end

function M.get_vo_spec(quality)
    local fps, overlap = 30, "0.25"
    if quality == "verylow" then fps, overlap = 24, "0.2"
    elseif quality == "low" then fps, overlap = 24, "0.25"
    elseif quality == "high" then fps, overlap = 48, "0.5"
    elseif quality == "veryhigh" then fps, overlap = 60, "0.5" end
    return { cw = 720, ch = 1280, aw = 528, ah = 528, ax = 96, ay = 148, fps = fps, overlap = overlap }
end

function M.get_tight_cover_box(sp)
    return sp.ax, sp.ay, sp.aw, sp.ah
end

function M.build_master_graph(vtrack, atrack, quality, bar_color)
    local sp = M.get_vo_spec(quality)
    local aid = tostring((atrack and atrack.id) or 1)
    local spec_chain =
        "[aid" .. aid .. "] asplit [ao],aformat=channel_layouts=mono," ..
        "showfreqs=s=90x240:r=" .. sp.fps .. ":mode=bar:ascale=cbrt:fscale=log:win_size=1024:win_func=hanning:overlap=" .. sp.overlap .. ":averaging=3:colors=" .. bar_color .. "," ..
        "scale=w=" .. sp.cw .. ":h=" .. sp.ch .. ":flags=neighbor," ..
        "drawgrid=w=8:h=12:t=2:c=" .. M.VIS_OUTER_BG .. "@0.90," ..
        "colorchannelmixer=rr=0.38:gg=0.48:bb=0.38"
    if not vtrack then
        return spec_chain .. ",setsar=1,format=rgb0 [vo]", sp
    end
    local graph = spec_chain .. " [spec_bg];" ..
        "[vid1] setsar=1,format=rgba,scale=w=" .. sp.aw .. ":h=" .. sp.ah .. ":force_original_aspect_ratio=increase:flags=lanczos," ..
        "crop=w=" .. sp.aw .. ":h=" .. sp.ah .. ":x=(iw-ow)/2:y=(ih-oh)/2 [art_hud];" ..
        "[spec_bg][art_hud] overlay=x=" .. sp.ax .. ":y=" .. sp.ay .. ":format=rgb:eof_action=repeat,setsar=1,format=rgb0 [vo]"
    return graph, sp
end

return M