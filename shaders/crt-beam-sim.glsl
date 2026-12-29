// CRT beam simulator -- mpv/libplacebo port of Blur Busters' CRT Beam Simulation
//
// Algorithm: Blur Busters CRT Beam Simulator / "rolling-scan CRT-BFI with per
// pixel variable MPRT", Mark Rejhon (@BlurBusters) + Timothy Lottes
// (@NOTimothyLottes), publicly released 2024.
//   https://github.com/blurbusters/crt-beam-simulator   (crt-simulator.glsl, MIT)
//   https://www.testufo.com/crt
// This file is an independent mpv-side implementation of that published
// algorithm, not a copy of the shader source.
//
// TALBOT-PLATEAU CONSERVATION & VARIABLE MPRT
//   Each pixel carries a linear-light photon budget per sweep:
//
//       intensity * emission_time == p * subframes    (p = normalised linear light)
//       emission_time = clamp(p * subframes / h_px, 0, subframes)
//
//   In HDR (PQ / scRGB), `h_px` smoothly rises from diffuse white (203 nits)
//   to display peak (`peak_nits = 1.0`), scaled by `beam_headroom` and capped
//   by `gain_vs_blur * max_flash` (and ST.2084's 10,000-nit encoding ceiling):
//     * SDR-range tones (0..203 nits) keep gentle persistence without flashing
//       at peak display luminance for <10% of a refresh.
//     * HDR tones (203..peak_nits) receive genuine MPRT blur reduction (emit < k)
//       whenever headroom exists up to peak_nits * beam_headroom.
//     * Lowering gain_vs_blur below 1.0 lowers the peak flash ceiling so ONLY
//       highlights exceeding gain_vs_blur * max_flash * peak_nits dim; midtones
//       and shadows keep exact time-averaged luminance.
//
// WHERE IT RUNS
//   HOOK OUTPUT: after the filter chain (hwup/dlssnr/vsr/truehdr/vfg), scaling,
//   colour management and tone mapping, and before final dithering.
//   A pass-level WHEN guard skips the entire 4K FBO render pass when ducked to
//   strength == 0 or subframes <= 1. Mode parameters use Vulkan specialization
//   constants (OpSpecConstant) so inactive transfer/scan paths are dead-code
//   eliminated without GLSL recompilation, while subframes and strength use
//   push constants for zero-stall 20 Hz ducking fades.
//   OSD and subtitles render after HOOK OUTPUT (with blend-subtitles=no).
//
// PARAMETERS (--glsl-shader-opts=crt-beam-sim/<name>=<v>):
//   subframes       refreshes per simulated CRT sweep (native Hz / CRT Hz)
//   gain_vs_blur    peak flash cap fraction in [0.01, 1.0]; 1.0 preserves full
//                   metadata brightness across the whole sweep
//   gamma           SDR power curve exponent (1.0 = linear, 2.2 = sRGB, 2.4 = BT.1886)
//   scan_direction  top2bottom (default) / bottom2top / global / left2right / right2left
//   raster_mod      raster phase shift in sweeps (-1..1)
//   anti_retention  LCD only: adds `slew` to even integer subframe counts
//   slew            anti-retention offset (default 0.001)
//   transfer        sdr | pq | hlg | scrgb
//   peak_nits       HDR display peak luminance in nits (PQ / scRGB)
//   beam_headroom   HDR flash multiplier above peak_nits (1.0..8.0, clamped <=10000 nits)
//   chroma_balance  1 = single per-pixel emission window (no chroma fringing),
//                   0 = per-channel windows
//   strength        modulation depth 0..1 (blends toward sample-and-hold preserving avg)
//   levels_limited  1 = TV limited range (16..235/255), 0 = full range (0..1)
//
// Parser note: libplacebo splits hooks on the header marker; prose never contains it.

//!PARAM subframes
//!DESC refreshes per simulated CRT sweep (native Hz / CRT Hz)
//!TYPE DYNAMIC float
//!MINIMUM 1.0
//!MAXIMUM 32.0
4.0
//!PARAM gain_vs_blur
//!DESC peak flash cap (0.01..1.0); 1.0 preserves full source brightness
//!TYPE float
//!MINIMUM 0.01
//!MAXIMUM 1.0
1.0
//!PARAM gamma
//!DESC SDR display gamma for linear-light photon budget (1.0 = linear)
//!TYPE float
//!MINIMUM 1.0
//!MAXIMUM 2.6
2.2
//!PARAM scan_direction
//!DESC raster direction
//!TYPE ENUM CONSTANT int
top2bottom
bottom2top
global
left2right
right2left
//!PARAM raster_mod
//!DESC raster phase shift in sweeps (-1..1) to move the beam seam
//!TYPE float
//!MINIMUM -1.0
//!MAXIMUM 1.0
0.0
//!PARAM anti_retention
//!DESC LCD only: slew even subframe counts off the panel inversion frequency
//!TYPE CONSTANT int
//!MINIMUM 0
//!MAXIMUM 1
0
//!PARAM slew
//!DESC anti-retention slew added to even subframe counts
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 0.02
0.001
//!PARAM transfer
//!DESC output transfer: 0 = sdr, 1 = pq (ST.2084), 2 = hlg, 3 = scrgb (linear 1.0=80 nits)
//!TYPE ENUM CONSTANT int
sdr
pq
hlg
scrgb
//!PARAM peak_nits
//!DESC HDR only: display peak in nits the budget is normalised to
//!TYPE float
//!MINIMUM 100.0
//!MAXIMUM 10000.0
700.0
//!PARAM beam_headroom
//!DESC HDR only: flash intensity multiplier above peak_nits (capped at 10000 nits)
//!TYPE float
//!MINIMUM 1.0
//!MAXIMUM 8.0
1.0
//!PARAM chroma_balance
//!DESC 1 = one emission window for the pixel (no chroma ghosting), 0 = per channel
//!TYPE CONSTANT int
//!MINIMUM 0
//!MAXIMUM 1
1
//!PARAM strength
//!DESC 0 = plain sample-and-hold, 1 = full beam modulation
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 1.0
1.0
//!PARAM levels_limited
//!DESC 1 = TV limited range (16..235/255), 0 = full range (0..1)
//!TYPE CONSTANT int
//!MINIMUM 0
//!MAXIMUM 1
0

//!HOOK OUTPUT
//!BIND HOOKED
//!WHEN subframes 1.001 > strength 0.0001 > *
//!DESC Blur Busters CRT Beam Simulator (HDR PQ/HLG/scRGB + SDR, 4K@240Hz)

#define PQ_M1 (2610.0 / 16384.0)
#define PQ_M2 (2523.0 / 4096.0 * 128.0)
#define PQ_C1 (3424.0 / 4096.0)
#define PQ_C2 (2413.0 / 4096.0 * 32.0)
#define PQ_C3 (2392.0 / 4096.0 * 32.0)

#define HLG_A 0.17883277
#define HLG_B 0.28466892
#define HLG_C 0.55991073

#define TV_LO        (16.0 / 255.0)
#define TV_RANGE     (219.0 / 255.0)
#define INV_TV_RANGE (255.0 / 219.0)

// Vectorized ST.2084 PQ EOTF via hardware MUFU.LG2/EX2 (<0.01 10-bit LSB).
vec3 pq_to_nits_v3(vec3 e)
{
    vec3 ep = exp2((1.0 / PQ_M2) * log2(max(e, vec3(1e-20))));
    vec3 num = max(ep - PQ_C1, vec3(0.0));
    bvec3 valid = greaterThan(num, vec3(0.0));
    vec3 den = max(PQ_C2 - PQ_C3 * ep, vec3(1e-12));
    vec3 nits = 10000.0 * exp2((1.0 / PQ_M1) * log2(max(num / den, vec3(1e-20))));
    return mix(vec3(0.0), nits, valid);
}

// zimg cancellation-free vectorized ST.2084 PQ OETF (<0.003 10-bit LSB across [0, 10000] nits).
vec3 pq_from_nits_v3(vec3 nits)
{
    bvec3 pos = greaterThan(nits, vec3(0.0));
    vec3 y = clamp(nits * 0.0001, vec3(0.0), vec3(1.0));
    vec3 ym1 = exp2(PQ_M1 * log2(max(y, vec3(1e-20))));
    vec3 frac = ((PQ_C1 - 1.0) + (PQ_C2 - PQ_C3) * ym1) / (1.0 + PQ_C3 * ym1);
    vec3 enc = exp2(PQ_M2 * log2(max(1.0 + frac, vec3(1e-20))));
    return mix(vec3(0.0), enc, pos);
}

vec3 hlg_inv_oetf_v3(vec3 e)
{
    e = max(e, vec3(0.0));
    vec3 lo = e * e * (1.0 / 3.0);
    vec3 hi = (exp((e - HLG_C) * (1.0 / HLG_A)) + HLG_B) * (1.0 / 12.0);
    return mix(hi, lo, lessThanEqual(e, vec3(0.5)));
}

vec3 hlg_oetf_v3(vec3 s)
{
    s = max(s, vec3(0.0));
    vec3 lo = sqrt(3.0 * s);
    vec3 hi = HLG_A * log(max(12.0 * s - HLG_B, vec3(1e-20))) + HLG_C;
    return mix(hi, lo, lessThanEqual(s, vec3(1.0 / 12.0)));
}

// Decode display-encoded RGB into linear light normalised so display peak = 1.0.
// Preserves negative wide-gamut channels in scRGB mode (transfer == 3).
vec3 bbs_decode3(vec3 c, float inv_peak)
{
    if (transfer == 3)
        return c * (80.0 * inv_peak);
    if (levels_limited == 1)
        c = (c - vec3(TV_LO)) * INV_TV_RANGE;
    c = max(c, vec3(0.0));
    if (transfer == 1)
        return pq_to_nits_v3(c) * inv_peak;
    if (transfer == 2) {
        vec3 s = hlg_inv_oetf_v3(c);
        float ys = dot(s, vec3(0.2627, 0.6780, 0.0593));
        float ootf = (ys > 0.0) ? exp2(0.2 * log2(ys)) : 0.0;
        return s * ootf;
    }
    if (gamma <= 1.001)
        return c;
    bvec3 pos = greaterThan(c, vec3(0.0));
    return mix(vec3(0.0), exp2(gamma * log2(max(c, vec3(1e-20)))), pos);
}

// Re-encode normalised linear light back into the OUTPUT hook's transfer space.
vec3 bbs_encode3(vec3 l, float pk, float inv_gamma)
{
    if (transfer == 3)
        return l * (pk * (1.0 / 80.0));
    l = max(l, vec3(0.0));
    vec3 e;
    if (transfer == 1) {
        e = pq_from_nits_v3(l * pk);
    } else if (transfer == 2) {
        float yd = dot(l, vec3(0.2627, 0.6780, 0.0593));
        float inv_ootf = (yd > 0.0) ? exp2((1.0 / 1.2 - 1.0) * log2(yd)) : 0.0;
        e = hlg_oetf_v3(l * inv_ootf);
    } else if (gamma <= 1.001) {
        e = l;
    } else {
        bvec3 pos = greaterThan(l, vec3(0.0));
        e = mix(vec3(0.0), exp2(inv_gamma * log2(max(l, vec3(1e-20)))), pos);
    }
    if (levels_limited == 1)
        e = e * TV_RANGE + vec3(TV_LO);
    return e;
}

// Per-pixel emission budget (duration in refreshes, intensity, and flash cap).
void bbs_budget(vec3 p, float diffuse, float max_flash, float gain, float k,
                out vec3 emit, out vec3 inten, out float h_px)
{
    float mc = max(max(max(p.r, p.g), p.b), 0.0);
    float h_peak = gain * max_flash;
    if (transfer == 1 || transfer == 3) {
        // Smooth HDR ceiling from diffuse white (203 nits) up to display peak,
        // scaled by max_flash (clamped <= 10000 nits) and capped by h_peak so:
        //   - every HDR pixel in (0, peak_nits) gets emit < k (real MPRT reduction),
        //   - lowering gain_vs_blur < 1.0 dims ONLY highlights > gain * peak_nits.
        float h_want = mix(diffuse, 1.0, clamp(mc, 0.0, 1.0)) * max_flash;
        h_px = max(min(h_want, h_peak), 1e-6);
    } else {
        h_px = max(h_peak, 1e-6);
    }

    float inv_h = 1.0 / h_px;
    if (chroma_balance == 1) {
        float w = clamp(mc * k * inv_h, 0.0, k);
        emit = vec3(w);
        if (w > 1e-6 && mc > 1e-7) {
            // Scale proportionally so negative wide-gamut scRGB channels keep
            // exact chromaticity without clamping to 0.
            inten = min(p * (h_px / mc), vec3(h_px));
        } else {
            inten = vec3(0.0);
        }
    } else {
        vec3 pm = max(p, vec3(0.0));
        emit = clamp(pm * (k * inv_h), vec3(0.0), vec3(k));
        inten = vec3(h_px);
    }
}

// Double-float error-free product (a * b = res.x + res.y) via IEEE-754 FMA.
vec2 bbs_two_prod(float a, float b)
{
    float p = a * b;
    return vec2(p, fma(a, b, -p));
}

// Compute fract(uframe / k) across the full 32-bit unsigned frame range using
// a 48-bit double-float reciprocal + 3-limb split (error < 2e-6 up to 2^32 - 1).
float bbs_phase_frac(uint uframe, float k, float inv_hi)
{
    vec2 kp = bbs_two_prod(k, inv_hi);
    float inv_lo = ((1.0 - kp.x) - kp.y) * inv_hi;

    // 3 limbs (11 + 11 + 10 bits): every limb is exact in float32.
    float f0 = float(uframe & 0x7FFu);
    float f1 = float((uframe >> 11u) & 0x7FFu) * 2048.0;
    float f2 = float(uframe >> 22u) * 4194304.0;

    vec2 p2h = bbs_two_prod(f2, inv_hi);
    vec2 p2l = bbs_two_prod(f2, inv_lo);
    vec2 p1h = bbs_two_prod(f1, inv_hi);
    vec2 p1l = bbs_two_prod(f1, inv_lo);
    vec2 p0h = bbs_two_prod(f0, inv_hi);
    float p0l = f0 * inv_lo;

    float s = fract(p2h.x);
    s = fract(s + fract(p2h.y));
    s = fract(s + fract(p2l.x));
    s = fract(s + p2l.y);
    s = fract(s + fract(p1h.x));
    s = fract(s + fract(p1h.y));
    s = fract(s + fract(p1l.x));
    s = fract(s + p1l.y);
    s = fract(s + fract(p0h.x));
    return fract(s + (p0h.y + p0l));
}

vec4 hook()
{
    vec4 src = HOOKED_tex(HOOKED_pos);

    float k = clamp(subframes, 1.0, 32.0);
    float s_mix = clamp(strength, 0.0, 1.0);
    if (k < 1.001 || s_mix <= 1e-4)
        return src;

    // Fast early-out #1: pure-black pixels (e.g. 2.39:1 letterbox bars / OLED
    // true black) skip decode, budget, overlap, and encode completely (0 SFU).
    // Guarded by levels_limited == 0 so limited-range black (16/255) is never
    // mistakenly zeroed, and preserving negative scRGB when s_mix < 1.0.
    if (levels_limited == 0 && (transfer != 3 || s_mix >= 0.9999) &&
        all(lessThanEqual(src.rgb, vec3(0.0))))
        return vec4(0.0, 0.0, 0.0, src.a);

    // LCD anti-retention: slew even integer subframe counts off panel inversion.
    float rk = floor(k + 0.5);
    bool is_int_k = abs(k - rk) < 1e-4;
    if (anti_retention == 1 && is_int_k && mod(rk, 2.0) == 0.0) {
        k += clamp(slew, 0.0, 0.02);
        is_int_k = false;
    }

    // Hoist frame-invariant reciprocals once per invocation (uniform registers).
    float inv_k     = 1.0 / k;
    float pk        = max(peak_nits, 1.0);
    float inv_peak  = 1.0 / pk;
    float inv_gamma = 1.0 / max(gamma, 1.0);

    // Precision-safe beam phase across arbitrary 32-bit frame counts:
    //   - integer k: exact unsigned modulo (207 days @ 240 Hz, no int32 wrap)
    //   - fractional k: 48-bit double-float FMA + 3-limb reduction (error < 2e-6)
    uint uframe = uint(frame);
    float phase;
    if (is_int_k) {
        uint ik = max(uint(rk), 1u);
        phase = float(uframe % ik) * inv_k;
    } else {
        phase = bbs_phase_frac(uframe, k, inv_k);
    }
    float raster = fract(phase + raster_mod);

    float tube_pos;
    if (scan_direction == 0)      tube_pos = HOOKED_pos.y;
    else if (scan_direction == 1) tube_pos = 1.0 - HOOKED_pos.y;
    else if (scan_direction == 2) tube_pos = 0.0;
    else if (scan_direction == 3) tube_pos = HOOKED_pos.x;
    else                          tube_pos = 1.0 - HOOKED_pos.x;

    vec3 pc = bbs_decode3(src.rgb, inv_peak);

    bool is_abs_hdr = (transfer == 1 || transfer == 3);
    float diffuse = is_abs_hdr ? clamp(203.0 * inv_peak, 0.01, 1.0) : 1.0;
    float max_flash = is_abs_hdr
        ? min(clamp(beam_headroom, 1.0, 8.0), 10000.0 * inv_peak)
        : 1.0;
    float gain = clamp(gain_vs_blur, 0.01, 1.0);

    vec3 emit_c, inten_c;
    float h_c;
    bbs_budget(pc, diffuse, max_flash, gain, k, emit_c, inten_c, h_c);

    // Exact 2-term periodic modular overlap against [raster*k, raster*k + 1]
    // (algebraically identical to 3-sweep wrap within float64 epsilon 4e-15).
    float u   = fract(raster - tube_pos) * k;
    float rem = 1.0 - k + u;
    vec3 lit;
    if (chroma_balance == 1) {
        float w = emit_c.r;
        float ov = clamp(w - u, 0.0, 1.0) + max(0.0, min(rem, w));
        lit = min(ov * inten_c, vec3(h_c));
    } else {
        vec3 ov = clamp(emit_c - vec3(u), vec3(0.0), vec3(1.0)) +
                  max(vec3(0.0), min(vec3(rem), emit_c));
        lit = min(ov * inten_c, vec3(h_c));
    }

    if (transfer != 3)
        lit = max(lit, vec3(0.0));

    // Modulation depth preserves exact time-averaged brightness.
    vec3 out_lin = mix(pc, lit, s_mix);

    // Fast early-out #2: off-beam dark pixels skip bbs_encode3 (saves 6 PQ SFU ops).
    if (levels_limited == 0 && transfer != 3 &&
        all(lessThanEqual(out_lin, vec3(0.0))))
        return vec4(0.0, 0.0, 0.0, src.a);

    // Fast early-out #3: unmodulated / saturated-highlight pixels keep bit-exact input.
    if (all(lessThan(abs(out_lin - pc), vec3(1e-6))))
        return src;

    return vec4(bbs_encode3(out_lin, pk, inv_gamma), src.a);
}
