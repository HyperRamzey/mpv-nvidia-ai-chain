#!/usr/bin/env python3
"""Unit tests for find-deps.py soundness (BUG-L4-01 / TEST-L4-02)."""

import importlib.util
import pathlib
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("find_deps", ROOT / "find-deps.py")
assert SPEC is not None and SPEC.loader is not None
FIND_DEPS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FIND_DEPS)


class FindDepsTests(unittest.TestCase):
    def test_virtual_opengl_driver_never_prunes_nvidia_utils(self):
        # libglvnd depends on virtual `opengl-driver` provided by BOTH mesa and
        # nvidia-utils. On an iGPU+dGPU host, mesa satisfies libglvnd, so pruning
        # nvidia-utils drops libcuda.so.1!
        qi = """\
Name            : libglvnd
Depends On      : libxext  opengl-driver
Provides        : libGL.so=1-64

Name            : mesa
Depends On      : libglvnd  libdrm
Provides        : opengl-driver  mesa-libgl

Name            : nvidia-utils
Depends On      : libglvnd
Provides        : opengl-driver  vulkan-driver  libcuda.so=1-64

Name            : cuda
Depends On      : gcc14  opencl-nvidia
Provides        : None
"""
        graph, provided_by = FIND_DEPS.parse_pacman_qi(qi.splitlines())
        self.assertEqual(provided_by["opengl-driver"], {"mesa", "nvidia-utils"})
        deps = FIND_DEPS.resolve_dependencies({"libglvnd", "nvidia-utils", "cuda"}, graph)
        self.assertIn("nvidia-utils", deps)
        self.assertIn("cuda", deps)

    def test_pipewire_jack_virtualisation_never_prunes_libpipewire(self):
        # BUG-L4-01: pipewire-jack concretely depends on libpipewire, but
        # pipewire-jack is rewritten to libjack.so=0-64 (satisfiable by jack2,
        # which does NOT depend on libpipewire). libpipewire MUST survive!
        qi = """\
Name            : pipewire-jack
Depends On      : libpipewire  pipewire
Provides        : jack  libjack.so=0-64

Name            : libpipewire
Depends On      : glibc
Provides        : libpipewire-0.3.so=0-64

Name            : glibc
Depends On      : linux-api-headers
Provides        : None
"""
        graph, _ = FIND_DEPS.parse_pacman_qi(qi.splitlines())
        deps = FIND_DEPS.resolve_dependencies(
            {"pipewire-jack", "libpipewire", "glibc"}, graph
        )
        self.assertIn("libjack.so=0-64", deps)
        self.assertIn("libpipewire", deps)
        self.assertNotIn("pipewire-jack", deps)
        # glibc is concretely depended on by libpipewire, so pruning glibc is sound
        self.assertNotIn("glibc", deps)

    def test_wrapped_provides_and_zlib_ng_compat_mapping(self):
        qi = """\
Name            : zlib-ng-compat
Depends On      : glibc
Provides        : zlib=1:1.3.1
                  libz.so=1-64

Name            : glibc
Depends On      : None
Provides        : None
"""
        graph, provided_by = FIND_DEPS.parse_pacman_qi(qi.splitlines())
        self.assertIn("libz.so", provided_by)
        self.assertEqual(provided_by["libz.so"], {"zlib-ng-compat"})
        deps = FIND_DEPS.resolve_dependencies({"zlib-ng-compat", "glibc"}, graph)
        self.assertIn("zlib", deps)
        self.assertNotIn("zlib-ng-compat", deps)

    def test_parse_needed_reads_direct_dt_needed_only(self):
        readelf_out = [
            " 0x0000000000000001 (NEEDED)             Shared library: [libcuda.so.1]",
            " 0x0000000000000001 (NEEDED)             Shared library: [libpipewire-0.3.so.0]",
            " 0x000000000000000e (SONAME)             Library soname: [libmpv.so.2]",
        ]
        ldd_out = [
            "\tlibcuda.so.1 => /usr/lib/libcuda.so.1 (0x00007f000000)",
            "\tlibpipewire-0.3.so.0 => /usr/lib/libpipewire-0.3.so.0 (0x00007f001000)",
            "\tlibindirect_plugin.so.9 => /usr/lib/libindirect_plugin.so.9 (0x00007f002000)",
        ]
        needed = FIND_DEPS.parse_needed(readelf_out)
        ldd_map = FIND_DEPS.parse_ldd_map(ldd_out)
        libs = {ldd_map[so] for so in needed if so in ldd_map}
        self.assertEqual(libs, {"/usr/lib/libcuda.so.1", "/usr/lib/libpipewire-0.3.so.0"})

    def test_query_owners_batches_single_pacman_call(self):
        calls = []

        def fake_runner(args, fail_okay=False):
            calls.append((list(args), fail_okay))
            return ["nvidia-utils", "libpipewire", "cuda"]

        libs = {
            "/usr/lib/libpipewire-0.3.so.0",
            "/usr/lib/libcuda.so.1",
            "/opt/cuda/lib64/libnvrtc.so.13",
        }
        owners = FIND_DEPS.query_owners(libs, runner=fake_runner)
        self.assertEqual(len(calls), 1)
        self.assertEqual(
            calls[0][0],
            ["pacman", "--query", "--owns", "--quiet", *sorted(libs)],
        )
        self.assertEqual(owners, {"nvidia-utils", "libpipewire", "cuda"})

    def test_query_owners_partial_failure_preserves_stdout_owners(self):
        calls = []

        def fake_runner(args, fail_okay=False):
            calls.append((list(args), fail_okay))
            raise subprocess.CalledProcessError(
                1, args, output=b"glibc\nzlib-ng-compat\n"
            )

        libs = {"/usr/lib/libc.so.6", "/opt/local/lib/unowned.so", "/usr/lib/libz.so.1"}
        owners = FIND_DEPS.query_owners(libs, runner=fake_runner)
        self.assertEqual(len(calls), 1)
        self.assertEqual(owners, {"glibc", "zlib-ng-compat"})

    def test_query_owners_empty_batch_failure_falls_back_per_lib(self):
        calls = []
        mapping = {
            "/usr/lib/libc.so.6": ["glibc"],
            "/opt/local/lib/unowned.so": [],
            "/usr/lib/libz.so.1": ["zlib-ng-compat"],
        }

        def fake_runner(args, fail_okay=False):
            calls.append((list(args), fail_okay))
            paths = args[4:]
            if len(paths) > 1:
                raise subprocess.CalledProcessError(1, args, output=b"")
            return mapping[paths[0]]

        libs = set(mapping)
        owners = FIND_DEPS.query_owners(libs, runner=fake_runner)
        self.assertEqual(len(calls), 1 + len(libs))
        self.assertEqual(owners, {"glibc", "zlib-ng-compat"})

    def test_query_owners_empty_input_makes_zero_calls(self):
        calls = []

        def fake_runner(args, fail_okay=False):
            calls.append(args)
            return []

        self.assertEqual(FIND_DEPS.query_owners(set(), runner=fake_runner), set())
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
