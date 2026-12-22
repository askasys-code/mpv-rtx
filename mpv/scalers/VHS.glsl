// =========================================================================
// Authentic Aged VHS Tape Shader for MPV (vo=gpu-next / libplacebo) - MAIN
//  - NTSC YIQ separation: ~240 TVL luma + narrow ~40 TVL chroma + Y/C lag
//  - 1H vertical chroma droop, playback EQ overshoot & subtle RF ghost echo
//  - Low-frequency analog I/Q chroma blotch noise + horizontal RF luma snow
//  - Worn edges on all 4 sides:
//      * Top: tape-tension flagging bend + subtle top-line RF fraying
//      * Bottom: jagged helical head-switching tear & noise strip
//      * Left & Right: sync-locked ragged horizontal blanking margins
//  - Rare, thin 1-line oxide dropout specks (DOC comets, adjustable)
//
// Changelog
// 2026-11-28
// - Removed intermittent rolling tracking glitch bars.
// - Added authentic worn edges on top (tension flagging + fraying) and
//   left/right (sync-locked ragged blanking margins).
// - Added low-frequency YIQ chroma noise, subtle RF ghost echo, and thin
//   natural oxide dropout specks.
// =========================================================================

//!PARAM TapeWear
//!DESC Overall tape age & wear (edges, flicker, chroma drift & contrast)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.65

//!PARAM LumaSoftness
//!DESC Horizontal luma bandwidth limit & playback EQ softness
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 2.0
1.10

//!PARAM ChromaBleed
//!DESC Heavy horizontal & 1H vertical VHS chroma bleed
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 3.0
2.20

//!PARAM ChromaShift
//!DESC Horizontal Y/C chroma lag in virtual VHS pixels
//!TYPE float
//!MINIMUM -5.0
//!MAXIMUM 5.0
1.60

//!PARAM TapeJitter
//!DESC Line-by-line horizontal time-base wobble & top flagging (px at 1080p)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 3.0
0.90

//!PARAM HeadSwitch
//!DESC Bottom helical head-switching tear & noise strip intensity
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.85

//!PARAM Dropouts
//!DESC Rare thin 1-line oxide dropout specks (0 = off)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.40

//!PARAM TapeNoise
//!DESC Horizontal RF luma snow & analog chroma noise intensity
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.10
0.025

//!HOOK MAIN
//!BIND HOOKED
//!DESC Authentic Aged VHS

float hash11(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Smooth 1D horizontal value noise for organic analog chroma blotches
float hnoise(float x, float row, float seed) {
	float i = floor(x);
	float f = fract(x);
	float u = f * f * (3.0 - 2.0 * f);
	float a = hash12(vec2(i, row + seed));
	float b = hash12(vec2(i + 1.0, row + seed));
	return mix(a, b, u) * 2.0 - 1.0;
}

vec3 rgb_to_yiq(vec3 c) {
	return vec3(
		dot(c, vec3(0.2990,  0.5870,  0.1140)),
		dot(c, vec3(0.5959, -0.2746, -0.3213)),
		dot(c, vec3(0.2115, -0.5227,  0.3112))
	);
}

vec3 yiq_to_rgb(vec3 yiq) {
	return vec3(
		dot(yiq, vec3(1.0,  0.9563,  0.6210)),
		dot(yiq, vec3(1.0, -0.2721, -0.6474)),
		dot(yiq, vec3(1.0, -1.1070,  1.7046))
	);
}

vec4 hook() {
	vec2 uv = HOOKED_pos;
	float sc = HOOKED_size.y / 1080.0;
	float fmod = mod(float(frame), 4096.0);

	// Virtual 480-line VHS raster
	float vline = floor(uv.y * 480.0);
	float wear = 0.35 + 1.05 * TapeWear;

	// ---- 1. Top-edge tension flagging & fraying ----
	float top_flag = exp(-uv.y * 24.0)
	               * (sin(fmod * 0.21) * 0.55 + sin(fmod * 0.53 + 1.2) * 0.25 + (hash11(fmod * 0.37) - 0.5) * 0.40)
	               * 4.5 * wear;
	float top_zone = 1.0 - smoothstep(0.0, 5.0 + 3.0 * TapeWear, vline);
	float top_tear = top_zone * (hash12(vec2(vline * 2.7, fmod)) - 0.5) * 6.0 * wear;
	float top_snow = top_zone * max(0.0, hash12(vec2(floor(uv.x * 260.0), vline + fmod * 5.0)) - 0.62) * 0.38 * wear;

	// ---- 2. Line-by-line horizontal time-base sync wobble ----
	float wave = sin(uv.y * 19.0 + fmod * 0.31) * 0.45 + sin(uv.y * 53.0 - fmod * 0.17) * 0.25;
	float line_rnd = (hash12(vec2(vline, fmod)) - 0.5) * 0.80;
	float jit_x = ((wave + line_rnd) * TapeJitter * wear + top_flag + top_tear) * sc * HOOKED_pt.x;

	// ---- 3. Bottom helical head-switching tear & noise strip ----
	float hs_start = 472.0 - 3.5 * TapeWear;
	float hs_zone = smoothstep(hs_start, 479.0, vline);
	float hs_tear = 0.0;
	float hs_snow = 0.0;
	if (HeadSwitch > 0.0 && hs_zone > 0.0) {
		float tear_hash = hash12(vec2(vline * 3.1, fmod)) - 0.30;
		hs_tear = hs_zone * tear_hash * (16.0 * sc) * HeadSwitch * wear * HOOKED_pt.x;
		float hs_speck = hash12(vec2(floor(uv.x * 200.0), vline + fmod * 7.0));
		hs_snow = hs_zone * max(0.0, hs_speck - 0.52) * 0.60 * HeadSwitch;
	}

	float raw_x = uv.x + jit_x + hs_tear;
	vec2 suv = clamp(vec2(raw_x, uv.y), 0.5 * HOOKED_pt, 1.0 - 0.5 * HOOKED_pt);

	// ---- 4. Asymmetric Y/C VHS bandwidth, VCR EQ halo & RF ghost echo ----
	float y_step = (0.45 + 0.65 * LumaSoftness) / 320.0;
	float c_step = (1.15 + 1.85 * ChromaBleed) / 320.0;
	float c_droop = 1.5 * sc * HOOKED_pt.y;
	vec2 c_uv = clamp(vec2(suv.x - ChromaShift / 320.0, suv.y), 0.5 * HOOKED_pt, 1.0 - 0.5 * HOOKED_pt);

	float y0   = rgb_to_yiq(HOOKED_tex(suv).rgb).x;
	float y_l1 = rgb_to_yiq(HOOKED_tex(vec2(max(suv.x - y_step, 0.0), suv.y)).rgb).x;
	float y_r1 = rgb_to_yiq(HOOKED_tex(vec2(min(suv.x + y_step, 1.0), suv.y)).rgb).x;
	float y_l2 = rgb_to_yiq(HOOKED_tex(vec2(max(suv.x - 2.3 * y_step, 0.0), suv.y)).rgb).x;
	float y_r2 = rgb_to_yiq(HOOKED_tex(vec2(min(suv.x + 2.3 * y_step, 1.0), suv.y)).rgb).x;
	float y_echo = rgb_to_yiq(HOOKED_tex(vec2(max(suv.x - 6.0 / 320.0, 0.0), suv.y)).rgb).x;

	float y_soft = y0 * 0.44 + y_l1 * 0.24 + y_r1 * 0.22 + y_r2 * 0.10;
	float y_eq   = 0.18 * (y0 - y_l1) + 0.08 * (y_soft - 0.5 * (y_l2 + y_r2));
	float y_out  = max(y_soft + y_eq + 0.045 * (y_echo - y_soft), 0.0);

	// Heavily low-passed I/Q chroma + slight 1H vertical droop
	vec2 iq_sum = vec2(0.0);
	float iq_w = 0.0;
	for (int k = -4; k <= 4; k++) {
		float fk = float(k);
		float wt = exp(-0.16 * fk * fk);
		float sx = clamp(c_uv.x + fk * c_step, 0.0, 1.0);
		vec2 iq_cur  = rgb_to_yiq(HOOKED_tex(vec2(sx, c_uv.y)).rgb).yz;
		vec2 iq_prev = rgb_to_yiq(HOOKED_tex(vec2(sx, max(c_uv.y - c_droop, 0.0))).rgb).yz;
		iq_sum += mix(iq_cur, iq_prev, 0.25) * wt;
		iq_w += wt;
	}
	vec2 iq_out = (iq_sum / iq_w) * (1.03 + 0.05 * TapeWear);

	// Subtle line-by-line chroma phase shimmer & low-frequency analog color noise
	float line_phase = (hash12(vec2(vline * 2.3, fmod)) - 0.5) * 0.13 * TapeWear;
	float cs = cos(line_phase), sn = sin(line_phase);
	iq_out = vec2(iq_out.x * cs - iq_out.y * sn, iq_out.x * sn + iq_out.y * cs);

	if (TapeNoise > 0.0) {
		float cn_i = hnoise(uv.x * 38.0, vline, fmod * 1.7);
		float cn_q = hnoise(uv.x * 34.0 + 19.3, vline, fmod * 2.3);
		iq_out += vec2(cn_i, cn_q) * (TapeNoise * 1.35 * wear);
	}

	vec3 rgb = yiq_to_rgb(vec3(y_out, iq_out));

	// ---- 5. Subtle 1-line oxide dropout micro-specks ----
	if (Dropouts > 0.0 && TapeWear > 0.0) {
		float row_seed = hash12(vec2(vline + 17.0, fmod));
		float prob = (0.0020 + 0.0040 * TapeWear) * Dropouts;
		if (row_seed > (1.0 - prob)) {
			float seg_start = hash12(vec2(vline * 5.7, fmod + 3.0)) * 0.90;
			float seg_len   = 0.015 + 0.055 * hash12(vec2(vline * 9.1, fmod + 7.0));
			float d = uv.x - seg_start;
			if (d >= 0.0 && d <= seg_len) {
				float norm_d = d / seg_len;
				float spike = exp(-norm_d * 6.5) * 0.65;
				float tail  = -smoothstep(0.18, 0.45, norm_d) * (1.0 - norm_d) * 0.32;
				rgb = clamp(rgb + vec3(spike + tail), 0.0, 1.0);
			}
		}
	}

	// ---- 6. Horizontal RF magnetic tape grain & aged oxide response ----
	if (TapeNoise > 0.0) {
		float streak = hash12(vec2(floor(uv.x * 210.0), vline + fmod * 13.0)) - 0.5;
		float fine   = hash12(vec2(floor(uv.x * 640.0), vline + fmod * 29.0)) - 0.5;
		float snow   = (0.72 * streak + 0.28 * fine) * TapeNoise * wear;
		float luma_mask = smoothstep(0.0, 0.04, y_out);
		rgb += snow * (0.25 + 0.75 * luma_mask);
	}

	// Gentle magnetic highlight roll-off + frame exposure breathing + aged black floor
	float flicker = 1.0 + (hash11(fmod * 1.37) - 0.5) * 0.022 * TapeWear;
	rgb *= flicker;
	rgb = mix(rgb, rgb * vec3(0.97, 0.96, 0.98) + vec3(0.007, 0.005, 0.009), 0.42 * TapeWear);

	rgb += top_snow + hs_snow;

	// ---- 7. Worn analog blanking edges on all 4 sides ----
	float side_w = (3.5 + 4.0 * TapeWear) * sc * HOOKED_pt.x;
	float edge_l = smoothstep(-0.5 * HOOKED_pt.x, side_w, raw_x);
	float edge_r = smoothstep(1.0 + 0.5 * HOOKED_pt.x, 1.0 - side_w, raw_x);
	float edge_t = smoothstep(0.0, (2.0 + 2.5 * TapeWear) * sc * HOOKED_pt.y, uv.y);
	float edge_b = smoothstep(1.0, 1.0 - (2.0 + 2.0 * TapeWear) * sc * HOOKED_pt.y, uv.y);

	// Slight edge oxide darkening near left/right worn tape margins
	float edge_fade = mix(1.0 - 0.18 * TapeWear, 1.0, smoothstep(0.0, 0.035, uv.x) * smoothstep(1.0, 0.965, uv.x));
	rgb *= edge_l * edge_r * edge_t * edge_b * edge_fade;

	return vec4(clamp(rgb, 0.0, 1.0), 1.0);
}