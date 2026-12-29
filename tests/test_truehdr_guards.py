#!/usr/bin/env python3
"""Tests for vf_truehdr.c SDR/Rec.709 guards, metadata, and early EL pairing."""

import pathlib
import re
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


class TrueHdrGuardTests(unittest.TestCase):
    def test_truehdr_sdr_rec709_guard_logic(self):
        # Extract real truehdr_is_sdr_rec709_input() and vfx_color_system_is_standard_ycbcr()
        th_c = extract_new_file("video/filter/vf_truehdr.c")
        yuv_h = extract_new_file("video/filter/yuv_to_rgba.h")
        m_guard = re.search(
            r"static bool truehdr_is_sdr_rec709_input\([^\n]*\n[^\n]*\)\n\{.*?\n\}",
            th_c,
            re.S,
        )
        m_ycbcr = re.search(
            r"static inline bool vfx_color_system_is_standard_ycbcr\([^\n]*\)\n\{.*?\n\}",
            yuv_h,
            re.S,
        )
        self.assertIsNotNone(m_guard, "truehdr_is_sdr_rec709_input missing")
        self.assertIsNotNone(m_ycbcr, "vfx_color_system_is_standard_ycbcr missing")

        harness = f"""
#include <stdbool.h>
#include <stddef.h>
enum pl_color_system {{
    PL_COLOR_SYSTEM_UNKNOWN = 0, PL_COLOR_SYSTEM_BT_601, PL_COLOR_SYSTEM_BT_709,
    PL_COLOR_SYSTEM_SMPTE_240M, PL_COLOR_SYSTEM_BT_2020_NC, PL_COLOR_SYSTEM_BT_2100_PQ,
    PL_COLOR_SYSTEM_DOLBYVISION, PL_COLOR_SYSTEM_RGB,
}};
enum pl_color_transfer {{
    PL_COLOR_TRC_UNKNOWN = 0, PL_COLOR_TRC_BT_1886, PL_COLOR_TRC_SRGB,
    PL_COLOR_TRC_LINEAR, PL_COLOR_TRC_GAMMA18, PL_COLOR_TRC_GAMMA20,
    PL_COLOR_TRC_GAMMA22, PL_COLOR_TRC_GAMMA24, PL_COLOR_TRC_GAMMA26,
    PL_COLOR_TRC_GAMMA28, PL_COLOR_TRC_PRO_PHOTO, PL_COLOR_TRC_ST428,
    PL_COLOR_TRC_PQ, PL_COLOR_TRC_HLG, PL_COLOR_TRC_V_LOG,
    PL_COLOR_TRC_S_LOG1, PL_COLOR_TRC_S_LOG2, PL_COLOR_TRC_SCRGB,
}};
enum pl_color_primaries {{
    PL_COLOR_PRIM_UNKNOWN = 0, PL_COLOR_PRIM_BT_601_525, PL_COLOR_PRIM_BT_601_625,
    PL_COLOR_PRIM_BT_709, PL_COLOR_PRIM_BT_470M, PL_COLOR_PRIM_EBU_3213,
    PL_COLOR_PRIM_BT_2020, PL_COLOR_PRIM_ADOBE, PL_COLOR_PRIM_PRO_PHOTO,
    PL_COLOR_PRIM_DCI_P3, PL_COLOR_PRIM_DISPLAY_P3, PL_COLOR_PRIM_FILM_C,
}};
struct pl_color_space {{
    enum pl_color_primaries primaries;
    enum pl_color_transfer transfer;
}};
struct mp_image_params {{
    struct pl_color_space color;
    struct {{ enum pl_color_system sys; void *dovi; }} repr;
}};
static bool pl_color_space_is_hdr(const struct pl_color_space *csp) {{
    return csp->transfer == PL_COLOR_TRC_PQ || csp->transfer == PL_COLOR_TRC_HLG;
}}
{m_ycbcr.group(0)}
{m_guard.group(0)}
int main(void) {{
    struct mp_image_params p = {{0}};
    p.color.primaries = PL_COLOR_PRIM_BT_709;
    p.color.transfer = PL_COLOR_TRC_BT_1886;
    p.repr.sys = PL_COLOR_SYSTEM_BT_709;
    if (!truehdr_is_sdr_rec709_input(&p, true)) return 1;

    // Reject HDR PQ/HLG
    p.color.transfer = PL_COLOR_TRC_PQ;
    if (truehdr_is_sdr_rec709_input(&p, false)) return 2;
    p.color.transfer = PL_COLOR_TRC_HLG;
    if (truehdr_is_sdr_rec709_input(&p, false)) return 3;

    // BUG-L2-08: reject LINEAR, log curves, ST428, scRGB
    enum pl_color_transfer bad_trcs[] = {{
        PL_COLOR_TRC_LINEAR, PL_COLOR_TRC_V_LOG, PL_COLOR_TRC_S_LOG1,
        PL_COLOR_TRC_S_LOG2, PL_COLOR_TRC_ST428, PL_COLOR_TRC_SCRGB,
    }};
    for (size_t i = 0; i < sizeof(bad_trcs)/sizeof(bad_trcs[0]); i++) {{
        p.color.transfer = bad_trcs[i];
        if (truehdr_is_sdr_rec709_input(&p, false)) return 10 + (int)i;
    }}

    // BUG-L2-08: reject wide-gamut SDR primaries
    p.color.transfer = PL_COLOR_TRC_BT_1886;
    enum pl_color_primaries bad_prims[] = {{
        PL_COLOR_PRIM_BT_2020, PL_COLOR_PRIM_DISPLAY_P3,
        PL_COLOR_PRIM_DCI_P3, PL_COLOR_PRIM_ADOBE, PL_COLOR_PRIM_PRO_PHOTO,
    }};
    for (size_t i = 0; i < sizeof(bad_prims)/sizeof(bad_prims[0]); i++) {{
        p.color.primaries = bad_prims[i];
        if (truehdr_is_sdr_rec709_input(&p, false)) return 20 + (int)i;
    }}

    // Reject Dolby Vision and ICtCp YUV
    p.color.primaries = PL_COLOR_PRIM_BT_709;
    p.repr.sys = PL_COLOR_SYSTEM_DOLBYVISION;
    if (truehdr_is_sdr_rec709_input(&p, true)) return 30;
    p.repr.sys = PL_COLOR_SYSTEM_BT_2100_PQ;
    if (truehdr_is_sdr_rec709_input(&p, true)) return 31;
    return 0;
}}
"""
        with tempfile.TemporaryDirectory() as tmp:
            cpath = pathlib.Path(tmp) / "th_test.c"
            bpath = pathlib.Path(tmp) / "th_test"
            cpath.write_text(harness, encoding="utf-8")
            subprocess.run(["cc", "-O2", str(cpath), "-o", str(bpath)], check=True)
            subprocess.run([str(bpath)], check=True)

    def test_truehdr_alpha_maxcll_async_status_and_early_el_pair(self):
        th_c = extract_new_file("video/filter/vf_truehdr.c")
        patch = (ROOT / "vfx-filters.patch").read_text(encoding="utf-8")

        # BUG-L2-10 & SOTA-L2-01
        self.assertIn("out->params.repr.alpha  = PL_ALPHA_NONE;", th_c)
        self.assertIn("out->params.color.hdr.max_cll", th_c)
        self.assertIn("out->params.color.hdr.max_fall", th_c)
        self.assertIn("probe_in10_failed", th_c)
        # BUG-L2-14 & BUG-P1-02/03: async sample_output_nits gated on MSGL_V
        # (no D2H sync at default log level), f_reset keeps engine alive on seek
        self.assertIn("mp_msg_test(f->log, MSGL_V)", th_c)
        self.assertIn("cuMemcpy2DAsync(&cp, p->cuda_stream)", th_c)
        self.assertNotIn("cuMemcpy2D(&cp)", th_c)
        self.assertIn("p->fmt_logged = false;", th_c)
        self.assertIn("p->hdr_warned = false;", th_c)
        f_reset = th_c.split("static void f_reset(struct mp_filter *f)", 1)[1].split("\n}\n", 1)[0]
        self.assertNotIn("engine_destroy(p)", f_reset)
        # DEAD-L2-01/02
        self.assertNotIn('#include "common/common.h"', th_c)
        self.assertNotIn("video_w", th_c)
        # BUG-L1-01b & BUG-P1-01: want_early_el_pair includes "hwup" and "truehdr"
        self.assertIn('!strcmp(name, "hwup")', patch)
        self.assertIn('!strcmp(name, "truehdr")', patch)


if __name__ == "__main__":
    unittest.main()
