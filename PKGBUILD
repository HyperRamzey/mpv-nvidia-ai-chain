# Maintainer: HyperRamzey <hyperramzey@users.noreply.github.com>
#
# mpv-dovi-git + NVIDIA Video Effects filters.
#
#   Dolby Vision Profile 7 FEL  : static libplacebo (PL_API_VER >= 370, libdovi)
#   VSR   (AI upscale)          : vf_vsr    via NVIDIA NGX VideoSuperRes
#   TrueHDR (SDR -> HDR10)      : vf_truehdr via NVIDIA NGX TrueHDR
#   VFG   (frame generation)    : vf_vfg    via NVIDIA VideoFrameGeneration
#   DLSS 5 Neural Render  : vf_dlssnr via NGX feature 18, through
#                                 the dlssnr helper (shared memory)
#
# libplacebo and FFmpeg are built STATIC and linked into mpv/libmpv on purpose:
#   * FEL needs libplacebo PL_API_VER >= 367 (pl_frame.enhancement_layer).
#     Arch ships PL_API_VER 360, so the system library cannot be used.
#   * Arch's libavfilter.so NEEDs libplacebo.so.360.  Installing a second,
#     newer libplacebo next to it would put two incompatible copies into one
#     process (libplacebo has no symbol versioning), so both libraries are
#     linked statically instead.  Nothing in the system is replaced.
#
# mpv is pinned to the exact commit the VFX patch was written against.  The
# patch is surgical (24 files: 6 modified + 18 new), not a whole-file overlay,
# so the DoVi path and the upstream ra_pl x2bgr10 mapping stay untouched.
#
# Runtime: the NVIDIA VFX SDK libraries are dlopen()ed, never linked.  They are
# looked up in $HOME/.local/lib/vsr-player; a missing SDK only disables the
# four filters, mpv itself still works.  libcuda.so.1 comes from the driver,
# libnvrtc.so.13 from the 'cuda' package (auto-detected into depends below).

pkgname=mpv-dovi-vfx-git
pkgver=0.42.0_289_gaf46702b05
pkgrel=14
pkgdesc='mpv with Dolby Vision P7 FEL, NVIDIA VSR / TrueHDR / VFG filters (static libplacebo + FFmpeg)'
arch=('x86_64')
url='https://github.com/HyperRamzey/mpv-nvidia-ai-chain'
license=('GPL-2.0-or-later')
depends=(
  # Build-time gate only: makepkg refuses to start until these resolve.
  # package() replaces this array with what find-deps.py detects in the built
  # binaries, so the package metadata describes the artifact, not this list.
  # The list is the union of a minimal host and the CI container, because
  # meson enables optional features based on what happens to be installed: a
  # local build links libcaca/zlib-ng-compat, the CI build (which installs the
  # distro mpv to get meson's full dependency set) also links
  # uchardet/libsixel/libxpresent and libpipewire.  Over-declaring is the safe
  # direction: pacman -U then pulls whatever the artifact was built against.
  'cuda' 'nvidia-utils'
  'hicolor-icon-theme'
  'dav1d' 'libjack.so=0-64' 'lcms2' 'libarchive' 'libass' 'libbluray' 'libcaca'
  'libcdio-paranoia' 'libdisplay-info' 'libdovi' 'libdvdnav' 'libpipewire'
  'libpulse' 'libsixel' 'libva' 'libvdpau' 'libvpx' 'libxkbcommon'
  'libxpresent' 'libxss' 'libxv' 'luajit' 'rubberband' 'shaderc' 'sndio'
  'uchardet' 'vulkan-icd-loader' 'zimg' 'zlib-ng-compat'
)
makedepends=(
  'git'
  'meson'
  'ninja'
  'vulkan-headers'
  'wayland-protocols'
  'python-jinja'
  'python-markupsafe'
  'libdovi'
  'shaderc'
  'lcms2'
  'libunwind'
  'luajit'
  'libass'
  'libva'
  'libdrm'
  'libxinerama'
  'libxss'
  'dav1d'
  'libvpx'
  'openssl'
  'libxml2'
  'zlib'
  'bzip2'
  'xz'
  'freetype2'
  'harfbuzz'
  'fribidi'
  'fontconfig'
  'libarchive'
  'libbluray'
  'libdvdnav'
  'libdvdread'
  'libcdio-paranoia'
  'vapoursynth'
  'rubberband'
  'sdl2'
  'zimg'
  'libpulse'
  'pipewire'
  # CUDA toolkit: cuda.h + nvrtc.h for the VFX filters (NVRTC JITs the
  # yuv->rgba kernels at runtime; libnvrtc.so.13 is a real DT_NEEDED).
  'cuda'
)
provides=('mpv' 'mpv-dovi-git' 'libmpv.so=2-64')
conflicts=('mpv' 'mpv-git' 'mpv-dovi-git')
replaces=('mpv-dovi-git')
# '!lto' is load-bearing, not cosmetic.  With makepkg's lto option on, this
# host's clang toolchain puts -flto=thin into CFLAGS, and the static archives
# built here then contain LLVM IR instead of machine code:
#   ar x libplacebo.a vulkan_context.c.o && file $_
#   -> LLVM IR bitcode
# FFmpeg's configure links that archive with gcc, which cannot read LLVM
# bitcode, and the symbol simply is not there:
#   mold: error: undefined symbol: pl_vulkan_create
#   ERROR: libplacebo >= 7.351.0 not found using pkg-config
# Cross-compiler LTO could not work here even in principle: FFmpeg is built by
# gcc, everything else by clang, and FFmpeg is already forced to -fno-lto (see
# build()).  LTO would have to span a gcc/clang boundary in one binary.
options=('!emptydirs' '!lto')
install=mpv.install

_ffmpegver=9.1.git
_ffmpegcommit=e920010456cc440917ca9986d209daab00144f72
_nasmver=3.02
_mpvcommit=af46702b0501c33c3affee36bd0b2ea871528b83
_lpcommit=4cae5a1bdc32084b4757eca9906433d56f3aa3d4
# Also pinned: these three are compiled into the same binary as the pinned mpv
# and libplacebo, so a floating HEAD made "verified against this tree" expire
# on the next fetch. The SHAs are the ones the last full build (and every
# measurement in docs/) used.
_nvcodecheaders=f2053071ea93137255b6dcf42e9b4c9e0965a44e
_gladcommit=73db193f853e2ee079bf3ca8a64aa2eaf6459043
_fastfloatcommit=97b54ca9e75f5303507699d27c6b4f4efe4641a1
# libplacebo asks for VK_VERSION_1_4 in vulkan_core.h. Arch's headers have
# it; Ubuntu 24.04 ships Vulkan 1.3 headers, so the bundled submodule (the
# commit libplacebo records) is used everywhere for a deterministic build.
_vkheaderscommit=74d8a6cb930c68ef617b202c3ff3c59d919e086b

source=(
  "git+https://github.com/mpv-player/mpv#commit=${_mpvcommit}"
  "git+https://code.videolan.org/videolan/libplacebo#commit=${_lpcommit}"
  "git+https://github.com/FFmpeg/FFmpeg#commit=${_ffmpegcommit}"
  "https://www.nasm.us/pub/nasm/releasebuilds/${_nasmver}/nasm-${_nasmver}.tar.xz"
  "git+https://github.com/FFmpeg/nv-codec-headers#commit=${_nvcodecheaders}"
  "git+https://github.com/Dav1dde/glad#commit=${_gladcommit}"
  "git+https://github.com/fastfloat/fast_float#commit=${_fastfloatcommit}"
  "git+https://github.com/KhronosGroup/Vulkan-Headers#commit=${_vkheaderscommit}"
  'find-deps.py'
  'vfx-filters.patch'
)
sha256sums=(
  'SKIP'
  'SKIP'
  'SKIP'
  '87336eba53b4acfe917424ab5d500d2b0054d9f5148d35c2273ccf2cfb712f0d'
  'SKIP'
  'SKIP'
  'SKIP'
  'SKIP'
  'bb6d997763d18e9ea71de7f2277d4c9b65928e72b130b52b6dbfa64d99f7edbf'
  'c679814121d982a56a09ff8fc44a8e1f016fb40a062db28344dab400cac297a8'
)

pkgver() {
  cd "$srcdir/mpv"
  # No --dirty: the VFX patch modifies tracked files, and a '-' in pkgver is
  # illegal.  The pin makes the version deterministic anyway.
  git describe --always --tags --match 'v[0-9]*' | sed -e 's/^v//' -e 's/-/_/g'
}

prepare() {
  cd "$srcdir/mpv"
  # Fails loudly if the tree drifts from the commit the patch was built for.
  patch -Np1 -i "$srcdir/vfx-filters.patch"
  msg "VFX filters patched into mpv $(git rev-parse --short HEAD)"

  cd "$srcdir/libplacebo"

  # libplacebo's build imports these submodules from 3rdparty/. Point them at
  # the already-downloaded sources instead of the network.
  #
  # Vulkan-Headers is load-bearing on Ubuntu 24.04: libplacebo requires
  # VK_VERSION_1_4 and noble ships Vulkan 1.3 headers, so the build has to use
  # the pinned submodule there. It is pinned for Arch too so both packages are
  # built against the same headers and vk.xml.
  git config submodule.3rdparty/glad.url "$srcdir/glad"
  git config submodule.3rdparty/fast_float.url "$srcdir/fast_float"
  git config submodule.3rdparty/Vulkan-Headers.url "$srcdir/Vulkan-Headers"
  git -c protocol.file.allow=always submodule update --init \
    3rdparty/glad 3rdparty/fast_float 3rdparty/Vulkan-Headers
}

build() {
  local prefix="$srcdir/prefix"
  local tools="$srcdir/tools"
  local jobs

  jobs=$(nproc)

  # Polly is stripped for this package.  makepkg's USE_POLLY=1 adds
  #   -fplugin=/usr/lib/LLVMPolly.so -fpass-plugin=/usr/lib/LLVMPolly.so
  #   -mllvm -polly  -mllvm -polly-vectorizer=...  (four more -mllvm pairs)
  # to CFLAGS.  meson classifies -fplugin= as a *link* argument, so it re-emits
  # it inside -Wl,--start-group/--end-group in its compile-only feature probes;
  # clang calls that unused, meson builds probes with
  # -Werror=unused-command-line-argument, and the probe dies:
  #   Header "vulkan/vulkan_core.h" has symbol "VK_VERSION_1_4" ... NO
  #   Feature vulkan cannot be disabled
  # Measured 2026-11-14 on this host: libplacebo 58dfee73 meson setup exits 1
  # with those flags and configures clean without them.
  #
  # The two halves must go together: -mllvm -polly* are registered *by the
  # plugin*, so dropping only -fplugin makes clang fail its very first compiler
  # sanity test ("Unknown command line argument '-polly-vectorizer=stripmine'").
  #
  # -Wunused-command-line-argument is a clang-only diagnostic, which is why the
  # gcc container used by .github/workflows/release.yml never hits this.
  _strip_polly() {
    local -a in out=()
    local i
    read -r -a in <<<"$1"
    for ((i = 0; i < ${#in[@]}; i++)); do
      case "${in[i]}" in
        -fplugin=*LLVMPolly* | -fpass-plugin=*LLVMPolly*) continue ;;
        -mllvm)
          # -mllvm takes one argument; drop the pair only when it is a Polly
          # option, anything else stays exactly where it was
          if [[ "${in[i + 1]:-}" == -polly* ]]; then
            i=$((i + 1))
            continue
          fi
          ;;
      esac
      out+=("${in[i]}")
    done
    printf '%s' "${out[*]}"
  }

  if [[ "$CFLAGS$CXXFLAGS" == *LLVMPolly* ]]; then
    msg 'Polly plugin flags detected in CFLAGS - removing them (see comment in build())'
    CFLAGS=$(_strip_polly "$CFLAGS")
    CXXFLAGS=$(_strip_polly "$CXXFLAGS")
    export CFLAGS CXXFLAGS
    [[ "$CFLAGS$CXXFLAGS" == *LLVMPolly* || "$CFLAGS$CXXFLAGS" == *'-mllvm -polly'* ]] && {
      error 'Polly flags survived the strip'
      return 1
    }
  fi

  # Same story, other half of the toolchain.  FFmpeg's configure tests the
  # compiler with makepkg's CFLAGS *before* --extra-cflags is in play, and it
  # tests them with gcc, so the clang-flavoured LTO flag this host puts in
  # CFLAGS kills it outright:
  #   gcc ... -flto=thin ... -c test.c
  #   cc1: error: unrecognized argument to '-flto=' option: 'thin'
  #   C compiler test failed.
  # '-flto=thin' is a clang spelling; gcc only knows auto/jog/fat/thin-less
  # -flto.  FFmpeg is compiled with LTO off here anyway (--extra-cflags=-fno-lto
  # below, added because the LTO partitioner drops the mul15_hi/mask24* constants
  # that rgb2rgb.c only references from inline asm), so removing it for this one
  # step costs nothing and lets the configure test run.
  _strip_lto() {
    local -a in out=()
    local f
    read -r -a in <<<"$1"
    for f in "${in[@]}"; do
      [[ "$f" == -flto* ]] && continue
      out+=("$f")
    done
    printf '%s' "${out[*]}"
  }

  # No -Dprefer_static=true for the system libraries.  It made meson resolve
  # every dependency with `pkg-config --static`, so each library's
  # Requires.private/Libs.private closure landed on mpv's link line.  That put
  # /usr/lib/libglib-2.0.a (via harfbuzz, via libass) next to the shared
  # libglib-2.0.so.0 that harfbuzz.so, libass.so and libpulse.so already load,
  # and binutils 2.45+ rejects the result:
  #   hidden symbol `g_get_current_time' in /usr/lib/libglib-2.0.a(gmain.c.o)
  #   is referenced by DSO
  # It also pulled libpulsecommon-17.0.so (outside the loader path) in through
  # libpulse's Libs.private.  Shadowing those .pc files one at a time only
  # moved the problem: any future library with a static-only private
  # dependency reintroduces it.
  #
  # libplacebo and FFmpeg are built in-tree with --disable-shared, so they are
  # still linked statically and still come from $prefix/lib/pkgconfig, which is
  # first on PKG_CONFIG_PATH.  check() asserts that no dynamic libav*/libplacebo
  # slipped in.
  export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
  export PATH="$tools/bin:$PATH"

  # mpv requires vulkan >= 1.4.309, which Ubuntu 24.04's libvulkan-dev does
  # not provide (1.3.275). The pinned Vulkan-Headers submodule has exactly the
  # headers libplacebo was written against, so expose it as vulkan.pc. Only
  # headers and -lvulkan are advertised; the loader remains the system one.
  local vk_inc="$srcdir/libplacebo/3rdparty/Vulkan-Headers/include"
  if [[ -f "$vk_inc/vulkan/vulkan_core.h" ]]; then
    local vk_header vk_api vk_version
    vk_header=$(sed -n 's/^#define VK_HEADER_VERSION \([0-9]*\)$/\1/p' \
                  "$vk_inc/vulkan/vulkan_core.h")
    vk_api=$(sed -n 's/^#define VK_HEADER_VERSION_COMPLETE VK_MAKE_API_VERSION(0, \([0-9]*\), \([0-9]*\), VK_HEADER_VERSION)$/\1.\2/p' \
               "$vk_inc/vulkan/vulkan_core.h")
    [[ -n "$vk_header" ]] || { error "VK_HEADER_VERSION missing from $vk_inc"; return 1; }
    vk_version="${vk_api:-1.4}.$vk_header"
    mkdir -p "$prefix/lib/pkgconfig"
    cat > "$prefix/lib/pkgconfig/vulkan.pc" <<EOF
prefix=$prefix
Name: Vulkan
Description: Vulkan loader with the headers pinned by libplacebo
Version: $vk_version
Libs: -lvulkan
Cflags: -I$vk_inc
EOF
    msg "vulkan.pc: $vk_version (headers from the pinned submodule)"
  else
    error "Vulkan-Headers submodule missing at $vk_inc"
    return 1
  fi

  # nasm is required for FFmpeg's x86 SIMD; not installed on the target box.
  cd "$srcdir/nasm-${_nasmver}"
  ./configure --prefix="$tools"
  make -j"$jobs"
  make install

  # NVDEC/CUVID headers (headers only, no CUDA toolkit needed at build time).
  cd "$srcdir/nv-codec-headers"
  make install PREFIX="$prefix"

  msg 'Building libplacebo (static, FEL-capable)'
  cd "$srcdir/libplacebo"
  meson setup build-lp \
    --prefix="$prefix" \
    --libdir=lib \
    --buildtype=plain \
    --default-library=static \
    -Dvulkan=enabled \
    -Dshaderc=enabled \
    -Ddovi=enabled \
    -Dlibdovi=enabled \
    -Dlcms=enabled \
    -Dopengl=enabled \
    -Dglslang=disabled \
    -Ddemos=false \
    -Dtests=false \
    -Dbench=false \
    -Dfuzz=false \
    -Dunwind=disabled
  meson compile -C build-lp
  meson install -C build-lp

  # libplacebo's static archive contains C++ (src/convert.cc), but upstream's
  # generated .pc omits -lstdc++ from Libs.private.  Without this, every
  # `pkg-config --static` link test fails with
  #   undefined reference to std::to_chars(char*, char*, double)
  # and FFmpeg's configure reports "libplacebo >= 7.351.0 not found".
  if grep -q '^Libs\.private:' "$prefix/lib/pkgconfig/libplacebo.pc"; then
    sed -i 's/^Libs\.private:.*/& -lstdc++/' "$prefix/lib/pkgconfig/libplacebo.pc"
  else
    printf 'Libs.private: -lstdc++\n' >> "$prefix/lib/pkgconfig/libplacebo.pc"
  fi

  # These two asserts are the whole point of the package.  Fail loudly if a
  # future libplacebo drops the FEL API instead of silently shipping a player
  # without it.
  local pl_api
  pl_api=$(sed -n 's/^#define PL_API_VER \([0-9]*\)$/\1/p' "$prefix/include/libplacebo/config.h")
  [[ -n "$pl_api" && "$pl_api" -ge 387 ]] \
    || { error "libplacebo PL_API_VER=$pl_api, need >= 387 for the DoVi CUDA decoder"; return 1; }
  grep -q '^#define PL_HAVE_LIBDOVI 1$' "$prefix/include/libplacebo/config.h" \
    || { error "libplacebo built without libdovi"; return 1; }
  msg "libplacebo PL_API_VER=$pl_api (FEL: yes)"

  msg "Building FFmpeg (static, ${_ffmpegver} @ ${_ffmpegcommit:0:8})"
  cd "$srcdir/FFmpeg"
  # -fno-lto is required: libswscale/x86/rgb2rgb.c defines constants that are
  # only referenced from inline asm constraints.  With makepkg's -flto=auto the
  # LTO partitioner drops them and the final mpv link fails on mul15_hi/mask24*.
  #
  # configure itself must not see any -flto flag at all (see _strip_lto above).
  CFLAGS=$(_strip_lto "$CFLAGS") ./configure \
    --prefix="$prefix" \
    --disable-shared \
    --enable-static \
    --enable-pic \
    --disable-doc \
    --disable-debug \
    --disable-programs \
    --pkg-config-flags=--static \
    --extra-cflags="-fno-lto -I$prefix/include" \
    --extra-ldflags="-L$prefix/lib" \
    --enable-libdav1d \
    --enable-libvpx \
    --enable-libplacebo \
    --enable-vulkan \
    --enable-ffnvcodec \
    --enable-nvdec \
    --enable-cuvid \
    --enable-openssl \
    --enable-libxml2
  make -j"$jobs"
  make install

  msg 'Building mpv (static libplacebo + FFmpeg, VFX filters)'
  cd "$srcdir/mpv"
  meson setup build \
    --prefix=/usr \
    --sysconfdir=/etc \
    --buildtype=plain \
    --wrap-mode=nodownload \
    -Dlibmpv=true \
    -Dvulkan=enabled \
    -Dwayland=enabled \
    -Dvaapi=auto \
    -Ddvbin=enabled \
    -Dlua=luajit \
    -Djavascript=disabled \
    -Dmanpage-build=disabled \
    -Dhtml-build=disabled \
    -Dpdf-build=disabled \
    -Dc_link_args='-Wl,--exclude-libs,ALL' \
    -Dcpp_link_args='-Wl,--exclude-libs,ALL'
  meson compile -C build
}

check() {
  cd "$srcdir/mpv"

  # Both binaries must be self-contained: no libav*, no libplacebo from the
  # system, and no unresolved NEEDED entries.
  local libmpv
  libmpv=$(find build -maxdepth 1 -type f -name 'libmpv.so.2.*' -print -quit)
  [[ -n "$libmpv" ]] || { error "libmpv shared library was not built"; return 1; }

  local bin
  for bin in build/mpv "$libmpv"; do
    ldd "$bin" > "$srcdir/ldd-$(basename "$bin").txt"
    if grep -Eq 'libav(codec|filter|format|util)|libplacebo|not found' \
        "$srcdir/ldd-$(basename "$bin").txt"; then
      error "$bin links a shared ffmpeg/libplacebo or has unresolved libraries:"
      grep -E 'libav(codec|filter|format|util)|libplacebo|not found' \
        "$srcdir/ldd-$(basename "$bin").txt" >&2
      return 1
    fi
  done

  # libpulsecommon is PulseAudio's private implementation library.  It must
  # not appear in DT_NEEDED: it lives outside the loader path and its soname
  # changes with PulseAudio releases.
  if readelf -d build/mpv | grep -q 'libpulsecommon'; then
    error "mpv directly links PulseAudio's private libpulsecommon"
    return 1
  fi

  # Static libplacebo/FFmpeg symbols must not be exported from libmpv, while
  # the public mpv_* client API must remain visible.
  if nm -D --defined-only "$libmpv" \
      | grep -Eq ' (pl_|avcodec_|avdevice_|avfilter_|avformat_|avutil_|sws_|swresample_)'; then
    error "libmpv exports symbols from statically linked libraries"
    return 1
  fi
  nm -D --defined-only "$libmpv" | grep -q ' T mpv_client_api_version' \
    || { error "libmpv does not export the mpv client API"; return 1; }

  build/mpv --version | grep -q 'libplacebo v' || return 1
  build/mpv --version
  build/mpv --vo=help | grep -q 'gpu-next' || return 1
  build/mpv --vf=format=help 2>&1 | grep -q 'enhancement-layer' || return 1

  # The five VFX filters must be registered, not just compiled.
  build/mpv --vf=vsr=help 2>&1 | grep -q 'Scale' \
    || { error "vf_vsr is not registered in the binary"; return 1; }
  build/mpv --vf=hwup=help 2>&1 | grep -q . \
    || { error "vf_hwup is not registered in the binary"; return 1; }
  build/mpv --vf=truehdr=help 2>&1 | grep -q 'luminance' \
    || { error "vf_truehdr is not registered in the binary"; return 1; }
  build/mpv --vf=vfg=help 2>&1 | grep -q 'fps' \
    || { error "vf_vfg is not registered in the binary"; return 1; }
  # dlssnr has no single distinctive option name, so check two: the profile
  # enum from NeuralScreen and the override string that carries per-pass
  # settings.
  build/mpv --vf=dlssnr=help 2>&1 | grep -q 'cinematic' \
    || { error "vf_dlssnr is not registered in the binary"; return 1; }
  build/mpv --vf=dlssnr=help 2>&1 | grep -q 'override2' \
    || { error "vf_dlssnr is missing its per-pass overrides"; return 1; }
  msg 'VFX filters registered: hwup, vsr, truehdr, vfg, dlssnr'
}

package() {
  cd "$srcdir/mpv"
  meson install -C build --no-rebuild --destdir "$pkgdir"

  install -Dm644 LICENSE.GPL "$pkgdir/usr/share/licenses/$pkgname/LICENSE.GPL"
  install -Dm644 LICENSE.LGPL "$pkgdir/usr/share/licenses/$pkgname/LICENSE.LGPL"
  install -Dm644 Copyright "$pkgdir/usr/share/licenses/$pkgname/Copyright"

  local detected
  detected=$(python3 "$srcdir/find-deps.py" \
    "$pkgdir/usr/bin/mpv" "$pkgdir"/usr/lib/libmpv.so.2)

  # `jack` is a virtual provided by both jack2 and pipewire-jack, and those
  # two conflict with each other.  find-deps.py reports whichever one owns
  # libjack.so.0 on the build host, so the same source produced a package
  # depending on pipewire-jack here and on jack2 in the CI container (which
  # installs the distro mpv).  Installing the jack2 flavour fails on a system
  # running pipewire-jack:
  #   jack2-1.9.22-2.1 and pipewire-jack-1:1.6.10-1 are in conflict (jack)
  # Depend on the soname instead: it names what the binary actually links and
  # either provider satisfies it.
  local dep
  local -a resolved=()
  for dep in $detected; do
    case "$dep" in
      jack|jack2|pipewire-jack) dep='libjack.so=0-64' ;;
    esac
    resolved+=("$dep")
  done

  depends=("${resolved[@]}" 'hicolor-icon-theme')
  msg "Auto-detected runtime dependencies: ${depends[*]}"
}
