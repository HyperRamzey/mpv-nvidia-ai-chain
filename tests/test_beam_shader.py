"""GLSL compilation and math checks for shaders/crt-beam-sim.glsl."""

import math
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SHADER_PATH = REPO_ROOT / "shaders" / "crt-beam-sim.glsl"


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


def sweep_avg(p, peak_nits, beam_headroom, gain_vs_blur, k, chroma_balance, transfer):
    emit, inten, h_px = bbs_budget(
        p, peak_nits, beam_headroom, gain_vs_blur, k, chroma_balance, transfer
    )
    n_phases = 200 if abs(k - round(k)) > 1e-4 else int(round(k))
    steps = 40
    total = [0.0, 0.0, 0.0]
    for ph in range(n_phases):
        raster = (ph / n_phases) if abs(k - round(k)) > 1e-4 else (ph / k)
        f0 = raster * k
        f1 = f0 + 1.0
        for s in range(steps):
            tf = (s / steps) * k
            for c in range(3):
                w = emit[c]
                ov = (
                    min(max(min(tf - k + w, f1) - max(tf - k, f0), 0.0), 1.0)
                    + min(max(min(tf + w, f1) - max(tf, f0), 0.0), 1.0)
                    + min(max(min(tf + k + w, f1) - max(tf + k, f0), 0.0), 1.0)
                )
                val = min(ov * inten[c], h_px)
                if transfer != 3:
                    val = max(val, 0.0)
                total[c] += val
    return [v / (n_phases * steps) for v in total]


def f32(x):
    import struct
    return struct.unpack("<f", struct.pack("<f", x))[0]


def fract32(x):
    xf = f32(x)
    return f32(xf - f32(math.floor(xf)))


def two_prod_f32(a, b):
    af, bf = f32(a), f32(b)
    p = f32(af * bf)
    # Matches IEEE-754 GLSL fma(a, b, -p)
    err = f32(af * bf - p)
    return p, err


def phase_df_f32(uframe, k):
    kf = f32(k)
    inv_hi = f32(1.0 / kf)
    kp_x, kp_y = two_prod_f32(kf, inv_hi)
    inv_lo = f32(f32(f32(1.0 - kp_x) - kp_y) * inv_hi)

    u_hi = f32((uframe >> 16) * 65536.0)
    u_lo = f32(uframe & 0xFFFF)

    t1_x, t1_y = two_prod_f32(u_hi, inv_hi)
    t2_x, t2_y = two_prod_f32(u_hi, inv_lo)
    t3_x, t3_y = two_prod_f32(u_lo, inv_hi)
    t4 = f32(u_lo * inv_lo)

    s = fract32(t1_x)
    s = fract32(f32(s + fract32(t1_y)))
    s = fract32(f32(s + fract32(t2_x)))
    s = fract32(f32(s + f32(t2_y + t4)))
    s = fract32(f32(s + fract32(t3_x)))
    return fract32(f32(s + t3_y))


class BeamShaderTests(unittest.TestCase):
    def test_shader_compiles_with_glslc(self):
        glslc = shutil.which("glslc")
        if not glslc:
            self.skipTest("glslc not installed")
        src = SHADER_PATH.read_text(encoding="utf-8")
        # Strip libplacebo //! header lines and parameter default value lines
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
        wrapper = "\n".join([
            "#version 450",
            "layout(location = 0) in vec2 HOOKED_pos;",
            "layout(location = 0) out vec4 fragColor;",
            "layout(binding = 0) uniform sampler2D HOOKED_raw;",
            "vec4 HOOKED_tex(vec2 p) { return texture(HOOKED_raw, p); }",
            "layout(std140, binding = 1) uniform Params {",
            "    float subframes; float gain_vs_blur; float gamma; int scan_direction;",
            "    float raster_mod; int anti_retention; float slew; int transfer;",
            "    float peak_nits; float beam_headroom; int chroma_balance; float strength;",
            "    int levels_limited; int frame;",
            "};",
            *body_lines,
            "void main() { fragColor = hook(); }",
        ])
        with tempfile.TemporaryDirectory() as tmp:
            frag = Path(tmp) / "crt.frag"
            spv = Path(tmp) / "crt.spv"
            frag.write_text(wrapper, encoding="utf-8")
            res = subprocess.run(
                [glslc, "-fshader-stage=fragment", str(frag), "-o", str(spv)],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res.returncode, 0, f"glslc failed:\n{res.stderr}")
            self.assertGreater(spv.stat().st_size, 0)

    def test_shader_structure_and_params(self):
        src = SHADER_PATH.read_text(encoding="utf-8")
        self.assertIn("void bbs_budget(", src)
        self.assertIn("mix(diffuse, 1.0, clamp(mc, 0.0, 1.0))", src)
        self.assertIn("10000.0 / pk", src)
        self.assertIn("uint uframe = uint(frame);", src)
        self.assertIn("float bbs_phase_frac(", src)
        self.assertIn("vec2 bbs_two_prod(", src)
        self.assertIn("levels_limited", src)
        self.assertIn("scrgb", src)
        self.assertIn("hlg", src)
        self.assertNotIn("src_prev", src)
        self.assertNotIn("fork's PREV", src)
        self.assertRegex(src, re.compile(r"//!PARAM transfer\n//!DESC[^\n]+\n//!TYPE ENUM int\nsdr\npq\nhlg\nscrgb"))

    def test_pq_mid_hdr_gets_real_mprt_compression(self):
        # BUG-L3-01a: 203..630 nits on a 700-nit display MUST compress MPRT (< k),
        # never 0% blur reduction (emit == k).
        for nits in (203.0, 350.0, 500.0, 630.0):
            p = [nits / 700.0] * 3
            emit, _, _ = bbs_budget(p, 700.0, 1.0, 1.0, 3.0, 1, transfer=1)
            self.assertLess(emit[0], 3.0 - 0.02, f"{nits} nits had no blur reduction")

    def test_gain_vs_blur_only_dims_highlights_above_cap(self):
        # BUG-L3-01b: At gain_vs_blur=0.8 on 700-nit PQ (cap=560 nits),
        # a 400-nit pixel must keep 400 nits average while a 650-nit pixel dims to 560 nits.
        p_mid = [400.0 / 700.0] * 3
        avg_mid = sweep_avg(p_mid, 700.0, 1.0, 0.8, 3, 1, transfer=1)
        self.assertAlmostEqual(avg_mid[0], p_mid[0], places=4)

        p_hi = [650.0 / 700.0] * 3
        avg_hi = sweep_avg(p_hi, 700.0, 1.0, 0.8, 3, 1, transfer=1)
        self.assertAlmostEqual(avg_hi[0], 0.8, places=4)

    def test_pq_st2084_10000_nit_clamp_conserves_light(self):
        # BUG-L3-01c: peak_nits=4000, beam_headroom=4.0 would request 16000 nits
        # without clamping max_flash <= 10000 / peak_nits = 2.5.
        p = [0.5, 0.5, 0.5]
        _, inten, h_px = bbs_budget(p, 4000.0, 4.0, 1.0, 3.0, 1, transfer=1)
        self.assertLessEqual(h_px * 4000.0, 10000.0 + 1e-4)
        self.assertLessEqual(inten[0] * 4000.0, 10000.0 + 1e-4)
        avg = sweep_avg(p, 4000.0, 4.0, 1.0, 3, 1, transfer=1)
        self.assertAlmostEqual(avg[0], 0.5, places=4)

    def test_fractional_k_conservation_and_df_phase_precision(self):
        # BUG-L3-02: fractional k=1.1458 and anti-retention k=2.001 stay accurate
        # across the entire 32-bit uint frame range (2h, 2^24, 2^31, 2^32-1).
        for k in (1.1458, 2.001):
            kf = f32(k)
            for frame in (1_728_000, 16_777_216, 16_777_217, 2_147_483_648, 4_294_967_295):
                got = phase_df_f32(frame, kf)
                want = (frame / kf) % 1.0
                diff = min(abs(got - want), 1.0 - abs(got - want))
                self.assertLess(diff, 1e-4, f"phase drift at frame={frame} k={k}: got={got} want={want}")
            # Must advance past 2^24 (old float(frame) froze permanently at 2^24).
            p0 = phase_df_f32(16_777_216, kf)
            p1 = phase_df_f32(16_777_217, kf)
            self.assertGreater(abs(p1 - p0), 0.05, f"phase froze at 2^24 for k={k}")

        # Fractional k conservation
        avg = sweep_avg([0.3, 0.2, 0.1], 700.0, 1.0, 1.0, 1.1458, 1, transfer=1)
        for got, want in zip(avg, [0.3, 0.2, 0.1], strict=True):
            self.assertAlmostEqual(got, want, delta=0.01)

    def test_scrgb_preserves_negative_wide_gamut_channels(self):
        # BUG-L3-03: BT.2020 saturated green encoded in scRGB has negative R/B.
        p = [-0.08, 0.60, -0.04]
        avg = sweep_avg(p, 700.0, 1.0, 1.0, 3, 1, transfer=3)
        for c in range(3):
            self.assertAlmostEqual(avg[c], p[c], places=4)


if __name__ == "__main__":
    unittest.main()
