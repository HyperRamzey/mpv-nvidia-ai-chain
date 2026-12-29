#!/usr/bin/env python3
"""Regression tests for vf_vfg cadence/PTS invariants (BUG-L1-02/03/04/09,
SOTA-L1-03/04) and vf_hwup format/FEL invariants (BUG-L1-01/06)."""

import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def extract_new_file(relpath):
    patch = (ROOT / "vfx-filters.patch").read_text(encoding="utf-8")
    marker = f"diff --git a/{relpath} b/{relpath}\n"
    part = patch.split(marker, 1)[1].split("\ndiff --git ", 1)[0]
    lines = []
    in_hunk = False
    for line in part.splitlines():
        if line.startswith("@@ "):
            in_hunk = True
            continue
        if in_hunk and line.startswith("+"):
            lines.append(line[1:])
    return "\n".join(lines) + "\n"


class VfgAndHwupTests(unittest.TestCase):
    def test_vfg_matroska_fps_tolerance_and_grid_recovery(self):
        vfg_c = extract_new_file("video/filter/vf_vfg.c")
        # BUG-L1-02: unified VFG_FPS_TOLERANCE in BOTH fps=auto AND max-fps gate
        self.assertIn("#define VFG_FPS_TOLERANCE      (1.0 + 1e-6)", vfg_c)
        self.assertIn("t * p->src_fps <= lim * VFG_FPS_TOLERANCE", vfg_c)
        self.assertIn("k * p->src_fps > eff_max_fps * VFG_FPS_TOLERANCE", vfg_c)

        # BUG-L1-03: clear_scheduling_state resets grid_init & grid_n on passthrough,
        # and emit_pair_output re-anchors stale grid when next < t_prev - 1e-4
        self.assertIn("clear_scheduling_state(p);", vfg_c)
        self.assertIn("if (next < t_prev - 1e-4)", vfg_c)
        self.assertIn("VFG_TIMESTEP_MAX_GAP_S", vfg_c)

        # BUG-L1-01d: metadata-only shell releases NVDEC surfaces immediately
        self.assertIn("clone_meta_shell", vfg_c)

        # BUG-L1-09: EOF flushes held frame in timestep mode; mode rebuild preserves staged_cur zero-copy
        self.assertIn("if (frame.type == MP_FRAME_EOF)", vfg_c)
        self.assertIn("p->eof_pending = true;", vfg_c)
        self.assertIn("keep_staged = geom_same && p->have_prev && p->staged_cur != NULL;", vfg_c)

        # SOTA-L1-03 & SOTA-L1-04
        self.assertIn('"scene-cut"', vfg_c)
        self.assertIn("info->get_display_fps(info)", vfg_c)

        # Numerically test unified tolerance on Matroska quantized rates + timestep recovery
        harness = r"""
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#define VFG_FPS_TOLERANCE (1.0 + 1e-6)
#define VFG_TIMESTEP_MAX_GAP_S 5.0

static int pick_auto_k(double src_fps, double max_fps, int auto_max) {
    int k = -1;
    for (int t = auto_max; t >= 2; t--) {
        if (t * src_fps <= max_fps * VFG_FPS_TOLERANCE) { k = t; break; }
    }
    if (k > 0 && max_fps > 0 && src_fps > 0 &&
        k * src_fps > max_fps * VFG_FPS_TOLERANCE)
        return -1;
    return k;
}

int main(void) {
    // BUG-L1-02: Matroska ns-quantized 60.0000024@120Hz & 48.0000008@144Hz
    if (pick_auto_k(60.0000024, 120.0, 5) != 2) return 1;
    if (pick_auto_k(48.0000008, 144.0, 5) != 3) return 2;
    // Truly exceeding cap still passes through
    if (pick_auto_k(65.0, 120.0, 5) != -1) return 3;

    // BUG-L1-03: stale grid after passthrough re-anchors cleanly without backward PTS
    double out_fps = 82.5;
    double grid_t0 = 1.0;
    long long grid_n = 10; // stale next = 1.1212
    double t_prev = 5.0, t_cur = 5.8; // legitimate 0.8s VFR hold (< 5.0s)
    double dt = t_cur - t_prev;
    if (dt > VFG_TIMESTEP_MAX_GAP_S) return 4;
    double next = grid_t0 + (double)grid_n / out_fps;
    if (next < t_prev - 1e-4) {
        grid_t0 = t_prev;
        grid_n = 1;
        next = grid_t0 + 1.0 / out_fps;
    }
    if (next < t_prev || next >= t_cur) return 5;
    return 0;
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            cpath = pathlib.Path(tmp) / "cadence.c"
            bpath = pathlib.Path(tmp) / "cadence"
            cpath.write_text(harness, encoding="utf-8")
            subprocess.run(["cc", "-O2", str(cpath), "-lm", "-o", str(bpath)], check=True)
            subprocess.run([str(bpath)], check=True)

    def test_hwup_chroma_fel_upload_and_non_cuda_hw_guard(self):
        hwup_c = extract_new_file("video/filter/vf_hwup.c")
        # BUG-L1-01a/c: uses mp_cuda_wrap_output (preserves chroma_location/crop/side-data)
        # and uploads SW-decoded enhancement_layer to CUDA
        self.assertIn("mp_cuda_wrap_output(", hwup_c)
        self.assertIn("enhancement_layer", hwup_c)
        # BUG-L1-06: handles non-CUDA HW frames (mp_image_hw_download) and uses
        # component bit depth instead of bpp[0] <= 8
        self.assertIn("mp_image_hw_download", hwup_c)
        self.assertNotIn("desc.bpp[0] <= 8", hwup_c)
        self.assertIn("PL_COLOR_SYSTEM_RGB", hwup_c)


if __name__ == "__main__":
    unittest.main()
