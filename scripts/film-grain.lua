-- =========================================================================
-- MPV Dual-Engine Film Grain Controller
-- Mode A: AV1 Bitstream Normative FGS Hardware Stripping (Key 'g')
-- Mode B: GLSL Film Grain Shader (Key 'F5')
-- =========================================================================

local mp = require("mp")
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local util = require("suite-util")

local grain_filter_label = "@filmgrain"
local grain_filter_def = "@filmgrain:format=film-grain=no"
local grain_shader_path = "~~/scalers/FilmGrain.glsl"

-- GLSL Film Grain Presets (Key 'F5')
-- strength: intensity | size: grain size (px @1080p) | color: dye-grain ratio | flicker: exposure flicker
local synthetic_presets = {
    { id = "off",    name = "Off (Clean / Direct)", short = "OFF",    strength = 0.000, size = 1.9, color = 0.28, flicker = 0.000 },
    { id = "light",  name = "Film Grain Light",     short = "Light",  strength = 0.008, size = 1.3, color = 0.10, flicker = 0.000 },
    { id = "medium", name = "Film Grain Medium",    short = "Medium", strength = 0.016, size = 1.5, color = 0.15, flicker = 0.002 },
    { id = "heavy",  name = "Film Grain Heavy",     short = "Heavy",  strength = 0.030, size = 1.9, color = 0.22, flicker = 0.004 }
}

local current_synth_idx = 1
local grain_scan_gen = 0
local grain_scan_timer = nil
local g_changed_fg_mode = false
local toast = util.toast

local av1_grain_info = {
    has_fgs = false,
    tier = "None",
    std_val = 0.0
}

local function is_fgs_stripped()
    local vf_str = mp.get_property("vf") or ""
    return vf_str:find(grain_filter_label, 1, true) ~= nil
end

local function is_av1_stream()
    local vc = tostring(mp.get_property("video-codec") or mp.get_property("video-format") or ""):lower()
    return vc:find("av1") ~= nil
end

local function is_grain_shader_active()
    local shaders = mp.get_property_native("glsl-shaders") or {}
    for _, s in ipairs(shaders) do
        if type(s) == "string" and s:find("FilmGrain") then
            return true
        end
    end
    return false
end

-- =========================================================================
-- Standalone AV1 OBU Bitstream Inspection
-- =========================================================================

local function generate_bit_needles(pattern_32)
    local needles = {}
    for s = 0, 7 do
        local b1 = math.floor(pattern_32 / (2 ^ (16 + s))) % 256
        local b2 = math.floor(pattern_32 / (2 ^ (8 + s))) % 256
        local b3 = math.floor(pattern_32 / (2 ^ s)) % 256
        table.insert(needles, { shift = s, str = string.char(b1, b2, b3) })
    end
    return needles
end

local NEEDLES_HEAVY  = generate_bit_needles(0x302F602F)
local NEEDLES_MEDIUM = generate_bit_needles(0x301E601E)
local NEEDLES_LIGHT  = generate_bit_needles(0x30106010)

local function scan_needles_in_data(data, needles)
    for _, n in ipairs(needles) do
        local pos = data:find(n.str, 1, true)
        if pos and pos > 1 and (pos + 4) <= #data then
            local s = n.shift
            local byte_pre = data:byte(pos - 1)
            local byte_cur = data:byte(pos)
            local x2_val = (math.floor(byte_pre * (2 ^ s)) % 256) + math.floor(byte_cur / (2 ^ (8 - s)))
            if x2_val == 0x30 then return true end
        end
    end
    return false
end

-- ---- AV1 Sequence Header parser -------------------------------------------
local function read_bits(st, n)
    local v = 0
    for _ = 1, n do
        local byte = st.s:byte(math.floor(st.bp / 8) + 1)
        if not byte then st.err = true return 0 end
        v = v * 2 + (math.floor(byte / 2 ^ (7 - st.bp % 8)) % 2)
        st.bp = st.bp + 1
    end
    return v
end

-- Returns true / false (flag value) or nil (header could not be parsed)
local function parse_seq_hdr_grain_flag(payload)
    local st = { s = payload, bp = 0, err = false }
    local function R(n) return read_bits(st, n) end

    local profile = R(3)
    R(1)                                   -- still_picture
    local reduced = R(1)
    local dm_present, buf_delay_len = 0, 0

    if reduced == 1 then
        R(5)                               -- seq_level_idx[0]
    else
        if R(1) == 1 then                  -- timing_info_present_flag
            R(32); R(32)                   -- num_units_in_display_tick, time_scale
            if R(1) == 1 then              -- equal_picture_interval -> uvlc
                local lz = 0
                while lz < 32 and R(1) == 0 and not st.err do lz = lz + 1 end
                if lz < 32 then R(lz) end
            end
            dm_present = R(1)              -- decoder_model_info_present_flag
            if dm_present == 1 then
                buf_delay_len = R(5) + 1
                R(32); R(5); R(5)
            end
        end
        local idd = R(1)                   -- initial_display_delay_present_flag
        local cnt = R(5) + 1
        for _ = 1, cnt do
            R(12)                          -- operating_point_idc
            if R(5) > 7 then R(1) end      -- seq_level_idx / seq_tier
            if dm_present == 1 and R(1) == 1 then
                R(buf_delay_len); R(buf_delay_len); R(1)
            end
            if idd == 1 and R(1) == 1 then R(4) end
        end
    end

    local fwb = R(4) + 1
    local fhb = R(4) + 1
    R(fwb); R(fhb)                         -- max_frame_width/height_minus_1
    if reduced == 0 and R(1) == 1 then R(4); R(3) end   -- frame_id_numbers_present
    R(3)                                   -- 128x128 SB, filter_intra, intra_edge_filter

    if reduced == 0 then
        R(4)                               -- interintra, masked, warped, dual_filter
        local order_hint = R(1)
        if order_hint == 1 then R(2) end   -- jnt_comp, ref_frame_mvs
        local force_sct = 2
        if R(1) == 0 then force_sct = R(1) end
        if force_sct > 0 and R(1) == 0 then R(1) end
        if order_hint == 1 then R(3) end   -- order_hint_bits_minus_1
    end
    R(3)                                   -- superres, cdef, restoration

    -- color_config
    local high = R(1)
    local twelve = 0
    if profile == 2 and high == 1 then twelve = R(1) end
    local mono = 0
    if profile ~= 1 then mono = R(1) end
    local cp, tc, mc = 2, 2, 2
    if R(1) == 1 then cp = R(8); tc = R(8); mc = R(8) end
    if mono == 1 then
        R(1)
    elseif not (cp == 1 and tc == 13 and mc == 0) then
        R(1)                               -- color_range
        local sx, sy
        if profile == 0 then sx, sy = 1, 1
        elseif profile == 1 then sx, sy = 0, 0
        elseif twelve == 1 then
            sx = R(1); sy = (sx == 1) and R(1) or 0
        else sx, sy = 1, 0 end
        if sx == 1 and sy == 1 then R(2) end   -- chroma_sample_position
    end
    if mono == 0 then R(1) end             -- separate_uv_delta_q

    local fg = R(1)                        -- film_grain_params_present
    if st.err then return nil end
    return fg == 1
end

local function obu_seq_hdr_at(data, i)
    local b = data:byte(i)
    if not b or math.floor(b / 8) % 16 ~= 1 then return nil end   -- not OBU_SEQUENCE_HEADER
    if math.floor(b / 2) % 2 ~= 1 then return nil end             -- needs obu_has_size_field
    i = i + 1 + (math.floor(b / 4) % 2)                           -- optional extension byte
    local size, k = 0, 0
    while k < 8 do                                                -- leb128
        local c = data:byte(i + k)
        if not c then return nil end
        size = size + (c % 128) * 2 ^ (7 * k)
        k = k + 1
        if c < 128 then break end
    end
    local payload = data:sub(i + k, i + k + size - 1)
    if #payload < size or size < 4 then return nil end
    return parse_seq_hdr_grain_flag(payload)
end

-- Returns true / false / nil (undetermined) for "stream carries film grain data"
local function find_fgs_flag(data)
    -- Matroska CodecPrivate (ID 0x63A2) holding av1C: 0x81 + 3 bytes + config OBUs
    local tag = string.char(0x63, 0xA2)
    local pos = 1
    while true do
        local p = data:find(tag, pos, true)
        if not p then break end
        local sz = data:byte(p + 2)
        if sz and sz >= 128 and data:byte(p + 3) == 0x81 and data:byte(p + 7) == 0x0A then
            local r = obu_seq_hdr_at(data, p + 7)
            if r ~= nil then return r end
        end
        pos = p + 1
    end
    -- MP4 / ISOBMFF 'av1C' box: 4 config bytes, then config OBUs
    pos = 1
    while true do
        local p = data:find("av1C", pos, true)
        if not p then break end
        if data:byte(p + 8) == 0x0A then
            local r = obu_seq_hdr_at(data, p + 8)
            if r ~= nil then return r end
        end
        pos = p + 1
    end
    -- In-band: Temporal Delimiter (12 00) immediately followed by a Sequence Header
    local p = data:find(string.char(0x12, 0x00, 0x0A), 1, true)
    if p then return obu_seq_hdr_at(data, p + 2) end
    return nil
end

local function inspect_av1_grain_profile_impl()
    if not is_av1_stream() then
        av1_grain_info = { has_fgs = false, tier = "None", std_val = 0.0 }
        return
    end

    local path = tostring(mp.get_property("path") or "")
    if path == "" or path:find("^%a+://") then
        av1_grain_info = { has_fgs = false, tier = "None", std_val = 0.0 }
        return
    end

    local f = io.open(path, "rb")
    if not f then
        av1_grain_info = { has_fgs = false, tier = "None", std_val = 0.0 }
        return
    end
    -- Reduced blocking read: 512 KB head, and only read 256 KB tail if header wasn't found
    local head = f:read(524288) or ""
    local flag = find_fgs_flag(head)
    if flag == nil then
        local size = f:seek("end")
        if size and size > 786432 then
            f:seek("set", size - 262144)
            local tail = f:read(262144)
            if tail then flag = find_fgs_flag(tail) end
        end
    end
    f:close()

    -- Optional tier refinement from known SVT-AV1 / grav1synth parameter signatures
    local tier = nil
    if #head >= 128 then
        if scan_needles_in_data(head, NEEDLES_HEAVY) then tier = "Heavy"
        elseif scan_needles_in_data(head, NEEDLES_MEDIUM) then tier = "Medium"
        elseif scan_needles_in_data(head, NEEDLES_LIGHT) then tier = "Light" end
    end

    if flag == true then
        av1_grain_info = { has_fgs = true, tier = tier or "Present", std_val = 0.0 }
    elseif flag == nil and tier then
        av1_grain_info = { has_fgs = true, tier = tier, std_val = 0.0 }   -- header unreadable: trust signature
    else
        av1_grain_info = { has_fgs = false, tier = "None", std_val = 0.0 }
    end
end

local function inspect_av1_grain_profile()
    inspect_av1_grain_profile_impl()
    mp.set_property_native("user-data/av1-fgs-tier", av1_grain_info.tier)
end

-- =========================================================================
-- Action 1: GLSL Synthetic Grain Presets (Key 'F5')
-- =========================================================================

local last_grain_hdr_mode = nil

local function is_hdr_pipeline()
    return util.dynamic_range_kind(1.05) ~= "sdr"
end

local function sync_grain_hdr_mode(force)
    local hdr_on = is_hdr_pipeline()
    if force or last_grain_hdr_mode ~= hdr_on then
        last_grain_hdr_mode = hdr_on
        util.set_shader_opts("FilmGrain", { HdrMode = hdr_on and "1" or "0" }, true)
    end
end

local function apply_synthetic_preset(idx)
    current_synth_idx = idx
    local preset = synthetic_presets[current_synth_idx]

    if preset.id == "off" then
        if is_grain_shader_active() then
            mp.commandv("change-list", "glsl-shaders", "remove", grain_shader_path)
        end
        mp.set_property_native("user-data/film-grain-tag", "OFF")
        toast("GLSL GRAIN", "Disabled (Clean Video)", "yellow", 1.8)
    else
        if not is_grain_shader_active() then
            mp.commandv("change-list", "glsl-shaders", "append", grain_shader_path)
        end
        local hdr_on = is_hdr_pipeline()
        last_grain_hdr_mode = hdr_on
        util.set_shader_opts("FilmGrain", {
            GrainStrength   = string.format("%.4f", preset.strength),
            GrainSize       = string.format("%.2f", preset.size),
            GrainColorRatio = string.format("%.2f", preset.color),
            Flicker         = string.format("%.4f", preset.flicker),
            HdrMode         = hdr_on and "1" or "0",
        })
        mp.set_property_native("user-data/film-grain-tag", "GRAIN: " .. preset.short)
        local hdr_note = hdr_on and " (HDR/PQ tuned)" or ""
        toast("GLSL GRAIN", preset.name .. hdr_note, "green", 2.0)
    end
end

local function cycle_synthetic_grain()
    local next_idx = (current_synth_idx % #synthetic_presets) + 1
    apply_synthetic_preset(next_idx)
end

-- =========================================================================
-- Action 2: AV1 Native Hardware Grain Toggle (Key 'g')
-- =========================================================================

local function set_filmgrain_vf(enable)
    local cur_vf = mp.get_property_native("vf") or {}
    local middle = {}
    local tail = {}

    for _, f in ipairs(cur_vf) do
        if type(f) == "table" then
            local lbl = f.label or ""
            if lbl == "filmgrain" then
                -- Replaced below
            elseif lbl == "truehdr_fmt" or lbl == "truehdr" then
                table.insert(tail, f)
            else
                table.insert(middle, f)
            end
        end
    end

    local out = {}
    if enable then
        table.insert(out, {
            name = "format",
            label = "filmgrain",
            params = { ["film-grain"] = "no" },
        })
    end
    for _, f in ipairs(middle) do table.insert(out, f) end
    for _, f in ipairs(tail) do table.insert(out, f) end
    mp.set_property_native("vf", out)
end

local function toggle_av1_grain()
    local vtrack = mp.get_property_native("current-tracks/video")
    if not vtrack or vtrack.albumart then
        toast("AV1 GRAIN", "Not applicable for audio tracks", "yellow", 2)
        return
    end

    if not is_av1_stream() then
        toast("AV1 GRAIN", "Active stream is not AV1", "yellow", 2)
        return
    end

    local hdr_on = util.has_truehdr() or (mp.get_property_native("user-data/truehdr-desired") == true)

    if is_fgs_stripped() then
        set_filmgrain_vf(false)
        if hdr_on then
            if (mp.get_property("vd-lavc-film-grain") or "auto") ~= "cpu" then
                mp.set_property("vd-lavc-film-grain", "cpu")
                g_changed_fg_mode = true
            end
            mp.commandv("script-message", "autohdr-reapply")
            toast("AV1 GRAIN", "ENABLED (Pre-HDR SDR Synthesis | True HDR ON)", "green", 2.4)
        else
            toast("AV1 GRAIN", "ENABLED (Hardware Synthesis)", "green", 2)
        end
    else
        -- Under True HDR, switch decoder back to side-data export so format=film-grain=no strips it,
        -- then re-attach True HDR cleanly after decoder reinitialization.
        if hdr_on then
            if (mp.get_property("vd-lavc-film-grain") or "auto") == "cpu" then
                mp.set_property("vd-lavc-film-grain", "gpu")
                g_changed_fg_mode = true
            end
            set_filmgrain_vf(true)
            mp.commandv("script-message", "autohdr-reapply")
            toast("AV1 GRAIN", "DISABLED (Metadata Stripped | True HDR ON)", "yellow", 2.4)
        else
            set_filmgrain_vf(true)
            toast("AV1 GRAIN", "DISABLED (Metadata Stripped)", "yellow", 2)
        end
    end
end

-- =========================================================================
-- Events & Registrations
-- =========================================================================

mp.register_event("file-loaded", function()
    if g_changed_fg_mode then
        g_changed_fg_mode = false
        mp.set_property("vd-lavc-film-grain", "auto")
    end
    if is_fgs_stripped() then
        mp.commandv("vf", "remove", grain_filter_label)
    end
    if is_grain_shader_active() then
        mp.commandv("change-list", "glsl-shaders", "remove", grain_shader_path)
    end
    current_synth_idx = 1
    mp.set_property_native("user-data/film-grain-tag", "OFF")
    grain_scan_gen = grain_scan_gen + 1
    local my_gen = grain_scan_gen
    if grain_scan_timer then grain_scan_timer:kill(); grain_scan_timer = nil end
    grain_scan_timer = mp.add_timeout(0.25, function()
        grain_scan_timer = nil
        if my_gen == grain_scan_gen then
            inspect_av1_grain_profile()
        end
    end)
end)

-- Keep preset state in sync when the shader is removed elsewhere (Master Reset, VSR, etc.)
mp.observe_property("glsl-shaders", "native", function()
    if current_synth_idx ~= 1 and not is_grain_shader_active() then
        current_synth_idx = 1
        mp.set_property_native("user-data/film-grain-tag", "OFF")
    end
end)

mp.observe_property("vf", "native", function() sync_grain_hdr_mode(false) end)
mp.observe_property("video-params/gamma", "string", function() sync_grain_hdr_mode(false) end)
mp.observe_property("video-params/colormatrix", "string", function() sync_grain_hdr_mode(false) end)

mp.register_script_message("toggle-av1-grain", toggle_av1_grain)
mp.register_script_message("cycle-synthetic-grain", cycle_synthetic_grain)