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
         upload   (size=cap)    viewport-fit   (auto HDR sync) max-fps=0       HDR/DoVi    per-pixel MPRT
```

Order is load-bearing: **NR runs before VSR, TrueHDR, and frame generation** so
upscaling, HDR expansion, and optical-flow interpolation operate on clean
frames. With `dlssnr:size=cap` (`passes=0`), `<= panel` sources (such as 1080p)
pass through natively straight into `@vsr:vsr:scale=auto` for AI upscaling, 4K
stays native on 4K panels, and 4K on a 1440p panel downscales linearly to 1440p
*before* `@vfg` — sustaining 240 fps instead of hitting a ~150 fps 4K VFG wall.

## What is in here

| Path | What |
| --- | --- |
| `vfx-filters.patch` | 5 CUDA/VFX filters + Dolby Vision P5/P7 FEL/P8 CUDA decoder + native RMB `AI Video (VF&X)` menu (`etc/menu.conf` & `select.lua`) + Wayland 1.22 compat, pinned to mpv `ec8b33a694` |
| `PKGBUILD`, `mpv.install`, `find-deps.py` | Arch package: mpv + static libplacebo + pruned static FFmpeg + batched `find-deps.py` + turnkey `/usr/share/mpv-dovi-vfx/` & `/usr/bin/mpv-ai` |
| `packaging/` | Debian/Ubuntu builder (`deb/build-deb.sh`), Windows MSYS2 builder (`win/build-win.sh`, `win/mpv-ai.cmd`), Linux `mpv-ai` launcher |
| `ai.conf` | Unified viewport-adaptive `[ai]` chain (`vo=gpu-next`, `gpu-api=vulkan`, `hwdec=nvdec`, `hwdec-extra-frames=9`, `swapchain-depth=3`, `dither-depth=10`, `dlssnr:size=cap`) |
| `input.conf` | Conflict-free 60%-keyboard bindings for RMB menu, DLSS 5 NR, VSR, TrueHDR, VFG, and CRT Beam Sim |
| `scripts/vfg-sync.lua` | Display-refresh sync for VFG `max-fps` / `auto-max` and display-aware SDR/HDR auto-sync for TrueHDR |
| `scripts/nr-toggle.lua` | Controller for DLSS 5 NR, VSR, TrueHDR, VFG, reactive `user-data/ai/nr` menu state, and ASS OSD HUD |
| `scripts/beam-sim.lua` | CRT beam controller: SDR/PQ/HLG/scRGB + limited-range detection, VFG float-timestep pacing, lifecycle-scoped observers, reactive `user-data/ai/beam` menu state, ASS HUD |
| `shaders/crt-beam-sim.glsl` | Blur Busters rolling-scan CRT beam simulator (`//!WHEN` pass skip, Vulkan specialization & push constants, early-outs, cancellation-free PQ, 207-day zero-drift phase) |
| [mpv-ai-extension](https://github.com/HyperRamzey/mpv-ai-extension) | Chromium/Helium MV3 extension + native messaging host (separate repo) |
| `.github/workflows/` | `ci.yml` (reusable validation gate) and `release.yml` (Arch + Debian + Windows release builds with `ccache` + `mold`/`lld`) |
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
- **High-refresh Wayland + KDE Plasma 6.8+**: use **NVIDIA driver `>= 620.85.02`**
  for bug-free `wp-fifo-v1` + KWin 6.8 `wp_commit_timer_v1` pacing across
  pause/unpause gaps. `ai.conf` sets `swapchain-depth=3` (doubles 1:1
  240 fps@240 Hz VO lead from 4.16 ms to 8.33 ms), `dither=fruit`,
  `dither-depth=10` (required under Wayland `wp-color-management-v1`), and
  `hwdec-extra-frames=9`. Users on older drivers (`< 620.85.02`) can set
  `vulkan-swap-mode=mailbox` (for VFG without Beam Sim) or export
  `KWIN_WAYLAND_SUPPORT_COMMIT_TIMING_V1=0` until upgrading.
- **NVIDIA Maxine VFX SDK 1.3** runtime placed in `$HOME/.local/lib/vsr-player`
  (or `$NV_VIDEO_EFFECTS_PATH` on Linux/Windows). Loaded via `dlopen()` /
  `LoadLibraryExW()`; when absent, `mpv` plays normally and VFX filters fail open.
- **RTX 50-series (Blackwell) + `dlssnr-helper`** from
  [bmitch87/DLSS5VKLayer](https://github.com/bmitch87/DLSS5VKLayer) only when
  enabling `dlssnr` (`passes >= 1`). Shipped `ai.conf` keeps `passes=0` with
  `size=cap` (true passthrough on `<= panel` video, linear panel-cap downscale
  only for `> panel` sources such as 4K on 1440p).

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
while linking `libplacebo` and pruned playback-safe `FFmpeg` statically inside
`mpv` (built with `-Db_ndebug=true`, `-O3 -fno-semantic-interposition`, section
GC, and auto-detected `mold` linker; set `USE_CLANG_LTO=1` to opt into unified
Clang ThinLTO across `libplacebo`, `FFmpeg`, and `mpv`).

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

## RMB GUI Cascading Dropdown Menu (`AI Video (VF&X) ▸`)

Right-click anywhere on the video (`MBTN_RIGHT`), or press `g-x` (60%-safe
leader chord, zero OS modifiers), `MENU`, or `Shift+F10` to open mpv's built-in
context menu with the integrated **`AI Video (VF&X) ▸`** submenu (baked directly
into `mpv`'s `etc/menu.conf` with right-aligned hotkey hints via `select.lua`):

- **Cross-platform native rendering**: ASS OSD cascading dropdown at cursor on
  Linux (Wayland/X11) and native Win32 `HMENU` popup on Windows 11.
- **Full live control with checkmarks**: nested submenus for **DLSS 5 Neural
  Render** (passes, profile, work scale, AutoMask, skin protection, fine-tuning),
  **Video Super Resolution (VSR)** (scale, mode, quality, strength), **TrueHDR**
  (toggle, peak luminance), **Frame Generation (VFG)** (toggle, scene-cut,
  multiplier, auto-max, auto-cap), **CRT Beam Simulator** (toggle, reset,
  subframes, scan direction, HDR headroom, modulation strength, phosphor/gain/phase),
  and **HUD & Status**.
- **Clean degradation**: automatically hidden under `mpv --no-config` (when
  controller scripts are not loaded); in plain `mpv` without `ai.conf`, CUDA
  filter submenus gray out cleanly while **`CRT Beam Simulator ▸`** and
  **`HUD & Status ▸`** remain 100% functional.

## Conflict-Free 60% Keyboard Controls

Zero overlap with stock `mpv 0.42`, KDE Plasma 6, GNOME/Ubuntu 24.04+, Windows
11, and NVIDIA App Overlay (`input.conf`, also registered as weak OOB default
bindings in `scripts/nr-toggle.lua` and `scripts/beam-sim.lua`):

| Shortcut | Binding | Description |
| --- | --- | --- |
| `MBTN_RIGHT` | `select/context-menu` | Open RMB GUI context menu (`AI Video (VF&X)`) |
| `MENU` | `select/context-menu` | Keyboard Menu key -> context menu |
| `Shift+F10` | `select/context-menu` | Universal accessibility context menu |
| `g-x` | `select/context-menu` | 60%-safe leader chord (no Fn or OS modifiers) |
| `Ctrl+Alt+n` | `nr_toggle/dlssnr-toggle` | Toggle DLSS 5 Neural Render on / off |
| `Ctrl+Alt+1` | `nr_toggle/dlssnr-on` | Enable DLSS 5 NR with 1 pass (fast) |
| `Ctrl+Alt+2` | `nr_toggle/dlssnr-on-2pass` | Enable DLSS 5 NR with 2 passes (`sdr16Multipass`) |
| `Ctrl+Alt+c` | `nr_toggle/dlssnr-passes-cycle` | Cycle passes (`OFF -> 1 -> 2 -> OFF`) |
| `Ctrl+Alt+0` | `nr_toggle/dlssnr-off` | Turn off DLSS 5 NR (passthrough) |
| `Ctrl+Alt+Shift+n` | `nr_toggle/dlssnr-force-off` | Force off DLSS 5 NR & stop helper process |
| `Ctrl+Alt+p` | `nr_toggle/dlssnr-profile-cycle` | Cycle profile (`faithful -> natural -> cinematic -> extreme`) |
| `Ctrl+Alt+]` | `nr_toggle/dlssnr-scale-up` | Work scale up (`25% -> 50% -> 65% -> 75% -> 100%`) |
| `Ctrl+Alt+[` | `nr_toggle/dlssnr-scale-down` | Work scale down |
| `Ctrl+Alt+=` | `nr_toggle/dlssnr-scale-up` | Work scale up alias |
| `Ctrl+Alt+-` | `nr_toggle/dlssnr-scale-down` | Work scale down alias |
| `Ctrl+Alt+i` | `nr_toggle/dlssnr-intensity-up` | NR intensity +0.05 (`0.00..1.00`) |
| `Ctrl+Alt+Shift+i` | `nr_toggle/dlssnr-intensity-down` | NR intensity -0.05 |
| `Ctrl+Alt+o` | `nr_toggle/dlssnr-localtone-up` | NR local tone (shadows) +0.10 (`0.00..2.00`) |
| `Ctrl+Alt+Shift+o` | `nr_toggle/dlssnr-localtone-down` | NR local tone -0.10 |
| `Ctrl+Alt+e` | `nr_toggle/dlssnr-localstructure-up` | NR local structure (detail) +0.10 (`0.00..2.00`) |
| `Ctrl+Alt+Shift+e` | `nr_toggle/dlssnr-localstructure-down` | NR local structure -0.10 |
| `Ctrl+Alt+x` | `nr_toggle/dlssnr-sharpness-up` | NR neural sharpness +0.10 (`0.00..1.00`) |
| `Ctrl+Alt+Shift+x` | `nr_toggle/dlssnr-sharpness-down` | NR neural sharpness -0.10 |
| `Ctrl+Alt+k` | `nr_toggle/dlssnr-skin-cycle` | Cycle skin protection (`Auto -> 0.0 -> 0.5 -> 1.0 -> 1.5 -> 2.0`) |
| `Ctrl+Alt+Shift+k` | `nr_toggle/dlssnr-automask-toggle` | Toggle AutoMask (UI/text protection) |
| `Ctrl+Alt+u` | `nr_toggle/vsr-scale-cycle` | Cycle VSR scale (`auto -> 4/3 -> 1.5 -> 2 -> off`) |
| `Ctrl+Alt+q` | `nr_toggle/vsr-mode-cycle` | Cycle VSR mode (`standard -> high-bitrate -> streaming -> denoise -> deblur`) |
| `Ctrl+Alt+.` | `nr_toggle/vsr-strength-up` | VSR strength +0.10 (`0.00..1.00`) |
| `Ctrl+Alt+,` | `nr_toggle/vsr-strength-down` | VSR strength -0.10 |
| `Ctrl+Alt+Shift+h` | `nr_toggle/truehdr-toggle` | Toggle TrueHDR SDR -> HDR10 up-conversion |
| `Ctrl+Alt+Shift+p` | `nr_toggle/truehdr-lum-cycle` | Cycle TrueHDR peak luminance (`400..2000` nits) |
| `Ctrl+Alt+f` | `nr_toggle/vfg-toggle` | Toggle Frame Generation (VFG `auto` / `off`) |
| `Ctrl+Alt+Shift+f` | `nr_toggle/vfg-fps-cycle` | Cycle VFG multiplier (`auto -> 2x -> 3x -> 4x -> 6x -> 8x`) |
| `Ctrl+Alt+Shift+q` | `nr_toggle/vfg-scenecut-toggle` | Toggle VFG scene-cut fallback (`yes` / `no`) |
| `Ctrl+Alt+b` | `beam_sim/beam-toggle` | Toggle CRT Beam Simulator (rolling scan) |
| `Ctrl+Alt+Shift+b` | `beam_sim/beam-subframes-cycle` | Cycle beam subframes (`2 -> 3 -> 4 -> 5 -> 6 -> 8 -> 10 -> 12`) |
| `Ctrl+Alt+r` | `beam_sim/beam-reset-auto` | Reset subframes, gain, and strength back to auto |
| `Ctrl+Alt+4` | `beam_sim/beam-subframes-auto` | Toggle subframes auto (72 Hz target sweep) / manual |
| `Ctrl+Alt+3` | `beam_sim/beam-gain-auto` | Toggle peak flash cap auto (`1.0`) / manual |
| `Ctrl+Alt+w` | `beam_sim/beam-headroom-up` | HDR PQ beam headroom +0.25x (`1.00..8.00x`) |
| `Ctrl+Alt+Shift+w` | `beam_sim/beam-headroom-down` | HDR PQ beam headroom -0.25x |
| `Ctrl+Alt+g` | `beam_sim/beam-gain-up` | Peak flash cap +0.025 (`0.01..1.00`, `1.0` keeps full brightness) |
| `Ctrl+Alt+Shift+g` | `beam_sim/beam-gain-down` | Peak flash cap -0.025 |
| `Ctrl+Alt+z` | `beam_sim/beam-strength-up` | Beam modulation depth +0.05 (`0.00..1.00`) |
| `Ctrl+Alt+Shift+z` | `beam_sim/beam-strength-down` | Beam modulation depth -0.05 |
| `Ctrl+Alt+y` | `beam_sim/beam-direction-cycle` | Scan direction (`top2bottom -> bottom2top -> global -> left2right -> right2left`) |
| `Ctrl+Alt+Shift+c` | `beam_sim/beam-chroma-toggle` | Toggle chroma balance (single RGB window vs per-channel) |
| `Ctrl+Alt+Shift+v` | `beam_sim/beam-anti-retention-toggle` | Toggle LCD anti-retention phase slew (off = OLED default) |
| `Ctrl+Alt+j` | `beam_sim/beam-raster-up` | Raster seam phase shift +0.05 sweep (`-1.00..+1.00`) |
| `Ctrl+Alt+Shift+j` | `beam_sim/beam-raster-down` | Raster seam phase shift -0.05 sweep |
| `Ctrl+Alt+h` | `nr_toggle/dlssnr-status` | Show unified AI Chain & DLSS 5 ASS OSD HUD |
| `Ctrl+Alt+v` | `beam_sim/beam-status` | Show CRT Beam Simulator MPRT / sweep / pacing status |

### Console Commands (`~` interactive console)

```sh
# Via script-message (auto-refreshes paused frames):
script-message dlssnr toggle
script-message dlssnr profile cinematic   # faithful, natural, cinematic, extreme
script-message dlssnr preset 0            # NGX render preset (-1..15)
script-message dlssnr scale 0.75          # 0.25 .. 1.00
script-message dlssnr passes 2            # 0 (off), 1..4
script-message dlssnr intensity 0.85
script-message vsr mode high-bitrate      # standard, high-bitrate, streaming, denoise, deblur
script-message truehdr luminance 800      # 400..2000 nits
script-message vfg fps auto               # off, auto, 2..8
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

- **Zero-sync shared CUDA stream & zero-copy VFX aliasing**: all five filters
  share one blocking `CU_STREAM_DEFAULT` on `mp_cuda_ctx_ref` (hardware-ordered
  with `hwdec_cuda`'s legacy stream 0 without per-stage `cuStreamSynchronize`
  stalls), reuse pooled `AVBufferPool` outputs via `NvCVImage_Init` direct
  output/input aliasing + VFG `AVBufferRef` ping-pong, and run `NvVFX_Run(..., 1)`
  asynchronously with metadata-only VFG pair shells.
- **Pre-VFG `dlssnr:size=cap` & fast CUDA kernels**: `size=cap` keeps `<= panel`
  video native into `@vsr:scale=auto` and 4K native on 4K panels while linearly
  downscaling 4K -> 1440p before `@vfg` on 1440p panels; `dovi_to_rgb` skips
  redundant BT.2020 PQ `powf` pairs (`is_pq_identity`) and uses `exp2f/log2f` +
  vectorized `32x8` blocks; `dlssnr` uses `half4`/1:1 pointer aliasing, folded
  Mitchell reciprocals, a 256-entry sRGB LUT, pinned `cuMemHostRegister` SHM,
  and adaptive low-latency IPC wakeup.
- **4K@240 Hz SOTA CRT Beam Simulator**: `crt-beam-sim.glsl` uses `//!WHEN`
  zero-bandwidth pass skipping when muted, `//!TYPE ENUM CONSTANT int` Vulkan
  specialization constants, push constants for dynamic `subframes`/`strength`,
  pure-black/off-beam/unmodulated early-outs, cancellation-free `zimg` PQ OETF,
  and 207-day zero-drift `uint32` + 12-bit Veltkamp phase; `beam-sim.lua` keeps
  0 observers and 0 timers active while OFF.
- **Native RMB `AI Video (VF&X) ▸` menu & unified NVRTC CUBIN cache**:
  `etc/menu.conf` + `select.lua` expose full live control on Linux OSD and
  Windows `HMENU`, while NVRTC compiles native `sm_XX` CUBINs cached in
  `$XDG_CACHE_HOME/mpv-vfx` with 1-LSB IGN dithering across `dovi_to_rgb`,
  `yuv_to_rgba`, and `dlssnr_proc`.
- **Fast, lean builds**: playback-safe static `FFmpeg` prune (keeping 100% of
  decoders/demuxers/parsers/protocols/BSFs, HDMI Atmos `spdif`, screenshots,
  `ac3`, `atempo`/`aresample`/`afir`, `bwdif`/`yadif`/`scale_cuda`),
  `-Db_ndebug=true`, `-O3 -fno-semantic-interposition`, `--gc-sections`,
  `mold`/`lld` auto-detection, batched `find-deps.py`, and CI `ccache`.

## License

Licensed under the GNU General Public License version 2 or later. See
[LICENSE.md](LICENSE.md) for the full text, exceptions, and third-party notices
(including mpv, libplacebo, FFmpeg, libdovi, Vulkan-Headers, wayland-protocols,
and the Windows CUDA 12.9.2 NVRTC redistributables).
