-- =========================================================================
-- MPV CRT Controller (Physically-Tuned OLED Edition)
--   F6: CRT High-Res   (480p Sony PVM / Trinitron style, aperture grille, RGB)
--   F7: CRT Medium-Res (360-line 90s Shadow Mask CRT, balanced S-Video bleed)
--   F8: CRT Low-Res    (240p Consumer TV, slot mask, composite/RF bleed)
--
-- Changelog
-- 2026-11-27
-- - Added medium-res preset ("med") on F7 and reassigned low-res ("low") to F8.
-- - Tuned full CRT.glsl pipeline per preset: BeamMin/Max spot-size modulation,
--   MaskBloom, Ringing, Interlace, CRTGamma, EdgeShadow, BezelReflection,
--   and OLED-safe GlassTint black levels.
-- - Reused util.toast from suite-util.lua for suite consistency.
--
-- All three presets use scalers/CRT.glsl with different parameter sets.
-- Pressing another key switches preset; pressing the active key turns CRT off.
-- =========================================================================

local mp = require("mp")
package.path = ((debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)[/\\][^/\\]*$") or ".") .. "/../script-modules/?.lua;"
    .. (mp.command_native({ "expand-path", "~~/script-modules/?.lua" }) or "") .. ";" .. package.path
local util = require("suite-util")

local SHADER_PATH = "~~/scalers/CRT.glsl"
local toast = util.toast

local presets = {
    -- High-Res: Broadcast PVM / Trinitron (480p progressive, clean RGB, fine grille)
    hd = {
        name = "CRT High-Res (PVM)",
        opts = {
            ScanlineStrength = 0.88, BeamMin = 0.24, BeamMax = 0.54, MaxLines = 480,
            HRes = 0, HBlur = 0.35, ChromaBlur = 0.25, Ringing = 0.06, Interlace = 0.0,
            MaskType = 0, MaskStrength = 0.55, MaskBloom = 0.42, MaskPitch = 3.0,
            Convergence = 0.18, Bloom = 0.12, Curvature = 0.02, Corner = 0.025,
            EdgeShadow = 0.30, BezelReflection = 0.18, GlassTint = 0.002,
            AnalogNoise = 0.004, CRTGamma = 2.40, Vignette = 0.18, Brightness = 1.18,
        },
    },
    -- Medium-Res: 90s Shadow-Mask CRT / S-Video TV (360 lines, 640px bandwidth)
    med = {
        name = "CRT Medium-Res",
        opts = {
            ScanlineStrength = 0.92, BeamMin = 0.26, BeamMax = 0.58, MaxLines = 360,
            HRes = 640, HBlur = 0.60, ChromaBlur = 0.65, Ringing = 0.12, Interlace = 0.12,
            MaskType = 2, MaskStrength = 0.65, MaskBloom = 0.48, MaskPitch = 4.5,
            Convergence = 0.45, Bloom = 0.16, Curvature = 0.04, Corner = 0.04,
            EdgeShadow = 0.38, BezelReflection = 0.25, GlassTint = 0.005,
            AnalogNoise = 0.010, CRTGamma = 2.38, Vignette = 0.26, Brightness = 1.22,
        },
    },
    -- Low-Res: 80s/90s Consumer TV (240p, slot mask, composite/RF chroma bleed)
    low = {
        name = "CRT Low-Res (TV)",
        opts = {
            ScanlineStrength = 0.96, BeamMin = 0.28, BeamMax = 0.64, MaxLines = 240,
            HRes = 320, HBlur = 0.85, ChromaBlur = 1.10, Ringing = 0.18, Interlace = 0.0,
            MaskType = 1, MaskStrength = 0.72, MaskBloom = 0.55, MaskPitch = 6.0,
            Convergence = 0.85, Bloom = 0.22, Curvature = 0.06, Corner = 0.05,
            EdgeShadow = 0.45, BezelReflection = 0.32, GlassTint = 0.008,
            AnalogNoise = 0.016, CRTGamma = 2.42, Vignette = 0.34, Brightness = 1.26,
        },
    },
}

local mode = nil   -- "hd" | "med" | "low" | nil

local function crt_shader_active()
    for _, s in ipairs(mp.get_property_native("glsl-shaders") or {}) do
        if type(s) == "string" and s:find("CRT.glsl", 1, true) then return true end
    end
    return false
end

local function remove_crt()
    local out = {}
    for _, s in ipairs(mp.get_property_native("glsl-shaders") or {}) do
        if type(s) == "string" and s:match("%S") and not s:find("CRT.glsl", 1, true) then
            table.insert(out, s)
        end
    end
    mp.set_property_native("glsl-shaders", out)
end

mp.register_script_message("crt-toggle", function(variant)
    local preset = presets[variant]
    if not preset then return end
    local active = crt_shader_active()

    if active and mode == variant then
        remove_crt()
        mode = nil
        toast("CRT", "OFF", "yellow", 1.8)
        return
    end

    if not active then
        mp.commandv("change-list", "glsl-shaders", "append", SHADER_PATH)
    end
    util.set_shader_opts("CRT", preset.opts)
    mode = variant
    toast(preset.name, "ON", "green", 2.0)
end)

-- Keep state in sync when the shader is removed elsewhere (Master Reset, etc.)
mp.observe_property("glsl-shaders", "native", function()
    if mode and not crt_shader_active() then mode = nil end
end)