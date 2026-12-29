"""Standalone regression tests for CUDA/VFX performance & correctness invariants in vfx-filters.patch."""

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
VFX_PATCH = REPO_ROOT / "vfx-filters.patch"


def parse_patch_added_files(patch_text):
    """Split a unified git diff into {rel_path: (added_lines_text, removed_lines_text)}."""
    files = {}
    current = None
    added = []
    removed = []

    for line in patch_text.splitlines():
        if line.startswith("diff --git "):
            if current is not None:
                files[current] = ("\n".join(added), "\n".join(removed))
            parts = line.split()
            current = parts[3][2:] if len(parts) >= 4 and parts[3].startswith("b/") else None
            added = []
            removed = []
            continue
        if current is None:
            continue
        if line.startswith(("+++ ", "--- ", "@@ ")):
            continue
        if line.startswith("+"):
            added.append(line[1:])
        elif line.startswith("-"):
            removed.append(line[1:])

    if current is not None:
        files[current] = ("\n".join(added), "\n".join(removed))
    return files


def strip_c_comments(text):
    """Strip C // and /* */ comments so assertions inspect executable code, not comments."""
    no_block = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    return re.sub(r"//[^\n]*", "", no_block)


class CudaPerfPatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch_text = VFX_PATCH.read_text(encoding="utf-8")
        cls.files = parse_patch_added_files(cls.patch_text)

    def _added(self, rel_path):
        self.assertIn(rel_path, self.files, f"{rel_path} missing from vfx-filters.patch")
        return self.files[rel_path][0]

    def test_bug_k1_02_vsr_passthrough_negative_scale(self):
        """BUG-K1-02: vf_vsr.c treats scale < 0 as passthrough even when denoise/deblur is active."""
        src = strip_c_comments(self._added("video/filter/vf_vsr.c"))
        matches = re.findall(r"p->passthrough\s*=\s*[^;]*p->opts->scale\s*<\s*0\.0f", src)
        self.assertGreaterEqual(
            len(matches),
            2,
            "vf_vsr.c must check (p->opts->scale < 0.0f) in both init and reconfigure passthrough paths",
        )

    def test_bug_k1_03_select_nonscalable_and_menu_conf_ai_submenu(self):
        """BUG-K1-03: select.lua matches 'nonscalable ' prefix and menu.conf uses hyphenated user-data/ai/* keys."""
        select_src = self._added("player/lua/select.lua")
        self.assertIn(
            'if not cmd then',
            select_src,
            "player/lua/select.lua get_shortcut() must guard nil cmd before concatenating 'nonscalable '",
        )
        self.assertIn(
            'binding.cmd == "nonscalable " .. cmd',
            select_src,
            "player/lua/select.lua must match nonscalable-prefixed bindings for menu shortcut display",
        )

        menu_src = self._added("etc/menu.conf")
        self.assertIn(
            "AI Video (VF&X)",
            menu_src,
            "etc/menu.conf must expose the native AI Video (VF&X) submenu",
        )
        user_data_keys = re.findall(r"user-data/ai/[A-Za-z0-9_/-]+", menu_src)
        self.assertGreaterEqual(len(user_data_keys), 10, "expected AI state user-data keys in etc/menu.conf")
        underscored = [k for k in user_data_keys if "_" in k]
        self.assertEqual(
            underscored,
            [],
            f"etc/menu.conf user-data/ai/* keys must use hyphens, never underscores: {underscored}",
        )

    def test_bug_w1_01_shared_blocking_cuda_stream_and_nvrtc_stack_limit(self):
        """BUG-W1-01 & P1: shared CU_STREAM_DEFAULT (never NON_BLOCKING) and -modify-stack-limit=false."""
        hdr = strip_c_comments(self._added("video/filter/cuda_shared.h"))
        src = strip_c_comments(self._added("video/filter/cuda_shared.c"))

        self.assertIn("shared_stream", hdr, "cuda_shared.h must expose shared_stream")
        self.assertIn(
            "cuStreamCreate(&created, CU_STREAM_DEFAULT)",
            src,
            "cuda_shared.c must create shared stream with CU_STREAM_DEFAULT",
        )
        self.assertNotIn(
            "CU_STREAM_NON_BLOCKING",
            src,
            "cuda_shared.c must never create a CU_STREAM_NON_BLOCKING stream (causes legacy stream hazards)",
        )
        self.assertIn(
            '"-modify-stack-limit=false"',
            src,
            "cuda_shared.c must pass -modify-stack-limit=false to NVRTC",
        )

        # Ensure no VFX filter creates a CU_STREAM_NON_BLOCKING stream.
        for path in self.files:
            if path.startswith("video/filter/"):
                code = strip_c_comments(self.files[path][0])
                self.assertNotIn(
                    "CU_STREAM_NON_BLOCKING",
                    code,
                    f"{path} must not use CU_STREAM_NON_BLOCKING",
                )

    def test_p1_truehdr_async_nvvfx_run(self):
        """P1: vf_truehdr.c executes NvVFX_Run asynchronously on the shared CUDA stream."""
        src = strip_c_comments(self._added("video/filter/vf_truehdr.c"))
        self.assertRegex(
            src,
            r"pfn_NvVFX_Run\s*\(\s*p->effect\s*,\s*1\s*\)",
            "vf_truehdr.c must call pfn_NvVFX_Run(p->effect, 1) asynchronously",
        )
        self.assertNotRegex(
            src,
            r"pfn_NvVFX_Run\s*\(\s*p->effect\s*,\s*0\s*\)",
            "vf_truehdr.c must not call synchronous pfn_NvVFX_Run(p->effect, 0)",
        )

    def test_p1_dovi_pq_identity_bypass_exp2_log2_and_32x8_blocks(self):
        """P1: dovi_to_rgb.c uses PQ-identity bypass, exp2f/log2f transfer math, and 32x8 blocks."""
        src = strip_c_comments(self._added("video/filter/dovi_to_rgb.c"))

        self.assertIn("DV_PQ_ID", src, "dovi_to_rgb.c must define/use DV_PQ_ID for PQ-identity bypass")
        self.assertRegex(
            src,
            r"P\[DV_PQ_ID\]\s*=\s*\(max_id_err\s*<\s*2\.5e-4f\)\s*\?\s*1\.0f\s*:\s*0\.0f",
            "dovi_to_rgb.c must compute DV_PQ_ID within the 14-bit RPU identity bound",
        )
        self.assertIn("if (P[DV_PQ_ID] != 0.0f)", src, "dovi_to_rgb.c kernel must branch on DV_PQ_ID")
        self.assertIn("exp2f(", src, "dovi_to_rgb.c must use exp2f for PQ transfer math")
        self.assertIn("log2f(", src, "dovi_to_rgb.c must use log2f for PQ transfer math")
        self.assertNotIn("powf(", src, "dovi_to_rgb.c must not use slow powf in PQ transfer math")
        self.assertRegex(
            src,
            r"int\s+block_x\s*=\s*32\s*,\s*block_y\s*=\s*8\s*;",
            "dovi_to_rgb.c must launch 32x8 thread blocks for coalesced warp access",
        )

    def test_p1_dlssnr_proc_folded_mitchell_lut_half4_and_aliasing(self):
        """P1: dlssnr_proc.c uses folded Mitchell (0 runtime /6), 256-entry sRGB LUT, half4, and 1:1 aliasing."""
        src = strip_c_comments(self._added("video/filter/dlssnr_proc.c"))

        # Extract mitchell() body from embedded CUDA kernel string.
        m = re.search(r"mitchell\(float x\).*?catmull\(float x\)", src, flags=re.DOTALL)
        assert m is not None, "mitchell() kernel helper missing from dlssnr_proc.c"
        mitchell_body = m.group(0)
        self.assertNotIn("/ 6.0f)", mitchell_body, "mitchell() must pre-fold /6.0f constants with zero runtime divide")
        self.assertIn("7.0f / 6.0f", mitchell_body, "mitchell() must use compile-time folded coefficients")

        self.assertIn(
            "__constant__ float c_srgb_u8_to_lin[256];",
            src,
            "dlssnr_proc.c must declare 256-entry constant-memory sRGB LUT",
        )
        self.assertIn(
            "float srgb_lut[256];",
            src,
            "dlssnr_proc.c must initialize and upload 256-entry sRGB LUT on host",
        )
        self.assertIn("pack_half4(", src, "dlssnr_proc.c must store linear intermediates as packed half4 (ushort4)")
        self.assertIn("ushort4*", src, "dlssnr_proc.c scalers must operate on ushort4 half4 buffers")
        self.assertRegex(
            src,
            r"if\s*\(\s*sw\s*==\s*dw\s*&&\s*sh\s*==\s*dh\s*\)\s*\{\s*if\s*\(\s*out_view\s*\)\s*\*out_view\s*=\s*src;",
            "dlssnr_proc.c must zero-copy alias 1:1 scaling via *out_view = src",
        )

    def test_p1_vf_dlssnr_cap_passthrough_pinned_shm_and_ewma_wait(self):
        """P1: vf_dlssnr.c supports size=cap, passthrough-scale, cuMemHostRegister, and EWMA wait (no SYS_futex)."""
        src = strip_c_comments(self._added("video/filter/vf_dlssnr.c"))

        self.assertIn("DLSSNR_SIZE_CAP", src, "vf_dlssnr.c must support size=cap")
        self.assertIn('{"passthrough-scale", OPT_BOOL(passthrough_scale)}', src)
        self.assertIn("cuMemHostRegister(", src, "vf_dlssnr.c must pin Wine SHM with cuMemHostRegister")
        self.assertIn("ewma_eval_us", src, "vf_dlssnr.c must track adaptive EWMA IPC evaluation latency")
        self.assertNotIn("SYS_futex", src, "vf_dlssnr.c must not use incompatible cross-process SYS_futex")


if __name__ == "__main__":
    unittest.main()
