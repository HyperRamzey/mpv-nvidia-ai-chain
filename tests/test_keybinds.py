"""Zero-overlap keybinding validation gate across repo/input.conf, Lua scripts, stock mpv, and OS/NVIDIA hotkeys."""

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
INPUT_CONF = REPO_ROOT / "input.conf"
NR_TOGGLE_LUA = REPO_ROOT / "scripts" / "nr-toggle.lua"
BEAM_SIM_LUA = REPO_ROOT / "scripts" / "beam-sim.lua"

STOCK_INPUT_CANDIDATES = [
    REPO_ROOT.parent / "build" / "work-r15" / "mpv" / "etc" / "input.conf",
    REPO_ROOT.parent / "build" / "makepkg-upgrade" / "mpv-dovi-vfx-git" / "src" / "mpv" / "etc" / "input.conf",
]

# Complete fallback set of stock mpv 0.42 bindings (used in CI when unpacked mpv tree is absent).
FALLBACK_STOCK_BINDINGS = {
    "MBTN_LEFT": "ignore",
    "MBTN_LEFT_DBL": "cycle fullscreen",
    "MBTN_RIGHT": "script-binding select/context-menu",
    "MBTN_BACK": "playlist-prev",
    "MBTN_FORWARD": "playlist-next",
    "Ctrl+MBTN_LEFT": "script-binding positioning/drag-to-pan",
    "WHEEL_UP": "add volume 2",
    "WHEEL_DOWN": "add volume -2",
    "WHEEL_LEFT": "seek -10",
    "WHEEL_RIGHT": "seek 10",
    "MENU": "script-binding select/context-menu",
    "Shift+F10": "script-binding select/context-menu",
    "g": "ignore",
    "g-p": "script-binding select/select-playlist",
    "g-s": "script-binding select/select-sid",
    "g-S": "script-binding select/select-secondary-sid",
    "g-a": "script-binding select/select-aid",
    "g-v": "script-binding select/select-vid",
    "g-t": "script-binding select/select-track",
    "g-c": "script-binding select/select-chapter",
    "g-e": "script-binding select/select-edition",
    "g-l": "script-binding select/select-subtitle-line",
    "g-L": "script-binding select/select-secondary-subtitle-line",
    "g-d": "script-binding select/select-audio-device",
    "g-h": "script-binding select/select-watch-history",
    "g-w": "script-binding select/select-watch-later",
    "g-b": "script-binding select/select-binding",
    "g-r": "script-binding select/show-properties",
    "g-m": "script-binding select/menu",
    "Ctrl+p": "script-binding select/menu",
    "Ctrl+h": "cycle-values hwdec no auto",
    "Ctrl+s": "screenshot window",
    "Alt+s": "screenshot each-frame",
    "Ctrl+w": "quit",
    "Ctrl+c": "quit 4",
    "Ctrl+v": "update-clipboard text",
    "Ctrl+r": "reload",
    "Ctrl++": "add audio-delay 0.1",
    "Ctrl+-": "add audio-delay -0.1",
    "Alt+0": "set window-scale 0.5",
    "Alt+1": "set window-scale 1",
    "Alt+2": "set window-scale 2",
    "Alt+v": "cycle secondary-sub-visibility",
    "Alt++": "add video-zoom 0.1",
    "Alt+-": "add video-zoom -0.1",
    "Ctrl+m": "discnav menu",
    "Ctrl+M": "discnav popup",
}

ALLOWED_STOCK_OVERLAPS = {
    "MBTN_RIGHT": "script-binding select/context-menu",
    "MENU": "script-binding select/context-menu",
    "Shift+F10": "script-binding select/context-menu",
}

NON_LETTER_NO_SHIFT = set("0123456789[]-=,.;/'\\`")

MODIFIER_ORDER = ("Ctrl", "Alt", "Shift", "Meta")
MODIFIER_ALIASES = {
    "ctrl": "Ctrl",
    "alt": "Alt",
    "shift": "Shift",
    "meta": "Meta",
    "super": "Meta",
}


def normalize_key_chord(raw_key):
    """Normalize an mpv key spec following mp_normalize_keycode() in input/keycodes.c:378-398.

    Returns (normalized_key, error_or_None). Flags Shift+ on non-letter ASCII keys
    because mp_normalize_keycode silently strips Shift without shifting the symbol.
    """
    parts = raw_key.split("-")
    # Handle trailing/standalone "-" key (e.g. "Ctrl+Alt+-", "Alt+-", "Ctrl+-")
    if raw_key.endswith("+-") or raw_key == "-":
        steps = [raw_key]
    elif len(parts) > 1 and all(p for p in parts):
        steps = parts
    else:
        steps = [raw_key]

    norm_steps = []
    for step in steps:
        # Handle trailing "+" key (e.g. "Alt++", "Ctrl++")
        if step.endswith("++"):
            tokens = step[:-2].split("+")
            base = "+"
        elif step == "+":
            tokens = []
            base = "+"
        else:
            split = step.split("+")
            tokens = split[:-1]
            base = split[-1]

        mods = set()
        for tok in tokens:
            m = MODIFIER_ALIASES.get(tok.lower())
            if not m:
                return raw_key, f"unknown modifier {tok!r} in {raw_key!r}"
            mods.add(m)

        if "Shift" in mods and len(base) == 1 and base in NON_LETTER_NO_SHIFT:
            return raw_key, (
                f"illegal Shift+ on non-letter key {raw_key!r}: mpv mp_normalize_keycode "
                f"strips Shift without shifting {base!r}"
            )

        # mp_normalize_keycode folds Shift+<a..z> into uppercase <A..Z> (clears Shift bit).
        if len(base) == 1 and "a" <= base <= "z" and "Shift" in mods:
            base = base.upper()
            mods.remove("Shift")
        elif len(base) == 1 and "A" <= base <= "Z" and "Shift" in mods:
            mods.remove("Shift")
        elif len(base) > 1:
            # Named keys are case-insensitive in mpv (e.g. left == LEFT, f10 == F10).
            base = base.upper()

        ordered = [m for m in MODIFIER_ORDER if m in mods]
        norm_steps.append("+".join(ordered + [base]))

    return "-".join(norm_steps), None


# Forbidden OS / KDE Plasma 6 / GNOME Ubuntu 24.04+ / Win11 / NVIDIA App global hotkeys.
FORBIDDEN_GLOBAL_KEYS = {
    normalize_key_chord(k)[0]: reason
    for k, reason in [
        ("Ctrl+Alt+t", "KDE Konsole / Ubuntu GNOME Terminal global hotkey"),
        ("Ctrl+Alt+Shift+t", "Ubuntu GNOME Terminal / KDE Konsole chord"),
        ("Ctrl+Alt+d", "Ubuntu GNOME Show Desktop / KDE Spectacle global hotkey"),
        ("Ctrl+Alt+l", "KDE Plasma / Cinnamon / Xfce Lock Screen global hotkey"),
        ("Ctrl+Alt+m", "NVIDIA App / GeForce Experience Overlay global mic mute"),
        ("Ctrl+Alt+a", "KDE KWin Activate Window Demanding Attention"),
        ("Ctrl+Alt+s", "KDE Spectacle Active Window Screenshot / Cinnamon shade"),
        ("Ctrl+Alt+Shift+s", "KDE Spectacle / screenshot variant"),
        ("Ctrl+Alt+Shift+r", "GNOME Shell global Screencast recording hotkey"),
        ("Ctrl+Alt+Del", "Linux / Windows system security / reboot hotkey"),
        ("Ctrl+Alt+Tab", "Windows 11 / GNOME persistent app / top-bar switcher"),
        ("Ctrl+Alt+Esc", "KDE KWin Force Quit global hotkey"),
        ("Ctrl+Alt+Space", "OS / IME global shortcut"),
        ("Alt+z", "NVIDIA App Overlay global toggle"),
        ("Alt+r", "NVIDIA App Performance Overlay global toggle"),
        *[(f"Ctrl+Alt+F{n}", f"Linux VT switch Ctrl+Alt+F{n}") for n in range(1, 13)],
        *[(f"Alt+F{n}", f"OS/NVIDIA Alt+F{n} global hotkey") for n in range(1, 13)],
    ]
}


def parse_user_input_conf(text):
    """Parse active (key, command) entries from repo/input.conf."""
    entries = []
    for lineno, raw in enumerate(text.splitlines(), 1):
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        code = stripped.split("#", 1)[0].strip()
        if not code:
            continue
        parts = code.split(None, 1)
        key = parts[0]
        cmd = " ".join(parts[1].split()) if len(parts) > 1 else ""
        entries.append((lineno, key, cmd))
    return entries


def parse_stock_mpv_input_conf():
    """Parse stock mpv/etc/input.conf if present locally, else use verified fallback."""
    for cand in STOCK_INPUT_CANDIDATES:
        if cand.is_file():
            bindings = {}
            for raw in cand.read_text(encoding="utf-8").splitlines():
                if raw.startswith("#") and len(raw) > 1 and raw[1] not in (" ", "#", "\t"):
                    body = raw[1:].split("#", 1)[0].strip()
                    if not body or body.startswith("default-bindings"):
                        continue
                    parts = body.split(None, 1)
                    norm, err = normalize_key_chord(parts[0])
                    if err is None:
                        bindings[norm] = " ".join(parts[1].split()) if len(parts) > 1 else ""
            return bindings, str(cand)
    return {normalize_key_chord(k)[0]: v for k, v in FALLBACK_STOCK_BINDINGS.items()}, "fallback"


def parse_lua_key_bindings(lua_path):
    """Extract (default_key_or_None, binding_name) pairs from mp.add_key_binding(...)."""
    text = lua_path.read_text(encoding="utf-8")
    pattern = re.compile(
        r'mp\.add_key_binding\(\s*(nil|"[^"]+"|\'[^\']+\')\s*,\s*"([^"]+)"'
    )
    found = []
    for raw_key, name in pattern.findall(text):
        key = None if raw_key == "nil" else raw_key[1:-1]
        found.append((key, name))
    return found


def validate_keybinds(entries, stock_bindings, script_bindings):
    """Return a list of violation strings (empty means 100% clean)."""
    errors = []
    seen = {}

    for lineno, raw_key, cmd in entries:
        norm, err = normalize_key_chord(raw_key)
        if err:
            errors.append(f"line {lineno}: {err}")
            continue

        if norm in seen:
            errors.append(f"line {lineno}: duplicate key {raw_key!r} (normalizes to {norm!r}, first on line {seen[norm]})")
        else:
            seen[norm] = lineno

        if norm in FORBIDDEN_GLOBAL_KEYS:
            errors.append(
                f"line {lineno}: forbidden OS/NVIDIA global shortcut {raw_key!r} "
                f"({FORBIDDEN_GLOBAL_KEYS[norm]})"
            )

        if norm in stock_bindings:
            allowed_cmd = ALLOWED_STOCK_OVERLAPS.get(norm)
            if allowed_cmd is None or cmd != allowed_cmd:
                errors.append(
                    f"line {lineno}: overlaps stock mpv binding {norm!r} "
                    f"(stock={stock_bindings[norm]!r}, ours={cmd!r})"
                )

        if cmd.startswith("script-binding "):
            target = cmd.split(None, 1)[1].strip()
            if target != "select/context-menu":
                if "/" not in target:
                    errors.append(f"line {lineno}: unqualified script-binding {target!r}")
                else:
                    script_name, bind_name = target.split("/", 1)
                    known = script_bindings.get(script_name)
                    if known is None or bind_name not in known:
                        errors.append(
                            f"line {lineno}: script-binding {target!r} not registered in scripts/"
                        )

    return errors


class KeybindsTests(unittest.TestCase):
    def setUp(self):
        self.stock_bindings, self.stock_source = parse_stock_mpv_input_conf()
        self.nr_bindings = parse_lua_key_bindings(NR_TOGGLE_LUA)
        self.beam_bindings = parse_lua_key_bindings(BEAM_SIM_LUA)
        self.script_bindings = {
            "nr_toggle": {name for _, name in self.nr_bindings},
            "beam_sim": {name for _, name in self.beam_bindings},
        }
        self.entries = parse_user_input_conf(INPUT_CONF.read_text(encoding="utf-8"))

    def test_input_conf_zero_overlaps_and_all_targets_exist(self):
        self.assertGreaterEqual(len(self.entries), 45, "expected full Master Keybinding Table")
        errors = validate_keybinds(self.entries, self.stock_bindings, self.script_bindings)
        self.assertEqual(errors, [], "Keybind validation errors:\n" + "\n".join(errors))

    def test_lua_default_keys_clean_and_match_input_conf(self):
        input_by_target = {}
        for _, raw_key, cmd in self.entries:
            if cmd.startswith("script-binding "):
                target = cmd.split(None, 1)[1].strip()
                norm, err = normalize_key_chord(raw_key)
                self.assertIsNone(err)
                input_by_target.setdefault(target, set()).add(norm)

        lua_seen = {}
        for script_name, pairs in (("nr_toggle", self.nr_bindings), ("beam_sim", self.beam_bindings)):
            for default_key, bind_name in pairs:
                if default_key is None:
                    continue
                norm, err = normalize_key_chord(default_key)
                self.assertIsNone(err, f"{script_name}/{bind_name}: {err}")
                self.assertNotIn(norm, lua_seen, f"duplicate Lua default key {norm!r}")
                lua_seen[norm] = f"{script_name}/{bind_name}"
                self.assertNotIn(
                    norm, FORBIDDEN_GLOBAL_KEYS,
                    f"{script_name}/{bind_name} uses forbidden key {default_key!r}"
                )
                self.assertNotIn(
                    norm, self.stock_bindings,
                    f"{script_name}/{bind_name} collides with stock mpv key {norm!r}"
                )
                full_target = f"{script_name}/{bind_name}"
                self.assertIn(
                    norm, input_by_target.get(full_target, set()),
                    f"Lua default key {default_key!r} for {full_target} missing from repo/input.conf"
                )

    def test_validator_rejects_os_hijack_shift_nonletter_stock_overlap_and_missing_target(self):
        # Negative tests proving the validator catches every forbidden class.
        bad_os = validate_keybinds(
            [(1, "Ctrl+Alt+t", "script-binding nr_toggle/dlssnr-localtone-up")],
            self.stock_bindings, self.script_bindings,
        )
        self.assertTrue(any("forbidden OS/NVIDIA" in e for e in bad_os), bad_os)

        bad_shift = validate_keybinds(
            [(1, "Ctrl+Alt+Shift+1", "script-binding nr_toggle/dlssnr-on")],
            self.stock_bindings, self.script_bindings,
        )
        self.assertTrue(any("illegal Shift+ on non-letter" in e for e in bad_shift), bad_shift)

        bad_stock = validate_keybinds(
            [(1, "Ctrl+p", "script-binding nr_toggle/dlssnr-profile-cycle")],
            self.stock_bindings, self.script_bindings,
        )
        self.assertTrue(any("overlaps stock mpv" in e for e in bad_stock), bad_stock)

        bad_target = validate_keybinds(
            [(1, "Ctrl+Alt+b", "script-binding beam_sim/nonexistent-cmd")],
            self.stock_bindings, self.script_bindings,
        )
        self.assertTrue(any("not registered" in e for e in bad_target), bad_target)


if __name__ == "__main__":
    unittest.main()
