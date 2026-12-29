#!/usr/bin/env python3
"""Tests for dlssnr geometry (90-deg rotation, non-monotonic shrink, crop scaling)
and HLG scene-referred light preservation (BUG-L2-09/10/11)."""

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


class DlssnrGeomTests(unittest.TestCase):
    def test_rotation_non_monotonic_panel_and_crop_scaling(self):
        dlssnr_c = extract_new_file("video/filter/vf_dlssnr.c")
        cuda_c = extract_new_file("video/filter/cuda_shared.c")

        m_target = re.search(
            r"static void resolve_target\(.*?\n\}", dlssnr_c, re.S
        )
        m_crop = re.search(
            r"struct mp_rect mp_cuda_scale_crop\(.*?\n\}", cuda_c, re.S
        )
        self.assertIsNotNone(m_target, "resolve_target missing")
        self.assertIsNotNone(m_crop, "mp_cuda_scale_crop missing")

        harness = f"""
#include <math.h>
#include <stdio.h>
enum dlssnr_size {{ SIZE_PANEL = 0, SIZE_NATIVE = 1 }};
struct mp_rect {{ int x0, y0, x1, y1; }};
static inline int mp_rect_w(struct mp_rect r) {{ return r.x1 - r.x0; }}
static inline int mp_rect_h(struct mp_rect r) {{ return r.y1 - r.y0; }}
#define MPCLAMP(a, min, max) (((a) < (min)) ? (min) : (((a) > (max)) ? (max) : (a)))
struct mp_stream_info {{
    void (*get_render_target_size)(struct mp_stream_info *i, int *res);
    int cur_w, cur_h;
}};
struct mp_filter {{ struct mp_stream_info *info; }};
static struct mp_stream_info *mp_filter_find_stream_info(struct mp_filter *f) {{ return f->info; }}
struct vf_dlssnr_opts {{ int size; }};
struct priv {{ struct vf_dlssnr_opts *opts; int panel_w, panel_h; }};
static void mock_rt(struct mp_stream_info *i, int *res) {{ res[0] = i->cur_w; res[1] = i->cur_h; }}
{m_target.group(0)}
{m_crop.group(0)}
int main(void) {{
    struct mp_stream_info info = {{ .get_render_target_size = mock_rt, .cur_w = 3840, .cur_h = 2160 }};
    struct mp_filter f = {{ .info = &info }};
    struct vf_dlssnr_opts opts = {{ .size = SIZE_PANEL }};
    struct priv p = {{ .opts = &opts }};
    int tw = 0, th = 0;

    // 4K monitor -> 4K landscape stays 3840x2160
    resolve_target(&f, &p, 3840, 2160, 0, &tw, &th);
    if (tw != 3840 || th != 2160) return 1;

    // BUG-L2-11: moving to 1080p monitor MUST shrink (non-monotonic!)
    info.cur_w = 1920; info.cur_h = 1080;
    resolve_target(&f, &p, 3840, 2160, 0, &tw, &th);
    if (tw != 1920 || th != 1080) return 2;

    // BUG-L2-11: 90-degree rotated 4K clip (stored 3840x2160, displayed vertical)
    // on a 1920x1080 landscape panel fits panel height 1080 -> 1080x608 (NOT 1920x1080!)
    resolve_target(&f, &p, 3840, 2160, 90, &tw, &th);
    if (tw != 1080 || th != 608) return 3;

    // BUG-L2-10: proportional crop scaling 3840x2160 -> 1920x1080
    struct mp_rect c = {{ .x0 = 100, .y0 = 200, .x1 = 3740, .y1 = 1960 }};
    struct mp_rect sc = mp_cuda_scale_crop(c, 3840, 2160, 1920, 1080);
    if (sc.x0 != 50 || sc.y0 != 100 || sc.x1 != 1870 || sc.y1 != 980) return 4;
    return 0;
}}
"""
        with tempfile.TemporaryDirectory() as tmp:
            cpath = pathlib.Path(tmp) / "geom.c"
            bpath = pathlib.Path(tmp) / "geom"
            cpath.write_text(harness, encoding="utf-8")
            subprocess.run(["cc", "-O2", str(cpath), "-lm", "-o", str(bpath)], check=True)
            subprocess.run([str(bpath)], check=True)

    def test_hlg_scene_light_preserved_and_commands_present(self):
        dlssnr_c = extract_new_file("video/filter/vf_dlssnr.c")
        # BUG-L2-09b: save mpi->params.light, wrap output (which copies color FIRST),
        # call mp_image_params_guess_csp, then restore saved_light
        self.assertIn("enum mp_csp_light saved_light = mpi->params.light;", dlssnr_c)
        self.assertIn("out->params.light = saved_light;", dlssnr_c)
        self.assertIn("DLSSNR_TRC_LINEAR", dlssnr_c)
        # BUG-L2-15: saved_passes, preset <= 15, extra vf-commands, single push/pop
        self.assertIn("DLSSNR_MAX_PRESET       15", dlssnr_c)
        self.assertIn("p->saved_passes", dlssnr_c)
        for cmd in ('"white"', '"filter"', '"size"', '"mvec"', '"mvec_quality"', '"dovi"'):
            self.assertIn(cmd, dlssnr_c)
        # DEAD-L2-04: no unused math.h
        self.assertNotIn("#include <math.h>", dlssnr_c)


if __name__ == "__main__":
    unittest.main()
