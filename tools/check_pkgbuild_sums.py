#!/usr/bin/python3
"""
Check every local file in a PKGBUILD's source=() against its sha256sums pin.

Fails loudly on:
  - mismatched source=() / sha256sums=() lengths
  - missing or typoed committed local source files (never silently skips them)
  - stale sha256sums pins

Usage: check_pkgbuild_sums.py [PKGBUILD]
"""

import hashlib
import os
import re
import shlex
import sys

VCS = ("git+", "svn+", "hg+", "bzr+", "file://")
URL = ("http://", "https://", "ftp://")


def read_text(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except OSError as exc:
        sys.exit(f"check_pkgbuild_sums: cannot read {path}: {exc}")


def sha256_of(path):
    try:
        with open(path, "rb") as fh:
            return hashlib.sha256(fh.read()).hexdigest()
    except OSError as exc:
        sys.exit(f"check_pkgbuild_sums: cannot read {path}: {exc}")


def array(text, name):
    """Return the quoted entries of a bash array assignment, expansion-free."""
    m = re.search(rf"^{name}=\(", text, re.M)
    if not m:
        sys.exit(f"check_pkgbuild_sums: no {name}=() array in the PKGBUILD")
    start = m.end()
    in_sq = False
    in_dq = False
    in_comment = False
    end = -1
    i = start
    while i < len(text):
        ch = text[i]
        if in_comment:
            if ch == "\n":
                in_comment = False
        elif in_sq:
            if ch == "'":
                in_sq = False
        elif in_dq:
            if ch == "\\" and i + 1 < len(text):
                i += 1
            elif ch == '"':
                in_dq = False
        else:
            if ch == "#":
                in_comment = True
            elif ch == "'":
                in_sq = True
            elif ch == '"':
                in_dq = True
            elif ch == ")":
                end = i
                break
        i += 1
    if end < 0:
        sys.exit(f"check_pkgbuild_sums: unterminated {name}=() array in the PKGBUILD")
    entries = []
    line = text[:start].count("\n") + 1
    for raw in text[start:end].splitlines():
        body = raw.strip()
        if body:
            try:
                parts = shlex.split(body, comments=True)
            except ValueError:
                sys.exit(
                    f"check_pkgbuild_sums: cannot parse {name} line {line}: {body}"
                )
            entries.extend((p, line) for p in parts)
        line += 1
    return entries


def check_pkgbuild(path):
    root = os.path.dirname(os.path.abspath(path)) or "."
    text = read_text(path)

    sources = array(text, "source")
    sums = [entry[0] for entry in array(text, "sha256sums")]
    if len(sources) != len(sums):
        sys.exit(
            "check_pkgbuild_sums: source=() and sha256sums=() differ in "
            f"length ({len(sources)} vs {len(sums)})"
        )

    checked = failed = 0
    for (raw_src, line), want in zip(sources, sums, strict=True):
        src = raw_src.split("::")[-1]
        if src.startswith(VCS + URL):
            continue
        fpath = os.path.join(root, src)
        if not os.path.isfile(fpath):
            print(f"  {src}: MISSING (line {line}, expected at {fpath})")
            failed += 1
            continue
        if want == "SKIP":
            print(f"  {src}: SKIP")
            continue
        got = sha256_of(fpath)
        checked += 1
        if got != want:
            print(
                f"  {src} (line {line}): FAILED\n"
                f"    expected {want}\n"
                f"    actual   {got}"
            )
            failed += 1
        else:
            print(f"  {src}: Passed")

    if failed:
        print(
            f"check_pkgbuild_sums: {failed} failed/missing local source(s); "
            "fix source=() / sha256sums=() in the PKGBUILD"
        )
        return 1
    print(f"check_pkgbuild_sums: {checked} local source(s) match their pins")
    return 0


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    path = args[0] if args else "PKGBUILD"
    return check_pkgbuild(path)


if __name__ == "__main__":
    sys.exit(main())
