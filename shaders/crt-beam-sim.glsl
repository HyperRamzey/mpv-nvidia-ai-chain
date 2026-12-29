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
//   colour management and tone mapping, and before final dithering. Note that
//   unpatched upstream libplacebo resets pass textures every frame, so all
//   three rolling-sweep overlap intervals read the current OUTPUT frame.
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
//!TYPE float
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
//!TYPE ENUM int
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
//!TYPE int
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
//!TYPE ENUM int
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
//!TYPE int
//!MINIMUM 0
//!MAXIMUM 1
1
//!PARAM strength
//!DESC 0 = plain sample-and-hold, 1 = full beam modulation
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
1.0
//!PARAM levels_limited
//!DESC 1 = TV limited range (16..235/255), 0 = full range (0..1)
//!TYPE int
//!MINIMUM 0
//!MAXIMUM 1
0

//!HOOK OUTPUT
//!BIND HOOKED

#define PQ_M1 (2610.0 / 16384.0)
#define PQ_M2 (2523.0 / 4096.0 * 128.0)
#define PQ_C1 (3424.0 / 4096.0)
#define PQ_C2 (2413.0 / 4096.0 * 32.0)
#define PQ_C3 (2392.0 / 4096.0 * 32.0)

#define HLG_A 0.17883277
#define HLG_B 0.28466892
#define HLG_C 0.55991073

#define TV_LO    (16.0 / 255.0)
#define TV_RANGE (219.0 / 255.0)

float pq_to_nits(float e)
{
    float p = pow(max(e, 0.0), 1.0 / PQ_M2);
    return 10000.0 * pow(max(p - PQ_C1, 0.0) / max(PQ_C2 - PQ_C3 * p, 1e-6),
                         1.0 / PQ_M1);
}

float pq_from_nits(float nits)
{
    float y = pow(clamp(nits, 0.0, 10000.0) / 10000.0, PQ_M1);
    return pow((PQ_C1 + PQ_C2 * y) / (1.0 + PQ_C3 * y), PQ_M2);
}

float hlg_inv_oetf(float e)
{
    e = max(e, 0.0);
    return (e <= 0.5) ? (e * e / 3.0) : ((exp((e - HLG_C) / HLG_A) + HLG_B) / 12.0);
}

float hlg_oetf(float s)
{
    s = max(s, 0.0);
    return (s <= 1.0 / 12.0) ? sqrt(3.0 * s) : (HLG_A * log(12.0 * s - HLG_B) + HLG_C);
}

// Decode display-encoded RGB into linear light normalised so display peak = 1.0.
// Preserves negative wide-gamut channels in scRGB mode (transfer == 3).
vec3 bbs_decode3(vec3 c)
{
    if (transfer == 3)
        return c * (80.0 / max(peak_nits, 1.0));
    if (levels_limited == 1)
        c = (c - vec3(TV_LO)) / TV_RANGE;
    c = max(c, vec3(0.0));
    if (transfer == 1) {
        float inv_peak = 1.0 / max(peak_nits, 1.0);
        return vec3(pq_to_nits(c.r), pq_to_nits(c.g), pq_to_nits(c.b)) * inv_peak;
    }
    if (transfer == 2) {
        vec3 s = vec3(hlg_inv_oetf(c.r), hlg_inv_oetf(c.g), hlg_inv_oetf(c.b));
        float ys = dot(s, vec3(0.2627, 0.6780, 0.0593));
        float ootf = (ys > 0.0) ? pow(ys, 0.2) : 0.0;
        return s * ootf;
    }
    if (gamma <= 1.001)
        return c;
    return pow(c, vec3(gamma));
}

// Re-encode normalised linear light back into the OUTPUT hook's transfer space.
vec3 bbs_encode3(vec3 l)
{
    if (transfer == 3)
        return l * (max(peak_nits, 1.0) / 80.0);
    l = max(l, vec3(0.0));
    vec3 e;
    if (transfer == 1) {
        float pk = max(peak_nits, 1.0);
        e = vec3(pq_from_nits(l.r * pk), pq_from_nits(l.g * pk), pq_from_nits(l.b * pk));
    } else if (transfer == 2) {
        float yd = dot(l, vec3(0.2627, 0.6780, 0.0593));
        float inv_ootf = (yd > 0.0) ? pow(yd, 1.0 / 1.2 - 1.0) : 0.0;
        vec3 s = l * inv_ootf;
        e = vec3(hlg_oetf(s.r), hlg_oetf(s.g), hlg_oetf(s.b));
    } else if (gamma <= 1.001) {
        e = l;
    } else {
        e = pow(l, vec3(1.0 / gamma));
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

    if (chroma_balance == 1) {
        float w = clamp(mc * k / h_px, 0.0, k);
        emit = vec3(w);
        if (w > 1e-6 && mc > 1e-7) {
            // Scale proportionally so negative wide-gamut scRGB channels keep
            // exact chromaticity without clamping to 0.
            float scale = min(h_px / mc, h_px / max(mc, 1e-7));
            inten = min(p * scale, vec3(h_px));
        } else {
            inten = vec3(0.0);
        }
    } else {
        vec3 pm = max(p, vec3(0.0));
        emit = clamp(pm * k / h_px, vec3(0.0), vec3(k));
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
// double-float reciprocal + two-limb split (error < 2e-6 up to 2^32 - 1 frames).
float bbs_phase_frac(uint uframe, float k)
{
    float inv_hi = 1.0 / k;
    vec2 kp = bbs_two_prod(k, inv_hi);
    float inv_lo = ((1.0 - kp.x) - kp.y) * inv_hi;

    float u_hi = float(uframe >> 16u) * 65536.0;
    float u_lo = float(uframe & 0xFFFFu);

    vec2 t1 = bbs_two_prod(u_hi, inv_hi);
    vec2 t2 = bbs_two_prod(u_hi, inv_lo);
    vec2 t3 = bbs_two_prod(u_lo, inv_hi);
    float t4 = u_lo * inv_lo;

    float s = fract(t1.x);
    s = fract(s + fract(t1.y));
    s = fract(s + fract(t2.x));
    s = fract(s + (t2.y + t4));
    s = fract(s + fract(t3.x));
    return fract(s + t3.y);
}

vec4 hook()
{
    vec4 src = HOOKED_tex(HOOKED_pos);

    float k = clamp(subframes, 1.0, 32.0);
    if (k < 1.001)
        return src;

    // LCD anti-retention: slew even integer subframe counts off panel inversion.
    float rk = floor(k + 0.5);
    bool is_int_k = abs(k - rk) < 1e-4;
    if (anti_retention == 1 && is_int_k && mod(rk, 2.0) == 0.0) {
        k += clamp(slew, 0.0, 0.02);
        is_int_k = false;
    }

    // Precision-safe beam phase across arbitrary 32-bit frame counts:
    //   - integer k: exact unsigned modulo (no negative phase on int32 wrap)
    //   - fractional k: double-float FMA reduction (never loses precision at 2h
    //     or freezes at frame = 2^24 on OLEDs).
    uint uframe = uint(frame);
    float phase;
    if (is_int_k) {
        uint ik = max(uint(rk), 1u);
        phase = float(uframe % ik) / float(ik);
    } else {
        phase = bbs_phase_frac(uframe, k);
    }
    float raster = fract(phase + raster_mod);

    float f_start = raster * k;
    float f_end   = f_start + 1.0;

    float tube_pos;
    if (scan_direction == 0)      tube_pos = HOOKED_pos.y;
    else if (scan_direction == 1) tube_pos = 1.0 - HOOKED_pos.y;
    else if (scan_direction == 2) tube_pos = 0.0;
    else if (scan_direction == 3) tube_pos = HOOKED_pos.x;
    else                          tube_pos = 1.0 - HOOKED_pos.x;

    vec3 pc = bbs_decode3(src.rgb);

    float pk = max(peak_nits, 1.0);
    bool is_abs_hdr = (transfer == 1 || transfer == 3);
    float diffuse = is_abs_hdr ? clamp(203.0 / pk, 0.01, 1.0) : 1.0;
    float max_flash = is_abs_hdr
        ? min(clamp(beam_headroom, 1.0, 8.0), 10000.0 / pk)
        : 1.0;
    float gain = clamp(gain_vs_blur, 0.01, 1.0);

    vec3 emit_c, inten_c;
    float h_c;
    bbs_budget(pc, diffuse, max_flash, gain, k, emit_c, inten_c, h_c);

    float tube_frame = tube_pos * k;

    // Sum overlap of the pixel's emission interval across trailing, current,
    // and next sweeps against the current display refresh window [f_start, f_end].
    vec3 lit = vec3(0.0);
    lit += clamp(min(vec3(tube_frame - k) + emit_c, vec3(f_end)) -
                 max(vec3(tube_frame - k), vec3(f_start)),
                 vec3(0.0), vec3(1.0)) * inten_c;
    lit += clamp(min(vec3(tube_frame) + emit_c, vec3(f_end)) -
                 max(vec3(tube_frame), vec3(f_start)),
                 vec3(0.0), vec3(1.0)) * inten_c;
    lit += clamp(min(vec3(tube_frame + k) + emit_c, vec3(f_end)) -
                 max(vec3(tube_frame + k), vec3(f_start)),
                 vec3(0.0), vec3(1.0)) * inten_c;

    lit = min(lit, vec3(h_c));
    if (transfer != 3)
        lit = max(lit, vec3(0.0));

    // Modulation depth preserves exact time-averaged brightness.
    lit = mix(pc, lit, clamp(strength, 0.0, 1.0));

    return vec4(bbs_encode3(lit), src.a);
}
