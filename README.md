# NVIDIA AI video chain for mpv (Linux & experimental Windows)

Four NVIDIA NGX filters compiled into mpv, plus **DLSS 5 NeuralRender** as an
in-chain filter, driven by a profile set that picks the right chain per source.

**Experimental:** the new Dolby Vision reconstruction path has not yet been
validated on an NVIDIA GPU with P5, P8.1 or P7 FEL/MEL samples. The Windows
build, packaging (`packaging/win/`) and Win32 runtime paths are exercised by the
MSYS2 CI job but have **not** been tested on a live Windows machine.

Built for an Arch / KDE Wayland desktop with an RTX 5070 and a 2560×1440 165 Hz
panel. The filter chain is OS-neutral; on Linux the NR helper runs under Wine
(NGX feature 18 is D3D12-only), while the experimental Windows bundle runs the
same helper natively.

```
nvdec  ->  hwup  ->  dlssnr   ->  [vsr]   ->  truehdr  ->  vfg   ->  gpu-next
           CUDA      DLSS 5 NR    4/3         SDR->HDR10   frame
           upload    (optional)   upscale     (passthrough generation
                                               on PQ/HLG)
```

The CRT beam simulator (`Ctrl+Alt+b`) sits at the far end of this: it is a
gpu-next `OUTPUT` user shader, so it runs after every AI filter, after scaling
and after tone mapping, and it needs one rendered frame per refresh (interpolation
or VFG) to step the beam. See `docs/CRT-BEAM.md`.

Order is load-bearing: **NR runs before frame generation**. A present-stage layer
cannot do that before interpolation, which is why NR is a
filter and not a Vulkan layer.

## What is in here

| Path | What |
| --- | --- |
| `vfx-filters.patch` | NVIDIA filters and experimental Dolby Vision reconstruction, based on mpv `6a981983` |
| `PKGBUILD`, `mpv.install`, `find-deps.py` | Arch package that builds mpv + static libplacebo + static FFmpeg + the filters |
| `packaging/` | Debian/Ubuntu builder (`deb/build-deb.sh`), Windows MSYS2 portable builder (`win/build-win.sh`, `win/mpv-ai.cmd`), and the Linux `mpv-ai` wrapper |
| `ai.conf` | Three resolution-based auto profiles + `[ai]` |
| `input.conf` | NeuralScreen-style keybindings for all DLSS 5 & VFX settings (60% keyboard layout) |
| `scripts/vfg-sync.lua` | Keeps VFG's output cap equal to the current display refresh |
| `scripts/nr-toggle.lua` | Controller for DLSS 5 NR lifecycle, passes, profiles, and OSD HUD |
| `scripts/beam-sim.lua` | CRT beam controller: subframes/gain from refresh + source fps, live tuning, OSD |
| `shaders/crt-beam-sim.glsl` | CRT beam simulator (Blur Busters rolling scan, per-pixel MPRT) |
| [mpv-ai-extension](https://github.com/HyperRamzey/mpv-ai-extension) | Chromium/Helium MV3 extension + native messaging host (separate repo) |
| `.github/workflows/` | `ci.yml` (fast gates) and `release.yml` (Arch + Debian packages + experimental Windows zip → GitHub release) |
| `docs/AI-CHAIN.md` | Operation manual: resolution/DoVi policy, trap list, rebuild |
| `docs/DLSS5-NR-PLAN.md` | Design of record for the NR filter: constraints, composite, every measured number |
| `docs/CRT-BEAM.md` | Beam simulator: the published algorithm, the one deviation, measured evidence, limits |
| `tools/verify_comments_only.py` | Proves a source edit changed only comments/strings (used for the English pass) |

## Requirements

- **Arch Linux** (`PKGBUILD`), **Ubuntu 24.04** (`packaging/deb/build-deb.sh`),
  or **Windows x86_64 (MSYS2 UCRT64/MINGW64, untested)** (`packaging/win/build-win.sh`);
  the patch itself is OS-neutral.
- **RTX 50-series (Blackwell)** for DLSS 5 NR — NGX feature 18. VSR / TrueHDR /
  VFG work on older NGX-capable cards; `dlssnr` does not.
- **NVIDIA driver** tested on 615.78.08. The Arch package hard-depends on `cuda`
  and `nvidia-utils`, and the .deb on `libnvrtc12`, because `libnvrtc.so.*` and
  `libcuda.so.1` are real `DT_NEEDED` entries — removing the CUDA runtime
  breaks `mpv`, not just the filters. The .deb build uses Ubuntu's CUDA 12.0
  headers; on Blackwell the NVRTC JIT needs CUDA 12.8+ at runtime.
- **`dlssnr-helper`** from [bmitch87/DLSS5VKLayer](https://github.com/bmitch87/DLSS5VKLayer)
  (0.3.1-2, Windows runtime under Proton). It is a shared-memory server; the
  Linux filter is the client. It is only needed when Neural Renderer is enabled
  (`passes>=1`); the shipped config runs NR off (`passes=0`), which is a true
  passthrough and never talks to the helper:

  ```
  ~/.local/bin/dlssnr-helper start | status | stop
  ```

  Without it, `dlssnr` fails open — it logs and stays inert, playback continues.
  From `pkgrel 5` on, that costs about one frame, not one timeout per frame: the
  filter short-circuits on the shared-memory helper state and latches to
  passthrough after three consecutive failures.

## Build and install

```sh
git clone https://github.com/HyperRamzey/mpv-nvidia-ai-chain
cd mpv-nvidia-ai-chain
makepkg -f --check
sudo pacman -U mpv-dovi-vfx-git-*.pkg.tar.zst
```

The patch applies to the pinned mpv commit with zero rejects:

```sh
git clone https://github.com/mpv-player/mpv && cd mpv
git checkout 6a981983120a7008d206bfd754837749ab8ea128
patch -Np1 --dry-run -i ../vfx-filters.patch
```

### Windows (MSYS2 UCRT64/MINGW64 — untested on live Windows)

```sh
packaging/win/build-win.sh
```

Notes for Windows runtime:
- Launch with `mpv-ai.cmd` (or pass `--vo=gpu-next --gpu-api=vulkan` with `--profile=ai`). `gpu-next` defaults to D3D11 on Windows, whereas mpv only provides CUDA zero-copy interop on Vulkan/OpenGL (`hwdec_cuda_vk.c`).
- Place NVIDIA Maxine VFX SDK 1.3 DLLs (`NVVideoEffects.dll`, `NVCVImage.dll`, `nvngx_vsr.dll`, `nvVFX*.dll`, `npp*64_12.dll`, `cudart64_12.dll`) in `vsr-player\` next to `mpv.exe`, `%ProgramFiles%\NVIDIA Corporation\NVIDIA Video Effects\`, `%LOCALAPPDATA%\vsr-player\`, or point `NV_VIDEO_EFFECTS_PATH` to the SDK folder.
- For `dlssnr` (`passes>=1`), place `dlssnr-helper.exe` / `dlssnr_helper.exe` next to `mpv.exe`, in `%LOCALAPPDATA%\dlssnr\`, or set `DLSSNR_HELPER`; shared memory defaults to `%LOCALAPPDATA%\dlssnr\shm.bin`.

`check()` fails the build if the filters are not registered, if libav*/libplacebo
leak in as shared libraries, if libmpv exports static-library symbols, or if the
Dolby Vision enhancement-layer option disappears.

### Prebuilt packages (GitHub Actions)

Pushing a `v*` tag runs `.github/workflows/release.yml`: it verifies that
`vfx-filters.patch` still hashes to what `PKGBUILD` pins and still applies to the
pinned mpv commit, then builds both packages from the same pins:

- **Arch** — a cold `makepkg --check` in an `archlinux:base-devel` container.
- **Debian/Ubuntu 24.04** — a native build through
  `packaging/deb/build-deb.sh`, which sources the PKGBUILD's
  `prepare()`/`build()`/`check()` and builds the missing libdovi 3.4.0 with
  cargo-c.

The release carries both packages plus the patch, `PKGBUILD`, `ai.conf`, the
scripts, the shader and a `SHA256SUMS` covering all of it. No GPU is needed at
build time — the CUDA driver stub is only linked against.

```sh
git tag v0.42.0-r6 && git push origin v0.42.0-r6
gh run watch
```

`ci.yml` runs the cheap gates (patch hash, patch dry-run, `py_compile`, Lua
tests, shader headers, `ai.conf` syntax, packaging script syntax and
shellcheck) on every push, so a release is never the first time a broken patch
is noticed.

## Use

```sh
mpv-ai movie.mkv        # the whole chain, profile picked from the source
mpv-nr movie.mkv        # VSR at 1:1 only
mpv movie.mkv           # untouched player, Dolby Vision as before
```

On Arch, install the configs and helper scripts per user:

```sh
install -Dm644 ai.conf                   ~/.config/mpv/ai.conf
install -Dm644 input.conf                ~/.config/mpv/input.conf
install -Dm644 scripts/vfg-sync.lua      ~/.config/mpv/scripts/vfg-sync.lua
install -Dm644 scripts/nr-toggle.lua     ~/.config/mpv/scripts/nr-toggle.lua
install -Dm644 scripts/beam-sim.lua      ~/.config/mpv/scripts/beam-sim.lua
install -Dm644 shaders/crt-beam-sim.glsl ~/.config/mpv/shaders/crt-beam-sim.glsl
```

On Debian/Ubuntu the `.deb` is turnkey — it installs the player, the same files
under `/etc/mpv`, and the `mpv-ai` wrapper, so no per-user copying is needed:

```sh
sudo apt install ./mpv-dovi-vfx_*_amd64.deb
mpv-ai movie.mkv
```

mpv loads scripts from both the system and the user config directory, so remove
any per-user copies of `vfg-sync.lua`, `nr-toggle.lua` and `beam-sim.lua` before
using the package, or the scripts will run twice.

### 60% Keyboard Controls (No Numpad Required)

All shortcuts use standard alphanumeric keys with `Ctrl+Alt+...` or `Ctrl+Alt+Shift+...`, accommodating 60% keyboards without dedicated numpads or navigation clusters:

| Shortcut | Action | Description |
| --- | --- | --- |
| `Ctrl+Alt+n` | `dlssnr-toggle` | Toggle DLSS 5 Neural Render on / off |
| `Ctrl+Alt+1` | `dlssnr-on` | Enable DLSS 5 NR with 1 pass |
| `Ctrl+Alt+2` | `dlssnr-on-2pass` | Enable DLSS 5 NR with 2 passes (high quality) |
| `Ctrl+Alt+c` | `dlssnr-passes-cycle` | Cycle passes (OFF → 1 → 2 → OFF) |
| `Ctrl+Alt+0` | `dlssnr-off` | Turn off DLSS 5 NR |
| `Ctrl+Alt+Shift+n` | `dlssnr-force-off` | Turn off DLSS 5 NR & stop helper process |
| `Ctrl+Alt+p` | `dlssnr-profile-cycle` | Cycle profiles (`faithful` → `natural` → `cinematic` → `extreme`) |
| `Ctrl+Alt+]` / `[` | `dlssnr-scale-up/down` | Adjust work scale / boost (25% → 50% → 65% → 75% → 100%) |
| `Ctrl+Alt+i` / `Shift+i` | `dlssnr-intensity` | Denoising intensity (±0.05) |
| `Ctrl+Alt+t` / `Shift+t` | `dlssnr-localtone` | Local tone / shadow contrast (±0.10) |
| `Ctrl+Alt+e` / `Shift+e` | `dlssnr-localstructure` | Local structure / detail retention (±0.10) |
| `Ctrl+Alt+s` / `Shift+s` | `dlssnr-sharpness` | Neural sharpness (±0.10) |
| `Ctrl+Alt+k` | `dlssnr-skin-cycle` | Cycle skin protection level (-1.0 off, 0.0 .. 2.0) |
| `Ctrl+Alt+m` | `dlssnr-automask-toggle` | Toggle UI & text protection auto-mask |
| `Ctrl+Alt+f` | `vfg-toggle` | Toggle Frame Generation (VFG auto / off) |
| `Ctrl+Alt+d` | `dlssnr-status` | Display DLSS 5 live OSD status dashboard |
| `Ctrl+Alt+b` | `beam-toggle` | Toggle the CRT beam simulator (rolling scan, per-pixel MPRT) |
| `Ctrl+Alt+Shift+b` | `beam-subframes-cycle` | Cycle beam subframes 2 → 3 → 4 → 5 → 6 → 8 → 10 → 12 |
| `Ctrl+Alt+g` / `Shift+g` | `beam-gain` | Brightness-vs-clarity ±0.025 (0.7 at 240 Hz, 0.5 at 120 Hz) |
| `Ctrl+Alt+y` | `beam-direction-cycle` | Raster: global (BFI) → down → up → right → left |
| `Ctrl+Alt+v` | `beam-status` | Beam status: subframes, gain, MPRT, sweep rate |

DLSS 5 Neural Render is **off by default** (`dlssnr:passes=0`, a true passthrough —
the filter returns before any CUDA work, so it costs nothing). Enable it by
changing `passes=0` to `passes=2` in the three `vf=` lines, or for one run:

```sh
vf-command dlssnr passes 2
```

Frame generation follows the panel: `scripts/vfg-sync.lua` watches
`display-fps` and issues `vf-command vfg max-fps <refresh>`, and `fps=auto`
picks the largest integer multiplier (2..auto-max, default 4) that fits under
it. On the 165 Hz mode that is 96 fps for 24 fps sources, 120 for 60 fps,
144 for 48 fps; on a 240 Hz panel it asks for 192 at 48 fps (x4), which measured
150–153 delivered and 63 drops in 12 s. `auto-cap` holds auto below the refresh
when the chain cannot sustain it: `vf-command vfg auto-cap 144` gave 0 drops on
the same file. Measured with NR off, 10 s each, drop = `frame-drop-count`:
1080p60+VSR → 120 fps / 1 drop, 2160p60 → 120 fps / 0 drops, 1080p48 → 144
fps / 4 drops, 2160p24 → 96 fps / 0 drops; real 4K DV, mpv-ai, 12 s:
2160p48 k=3 → 144 fps / 0 drops, 2160p60 k=2 → 120 fps / 0 drops. A
rate-driven passthrough keeps the engine loaded; only `fps=off` frees it, so a
panel-mode change resumes without
a re-Load. Fractional refresh rates are retained. If mpv cannot report the
current display's rate, the cap falls back to 60 fps rather than guessing the
monitor.

Live tuning addresses a filter by its chain label, written without the `@` that
marks it in `vf=` (`@dlssnr:dlssnr:…` is addressed as `dlssnr`):

```sh
vf-command dlssnr passes 1
vf-command vfg fps 3
vf-command vfg max-fps 120
vf-command vfg out-fps 82.5   # float timestep: exact rate (0 = back to integer k)
```

Three different limits, and raising the wrong one looks like "it is still x4":

| command | what it limits | default |
| --- | --- | --- |
| `vf-command vfg auto-max N` | the multiplier K that `fps=auto` may pick (2..8) | 4 |
| `vf-command vfg max-fps R` | the output *rate* (normally the display refresh) | 0 (script sets refresh) |
| `vf-command vfg auto-cap R` | an optional lower output ceiling for auto (0 / `max-fps` = follow max-fps) | 0 |

`max-fps 240` on a 240 Hz panel does **not** raise K by itself: `auto-max`
stops it at 4. Raise `auto-max` for more generated frames (24 fps on 240 Hz:
x8 = 191.8 with `auto-max 8`), and remember what that measured — 192 fps
delivered 150–153 with 63 drops in 12 s; `vf-command vfg auto-cap 144` gives
144 fps and 0 drops on 48 fps content. Explicit `fps=` ignores `auto-cap`
entirely; `max-fps` still gates it.

### Console Commands (`~` interactive console)

Settings can be changed live from mpv's interactive console (both while playing and while paused; paused frames update immediately):

```sh
# Via script-message (recommended, auto-refreshes paused frames):
script-message dlssnr toggle
script-message dlssnr profile cinematic   # faithful, natural, cinematic, extreme
script-message dlssnr preset natural      # synonym for profile
script-message dlssnr scale 0.75          # 0.25 .. 1.00
script-message dlssnr passes 2            # 0 (off), 1, 2
script-message dlssnr intensity 0.85
script-message dlssnr status

# Direct vf-command (addressed to @dlssnr in chain):
vf-command dlssnr profile cinematic
vf-command dlssnr preset natural
vf-command dlssnr scale 0.75
vf-command dlssnr passes 1
vf-command dlssnr on
vf-command dlssnr off
vf-command dlssnr status
```

`mpv-ai` is one line:

```sh
exec mpv --include="$HOME/.config/mpv/ai.conf" --profile=ai "$@"
```

## Browser extension (Chromium / Helium)

The extension and its native messaging host live in
**[HyperRamzey/mpv-ai-extension](https://github.com/HyperRamzey/mpv-ai-extension)**.
Click the toolbar icon, press <kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>M</kbd>, or
right-click a page / link / video and pick **Send to mpv**; the host starts
`mpv-ai` (or `mpv-nr`, or plain `mpv`) detached and this repository's profile set
and filters do the rest — YouTube URLs go through yt-dlp, which mpv's own
`ytdl_hook` already drives.

It works against exactly what this package installs, so the two contracts worth
remembering across the repo boundary are: the host may only start `mpv-ai`,
`mpv-nr` or `mpv` from `PATH` (that is what `mpv-ai` / `mpv-nr` here provide),
and it needs a GPU video output — `--vo=null` with the chain segfaults because
the filters take the VO's CUDA context.

## Policy the profile set encodes

**Resolution** (panel 2560×1440):

| source height | chain |
| --- | --- |
| ≤ 1080 | VSR at 4/3 (1080p → 1440p, 720p → 960p) |
| 1080–1440 | passthrough, no VSR |
| > 1440 | no VSR; the VO downscales to the panel |

When enabled, `dlssnr:size=panel` shrinks the Neural Render target to at most
the display size; its model sees `work_scale × target`. With Neural Render
disabled, the VO handles downscaling.

**Dolby Vision:**

| input | NR | note |
| --- | --- | --- |
| P5, P7 (FEL/MEL), P8.1 | optional | experimental DoVi reconstruction to PQ RGB before AI processing |
| 2160p DV | optional | no VSR; Neural Render and frame generation follow their settings |

The reconstructed output is HDR PQ RGB, not Dolby Vision passthrough. EL
composition and scene metadata need validation on real hardware and samples.

**Frame generation:** `vfg:fps=auto`; `vfg-sync.lua` supplies the current
display refresh as the cap, and `auto-cap` (default 0 = follow max-fps) can
hold auto below it (144 was the largest rate measured clean at 4K DoVi). VFG
only does integer
multipliers, and the right K is a function of source fps *and* panel refresh, so
the filter picks the largest K in 2..auto-max that fits under both and passes
through only when none does. Processing performance can be lower than display
refresh.

## Measured on the reference machine

| test | result |
| --- | --- |
| throughput, 2160p48 → 1440p (`--untimed`) | `hwup` 65.5 fps · `dlssnr:passes=2` 40.7 fps · cinematic ws0.5 43.0 fps · ws1.0 22.2 fps |
| NR cost at 1440p work size | 14.7 ms (1 pass) / 25.4 ms (2 passes) |
| playback, 2160p48 DV P7 | 96 fps out, drop 84–120 over 18 s |
| playback, 2160p24 DV | 96 fps out, drop 3 over 20 s |
| playback, 1080p48 SDR (VSR + NR) | ~95 fps out, drop 310–340 over 18 s (worst case) |
| preset strength, mean \|Δ\| vs `passes=0` | faithful 2.51 · cinematic ws1.0 4.63 · cinematic ws0.5 5.46 codes |

NR is delta-composited: the model returns an 8-bit SDR proxy of the frame, and
only its **difference** is upscaled and added back to the pristine native frame.
The anchor is never replaced, so text and edges keep full resolution.

## Known issues

1. **Dolby Vision exit assertion** was previously reported with `hwup,vfg`.
   The frame destructor now releases the enhancement layer, but the assertion
   has not been retested on the affected GPU.
2. **Dolby Vision reconstruction is experimental.** FEL composition, profile 5
   and dynamic metadata need verification against real sample playback. Use the
   native mpv/libplacebo path when a verified Dolby Vision picture is required.
3. **Dolby Vision brightness pumping on fades/dark starts (`hdr-compute-peak=yes`).**
   If `[HDR]` sets `hdr-compute-peak=yes` unconditionally, `auto_profiles` can
   re-evaluate `[HDR]` after `[HDR-dynamic-metadata-guard]` and re-enable peak
   detection on Dolby Vision/HDR10+ (including from a merged `/etc/mpv/mpv.conf`).
   Make `[HDR]` and `[HDR-dynamic-metadata-guard]` mutually exclusive on
   Dolby Vision / `scene-max-*` metadata so `hdr-compute-peak=no` sticks.
4. **1080p48 with VSR is the stress case** (~310–340 dropped frames / 18 s).
   `dlssnr:passes=1` there restores 144 fps.
5. **The NR answer buffer is allocated per frame** (14.7 MB `cuMemAlloc`, freed
   on the VO thread). Within budget, but a persistent buffer is the obvious next
   optimisation.

## Correctness fixes in this revision

The patch pinned in `PKGBUILD` (sha256 there) closes eleven defects found by
reading the whole chain, not just the new filter. The first four:

| defect | fix | measured |
| --- | --- | --- |
| DV base layers decoded with BT.601 — `matrix_from_repr()` had no DoVi case, so Kr was 0.299 instead of 0.2624 (red shift) | explicit `PL_COLOR_SYSTEM_DOLBYVISION` → BT.2020 | full chain at `passes=0` vs native `mpv`, 2160p P7: mean 0.017 codes, p99 1, max 7 |
| `vsr` / `vfg` emitted RGB frames that `el_pair` re-tagged as DoVi, applying a reshape to RGB | set `no_dovi` + `no_enhancement_layer`; `hwup` keeps the `dovi` reference across SW→HW | full chain mean Δ 3.55 codes, matching the measured cinematic preset (4.63) with no channel bias |
| a stopped helper cost one 4 s timeout per frame forever | fail-fast on `SHM_HELPER_STATE`, latch to passthrough after 3 failures | 4 s clip: 10 s wall instead of ~6 min |
| helper launch blocked file open (`system()`) | `posix_spawn` without `waitpid` | first frame no longer stalls |

The second pass added:

| defect | fix | measured |
| --- | --- | --- |
| all five filters dropped `params.rotate`, `vflip`, `stereo3d`, `fields`, `pkt_duration` | copied onto every rebuilt frame (VFG keeps its synthetic duration) | 90° display matrix through `ai-vsr`: **2560×1440 before, 1440×2560 after**, native `mpv` 1080×1920 |
| NR's "3 failed frames in a row" latch was never reset by a success — three failures anywhere disabled it | reset `fail_count` after a good frame | dead-helper test unchanged: 4 s clip → 9.5 s wall |
| engine teardown synced stream 0, the exact call its own comment bans (Xid 109 deadlock) | removed; only the engine stream is synced | quit during playback and at EOF still clean |
| `truehdr` kept its permanent-passthrough latch across a seek | `f_reset` clears it | code path |
| `dlssnr`'s YUV kernel cache ignored the input depth (P010 vs P016) | added to the cache key | — |
| `hwup` wrote `h/2` chroma rows, leaving one uninitialised for odd heights | `ceil(h/2)` | — |

## License

The project is licensed under the GNU General Public License version 2 or
later. The full text, the exceptions and the license of every component
fetched at build time are in [LICENSE.md](LICENSE.md).

`vfx-filters.patch` modifies mpv, and every mpv file it touches keeps its own
license; mpv's `Copyright`, `LICENSE.GPL` and `LICENSE.LGPL` are installed
under `/usr/share/licenses/mpv-dovi-vfx-git/`. NVIDIA's SDK and driver are not
redistributed: the filters declare the C-compatible types they need and load
the installed driver libraries at runtime. `PKGBUILD` and the docs are
provided as-is, no warranty. Dolby Vision handling relies on libplacebo with
libdovi; NGX itself is NVIDIA's, shipped with the driver.
