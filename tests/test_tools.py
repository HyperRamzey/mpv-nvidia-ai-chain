#!/usr/bin/env python3
"""Unit tests for tools/check_pkgbuild_sums.py and tools/verify_comments_only.py."""

import hashlib
import importlib.util
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load_mod(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


CHECK_SUMS = load_mod("check_pkgbuild_sums", ROOT / "tools" / "check_pkgbuild_sums.py")
VERIFY_COMMENTS = load_mod("verify_comments_only", ROOT / "tools" / "verify_comments_only.py")


class CheckPkgbuildSumsTests(unittest.TestCase):
    def test_missing_local_source_fails(self):
        # BUG-L4-11: missing or typoed local file in source=() MUST fail, never exit 0.
        with tempfile.TemporaryDirectory() as tmp:
            p = pathlib.Path(tmp) / "PKGBUILD"
            p.write_text(
                "source=('deleted-local.patch')\n"
                "sha256sums=('0000000000000000000000000000000000000000000000000000000000000000')\n",
                encoding="utf-8",
            )
            self.assertEqual(CHECK_SUMS.check_pkgbuild(str(p)), 1)

    def test_valid_and_stale_local_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            data = b"hello pkgbuild\n"
            (root / "local.conf").write_bytes(data)
            digest = hashlib.sha256(data).hexdigest()
            pkgbuild = root / "PKGBUILD"
            pkgbuild.write_text(
                f"source=('git+https://example.com/x#commit=abc' 'local.conf')\n"
                f"sha256sums=('SKIP' '{digest}')\n",
                encoding="utf-8",
            )
            self.assertEqual(CHECK_SUMS.check_pkgbuild(str(pkgbuild)), 0)

            (root / "local.conf").write_bytes(b"mutated\n")
            self.assertEqual(CHECK_SUMS.check_pkgbuild(str(pkgbuild)), 1)


class VerifyCommentsOnlyTests(unittest.TestCase):
    def test_added_removed_and_split_comments_pass(self):
        # BUG-L4-10: adding/removing/splitting comments must NOT break code token equality.
        old = 'int f(int x) {\n    /* old */\n    printf("%04" PRIu64 "\\n", x);\n    return x + 1;\n}\n'
        new = (
            'int f(int x) {\n'
            '    // line 1\n'
            '    // line 2\n'
            '    printf("%04" PRIu64 "\\n", x);\n'
            '    return /* inline */ x + 1;\n'
            '}\n'
        )
        good, info = VERIFY_COMMENTS.compare_sources(old, new)
        self.assertTrue(good, info)

    def test_split_printf_specifier_change_fails(self):
        old = 'printf("%04" PRIu64, v);\n'
        new = 'printf("%08" PRIu64, v);\n'
        good, info = VERIFY_COMMENTS.compare_sources(old, new)
        self.assertFalse(good)
        self.assertFalse(info["spec_ok"])

    def test_code_change_fails_and_missing_file_returns_2(self):
        good, info = VERIFY_COMMENTS.compare_sources("int x = 1;\n", "int x = 2;\n")
        self.assertFalse(good)
        self.assertFalse(info["code_ok"])
        with tempfile.TemporaryDirectory() as tmp:
            rc = VERIFY_COMMENTS.main(["prog", tmp, tmp, "nonexistent.c"])
            self.assertEqual(rc, 2)


if __name__ == "__main__":
    unittest.main()
