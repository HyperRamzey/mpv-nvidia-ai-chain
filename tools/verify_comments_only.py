#!/usr/bin/env python3
"""Prove that a set of C files changed only in comments and string literals.

  ./verify_comments_only.py <baseline-dir> <current-dir> file1.c file2.h ...

Checks per file:
  * code tokens, with comments replaced by whitespace and whitespace collapsed,
    must be identical (adding, removing, or splitting comments is allowed)
  * the number of string literals must be unchanged
  * each string's printf conversion specifiers (%d %s %.2f %04 PRIu64 ...) must
    be unchanged
  * character literals must be identical

Exit 0 = comments/strings only. Exit 1 = code changed. Exit 2 = usage/IO error.
"""
import os
import re
import sys

SPEC = re.compile(
    r"%(?:[-+ #0]*(?:\*|\d*)(?:\.(?:\*|\d*))?(?:hh|h|ll|l|j|z|t|L)?[diouxXeEfgGaAcspn%])"
    # Bare or flag/width/precision prefix at end of literal (e.g. "%04" PRIu64).
    r"|%(?:[-+ #0]*(?:\*|\d*)(?:\.(?:\*|\d*))?)(?=$)"
)


def tokens(src):
    """Split C source into ('code', text) / ('str', body) / ('chr', body).

    Comments are replaced by a single space inside the active code buffer rather
    than flushing it, so inserting, deleting, or splitting comments never alters
    the code-token list.
    """
    out, i, n, code = [], 0, len(src), []

    def flush():
        if code:
            out.append(("code", "".join(code)))
            code.clear()

    while i < n:
        c = src[i]
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            code.append(" ")
            while True:
                j = src.find("\n", i)
                if j < 0:
                    i = n
                    break
                end = j - 1 if j > i and src[j - 1] == "\r" else j
                i = j + 1
                if end > 0 and src[end - 1] == "\\":
                    continue
                break
        elif c == "/" and i + 1 < n and src[i + 1] == "*":
            code.append(" ")
            j = src.find("*/", i + 2)
            i = n if j < 0 else j + 2
        elif c in "\"'":
            flush()
            quote, j, buf = c, i + 1, []
            while j < n:
                if src[j] == "\\":
                    buf.append(src[j : j + 2])
                    j += 2
                    continue
                if src[j] == quote:
                    break
                buf.append(src[j])
                j += 1
            out.append(("str" if quote == '"' else "chr", "".join(buf)))
            i = j + 1
        else:
            code.append(c)
            i += 1
    flush()
    return out


def norm_code(t):
    return re.sub(r"[ \t\r\n]+", " ", t).strip()


def compare_sources(old, new):
    """Compare two C source strings; return (good, detail_dict)."""
    a, b = tokens(old), tokens(new)

    ca = [norm_code(t) for k, t in a if k == "code" and norm_code(t)]
    cb = [norm_code(t) for k, t in b if k == "code" and norm_code(t)]
    code_ok = ca == cb

    sa = [t for k, t in a if k == "str"]
    sb = [t for k, t in b if k == "str"]
    spec_ok = len(sa) == len(sb)
    bad = []
    if spec_ok:
        for i, (x, y) in enumerate(zip(sa, sb, strict=True)):
            if SPEC.findall(x) != SPEC.findall(y):
                spec_ok = False
                bad.append((i, x, y))

    ch_ok = [t for k, t in a if k == "chr"] == [t for k, t in b if k == "chr"]
    good = code_ok and spec_ok and ch_ok
    return good, {
        "code_ok": code_ok,
        "spec_ok": spec_ok,
        "ch_ok": ch_ok,
        "ca": ca,
        "cb": cb,
        "sa_len": len(sa),
        "sb_len": len(sb),
        "bad_specs": bad,
    }


def main(argv):
    if len(argv) < 4:
        print(__doc__)
        return 2
    base, cur, files = argv[1], argv[2], argv[3:]
    ok = True
    for f in files:
        bp, cp = os.path.join(base, f), os.path.join(cur, f)
        try:
            with open(bp, encoding="utf-8", errors="replace") as fh:
                old = fh.read()
            with open(cp, encoding="utf-8", errors="replace") as fh:
                new = fh.read()
        except OSError as exc:
            print(f"ERROR {f}: {exc}", file=sys.stderr)
            return 2

        good, info = compare_sources(old, new)
        ok = ok and good
        print(
            f"{'OK  ' if good else 'FAIL'} {f:18s} code={info['code_ok']} "
            f"fmt={info['spec_ok']} chr={info['ch_ok']} "
            f"strings={info['sa_len']}->{info['sb_len']}"
        )
        for i, x, y in info["bad_specs"][:3]:
            print(f"     spec mismatch #{i}: {x!r} -> {y!r}")
        if not info["code_ok"]:
            ca, cb = info["ca"], info["cb"]
            if len(ca) != len(cb):
                print(f"     code chunk count differs: {len(ca)} -> {len(cb)}")
            for x, y in zip(ca, cb, strict=False):
                if x != y:
                    print(
                        f"     first code diff:\n"
                        f"       OLD: {x[:160]}\n"
                        f"       NEW: {y[:160]}"
                    )
                    break

    print("\nRESULT:", "comments/strings only" if ok else "CODE CHANGED -- do not ship")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
