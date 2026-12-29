"""GLSL compilation, precision, early-out, and math checks for shaders/crt-beam-sim.glsl."""

import math
import re
import shutil
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SHADER_PATH = REPO_ROOT / "shaders" / "crt-beam-sim.glsl"

PQ_M1 = 2610.0 / 16384.0
PQ_M2 = 2523.0 / 4096.0 * 128.0
PQ_C1 = 3424.0 / 4096.0
PQ_C2 = 2413.0 / 4096.0 * 32.0
PQ_C3 = 2392.0 / 4096.0 * 32.0
TV_LO = 16.0 / 255.0
TV_RANGE = 219.0 / 255.0


def f32(x):
    return struct.unpack("<f", struct.pack("<f", x))[0]


def fract32(x):
    xf = f32(x)
    return f32(xf - f32(math.floor(xf)))


def two_prod_f32(a, b):
    af, bf = f32(a), f32(b)
    p = f32(af * bf)
    # Matches IEEE-754 GLSL fma(a, b, -p).
    err = f32(af * bf - p)
    return p, err


def pq_oetf_ref64(nits):
    if nits <= 0.0:
        return 0.0
    y = min(max(nits / 10000.0, 0.0), 1.0)
    ym1 = y ** PQ_M1
    return ((PQ_C1 + PQ_C2 * ym1) / (1.0 + PQ_C3 * ym1)) ** PQ_M2


def pq_eotf_ref64(e):
    if e <= 0.0:
        return 0.0
    p = e ** (1.0 / PQ_M2)
    num = max(p - PQ_C1, 0.0)
    den = max(PQ_C2 - PQ_C3 * p, 1e-12)
    return 10000.0 * ((num / den) ** (1.0 / PQ_M1))


def pq_eotf_f32(e):
    ef = f32(e)
    ep = f32(2.0 ** f32(f32(1.0 / PQ_M2) * f32(math.log2(max(ef, f32(1e-20))))))
    num = f32(max(f32(ep - f32(PQ_C1)), f32(0.0)))
    if num <= 0.0:
        return f32(0.0)
    den = f32(max(f32(f32(PQ_C2) - f32(f32(PQ_C3) * ep)), f32(1e-12)))
    return f32(
        f32(10000.0)
        * f32(2.0 ** f32(f32(1.0 / PQ_M1) * f32(math.log2(max(f32(num / den), f32(1e-20))))))
    )


def pq_oetf_zimg_f32(nits):
    nf = f32(nits)
    if nf <= 0.0:
        return f32(0.0)
    y = f32(min(max(f32(nf * f32(0.0001)), 0.0), 1.0))
    ym1 = f32(2.0 ** f32(f32(PQ_M1) * f32(math.log2(max(y, f32(1e-20))))))
    frac = f32(
        f32(f32(PQ_C1 - 1.0) + f32(f32(PQ_C2 - PQ_C3) * ym1))
        / f32(1.0 + f32(f32(PQ_C3) * ym1))
    )
    return f32(2.0 ** f32(f32(PQ_M2) * f32(math.log2(max(f32(1.0 + frac), f32(1e-20))))))


def bbs_budget(p, peak_nits, beam_headroom, gain_vs_blur, k, chroma_balance, transfer):
    mc = max(max(p), 0.0)
    pk = max(peak_nits, 1.0)
    is_abs_hdr = transfer in (1, 3)
    diffuse = min(max(203.0 / pk, 0.01), 1.0) if is_abs_hdr else 1.0
    max_flash = min(min(max(beam_headroom, 1.0), 8.0), 10000.0 / pk) if is_abs_hdr else 1.0
    gain = min(max(gain_vs_blur, 0.01), 1.0)
    h_peak = gain * max_flash
    if is_abs_hdr:
        t = min(max(mc, 0.0), 1.0)
        h_want = (diffuse + (1.0 - diffuse) * t) * max_flash
        h_px = max(min(h_want, h_peak), 1e-6)
    else:
        h_px = max(h_peak, 1e-6)

    if chroma_balance == 1:
        w = min(max(mc * k / h_px, 0.0), k)
        emit = [w, w, w]
        if w > 1e-6 and mc > 1e-7:
            scale = h_px / mc
            inten = [min(v * scale, h_px) for v in p]
        else:
            inten = [0.0, 0.0, 0.0]
    else:
        pm = [max(v, 0.0) for v in p]
        emit = [min(max(v * k / h_px, 0.0), k) for v in pm]
        inten = [h_px, h_px, h_px]
    return emit, inten, h_px


def overlap_2term(raster, tube_pos, k, w):
    d = raster - tube_pos
    u = (d - math.floor(d)) * k
    rem = 1.0 - k + u
    return min(max(w - u, 0.0), 1.0) + max(0.0, min(rem, w))


def sweep_avg(p, peak_nits, beam_headroom, gain_vs_blur, k, chroma_balance, transfer):
    emit, inten, h_px = bbs_budget(
        p, peak_nits, beam_headroom, gain_vs_blur, k, chroma_balance, transfer
    )
    n_phases = 200 if abs(k - round(k)) > 1e-4 else int(round(k))
    steps = 40
    total = [0.0, 0.0, 0.0]
    for ph in range(n_phases):
        raster = (ph / n_phases) if abs(k - round(k)) > 1e-4 else (ph / k)
        for s in range(steps):
            tp = s / steps
            for c in range(3):
                ov = overlap_2term(raster, tp, k, emit[c])
                val = min(ov * inten[c], h_px)
                if transfer != 3:
                    val = max(val, 0.0)
                total[c] += val
    return [v / (n_phases * steps) for v in total]


def simulate_hook_pixel(
    src_rgb,
    *,
    raster,
    tube_pos,
    k=3.0,
    strength=1.0,
    transfer=1,
    peak_nits=700.0,
    beam_headroom=1.0,
    gain_vs_blur=1.0,
    gamma=2.2,
    chroma_balance=1,
    levels_limited=0,
):
    """Mirror hook() early-out and decode/encode semantics in Python."""
    if k < 1.001 or strength <= 1e-4:
        return list(src_rgb), "pass_skip"

    # Early-out #1: pure black before decode (must respect levels_limited == 0).
    if (
        levels_limited == 0
        and (transfer != 3 or strength >= 0.9999)
        and all(v <= 0.0 for v in src_rgb)
    ):
        return [0.0, 0.0, 0.0], "early_black"

    pk = max(peak_nits, 1.0)
    inv_peak = 1.0 / pk

    # Decode
    if transfer == 3:
        pc = [v * (80.0 * inv_peak) for v in src_rgb]
    else:
        c = list(src_rgb)
        if levels_limited == 1:
            c = [(v - TV_LO) / TV_RANGE for v in c]
        c = [max(v, 0.0) for v in c]
        if transfer == 1:
            pc = [pq_eotf_f32(v) * inv_peak for v in c]
        else:
            pc = [v ** gamma if v > 0.0 else 0.0 for v in c]

    emit, inten, h_px = bbs_budget(
        pc, peak_nits, beam_headroom, gain_vs_blur, k, chroma_balance, transfer
    )
    lit = []
    for ch in range(3):
        ov = overlap_2term(raster, tube_pos, k, emit[ch])
        val = min(ov * inten[ch], h_px)
        if transfer != 3:
            val = max(val, 0.0)
        lit.append(val)

    out_lin = [pc[i] + (lit[i] - pc[i]) * strength for i in range(3)]

    # Early-out #2: off-beam dark before encode.
    if levels_limited == 0 and transfer != 3 and all(v <= 0.0 for v in out_lin):
        return [0.0, 0.0, 0.0], "early_offbeam"

    # Early-out #3: unmodulated / saturated highlight before encode.
    if all(abs(out_lin[i] - pc[i]) < 1e-6 for i in range(3)):
        return list(src_rgb), "early_unmod"

    # Encode
    if transfer == 3:
        return [v * (pk / 80.0) for v in out_lin], "encoded"
    out_lin = [max(v, 0.0) for v in out_lin]
    if transfer == 1:
        enc = [pq_oetf_zimg_f32(v * pk) for v in out_lin]
    else:
        enc = [v ** (1.0 / gamma) if v > 0.0 else 0.0 for v in out_lin]
    if levels_limited == 1:
        enc = [v * TV_RANGE + TV_LO for v in enc]
    return enc, "encoded"


def phase_3limb_df_f32(uframe, k):
    kf = f32(k)
    inv_hi = f32(1.0 / kf)
    kp_x, kp_y = two_prod_f32(kf, inv_hi)
    inv_lo = f32(f32(f32(1.0 - kp_x) - kp_y) * inv_hi)

    f0 = f32(uframe & 0x7FF)
    f1 = f32(((uframe >> 11) & 0x7FF) * 2048.0)
    f2 = f32((uframe >> 22) * 4194304.0)

    p2h_x, p2h_y = two_prod_f32(f2, inv_hi)
    p2l_x, p2l_y = two_prod_f32(f2, inv_lo)
    p1h_x, p1h_y = two_prod_f32(f1, inv_hi)
    p1l_x, p1l_y = two_prod_f32(f1, inv_lo)
    p0h_x, p0h_y = two_prod_f32(f0, inv_hi)
    p0l = f32(f0 * inv_lo)

    s = fract32(p2h_x)
    s = fract32(f32(s + fract32(p2h_y)))
    s = fract32(f32(s + fract32(p2l_x)))
    s = fract32(f32(s + p2l_y))
    s = fract32(f32(s + fract32(p1h_x)))
    s = fract32(f32(s + fract32(p1h_y)))
    s = fract32(f32(s + fract32(p1l_x)))
    s = fract32(f32(s + p1l_y))
    s = fract32(f32(s + fract32(p0h_x)))
    return fract32(f32(s + f32(p0h_y + p0l)))


class BeamShaderTests(unittest.TestCase):
    def test_shader_compiles_with_glslc_all_spec_variants(self):
        glslc = shutil.which("glslc")
        if not glslc:
            self.skipTest("glslc not installed")
        src = SHADER_PATH.read_text(encoding="utf-8")
        body_lines = []
        in_body = False
        for line in src.splitlines():
            if line.startswith("//!HOOK"):
                in_body = True
                continue
            if line.startswith("//!"):
                continue
            if in_body:
                body_lines.append(line)

        with tempfile.TemporaryDirectory() as tmp:
            # Mirror libplacebo custom_mpv.c:1415-1430 enum #defines, OpSpecConstant,
            # and push constants across all 4 transfer modes + chroma/levels variants.
            variants = [
                (0, 1, 0),
                (1, 1, 0),
                (1, 0, 1),
                (2, 1, 0),
                (3, 1, 0),
            ]
            for idx, (tr, cb, lim) in enumerate(variants):
                wrapper = "\n".join([
                    "#version 450",
                    "#define top2bottom 0",
                    "#define bottom2top 1",
                    "#define global 2",
                    "#define left2right 3",
                    "#define right2left 4",
                    "#define sdr 0",
                    "#define pq 1",
                    "#define hlg 2",
                    "#define scrgb 3",
                    "layout(location = 0) in vec2 HOOKED_pos;",
                    "layout(location = 0) out vec4 fragColor;",
                    "layout(binding = 0) uniform sampler2D HOOKED_raw;",
                    "vec4 HOOKED_tex(vec2 p) { return texture(HOOKED_raw, p); }",
                    "layout(constant_id = 0) const int scan_direction = 0;",
                    "layout(constant_id = 1) const int anti_retention = 0;",
                    f"layout(constant_id = 2) const int transfer = {tr};",
                    f"layout(constant_id = 3) const int chroma_balance = {cb};",
                    f"layout(constant_id = 4) const int levels_limited = {lim};",
                    "layout(std430, push_constant) uniform PushC {",
                    "    float subframes; float strength; int frame;",
                    "};",
                    "layout(std140, binding = 1) uniform Params {",
                    "    float gain_vs_blur; float gamma; float raster_mod; float slew;",
                    "    float peak_nits; float beam_headroom;",
                    "};",
                    *body_lines,
                    "void main() { fragColor = hook(); }",
                ])
                frag = Path(tmp) / f"crt_{idx}.frag"
                spv = Path(tmp) / f"crt_{idx}.spv"
                frag.write_text(wrapper, encoding="utf-8")
                res = subprocess.run(
                    [glslc, "-O", "-Werror", "-fshader-stage=fragment", str(frag), "-o", str(spv)],
                    capture_output=True, text=True, check=False,
                )
                self.assertEqual(res.returncode, 0, f"glslc failed (tr={tr}):\n{res.stderr}")
                self.assertEqual(res.stderr.strip(), "", f"glslc warnings (tr={tr}):\n{res.stderr}")
                self.assertGreater(spv.stat().st_size, 0)

    def test_shader_structure_when_guard_and_spec_constants(self):
        src = SHADER_PATH.read_text(encoding="utf-8")
        # Pass-skip //!WHEN guard
        self.assertIn("//!WHEN subframes 1.001 > strength 0.0001 > *", src)
        # Vulkan specialization constants & push constants
        self.assertRegex(
            src,
            re.compile(r"//!PARAM subframes\n//!DESC[^\n]+\n//!TYPE DYNAMIC float"),
        )
        self.assertRegex(
            src,
            re.compile(r"//!PARAM strength\n//!DESC[^\n]+\n//!TYPE DYNAMIC float"),
        )
        self.assertRegex(
            src,
            re.compile(r"//!PARAM transfer\n//!DESC[^\n]+\n//!TYPE ENUM CONSTANT int\nsdr\npq\nhlg\nscrgb"),
        )
        self.assertRegex(
            src,
            re.compile(
                r"//!PARAM scan_direction\n//!DESC[^\n]+\n//!TYPE ENUM CONSTANT int\n"
                r"top2bottom\nbottom2top\nglobal\nleft2right\nright2left"
            ),
        )
        for const_param in ("anti_retention", "chroma_balance", "levels_limited"):
            self.assertRegex(
                src,
                re.compile(rf"//!PARAM {const_param}\n//!DESC[^\n]+\n//!TYPE CONSTANT int"),
            )
        # zimg cancellation-free PQ OETF, hoisted reciprocals, 3-limb DF phase, 3 early-outs
        self.assertIn("((PQ_C1 - 1.0) + (PQ_C2 - PQ_C3) * ym1) / (1.0 + PQ_C3 * ym1)", src)
        self.assertIn("float inv_k", src)
        self.assertIn("float inv_peak", src)
        self.assertIn("float inv_gamma", src)
        self.assertIn("uint uframe = uint(frame);", src)
        self.assertIn("float bbs_phase_frac(", src)
        self.assertIn("uframe >> 22u", src)
        self.assertIn("all(lessThanEqual(src.rgb, vec3(0.0)))", src)
        self.assertIn("all(lessThanEqual(out_lin, vec3(0.0)))", src)
        self.assertIn("all(lessThan(abs(out_lin - pc), vec3(1e-6)))", src)
        self.assertNotIn("src_prev", src)

    def test_zimg_pq_oetf_and_eotf_accuracy(self):
        # Verify < 0.02 10-bit LSB error across all 4,096 12-bit codes [0, 10000] nits.
        max_oetf_lsb = 0.0
        max_rt_lsb = 0.0
        for code in range(4096):
            e = code / 4095.0
            nits = pq_eotf_ref64(e)
            enc_ref = pq_oetf_ref64(nits)
            enc_zimg = pq_oetf_zimg_f32(nits)
            max_oetf_lsb = max(max_oetf_lsb, abs(enc_zimg - enc_ref) * 1023.0)
            rt = pq_oetf_zimg_f32(pq_eotf_f32(e))
            max_rt_lsb = max(max_rt_lsb, abs(rt - e) * 1023.0)
        self.assertLess(max_oetf_lsb, 0.02, f"zimg PQ OETF err={max_oetf_lsb} LSB")
        self.assertLess(max_rt_lsb, 0.02, f"PQ round-trip err={max_rt_lsb} LSB")
        self.assertEqual(pq_oetf_zimg_f32(0.0), 0.0)
        self.assertAlmostEqual(pq_oetf_zimg_f32(10000.0), 1.0, places=6)

    def test_three_fast_early_outs_and_limited_black_safety(self):
        # Early-out #1: full-range pure black skips decode/encode even at strength=0.333
        out, path = simulate_hook_pixel(
            [0.0, 0.0, 0.0], raster=0.0, tube_pos=0.5, k=3.0, strength=0.333, transfer=1, levels_limited=0
        )
        self.assertEqual(path, "early_black")
        self.assertEqual(out, [0.0, 0.0, 0.0])

        # Limited-range TV black (16/255) MUST NOT be zeroed to 0.0!
        out_tv, path_tv = simulate_hook_pixel(
            [TV_LO, TV_LO, TV_LO], raster=0.0, tube_pos=0.5, k=3.0, strength=1.0, transfer=1, levels_limited=1
        )
        self.assertNotEqual(path_tv, "early_black")
        self.assertNotEqual(path_tv, "early_offbeam")
        for c in out_tv:
            self.assertAlmostEqual(c, TV_LO, places=5)

        # Limited-range off-beam lit pixel MUST encode to TV black (16/255), NOT 0.0!
        mid_tv = pq_oetf_zimg_f32(100.0) * TV_RANGE + TV_LO
        out_tv_off, path_tv_off = simulate_hook_pixel(
            [mid_tv, mid_tv, mid_tv], raster=0.0, tube_pos=0.5, k=4.0, strength=1.0, transfer=1, levels_limited=1
        )
        self.assertEqual(path_tv_off, "encoded")
        for c in out_tv_off:
            self.assertAlmostEqual(c, TV_LO, places=5)

        # Early-out #2: off-beam dark pixel at strength=1.0 skips encode
        mid_pq = pq_oetf_zimg_f32(100.0)
        out_off, path_off = simulate_hook_pixel(
            [mid_pq, mid_pq, mid_pq], raster=0.0, tube_pos=0.5, k=4.0, strength=1.0, transfer=1, levels_limited=0
        )
        self.assertEqual(path_off, "early_offbeam")
        self.assertEqual(out_off, [0.0, 0.0, 0.0])

        # Early-out #3: saturated peak highlight (w == k, 100% duty) returns exact src
        peak_pq = pq_oetf_zimg_f32(700.0)
        out_sat, path_sat = simulate_hook_pixel(
            [peak_pq, peak_pq, peak_pq], raster=0.25, tube_pos=0.5, k=3.0, strength=1.0, transfer=1, levels_limited=0
        )
        self.assertEqual(path_sat, "early_unmod")
        self.assertEqual(out_sat, [peak_pq, peak_pq, peak_pq])

        # scRGB negative wide-gamut channels with strength < 1.0 are never clipped by early-out #2
        neg_scrgb = [-0.04, 0.0, -0.02]
        out_neg, path_neg = simulate_hook_pixel(
            neg_scrgb, raster=0.0, tube_pos=0.5, k=3.0, strength=0.5, transfer=3, levels_limited=0
        )
        self.assertEqual(path_neg, "encoded")
        self.assertAlmostEqual(out_neg[0], -0.02, places=6)
        self.assertAlmostEqual(out_neg[2], -0.01, places=6)

    def test_2term_overlap_matches_3interval_formula(self):
        max_err = 0.0
        for k in (1.001, 1.1458, 2.0, 3.0, 4.001, 12.0):
            for ri in range(17):
                raster = ri / 17.0
                f0, f1 = raster * k, raster * k + 1.0
                for ti in range(17):
                    tp = ti / 16.0
                    tf = tp * k
                    for wi in range(11):
                        w = (wi / 10.0) * k
                        ov3 = (
                            min(max(min(tf - k + w, f1) - max(tf - k, f0), 0.0), 1.0)
                            + min(max(min(tf + w, f1) - max(tf, f0), 0.0), 1.0)
                            + min(max(min(tf + k + w, f1) - max(tf + k, f0), 0.0), 1.0)
                        )
                        ov2 = overlap_2term(raster, tp, k, w)
                        max_err = max(max_err, abs(ov3 - ov2))
        self.assertLess(max_err, 1e-12)

    def test_pq_mid_hdr_gets_real_mprt_compression(self):
        for nits in (203.0, 350.0, 500.0, 630.0):
            p = [nits / 700.0] * 3
            emit, _, _ = bbs_budget(p, 700.0, 1.0, 1.0, 3.0, 1, transfer=1)
            self.assertLess(emit[0], 3.0 - 0.02, f"{nits} nits had no blur reduction")

    def test_gain_vs_blur_only_dims_highlights_above_cap(self):
        p_mid = [400.0 / 700.0] * 3
        avg_mid = sweep_avg(p_mid, 700.0, 1.0, 0.8, 3, 1, transfer=1)
        self.assertAlmostEqual(avg_mid[0], p_mid[0], places=4)

        p_hi = [650.0 / 700.0] * 3
        avg_hi = sweep_avg(p_hi, 700.0, 1.0, 0.8, 3, 1, transfer=1)
        self.assertAlmostEqual(avg_hi[0], 0.8, places=4)

    def test_pq_st2084_10000_nit_clamp_conserves_light(self):
        p = [0.5, 0.5, 0.5]
        _, inten, h_px = bbs_budget(p, 4000.0, 4.0, 1.0, 3.0, 1, transfer=1)
        self.assertLessEqual(h_px * 4000.0, 10000.0 + 1e-4)
        self.assertLessEqual(inten[0] * 4000.0, 10000.0 + 1e-4)
        avg = sweep_avg(p, 4000.0, 4.0, 1.0, 3, 1, transfer=1)
        self.assertAlmostEqual(avg[0], 0.5, places=4)

    def test_fractional_k_conservation_and_3limb_df_phase_precision(self):
        for k in (1.001, 1.1458, 2.001, 2.5, 3.001, 7.123456):
            kf = f32(k)
            for frame in (0, 3910, 1_728_000, 16_777_216, 16_777_217, 2_147_483_648, 4_294_967_295):
                got = phase_3limb_df_f32(frame, kf)
                want = (frame / kf) % 1.0
                diff = min(abs(got - want), 1.0 - abs(got - want))
                self.assertLess(diff, 2e-6, f"phase drift at frame={frame} k={k}: got={got} want={want}")
            # Must advance past 2^24 by exact 1/k step (old float(frame) froze at 2^24).
            p0 = phase_3limb_df_f32(16_777_216, kf)
            p1 = phase_3limb_df_f32(16_777_217, kf)
            got_step = (p1 - p0) % 1.0
            want_step = (1.0 / kf) % 1.0
            step_err = min(abs(got_step - want_step), 1.0 - abs(got_step - want_step))
            self.assertLess(step_err, 1e-5, f"phase step wrong at 2^24 for k={k}: got={got_step} want={want_step}")

        avg = sweep_avg([0.3, 0.2, 0.1], 700.0, 1.0, 1.0, 1.1458, 1, transfer=1)
        for got, want in zip(avg, [0.3, 0.2, 0.1], strict=True):
            self.assertAlmostEqual(got, want, delta=0.01)

    def test_scrgb_preserves_negative_wide_gamut_channels(self):
        p = [-0.08, 0.60, -0.04]
        avg = sweep_avg(p, 700.0, 1.0, 1.0, 3, 1, transfer=3)
        for c in range(3):
            self.assertAlmostEqual(avg[c], p[c], places=4)


if __name__ == "__main__":
    unittest.main()
