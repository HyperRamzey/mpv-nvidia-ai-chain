# NVIDIA AI video chain for mpv (Linux & experimental Windows)

Four NVIDIA NGX filters compiled into mpv (`hwup`, `vsr`, `truehdr`, `vfg`),
plus **DLSS 5 NeuralRender** (`dlssnr`) as an in-chain filter and a Blur Busters
**CRT Beam Simulator** (`OUTPUT` shader), packaged turnkey for Arch Linux,
Debian/Ubuntu 24.04, and Windows x86_64.

**Note:** Windows builds (`packaging/win/`) and Win32 runtime paths are built
and checked by CI in MSYS2 UCRT64 and have not been validated on a live Windows
machine.

```text
nvdec -> @hwup -> @dlssnr    -> @vsr        -> @truehdr     -> @vfg         -> gpu-next -> [crt-beam-sim]
         CUDA     DLSS 5 NR     scale=auto     SDR->HDR10      fps=auto        Vulkan      rolling scan
         upload   (passes=0)    viewport-fit   (auto HDR sync) max-fps=0       HDR/DoVi    per-pixel MPRT
```

Order is load-bearing: **NR runs before VSR, TrueHDR, and frame generation** so
upscaling, HDR expansion, and optical-flow interpolation operate on clean
frames.

## What is in here

| Path | What |
| --- | --- |
| `vfx-filters.patch` | 5 CUDA/VFX filters + Dolby Vision P5/P7 FEL/P8 CUDA decoder + Wayland 1.22 compat, pinned to mpv `ec8b33a694` |
| `PKGBUILD`, `mpv.install`, `find-deps.py` | Arch package: mpv + static libplacebo + static FFmpeg + turnkey `/usr/share/mpv-dovi-vfx/` & `/usr/bin/mpv-ai` |
| `packaging/` | Debian/Ubuntu builder (`deb/build-deb.sh`), Windows MSYS2 builder (`win/build-win.sh`, `win/mpv-ai.cmd`), Linux `mpv-ai` launcher |
| `ai.conf` | Unified viewport-adaptive `[ai]` chain (`vo=gpu-next`, `gpu-api=vulkan`, `hwdec=nvdec`, `hwdec-extra-frames=9`, labeled filters) |
| `input.conf` | Desktop-safe 60%-keyboard bindings for DLSS 5 NR, VFG, TrueHDR, and CRT Beam Sim |
| `scripts/vfg-sync.lua` | Display-refresh sync for VFG `max-fps` / `auto-max` and display-aware SDR/HDR auto-sync for TrueHDR |
| `scripts/nr-toggle.lua` | Controller for DLSS 5 NR lifecycle, passes, profiles, NGX presets, VFG toggle, and ASS OSD HUD |
| `scripts/beam-sim.lua` | CRT beam controller: SDR/PQ/HLG/scRGB + limited-range detection, VFG float-timestep pacing, lazy observers, ASS HUD |
| `shaders/crt-beam-sim.glsl` | Blur Busters rolling-scan CRT beam simulator (variable per-pixel MPRT, Talbot-Plateau conservation, 32-bit safe phase) |
| [mpv-ai-extension](https://github.com/HyperRamzey/mpv-ai-extension) | Chromium/Helium MV3 extension + native messaging host (separate repo) |
| `.github/workflows/` | `ci.yml` (reusable validation gate) and `release.yml` (Arch + Debian + Windows release builds) |
| `docs/AI-CHAIN.md` | Operation manual: chain design, trap list, rebuild workflow |
| `docs/DLSS5-NR-PLAN.md` | Design of record for DLSS 5 NR: SHM v20 protocol, residual composite, measurements |
| `docs/CRT-BEAM.md` | CRT beam simulator: physics, shader parameters, measured verification |
| `tools/` | `check_pkgbuild_sums.py` and `verify_comments_only.py` |

## Requirements

- **Arch Linux** (`PKGBUILD`), **Ubuntu 24.04** (`packaging/deb/build-deb.sh`),
  or **Windows x86_64** (`packaging/win/build-win.sh`, MSYS2 UCRT64).
- **RTX GPU + NVIDIA driver** (`nvidia-utils` / `libcuda.so.1`) and **NVRTC**
  (`cuda` on Arch, `libnvrtc12` on Ubuntu, bundled CUDA 12.9.2 NVRTC DLLs on
  Windows). NVRTC compiles native `sm_XX` CUBINs (with on-disk cache under
  `$XDG_CACHE_HOME/mpv-vfx`) so driver-vs-toolkit PTX mismatches do not occur.
- **NVIDIA Maxine VFX SDK 1.3** runtime placed in `$HOME/.local/lib/vsr-player`
  (or `$NV_VIDEO_EFFECTS_PATH` on Linux/Windows). Loaded via `dlopen()` /
  `LoadLibraryExW()`; when absent, `mpv` plays normally and VFX filters fail open.
- **RTX 50-series (Blackwell) + `dlssnr-helper`** from
  [bmitch87/DLSS5VKLayer](https://github.com/bmitch87/DLSS5VKLayer) only when
  enabling `dlssnr` (`passes >= 1`). Shipped `ai.conf` keeps `passes=0` (true
  passthrough).

## Build and install

### Arch Linux

```sh
git clone https://github.com/HyperRamzey/mpv-nvidia-ai-chain
cd mpv-nvidia-ai-chain
makepkg -f --check
sudo pacman -U mpv-dovi-vfx-git-*.pkg.tar*
mpv-ai movie.mkv
```

Turnkey out of the box: `/usr/bin/mpv-ai` loads `/usr/share/mpv-dovi-vfx/ai.conf`
(or `~/.config/mpv/ai.conf` if present), attaches bundled Lua scripts without
double-loading any user copies in `~/.config/mpv/scripts/`, and keeps plain
`mpv` completely untouched. Installing replaces the distribution `mpv` package
while linking `libplacebo` and `FFmpeg` statically inside `mpv` so system
libraries are untouched.

### Debian / Ubuntu 24.04

```sh
sudo apt install ./mpv-dovi-vfx_*_amd64.deb
mpv-ai movie.mkv
```

Built natively by `packaging/deb/build-deb.sh`: links `libdovi 3.5.0` statically
(zero conflict with distro `libdovi3`), enables native Wayland HDR via
`wayland-protocols 1.50` (`wp_color_manager_v1` / `wp_color_representation_v1`)
while remaining ABI-compatible with Noble's `libwayland-client.so.0` (1.22), and
installs `/usr/share/mpv-dovi-vfx/` + `/usr/bin/mpv-ai`.

### Windows (MSYS2 UCRT64 — experimental)

```sh
packaging/win/build-win.sh
```

Extract the `.zip` and launch `mpv-ai.cmd` (forces `--vo=gpu-next --gpu-api=vulkan`
for zero-copy CUDA/Vulkan interop). Bundles CUDA 12.9.2 NVRTC DLLs +
`LICENSE-NVIDIA-NVRTC.txt` and excludes `vulkan-1.dll` so Windows loads the GPU
driver's Vulkan loader from `System32`. Place NVIDIA Maxine VFX SDK DLLs in
`vsr-player\` next to `mpv.exe` (or set `NV_VIDEO_EFFECTS_PATH`).

## Desktop-Safe 60% Keyboard Controls

Shortcuts avoid GNOME/Ubuntu desktop bindings (`Ctrl+Alt+t/l/d`) and require no
numpad (`input.conf`):

| Shortcut | Binding | Description |
| --- | --- | --- |
| `Ctrl+Alt+n` | `nr_toggle/dlssnr-toggle` | Toggle DLSS 5 Neural Render (defaults to 2 passes) |
| `Ctrl+Alt+1` / `2` | `nr_toggle/dlssnr-on` / `-2pass` | Enable DLSS 5 NR with 1 or 2 passes |
| `Ctrl+Alt+c` | `nr_toggle/dlssnr-passes-cycle` | Cycle passes (OFF -> 1 -> 2 -> OFF) |
| `Ctrl+Alt+0` / `Shift+n` | `nr_toggle/dlssnr-off` / `-force-off` | Turn off NR / force stop helper |
| `Ctrl+Alt+p` | `nr_toggle/dlssnr-profile-cycle` | Cycle profiles (`faithful` -> `natural` -> `cinematic` -> `extreme`) |
| `Ctrl+Alt+]` / `[` | `nr_toggle/dlssnr-scale-up/down` | Adjust work scale (25% -> 50% -> 65% -> 75% -> 100%) |
| `Ctrl+Alt+i` / `Shift+i` | `nr_toggle/dlssnr-intensity` | Intensity (+/-0.05) |
| `Ctrl+Alt+o` / `Shift+o` | `nr_toggle/dlssnr-localtone` | Local tone (+/-0.10) |
| `Ctrl+Alt+e` / `Shift+e` | `nr_toggle/dlssnr-localstructure` | Local structure (+/-0.10) |
| `Ctrl+Alt+s` / `Shift+s` | `nr_toggle/dlssnr-sharpness` | Sharpness (+/-0.10) |
| `Ctrl+Alt+k` | `nr_toggle/dlssnr-skin-cycle` | Cycle skin protection (`Auto` / `0.0..2.0`) |
| `Ctrl+Alt+m` | `nr_toggle/dlssnr-automask-toggle` | Toggle AutoMask (UI/text protection) |
| `Ctrl+Alt+f` | `nr_toggle/vfg-toggle` | Toggle Frame Generation (VFG auto / off) |
| `Ctrl+Alt+q` | `vfg_sync/truehdr-toggle` | Toggle TrueHDR SDR->HDR10 up-conversion |
| `Ctrl+Alt+h` | `nr_toggle/dlssnr-status` | DLSS 5 ASS OSD status card |
| `Ctrl+Alt+b` | `beam_sim/beam-toggle` | Toggle CRT Beam Simulator |
| `Ctrl+Alt+Shift+b` | `beam_sim/beam-subframes-cycle` | Cycle beam subframes (2..12) |
| `Ctrl+Alt+u` | `beam_sim/beam-subframes-auto` | Return beam subframes to auto |
| `Ctrl+Alt+g` / `Shift+g` | `beam_sim/beam-gain-up/down` | Peak flash cap (+/-0.025; `1.0` keeps full brightness) |
| `Ctrl+Alt+w` / `Shift+w` | `beam_sim/beam-headroom-up/down` | HDR beam headroom (+/-0.25x) |
| `Ctrl+Alt+x` / `Shift+x` | `beam_sim/beam-strength-up/down` | Modulation depth (+/-0.10) |
| `Ctrl+Alt+z` | `beam_sim/beam-chroma-toggle` | Toggle single-window vs per-channel chroma balance |
| `Ctrl+Alt+y` | `beam_sim/beam-direction-cycle` | Raster: `top2bottom` -> `bottom2top` -> `global` -> `left2right` -> `right2left` |
| `Ctrl+Alt+j` / `Shift+j` | `beam_sim/beam-raster-up/down` | Raster phase shift (+/-0.05 sweep) |
| `Ctrl+Alt+r` | `beam_sim/beam-anti-retention-toggle` | LCD anti-retention slew (off = OLED + temporal dither) |
| `Ctrl+Alt+v` | `beam_sim/beam-status` | Beam status card (subframes, MPRT, sweep Hz, pipeline health) |

### Console Commands (`~` interactive console)

```sh
# Via script-message (auto-refreshes paused frames):
script-message dlssnr toggle
script-message dlssnr profile cinematic   # faithful, natural, cinematic, extreme
script-message dlssnr preset 0            # NGX render preset (-1..15)
script-message dlssnr scale 0.75          # 0.25 .. 1.00
script-message dlssnr passes 2            # 0 (off), 1..4
script-message dlssnr intensity 0.85
script-message truehdr toggle             # on | off | auto
script-message beam sweep 120             # target sweep Hz (retargets VFG)
script-message beam gamma 2.4             # SDR gamma (1.0..2.6 or auto)

# Direct vf-command (all filters are explicitly labeled in ai.conf):
vf-command dlssnr profile faithful
vf-command dlssnr preset 2
vf-command vsr mode high-bitrate
vf-command vsr strength 0.8
vf-command truehdr luminance 800
vf-command vfg scene-cut yes
vf-command vfg auto-cap 144
```

## Architecture Highlights (r15)

- **Zero-allocation pooled CUDA outputs** (`AVBufferPool` in `cuda_shared.c`)
  across `hwup`, `vsr`, `truehdr`, `vfg`, and `dlssnr` + metadata-only VFG pair
  shells (releases NVDEC/DR surfaces immediately, eliminating quit-time
  `num_dr_buffers == 0` assertions).
- **Unified native CUBIN/PTX NVRTC compiler + disk cache** (`$XDG_CACHE_HOME/mpv-vfx`)
  with 1-LSB Interleaved Gradient Noise (IGN) dithering across `dovi_to_rgb`,
  `yuv_to_rgba`, and `dlssnr_proc`.
- **Full Dolby Vision P5 / P7 (MEL+FEL) / P8 CUDA reconstruction**: `f_output_chain.c`
  pairs BL+EL before all AI filters (including `truehdr`), `vf_hwup` uploads
  SW-decoded EL surfaces to CUDA, and `dovi_to_rgb.c` decodes directly into
  BT.2020 PQ RGB.
- **Viewport-adaptive VSR & display-aware TrueHDR/VFG**: `@vsr:vsr:scale=auto`
  queries actual VO viewport dimensions (`osd_get_vo_res`), `@vfg` queries
  `get_display_fps` on Frame 1 (`max-fps=0`, zero 60 Hz startup race), and
  `vfg-sync.lua` auto-enables `@truehdr` only on HDR targets while keeping SDR
  monitors free of double-tonemapping.

## License

Licensed under the GNU General Public License version 2 or later. See
[LICENSE.md](LICENSE.md) for the full text, exceptions, and third-party notices
(including mpv, libplacebo, FFmpeg, libdovi, Vulkan-Headers, wayland-protocols,
and the Windows CUDA 12.9.2 NVRTC redistributables).
