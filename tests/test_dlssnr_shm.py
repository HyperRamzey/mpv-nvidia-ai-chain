#!/usr/bin/env python3
"""SHM protocol v20 offset, dirty-layer-seq, defaults, and wrap-safe seq tests."""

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


class DlssnrShmTests(unittest.TestCase):
    def test_shm_v20_offsets_and_protocol_invariants(self):
        src = extract_new_file("video/filter/vf_dlssnr.c")
        expected_offsets = {
            "SHM_MAGIC": 0,
            "SHM_VERSION": 4,
            "SHM_SEQ_REQ": 8,
            "SHM_SEQ_RESP": 12,
            "SHM_WIDTH": 16,
            "SHM_HEIGHT": 20,
            "SHM_FORMAT": 24,
            "SHM_QUIT": 28,
            "SHM_CONTROL_SEQ": 36,
            "SHM_TUNING_SEQ": 40,
            "SHM_ENABLED": 44,
            "SHM_PASSES": 48,
            "SHM_HELPER_STATE": 176,
            "SHM_REBUILD_SETTLE_MS": 1880,
            "SHM_LAYER_PROXY_SEQ": 1924,
            "SHM_LAYER_ANSWER_SEQ": 1928,
            "SHM_SDR16_MULTIPASS": 1960,
            "SHM_MVEC_PIXEL_SIZE": 1964,
        }
        for name, val in expected_offsets.items():
            m = re.search(rf"^#define\s+{name}\s+(\d+)\b", src, re.M)
            self.assertIsNotNone(m, f"missing #define {name}")
            self.assertEqual(int(m.group(1)), val, f"{name} offset mismatch")

        # BUG-L2-01: zero layerProxySeq / layerAnswerSeq in shm_open_map, shm_write_config & shm_roundtrip
        self.assertGreaterEqual(src.count("SHM_LAYER_PROXY_SEQ, 0u"), 3)
        self.assertGreaterEqual(src.count("SHM_LAYER_ANSWER_SEQ, 0u"), 3)

        # BUG-L2-02: fresh SHM defaults, bump control/tuning seqs, never write SHM_PASSES=0
        self.assertIn("shm_put(m, SHM_HELPER_STATE, HELPER_STOPPED);", src)
        self.assertIn("shm_put(m, SHM_MVEC_PIXEL_SIZE, MVEC_PIXELS_4);", src)
        self.assertIn("shm_put(m, SHM_REBUILD_SETTLE_MS, REBUILD_SETTLE_DEFAULT);", src)
        self.assertIn("shm_bump(h, SHM_CONTROL_SEQ);", src)
        self.assertIn("shm_bump(h, SHM_TUNING_SEQ);", src)
        self.assertNotIn("shm_put(h, SHM_PASSES, (uint32_t)p->opts->passes);", src)

        # BUG-L2-03 & DEAD-L2-05: SHM_QUIT checked in shm_roundtrip + in-flight drain guard
        self.assertIn("shm_get(base, SHM_QUIT) != 0u", src)
        self.assertIn("while ((int32_t)(cur_req - cur_resp) > 0)", src)

        # BUG-L2-12: Win32 CreateProcessW uses CREATE_NO_WINDOW without DETACHED_PROCESS
        code_only = re.sub(r"//[^\n]*|/\*.*?\*/", "", src, flags=re.S)
        self.assertNotIn("DETACHED_PROCESS", code_only)
        self.assertIn("CREATE_NO_WINDOW", code_only)

        # DEAD-L2-06: local CUDA options must not appear in cfg_hash_of
        cfg_fn = src.split("static uint32_t cfg_hash_of", 1)[1].split("\n}\n", 1)[0]
        for local_field in ("work_scale", "->size", "->filter", "->detail", "->guard", "->white"):
            self.assertNotIn(local_field, cfg_fn)

    def test_wrap_safe_seq_max(self):
        src = extract_new_file("video/filter/vf_dlssnr.c")
        m = re.search(r"static inline uint32_t seq_max_wrap\([^)]*\)\s*\{[^}]*\}", src, re.S)
        self.assertIsNotNone(m)
        code = f"""
#include <stdint.h>
{m.group(0)}
int main(void) {{
    if (seq_max_wrap(10u, 20u) != 20u) return 1;
    // Wrap-around across UINT32_MAX: 2u is newer than 0xFFFFFFFEu
    if (seq_max_wrap(0xFFFFFFFEu, 2u) != 2u) return 2;
    if (seq_max_wrap(2u, 0xFFFFFFFEu) != 2u) return 3;
    return 0;
}}
"""
        with tempfile.TemporaryDirectory() as tmp:
            cpath = pathlib.Path(tmp) / "seq.c"
            bpath = pathlib.Path(tmp) / "seq"
            cpath.write_text(code, encoding="utf-8")
            subprocess.run(["cc", "-O2", str(cpath), "-o", str(bpath)], check=True)
            subprocess.run([str(bpath)], check=True)


if __name__ == "__main__":
    unittest.main()
