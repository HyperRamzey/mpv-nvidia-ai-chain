#!/usr/bin/python3
"""
Usage: find-deps.py <binary> [<binary> ...]

Finds pacman/ALPM runtime dependencies for a binary or set of binaries based
on direct DT_NEEDED entries (via readelf -d, resolved to on-disk paths via ldd).

Self-contained: uses `pacman -Qqo` for ownership and one `pacman -Qi` dump
for the concrete dependency graph. Never traverses virtual Provides edges
during pruning (preventing unsound drops such as nvidia-utils via opengl-driver
or libpipewire via pipewire-jack).
"""

import os
import re
import subprocess
import sys

# Packages whose host provider is rewritten to a virtual/generic dependency so
# the resulting package installs cleanly across conflicting host flavours
# (pipewire-jack vs jack2, zlib-ng-compat vs zlib). Virtualised roots must
# NEVER prune other owners during transitive reduction.
VIRTUAL_MAP = {
    "jack": "libjack.so=0-64",
    "jack2": "libjack.so=0-64",
    "pipewire-jack": "libjack.so=0-64",
    "zlib-ng-compat": "zlib",
}

NEEDED_RE = re.compile(r"\(NEEDED\).*\[([^\]]+)\]")
LDD_RE = re.compile(r"^\s*(\S+)\s+=>\s+(\S+)\s+\(0x[0-9a-fA-F]+\)")
FIELD_RE = re.compile(r"^([A-Z][A-Za-z ]*?)\s*:\s*(.*)$")


def subprocess_get_lines(args, fail_okay=False):
    env = dict(os.environ)
    env["LC_ALL"] = "C"
    try:
        output = subprocess.check_output(args, env=env, stderr=subprocess.DEVNULL)
    except subprocess.CalledProcessError as exc:
        if fail_okay:
            output = exc.output
        else:
            raise
    return output.decode("utf-8", errors="replace").splitlines()


def parse_needed(readelf_lines):
    """Extract direct DT_NEEDED sonames from `readelf -d` output."""
    return {m.group(1) for line in readelf_lines if (m := NEEDED_RE.search(line))}


def parse_ldd_map(ldd_lines):
    """Map soname -> resolved filesystem path from `ldd` output."""
    resolved = {}
    for line in ldd_lines:
        m = LDD_RE.match(line)
        if m:
            soname, path = m.group(1), m.group(2)
            if path.startswith("/"):
                resolved[soname] = path
    return resolved


def parse_pacman_qi(lines):
    """Parse `pacman -Qi` into (graph, provided_by), including wrapped lines."""
    graph = {}
    provided_by = {}
    name = None
    field = None

    def add_provides(pkg, tokens):
        for tok in tokens:
            if tok and tok != "None":
                pname = re.split(r"[<>=]", tok, maxsplit=1)[0]
                provided_by.setdefault(pname, set()).add(pkg)

    for line in lines:
        if not line.strip():
            name = field = None
            continue
        m = FIELD_RE.match(line)
        if m:
            field = m.group(1)
            value = m.group(2).strip()
            if field == "Name":
                name = value
                graph.setdefault(name, set())
            elif field == "Depends On" and name:
                graph[name].update(v for v in value.split() if v and v != "None")
            elif field == "Provides" and name:
                add_provides(name, value.split())
            continue
        if not name:
            continue
        if field == "Depends On":
            graph[name].update(v for v in line.split() if v and v != "None")
        elif field == "Provides":
            add_provides(name, line.split())

    return graph, provided_by


def concrete_dep_names(pkg, graph):
    """Return concrete package-name dependencies of `pkg` present in `graph`."""
    deps = set()
    for tok in graph.get(pkg, ()):
        tok = re.sub(r"\(.*\)", "", tok).strip()
        if not tok:
            continue
        dep = re.split(r"[<>=]", tok, maxsplit=1)[0]
        if dep in graph:
            deps.add(dep)
    return deps


def concrete_closure(start_pkgs, graph):
    """Transitive closure over concrete package-name edges only (never virtuals)."""
    seen = set()
    stack = list(start_pkgs)
    while stack:
        pkg = stack.pop()
        if pkg in seen or pkg not in graph:
            continue
        seen.add(pkg)
        stack.extend(concrete_dep_names(pkg, graph))
    return seen


def resolve_dependencies(owners, graph, virtual_map=None):
    """Map host-specific providers and prune strictly redundant concrete deps.

    Soundness invariants:
      1. Virtualised packages (e.g. pipewire-jack -> libjack.so=0-64) are
         remapped BEFORE pruning and do NOT contribute transitive edges, so
         jack2 systems still receive explicit `libpipewire`.
      2. Only concrete package-name edges (`dep in graph`) are traversed, so
         virtual OR-dependencies like `opengl-driver` never prune `nvidia-utils`.
    """
    vmap = VIRTUAL_MAP if virtual_map is None else virtual_map
    mapped = {str(vmap.get(pkg, pkg)) for pkg in owners if pkg}

    needed = set(mapped)
    for pkg in mapped:
        if pkg not in graph:
            continue
        reachable = concrete_closure(concrete_dep_names(pkg, graph), graph) - {pkg}
        needed.difference_update(reachable)

    return sorted(needed)


def query_owners(libs, runner=subprocess_get_lines):
    """Query owning pacman packages for `libs` in a single batched `pacman -Qqo`.

    Arch `pacman --query --owns --quiet <paths...>` exits non-zero if any path
    is unowned while still printing owners for the remaining paths on stdout.
    If a failing batch produces no stdout lines (partial-failure fallback),
    retry each library individually so one unowned path never hides valid owners.
    """
    sorted_libs = sorted(libs)
    if not sorted_libs:
        return set()

    try:
        lines = runner(
            ["pacman", "--query", "--owns", "--quiet", *sorted_libs],
            fail_okay=False,
        )
    except subprocess.CalledProcessError as exc:
        raw = exc.output or b""
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", errors="replace")
        lines = raw.splitlines()
        if not lines and len(sorted_libs) > 1:
            lines = []
            for lib in sorted_libs:
                lines.extend(
                    runner(
                        ["pacman", "--query", "--owns", "--quiet", lib],
                        fail_okay=True,
                    )
                )

    return {line.strip() for line in lines if line.strip()}


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    if not args:
        sys.exit("Usage: find-deps.py <binary> [<binary> ...]")

    for var in ("LD_LIBRARY_PATH", "LD_PRELOAD"):
        os.environ.pop(var, None)

    direct_sonames = set()
    for binary in args:
        direct_sonames.update(parse_needed(subprocess_get_lines(["readelf", "-d", binary])))

    ldd_map = parse_ldd_map(subprocess_get_lines(["ldd"] + list(args)))
    libs = {ldd_map[so] for so in direct_sonames if so in ldd_map}

    owners = query_owners(libs)

    graph = parse_pacman_qi(subprocess_get_lines(["pacman", "--query", "--info"]))[0]
    print(" ".join(resolve_dependencies(owners, graph)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
