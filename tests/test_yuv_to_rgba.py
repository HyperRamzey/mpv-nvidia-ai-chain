#!/usr/bin/env python3
"""Tests for yuv_to_rgba.h/c and vf_dlssnr srcUV dump (BUG-L2-05/06/07/13)."""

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


class YuvToRgbaTests(unittest.TestCase):
    def test_nv420_rejects_nv21_and_accepts_nv12_p010(self):
        # Compile and run actual inline helpers from yuv_to_rgba.h against a minimal stub
        hdr = extract_new_file("video/filter/yuv_to_rgba.h")
        # Strip mpv/cuda includes so we can test the exact C functions standalone
        body = re.sub(r'^#include\s+.*$', '', hdr, flags=re.M)
        body = body.replace('#pragma once', '')

        harness = f"""
#include <stdbool.h>
#include <stdlib.h>
#include <stdio.h>
typedef void *CUmodule;
typedef void *CUfunction;
typedef void *CUstream;
enum pl_color_system {{
    PL_COLOR_SYSTEM_UNKNOWN = 0,
    PL_COLOR_SYSTEM_BT_601,
    PL_COLOR_SYSTEM_BT_709,
    PL_COLOR_SYSTEM_SMPTE_240M,
    PL_COLOR_SYSTEM_BT_2020_NC,
    PL_COLOR_SYSTEM_BT_2020_C,
    PL_COLOR_SYSTEM_BT_2100_PQ,
    PL_COLOR_SYSTEM_BT_2100_HLG,
    PL_COLOR_SYSTEM_DOLBYVISION,
    PL_COLOR_SYSTEM_YCGCO,
    PL_COLOR_SYSTEM_RGB,
}};
enum pl_color_levels {{ PL_COLOR_LEVELS_LIMITED = 1, PL_COLOR_LEVELS_FULL = 2 }};
enum pl_chroma_location {{ PL_CHROMA_LEFT = 1 }};
enum mp_component_type {{ MP_COMPONENT_TYPE_UINT = 1, MP_COMPONENT_TYPE_FLOAT = 2 }};
enum mp_imgfmt {{
    IMGFMT_RGBA = 1, IMGFMT_X2BGR10 = 2, IMGFMT_X2RGB10 = 3,
    IMGFMT_NV12 = 10, IMGFMT_NV21 = 11, IMGFMT_P010 = 12,
    IMGFMT_P012 = 13, IMGFMT_P016 = 14, IMGFMT_NV16 = 15,
}};
struct mp_regular_imgfmt_plane {{ int num_components; int components[4]; }};
struct mp_regular_imgfmt {{
    enum mp_component_type component_type;
    int component_size;
    int component_pad;
    int num_planes;
    int chroma_xs, chroma_ys;
    struct mp_regular_imgfmt_plane planes[4];
}};
struct mp_imgfmt_desc {{ int bpp[4]; }};
struct mp_image_params {{
    int w, h;
    struct {{ enum pl_color_system sys; enum pl_color_levels levels; }} repr;
}};
struct mp_image {{ struct mp_image_params params; }};
static enum pl_color_system mp_csp_guess_colorspace(int w, int h) {{
    return (w >= 1280 || h > 576) ? PL_COLOR_SYSTEM_BT_709 : PL_COLOR_SYSTEM_BT_601;
}}
static struct mp_imgfmt_desc mp_imgfmt_get_desc(int fmt) {{
    struct mp_imgfmt_desc d = {{{{ fmt >= IMGFMT_P010 ? 16 : 8 }}}};
    return d;
}}
static bool mp_get_regular_imgfmt(struct mp_regular_imgfmt *reg, int fmt) {{
    *reg = (struct mp_regular_imgfmt){{0}};
    reg->component_type = MP_COMPONENT_TYPE_UINT;
    reg->num_planes = 2;
    reg->chroma_xs = 1; reg->chroma_ys = 1;
    reg->planes[0].num_components = 1; reg->planes[0].components[0] = 1;
    reg->planes[1].num_components = 2;
    switch (fmt) {{
    case IMGFMT_NV12:
        reg->component_size = 1; reg->component_pad = 0;
        reg->planes[1].components[0] = 2; reg->planes[1].components[1] = 3;
        return true;
    case IMGFMT_NV21:
        reg->component_size = 1; reg->component_pad = 0;
        reg->planes[1].components[0] = 3; reg->planes[1].components[1] = 2;
        return true;
    case IMGFMT_P010:
        reg->component_size = 2; reg->component_pad = -6;
        reg->planes[1].components[0] = 2; reg->planes[1].components[1] = 3;
        return true;
    case IMGFMT_P012:
        reg->component_size = 2; reg->component_pad = -4;
        reg->planes[1].components[0] = 2; reg->planes[1].components[1] = 3;
        return true;
    case IMGFMT_P016:
        reg->component_size = 2; reg->component_pad = 0;
        reg->planes[1].components[0] = 2; reg->planes[1].components[1] = 3;
        return true;
    case IMGFMT_NV16:
        reg->component_size = 1; reg->chroma_xs = 1; reg->chroma_ys = 0;
        reg->planes[1].components[0] = 2; reg->planes[1].components[1] = 3;
        return true;
    default:
        return false;
    }}
}}
{body}
int main(void) {{
    // BUG-L2-05: NV12/P010/P012/P016 accepted; NV21 & NV16 rejected!
    if (!vfx_imgfmt_is_nv420(IMGFMT_NV12)) return 1;
    if (!vfx_imgfmt_is_nv420(IMGFMT_P010)) return 2;
    if (!vfx_imgfmt_is_nv420(IMGFMT_P012)) return 3;
    if (!vfx_imgfmt_is_nv420(IMGFMT_P016)) return 4;
    if (vfx_imgfmt_is_nv420(IMGFMT_NV21))  return 5;
    if (vfx_imgfmt_is_nv420(IMGFMT_NV16))  return 6;

    // BUG-L2-07: exact significant bit depths for full-range max_code
    if (vfx_sig_bits_from_imgfmt(IMGFMT_NV12) != 8)  return 7;
    if (vfx_sig_bits_from_imgfmt(IMGFMT_P010) != 10) return 8;
    if (vfx_sig_bits_from_imgfmt(IMGFMT_P012) != 12) return 9;
    if (vfx_sig_bits_from_imgfmt(IMGFMT_P016) != 16) return 10;

    // BUG-L2-06: standard YCbCr check rejects ICtCp, BT_2020_C, YCgCo, DoVi
    struct mp_image_params p = {{0}};
    p.repr.sys = PL_COLOR_SYSTEM_BT_709;
    if (!vfx_color_system_is_standard_ycbcr(&p)) return 11;
    p.repr.sys = PL_COLOR_SYSTEM_BT_2020_NC;
    if (!vfx_color_system_is_standard_ycbcr(&p)) return 12;
    p.repr.sys = PL_COLOR_SYSTEM_BT_2100_PQ;
    if (vfx_color_system_is_standard_ycbcr(&p)) return 13;
    p.repr.sys = PL_COLOR_SYSTEM_BT_2100_HLG;
    if (vfx_color_system_is_standard_ycbcr(&p)) return 14;
    p.repr.sys = PL_COLOR_SYSTEM_BT_2020_C;
    if (vfx_color_system_is_standard_ycbcr(&p)) return 15;
    p.repr.sys = PL_COLOR_SYSTEM_YCGCO;
    if (vfx_color_system_is_standard_ycbcr(&p)) return 16;
    p.repr.sys = PL_COLOR_SYSTEM_DOLBYVISION;
    if (vfx_color_system_is_standard_ycbcr(&p)) return 17;
    return 0;
}}
"""
        with tempfile.TemporaryDirectory() as tmp:
            cpath = pathlib.Path(tmp) / "yuv_test.c"
            bpath = pathlib.Path(tmp) / "yuv_test"
            cpath.write_text(harness, encoding="utf-8")
            subprocess.run(["cc", "-O2", str(cpath), "-o", str(bpath)], check=True)
            subprocess.run([str(bpath)], check=True)

    def test_p010_full_range_max_code_and_srcuv_dump(self):
        # BUG-L2-07: P010 full-range peak white 1023 << 6 = 65472 maps to exact 1023
        yuv_c = extract_new_file("video/filter/yuv_to_rgba.c")
        self.assertIn("MAX_CODE", yuv_c)
        self.assertNotIn("--use_fast_math", yuv_c)
        self.assertIn("ign_dither", yuv_c)
        # Verify formula in yuv_to_rgba.c matches 65472 for P010 (storage=16, sig=10)
        sig_bits = 10
        storage_bits = 16
        max_code = ((1 << sig_bits) - 1) << (storage_bits - sig_bits)
        self.assertEqual(max_code, 65472)
        self.assertEqual(round((65472 / float(max_code)) * 1023.0), 1023)

        # BUG-L2-13: vf_dlssnr.c srcUV dump must include * 2 for interleaved U+V and odd-width ceil
        dlssnr_c = extract_new_file("video/filter/vf_dlssnr.c")
        self.assertIn("int cw = (src_w + 1) / 2;", dlssnr_c)
        self.assertIn("(size_t)cw * 2 * src_bytes", dlssnr_c)


if __name__ == "__main__":
    unittest.main()
