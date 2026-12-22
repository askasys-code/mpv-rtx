// =========================================================================
// Horizontal Mirror (Flip) Shader for MPV (vo=gpu-next / libplacebo)
// Works with HW decoding (d3d11va), RTX VSR, RTX True HDR & transparent PNGs
// =========================================================================

//!PARAM FlipAxis
//!DESC Mirror axis in source space (0 = horizontal, 1 = vertical for 90/270 rot)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.0

//!HOOK MAIN
//!BIND HOOKED
//!DESC Horizontal Mirror (Flip)

vec4 hook() {
    vec2 pos = HOOKED_pos;
    if (FlipAxis < 0.5) {
        pos.x = 1.0 - pos.x;
    } else {
        pos.y = 1.0 - pos.y;
    }
    return HOOKED_tex(pos);
}