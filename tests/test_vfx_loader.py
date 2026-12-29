#!/usr/bin/env python3
"""Tests for vfx_loader.c: thread-safe partial-load cleanup, RTLD_NOLOAD leak
check, NV_VIDEO_EFFECTS_PATH isolation, and transitive runtime preloads."""

import os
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


def clean_env(home, vfx_path=None):
    env = {k: v for k, v in os.environ.items() if k != "NV_VIDEO_EFFECTS_PATH"}
    env["HOME"] = str(home)
    if vfx_path is not None:
        env["NV_VIDEO_EFFECTS_PATH"] = str(vfx_path)
    return env


class LoaderTests(unittest.TestCase):
    def test_static_headers_and_transitive_preloads_present(self):
        hdr = extract_new_file("video/filter/vfx_loader.h")
        src = extract_new_file("video/filter/vfx_loader.c")
        # DEAD-L1-04 / DEAD-L1-05 / DEAD-P1-01: no leaked globals, dead macros, or dead vfx_is_loaded
        self.assertNotIn("g_vfx_lib", hdr)
        self.assertNotIn("g_nvcv_lib", hdr)
        self.assertNotIn("NVCV_PLANAR", hdr)
        self.assertNotIn("vfx_is_loaded", hdr)
        # BUG-L1-05: RTLD_LOCAL, Linux NV_VIDEO_EFFECTS_PATH, runtime preloads
        self.assertNotIn("RTLD_GLOBAL", src)
        self.assertIn("libnvngxruntime.so", src)
        self.assertIn("libnvidia-ngx-vsr.so", src)
        self.assertIn("libnvidia-ngx-truehdr.so", src)
        self.assertIn("libcudart", src)
        self.assertIn("NV_VIDEO_EFFECTS_PATH", src)
        self.assertNotIn("LOAD_WITH_ALTERED_SEARCH_PATH", src)
        self.assertIn("LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR", src)

    def test_partial_symbol_failure_unloads_cleanly_under_concurrency(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / "osdep").mkdir()
            (root / "osdep/threads.h").write_text(
                """
#include <pthread.h>
typedef pthread_mutex_t mp_static_mutex;
#define MP_STATIC_MUTEX_INITIALIZER PTHREAD_MUTEX_INITIALIZER
#define mp_mutex_lock pthread_mutex_lock
#define mp_mutex_unlock pthread_mutex_unlock
""",
                encoding="utf-8",
            )
            (root / "cuda.h").write_text("typedef void *CUstream;\n", encoding="utf-8")
            (root / "vfx_loader.h").write_text(
                extract_new_file("video/filter/vfx_loader.h"), encoding="utf-8"
            )
            (root / "vfx_loader.c").write_text(
                extract_new_file("video/filter/vfx_loader.c"), encoding="utf-8"
            )
            sdk = root / "isolated_sdk"
            sdk.mkdir()
            (root / "empty.c").write_text("void placeholder(void) {}\n", encoding="utf-8")
            for library in ("libVideoFX.so", "libNVCVImage.so"):
                subprocess.run(
                    ["cc", "-shared", "-fPIC", str(root / "empty.c"), "-o", str(sdk / library)],
                    check=True,
                )

            (root / "runner.c").write_text(
                f"""
#include <dlfcn.h>
#include <pthread.h>
#include "vfx_loader.h"
static void *run(void *ignored) {{
    (void)ignored;
    for (int i = 0; i < 4; i++)
        if (vfx_load_libraries()) return (void *)1;
    return 0;
}}
int main(void) {{
    pthread_t threads[4];
    for (int i = 0; i < 4; i++)
        if (pthread_create(&threads[i], 0, run, 0)) return 2;
    for (int i = 0; i < 4; i++) {{
        void *result = 0;
        if (pthread_join(threads[i], &result) || result) return 3;
    }}
    // Verify failed load left all exported VFX/NVCV function pointers NULL
    if (pfn_NvVFX_CreateEffect != 0 || pfn_NvVFX_Run != 0 || pfn_NvCVImage_Init != 0) return 4;
    // Verify failed loads did not leave libVideoFX.so / libNVCVImage.so leaked in process
    if (dlopen("{sdk}/libVideoFX.so", RTLD_LAZY | RTLD_NOLOAD) != 0) return 5;
    if (dlopen("{sdk}/libNVCVImage.so", RTLD_LAZY | RTLD_NOLOAD) != 0) return 6;
    return 0;
}}
""",
                encoding="utf-8",
            )
            binary = root / "runner"
            subprocess.run(
                [
                    "cc", "-D_GNU_SOURCE", "-I", str(root),
                    str(root / "runner.c"), str(root / "vfx_loader.c"),
                    "-pthread", "-ldl", "-o", str(binary),
                ],
                check=True,
            )
            subprocess.run(
                [str(binary)],
                env=clean_env(root / "empty_home", vfx_path=sdk),
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )


if __name__ == "__main__":
    unittest.main()
