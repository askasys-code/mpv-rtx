// =========================================================================
// Handheld Dot-Matrix LCD Shader for MPV (vo=gpu-next / libplacebo) - OUTPUT
//  - Virtual LCD pixel grid locked to source height (capped by VirtualLines)
//  - Physical TFT black-matrix subpixel triads (R | G | B) with rounded cell
//    apertures, inter-pixel gaps, and highlight subpixel bleed
//  - Subtle row-polarity LCD inversion shimmer & protective acrylic lens sheen
//  - Authentic handheld TFT color matrix & gamma response + soft highlight clip
//  - Recessed bezel SDF (rounded inner corners, directional bezel AO shadow,
//    inner rim light bounce) & optional reflective Game Boy DMG olive mode
//  - Anti-moiré fade on small windows & 8-bit anti-banding dither
//
// Changelog
// 2026-11-28
// - Renamed to LCD.glsl and upgraded to full physical LCD modeling:
//   TFT black-matrix rounded subpixels, LCD row-inversion shimmer, handheld
//   3x3 color matrix, protective acrylic lens grain/sheen, recessed SDF bezel
//   AO + reflection, soft highlight roll-off, and enhanced DMG parallax shadow.
// =========================================================================

//!PARAM VirtualLines
//!DESC Virtual LCD vertical resolution cap (144=GB, 160=GBA, 240=Retro, 272=PSP)
//!TYPE float
//!MINIMUM 120.0
//!MAXIMUM 720.0
240.0

//!PARAM GridStrength
//!DESC TFT black-matrix inter-pixel gap intensity
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.62

//!PARAM SubpixelStrength
//!DESC Physical RGB subpixel aperture intensity inside each LCD cell
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.78

//!PARAM SubpixelHighlight
//!DESC Light bleed across subpixel dividers on bright highlights
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.8
0.34

//!PARAM InversionShimmer
//!DESC Subtle LCD row-polarity inversion micro-shimmer (real handheld panels)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.15
0.03

//!PARAM ColorProfile
//!DESC Handheld TFT color matrix & warm backlit gamma curve
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.55

//!PARAM LensSheen
//!DESC Subtle protective acrylic lens reflection & anti-glare micro-texture
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.25

//!PARAM BacklightBleed
//!DESC Subtle unlit TFT backlight black floor (0 = pure OLED black)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.05
0.004

//!PARAM Corner
//!DESC Inner LCD bezel rounded corner radius (fraction of screen height)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.08
0.015

//!PARAM BezelShadow
//!DESC Recessed LCD lens inner bezel shadow depth
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.34

//!PARAM BezelReflection
//!DESC Subtle screen light bounce on the recessed inner bezel rim
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.20

//!PARAM DmgMode
//!DESC Reflective Game Boy DMG olive-green LCD with parallax drop-shadow (0..1)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!PARAM Brightness
//!DESC Output brightness compensation for the LCD black-matrix mask
//!TYPE float
//!MINIMUM 0.5
//!MAXIMUM 2.0
1.28

//!HOOK OUTPUT
//!BIND HOOKED
//!DESC Handheld Dot-Matrix LCD

vec3 to_lin(vec3 c, float gam) { return pow(max(c, vec3(0.0)), vec3(gam)); }
vec3 to_gam(vec3 c)            { return pow(max(c, vec3(0.0)), vec3(1.0 / 2.2)); }

vec3 soft_clip(vec3 c) {
	float peak = max(c.r, max(c.g, c.b));
	float knee = 0.82;
	if (peak <= knee) return c;
	float headroom = 1.0 - knee;
	float d = peak - knee;
	float comp = knee + headroom * (d / (headroom + d));
	vec3 res = c * (comp / peak);
	float luma = dot(res, vec3(0.2126, 0.7152, 0.0722));
	float sat_mix = clamp((peak - 1.15) * 0.20, 0.0, 0.25);
	return mix(res, vec3(min(luma, 1.0)), sat_mix);
}

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Sample snapped softly to the virtual LCD cell center (anti-shimmering)
vec3 sample_lcd_cell(vec2 uv, vec2 grid) {
	vec2 p = uv * grid;
	vec2 cell = floor(p);
	vec2 f = fract(p);
	vec2 soft_f = clamp((f - 0.5) / 0.14 + 0.5, 0.0, 1.0);
	vec2 snapped = (cell + 0.5 + (soft_f - 0.5) * 0.10) / grid;
	return HOOKED_tex(clamp(snapped, 0.5 * HOOKED_pt, 1.0 - 0.5 * HOOKED_pt)).rgb;
}

vec4 hook() {
	vec2 uv  = HOOKED_pos;
	vec2 scr = HOOKED_size;
	float sc = scr.y / 1080.0;

	// ---- Inner bezel SDF (recessed flat handheld lens) ----
	vec2 c = uv * 2.0 - 1.0;
	vec2 half_px = scr * 0.5;
	float rad = Corner * min(scr.x, scr.y);
	vec2 dq = abs(c * half_px) - (half_px - vec2(rad));
	float sdf = length(max(dq, vec2(0.0))) + min(max(dq.x, dq.y), 0.0) - rad;

	float glow_margin = (BezelReflection > 0.0) ? (14.0 * sc) : (2.0 * sc);
	if (sdf > glow_margin) return vec4(0.0, 0.0, 0.0, 1.0);

	float shape = 1.0 - smoothstep(-1.5 * sc, 1.2 * sc, sdf);

	// Virtual square LCD pixel grid
	float lines = max(min(input_size.y, VirtualLines), 1.0);
	float cols  = max(floor(lines * (scr.x / max(scr.y, 1.0)) + 0.5), 1.0);
	vec2 grid   = vec2(cols, lines);

	vec2 p = uv * grid;
	vec2 cell = floor(p);
	vec2 f = fract(p);
	vec2 cell_px = scr / grid;

	// Smoothly fade grid/subpixels when display pixels per cell become too small
	float grid_fade = smoothstep(1.8, 3.8, min(cell_px.x, cell_px.y));

	vec3 col = vec3(0.0);

	if (shape > 0.0) {
		vec3 src = sample_lcd_cell(uv, grid);

		// ---- Optional reflective Game Boy DMG olive-green mode ----
		if (DmgMode > 0.005) {
			float luma = dot(src, vec3(0.299, 0.587, 0.114));
			float q_luma = floor(luma * 3.0 + 0.5) / 3.0;
			float dmg_l = mix(luma, q_luma, 0.72);

			// Two-layer glass parallax drop-shadow cast onto metallic reflective backing
			vec2 sh_uv1 = uv - vec2(0.20, 0.24) / grid;
			vec2 sh_uv2 = uv - vec2(0.32, 0.36) / grid;
			float sh_ink1 = 1.0 - dot(sample_lcd_cell(sh_uv1, grid), vec3(0.299, 0.587, 0.114));
			float sh_ink2 = 1.0 - dot(sample_lcd_cell(sh_uv2, grid), vec3(0.299, 0.587, 0.114));
			float sh_ink  = 0.65 * sh_ink1 + 0.35 * sh_ink2;

			// Subtle metallic paper grain on the DMG polarizer backing
			float paper = (hash12(floor(uv * scr * 0.5)) - 0.5) * 0.035;
			vec3 dmg_bg   = vec3(0.57, 0.65, 0.13) + vec3(paper, paper * 1.1, paper * 0.3);
			vec3 dmg_dark = vec3(0.05, 0.18, 0.05);

			vec3 backing = dmg_bg * (1.0 - 0.22 * sh_ink);
			vec3 dmg_col = mix(dmg_dark, backing, dmg_l);
			src = mix(src, clamp(dmg_col, 0.0, 1.0), clamp(DmgMode, 0.0, 1.0));
		}

		// ---- Handheld TFT gamma & color matrix ----
		float lcd_gamma = mix(2.20, 2.02, ColorProfile * (1.0 - DmgMode));
		col = to_lin(src, lcd_gamma);

		if (ColorProfile > 0.0 && DmgMode < 0.99) {
			vec3 tft = vec3(
				col.r * 0.93 + col.g * 0.06 + col.b * 0.01,
				col.g * 0.94 + col.r * 0.02 + col.b * 0.04,
				col.b * 0.91 + col.g * 0.08 + col.r * 0.01
			);
			col = mix(col, tft, ColorProfile * 0.72 * (1.0 - DmgMode));
		}

		// ---- TFT Black-Matrix inter-pixel gap & subtle rounded crystal aperture ----
		float gx = smoothstep(0.0, 0.095, f.x) * smoothstep(0.0, 0.095, 1.0 - f.x);
		float gy = smoothstep(0.0, 0.105, f.y) * smoothstep(0.0, 0.105, 1.0 - f.y);
		// Slight corner rounding + micro gate-line dim at top-left of each LCD crystal
		float crystal_sh = 0.92 + 0.08 * sin(f.y * 3.1415926);
		float pixel_gap = mix(1.0, gx * gy * crystal_sh, GridStrength * grid_fade);

		// ---- Physical R | G | B subpixel triads ----
		float sub_eff = SubpixelStrength * grid_fade * (1.0 - clamp(DmgMode, 0.0, 1.0));
		if (sub_eff > 0.001) {
			float sr = smoothstep(0.190, 0.090, abs(f.x - 1.0 / 6.0));
			float sg = smoothstep(0.190, 0.090, abs(f.x - 3.0 / 6.0));
			float sb = smoothstep(0.190, 0.090, abs(f.x - 5.0 / 6.0));
			// Subtle vertical subpixel window shaping
			float sv = smoothstep(0.0, 0.12, f.y) * smoothstep(0.0, 0.12, 1.0 - f.y);
			vec3 sub_mask = vec3(sr, sg, sb) * mix(1.0, sv, 0.35) * 2.45;

			float col_lum = dot(col, vec3(0.2126, 0.7152, 0.0722));
			float dyn_sub = sub_eff * (1.0 - SubpixelHighlight * smoothstep(0.30, 1.0, col_lum));
			col *= mix(vec3(1.0), sub_mask, dyn_sub);
		}

		// ---- Subtle LCD row-polarity inversion micro-shimmer ----
		if (InversionShimmer > 0.0) {
			float pol = mod(cell.y + float(frame), 2.0) * 2.0 - 1.0;
			col *= 1.0 + pol * InversionShimmer * (0.4 + 0.6 * grid_fade);
		}

		col *= pixel_gap * mix(1.0, Brightness, grid_fade);

		// ---- Subtle TFT backlight floor + protective acrylic lens sheen ----
		if (BacklightBleed > 0.0) {
			float sheen = 1.0;
			if (LensSheen > 0.0) {
				float diag = max(0.0, 1.0 - length(c - vec2(-0.55, -0.55)));
				float ag = (hash12(floor(uv * scr * 0.75)) - 0.5) * 0.12;
				sheen += LensSheen * (0.45 * diag + ag);
			}
			col += to_lin(vec3(0.86, 0.93, 1.00) * BacklightBleed * sheen * (1.0 - 0.5 * DmgMode), 2.2);
		}

		if (LensSheen > 0.0) {
			float gloss = exp(-pow(length(c - vec2(-0.45, -0.50)) * 1.15, 2.0));
			col += to_lin(vec3(0.95, 0.98, 1.00) * (0.006 * LensSheen * gloss), 2.2);
		}

		// ---- Recessed inner bezel AO shadow (directional top-left depth) ----
		if (BezelShadow > 0.0) {
			float shadow_w = 22.0 * sc;
			float ao_t = smoothstep(0.0, -shadow_w, sdf);
			float dir_bias = 1.0 + 0.25 * clamp(-c.x * 0.5 - c.y * 0.5, -1.0, 1.0);
			float bezel_ao = mix(1.0 - min(BezelShadow * 0.62 * dir_bias, 0.85), 1.0, ao_t);
			col *= bezel_ao;
		}

		col *= shape;
	}

	// ---- Subtle screen light bounce on the recessed inner bezel rim ----
	if (BezelReflection > 0.0 && sdf > -2.0 * sc) {
		vec2 rim_uv = clamp(uv, 0.01, 0.99);
		vec3 rim_lin = to_lin(HOOKED_tex(rim_uv).rgb, 2.2);
		float rim_in  = smoothstep(-2.0 * sc, 2.0 * sc, sdf);
		float rim_out = smoothstep(glow_margin, 2.5 * sc, sdf);
		float rim = rim_in * rim_out;
		col += rim_lin * BezelReflection * (0.24 * rim) * Brightness;
	}

	// ---- Soft highlight roll-off, gamma encode & 8-bit dither ----
	vec3 gam = to_gam(soft_clip(col));
	float fmod = mod(float(frame), 64.0);
	float ign = fract(52.9829189 * fract(dot(uv * scr + vec2(fmod * 0.618),
	                                          vec2(0.06711056, 0.00583715))));
	gam += (ign - 0.5) / 255.0;

	return vec4(clamp(gam, 0.0, 1.0), 1.0);
}