# CRT beam simulator (rolling scan) for the AI chain

Implements Blur Busters' CRT Beam Simulation on top of the finished chain: after
`hwup → dlssnr → vsr → truehdr → vfg`, after scaling and tone mapping, before
dithering. Opt-in, one keybind, no rebuild.

| Piece | What |
| --- | --- |
| `shaders/crt-beam-sim.glsl` | the algorithm: per-pixel photon budget + rolling raster |
| `scripts/beam-sim.lua` | subframes/headroom choice, interpolation setup, live tuning, OSD |
| `input.conf` | `Ctrl+Alt+b` toggle + tuning binds |

Reference: <https://github.com/blurbusters/crt-beam-simulator> (`crt-simulator.glsl`,
MIT, Mark Rejhon / Timothy Lottes), <https://www.testufo.com/crt>,
<https://www.libretro.com/index.php/retroarch-first-program-to-support-blurbusters-crt-beam-racing-simulator-shader/>.
Independent implementation of the published algorithm, not a copy of the source.

## What the algorithm actually does

A sample-and-hold panel lights every pixel for the whole refresh period; that
persistence is the motion blur. A CRT lights each pixel for an instant as the
beam passes. The published algorithm does the same in software, but with a
twist that a plain black bar cannot do:

```text
light per sweep  = intensity * emission_time == linear_brightness * subframes
emission_time    = linear_brightness * subframes / intensity      (MPRT)
window           = one refresh of raster travel, at the beam position
output(per refresh) = intensity * overlap(emission interval, window)
```

Every pixel and colour channel gets its own emission interval, anchored where the
beam reaches it. Persistence (MPRT) is proportional to brightness, and the sweep
integral equals the source exactly, so **enabling the beam does not change the
picture's brightness** — that is the whole point of the intensity/duration split.

| pixel (linear) | emission (`beam_headroom=1`) | motion blur |
| --- | --- | --- |
| 1.00 (peak white) | the whole sweep | none — physics: a peak pixel cannot be brief |
| 0.32 (203 nits at a 630-nit peak) | 0.64 of a refresh | −36% |
| 0.16 (SDR white through TrueHDR) | 0.32 of a refresh | −68% |
| 0.05 | 0.10 of a refresh | −90% |

That is the "variable per-pixel MPRT" claim: bright highlights keep a longer
persistence, mid-tones and shadows get a very short one.

### The reference's GAIN_VS_BLUR is a brightness trade, and HDR cannot take it

The published shader defines `GAIN_VS_BLUR` as brightness: "0.5 is half
brightness spread over fewer frames", and the article therefore recommends
running the display in SDR. That is not usable in this chain — every pixel has to
keep the nits its metadata asks for, or PQ, the TrueHDR peak and the tone mapping
above it stop meaning anything. Its own HOWTO
(<https://github.com/blurbusters/crt-beam-simulator/issues/4>) states the rule
that actually matters: the simulator is Talbot-Plateau arithmetic, so the *time
average* over a sweep is what must be conserved.

So this port splits the two, and the split is why brightness survives:

- `beam_headroom` (HDR PQ/scRGB only, default `1.0`, clamped `<= 10000 nits`) —
  how far **above** `peak_nits` the beam may flash. `1.0` never exceeds the
  tone-mapped peak; `1.5` flashes at 1.5x for 2/3 of the persistence; average
  nits unchanged either way. SDR and HLG pin `max_flash = 1.0`.
- `gain_vs_blur` (range `0.01..1.0`, default `1.0`) — caps the peak flash
  ceiling at `gain_vs_blur * max_flash * peak_nits`. At `1.0` every pixel keeps
  exact source brightness; lowering it below `1.0` reduces peak flash load so
  ONLY highlights above `gain_vs_blur * max_flash * peak_nits` dim while shadows
  and midtones keep exact Talbot-Plateau average luminance.

In HDR (PQ / scRGB), `h_px` smoothly transitions from SDR diffuse white (203
nits) to `peak_nits` (`mix(diffuse, 1.0, mc) * max_flash`), capped by
`gain_vs_blur * max_flash` and ST.2084's 10,000-nit ceiling, so every pixel in
`0..peak_nits` gets genuine MPRT compression (`emit < subframes`) while dark
faces avoid harsh peak flashes. `scripts/beam-sim.lua`'s `mprt()` mirrors this
formula identically.

## One deliberate deviation

The reference shader reads the three trailing frames so a pixel whose budget
exceeds one refresh keeps emitting in the *next* refreshes, showing the older
frame — the phosphor trail. mpv's user-shader API has no previous-frame texture,
so this port substitutes the current frame for those reads. Result: the budgets
tile the raster instead of overlapping, total light stays correct, MPRT still
scales with brightness, but a bright object has a longer persistence instead of
an aged ghost behind it.

## Why a user shader and not a CUDA `vf`

- `vf` runs *before* the VO: before scaling, before tone mapping. The budget is
  linear light, so masking earlier would make the mask a function of the tone
  curve — banding, and a different result per profile.
- The sweep needs the presented-frame index. libplacebo increments `frame` once
  per executed pass (`src/shaders/custom_mpv.c`), which is exactly one present.
  A filter has no idea when the VO presents or drops a frame.
- A `vf` sees the video rectangle, not the output geometry; and parameters set
  through `glsl-shader-opts` re-apply without recompiling, which a filter cannot
  do.

## Requirements

- **A new subframe every refresh.** The beam advances once per rendered frame, so
  the renderer must present one per refresh. VFG alone does *not* do that (it
  draws at its own `out-fps`), so the script always forces `interpolation=yes` +
  `video-sync=display-resample` + `tscale=oversample`, with or without VFG, and
  restores them on disable. Without it the mask only darkens the picture, and the
  OSD says so.
- **Linear light in, linear light out.** The budget is a photon count, so the
  shader needs the transfer function of what the `OUTPUT` hook actually receives.
  That is the **target**, not the chain: `transfer=pq` decodes and re-encodes
  with the real ST.2084 curve, `transfer=sdr` with a pure power curve.
  `detect_output()` therefore reads `video-target-params/gamma` (falling back
  to `video-out-params/gamma` only when `video-target-params` is empty — on
  Dolby Vision `video-out-params` carries the pre-tonemap VO input and dynamic
  shot metadata, whereas `video-target-params` is the actual output entering
  `HOOK OUTPUT`): with `vo=gpu-next` + `target-colorspace-hint=yes` (the
  shipped `mpv.conf`) the target is PQ and the hook gets ST.2084 codes; with a
  tone-mapped SDR target the hook gets display codes and `transfer=pq` would
  decode them as PQ and darken the picture badly (measured: a 630-nit band
  collapsed from code 255 to 181). `peak_nits` is the target peak:
  `video-target-params/max-luma` when the compositor reports a real one (e.g.
  654), else `target-peak`, else 1000 — a bare PQ target reports the
  10000-nit encoding ceiling, which is not a display peak. In PQ mode the
  shader anchors the baseline emission ceiling at SDR diffuse white (`203`
  nits = `203 / peak_nits`) and raises it per pixel above `203` nits, so diffuse
  midtones do not crush into tiny sub-refresh flashes on high-peak or
  Wayland-scaled targets while highlights keep their full nits without
  clipping.
- **Fullscreen**, ideally direct scanout. Anything that makes the compositor skip
  or duplicate a present makes the beam stall or jump.

- **Display refresh must line up with what VFG emits**, with VRR off:
  `fps_out = display / k`, and the script retargets VFG there. At or below 0.8
  of the refresh `k` is an integer >= 2; above it the exact fractional ratio in
  `(1, 2)` is kept. That second case is the generator running fast: VFG x6 on
  23.976p emits 143.856 fps, so on a 165 Hz panel `k = 165/143.856 = 1.147` and
  every generated frame gets one sweep. `interpolation=yes` +
  `tscale=oversample` holds each frame `floor(k)` or `ceil(k)` refreshes either
  way, and the beam advances once per refresh. `k = 1` exactly is a fixed raster
  position (no beam), so it is never used; `MIN_SWEEP_HZ = 48`.

Subframes come from a **target sweep rate**, not from the container fps: the
renderer is fed `display/k` and nothing ties it to 24/30/60. Default target is
`TARGET_SWEEP_HZ = 72`; at or below 0.8 of the refresh the ratio is rounded to
an integer clamped to `2..32` and capped by `floor(display / MIN_SWEEP_HZ)`:

| display | 120 Hz | 144 Hz | 165 Hz | 240 Hz | 360 Hz |
| --- | --- | --- | --- | --- | --- |
| k | 2 | 2 | 2 | 3 | 5 |
| sweep | 60 Hz | 72 Hz | 82.5 Hz | 80 Hz | 72 Hz |
| VFG `out-fps` | 60 | 72 | 82.5 | 80 | 72 |

Above 0.8 of the refresh the rounding is dropped, so the generator can be asked
for a rate between half and all of the panel rate. That is `beam sweep 144` on
165 Hz, i.e. VFG x6 on 24p:

| display | request | k | sweep | VFG `out-fps` |
| --- | --- | --- | --- | --- |
| 165 Hz | `beam sweep 144` | 1.1458 | 144 Hz | 144.0 (x6 at 23.976p: 143.856) |

At `k` just above 1 the emission window covers most of the raster: the beam
still advances once per refresh, but what moves is a narrow **dark** arc (13%
of the frame at 1.147, backwards 12.8% of the screen per refresh -> a 21 Hz
cycle), not a lit band edge. Brightness is conserved because the sweep integral
is unchanged: over five phases at k = 1.147, mean nits were within 1.6% and the
per-pixel absolute deviation was 2.9% of the unmodulated picture, with no
clipping. Live at 143.85 fps: `frame-drop-count` stayed flat for 12 s, and a
bright frame showed a ~10% dark arc with row p-p 0.069.

**Two subframes are allowed.** An earlier version forced `k >= 3` on the theory
that two "cannot draw a rolling beam", but at 165 Hz that silently turned a
72 Hz target into a 55 Hz sweep whose three fixed raster positions the eye
reads as three bands. `k = 2` at 165 Hz is an 82.5 Hz sweep, two positions
above the panel's fusion limit, and it measured better. Fractional k *above* 2
(the reference's 2.75 at 165 Hz) does rotate the positions, but the pattern
repeats once per denominator sweeps (2.75 -> 15 Hz), which measured as flicker;
it is available through `beam subframes <n>` and `beam k`, and is not chosen
automatically. The sub-2 fractional case above is chosen automatically, because
rounding it has no correct integer answer.

### Modulation depth: `strength`

The beam's sweep integral already equals the source, so blending the beam output
toward the unmodulated picture keeps brightness and the time average exact and
scales only how deeply the scan modulates. That is `strength` (0 = plain
sample-and-hold, 1 = full rolling beam). Full depth (`1.0`) is used once the
**sweep rate itself** is well above flicker fusion (`>= 110 Hz`, e.g. `k = 2` on
240 Hz -> 120 Hz) or in a fast sub-two sweep (`>= 0.8` of the refresh, e.g. x6:
144 of 165 Hz), where the arc is narrow and moves most of the screen every
refresh. Below 110 Hz (82.5 Hz at 165 Hz `k = 2`, 80 Hz at 240 Hz `k = 3`),
`strength_for` scales modulation as `clamp(1 / k, 0.25, 0.5)` (`0.50` at
`k = 2`, `0.333` at `k = 3`) so the active pulse excursion step stays ~`1.0 * p`
instead of letting `3x` pulses carve visible rolling zone boundaries. Measured
on the 165 Hz panel at k = 2, paused frame, row-profile peak-to-peak versus no
shader: 34.1 code values at 1.0, 12.6 at 0.5, 0.01 at 0.0. At k = 1.147 the
same measure is 0.224 (normalized) at 1.0 and 0.055 at 0.5. `beam strength
<0..1>` overrides it live.

### Three properties are forced while the beam is on

All three are saved before the change and restored by `beam off` (and guarded
against conditional `[HDR]` auto-profile overrides while active):

- `vo=gpu-next`. The phase is driven by the shader's `frame` counter, and only
  gpu-next feeds it from libplacebo's per-hook-execution counter, which
  advances once per *presented refresh*. Legacy `vo=gpu` feeds it from
  `frames_uploaded`, which advances only when a new image arrives, so the beam
  would step once per generated frame instead of once per refresh (measured 58
  steps/s where 240 are needed) and the sweep would run at `refresh/k²`.
  Measured on the 165 Hz panel with the 8-band frame-counter probe shader:
  165.0 refreshes/s, 173.2 counter steps/s, the difference being exactly one
  extra hook run per `screenshot-to-file`.
- `hdr-compute-peak=no`. Peak detection is an extra pass over the image that
  runs the hook a second time (measured +8..18% counter steps at 240 Hz), so
  the beam skips phases and judders. The shader maps PQ per pixel and needs no
  global peak.
- `blend-subtitles=no`. Under `interpolation=yes`, `blend-subtitles=yes` or
  `video` places subtitles onto `image->overlays` inside `pl_render_image_mix`,
  *before* `PL_HOOK_OUTPUT`, so bright high-contrast glyphs and anti-aliased
  edges strobe at the sweep rate (distinctly visible at 165 Hz `k=2` / 82.5 Hz)
  while allocating video-resolution glyph atlases and invalidating mixed frame
  caches on subtitle changes. Forcing `blend-subtitles=no` moves subtitles to
  post-hook `target->overlays`.

Integer frame multiplication cannot express 165/3 = 55, so the chain uses the
patched VFG filter's float-timestep mode (`FrameMultiplier=0` + `Timestep`,
filter option `out-fps`, runtime `vf-command vfg out-fps <fps>`). Measured on a
165 Hz panel: `est-vf=55`, **165.1 renders/s**, `subframes=3`, `transfer=pq`,
`peak_nits=630`; `beam off` restores VFG to its configured integer mode
(144 fps in that chain) and puts `interpolation`/`video-sync`/`tscale`,
`hdr-compute-peak`, `blend-subtitles` and `vo` back.

### Cadence autotune and delayed-present muting

The sweep is display-locked, but the generator can change rate without a
property update (MFG multiplier change, filter reset, shot-change fallback,
thermal cap). A 1 Hz tick compares measured `estimated-display-fps` and
`estimated-vf-fps` with `display/subframes` and re-issues
`vf-command vfg out-fps` when the error exceeds 1% on two consecutive ticks.
The retarget uses the measured panel rate, not the nominal mode, so the lock is
on the cadence the panel actually runs. A 3 s cooldown and a five-attempt budget
stop estimator noise from causing command churn; a successful lock resets both.
If measured and nominal `display-fps` disagree by more than 2% for three ticks
(stale mode after a switch, or an unreported VRR rate), auto k is re-derived
from the measured rate and strength follows the new sweep.

A present the renderer missed cannot be redrawn: the panel repeats the previous
beam-modulated frame for one or more refreshes. On a new
`vo-delayed-frame-count` or `frame-drop-count`, the script fades `strength` to
zero over 100 ms, holds while drops continue for 1 s, and restores it over
400 ms. The base strength is not rewritten, so a manual `beam strength` returns
unchanged. `beam autotune off` disables both the cadence retries and the drop
muting.

Measured at 2560x1440, NR `work_scale` 0.75, beam on, 20 s: three delayed
presents, zero dropped frames. A forced 25 ms process stall produced a 30 ms gap
in OUTPUT hook dispatches (five refreshes) while `vo-delayed-frame-count`
advanced by only 1-2, so the duck uses the counter as a trigger, not as a phase
clock. The first held frame always shows the depth that was already on screen;
muting starts with the next rendered frame, which is why this is the closest
achievable approximation to zero flicker without hardware scanout control.

## SOTA 4K@240 Hz Shader & Controller Architecture

`shaders/crt-beam-sim.glsl` and `scripts/beam-sim.lua` are engineered for
`1.99 Gpx/s` 4K@240 Hz operation:

- **`//!WHEN` zero-bandwidth skip**: `//!WHEN subframes 1.001 > strength 0.0001 > *`
  lets `libplacebo` skip the entire `OUTPUT` FBO allocation and fragment pass
  when muted during frame-drop ducking or inactive (`0` GPU work, saving
  `31.8 GB/s` VRAM traffic at 4K@240 Hz).
- **Vulkan specialization & push constants**: `transfer`, `scan_direction`,
  `chroma_balance`, `anti_retention`, and `levels_limited` are
  `//!TYPE [ENUM] CONSTANT int` (`OpSpecConstant`) so inactive EOTF/OETF and
  scan paths are dead-code eliminated in SPIR-V -> SASS without recompilation;
  `subframes` and `strength` are `//!TYPE DYNAMIC float` push constants for
  zero-stall 20 Hz ducking fades.
- **Single decode + aggressive early-outs**: duplicate `src_prev` EOTF decode
  and budget evaluation are removed, overlap uses exact 2-term periodic
  folding, and pure-black (`src <= 0`), off-beam (`out_lin <= 0`), and
  unmodulated highlight (`out_lin == pc`) pixels bypass `bbs_encode` completely.
- **Cancellation-free PQ + 207-day zero-drift phase**: uses `zimg`'s
  cancellation-free ST.2084 OETF (`exp2`/`log2` MUFU path, `< 0.02` 10-bit LSB)
  and `uint(frame)` + 12-bit Veltkamp split phase (eliminating `float32`
  `mod(frame, k)` drift for 207 days @ 240 Hz with zero CPU wakeups).
- **Zero-idle Lua controller**: while `beam-sim` is OFF, `scripts/beam-sim.lua`
  keeps **0 property observers and 0 periodic timers** active, and exposes live
  reactive state (`user-data/ai/beam`) for the native RMB `AI Video (VF&X) ->
  CRT Beam Simulator` menu.
- **High-refresh Wayland pacing**: pair with `swapchain-depth=3`, `dither=fruit`,
  `dither-depth=10`, and NVIDIA driver `>= 620.85.02` on KDE Plasma 6.8+
  (`wp-fifo-v1` + `wp_commit_timer_v1`).

## Keybinds (Conflict-Free 60% Layout & RMB Menu)

All controls are also accessible via **Right-click (`MBTN_RIGHT`) -> `AI Video
(VF&X) ▸ CRT Beam Simulator`** (or `g-x` / `MENU` / `Shift+F10`), including in
plain `mpv` without `ai.conf`.

| Key | Binding | Action |
| --- | --- | --- |
| `Ctrl+Alt+b` | `beam_sim/beam-toggle` | Toggle CRT Beam Simulator (rolling scan) |
| `Ctrl+Alt+Shift+b` | `beam_sim/beam-subframes-cycle` | Cycle subframes (`2 -> 3 -> 4 -> 5 -> 6 -> 8 -> 10 -> 12`) |
| `Ctrl+Alt+r` | `beam_sim/beam-reset-auto` | Reset subframes, gain, and strength back to auto |
| `Ctrl+Alt+4` | `beam_sim/beam-subframes-auto` | Toggle subframes auto (72 Hz target sweep) / manual |
| `Ctrl+Alt+3` | `beam_sim/beam-gain-auto` | Toggle peak flash cap auto (`1.0`: full brightness) / manual |
| `Ctrl+Alt+w` / `Ctrl+Alt+Shift+w` | `beam_sim/beam-headroom-up` / `-down` | HDR PQ `beam_headroom` +/-0.25x (`1.00..8.00x`, same avg nits) |
| `Ctrl+Alt+g` / `Ctrl+Alt+Shift+g` | `beam_sim/beam-gain-up` / `-down` | Peak flash cap +/-0.025 (`0.01..1.00`) |
| `Ctrl+Alt+z` / `Ctrl+Alt+Shift+z` | `beam_sim/beam-strength-up` / `-down` | Modulation depth (`strength`) +/-0.05 (`0.00..1.00`) |
| `Ctrl+Alt+y` | `beam_sim/beam-direction-cycle` | Scan direction: `top2bottom -> bottom2top -> global -> left2right -> right2left` |
| `Ctrl+Alt+Shift+c` | `beam_sim/beam-chroma-toggle` | Toggle chroma balance (single RGB window vs per-channel) |
| `Ctrl+Alt+Shift+v` | `beam_sim/beam-anti-retention-toggle` | Toggle LCD anti-retention phase slew (off = OLED default) |
| `Ctrl+Alt+j` / `Ctrl+Alt+Shift+j` | `beam_sim/beam-raster-up` / `-down` | Raster seam phase shift +/-0.05 sweep (`-1.00..+1.00`) |
| `Ctrl+Alt+v` | `beam_sim/beam-status` | Status HUD: subframes, gain, headroom, MPRT, sweep Hz, pipeline health |

Script messages: `script-message beam toggle|on|off|status`,
`beam subframes 4`, `beam gain 0.6`, `beam headroom 1.5`,
`beam direction top2bottom`, `beam raster -0.2`,
and the two that drive the pacing: `beam sweep 72` (target sweep rate in Hz; k is
re-derived and VFG is retargeted to `display/k`; `beam sweep 144` on 165 Hz gives
the fractional `k = 1.1458` above) and `beam k 3` (pin k directly, fractional
values like `beam k 1.147` included, which also retargets VFG). Both print the
resulting sweep, VFG rate and pacing verdict in the OSD, so it is obvious when a
refresh cannot be divided evenly. `beam autotune on|off` (default on) controls
the measured-cadence loop and delayed-present muting described above.

To load it without a keybind, add `script=~~/scripts/beam-sim.lua` to `mpv.conf` (or place it in `~/.config/mpv/scripts/` to auto-load); to have it on
by default, `script-opts` are not needed — call `script-message beam on` from a
startup hook or press the bind.

## Verified

Measured on this box (RTX 5070, 165 Hz panel, driver 620.73.04), twice: on
`--gpu-api=opengl --gpu-context=wayland`, and on the shipped config
(`gpu-api=vulkan`, `gpu-context=waylandvk`) with the real `mpv.conf`. The two
backends agree within sampling noise; the numbers below are the Vulkan run.

Two instruments, in stages, each replaying/extracting the *shipped* source
(`/tmp/beam_check.py` extracts the PQ constants from the .glsl; the phase sweep
uses the real shader on the GPU):

```text
stage 1  SDR 8-bit ramp, k=2/4/8, H=1     sweep-average == source linear light   PASS
stage 2  PQ 10-bit, 0.5..630 nits, k=2/4  sweep-average nits == source nits     PASS
stage 3  headroom 1/1.5/2/4               average unchanged, flash == H*peak     PASS
stage 4  persistence                      MPRT == p*k/H, <= k for white          PASS
stage 5  no clipping at H=1               worst emitted sample 1.000 (k=2..8)     PASS
```

End-to-end on the GPU: a frozen screenshot cannot show a time integral, so the
integration walks the phase instead. `screenshot-to-file video` renders at a
fixed phase, but `raster_mod` shifts that phase deterministically, so 20
screenshots at `raster_mod = i/20` are the sweep integral (compared in linear
light, code 8-bit):

```text
band         beam off   beam on integral   deviation
near-white     236.0          235.7          0.27%
mid-grey       129.0          128.6          0.76%
near-black      15.0           15.3          4.8% (<1 code: 20-phase grid limit)
```

Before the fix the same measurement was 0.5x: `gain_vs_blur` was 0.5 on a 165 Hz
panel and the budget was `p * k * gain`, i.e. the reference's brightness trade.

Unit tests: `lua tests/beam-sim.lua` (and `luajit`). Each case was re-run against
five deliberate mutations (MPRT formula, gain tiers, HDR gamma, option merge,
state restore) and fails on all of them.

## Gotchas found the hard way

- A user shader may contain the two-character header marker **only** on real
  header lines. Prose that mentions it inline makes libplacebo abort the whole
  shader with `Unrecognized command`.
- `PARAM` blocks must come **before** the `HOOK` block: the hook parser consumes
  headers until the first non-header line and rejects `PARAM` inside that block.
- `~~/` paths only resolve when a config is loaded. `mpv --no-config` with
  `--glsl-shaders=~~/shaders/...` fails with `Failed to open shaders/...`.
- `frame-step` renders two frames per invocation, so step-based measurements read
  2 beam steps at a time. Not a shader bug, but it will mislead a test.
- Unpatched upstream libplacebo resets user-shader pass textures each frame and
  does not expose a multi-sweep `PREV` history texture at `HOOK OUTPUT`. All
  three sweep-overlap intervals (`tube_frame - k`, `tube_frame`, `tube_frame + k`)
  therefore sample `HOOKED`, conserving Talbot-Plateau light across the raster.
- `scripts/beam-sim.lua` auto-detects `sdr`, `pq`, `hlg`, and `scrgb` (Windows
  HDR linear float16 with wide-gamut negative channels preserved) plus TV
  limited-range (`levels_limited=1`, 16..235/255) and SDR `gamma`, and enables
  `temporal-dither=yes` on OLED (`anti_retention=0`) while active.

## Environment note

`--gpu-context=waylandvk` could not create a logical device
(`VK_ERROR_INITIALIZATION_FAILED`, libplacebo `context.c:1385`) on driver
620.73.04 before a reboot — with `--no-config` and with the real `mpv.conf`,
while `vulkaninfo` enumerated the GPU fine. After the reboot it initialises
normally and the shipped `gpu-api=vulkan` config runs the shader. If it comes
back, that is a driver/session problem, not this feature: the shader is
backend-agnostic and was verified on both.

## Limits worth repeating

- The sweep is driven by the renderer, not by the panel's scanout. Compositor
  effects, a non-fullscreen window, or a dropped present break the phase. The
  autotune repairs generator-rate drift and mutes modulation after a delayed
  present, but it cannot redraw a frame the GPU missed; under sustained
  overload the modulation stays muted until the drops stop.
- Brightness is conserved, so persistence and brightness are no longer a trade.
  What *is* still constrained: a pixel at the display peak cannot be brief. For
  sharper highlights, raise `beam_headroom` (flash above the tone-map peak) or
  raise `truehdr:luminance` to what the panel can really do — both are real
  headroom, and neither changes average brightness.
- FALD/MiniLED backlights lag the panel and smear the beam; the reference advises
  against them for this algorithm.
- A 24 fps source at `subframes=8` really does flicker at 30 Hz per pixel. That
  is the technique, not a defect; if it bothers you, lower `subframes`.
