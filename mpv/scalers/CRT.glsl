// =========================================================================
// CRT Shader for MPV (vo=gpu-next / libplacebo)  -  hook: OUTPUT
//  - Linear-light horizontal analog filter + peaking (ringing) & Y/C chroma bleed
//  - Beam scanlines locked to source line count (capped by MaxLines), with
//    brightness-dependent thickness + optional 480i/576i interlacing
//  - Dynamic phosphor mask (aperture grille / slot / dot shadow mask) with
//    highlight phosphor bloom across interstitial gaps
//  - Dual-lobe rotated Vogel-disk glass bloom / halation (phosphor + thick glass)
//  - Radial RGB misconvergence (X+Y), CRT gamma curve, soft highlight roll-off,
//    3D Fresnel edge falloff, rounded bezel feather/shadow & inner bevel reflection,
//    unlit glass tint, subtle analog noise & anti-banding dither
// F6 / F7 (crt.lua) load two parameter presets (High-Res / Low-Res) for this shader.
// =========================================================================

//!PARAM ScanlineStrength
//!DESC Scanline depth (0 = none, 1 = full beam gaps)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.85

//!PARAM BeamMin
//!DESC Beam thickness on dark pixels (source-line units)
//!TYPE float
//!MINIMUM 0.15
//!MAXIMUM 0.8
0.27

//!PARAM BeamMax
//!DESC Beam thickness on bright pixels (source-line units)
//!TYPE float
//!MINIMUM 0.15
//!MAXIMUM 0.9
0.52

//!PARAM MaxLines
//!DESC Virtual scanline count cap (240 = low-res TV, 480 = NTSC, 576 = PAL)
//!TYPE float
//!MINIMUM 120.0
//!MAXIMUM 1080.0
480.0

//!PARAM HRes
//!DESC Virtual horizontal resolution cap in pixels (0 = source)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1920.0
0.0

//!PARAM HBlur
//!DESC Horizontal analog luma softness (virtual pixels)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 2.0
0.45

//!PARAM ChromaBlur
//!DESC Extra horizontal analog chroma bleed (virtual pixels)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 3.0
0.45

//!PARAM Ringing
//!DESC Analog video amplifier edge peaking / subtle overshoot
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.5
0.10

//!PARAM Interlace
//!DESC Subtle 480i/576i interlaced field shimmer (only above 300 lines)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.15

//!PARAM MaskType
//!DESC Phosphor mask: 0 = aperture grille, 1 = slot mask, 2 = shadow mask (dots)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 2.0
0.0

//!PARAM MaskStrength
//!DESC Phosphor mask intensity
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.55

//!PARAM MaskBloom
//!DESC Phosphor light bleed across mask gaps on bright highlights
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.8
0.38

//!PARAM MaskPitch
//!DESC RGB triad width in pixels at 1080p screen height
//!TYPE float
//!MINIMUM 2.0
//!MAXIMUM 12.0
3.0

//!PARAM Convergence
//!DESC Radial RGB misconvergence in pixels at 1080p (grows toward corners)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 3.0
0.25

//!PARAM Bloom
//!DESC Dual-lobe glass glow / halation around bright areas
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.14

//!PARAM Curvature
//!DESC Screen curvature (0 = flat)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.15
0.035

//!PARAM Corner
//!DESC Rounded screen corner radius (fraction of screen height)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.15
0.03

//!PARAM EdgeSoftness
//!DESC Soft fade width at screen edges (pixels at 1080p)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 40.0
14.0

//!PARAM EdgeShadow
//!DESC Inner bezel shadow / glass depth darkening near edges
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.38

//!PARAM BezelReflection
//!DESC Subtle light bounce on the inner dark bezel rim
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.25

//!PARAM GlassTint
//!DESC Unlit CRT phosphor glass base brightness & subtle sheen
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.05
0.012

//!PARAM AnalogNoise
//!DESC Subtle analog RF/signal grain inside the tube
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.05
0.010

//!PARAM CRTGamma
//!DESC Emulated CRT tube gamma (2.2 = neutral, 2.35-2.45 = authentic CRT)
//!TYPE float
//!MINIMUM 2.0
//!MAXIMUM 2.6
2.35

//!PARAM Vignette
//!DESC Corner darkening
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.25

//!PARAM Brightness
//!DESC Output brightness compensation
//!TYPE float
//!MINIMUM 0.5
//!MAXIMUM 2.0
1.18

//!HOOK OUTPUT
//!BIND HOOKED
//!DESC CRT

vec3 to_lin(vec3 c) { return pow(max(c, vec3(0.0)), vec3(CRTGamma)); }
vec3 to_gam(vec3 c) { return pow(max(c, vec3(0.0)), vec3(1.0 / 2.2)); }

// Bounds-safe linear sample weighted by highlights for dual-lobe glass bloom
vec3 safe_lin_hi(vec2 p) {
    if (p.x < 0.0 || p.x > 1.0 || p.y < 0.0 || p.y > 1.0) return vec3(0.0);
    vec3 lin = to_lin(HOOKED_tex(p).rgb);
    float hi = max(lin.r, max(lin.g, lin.b));
    return lin * (0.22 + 0.78 * hi);
}

// Soft highlight roll-off to preserve hue & prevent harsh RGB channel clipping
vec3 soft_clip(vec3 c) {
    float peak = max(c.r, max(c.g, c.b));
    float knee = 0.80;
    if (peak <= knee) return c;
    float headroom = 1.0 - knee;
    float d = peak - knee;
    float comp = knee + headroom * (d / (headroom + d));
    vec3 res = c * (comp / peak);
    float luma = dot(res, vec3(0.2126, 0.7152, 0.0722));
    float sat_mix = clamp((peak - 1.15) * 0.22, 0.0, 0.30);
    return mix(res, vec3(min(luma, 1.0)), sat_mix);
}

// Horizontally filtered sample in LINEAR light with radial RGB misconvergence,
// analog edge peaking (ringing), and separate luma/chroma bandwidth.
vec3 hsample_lin(vec2 uv, float hx, float hc, vec2 cv) {
    vec3 mid_g;
    if (dot(cv, cv) > 0.0) {
        mid_g = vec3(HOOKED_tex(uv - cv).r,
                     HOOKED_tex(uv).g,
                     HOOKED_tex(uv + cv).b);
    } else {
        mid_g = HOOKED_tex(uv).rgb;
    }
    vec3 mid = to_lin(mid_g);
    vec3 l1  = to_lin(HOOKED_tex(uv + vec2(-hx, 0.0)).rgb);
    vec3 r1  = to_lin(HOOKED_tex(uv + vec2( hx, 0.0)).rgb);
    vec3 sharp = mid * 0.5 + (l1 + r1) * 0.25;

    if (hc <= hx + 1e-6 && Ringing <= 0.0) return sharp;

    float r_tap = max(hc, hx * 2.0);
    vec3 l2 = to_lin(HOOKED_tex(uv + vec2(-r_tap, 0.0)).rgb);
    vec3 r2 = to_lin(HOOKED_tex(uv + vec2( r_tap, 0.0)).rgb);

    // Subtle analog overshoot / peaking before chroma separation
    if (Ringing > 0.0) {
        sharp = max(sharp + Ringing * (sharp - 0.5 * (l2 + r2)), vec3(0.0));
    }

    if (hc <= hx + 1e-6) return sharp;

    vec3 wide = mid * 0.4 + (l1 + r1) * 0.15 + (l2 + r2) * 0.15;
    vec3 luma_w = vec3(0.2126, 0.7152, 0.0722);
    float y_s = dot(sharp, luma_w);
    float y_w = dot(wide,  luma_w);
    return max(wide + vec3(y_s - y_w), vec3(0.0));
}

// One scanline's colour (linear light); averages two sub-samples when the source
// has more lines than the virtual scanline count (anti-aliased line decimation)
vec3 line_color(float x, float yc, float hx, float hc, vec2 cv, float vy) {
    vec3 a = hsample_lin(vec2(x, yc - vy), hx, hc, cv);
    if (vy > 0.0) {
        vec3 b = hsample_lin(vec2(x, yc + vy), hx, hc, cv);
        a = 0.5 * (a + b);
    }
    return a;
}

vec4 hook() {
    vec2 uv  = HOOKED_pos;
    vec2 scr = HOOKED_size;                       // video area in display pixels
    float sc = scr.y / 1080.0;                    // resolution-independent scale

    // ---- Screen curvature (spherical-cylindrical CRT dome) ----
    vec2 c = uv * 2.0 - 1.0;
    vec2 w = c;
    w.y *= 1.0 + Curvature * c.x * c.x;
    w.x *= 1.0 + 0.45 * Curvature * c.y * c.y;
    vec2 suv = w * 0.5 + 0.5;

    // ---- Rounded screen shape (signed distance in pixels) ----
    vec2 half_px = scr * 0.5;
    float rad = Corner * min(scr.x, scr.y);
    vec2 dq = abs(w * half_px) - (half_px - vec2(rad));
    float sdf = length(max(dq, vec2(0.0))) + min(max(dq.x, dq.y), 0.0) - rad;

    float feather = EdgeSoftness * sc;
    float glow_margin = (Bloom > 0.0 || BezelReflection > 0.0) ? (24.0 * sc) : (2.0 * sc);
    if (sdf > glow_margin) return vec4(0.0, 0.0, 0.0, 1.0);

    // Smooth edge feathering with a gentle tail into the dark bezel
    float shape;
    if (feather > 0.5) {
        float t_edge = smoothstep(1.5 * sc, -feather, sdf);
        shape = mix(t_edge, t_edge * t_edge, 0.45);
    } else {
        shape = 1.0 - smoothstep(-1.0, 1.0, sdf);
    }

    // Inner bezel ambient shadow + grazing-angle glass Fresnel attenuation
    float bezel_ao = 1.0;
    if (EdgeShadow > 0.0) {
        float shadow_w = max(feather * 2.8, 26.0 * sc);
        float ao_t = smoothstep(0.0, -shadow_w, sdf);
        float ao_curve = mix(ao_t, ao_t * (2.0 - ao_t), 0.5);
        bezel_ao = mix(1.0 - EdgeShadow * 0.65, 1.0, ao_curve);
    }
    float fresnel = 1.0 - clamp(dot(c, c) * Curvature * 0.9, 0.0, 0.14);

    vec3 col = vec3(0.0);

    if (shape > 0.0) {
        // ---- Virtual raster (lines / columns) ----
        float lines  = max(min(input_size.y, MaxLines), 1.0);
        float cols   = (HRes > 0.5) ? min(input_size.x, HRes) : input_size.x;
        float hx     = HBlur / max(cols, 1.0);
        float hc     = max(hx, (HBlur + ChromaBlur) / max(cols, 1.0));
        float r_edge = 0.25 + 0.75 * clamp(length(c) * 0.7071, 0.0, 1.0);
        vec2 cv      = Convergence * sc * r_edge * vec2(1.0, 0.6 * c.y) * HOOKED_pt;
        float vy     = (input_size.y > lines * 1.5) ? 0.22 / lines : 0.0;

        float ys   = suv.y * lines;
        float base = floor(ys);

        // ---- Beam: 3 neighbouring scanlines with brightness-dependent thickness ----
        vec3 beam = vec3(0.0);
        for (int k = -1; k <= 1; k++) {
            float L  = base + float(k);
            float yc = clamp((L + 0.5) / lines, 0.0, 1.0);
            vec3 lin = line_color(suv.x, yc, hx, hc, cv, vy);
            float lum   = dot(lin, vec3(0.2126, 0.7152, 0.0722));
            float sigma = mix(BeamMin, BeamMax, sqrt(clamp(lum, 0.0, 1.0)));
            float d  = ys - (L + 0.5);
            float wt = exp(-0.5 * d * d / (sigma * sigma)) / (sigma * 2.5066);
            float field = mod(L + float(frame), 2.0);
            float ilace = (lines > 300.0 && Interlace > 0.0) ? (1.0 - Interlace * 0.22 * field) : 1.0;
            beam += lin * wt * ilace;
        }

        // Fade scanlines out when there are too few display pixels per virtual line
        float line_fade = smoothstep(1.8, 3.2, scr.y / lines);
        float scan_mix  = ScanlineStrength * line_fade;
        if (scan_mix < 0.999) {
            vec3 plain = hsample_lin(suv, hx, hc, cv);
            col = mix(plain, beam, scan_mix);
        } else {
            col = beam;
        }

        // ---- Phosphor mask with brightness-dependent phosphor bloom ----
        float pitch = max(MaskPitch * sc, 1.0);
        float px = uv.x * scr.x;
        float t  = px / pitch;
        vec3 mask;

        if (MaskType < 1.5) {
            float dr = abs(fract(t - 1.0 / 6.0 + 0.5) - 0.5) / 0.16;
            float dg = abs(fract(t - 3.0 / 6.0 + 0.5) - 0.5) / 0.16;
            float db = abs(fract(t - 5.0 / 6.0 + 0.5) - 0.5) / 0.16;
            mask = vec3(exp(-0.5 * dr * dr),
                        exp(-0.5 * dg * dg),
                        exp(-0.5 * db * db)) * 2.49;

            if (MaskType > 0.5) {
                // Slot mask: stripe columns broken by dark gaps, staggered by half a cell
                float slot_h = pitch * 2.2;
                float ty = (uv.y * scr.y) / slot_h + 0.5 * mod(floor(t), 2.0);
                float f  = fract(ty);
                float gap = smoothstep(0.0, 0.07, f) * smoothstep(0.0, 0.07, 1.0 - f);
                mask *= mix(0.25, 1.0, gap) * 1.1;
            }
        } else {
            // Delta / dot shadow mask: staggered hexagonal RGB dot triads
            float row_h = pitch * 0.866;
            float row   = floor((uv.y * scr.y) / row_h);
            float tx    = t + 0.5 * mod(row, 2.0);
            float ty    = fract((uv.y * scr.y) / row_h) - 0.5;
            float dr    = abs(fract(tx - 1.0 / 6.0 + 0.5) - 0.5) / 0.17;
            float dg    = abs(fract(tx - 3.0 / 6.0 + 0.5) - 0.5) / 0.17;
            float db    = abs(fract(tx - 5.0 / 6.0 + 0.5) - 0.5) / 0.17;
            float sy    = ty / 0.28;
            float sy2   = sy * sy;
            mask = vec3(exp(-0.5 * (dr * dr + sy2)),
                        exp(-0.5 * (dg * dg + sy2)),
                        exp(-0.5 * (db * db + sy2))) * 3.5;
        }

        float mask_fade = smoothstep(1.5, 3.0, pitch);
        float col_lum   = dot(col, vec3(0.2126, 0.7152, 0.0722));
        float dyn_mask  = MaskStrength * mask_fade * (1.0 - MaskBloom * smoothstep(0.30, 1.10, col_lum));
        col *= mix(vec3(1.0), mask, dyn_mask);

        // ---- Unlit phosphor glass base + subtle curved glass reflection ----
        if (GlassTint > 0.0) {
            float sheen = 1.0 + 0.40 * max(0.0, 1.0 - length(c - vec2(-0.55, -0.55)));
            col += to_lin(vec3(0.92, 1.0, 0.94) * GlassTint * sheen);
        }

        // ---- Vignette, Fresnel, inner bezel shadow, brightness, screen shape ----
        col *= (1.0 - Vignette * dot(c, c) * 0.35) * fresnel * bezel_ao * Brightness * shape;
    }

    // Interleaved gradient noise (rotation for bloom + dither)
    float fmod = mod(float(frame), 64.0);
    float ign  = fract(52.9829189 * fract(dot(uv * scr + vec2(fmod * 0.618),
                                              vec2(0.06711056, 0.00583715))));

    // ---- Dual-lobe Vogel-disk glass bloom / halation + inner bezel bounce ----
    if (Bloom > 0.0 || BezelReflection > 0.0) {
        float ang0 = ign * 6.2831853;
        vec3 g_sum = vec3(0.0);
        float w_sum = 0.0;
        float max_r = 22.0 * sc;
        for (int i = 0; i < 24; i++) {
            float fi = float(i);
            float r_frac = pow((fi + 0.5) / 24.0, 0.75);
            float theta = fi * 2.3999632 + ang0;
            vec2 off = vec2(cos(theta), sin(theta)) * (r_frac * max_r) * HOOKED_pt;
            float wt = 0.65 * exp(-9.0 * r_frac * r_frac) + 0.35 * exp(-1.8 * r_frac * r_frac);
            g_sum += safe_lin_hi(suv + off) * wt;
            w_sum += wt;
        }
        vec3 glow = g_sum / w_sum;

        if (Bloom > 0.0) {
            float glow_fade = smoothstep(glow_margin, -2.0 * sc, sdf);
            if (sdf > 0.0) glow_fade *= glow_fade;
            col += Bloom * glow * 1.45 * Brightness * glow_fade;
        }

        if (BezelReflection > 0.0 && sdf > -2.0 * sc) {
            float rim_in  = smoothstep(-2.0 * sc, 2.5 * sc, sdf);
            float rim_out = smoothstep(glow_margin, 3.0 * sc, sdf);
            float rim = rim_in * rim_out;
            float b_d = (sdf - 2.5 * sc) / (2.0 * sc);
            float bevel = exp(-b_d * b_d);
            col += glow * BezelReflection * (0.28 * rim + 0.14 * bevel) * Brightness;
        }
    }

    // ---- Soft highlight roll-off, gamma encode, analog grain & 8-bit dither ----
    vec3 gam = to_gam(soft_clip(col));

    if (AnalogNoise > 0.0 && shape > 0.0) {
        float ign2 = fract(52.9829189 * fract(dot(uv * scr + vec2(17.3, 31.7) + vec2(fmod * 1.37),
                                                  vec2(0.06711056, 0.00583715))));
        gam += (ign2 - 0.5) * AnalogNoise * shape;
    }

    gam += (ign - 0.5) / 255.0;

    return vec4(clamp(gam, 0.0, 1.0), 1.0);
}