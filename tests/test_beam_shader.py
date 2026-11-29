"""Pure-stdlib checks for the CRT beam simulator GLSL shader math & structure."""

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SHADER_PATH = REPO_ROOT / "shaders" / "crt-beam-sim.glsl"


def bbs_budget(p, diffuse, scale, k, chroma_balance, transfer):
    mc = max(p)
    h_px = (max(diffuse, mc) if transfer == 1 else 1.0) * scale
    if chroma_balance == 1:
        w = min(max(mc * k / h_px, 0.0), k)
        emit = [w, w, w]
        inten = [min(v * (h_px / mc), h_px) for v in p] if (w > 1e-6 and mc > 1e-7) else [0.0, 0.0, 0.0]
    else:
        emit = [min(max(v * k / h_px, 0.0), k) for v in p]
        inten = [h_px, h_px, h_px]
    return emit, inten, h_px


def sweep_avg(p, diffuse, scale, k, chroma_balance, transfer):
    emit, inten, h_px = bbs_budget(p, diffuse, scale, k, chroma_balance, transfer)
    steps = 40
    total = [0.0, 0.0, 0.0]
    for ph in range(k):
        f0, f1 = float(ph), float(ph + 1)
        for s in range(steps):
            tf = (s / steps) * k
            for c in range(3):
                w = emit[c]
                ov = (
                    min(max(min(tf - k + w, f1) - max(tf - k, f0), 0.0), 1.0)
                    + min(max(min(tf + w, f1) - max(tf, f0), 0.0), 1.0)
                    + min(max(min(tf + k + w, f1) - max(tf + k, f0), 0.0), 1.0)
                )
                total[c] += min(ov * inten[c], h_px)
    return [v / (k * steps) for v in total]


class BeamShaderTests(unittest.TestCase):
    def test_diffuse_anchor_present_in_shader(self):
        src = SHADER_PATH.read_text(encoding="utf-8")
        self.assertIn("void bbs_budget(", src)
        self.assertIn("203.0 / max(peak_nits, 1.0)", src)
        self.assertIn("max(diffuse, mc)", src)
        self.assertIn("min(lit, vec3(max(h_c, h_p)))", src)
        self.assertIn("max(pq_to_nits(c) / max(peak_nits, 1.0), 0.0)", src)
        self.assertNotIn("SKIPPING", src)
        # Validate parameter defaults match documented behavior.
        self.assertRegex(src, re.compile(r"//!PARAM peak_nits\n//!DESC[^\n]+\n//!TYPE float"))

    def test_highlights_above_peak_not_clipped_in_pq(self):
        # When target-params reports 203 nits while TrueHDR / DoVi outputs a
        # 630-nit highlight, normalized p > 1.0 must conserve without clipping.
        p = [630.0 / 203.0, 400.0 / 203.0, 203.0 / 203.0]
        avg = sweep_avg(p, diffuse=1.0, scale=1.0, k=3, chroma_balance=1, transfer=1)
        for c in range(3):
            self.assertAlmostEqual(avg[c], p[c], places=5)

    def test_pq_diffuse_invariant_across_peaks(self):
        # A 40-nit midtone keeps the same emission window whether peak_nits is
        # 203, 700, 1000.6, or Wayland-scaled 4023 nits.
        windows = []
        for peak in (203.0, 700.0, 1000.6, 4023.0):
            diffuse = min(max(203.0 / max(peak, 1.0), 0.01), 1.0)
            p = [40.0 / peak, 32.0 / peak, 28.0 / peak]
            emit, _, _ = bbs_budget(p, diffuse, scale=1.0, k=3.0, chroma_balance=1, transfer=1)
            windows.append(emit[0])
            self.assertGreater(emit[0], 0.5, f"40 nits crushed at peak={peak}")
        self.assertAlmostEqual(max(windows), min(windows), places=6)

    def test_talbot_plateau_conservation_and_hue(self):
        colors = [
            [0.0, 0.0, 0.0],
            [0.04, 0.03, 0.02],
            [0.216, 0.216, 0.216],
            [0.8, 0.2, 0.2],
            [1.0, 1.0, 1.0],
        ]
        for transfer in (0, 1):
            peaks = (100.0,) if transfer == 0 else (203.0, 700.0, 4023.0)
            for peak in peaks:
                diffuse = min(max(203.0 / max(peak, 1.0), 0.01), 1.0) if transfer == 1 else 1.0
                for cb in (0, 1):
                    for bh, gb in ((1.0, 1.0), (2.0, 1.0), (1.0, 0.5)):
                        scale = gb * (bh if transfer == 1 else 1.0)
                        for k in (2, 3, 4):
                            for p in colors:
                                avg = sweep_avg(p, diffuse, scale, k, cb, transfer)
                                _, _, h_px = bbs_budget(p, diffuse, scale, k, cb, transfer)
                                if max(p) <= h_px + 1e-9:
                                    for c in range(3):
                                        self.assertAlmostEqual(avg[c], p[c], places=5)
                                elif cb == 1 and max(p) > 0:
                                    # Gain-dimmed bright chroma keeps RGB ratios intact.
                                    mp = max(p)
                                    ma = max(avg)
                                    for c in range(3):
                                        self.assertAlmostEqual(avg[c] / ma, p[c] / mp, places=5)


if __name__ == "__main__":
    unittest.main()
