-- =========================================================================
-- MPV LIVE EFFECTS (effects-hud.lua)
-- Wide 2-Column Dark Glass Studio Panel:
--   Left  : Combined Presets + Quick Pipeline Toggles (VSR/NIS/FSR/SGSR/HDR)
--   Right : Real-Time GLSL Parameter Sliders (FilmGrain/CRT/LCD/VHS/Dither)
-- Key: e to toggle | Up/Down select | Left/Right adjust | Enter apply | r reset
-- =========================================================================

local mp = require("mp")
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local theme = require("dark-glass")
local glass = require("glass-card")
local util = require("suite-util")

local cfg = theme.derive({
    bg_alpha = "16", -- High-opacity Dark Glass so video does not bleed through
})
local overlay = mp.create_osd_overlay("ass-events")
local toast = util.toast

-- Pure ASCII UTF-8 escapes
local SYM_PLAY   = "\226\150\182"
local SYM_LEFT   = "\226\151\128"
local SYM_UP     = "\226\150\178"
local SYM_DOWN   = "\226\150\188"
local SYM_BULLET = "\226\128\162"
local SYM_ON     = "\226\151\143"
local SYM_OFF    = "\226\151\139"

local is_visible = false
local selected_idx = 1
local nav_rows = {}

local SHADER_GRAIN  = "~~/scalers/FilmGrain.glsl"
local SHADER_NIS    = "~~/scalers/NVScaler.glsl"
local SHADER_FSR    = "~~/scalers/FSR.glsl"
local SHADER_SGSR   = "~~/scalers/SGSR.glsl"
local SHADER_CRT    = "~~/scalers/CRT.glsl"
local SHADER_LCD    = "~~/scalers/LCD.glsl"
local SHADER_VHS    = "~~/scalers/VHS.glsl"
local SHADER_DITHER = "~~/scalers/RetroDither.glsl"
local SHADER_HFLIP  = "~~/scalers/HFlip.glsl"

local ALL_EFFECTS = { "NVScaler", "FSR", "SGSR", "FilmGrain", "CRT", "LCD", "VHS", "RetroDither" }

local function shader_list_without(patterns)
    local out = {}
    for _, s in ipairs(mp.get_property_native("glsl-shaders") or {}) do
        if type(s) == "string" and s:match("%S") then
            local drop = false
            for _, p in ipairs(patterns) do
                if s:find(p, 1, true) then drop = true; break end
            end
            if not drop then table.insert(out, s) end
        end
    end
    return out
end

local function has_shader(stem)
    for _, s in ipairs(mp.get_property_native("glsl-shaders") or {}) do
        if type(s) == "string" and s:find(stem, 1, true) then return true end
    end
    return false
end

local function get_shader_opt_num(prefix, param, default_val)
    local cur = mp.get_property_native("glsl-shader-opts")
    local target = prefix .. "/" .. param
    if type(cur) == "table" then
        for k, v in pairs(cur) do
            local key, val = k, v
            if type(k) == "number" and type(v) == "string" then
                key, val = v:match("^([^=]+)=(.*)$")
            end
            if key == target then
                local n = tonumber(val)
                if n then return n end
            end
        end
    end
    return default_val
end

local function ensure_shader(stem, path)
    if not has_shader(stem) then
        mp.commandv("change-list", "glsl-shaders", "append", path)
    end
end

local PRESETS = {
    {
        name = "Reference Clean",
        desc = "Clear Shaders & VSR/HDR",
        apply = function()
            mp.set_property_native("glsl-shaders", shader_list_without(ALL_EFFECTS))
            util.vf_remove("@vsr", "@vsr_fmt")
            util.vf_remove("@truehdr", "@truehdr_fmt")
            mp.set_property_bool("deband", false)
            mp.set_property("scale", "lanczos")
            mp.set_property_native("user-data/film-grain-tag", "OFF")
            toast("PRESET", "Reference Clean Applied", "green", 2.0)
        end,
    },
    {
        name = "Anime Clean",
        desc = "FSR 1.0 + Deband ON",
        apply = function()
            local list = shader_list_without(ALL_EFFECTS)
            table.insert(list, SHADER_FSR)
            mp.set_property_native("glsl-shaders", list)
            util.vf_remove("@vsr", "@vsr_fmt")
            mp.set_property_bool("deband", true)
            mp.set_property("scale", "lanczos")
            mp.set_property_native("user-data/film-grain-tag", "OFF")
            toast("PRESET", "Anime Clean (FSR 1.0 + Deband)", "cyan", 2.0)
        end,
    },
    {
        name = "Cinema 35mm",
        desc = "Organic Light Grain",
        apply = function()
            local list = shader_list_without({ "CRT", "LCD", "VHS", "RetroDither", "FilmGrain" })
            table.insert(list, SHADER_GRAIN)
            mp.set_property_native("glsl-shaders", list)
            util.set_shader_opts("FilmGrain", { GrainStrength = "0.0100", GrainSize = "1.40", GrainColorRatio = "0.12", Flicker = "0.0000", HdrMode = (util.dynamic_range_kind(1.05) ~= "sdr") and "1" or "0" })
            mp.set_property_bool("deband", false)
            mp.set_property_native("user-data/film-grain-tag", "GRAIN: Light")
            toast("PRESET", "Cinema 35mm Applied", "green", 2.0)
        end,
    },
    {
        name = "Retro 240p CRT",
        desc = "Consumer TV + Slot Mask",
        apply = function()
            local list = shader_list_without(ALL_EFFECTS)
            table.insert(list, SHADER_CRT)
            mp.set_property_native("glsl-shaders", list)
            util.vf_remove("@vsr", "@vsr_fmt")
            util.set_shader_opts("CRT", {
                ScanlineStrength = 0.96, BeamMin = 0.28, BeamMax = 0.64, MaxLines = 240,
                HRes = 320, HBlur = 0.85, ChromaBlur = 1.10, Ringing = 0.18, Interlace = 0.0,
                MaskType = 1, MaskStrength = 0.72, MaskBloom = 0.55, MaskPitch = 6.0,
                Convergence = 0.85, Bloom = 0.22, Curvature = 0.06, Corner = 0.05,
                EdgeShadow = 0.45, BezelReflection = 0.32, GlassTint = 0.008,
                AnalogNoise = 0.016, CRTGamma = 2.42, Vignette = 0.34, Brightness = 1.26,
            })
            mp.set_property("scale", "nearest")
            toast("PRESET", "Retro 240p CRT Applied", "green", 2.0)
        end,
    },
    {
        name = "Handheld GBA / LCD",
        desc = "TFT Grid + Nearest",
        apply = function()
            local list = shader_list_without(ALL_EFFECTS)
            table.insert(list, SHADER_LCD)
            mp.set_property_native("glsl-shaders", list)
            util.vf_remove("@vsr", "@vsr_fmt")
            mp.set_property("scale", "nearest")
            toast("PRESET", "Handheld LCD Applied", "green", 2.0)
        end,
    },
    {
        name = "4K HDR Showcase",
        desc = "RTX VSR + True HDR",
        apply = function()
            mp.set_property_native("glsl-shaders", shader_list_without({ "NVScaler", "FSR", "SGSR", "CRT", "LCD", "VHS", "RetroDither" }))
            mp.commandv("script-message", "autovsr-update")
            mp.commandv("script-message", "autohdr-enable")
            toast("PRESET", "4K HDR Showcase (VSR + True HDR)", "green", 2.2)
        end,
    },
}

local TOGGLES = {
    {
        label = "NVIDIA RTX VSR",
        is_on = function() return util.has_vsr() end,
        toggle = function() mp.commandv("script-message", "autovsr-toggle") end,
    },
    {
        label = "NVIDIA Image Scaling",
        is_on = function() return has_shader("NVScaler") end,
        toggle = function() mp.commandv("script-message", "custom-notify-scaler", "NVIDIA NIS", SHADER_NIS) end,
    },
    {
        label = "AMD FSR 1.0",
        is_on = function() return has_shader("FSR") end,
        toggle = function() mp.commandv("script-message", "custom-notify-scaler", "AMD FSR 1.0", SHADER_FSR) end,
    },
    {
        label = "Qualcomm SGSR",
        is_on = function() return has_shader("SGSR") end,
        toggle = function() mp.commandv("script-message", "custom-notify-scaler", "Qualcomm SGSR", SHADER_SGSR) end,
    },
    {
        label = "NVIDIA RTX True HDR",
        is_on = function() return util.has_truehdr() end,
        toggle = function() mp.commandv("script-message", "autohdr-toggle") end,
    },
    {
        label = "Deband Filter",
        is_on = function() return mp.get_property_bool("deband", false) end,
        toggle = function() mp.commandv("no-osd", "cycle", "deband") end,
    },
    {
        label = "Horizontal Mirror",
        is_on = function() return has_shader("HFlip") end,
        toggle = function() mp.commandv("script-message", "toggle-hflip") end,
    },
}

local PARAM_GROUPS = {
    {
        title = "FILM GRAIN",
        items = {
            { label = "Grain Strength", prefix = "FilmGrain", stem = "FilmGrain", path = SHADER_GRAIN, key = "GrainStrength",   min = 0.000, max = 0.060, step = 0.004, def = 0.016, fmt = "%.3f" },
            { label = "Grain Size",     prefix = "FilmGrain", stem = "FilmGrain", path = SHADER_GRAIN, key = "GrainSize",       min = 0.80,  max = 3.50,  step = 0.10,  def = 1.50,  fmt = "%.2f" },
            { label = "Color Dye",      prefix = "FilmGrain", stem = "FilmGrain", path = SHADER_GRAIN, key = "GrainColorRatio", min = 0.00,  max = 1.00,  step = 0.05,  def = 0.15,  fmt = "%.2f" },
        },
    },
    {
        title = "CRT TUBE",
        items = {
            { label = "Scanlines",      prefix = "CRT", stem = "CRT", path = SHADER_CRT, key = "ScanlineStrength", min = 0.00, max = 1.00, step = 0.05, def = 0.88, fmt = "%.2f" },
            { label = "Mask Strength",  prefix = "CRT", stem = "CRT", path = SHADER_CRT, key = "MaskStrength",     min = 0.00, max = 1.00, step = 0.05, def = 0.55, fmt = "%.2f" },
            { label = "Curvature",      prefix = "CRT", stem = "CRT", path = SHADER_CRT, key = "Curvature",        min = 0.00, max = 0.12, step = 0.01, def = 0.03, fmt = "%.2f" },
            { label = "Glass Bloom",    prefix = "CRT", stem = "CRT", path = SHADER_CRT, key = "Bloom",            min = 0.00, max = 0.60, step = 0.02, def = 0.14, fmt = "%.2f" },
            { label = "Brightness",     prefix = "CRT", stem = "CRT", path = SHADER_CRT, key = "Brightness",       min = 0.80, max = 1.60, step = 0.05, def = 1.18, fmt = "%.2f" },
        },
    },
    {
        title = "LCD / VHS / DITHER",
        items = {
            { label = "LCD Grid",       prefix = "LCD",         stem = "LCD",         path = SHADER_LCD,    key = "GridStrength", min = 0.00, max = 1.00, step = 0.05, def = 0.62, fmt = "%.2f" },
            { label = "LCD DMG (GB)",   prefix = "LCD",         stem = "LCD",         path = SHADER_LCD,    key = "DmgMode",      min = 0.00, max = 1.00, step = 0.25, def = 0.00, fmt = "%.2f" },
            { label = "VHS TapeWear",   prefix = "VHS",         stem = "VHS",         path = SHADER_VHS,    key = "TapeWear",     min = 0.00, max = 1.00, step = 0.05, def = 0.65, fmt = "%.2f" },
            { label = "VHS Chroma",     prefix = "VHS",         stem = "VHS",         path = SHADER_VHS,    key = "ChromaBleed",  min = 0.00, max = 3.00, step = 0.20, def = 2.20, fmt = "%.2f" },
            { label = "Dither Levels",  prefix = "RetroDither", stem = "RetroDither", path = SHADER_DITHER, key = "ColorLevels",  min = 4,    max = 32,   step = 1,    def = 16,   choices = { 4, 8, 16, 32 } },
        },
    },
}

local function draw_hud()
    if not is_visible then
        overlay:remove()
        return
    end

    local draw_cfg = cfg
    local d, scale = glass.begin_frame(overlay, draw_cfg)
    if not d then return end

    local spacing = { header_gap = 12, bottom_pad = 18, pad_x = 22 }
    local g = glass.metrics(scale, spacing)
    local footer_fs  = math.floor(8.8 * scale)
    local footer_gap = math.floor(10 * scale)
    local footer_pad = math.floor(8 * scale)
    local footer_h   = footer_gap + 1 + footer_pad + footer_fs

    local left_h  = (2 * g.section_step) + g.section_gap + ((#PRESETS + #TOGGLES) * g.row_step)
    local right_rows = 0
    for _, grp in ipairs(PARAM_GROUPS) do right_rows = right_rows + #grp.items end
    local right_h = (#PARAM_GROUPS * g.section_step) + ((#PARAM_GROUPS - 1) * g.section_gap) + (right_rows * g.row_step)
    local max_block_h = math.max(left_h, right_h) + footer_h

    local header_h = g.title_size + g.subtitle_size + math.floor(8 * scale)
    local est_box_h = g.top_pad + header_h + g.header_gap + max_block_h + g.bottom_pad
    local max_avail_h = d.h - math.floor(40 * scale)

    if est_box_h > max_avail_h and est_box_h > 0 and max_avail_h > 0 then
        local fit_ratio = max_avail_h / est_box_h
        draw_cfg = theme.derive({ ui_scale = cfg.ui_scale * fit_ratio, bg_alpha = cfg.bg_alpha })
        d, scale = glass.begin_frame(overlay, draw_cfg)
        if not d then return end
        g = glass.metrics(scale, spacing)
        footer_fs  = math.floor(8.8 * scale)
        footer_gap = math.floor(10 * scale)
        footer_pad = math.floor(8 * scale)
        footer_h   = footer_gap + 1 + footer_pad + footer_fs
        left_h     = (2 * g.section_step) + g.section_gap + ((#PRESETS + #TOGGLES) * g.row_step)
        right_h    = (#PARAM_GROUPS * g.section_step) + ((#PARAM_GROUPS - 1) * g.section_gap) + (right_rows * g.row_step)
        max_block_h = math.max(left_h, right_h) + footer_h
    end

    local rows = {}
    local left_entries = { presets = {}, toggles = {} }
    for _, pr in ipairs(PRESETS) do
        local idx = #rows + 1
        table.insert(left_entries.presets, { idx = idx, name = pr.name, desc = pr.desc })
        table.insert(rows, {
            activate = function() pr.apply(); mp.add_timeout(0.08, function() if is_visible then draw_hud() end end) end,
        })
    end
    for _, tg in ipairs(TOGGLES) do
        local idx = #rows + 1
        local on = tg.is_on()
        table.insert(left_entries.toggles, { idx = idx, label = tg.label, on = on })
        local function do_tg()
            tg.toggle()
            mp.add_timeout(0.08, function() if is_visible then draw_hud() end end)
        end
        table.insert(rows, { activate = do_tg, adjust = do_tg })
    end

    local right_entries = {}
    for _, grp in ipairs(PARAM_GROUPS) do
        local items = {}
        for _, pm in ipairs(grp.items) do
            local idx = #rows + 1
            local active = has_shader(pm.stem)
            local cur = get_shader_opt_num(pm.prefix, pm.key, pm.def)
            local ratio, val_str
            if pm.choices then
                local ci = 1
                for i, c in ipairs(pm.choices) do if math.abs(c - cur) < 0.5 then ci = i; break end end
                ratio = (ci - 1) / math.max(1, #pm.choices - 1)
                val_str = string.format("%d lvl", math.floor(cur + 0.5))
            else
                ratio = math.max(0.0, math.min(1.0, (cur - pm.min) / math.max(1e-6, pm.max - pm.min)))
                val_str = string.format(pm.fmt, cur)
            end

            local function step_param(dir)
                ensure_shader(pm.stem, pm.path)
                local v = get_shader_opt_num(pm.prefix, pm.key, pm.def)
                local nv
                if pm.choices then
                    local ci = 1
                    for i, c in ipairs(pm.choices) do if math.abs(c - v) < 0.5 then ci = i; break end end
                    ci = math.max(1, math.min(#pm.choices, ci + dir))
                    nv = pm.choices[ci]
                    util.set_shader_opts(pm.prefix, { [pm.key] = tostring(nv) }, true)
                else
                    nv = math.max(pm.min, math.min(pm.max, v + dir * pm.step))
                    util.set_shader_opts(pm.prefix, { [pm.key] = string.format(pm.fmt, nv) }, true)
                end
                if pm.stem == "FilmGrain" and has_shader("FilmGrain") then mp.set_property_native("user-data/film-grain-tag", "GRAIN: Custom") end
                draw_hud()
            end

            local function reset_param()
                util.set_shader_opts(pm.prefix, { [pm.key] = pm.choices and tostring(pm.def) or string.format(pm.fmt, pm.def) }, true)
                if pm.stem == "FilmGrain" and has_shader("FilmGrain") then mp.set_property_native("user-data/film-grain-tag", "GRAIN: Custom") end
                draw_hud()
            end

            table.insert(items, { idx = idx, label = pm.label, active = active, ratio = ratio, val_str = val_str })
                        local function toggle_param_shader()
                if has_shader(pm.stem) then
                    mp.set_property_native("glsl-shaders", shader_list_without({ pm.stem }))
                    if pm.stem == "FilmGrain" then mp.set_property_native("user-data/film-grain-tag", "OFF") end
                else
                    mp.commandv("change-list", "glsl-shaders", "append", pm.path)
                    if pm.stem == "FilmGrain" then mp.set_property_native("user-data/film-grain-tag", "GRAIN: Custom") end
                end
                draw_hud()
            end

            table.insert(rows, { activate = toggle_param_shader, adjust = step_param, reset = reset_param })
        end
        table.insert(right_entries, { title = grp.title, items = items })
    end

    nav_rows = rows
    selected_idx = math.max(1, math.min(#nav_rows, selected_idx))

    local hint = string.format("[%s/%s] Select   %s   [%s/%s] Adjust / Toggle   %s   [ENTER] Toggle / Apply   %s   [r] Reset Param   %s   [e / ESC] Close",
        SYM_UP, SYM_DOWN, SYM_BULLET, SYM_LEFT, SYM_PLAY, SYM_BULLET, SYM_BULLET, SYM_BULLET)

    glass.draw(overlay, draw_cfg, {
        d = d, scale = scale,
        title = "LIVE EFFECTS",
        subtitle = "Presets, Scalers & Real-Time GLSL Parameter Tuning",
        sections = {},
        width = 860,
        anchor = "top-center",
        header_gap = spacing.header_gap,
        bottom_pad = spacing.bottom_pad,
        pad_x = spacing.pad_x,
        block = {
            height = function() return max_block_h end,
            draw = function(ass, _, x1, x2, cur_y)
                local avail_w = (x2 - g.pad_x) - (x1 + g.pad_x)
                local col_gap = math.floor(28 * scale)
                local left_w = math.floor(avail_w * 0.44)
                local right_w = avail_w - left_w - col_gap
                local c1_x1 = x1 + g.pad_x
                local c1_x2 = c1_x1 + left_w
                local c2_x1 = c1_x2 + col_gap
                local c2_x2 = c2_x1 + right_w

                local function draw_row_hl(rx1, rx2, ry)
                    ass:new_event()
                    ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H48&}", draw_cfg.color_dark_box))
                    ass:pos(0, 0); ass:draw_start()
                    ass:round_rect_cw(rx1, ry - math.floor(2 * scale), rx2, ry + g.row_step - math.floor(3 * scale), 4 * scale)
                    ass:draw_stop()
                end

                -- Left Column: Presets + Quick Toggles
                local ly = cur_y
                glass.section_header(ass, draw_cfg, g, c1_x1 - g.pad_x, ly, "COMBINED PRESETS", draw_cfg.color_green)
                ly = ly + g.section_step
                for _, it in ipairs(left_entries.presets) do
                    local sel = (it.idx == selected_idx)
                    if sel then draw_row_hl(c1_x1, c1_x2, ly) end
                    ass:new_event()
                    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b%d\\fs%d\\c&H%s&\\bord0\\shad0}%s%s",
                        c1_x1 + g.indent_x, ly, draw_cfg.font_face, sel and 1 or 0, g.row_size,
                        sel and draw_cfg.color_white or draw_cfg.color_gray, sel and (SYM_PLAY .. " ") or "   ", it.name))
                    ass:new_event()
                    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b%d\\fs%d\\c&H%s&\\bord0\\shad0}%s",
                        c1_x2 - math.floor(6 * scale), ly + math.floor(1 * scale), draw_cfg.font_face, sel and 1 or 0,
                        math.floor(9.6 * scale), sel and draw_cfg.color_green or draw_cfg.color_gray, it.desc))
                    ly = ly + g.row_step
                end

                ly = ly + g.section_gap
                glass.section_header(ass, draw_cfg, g, c1_x1 - g.pad_x, ly, "QUICK TOGGLES", draw_cfg.color_green)
                ly = ly + g.section_step
                for _, it in ipairs(left_entries.toggles) do
                    local sel = (it.idx == selected_idx)
                    if sel then draw_row_hl(c1_x1, c1_x2, ly) end
                    ass:new_event()
                    ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b%d\\fs%d\\c&H%s&\\bord0\\shad0}%s%s",
                        c1_x1 + g.indent_x, ly, draw_cfg.font_face, (sel or it.on) and 1 or 0, g.row_size,
                        sel and draw_cfg.color_white or (it.on and draw_cfg.color_white or draw_cfg.color_gray),
                        sel and (SYM_PLAY .. " ") or "   ", it.label))
                    local tag = it.on and (SYM_ON .. " ON") or (SYM_OFF .. " OFF")
                    local tcol = it.on and draw_cfg.color_green or (sel and draw_cfg.color_cyan or draw_cfg.color_gray)
                    ass:new_event()
                    ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
                        c1_x2 - math.floor(6 * scale), ly + math.floor(1 * scale), draw_cfg.font_face, math.floor(10 * scale), tcol, tag))
                    ly = ly + g.row_step
                end

                -- Vertical column divider
                local vdiv_x = c1_x2 + math.floor(col_gap * 0.5)
                ass:new_event()
                ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HE0&}")
                ass:pos(0, 0); ass:draw_start(); ass:rect_cw(vdiv_x, cur_y, vdiv_x + 1, cur_y + math.max(left_h, right_h) - math.floor(6 * scale)); ass:draw_stop()

                -- Right Column: Live Parameter Sliders
                local ry = cur_y
                local slider_w = math.floor(110 * scale)
                local slider_h = math.max(4, math.floor(4.5 * scale))
                local val_pad  = math.floor(64 * scale)

                for g_idx, grp in ipairs(right_entries) do
                    glass.section_header(ass, draw_cfg, g, c2_x1 - g.pad_x, ry, grp.title, draw_cfg.color_green)
                    ry = ry + g.section_step
                    for _, it in ipairs(grp.items) do
                        local sel = (it.idx == selected_idx)
                        if sel then draw_row_hl(c2_x1, c2_x2, ry) end

                        local dot = it.active and SYM_ON or SYM_OFF
                        local dcol = it.active and draw_cfg.color_green or draw_cfg.color_gray
                        local lcol = sel and draw_cfg.color_white or (it.active and draw_cfg.color_white or draw_cfg.color_gray)
                        ass:new_event()
                        ass:append(string.format("{\\an7\\pos(%d,%d)\\fn%s\\b%d\\fs%d\\bord0\\shad0}{\\c&H%s&}%s {\\c&H%s&}%s%s",
                            c2_x1 + g.indent_x, ry, draw_cfg.font_face, (sel or it.active) and 1 or 0, g.row_size,
                            dcol, dot, lcol, sel and (SYM_PLAY .. " ") or "", it.label))

                        -- Slider track
                        local sx2 = c2_x2 - val_pad
                        local sx1 = sx2 - slider_w
                        local sy1 = ry + math.floor((g.row_step - slider_h) * 0.42)
                        local sy2 = sy1 + slider_h
                        ass:new_event()
                        ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H55&}", draw_cfg.color_dark_box))
                        ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sx1, sy1, sx2, sy2, 2 * scale); ass:draw_stop()

                        local fill_w = math.floor(slider_w * it.ratio)
                        local fcol = it.active and draw_cfg.color_green or (sel and draw_cfg.color_cyan or draw_cfg.color_gray)
                        if fill_w > 0 then
                            ass:new_event()
                            ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&\\alpha&H15&}", fcol))
                            ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(sx1, sy1, sx1 + fill_w, sy2, 2 * scale); ass:draw_stop()
                        end
                        if sel or it.active then
                            local kr = math.floor(3.2 * scale)
                            local kx = sx1 + fill_w
                            local ky = math.floor((sy1 + sy2) * 0.5)
                            ass:new_event()
                            ass:append(string.format("{\\an7\\bord0\\shad0\\c&H%s&}", draw_cfg.color_white))
                            ass:pos(0, 0); ass:draw_start(); ass:round_rect_cw(kx - kr, ky - kr, kx + kr, ky + kr, kr); ass:draw_stop()
                        end

                        ass:new_event()
                        ass:append(string.format("{\\an9\\pos(%d,%d)\\fn%s\\b1\\fs%d\\c&H%s&\\bord0\\shad0}%s",
                            c2_x2 - math.floor(6 * scale), ry + math.floor(1 * scale), draw_cfg.font_face, math.floor(10 * scale),
                            sel and draw_cfg.color_cyan or (it.active and draw_cfg.color_white or draw_cfg.color_gray), it.val_str))

                        ry = ry + g.row_step
                    end
                    if g_idx < #right_entries then ry = ry + g.section_gap end
                end

                -- Footer
                local bot_y = cur_y + math.max(left_h, right_h) + footer_gap
                ass:new_event()
                ass:append("{\\an7\\bord0\\shad0\\c&HFFFFFF&\\alpha&HD8&}")
                ass:pos(0, 0); ass:draw_start(); ass:rect_cw(c1_x1, bot_y, c2_x2, bot_y + 1); ass:draw_stop()
                ass:new_event()
                ass:append(string.format("{\\an8\\pos(%d,%d)\\fn%s\\b0\\fs%d\\c&H%s&\\bord0\\shad0}%s",
                    math.floor((x1 + x2) * 0.5), bot_y + 1 + footer_pad, draw_cfg.font_face, footer_fs, draw_cfg.color_gray, hint))
            end,
        },
    })
end

local BIND_KEYS = { "ESC", "e", "UP", "DOWN", "LEFT", "RIGHT", "WHEEL_UP", "WHEEL_DOWN", "ENTER", "KP_ENTER", "r" }

local function hide_hud()
    if not is_visible then return end
    is_visible = false
    mp.set_property_native("user-data/effects-hud-active", false)
    for _, k in ipairs(BIND_KEYS) do mp.remove_key_binding("effectshud_" .. k) end
    overlay:remove()
end

local function move_sel(delta)
    if #nav_rows == 0 then return end
    selected_idx = ((selected_idx - 1 + delta) % #nav_rows) + 1
    draw_hud()
end

local function show_hud()
    if is_visible then return end
    local vtrack = mp.get_property_native("current-tracks/video")
    if not vtrack or vtrack.albumart then
        toast("LIVE EFFECTS", "Not applicable for audio tracks", "yellow", 1.8)
        return
    end
    if mp.get_property_native("user-data/playlist-hud-active") then mp.commandv("script-message", "hide-playlist-hud") end
    if mp.get_property_native("user-data/keybinds-active") then mp.commandv("script-message", "hide-keybinds-hud") end
    is_visible = true
    mp.set_property_native("user-data/effects-hud-active", true)

    mp.add_forced_key_binding("ESC", "effectshud_ESC", hide_hud)
    mp.add_forced_key_binding("e", "effectshud_e", hide_hud)
    mp.add_forced_key_binding("UP", "effectshud_UP", function() move_sel(-1) end, { repeatable = true })
    mp.add_forced_key_binding("DOWN", "effectshud_DOWN", function() move_sel(1) end, { repeatable = true })
    mp.add_forced_key_binding("WHEEL_UP", "effectshud_WHEEL_UP", function() move_sel(-1) end)
    mp.add_forced_key_binding("WHEEL_DOWN", "effectshud_WHEEL_DOWN", function() move_sel(1) end)
    mp.add_forced_key_binding("LEFT", "effectshud_LEFT", function()
        local r = nav_rows[selected_idx]; if r and r.adjust then r.adjust(-1) end
    end, { repeatable = true })
    mp.add_forced_key_binding("RIGHT", "effectshud_RIGHT", function()
        local r = nav_rows[selected_idx]; if r and r.adjust then r.adjust(1) end
    end, { repeatable = true })
    mp.add_forced_key_binding("r", "effectshud_r", function()
        local r = nav_rows[selected_idx]; if r and r.reset then r.reset() end
    end)
    local function activate()
        local r = nav_rows[selected_idx]; if r and r.activate then r.activate() end
    end
    mp.add_forced_key_binding("ENTER", "effectshud_ENTER", activate)
    mp.add_forced_key_binding("KP_ENTER", "effectshud_KP_ENTER", activate)

    draw_hud()
end

local function toggle_hud()
    if is_visible then hide_hud() else show_hud() end
end

local refresh_if_open = util.coalesce(function() if is_visible then draw_hud() end end)
mp.observe_property("osd-dimensions", "native", refresh_if_open)
mp.observe_property("vf", "native", refresh_if_open)
mp.observe_property("glsl-shaders", "native", refresh_if_open)
mp.observe_property("deband", "bool", refresh_if_open)
mp.register_script_message("toggle-effects-hud", toggle_hud)
mp.register_script_message("hide-effects-hud", hide_hud)