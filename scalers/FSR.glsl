// Copyright (c) 2021 Advanced Micro Devices, Inc. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

// FidelityFX FSR v1.0.2 by AMD
// ported to mpv by agyild

// Changelog
// - Made it compatible with pre-OpenGL 4.0 renderers
// - Made it directly operate on LUMA plane, since the original shader was operating on LUMA by deriving it from RGB.
//   This should cause a major increase in performance, especially on OpenGL 4.0+ renderers (4+2 texture lookups vs. 12+5)
// - Removed transparency preservation mechanism since the alpha channel is a separate source plane than LUMA
// - Added optional performance-saving lossy optimizations to EASU (Credit: atyuwen, https://atyuwen.github.io/posts/optimizing-fsr/)
//
// 2026-11-27 - Compatibility & Reliability Update
// - Added dedicated RGB hook passes (//!HOOK RGB for EASU & RCAS) using direct RGB
//   texel fetches so FSR works seamlessly with RGB/x2bgr10 inputs (e.g. RTX True HDR)
//   while preserving the fast single-channel LUMA path for standard YUV playback.
// - Added matching //!WHEN guards on RCAS passes to prevent unknown-texture bind errors
//   when EASU is skipped (e.g., 1:1 or downscaled playback).
// - Added NaN-safe denominators in RCAS.
//
// Notes
// Per AMD's guidelines only upscales content up to 4x (e.g., 1080p -> 2160p, 720p -> 1440p etc.) and everything else in between,
// that means FSR will scale up to 4x at maximum, and any further scaling will be processed by mpv's scalers

//!HOOK LUMA
//!BIND HOOKED
//!SAVE EASUTEX
//!DESC FidelityFX Super Resolution v1.0.2 (EASU)
//!WHEN OUTPUT.w OUTPUT.h * LUMA.w LUMA.h * / 1.0 >
//!WIDTH OUTPUT.w OUTPUT.w LUMA.w 2 * < * LUMA.w 2 * OUTPUT.w LUMA.w 2 * > * + OUTPUT.w OUTPUT.w LUMA.w 2 * = * +
//!HEIGHT OUTPUT.h OUTPUT.h LUMA.h 2 * < * LUMA.h 2 * OUTPUT.h LUMA.h 2 * > * + OUTPUT.h OUTPUT.h LUMA.h 2 * = * +
//!COMPONENTS 1

// User variables - EASU
#define FSR_PQ 0 // Whether the source content has PQ gamma or not. Needs to be set to the same value for all passes. 0 or 1.
#define FSR_EASU_DERING 1 // If set to 0, disables deringing for a small increase in performance. 0 or 1.
#define FSR_EASU_SIMPLE_ANALYSIS 0 // If set to 1, uses a simpler single-pass direction and length analysis for an increase in performance. 0 or 1.
#define FSR_EASU_QUIT_EARLY 0 // If set to 1, uses bilinear filtering for non-edge pixels and skips EASU on those regions for an increase in performance. 0 or 1.

// Shader code

#ifndef FSR_EASU_DIR_THRESHOLD
	#if (FSR_EASU_QUIT_EARLY == 1)
		#define FSR_EASU_DIR_THRESHOLD 64.0
	#elif (FSR_EASU_QUIT_EARLY == 0)
		#define FSR_EASU_DIR_THRESHOLD 32768.0
	#endif
#endif

float APrxLoRcpF1(float a) {
	return uintBitsToFloat(uint(0x7ef07ebb) - floatBitsToUint(a));
}

float APrxLoRsqF1(float a) {
	return uintBitsToFloat(uint(0x5f347d74) - (floatBitsToUint(a) >> uint(1)));
}

float AMin3F1(float x, float y, float z) {
	return min(x, min(y, z));
}

float AMax3F1(float x, float y, float z) {
	return max(x, max(y, z));
}

#if (FSR_PQ == 1)

float ToGamma2(float a) {
	return pow(max(a, 0.0), 4.0);
}

#endif

void FsrEasuTap(
	inout float aC,
	inout float aW,
	vec2 off,
	vec2 dir,
	vec2 len,
	float lob,
	float clp,
	float c){
	vec2 v;
	v.x = (off.x * ( dir.x)) + (off.y * dir.y);
	v.y = (off.x * (-dir.y)) + (off.y * dir.x);
	v *= len;
	float d2 = v.x * v.x + v.y * v.y;
	d2 = min(d2, clp);
	float wB = float(2.0 / 5.0) * d2 + -1.0;
	float wA = lob * d2 + -1.0;
	wB *= wB;
	wA *= wA;
	wB = float(25.0 / 16.0) * wB + float(-(25.0 / 16.0 - 1.0));
	float w = wB * wA;
	aC += c * w;
	aW += w;
}

void FsrEasuSet(
	inout vec2 dir,
	inout float len,
	vec2 pp,
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	float b, float c,
	float i, float j, float f, float e,
	float k, float l, float h, float g,
	float o, float n
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	bool biS, bool biT, bool biU, bool biV,
	float lA, float lB, float lC, float lD, float lE
#endif
	){
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	vec4 w = vec4(0.0);
	w.x = (1.0 - pp.x) * (1.0 - pp.y);
	w.y =        pp.x  * (1.0 - pp.y);
	w.z = (1.0 - pp.x) *        pp.y;
	w.w =        pp.x  *        pp.y;

	float lA = dot(w, vec4(b, c, f, g));
	float lB = dot(w, vec4(e, f, i, j));
	float lC = dot(w, vec4(f, g, j, k));
	float lD = dot(w, vec4(g, h, k, l));
	float lE = dot(w, vec4(j, k, n, o));
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	float w = 0.0;
	if (biS)
		w = (1.0 - pp.x) * (1.0 - pp.y);
	if (biT)
		w =        pp.x  * (1.0 - pp.y);
	if (biU)
		w = (1.0 - pp.x) *        pp.y;
	if (biV)
		w =        pp.x  *        pp.y;
#endif
	float dc = lD - lC;
	float cb = lC - lB;
	float lenX = max(abs(dc), abs(cb));
	lenX = APrxLoRcpF1(lenX);
	float dirX = lD - lB;
	lenX = clamp(abs(dirX) * lenX, 0.0, 1.0);
	lenX *= lenX;
	float ec = lE - lC;
	float ca = lC - lA;
	float lenY = max(abs(ec), abs(ca));
	lenY = APrxLoRcpF1(lenY);
	float dirY = lE - lA;
	lenY = clamp(abs(dirY) * lenY, 0.0, 1.0);
	lenY *= lenY;
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	len = lenX + lenY;
	dir = vec2(dirX, dirY);
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	dir += vec2(dirX, dirY) * w;
	len += dot(vec2(w), vec2(lenX, lenY));
#endif
}

vec4 hook() {
	vec4 pix = vec4(0.0, 0.0, 0.0, 1.0);

	vec2 pp = HOOKED_pos * HOOKED_size - vec2(0.5);
	vec2 fp = floor(pp);
	pp -= fp;

#if (defined(HOOKED_gather) && (__VERSION__ >= 400 || (GL_ES && __VERSION__ >= 310)))
	vec4 bczzL = HOOKED_gather(vec2((fp + vec2(1.0, -1.0)) * HOOKED_pt), 0);
	vec4 ijfeL = HOOKED_gather(vec2((fp + vec2(0.0,  1.0)) * HOOKED_pt), 0);
	vec4 klhgL = HOOKED_gather(vec2((fp + vec2(2.0,  1.0)) * HOOKED_pt), 0);
	vec4 zzonL = HOOKED_gather(vec2((fp + vec2(1.0,  3.0)) * HOOKED_pt), 0);
#else
	float b = HOOKED_tex(vec2((fp + vec2( 0.5, -0.5)) * HOOKED_pt)).r;
	float c = HOOKED_tex(vec2((fp + vec2( 1.5, -0.5)) * HOOKED_pt)).r;
	float e = HOOKED_tex(vec2((fp + vec2(-0.5,  0.5)) * HOOKED_pt)).r;
	float f = HOOKED_tex(vec2((fp + vec2( 0.5,  0.5)) * HOOKED_pt)).r;
	float g = HOOKED_tex(vec2((fp + vec2( 1.5,  0.5)) * HOOKED_pt)).r;
	float h = HOOKED_tex(vec2((fp + vec2( 2.5,  0.5)) * HOOKED_pt)).r;
	float i = HOOKED_tex(vec2((fp + vec2(-0.5,  1.5)) * HOOKED_pt)).r;
	float j = HOOKED_tex(vec2((fp + vec2( 0.5,  1.5)) * HOOKED_pt)).r;
	float k = HOOKED_tex(vec2((fp + vec2( 1.5,  1.5)) * HOOKED_pt)).r;
	float l = HOOKED_tex(vec2((fp + vec2( 2.5,  1.5)) * HOOKED_pt)).r;
	float n = HOOKED_tex(vec2((fp + vec2( 0.5,  2.5)) * HOOKED_pt)).r;
	float o = HOOKED_tex(vec2((fp + vec2( 1.5,  2.5)) * HOOKED_pt)).r;

	vec4 bczzL = vec4(b, c, 0.0, 0.0);
	vec4 ijfeL = vec4(i, j, f, e);
	vec4 klhgL = vec4(k, l, h, g);
	vec4 zzonL = vec4(0.0, 0.0, o, n);
#endif

	float bL = bczzL.x;
	float cL = bczzL.y;
	float iL = ijfeL.x;
	float jL = ijfeL.y;
	float fL = ijfeL.z;
	float eL = ijfeL.w;
	float kL = klhgL.x;
	float lL = klhgL.y;
	float hL = klhgL.z;
	float gL = klhgL.w;
	float oL = zzonL.z;
	float nL = zzonL.w;

#if (FSR_PQ == 1)
	bL = ToGamma2(bL);
	cL = ToGamma2(cL);
	iL = ToGamma2(iL);
	jL = ToGamma2(jL);
	fL = ToGamma2(fL);
	eL = ToGamma2(eL);
	kL = ToGamma2(kL);
	lL = ToGamma2(lL);
	hL = ToGamma2(hL);
	gL = ToGamma2(gL);
	oL = ToGamma2(oL);
	nL = ToGamma2(nL);
#endif

	vec2 dir = vec2(0.0);
	float len = 0.0;
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	FsrEasuSet(dir, len, pp, bL, cL, iL, jL, fL, eL, kL, lL, hL, gL, oL, nL);
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	FsrEasuSet(dir, len, pp, true, false, false, false, bL, eL, fL, gL, jL);
	FsrEasuSet(dir, len, pp, false, true, false, false, cL, fL, gL, hL, kL);
	FsrEasuSet(dir, len, pp, false, false, true, false, fL, iL, jL, kL, nL);
	FsrEasuSet(dir, len, pp, false, false, false, true, gL, jL, kL, lL, oL);
#endif

	vec2 dir2 = dir * dir;
	float dirR = dir2.x + dir2.y;
	bool zro = dirR < float(1.0 / FSR_EASU_DIR_THRESHOLD);
	dirR = APrxLoRsqF1(dirR);
#if (FSR_EASU_QUIT_EARLY == 1)
	if (zro) {
		vec4 w = vec4(0.0);
		w.x = (1.0 - pp.x) * (1.0 - pp.y);
		w.y =        pp.x  * (1.0 - pp.y);
		w.z = (1.0 - pp.x) *        pp.y;
		w.w =        pp.x  *        pp.y;

		pix.r = clamp(dot(w, vec4(fL, gL, jL, kL)), 0.0, 1.0);
		return pix;
	}
#elif (FSR_EASU_QUIT_EARLY == 0)
	dirR = zro ? 1.0 : dirR;
	dir.x = zro ? 1.0 : dir.x;
#endif
	dir *= vec2(dirR);
	len = len * 0.5;
	len *= len;
	float stretch = (dir.x * dir.x + dir.y * dir.y) * APrxLoRcpF1(max(abs(dir.x), abs(dir.y)));
	vec2 len2 = vec2(1.0 + (stretch - 1.0) * len, 1.0 + -0.5 * len);
	float lob = 0.5 + float((1.0 / 4.0 - 0.04) - 0.5) * len;
	float clp = APrxLoRcpF1(lob);

	float aC = 0.0;
	float aW = 0.0;
	FsrEasuTap(aC, aW, vec2( 0.0,-1.0) - pp, dir, len2, lob, clp, bL);
	FsrEasuTap(aC, aW, vec2( 1.0,-1.0) - pp, dir, len2, lob, clp, cL);
	FsrEasuTap(aC, aW, vec2(-1.0, 1.0) - pp, dir, len2, lob, clp, iL);
	FsrEasuTap(aC, aW, vec2( 0.0, 1.0) - pp, dir, len2, lob, clp, jL);
	FsrEasuTap(aC, aW, vec2( 0.0, 0.0) - pp, dir, len2, lob, clp, fL);
	FsrEasuTap(aC, aW, vec2(-1.0, 0.0) - pp, dir, len2, lob, clp, eL);
	FsrEasuTap(aC, aW, vec2( 1.0, 1.0) - pp, dir, len2, lob, clp, kL);
	FsrEasuTap(aC, aW, vec2( 2.0, 1.0) - pp, dir, len2, lob, clp, lL);
	FsrEasuTap(aC, aW, vec2( 2.0, 0.0) - pp, dir, len2, lob, clp, hL);
	FsrEasuTap(aC, aW, vec2( 1.0, 0.0) - pp, dir, len2, lob, clp, gL);
	FsrEasuTap(aC, aW, vec2( 1.0, 2.0) - pp, dir, len2, lob, clp, oL);
	FsrEasuTap(aC, aW, vec2( 0.0, 2.0) - pp, dir, len2, lob, clp, nL);

	pix.r = aC / aW;
#if (FSR_EASU_DERING == 1)
	float min1 = min(AMin3F1(fL, gL, jL), kL);
	float max1 = max(AMax3F1(fL, gL, jL), kL);
	pix.r = clamp(pix.r, min1, max1);
#endif
	pix.r = clamp(pix.r, 0.0, 1.0);

	return pix;
}

//!HOOK LUMA
//!BIND EASUTEX
//!DESC FidelityFX Super Resolution v1.0.2 (RCAS)
//!WHEN OUTPUT.w OUTPUT.h * LUMA.w LUMA.h * / 1.0 >
//!WIDTH EASUTEX.w
//!HEIGHT EASUTEX.h
//!COMPONENTS 1

// User variables - RCAS
#define SHARPNESS 0.2 // 0.0 to 2.0 (0.0 = max sharpness, higher = softer)
#define FSR_RCAS_DENOISE 1 // 0 or 1
#define FSR_PQ 0 // 0 or 1

#define FSR_RCAS_LIMIT (0.25 - (1.0 / 16.0))

float APrxMedRcpF1(float a) {
	float b = uintBitsToFloat(uint(0x7ef19fff) - floatBitsToUint(a));
	return b * (-b * a + 2.0);
}

float AMax3F1(float x, float y, float z) {
	return max(x, max(y, z));
}

float AMin3F1(float x, float y, float z) {
	return min(x, min(y, z));
}

#if (FSR_PQ == 1)

float FromGamma2(float a) {
	return sqrt(sqrt(max(a, 0.0)));
}

#endif

vec4 hook() {
#if (defined(EASUTEX_gather) && (__VERSION__ >= 400 || (GL_ES && __VERSION__ >= 310)))
	vec3 bde = EASUTEX_gather(EASUTEX_pos + EASUTEX_pt * vec2(-0.5), 0).xyz;
	float b = bde.z;
	float d = bde.x;
	float e = bde.y;

	vec2 fh = EASUTEX_gather(EASUTEX_pos + EASUTEX_pt * vec2(0.5), 0).zx;
	float f = fh.x;
	float h = fh.y;
#else
	float b = EASUTEX_texOff(vec2( 0.0, -1.0)).r;
	float d = EASUTEX_texOff(vec2(-1.0,  0.0)).r;
	float e = EASUTEX_tex(EASUTEX_pos).r;
	float f = EASUTEX_texOff(vec2( 1.0,  0.0)).r;
	float h = EASUTEX_texOff(vec2( 0.0,  1.0)).r;
#endif

	float mn1L = min(AMin3F1(b, d, f), h);
	float mx1L = max(AMax3F1(b, d, f), h);

	vec2 peakC = vec2(1.0, -1.0 * 4.0);

	float hitMinL = min(mn1L, e) / max(4.0 * mx1L, 1e-6);
	float hitMaxL = (peakC.x - max(mx1L, e)) / min(4.0 * mn1L + peakC.y, -1e-6);
	float lobeL = max(-hitMinL, hitMaxL);
	float lobe = max(float(-FSR_RCAS_LIMIT), min(lobeL, 0.0)) * exp2(-clamp(float(SHARPNESS), 0.0, 2.0));

#if (FSR_RCAS_DENOISE == 1)
	float rangeL = AMax3F1(AMax3F1(b, d, e), f, h) - AMin3F1(AMin3F1(b, d, e), f, h);
	if (rangeL > 1e-6) {
		float nz = 0.25 * b + 0.25 * d + 0.25 * f + 0.25 * h - e;
		nz = clamp(abs(nz) * APrxMedRcpF1(rangeL), 0.0, 1.0);
		nz = -0.5 * nz + 1.0;
		lobe *= nz;
	}
#endif

	float rcpL = APrxMedRcpF1(4.0 * lobe + 1.0);
	vec4 pix = vec4(0.0, 0.0, 0.0, 1.0);
	pix.r = clamp((lobe * b + lobe * d + lobe * h + lobe * f + e) * rcpL, 0.0, 1.0);
#if (FSR_PQ == 1)
	pix.r = FromGamma2(pix.r);
#endif

	return pix;
}

//!HOOK RGB
//!BIND HOOKED
//!SAVE EASUTEX_RGB
//!DESC FidelityFX Super Resolution v1.0.2 (EASU RGB)
//!WHEN OUTPUT.w OUTPUT.h * RGB.w RGB.h * / 1.0 >
//!WIDTH OUTPUT.w OUTPUT.w RGB.w 2 * < * RGB.w 2 * OUTPUT.w RGB.w 2 * > * + OUTPUT.w OUTPUT.w RGB.w 2 * = * +
//!HEIGHT OUTPUT.h OUTPUT.h RGB.h 2 * < * RGB.h 2 * OUTPUT.h RGB.h 2 * > * + OUTPUT.h OUTPUT.h RGB.h 2 * = * +

// User variables - EASU (RGB)
#define FSR_PQ 0 // 0 or 1
#define FSR_EASU_DERING 1 // 0 or 1
#define FSR_EASU_SIMPLE_ANALYSIS 0 // 0 or 1
#define FSR_EASU_QUIT_EARLY 0 // 0 or 1

#ifndef FSR_EASU_DIR_THRESHOLD
	#if (FSR_EASU_QUIT_EARLY == 1)
		#define FSR_EASU_DIR_THRESHOLD 64.0
	#elif (FSR_EASU_QUIT_EARLY == 0)
		#define FSR_EASU_DIR_THRESHOLD 32768.0
	#endif
#endif

float APrxLoRcpF1(float a) {
	return uintBitsToFloat(uint(0x7ef07ebb) - floatBitsToUint(a));
}

float APrxLoRsqF1(float a) {
	return uintBitsToFloat(uint(0x5f347d74) - (floatBitsToUint(a) >> uint(1)));
}

vec3 AMin3F3(vec3 x, vec3 y, vec3 z) {
	return min(x, min(y, z));
}

vec3 AMax3F3(vec3 x, vec3 y, vec3 z) {
	return max(x, max(y, z));
}

#if (FSR_PQ == 1)

vec3 ToGamma2(vec3 a) {
	return pow(max(a, vec3(0.0)), vec3(4.0));
}

#endif

void FsrEasuTapRGB(
	inout vec3 aC,
	inout float aW,
	vec2 off,
	vec2 dir,
	vec2 len,
	float lob,
	float clp,
	vec3 c){
	vec2 v;
	v.x = (off.x * ( dir.x)) + (off.y * dir.y);
	v.y = (off.x * (-dir.y)) + (off.y * dir.x);
	v *= len;
	float d2 = v.x * v.x + v.y * v.y;
	d2 = min(d2, clp);
	float wB = float(2.0 / 5.0) * d2 + -1.0;
	float wA = lob * d2 + -1.0;
	wB *= wB;
	wA *= wA;
	wB = float(25.0 / 16.0) * wB + float(-(25.0 / 16.0 - 1.0));
	float w = wB * wA;
	aC += c * w;
	aW += w;
}

void FsrEasuSetRGB(
	inout vec2 dir,
	inout float len,
	vec2 pp,
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	float b, float c,
	float i, float j, float f, float e,
	float k, float l, float h, float g,
	float o, float n
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	bool biS, bool biT, bool biU, bool biV,
	float lA, float lB, float lC, float lD, float lE
#endif
	){
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	vec4 w = vec4(0.0);
	w.x = (1.0 - pp.x) * (1.0 - pp.y);
	w.y =        pp.x  * (1.0 - pp.y);
	w.z = (1.0 - pp.x) *        pp.y;
	w.w =        pp.x  *        pp.y;

	float lA = dot(w, vec4(b, c, f, g));
	float lB = dot(w, vec4(e, f, i, j));
	float lC = dot(w, vec4(f, g, j, k));
	float lD = dot(w, vec4(g, h, k, l));
	float lE = dot(w, vec4(j, k, n, o));
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	float w = 0.0;
	if (biS)
		w = (1.0 - pp.x) * (1.0 - pp.y);
	if (biT)
		w =        pp.x  * (1.0 - pp.y);
	if (biU)
		w = (1.0 - pp.x) *        pp.y;
	if (biV)
		w =        pp.x  *        pp.y;
#endif
	float dc = lD - lC;
	float cb = lC - lB;
	float lenX = max(abs(dc), abs(cb));
	lenX = APrxLoRcpF1(lenX);
	float dirX = lD - lB;
	lenX = clamp(abs(dirX) * lenX, 0.0, 1.0);
	lenX *= lenX;
	float ec = lE - lC;
	float ca = lC - lA;
	float lenY = max(abs(ec), abs(ca));
	lenY = APrxLoRcpF1(lenY);
	float dirY = lE - lA;
	lenY = clamp(abs(dirY) * lenY, 0.0, 1.0);
	lenY *= lenY;
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	len = lenX + lenY;
	dir = vec2(dirX, dirY);
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	dir += vec2(dirX, dirY) * w;
	len += dot(vec2(w), vec2(lenX, lenY));
#endif
}

vec4 hook() {
	vec2 pp = HOOKED_pos * HOOKED_size - vec2(0.5);
	vec2 fp = floor(pp);
	pp -= fp;

	vec3 bC = HOOKED_tex(vec2((fp + vec2( 0.5, -0.5)) * HOOKED_pt)).rgb;
	vec3 cC = HOOKED_tex(vec2((fp + vec2( 1.5, -0.5)) * HOOKED_pt)).rgb;
	vec3 eC = HOOKED_tex(vec2((fp + vec2(-0.5,  0.5)) * HOOKED_pt)).rgb;
	vec3 fC = HOOKED_tex(vec2((fp + vec2( 0.5,  0.5)) * HOOKED_pt)).rgb;
	vec3 gC = HOOKED_tex(vec2((fp + vec2( 1.5,  0.5)) * HOOKED_pt)).rgb;
	vec3 hC = HOOKED_tex(vec2((fp + vec2( 2.5,  0.5)) * HOOKED_pt)).rgb;
	vec3 iC = HOOKED_tex(vec2((fp + vec2(-0.5,  1.5)) * HOOKED_pt)).rgb;
	vec3 jC = HOOKED_tex(vec2((fp + vec2( 0.5,  1.5)) * HOOKED_pt)).rgb;
	vec3 kC = HOOKED_tex(vec2((fp + vec2( 1.5,  1.5)) * HOOKED_pt)).rgb;
	vec3 lC = HOOKED_tex(vec2((fp + vec2( 2.5,  1.5)) * HOOKED_pt)).rgb;
	vec3 nC = HOOKED_tex(vec2((fp + vec2( 0.5,  2.5)) * HOOKED_pt)).rgb;
	vec3 oC = HOOKED_tex(vec2((fp + vec2( 1.5,  2.5)) * HOOKED_pt)).rgb;

#if (FSR_PQ == 1)
	bC = ToGamma2(bC); cC = ToGamma2(cC); iC = ToGamma2(iC); jC = ToGamma2(jC);
	fC = ToGamma2(fC); eC = ToGamma2(eC); kC = ToGamma2(kC); lC = ToGamma2(lC);
	hC = ToGamma2(hC); gC = ToGamma2(gC); oC = ToGamma2(oC); nC = ToGamma2(nC);
#endif

	const vec3 lw = vec3(0.2126, 0.7152, 0.0722);
	float bL = dot(bC, lw), cL = dot(cC, lw), iL = dot(iC, lw), jL = dot(jC, lw);
	float fL = dot(fC, lw), eL = dot(eC, lw), kL = dot(kC, lw), lL = dot(lC, lw);
	float hL = dot(hC, lw), gL = dot(gC, lw), oL = dot(oC, lw), nL = dot(nC, lw);

	vec2 dir = vec2(0.0);
	float len = 0.0;
#if (FSR_EASU_SIMPLE_ANALYSIS == 1)
	FsrEasuSetRGB(dir, len, pp, bL, cL, iL, jL, fL, eL, kL, lL, hL, gL, oL, nL);
#elif (FSR_EASU_SIMPLE_ANALYSIS == 0)
	FsrEasuSetRGB(dir, len, pp, true, false, false, false, bL, eL, fL, gL, jL);
	FsrEasuSetRGB(dir, len, pp, false, true, false, false, cL, fL, gL, hL, kL);
	FsrEasuSetRGB(dir, len, pp, false, false, true, false, fL, iL, jL, kL, nL);
	FsrEasuSetRGB(dir, len, pp, false, false, false, true, gL, jL, kL, lL, oL);
#endif

	vec2 dir2 = dir * dir;
	float dirR = dir2.x + dir2.y;
	bool zro = dirR < float(1.0 / FSR_EASU_DIR_THRESHOLD);
	dirR = APrxLoRsqF1(dirR);
#if (FSR_EASU_QUIT_EARLY == 1)
	if (zro) {
		vec4 w = vec4(0.0);
		w.x = (1.0 - pp.x) * (1.0 - pp.y);
		w.y =        pp.x  * (1.0 - pp.y);
		w.z = (1.0 - pp.x) *        pp.y;
		w.w =        pp.x  *        pp.y;

		vec3 qrgb = fC * w.x + gC * w.y + jC * w.z + kC * w.w;
		return vec4(clamp(qrgb, 0.0, 1.0), 1.0);
	}
#elif (FSR_EASU_QUIT_EARLY == 0)
	dirR = zro ? 1.0 : dirR;
	dir.x = zro ? 1.0 : dir.x;
#endif
	dir *= vec2(dirR);
	len = len * 0.5;
	len *= len;
	float stretch = (dir.x * dir.x + dir.y * dir.y) * APrxLoRcpF1(max(abs(dir.x), abs(dir.y)));
	vec2 len2 = vec2(1.0 + (stretch - 1.0) * len, 1.0 + -0.5 * len);
	float lob = 0.5 + float((1.0 / 4.0 - 0.04) - 0.5) * len;
	float clp = APrxLoRcpF1(lob);

	vec3 aC = vec3(0.0);
	float aW = 0.0;
	FsrEasuTapRGB(aC, aW, vec2( 0.0,-1.0) - pp, dir, len2, lob, clp, bC);
	FsrEasuTapRGB(aC, aW, vec2( 1.0,-1.0) - pp, dir, len2, lob, clp, cC);
	FsrEasuTapRGB(aC, aW, vec2(-1.0, 1.0) - pp, dir, len2, lob, clp, iC);
	FsrEasuTapRGB(aC, aW, vec2( 0.0, 1.0) - pp, dir, len2, lob, clp, jC);
	FsrEasuTapRGB(aC, aW, vec2( 0.0, 0.0) - pp, dir, len2, lob, clp, fC);
	FsrEasuTapRGB(aC, aW, vec2(-1.0, 0.0) - pp, dir, len2, lob, clp, eC);
	FsrEasuTapRGB(aC, aW, vec2( 1.0, 1.0) - pp, dir, len2, lob, clp, kC);
	FsrEasuTapRGB(aC, aW, vec2( 2.0, 1.0) - pp, dir, len2, lob, clp, lC);
	FsrEasuTapRGB(aC, aW, vec2( 2.0, 0.0) - pp, dir, len2, lob, clp, hC);
	FsrEasuTapRGB(aC, aW, vec2( 1.0, 0.0) - pp, dir, len2, lob, clp, gC);
	FsrEasuTapRGB(aC, aW, vec2( 1.0, 2.0) - pp, dir, len2, lob, clp, oC);
	FsrEasuTapRGB(aC, aW, vec2( 0.0, 2.0) - pp, dir, len2, lob, clp, nC);

	vec3 rgb = aC / aW;
#if (FSR_EASU_DERING == 1)
	vec3 min1 = min(AMin3F3(fC, gC, jC), kC);
	vec3 max1 = max(AMax3F3(fC, gC, jC), kC);
	rgb = clamp(rgb, min1, max1);
#endif
	return vec4(clamp(rgb, 0.0, 1.0), 1.0);
}

//!HOOK RGB
//!BIND EASUTEX_RGB
//!DESC FidelityFX Super Resolution v1.0.2 (RCAS RGB)
//!WHEN OUTPUT.w OUTPUT.h * RGB.w RGB.h * / 1.0 >
//!WIDTH EASUTEX_RGB.w
//!HEIGHT EASUTEX_RGB.h

// User variables - RCAS (RGB)
#define SHARPNESS 0.2 // 0.0 to 2.0
#define FSR_RCAS_DENOISE 1 // 0 or 1
#define FSR_PQ 0 // 0 or 1

#define FSR_RCAS_LIMIT (0.25 - (1.0 / 16.0))

float APrxMedRcpF1(float a) {
	float b = uintBitsToFloat(uint(0x7ef19fff) - floatBitsToUint(a));
	return b * (-b * a + 2.0);
}

float AMax3F1(float x, float y, float z) {
	return max(x, max(y, z));
}

float AMin3F1(float x, float y, float z) {
	return min(x, min(y, z));
}

vec3 AMax3F3(vec3 x, vec3 y, vec3 z) {
	return max(x, max(y, z));
}

vec3 AMin3F3(vec3 x, vec3 y, vec3 z) {
	return min(x, min(y, z));
}

#if (FSR_PQ == 1)

vec3 FromGamma2(vec3 a) {
	return sqrt(sqrt(max(a, vec3(0.0))));
}

#endif

vec4 hook() {
	vec3 b = EASUTEX_RGB_texOff(vec2( 0.0, -1.0)).rgb;
	vec3 d = EASUTEX_RGB_texOff(vec2(-1.0,  0.0)).rgb;
	vec3 e = EASUTEX_RGB_tex(EASUTEX_RGB_pos).rgb;
	vec3 f = EASUTEX_RGB_texOff(vec2( 1.0,  0.0)).rgb;
	vec3 h = EASUTEX_RGB_texOff(vec2( 0.0,  1.0)).rgb;

	vec3 mn1 = min(AMin3F3(b, d, f), h);
	vec3 mx1 = max(AMax3F3(b, d, f), h);

	vec2 peakC = vec2(1.0, -1.0 * 4.0);

	vec3 hitMin = min(mn1, e) / max(4.0 * mx1, vec3(1e-6));
	vec3 hitMax = (peakC.x - max(mx1, e)) / min(4.0 * mn1 + peakC.y, vec3(-1e-6));
	vec3 lobeRGB = max(-hitMin, hitMax);
	float lobe = max(float(-FSR_RCAS_LIMIT), min(AMax3F1(lobeRGB.r, lobeRGB.g, lobeRGB.b), 0.0))
	           * exp2(-clamp(float(SHARPNESS), 0.0, 2.0));

#if (FSR_RCAS_DENOISE == 1)
	const vec3 lw = vec3(0.2126, 0.7152, 0.0722);
	float bL = dot(b, lw), dL = dot(d, lw), eL = dot(e, lw), fL = dot(f, lw), hL = dot(h, lw);
	float rangeL = AMax3F1(AMax3F1(bL, dL, eL), fL, hL) - AMin3F1(AMin3F1(bL, dL, eL), fL, hL);
	if (rangeL > 1e-6) {
		float nz = 0.25 * bL + 0.25 * dL + 0.25 * fL + 0.25 * hL - eL;
		nz = clamp(abs(nz) * APrxMedRcpF1(rangeL), 0.0, 1.0);
		nz = -0.5 * nz + 1.0;
		lobe *= nz;
	}
#endif

	float rcpL = APrxMedRcpF1(4.0 * lobe + 1.0);
	vec3 rgb = clamp((lobe * b + lobe * d + lobe * h + lobe * f + e) * rcpL, 0.0, 1.0);
#if (FSR_PQ == 1)
	rgb = FromGamma2(rgb);
#endif

	return vec4(rgb, 1.0);
}