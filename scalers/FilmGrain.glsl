// =========================================================================
// Film Grain Shader for MPV (vo=gpu-next / libplacebo)
// Organic, clumpy, resolution-independent grain with density-dependent response
//  - Multi-octave smooth noise (fine crystals + dye clouds + soft blotches),
//    not white pixel noise: looks like real emulsion, not digital static
//  - Grain size is tied to frame height (1080p reference): same look at any
//    source resolution or after upscaling (append this shader AFTER scalers)
//  - New independent grain pattern on every source frame (uses `random`)
//  - Strongest in mid-tones/shadows, rolls off in highlights, true blacks stay black
//  - Subtle coloured dye grain + optional per-frame exposure flicker
// =========================================================================

//!PARAM GrainStrength
//!DESC Grain intensity (std-dev in display signal units)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.3
0.055

//!PARAM GrainSize
//!DESC Grain size in pixels at 1080p frame height (typical 1.6-2.6)
//!TYPE float
//!MINIMUM 0.5
//!MAXIMUM 5.0
1.9

//!PARAM GrainColorRatio
//!DESC Coloured dye grain vs monochrome silver grain (0 = mono, 1 = full colour)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.28

//!PARAM Flicker
//!DESC Per-frame exposure flicker amount (projector/camera shutter instability)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.05
0.0

//!PARAM HdrMode
//!DESC HDR/PQ BT.2020 tuning (0 = SDR BT.709, 1 = PQ HDR / RTX True HDR)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!HOOK MAIN
//!BIND HOOKED
//!DESC Film Grain

float h12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Smooth value noise in [-1, 1]; `seed` picks a fresh lattice each frame
float vnoise(vec2 p, vec2 seed) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = h12(i + seed);
    float b = h12(i + vec2(1.0, 0.0) + seed);
    float c = h12(i + vec2(0.0, 1.0) + seed);
    float d = h12(i + vec2(1.0, 1.0) + seed);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 2.0 - 1.0;
}

const mat2 ROT1 = mat2(0.8387, -0.5446, 0.5446, 0.8387);   // ~33 deg
const mat2 ROT2 = mat2(0.9553,  0.2955, -0.2955, 0.9553);  // ~-17 deg
const float NORM = 4.2;                                     // brings std-dev to ~1

// Full grain field: fine crystals + mid clumps + large dye-cloud blotches
float grain_full(vec2 p, vec2 seed) {
    float f1 = vnoise(p, seed);
    float f2 = vnoise(ROT1 * p * 0.47 + 19.7, seed + 41.3);
    float f3 = vnoise(ROT2 * p * 0.21 + 53.1, seed + 97.9);
    return clamp((0.52 * f1 + 0.32 * f2 + 0.16 * f3) * NORM, -3.0, 3.0);
}

// Cheaper field for the coloured component
float grain_chroma(vec2 p, vec2 seed) {
    float f1 = vnoise(p * 0.85, seed);
    float f2 = vnoise(ROT1 * p * 0.40 + 7.3, seed + 23.9);
    return clamp((0.65 * f1 + 0.35 * f2) * NORM, -3.0, 3.0);
}

vec4 hook() {
    vec4 color = HOOKED_tex(HOOKED_pos);

    float is_hdr = (HdrMode > 0.5) ? 1.0 : 0.0;
    vec3 luma_w = mix(vec3(0.2126, 0.7152, 0.0722), vec3(0.2627, 0.6780, 0.0593), is_hdr);
    float luma = dot(color.rgb, luma_w);

    // Grain coordinates: pixels normalised to 1080p frame height, in grain-size units
    vec2 px = HOOKED_pos * HOOKED_size * (1080.0 / HOOKED_size.y);
    vec2 p  = px / max(GrainSize, 0.1);

    // Per-frame lattice seeds (fresh, uncorrelated grain every source frame)
    vec2 s0 = vec2(random * 913.7,  random * 571.3);
    vec2 sr = s0 + vec2(131.9,  47.3);
    vec2 sg = s0 + vec2(263.1, 211.7);
    vec2 sb = s0 + vec2(401.7, 359.9);

    float mono = grain_full(p, s0);
    vec3  chroma = vec3(grain_chroma(p, sr), grain_chroma(p, sg), grain_chroma(p, sb));

    float base_r = clamp(GrainColorRatio, 0.0, 1.0);
    // Wide-gamut BT.2020 PQ turns uncorrelated RGB noise into vivid color speckles.
    float r = mix(base_r, base_r * 0.25, is_hdr);
    vec3 g = mix(vec3(mono), chroma, r) / sqrt((1.0 - r) * (1.0 - r) + r * r);

    // Density-dependent response: strongest in mid-tones/shadows, compressed highlights,
    // true black untouched (OLED safe); adjusted curve and amplitude for PQ code values
    float black = smoothstep(0.0, 0.05, luma);
    float mid_c = mix(0.40, 0.35, is_hdr);
    float mid_w = mix(0.38, 0.28, is_hdr);
    float mid   = exp(-pow((luma - mid_c) / mid_w, 2.0));
    float hi_sdr = 1.0 - 0.45 * smoothstep(0.80, 1.0, luma);
    float hi_hdr = 1.0 - 0.65 * smoothstep(0.55, 0.85, luma);
    float hi    = mix(hi_sdr, hi_hdr, is_hdr);
    float hdr_amp = mix(1.0, 0.55, is_hdr);
    float amp   = black * (0.45 + 0.55 * mid) * hi * hdr_amp;

    // Resolution compensation: sharper / upscaled frames (e.g. 2160p) make grain look
    // stronger, so intensity is reduced as the frame gets taller than 1080p
    float res_comp = 1.0 / pow(max(HOOKED_size.y / 1080.0, 1.0), 0.75);

    color.rgb += g * GrainStrength * amp * res_comp;

    // Optional exposure flicker (one value per frame)
    color.rgb *= 1.0 + Flicker * (random * 2.0 - 1.0);

    color.rgb = clamp(color.rgb, 0.0, 1.0);
    return color;
}
