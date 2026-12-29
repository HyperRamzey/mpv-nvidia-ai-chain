# mpv with NVIDIA AI Video & CRT Beam Simulation

A ready-to-run build of **mpv** with native **Dolby Vision**, **NVIDIA AI video enhancement** (Video Super Resolution, RTX TrueHDR, Video Frame Generation, and optional DLSS 5 Neural Render), a **Blur Busters CRT Beam Simulator**, and an integrated **right-click GUI menu** — packaged for Arch Linux, Ubuntu 24.04 / Debian, and Windows.

Launch **`mpv-ai`** whenever you want the AI chain enabled, or run plain **`mpv`** anytime for standard playback with zero AI filters forced.

---

## What It Does

- **Video Super Resolution (VSR)** — AI upscaling, compression cleanup, and 1:1 denoise/deblur that automatically adapts to your window or display resolution.
- **RTX TrueHDR (SDR → HDR10)** — Automatically expands SDR video to HDR10 when playing on an HDR display, and stays off on SDR displays or native HDR / Dolby Vision video.
- **Video Frame Generation (VFG)** — Smooth optical-flow frame interpolation that automatically picks clean integer cadence multipliers for your monitor's refresh rate (120, 144, 165, 240+ Hz) with optional scene-cut protection.
- **DLSS 5 Neural Render** *(optional, RTX 50-series)* — Temporal detail reconstruction and denoising ahead of upscaling and frame generation, with four live profiles (`Faithful`, `Natural`, `Cinematic`, `Extreme`).
- **Blur Busters CRT Beam Simulator** — Rolling-scan per-pixel impulse shader for 120–240+ Hz OLED and LCD displays that cuts sample-and-hold motion blur across SDR, HDR10 PQ, HLG, and Windows HDR without dimming your peak brightness.
- **Native Dolby Vision** — Hardware-accelerated Dolby Vision Profile 5, Profile 7 (including Full Enhancement Layer), and Profile 8.1 playback across the full pipeline.
- **Built-in Right-Click Menu (`AI Video (VF&X) ▸`)** — Toggle and fine-tune every filter live from mpv's context menu with live checkmarks (on-screen dropdown on Linux, native popup menu on Windows).

---

## Requirements

- **GPU**: NVIDIA RTX graphics card with an up-to-date NVIDIA driver.
  - On **Linux Wayland / KDE Plasma 6.8+**, use **NVIDIA driver 620.85.02 or newer** for smooth high-refresh frame pacing across pause/resume.
- **NVIDIA Maxine VFX Runtime (SDK 1.3)**:
  - **Linux**: place the VFX SDK libraries in `~/.local/lib/vsr-player` (or point `NV_VIDEO_EFFECTS_PATH` to your folder).
  - **Windows**: place the VFX SDK DLLs in a `vsr-player\` folder next to `mpv.exe` (or set `NV_VIDEO_EFFECTS_PATH`).
  - If the SDK is not installed, `mpv` still plays normally — the AI filters simply step aside without errors.
- **Optional — DLSS 5 Neural Render**: requires an RTX 50-series GPU and `dlssnr-helper` from [bmitch87/DLSS5VKLayer](https://github.com/bmitch87/DLSS5VKLayer). Neural Render is off by default (`0` passes), so you do not need the helper unless you turn it on.

---

## Installation

Prebuilt packages are published on the [GitHub Releases](https://github.com/HyperRamzey/mpv-nvidia-ai-chain/releases) page.

### Arch Linux

Download the `.pkg.tar.zst` package from Releases and install it:

```sh
sudo pacman -U mpv-dovi-vfx-git-*.pkg.tar.zst
```

This replaces the distribution `mpv` package and installs `mpv-ai` along with default configs, scripts, and the CRT Beam shader. Your existing `~/.config/mpv/mpv.conf` keeps working unchanged.

### Ubuntu 24.04 / Debian

Download the `.deb` package from Releases and install it:

```sh
sudo apt install ./mpv-dovi-vfx_*_amd64.deb
```

Native Wayland HDR is supported out of the box on Ubuntu 24.04+, and `mpv-ai` is installed ready to run.

### Windows (Experimental)

> Windows builds are compiled and verified in CI, and have not yet been tested on a live Windows machine.

1. Download and extract the `-win64.zip` archive from Releases.
2. Drop the NVIDIA Maxine VFX SDK DLLs into `vsr-player\` next to `mpv.exe` (or set `NV_VIDEO_EFFECTS_PATH`).
3. Launch videos with `mpv-ai.cmd` (or drag and drop a video onto `mpv-ai.cmd`).

---

## Quick Start

```sh
# Play with the NVIDIA AI video chain enabled
mpv-ai movie.mkv

# Play with standard mpv (no AI filters forced; CRT Beam Simulator still works on demand)
mpv movie.mkv
```

Want to send YouTube, Twitch, or web streams straight to `mpv-ai`? Check out the companion browser extension: [mpv-ai-extension](https://github.com/HyperRamzey/mpv-ai-extension).

---

## Right-Click Menu (`AI Video (VF&X) ▸`)

**Right-click** anywhere on the video — or press **`g` then `x`**, **`Menu`**, or **`Shift+F10`** — to open mpv's context menu and expand **`AI Video (VF&X) ▸`**:

- **DLSS 5 Neural Render**: toggle on/off, switch between 1 or 2 passes, pick a profile (`Faithful`, `Natural`, `Cinematic`, `Extreme`), adjust processing scale (`25%–100%`), toggle AutoMask / skin protection, or fine-tune intensity, shadows, detail, and sharpness.
- **Video Super Resolution (VSR)**: choose scale (`Auto`, `4/3x`, `1.5x`, `2x`, `3x`, `4x`, `Off`), mode (`Standard`, `High Bitrate`, `Streaming`, `Denoise`, `Deblur`), quality (`Low`–`Ultra`), and strength.
- **TrueHDR (SDR → HDR10)**: toggle on/off and pick your display peak brightness (`400–2000 nits`).
- **Frame Generation (VFG)**: toggle on/off, toggle scene-cut detection, pick a multiplier (`Auto`, `2x`–`8x`), or set an auto-max / FPS cap.
- **CRT Beam Simulator**: toggle rolling scan, reset to auto, pick subframes (`2`–`12`), scan direction, HDR headroom, modulation depth, chroma balance, LCD anti-retention, and raster phase.
- **HUD & Status**: show the AI chain or CRT Beam on-screen status overlay.

When launched with plain `mpv` (without `mpv-ai`), the CUDA filter submenus automatically appear grayed out while **CRT Beam Simulator** and **HUD & Status** remain ready to use.

---

## Keyboard Shortcuts

Every shortcut is chosen for **60% keyboards** (no numpad required) with **zero conflicts** against stock `mpv`, KDE Plasma, GNOME / Ubuntu, Windows 11, or NVIDIA App Overlay hotkeys.

### Menu & On-Screen HUD

| Shortcut | Action |
| --- | --- |
| `MBTN_RIGHT` | Open right-click context menu (`AI Video (VF&X)`) |
| `g-x` | Open context menu (60%-keyboard chord, no `Fn` key needed) |
| `MENU` | Open context menu (Menu key) |
| `Shift+F10` | Open context menu (accessibility shortcut) |
| `Ctrl+Alt+h` | Show AI chain & DLSS 5 status HUD |
| `Ctrl+Alt+v` | Show CRT Beam Simulator status (MPRT, sweep Hz, pacing) |

### Video Super Resolution & TrueHDR

| Shortcut | Action |
| --- | --- |
| `Ctrl+Alt+u` | Cycle VSR scale (`auto → 4/3 → 1.5 → 2 → off`) |
| `Ctrl+Alt+q` | Cycle VSR mode (`standard → high-bitrate → streaming → denoise → deblur`) |
| `Ctrl+Alt+.` | Increase VSR strength (`+0.10`) |
| `Ctrl+Alt+,` | Decrease VSR strength (`-0.10`) |
| `Ctrl+Alt+Shift+h` | Toggle TrueHDR (SDR → HDR10) |
| `Ctrl+Alt+Shift+p` | Cycle TrueHDR peak brightness (`400 → 630 → 800 → 1000 → 1500 → 2000` nits) |

### Frame Generation (VFG)

| Shortcut | Action |
| --- | --- |
| `Ctrl+Alt+f` | Toggle Frame Generation (`auto` / `off`) |
| `Ctrl+Alt+Shift+f` | Cycle Frame Generation multiplier (`auto → 2x → 3x → 4x → 6x → 8x`) |
| `Ctrl+Alt+Shift+q` | Toggle scene-cut detection (`yes` / `no`) |

### DLSS 5 Neural Render

| Shortcut | Action |
| --- | --- |
| `Ctrl+Alt+n` | Toggle DLSS 5 Neural Render on / off |
| `Ctrl+Alt+1` | Enable DLSS 5 NR — 1 pass (faster) |
| `Ctrl+Alt+2` | Enable DLSS 5 NR — 2 passes (higher temporal stability) |
| `Ctrl+Alt+c` | Cycle passes (`Off → 1 → 2 → Off`) |
| `Ctrl+Alt+0` | Turn off DLSS 5 NR (passthrough) |
| `Ctrl+Alt+Shift+n` | Force off DLSS 5 NR and stop the helper process |
| `Ctrl+Alt+p` | Cycle profile (`Faithful → Natural → Cinematic → Extreme`) |
| `Ctrl+Alt+]` / `Ctrl+Alt+=` | Increase NR processing scale (`25% → 50% → 65% → 75% → 100%`) |
| `Ctrl+Alt+[` / `Ctrl+Alt+-` | Decrease NR processing scale |
| `Ctrl+Alt+i` / `Ctrl+Alt+Shift+i` | Adjust intensity (`+0.05` / `-0.05`) |
| `Ctrl+Alt+o` / `Ctrl+Alt+Shift+o` | Adjust local tone / shadow lift (`+0.10` / `-0.10`) |
| `Ctrl+Alt+e` / `Ctrl+Alt+Shift+e` | Adjust local structure / detail (`+0.10` / `-0.10`) |
| `Ctrl+Alt+x` / `Ctrl+Alt+Shift+x` | Adjust neural sharpness (`+0.10` / `-0.10`) |
| `Ctrl+Alt+k` | Cycle skin protection (`Auto → 0.0 → 0.5 → 1.0 → 1.5 → 2.0`) |
| `Ctrl+Alt+Shift+k` | Toggle AutoMask (protects UI and text) |

### CRT Beam Simulator

| Shortcut | Action |
| --- | --- |
| `Ctrl+Alt+b` | Toggle CRT Beam Simulator (rolling scan) |
| `Ctrl+Alt+Shift+b` | Cycle subframes (`2 → 3 → 4 → 5 → 6 → 8 → 10 → 12`) |
| `Ctrl+Alt+r` | Reset subframes, gain, and strength back to auto |
| `Ctrl+Alt+4` | Toggle subframes between auto (72 Hz target sweep) and manual |
| `Ctrl+Alt+3` | Toggle peak flash cap between auto (`1.0`) and manual |
| `Ctrl+Alt+w` / `Ctrl+Alt+Shift+w` | Adjust HDR PQ beam headroom (`+0.25x` / `-0.25x`, `1.0x–8.0x`) |
| `Ctrl+Alt+g` / `Ctrl+Alt+Shift+g` | Adjust peak flash cap (`+0.025` / `-0.025`) |
| `Ctrl+Alt+z` / `Ctrl+Alt+Shift+z` | Adjust modulation depth / flicker strength (`+0.05` / `-0.05`) |
| `Ctrl+Alt+y` | Cycle scan direction (`top → bottom`, `bottom → top`, `global`, `left → right`, `right → left`) |
| `Ctrl+Alt+Shift+c` | Toggle chroma balance (linked RGB vs per-channel impulse) |
| `Ctrl+Alt+Shift+v` | Toggle LCD anti-retention phase slew (off by default for OLED) |
| `Ctrl+Alt+j` / `Ctrl+Alt+Shift+j` | Shift raster seam position (`+0.05` / `-0.05`) |

<details>
<summary><strong>Interactive console commands (press <code>~</code> in mpv)</strong></summary>

```sh
# Script commands (automatically refresh paused frames):
script-message dlssnr toggle
script-message dlssnr profile cinematic   # faithful, natural, cinematic, extreme
script-message dlssnr preset 0            # -1..15
script-message dlssnr scale 0.75          # 0.25..1.00
script-message dlssnr passes 2            # 0 (off), 1..4
script-message dlssnr intensity 0.85
script-message vsr mode high-bitrate      # standard, high-bitrate, streaming, denoise, deblur
script-message truehdr luminance 800      # 400..2000 nits
script-message vfg fps auto               # off, auto, 2..8
script-message beam sweep 120             # target CRT sweep Hz
script-message beam gamma 2.4             # SDR gamma (1.0..2.6 or auto)

# Direct filter commands:
vf-command dlssnr profile faithful
vf-command vsr mode high-bitrate
vf-command vsr strength 0.8
vf-command truehdr luminance 800
vf-command vfg scene-cut yes
vf-command vfg auto-cap 144
```

</details>

---

## Tips & Troubleshooting

- **4K video on a 1440p high-refresh monitor**: By default, `mpv-ai` keeps 1080p (and lower) video native so VSR can AI-upscale it to your display, keeps 4K video native on 4K displays, and automatically downscales 4K video cleanly to 1440p before Frame Generation on 1440p displays so high-refresh playback stays smooth up to 240 fps.
- **Customizing defaults**: Copy `/usr/share/mpv-dovi-vfx/ai.conf` to `~/.config/mpv/ai.conf` and edit freely — `mpv-ai` automatically uses your personal copy whenever it exists.
- **Older NVIDIA drivers on KDE Plasma 6.8+ (`< 620.85.02`)**: If you see stalls after unpausing on Wayland, upgrade to NVIDIA driver `620.85.02` or newer. As a temporary workaround, add `vulkan-swap-mode=mailbox` to `~/.config/mpv/ai.conf` (when not using CRT Beam Simulator) or start your session with `KWIN_WAYLAND_SUPPORT_COMMIT_TIMING_V1=0`.

---

## Building from Source

```sh
git clone https://github.com/HyperRamzey/mpv-nvidia-ai-chain
cd mpv-nvidia-ai-chain
```

- **Arch Linux**: `makepkg -f --check && sudo pacman -U mpv-dovi-vfx-git-*.pkg.tar*`
- **Ubuntu 24.04 / Debian**: `packaging/deb/build-deb.sh`
- **Windows (MSYS2 UCRT64)**: `packaging/win/build-win.sh`

## Further Documentation

- [AI Chain Deep Dive](docs/AI-CHAIN.md) — pipeline architecture, filter options, and tuning notes
- [CRT Beam Simulator Guide](docs/CRT-BEAM.md) — optical theory, HDR headroom tuning, and verification
- [DLSS 5 Neural Render Notes](docs/DLSS5-NR-PLAN.md) — helper setup, profiles, and measurements

## License

Licensed under the GNU General Public License version 2 or later. See [LICENSE.md](LICENSE.md) for full license text and third-party notices.
