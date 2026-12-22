// =========================================================================
// Retro Hardware Quantization & Ordered 8x8 Bayer Dither - hook: MAIN
//  - Exact recursive 8x8 Bayer matrix without array-lookup overhead
//  - Quantizes per channel to classic console/PC color depths:
//      32 levels = 15-bit RGB555 (PS1 / SNES / GBA)
//      16 levels = 12-bit RGB444 (Amiga OCS / Game Gear) [Default]
//       8 levels =  9-bit RGB333 (Sega Genesis / Mega Drive)
//       4 levels =  6-bit RGB222 (EGA / PC Engine)
//  - Adaptive grid height: exact 1:1 on low-res pixel art, clean chunky
//    retro dither cells on 1080p/4K video. OLED-safe (0.0 stays #000000).
// =========================================================================

//!PARAM ColorLevels
//!DESC Quantized levels per RGB channel (32=RGB555, 16=RGB444, 8=RGB333, 4=RGB222)
//!TYPE float
//!MINIMUM 2.0
//!MAXIMUM 64.0
16.0

//!PARAM DitherStrength
//!DESC Ordered Bayer dither spread (0 = flat posterization, 1 = standard)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.5
1.0

//!PARAM MaxGridHeight
//!DESC Virtual dither grid vertical cap (0 = always 1:1 source pixels, 360 = retro)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1080.0
360.0

//!HOOK MAIN
//!BIND HOOKED
//!DESC Retro Bayer 8x8 Dither

int bayer2(int x, int y) {
	return ((x ^ y) * 2) + y;
}

// Exact 8x8 Bayer threshold in [-0.5, +0.5)
float bayer8(ivec2 p) {
	int x = p.x & 7;
	int y = p.y & 7;
	int v = 16 * bayer2(x & 1, y & 1)
	      +  4 * bayer2((x >> 1) & 1, (y >> 1) & 1)
	      +      bayer2((x >> 2) & 1, (y >> 2) & 1);
	return (float(v) + 0.5) / 64.0 - 0.5;
}

vec4 hook() {
	vec4 src = HOOKED_tex(HOOKED_pos);
	vec3 col = clamp(src.rgb, 0.0, 1.0);

	// Pixel coordinates quantized to virtual retro grid
	float cell = 1.0;
	if (MaxGridHeight > 0.5 && HOOKED_size.y > MaxGridHeight) {
		cell = max(1.0, floor(HOOKED_size.y / MaxGridHeight + 0.5));
	}
	ivec2 gp = ivec2(floor((HOOKED_pos * HOOKED_size) / cell));

	float steps = max(floor(ColorLevels + 0.5) - 1.0, 1.0);
	float thr = bayer8(gp) * DitherStrength;

	vec3 q = floor(col * steps + thr + 0.5) / steps;
	return vec4(clamp(q, 0.0, 1.0), src.a);
}