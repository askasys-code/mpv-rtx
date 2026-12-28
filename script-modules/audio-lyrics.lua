-- =========================================================================
-- Audio Lyrics Engine (audio-lyrics.lua)
-- Supports: Metadata LRC / Enhanced Word-Level eLRC, ID3v2 SYLT, Sidecar .lrc
-- =========================================================================

local mp = require("mp")
local utils = require("mp.utils")

local M = {}

local SYM_NOTE = "\226\153\170"

local function sanitize_ass(str)
    if not str then return "" end
    str = tostring(str):gsub("[\r\n]+", " "):gsub("{", "("):gsub("}", ")"):gsub("\\", "/")
    return str:match("^%s*(.-)%s*$") or ""
end

local function parse_lrc_timestamp(ts)
    if not ts then return nil end
    local h, m, s, frac = ts:match("^(%d+):(%d+):(%d+)[%.:](%d+)$")
    if h then
        return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s) + (tonumber(frac) or 0) / ((#frac >= 3) and 1000 or ((#frac == 2) and 100 or 10))
    end
    m, s, frac = ts:match("^(%d+):(%d+)[%.:](%d+)$")
    if m then
        return tonumber(m) * 60 + tonumber(s) + (tonumber(frac) or 0) / ((#frac >= 3) and 1000 or ((#frac == 2) and 100 or 10))
    end
    m, s = ts:match("^(%d+):(%d+)$")
    if m then
        return tonumber(m) * 60 + tonumber(s)
    end
    return nil
end

local function parse_enhanced_words(raw_line, line_start_time)
    if not raw_line:find("<%d+:%d+") then return nil, raw_line end
    local words, pos, n, clean_parts, cur_time = {}, 1, #raw_line, {}, line_start_time
    while pos <= n do
        local ts_s, ts_e, ts_inner = raw_line:find("<([^>]+)>", pos)
        if not ts_s then
            local tail = raw_line:sub(pos)
            if tail ~= "" then
                table.insert(words, { time = cur_time, text = tail })
                table.insert(clean_parts, tail)
            end
            break
        end
        if ts_s > pos then
            local pre = raw_line:sub(pos, ts_s - 1)
            table.insert(words, { time = cur_time, text = pre })
            table.insert(clean_parts, pre)
        end
        local parsed = parse_lrc_timestamp(ts_inner)
        if parsed then
            cur_time = parsed
        else
            local lit = raw_line:sub(ts_s, ts_e)
            table.insert(words, { time = cur_time, text = lit })
            table.insert(clean_parts, lit)
        end
        pos = ts_e + 1
    end
    if #words >= 2 then return words, table.concat(clean_parts) end
    return nil, raw_line
end

local function parse_lyrics_text(raw_text, source_tag)
    if not raw_text or raw_text == "" then return nil end
    local text = raw_text:gsub("^\239\187\191", ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local offset_sec, timed, plain, has_enhanced = 0.0, {}, {}, false
    for line in text:gmatch("[^\n]+") do
        local trimmed = line:match("^%s*(.-)%s*$") or ""
        if trimmed ~= "" then
            local off_ms = trimmed:match("^%[[Oo][Ff][Ff][Ss][Ee][Tt]%s*:%s*([+-]?%d+)%]")
            if off_ms then
                offset_sec = (tonumber(off_ms) or 0) / 1000.0
            else
                local times, rest = {}, trimmed
                while true do
                    local inner, after = rest:match("^%[([^%]]+)%]%s*(.*)$")
                    if not inner then break end
                    local t = parse_lrc_timestamp(inner)
                    if t then
                        table.insert(times, t)
                        rest = after
                    else
                        if inner:match("^[%a][%a%s_-]*:") and after == "" then
                            rest = ""
                            times = {}
                        end
                        break
                    end
                end
                if #times > 0 then
                    local words, joined = parse_enhanced_words(rest, times[1])
                    local clean = sanitize_ass(joined)
                    if words then
                        has_enhanced = true
                        for _, w in ipairs(words) do
                            w.text = w.text:gsub("{", "("):gsub("}", ")"):gsub("\\", "/")
                            w.time = math.max(0.0, w.time - offset_sec)
                        end
                    end
                    for _, t in ipairs(times) do
                        table.insert(timed, { time = math.max(0.0, t - offset_sec), text = (clean ~= "") and clean or SYM_NOTE, words = words })
                    end
                elseif not trimmed:match("^%[[%a][%a%s_-]*:[^%]]*%]$") then
                    local clean = sanitize_ass(trimmed)
                    if clean ~= "" then table.insert(plain, { text = clean }) end
                end
            end
        end
    end
    if #timed >= 2 then
        table.sort(timed, function(a, b) return a.time < b.time end)
        return { has_lyrics = true, synced = true, enhanced = has_enhanced, source = source_tag, lines = timed }
    elseif #plain > 0 then
        return { has_lyrics = true, synced = false, enhanced = false, source = source_tag, lines = plain }
    end
    return nil
end

local function utf8_from_codepoint(cp)
    if cp <= 0x7F then
        return string.char(cp)
    elseif cp <= 0x7FF then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    elseif cp <= 0xFFFF then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + (math.floor(cp / 64) % 64), 0x80 + (cp % 64))
    end
    return ""
end

local function decode_id3_string(raw, enc)
    if not raw or raw == "" then return "" end
    if enc == 3 then
        return raw
    elseif enc == 0 then
        local out = {}
        for i = 1, #raw do out[i] = utf8_from_codepoint(raw:byte(i)) end
        return table.concat(out)
    elseif enc == 1 or enc == 2 then
        local le, start_i = false, 1
        if enc == 1 and #raw >= 2 then
            local b1, b2 = raw:byte(1, 2)
            if b1 == 0xFF and b2 == 0xFE then le = true; start_i = 3
            elseif b1 == 0xFE and b2 == 0xFF then le = false; start_i = 3 end
        end
        local out = {}
        for i = start_i, #raw - 1, 2 do
            local b1, b2 = raw:byte(i, i + 1)
            local cp = le and (b1 + b2 * 256) or (b1 * 256 + b2)
            if cp > 0 then table.insert(out, utf8_from_codepoint(cp)) end
        end
        return table.concat(out)
    end
    return raw
end

local function extract_mp3_sylt(path)
    if not path or path == "" or path:find("^%a+://") or not path:lower():match("%.mp3$") then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local hdr10 = f:read(10)
    if not hdr10 or #hdr10 < 10 or hdr10:sub(1, 3) ~= "ID3" then f:close(); return nil end
    local ver, flags = hdr10:byte(4), hdr10:byte(6)
    if ver ~= 3 and ver ~= 4 then f:close(); return nil end
    local b1, b2, b3, b4 = hdr10:byte(7, 10)
    local tag_end = 10 + (b1 % 128) * 2097152 + (b2 % 128) * 16384 + (b3 % 128) * 128 + (b4 % 128)
    if math.floor(flags / 64) % 2 == 1 then
        local ext4 = f:read(4)
        if not ext4 or #ext4 < 4 then f:close(); return nil end
        local e1, e2, e3, e4 = ext4:byte(1, 4)
        local ext_sz = (ver == 4)
            and ((e1 % 128) * 2097152 + (e2 % 128) * 16384 + (e3 % 128) * 128 + (e4 % 128))
            or  (e1 * 16777216 + e2 * 65536 + e3 * 256 + e4)
        local skip = (ver == 4) and math.max(0, ext_sz - 4) or ext_sz
        if skip > 0 then f:seek("cur", skip) end
    end
    local result = nil
    while true do
        local cur = f:seek()
        if not cur or cur + 10 > tag_end then break end
        local fhdr = f:read(10)
        if not fhdr or #fhdr < 10 then break end
        local fid = fhdr:sub(1, 4)
        if fid:byte(1) == 0 then break end
        local s1, s2, s3, s4 = fhdr:byte(5, 8)
        local fsize = (ver == 4)
            and ((s1 % 128) * 2097152 + (s2 % 128) * 16384 + (s3 % 128) * 128 + (s4 % 128))
            or  (s1 * 16777216 + s2 * 65536 + s3 * 256 + s4)
        if fsize <= 0 or cur + 10 + fsize > tag_end then break end
        if fid == "SYLT" and fsize > 8 and fsize <= 524288 then
            local fdata = f:read(fsize)
            if not fdata or #fdata < fsize then break end
            local enc, ts_fmt = fdata:byte(1), fdata:byte(5)
            if ts_fmt == 2 then
                local p = 7
                if enc == 1 or enc == 2 then
                    while p + 1 <= #fdata do
                        if fdata:byte(p) == 0 and fdata:byte(p + 1) == 0 then p = p + 2; break end
                        p = p + 2
                    end
                else
                    while p <= #fdata do
                        if fdata:byte(p) == 0 then p = p + 1; break end
                        p = p + 1
                    end
                end
                local timed = {}
                while p + 4 <= #fdata do
                    local t_start, t_end = p, nil
                    if enc == 1 or enc == 2 then
                        while p + 1 <= #fdata - 4 do
                            if fdata:byte(p) == 0 and fdata:byte(p + 1) == 0 then t_end = p - 1; p = p + 2; break end
                            p = p + 2
                        end
                    else
                        while p <= #fdata - 4 do
                            if fdata:byte(p) == 0 then t_end = p - 1; p = p + 1; break end
                            p = p + 1
                        end
                    end
                    if not t_end or p + 3 > #fdata then break end
                    local t1, t2, t3, t4 = fdata:byte(p, p + 3)
                    local ms = t1 * 16777216 + t2 * 65536 + t3 * 256 + t4
                    p = p + 4
                    local clean = sanitize_ass(decode_id3_string(fdata:sub(t_start, t_end), enc))
                    if clean ~= "" then table.insert(timed, { time = ms / 1000.0, text = clean }) end
                end
                if #timed >= 2 then
                    table.sort(timed, function(a, b) return a.time < b.time end)
                    result = { has_lyrics = true, synced = true, enhanced = false, source = "SYLT", lines = timed }
                    break
                end
            end
        else
            f:seek("cur", fsize)
        end
    end
    f:close()
    return result
end

function M.empty()
    return { has_lyrics = false, synced = false, enhanced = false, source = "", lines = {} }
end

function M.load_for_file()
    local meta = mp.get_property_native("metadata")
    local best_plain = nil
    if type(meta) == "table" then
        local synced_c, other_c = {}, {}
        for k, v in pairs(meta) do
            if type(k) == "string" and type(v) == "string" and v:match("%S") then
                local kl = k:lower()
                if kl:find("syncedlyric", 1, true) or kl == "sylt" then
                    table.insert(synced_c, v)
                elseif kl:find("lyric", 1, true) or kl == "uslt" then
                    table.insert(other_c, v)
                end
            end
        end
        for _, v in ipairs(synced_c) do
            local p = parse_lyrics_text(v, "TAG")
            if p and p.synced then return p elseif p and not best_plain then best_plain = p end
        end
        for _, v in ipairs(other_c) do
            local p = parse_lyrics_text(v, "TAG")
            if p and p.synced then return p elseif p and (not best_plain or #p.lines > #best_plain.lines) then best_plain = p end
        end
    end

    local path = mp.get_property("path") or ""
    local ok, sylt = pcall(extract_mp3_sylt, path)
    if ok and sylt and sylt.synced then return sylt end

    local lrc_path = mp.get_property("current-tracks/sub/external-filename")
    if not (lrc_path and lrc_path:lower():match("%.lrc$")) then
        if path ~= "" and not path:find("^%a+://") then
            local cand = path:gsub("%.[^./\\]+$", "") .. ".lrc"
            local info = utils.file_info(cand)
            lrc_path = (info and info.is_file) and cand or nil
        else
            lrc_path = nil
        end
    end
    if lrc_path then
        local f = io.open(lrc_path, "r")
        if f then
            local content = f:read("*a")
            f:close()
            local p = parse_lyrics_text(content, "LRC")
            if p and (p.synced or not best_plain) then return p end
        end
    end
    return best_plain or M.empty()
end

return M