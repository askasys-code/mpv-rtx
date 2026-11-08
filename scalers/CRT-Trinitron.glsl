// =========================================================================
// CRT Trinitron Shader for MPV (vo=gpu-next / libplacebo)  -  hook: OUTPUT
//  - Beam scanlines locked to the source line count (capped by MaxLines), beam
//    thickness grows with brightness like a real electron beam
//  - Aperture grille: vertical RGB phosphor stripes (no shadow-mask dots)
//  - Trinitron damper wires: two faint horizontal lines at 1/3 and 2/3 height
//  - Analog horizontal softness, cylindrical screen curvature, vignette
//  - Effect fades out automatically when there are too few display pixels per
//    source line (avoids moire), so it is meant for low-res content upscaled
// Tweak the PARAM defaults below to taste.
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
0.46

//!PARAM MaxLines
//!DESC Virtual scanline count cap (480 = NTSC, 576 = PAL). Taller sources are treated as this many lines
//!TYPE float
//!MINIMUM 120.0
//!MAXIMUM 1080.0
480.0

//!PARAM MaskStrength
//!DESC Aperture grille (RGB stripes) intensity
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.55

//!PARAM MaskPitch
//!DESC RGB triad width in pixels at 1080p screen height
//!TYPE float
//!MINIMUM 2.0
//!MAXIMUM 8.0
3.0

//!PARAM HBlur
//!DESC Horizontal analog softness (source pixels)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.5
0.45

//!PARAM Curvature
//!DESC Cylindrical screen curvature (0 = flat)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.15
0.03

//!PARAM Vignette
//!DESC Corner darkening
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.25

//!PARAM DamperWires
//!DESC Trinitron damper wire shadows (0 = off)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.15

//!PARAM Brightness
//!DESC Output brightness compensation
//!TYPE float
//!MINIMUM 0.5
//!MAXIMUM 2.0
1.15

//!HOOK OUTPUT
//!BIND HOOKED
//!DESC CRT Trinitron

const float GAMMA = 2.2;

vec3 to_lin(vec3 c) { return pow(max(c, vec3(0.0)), vec3(GAMMA)); }
vec3 to_gam(vec3 c) { return pow(max(c, vec3(0.0)), vec3(1.0 / GAMMA)); }

// Horizontally softened sample (3 taps) in gamma space
vec3 hsample(vec2 uv, float hx) {
    vec3 c  = HOOKED_tex(uv).rgb * 0.5;
    c += HOOKED_tex(uv + vec2(-hx, 0.0)).rgb * 0.25;
    c += HOOKED_tex(uv + vec2( hx, 0.0)).rgb * 0.25;
    return c;
}

vec4 hook() {
    vec2 uv  = HOOKED_pos;
    vec2 scr = HOOKED_size;                       // video area in display pixels
    float sc = scr.y / 1080.0;                    // resolution-independent scale

    // ---- Cylindrical curvature (bows mostly along the horizontal axis) ----
    vec2 c = uv * 2.0 - 1.0;
    vec2 w = c;
    w.y *= 1.0 + Curvature * c.x * c.x;
    w.x *= 1.0 + 0.3 * Curvature * c.y * c.y;
    vec2 suv = w * 0.5 + 0.5;
    float edge = smoothstep(1.0, 0.985, max(abs(w.x), abs(w.y)));

    // ---- Virtual scanlines locked to the source ----
    float lines = max(min(input_size.y, MaxLines), 1.0);
    float ys    = suv.y * lines;
    float base  = floor(ys);
    float hx    = HBlur / max(input_size.x, 1.0);

    vec3 plain = to_lin(hsample(suv, hx));

    vec3 beam = vec3(0.0);
    for (int k = -1; k <= 1; k++) {
        float L  = base + float(k);
        float yc = clamp((L + 0.5) / lines, 0.0, 1.0);
        vec3 lin = to_lin(hsample(vec2(suv.x, yc), hx));
        float lum   = dot(lin, vec3(0.2126, 0.7152, 0.0722));
        float sigma = mix(BeamMin, BeamMax, sqrt(clamp(lum, 0.0, 1.0)));
        float d = ys - (L + 0.5);
        float wt = exp(-0.5 * d * d / (sigma * sigma)) / (sigma * 2.5066);
        beam += lin * wt;
    }

    // Fade scanlines out when there are too few display pixels per source line
    float line_fade = smoothstep(1.8, 3.2, scr.y / lines);
    vec3 col = mix(plain, beam, ScanlineStrength * line_fade);

    // ---- Aperture grille (vertical RGB stripes) ----
    float pitch = max(MaskPitch * sc, 1.0);
    float t = (uv.x * scr.x) / pitch;
    vec3 mask;
    float dr = abs(fract(t - 1.0 / 6.0 + 0.5) - 0.5);
    float dg = abs(fract(t - 3.0 / 6.0 + 0.5) - 0.5);
    float db = abs(fract(t - 5.0 / 6.0 + 0.5) - 0.5);
    mask = vec3(exp(-0.5 * pow(dr / 0.16, 2.0)),
                exp(-0.5 * pow(dg / 0.16, 2.0)),
                exp(-0.5 * pow(db / 0.16, 2.0))) * 2.49;   // normalised to mean ~1
    float mask_fade = smoothstep(1.5, 3.0, pitch);
    col *= mix(vec3(1.0), mask, MaskStrength * mask_fade);

    // ---- Trinitron damper wires (thirds of the screen height) ----
    float wire_w = max(0.9 * sc, 0.6);
    float dw1 = abs(uv.y - 1.0 / 3.0) * scr.y;
    float dw2 = abs(uv.y - 2.0 / 3.0) * scr.y;
    float wires = exp(-0.5 * pow(dw1 / wire_w, 2.0)) + exp(-0.5 * pow(dw2 / wire_w, 2.0));
    col *= 1.0 - DamperWires * clamp(wires, 0.0, 1.0);

    // ---- Vignette, brightness, screen edge ----
    col *= 1.0 - Vignette * dot(c, c) * 0.35;
    col *= Brightness * edge;

    return vec4(clamp(to_gam(col), 0.0, 1.0), 1.0);
}
