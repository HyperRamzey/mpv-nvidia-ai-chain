# Maintainer: HyperRamzey <hyperramzey@users.noreply.github.com>
#
# mpv-dovi-git + NVIDIA Video Effects filters.
#
#   Dolby Vision P5 / P7 FEL / P8 : static libplacebo (PL_API_VER >= 387, libdovi)
#                                   + CUDA DoVi reconstructor (dovi_to_rgb.c)
#   VSR   (AI upscale)            : vf_vsr    via NVIDIA NGX VideoSuperRes
#   TrueHDR (SDR -> HDR10)        : vf_truehdr via NVIDIA NGX TrueHDR
#   VFG   (frame generation)      : vf_vfg    via NVIDIA VideoFrameGeneration
#   DLSS 5 Neural Render          : vf_dlssnr via NGX feature 18 (dlssnr-helper)
#
# libplacebo and FFmpeg are built STATIC and linked into mpv/libmpv so system
# libraries are untouched and libplacebo symbol collisions never occur.
# Turnkey config, Lua controllers, and CRT beam shader install under
# /usr/share/mpv-dovi-vfx/ with /usr/bin/mpv-ai (plain `mpv` stays untouched).

pkgname=mpv-dovi-vfx-git
pkgver=0.42.0_314_gec8b33a694
pkgrel=15
pkgdesc='mpv with Dolby Vision P7 FEL, NVIDIA VSR / TrueHDR / VFG / DLSS-NR filters (static libplacebo + FFmpeg)'
arch=('x86_64')
url='https://github.com/HyperRamzey/mpv-nvidia-ai-chain'
license=('GPL-2.0-or-later')
depends=(
  # Build-time gate only; package() replaces this array with direct DT_NEEDED
  # dependencies detected by find-deps.py.
  'cuda' 'nvidia-utils'
  'hicolor-icon-theme'
  'dav1d' 'libjack.so=0-64' 'lcms2' 'libarchive' 'libass' 'libbluray' 'libcaca'
  'libcdio-paranoia' 'libdisplay-info' 'libdovi' 'libdvdnav' 'libpipewire'
  'libpulse' 'libsixel' 'libva' 'libvdpau' 'libvpx' 'libxkbcommon'
  'libxpresent' 'libxss' 'libxv' 'luajit' 'rubberband' 'shaderc' 'sndio'
  'uchardet' 'vulkan-icd-loader' 'zimg' 'zlib'
)
makedepends=(
  'git'
  'meson'
  'ninja'
  'wayland-protocols'
  'python-jinja'
  'python-markupsafe'
  'libdrm'
  'libxinerama'
  'openssl'
  'libxml2'
  'bzip2'
  'xz'
  'freetype2'
  'harfbuzz'
  'fribidi'
  'fontconfig'
  'libdvdread'
  'vapoursynth'
  'pipewire'
  'cuda'
)
provides=('mpv' 'mpv-dovi-git' 'libmpv.so=2-64')
conflicts=('mpv' 'mpv-git' 'mpv-dovi-git')
replaces=('mpv-dovi-git')
# '!lto': FFmpeg builds with gcc while clang hosts emit LLVM IR bitcode under
# thin LTO. '!debug': prevents emitting an unwanted -debug package.
options=('!emptydirs' '!lto' '!debug')
install=mpv.install

_ffmpegver=9.1.git
_ffmpegcommit=3d3458340eb5c5516ff6c47f822301c4c8834f9b
_nasmver=3.02
_mpvcommit=ec8b33a694830f50e9eb77e98de522963db94eb4
_lpcommit=aaafef9d3f42daadb89511a04a83f6355443abae
_nvcodecheaders=f2053071ea93137255b6dcf42e9b4c9e0965a44e
_gladcommit=73db193f853e2ee079bf3ca8a64aa2eaf6459043
_fastfloatcommit=97b54ca9e75f5303507699d27c6b4f4efe4641a1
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
  'ai.conf'
  'input.conf'
  'LICENSE.md'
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
  'c2578da5141615b7c6152e03824c95a4197eb785fca27f1596750bdeffc9e45e'
  'b0ebd3d436c088cb7fcd8764024ddb8870cbe43955ccbb14ddffdddcf59763ca'
  '7967d8c570b39812510e55523c1156b10869a973f5302ff8a6e80c9f5f353344'
  '5574d8246cbe14f8e20a5fa97a5f58dc544786e67eac02174ce5d7de5975d5e4'
  '2679f4285a335a25e86b69e436250d29641a2d086d20602b5f42ab818adfe380'
)

pkgver() {
  cd "$srcdir/mpv"
  git describe --always --tags --match 'v[0-9]*' | sed -e 's/^v//' -e 's/-/_/g'
}

prepare() {
  cd "$srcdir/mpv"
  patch -Np1 -F0 -i "$srcdir/vfx-filters.patch"
  msg "VFX filters patched cleanly (-F0) into mpv $(git rev-parse --short HEAD)"

  cd "$srcdir/libplacebo"

  # Assert libplacebo's recorded 3rdparty/* gitlinks match the pinned commits so
  # submodule drift fails fast instead of silently checking out a wrong tree.
  local sub expected actual
  for pair in \
      "3rdparty/glad:${_gladcommit}" \
      "3rdparty/fast_float:${_fastfloatcommit}" \
      "3rdparty/Vulkan-Headers:${_vkheaderscommit}"; do
    sub=${pair%%:*}
    expected=${pair#*:}
    actual=$(git rev-parse "HEAD:${sub}")
    [[ "$actual" == "$expected" ]] || {
      error "libplacebo ${sub} gitlink (${actual}) != pinned commit (${expected})"
      return 1
    }
  done

  git config submodule.3rdparty/glad.url "$srcdir/glad"
  git config submodule.3rdparty/fast_float.url "$srcdir/fast_float"
  git config submodule.3rdparty/Vulkan-Headers.url "$srcdir/Vulkan-Headers"
  git -c protocol.file.allow=always submodule update --init \
    3rdparty/glad 3rdparty/fast_float 3rdparty/Vulkan-Headers
}

build() {
  local prefix="$srcdir/prefix"
  local tools="$srcdir/tools"
  local jobs="${JOBS:-$(nproc)}"

  # Strip Polly plugin flags cleanly across CFLAGS, CXXFLAGS, and LDFLAGS
  # (handling both `-mllvm -polly*`, `-mllvm=-polly*`, and multi-line values).
  _strip_polly() {
    local -a in=() out=()
    local i flat
    flat=$(printf '%s' "$1" | tr '\n' ' ')
    read -r -a in <<<"$flat"
    for ((i = 0; i < ${#in[@]}; i++)); do
      case "${in[i]}" in
        -fplugin=*LLVMPolly* | -fpass-plugin=*LLVMPolly* | -mllvm=-polly*) continue ;;
        -mllvm)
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

  if [[ "${CFLAGS:-}${CXXFLAGS:-}${LDFLAGS:-}" == *LLVMPolly* ]]; then
    msg 'Polly plugin flags detected - removing them for meson feature probes'
    CFLAGS=$(_strip_polly "${CFLAGS:-}")
    CXXFLAGS=$(_strip_polly "${CXXFLAGS:-}")
    LDFLAGS=$(_strip_polly "${LDFLAGS:-}")
    export CFLAGS CXXFLAGS LDFLAGS
    [[ "$CFLAGS$CXXFLAGS$LDFLAGS" == *LLVMPolly* || "$CFLAGS$CXXFLAGS$LDFLAGS" == *'-polly'* ]] && {
      error 'Polly flags survived the strip'
      return 1
    }
  fi

  # Strip clang/gcc -flto* across CFLAGS/CXXFLAGS/LDFLAGS for FFmpeg configure.
  _strip_lto() {
    local -a in=() out=()
    local f flat
    flat=$(printf '%s' "$1" | tr '\n' ' ')
    read -r -a in <<<"$flat"
    for f in "${in[@]}"; do
      [[ "$f" == -flto* ]] && continue
      out+=("$f")
    done
    printf '%s' "${out[*]}"
  }

  # Remap $srcdir out of compiled objects so built binaries never embed build paths,
  # and enable release vectorization + section GC + PIC non-interposition on ELF.
  local use_clang_lto="${USE_CLANG_LTO:-0}"
  local prefix_map="-ffile-prefix-map=$srcdir=."
  local perf_cflags="-O3 -fno-semantic-interposition -ffunction-sections -fdata-sections $prefix_map"
  CFLAGS="${CFLAGS:-} $perf_cflags"
  CXXFLAGS="${CXXFLAGS:-} $perf_cflags"
  export CFLAGS CXXFLAGS

  _linker_works() {
    local probe="$srcdir/.ld-probe"
    printf 'int main(void){return 0;}\n' \
      | "${CC:-cc}" -x c - "$1" -o "$probe" >/dev/null 2>&1
    local rc=$?
    rm -f "$probe"
    return "$rc"
  }

  local ld_fast=""
  local -a lp_lto_args=() mpv_lto_args=() ffmpeg_lto_args=()
  if [[ "$use_clang_lto" == 1 ]]; then
    msg 'USE_CLANG_LTO=1: building static libplacebo, FFmpeg, and mpv with Clang ThinLTO'
    export CC=clang CXX=clang++ AR=llvm-ar NM=llvm-nm RANLIB=llvm-ranlib
    CFLAGS=$(_strip_lto "$CFLAGS")
    CXXFLAGS=$(_strip_lto "$CXXFLAGS")
    LDFLAGS=$(_strip_lto "${LDFLAGS:-}")
    if command -v ld.lld >/dev/null 2>&1 && _linker_works -fuse-ld=lld; then
      ld_fast="-fuse-ld=lld -Wl,--thinlto-cache-dir=$srcdir/thinlto-cache"
      export CC_LD=lld CXX_LD=lld
    elif command -v mold >/dev/null 2>&1 && _linker_works -fuse-ld=mold; then
      ld_fast='-fuse-ld=mold'
      export CC_LD=mold CXX_LD=mold
    fi
    lp_lto_args=(-Db_lto=true -Db_lto_mode=thin)
    mpv_lto_args=(-Db_lto=true -Db_lto_mode=thin)
    ffmpeg_lto_args=(--toolchain=llvm --enable-lto=thin)
  elif [[ "${LDFLAGS:-}" != *-fuse-ld=* && -z "${CC_LD:-}" && -z "${CXX_LD:-}" ]] \
      && command -v mold >/dev/null 2>&1 \
      && _linker_works -fuse-ld=mold; then
    ld_fast='-fuse-ld=mold'
    export CC_LD=mold CXX_LD=mold
    msg 'Using mold linker (CC_LD=mold, -fuse-ld=mold)'
  fi

  export PKG_CONFIG_PATH="$prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  export PATH="$tools/bin:$PATH"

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

  local host_nasm_ver=""
  if command -v nasm >/dev/null 2>&1; then
    host_nasm_ver=$(nasm -v 2>/dev/null | sed -n 's/^NASM version \([0-9][0-9.]*\).*/\1/p')
  fi
  if [[ -n "$host_nasm_ver" \
        && "$(printf '%s\n2.15\n' "$host_nasm_ver" | sort -V | head -1)" == "2.15" ]]; then
    msg "Using host nasm $host_nasm_ver (>= 2.15), skipping source build"
  else
    msg "Building nasm ${_nasmver} from source"
    cd "$srcdir/nasm-${_nasmver}"
    ./configure --prefix="$tools"
    make -j"$jobs"
    make install
  fi

  cd "$srcdir/nv-codec-headers"
  make install PREFIX="$prefix"

  msg 'Building libplacebo (static, FEL-capable)'
  cd "$srcdir/libplacebo"
  meson setup build-lp \
    --prefix="$prefix" \
    --libdir=lib \
    --buildtype=plain \
    -Db_ndebug=true \
    --default-library=static \
    "${lp_lto_args[@]}" \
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
  meson compile -C build-lp -j"$jobs"
  meson install -C build-lp

  # libplacebo is static-only and its C++ convert.cc uses libstdc++
  # (std::from_chars/std::to_chars). Add -lstdc++ to both Libs: (so non-static
  # pkg-config queries under strict linkers like mold resolve it directly) and
  # Libs.private:.
  sed -i 's/^Libs:.*/& -lstdc++/' "$prefix/lib/pkgconfig/libplacebo.pc"
  if grep -q '^Libs\.private:' "$prefix/lib/pkgconfig/libplacebo.pc"; then
    sed -i 's/^Libs\.private:.*/& -lstdc++/' "$prefix/lib/pkgconfig/libplacebo.pc"
  else
    printf 'Libs.private: -lstdc++\n' >> "$prefix/lib/pkgconfig/libplacebo.pc"
  fi

  local pl_api
  pl_api=$(sed -n 's/^#define PL_API_VER \([0-9]*\)$/\1/p' "$prefix/include/libplacebo/config.h")
  [[ -n "$pl_api" && "$pl_api" -ge 387 ]] \
    || { error "libplacebo PL_API_VER=$pl_api, need >= 387 for the DoVi CUDA decoder"; return 1; }
  grep -q '^#define PL_HAVE_LIBDOVI 1$' "$prefix/include/libplacebo/config.h" \
    || { error "libplacebo built without libdovi"; return 1; }
  msg "libplacebo PL_API_VER=$pl_api (FEL: yes)"

  msg "Building FFmpeg (static, ${_ffmpegver} @ ${_ffmpegcommit:0:8})"
  cd "$srcdir/FFmpeg"
  local ffmpeg_cflags="$perf_cflags -I$prefix/include"
  [[ "$use_clang_lto" == 1 ]] || ffmpeg_cflags="-fno-lto $ffmpeg_cflags"
  # Playback-safe prune: keeps 100% of decoders, demuxers, parsers, protocols,
  # BSFs, HDMI Atmos/TrueHD/DTS-HD spdif passthrough, screenshots, ac3, atempo/
  # aresample/afir, and bwdif/yadif/scale_cuda. (libpostproc was removed in FFmpeg 8+.)
  CFLAGS=$(_strip_lto "$CFLAGS") \
  CXXFLAGS=$(_strip_lto "$CXXFLAGS") \
  LDFLAGS=$(_strip_lto "${LDFLAGS:-}") \
  ./configure \
    --prefix="$prefix" \
    --disable-shared \
    --enable-static \
    --enable-pic \
    --disable-programs \
    --disable-doc \
    --disable-debug \
    --disable-avdevice \
    --disable-devices \
    --disable-amf \
    --disable-v4l2-m2m \
    --disable-encoders \
    --enable-encoder=png,mjpeg,bmp,ppm,ac3,wrapped_avframe,rawvideo,pcm_s16le,pcm_s24le,pcm_f32le \
    --disable-muxers \
    --enable-muxer=spdif,matroska,webm,mp4,mov,mpegts,flac,ogg,opus,mp3,wav,adts,avif,image2,rawvideo,null \
    --disable-filters \
    --enable-filter=abuffer,buffer,abuffersink,buffersink,afade,aformat,afir,amerge,amix,amovie,anull,apad,aresample,asetpts,asetrate,ashowinfo,asplit,atempo,atrim,channelmap,channelsplit,dynaudnorm,loudnorm,pan,silencedetect,volume,bwdif,bwdif_cuda,crop,delogo,drawbox,eq,field,format,fps,framestep,gradfun,hflip,hqdn3d,hstack,interlace,kerndeint,negate,null,overlay,pad,pullup,rotate,scale,scale_cuda,select,setpts,showinfo,split,subtitles,thumbnail,tile,transpose,trim,unsharp,vflip,vstack,w3fdif,yadif,yadif_cuda \
    "${ffmpeg_lto_args[@]}" \
    --pkg-config-flags=--static \
    --extra-cflags="$ffmpeg_cflags" \
    --extra-ldflags="-L$prefix/lib${ld_fast:+ $ld_fast}" \
    --enable-libdav1d \
    --enable-libvpx \
    --enable-libplacebo \
    --enable-vulkan \
    --enable-ffnvcodec \
    --enable-nvdec \
    --enable-cuvid \
    --enable-openssl \
    --enable-libxml2
  # Scrub $srcdir out of FFMPEG_CONFIGURATION so avutil_configuration() never
  # leaks the build directory into the final binary.
  sed -i "s|$srcdir|.|g" "$srcdir/FFmpeg/config.h"
  make -j"$jobs"
  make install

  msg 'Building mpv (static libplacebo + FFmpeg, VFX filters)'
  cd "$srcdir/mpv"
  # Pass linker flags via LDFLAGS (not -Dc_link_args, which overrides env LDFLAGS
  # in Meson) so makepkg/Debian hardening and CUDA -L paths remain intact.
  LDFLAGS="${LDFLAGS:-}${ld_fast:+ $ld_fast} -Wl,--gc-sections -Wl,-Bsymbolic-functions -Wl,--exclude-libs,ALL" \
  meson setup build \
    --prefix=/usr \
    --sysconfdir=/etc \
    --buildtype=plain \
    -Db_ndebug=true \
    --wrap-mode=nodownload \
    "${mpv_lto_args[@]}" \
    -Dlibmpv=true \
    -Dlibavdevice=disabled \
    -Dvfx=enabled \
    -Dvulkan=enabled \
    -Dwayland=enabled \
    -Dvaapi=auto \
    -Ddvbin=enabled \
    -Dlua=luajit \
    -Djavascript=disabled \
    -Dmanpage-build=disabled \
    -Dhtml-build=disabled \
    -Dpdf-build=disabled
  meson compile -C build -j"$jobs"
}

check() {
  cd "$srcdir/mpv"

  local libmpv
  libmpv=$(find build -maxdepth 1 -type f -name 'libmpv.so.2.*' -print -quit)
  [[ -n "$libmpv" ]] || { error "libmpv shared library was not built"; return 1; }

  # Capture command output before grepping to avoid SIGPIPE exit inversion under
  # `set -o pipefail`.
  local bin ldd_out readelf_out
  for bin in build/mpv "$libmpv"; do
    ldd_out=$(ldd "$bin")
    if printf '%s\n' "$ldd_out" | grep -Eq 'libav(codec|device|filter|format|util)|libsw(scale|resample)|libplacebo|not found'; then
      error "$bin links shared ffmpeg/libplacebo or has unresolved libraries:"
      printf '%s\n' "$ldd_out" | grep -E 'libav(codec|device|filter|format|util)|libsw(scale|resample)|libplacebo|not found' >&2
      return 1
    fi
    readelf_out=$(readelf -d "$bin")
    if printf '%s\n' "$readelf_out" | grep -q 'libpulsecommon'; then
      error "$bin directly links PulseAudio's private libpulsecommon"
      return 1
    fi
  done

  local nm_out
  nm_out=$(nm -D --defined-only "$libmpv")
  if printf '%s\n' "$nm_out" \
      | grep -Eq ' (pl_|avcodec_|avdevice_|avfilter_|avformat_|avutil_|sws_|swresample_)'; then
    error "libmpv exports symbols from statically linked libraries"
    return 1
  fi
  printf '%s\n' "$nm_out" | grep -q ' T mpv_client_api_version' \
    || { error "libmpv does not export the mpv client API"; return 1; }

  local ver_out vo_out fmt_out
  ver_out=$(build/mpv --version)
  printf '%s\n' "$ver_out" | grep -q 'libplacebo v' || return 1
  printf '%s\n' "$ver_out"
  vo_out=$(build/mpv --vo=help)
  printf '%s\n' "$vo_out" | grep -q 'gpu-next' || return 1
  fmt_out=$(build/mpv --vf=format=help 2>&1)
  printf '%s\n' "$fmt_out" | grep -q 'enhancement-layer' || return 1

  # Sabotage-proof filter registration checks (verify real option names).
  local help_out
  help_out=$(build/mpv --vf=hwup=help 2>&1)
  printf '%s\n' "$help_out" | grep -q 'cuda-uuid' \
    || { error "vf_hwup is not registered in the binary (missing cuda-uuid)"; return 1; }

  help_out=$(build/mpv --vf=vsr=help 2>&1)
  printf '%s\n' "$help_out" | grep -q 'Scale' \
    || { error "vf_vsr is not registered in the binary"; return 1; }
  printf '%s\n' "$help_out" | grep -q 'strength' \
    || { error "vf_vsr is missing strength option"; return 1; }

  help_out=$(build/mpv --vf=truehdr=help 2>&1)
  printf '%s\n' "$help_out" | grep -q 'luminance' \
    || { error "vf_truehdr is not registered in the binary"; return 1; }

  help_out=$(build/mpv --vf=vfg=help 2>&1)
  printf '%s\n' "$help_out" | grep -q 'fps' \
    || { error "vf_vfg is not registered in the binary"; return 1; }
  printf '%s\n' "$help_out" | grep -q 'scene-cut' \
    || { error "vf_vfg is missing scene-cut option"; return 1; }

  help_out=$(build/mpv --vf=dlssnr=help 2>&1)
  printf '%s\n' "$help_out" | grep -q 'cinematic' \
    || { error "vf_dlssnr is not registered in the binary"; return 1; }
  printf '%s\n' "$help_out" | grep -q 'override2' \
    || { error "vf_dlssnr is missing per-pass overrides"; return 1; }
  msg 'VFX filters registered: hwup, vsr, truehdr, vfg, dlssnr'
}

package() {
  cd "$srcdir/mpv"
  meson install -C build --no-rebuild --destdir "$pkgdir"

  install -Dm644 LICENSE.GPL "$pkgdir/usr/share/licenses/$pkgname/LICENSE.GPL"
  install -Dm644 LICENSE.LGPL "$pkgdir/usr/share/licenses/$pkgname/LICENSE.LGPL"
  install -Dm644 Copyright "$pkgdir/usr/share/licenses/$pkgname/Copyright"
  install -Dm644 "$srcdir/LICENSE.md" "$pkgdir/usr/share/licenses/$pkgname/LICENSE.md"

  # Turnkey shared assets under /usr/share/mpv-dovi-vfx/ + /usr/bin/mpv-ai
  # (keeps plain `mpv` untouched and avoids double-loading user scripts).
  local sharedir="$pkgdir/usr/share/mpv-dovi-vfx"
  install -Dm644 "$srcdir/ai.conf" "$sharedir/ai.conf"
  install -Dm644 "$srcdir/input.conf" "$sharedir/input.conf"

  local entry rel dest mode srcfile
  for entry in \
      "packaging/mpv-ai:usr/bin/mpv-ai:755" \
      "scripts/vfg-sync.lua:usr/share/mpv-dovi-vfx/scripts/vfg-sync.lua:644" \
      "scripts/nr-toggle.lua:usr/share/mpv-dovi-vfx/scripts/nr-toggle.lua:644" \
      "scripts/beam-sim.lua:usr/share/mpv-dovi-vfx/scripts/beam-sim.lua:644" \
      "shaders/crt-beam-sim.glsl:usr/share/mpv-dovi-vfx/shaders/crt-beam-sim.glsl:644"; do
    rel=${entry%%:*}
    dest=${entry#*:}; dest=${dest%%:*}
    mode=${entry##*:}
    if [[ -f "$startdir/$rel" ]]; then
      srcfile="$startdir/$rel"
    elif [[ -f "$startdir/$(basename "$rel")" ]]; then
      srcfile="$startdir/$(basename "$rel")"
    else
      error "missing package asset: $rel"
      return 1
    fi
    install -Dm"$mode" "$srcfile" "$pkgdir/$dest"
  done

  local detected
  detected=$(python3 "$srcdir/find-deps.py" \
    "$pkgdir/usr/bin/mpv" "$pkgdir"/usr/lib/libmpv.so.2)

  local -a resolved=()
  local dep
  for dep in $detected; do
    resolved+=("$dep")
  done

  # Assert critical runtime dependency invariants so unsound pruning never
  # silently drops nvidia-utils/cuda/libdovi/vulkan-icd-loader/libpipewire or
  # leaks conflicting host flavours (pipewire-jack, jack2, zlib-ng-compat).
  local joined=" ${resolved[*]} "
  local req
  for req in nvidia-utils cuda libdovi vulkan-icd-loader; do
    [[ "$joined" == *" $req "* ]] || {
      error "auto-detected depends missing required package '$req': ${resolved[*]}"
      return 1
    }
  done
  local readelf_mpv
  readelf_mpv=$(readelf -d "$pkgdir/usr/bin/mpv")
  if printf '%s\n' "$readelf_mpv" | grep -q 'libpipewire-'; then
    [[ "$joined" == *" libpipewire "* ]] || {
      error "mpv links libpipewire but auto-detected depends dropped it: ${resolved[*]}"
      return 1
    }
  fi
  if printf '%s\n' "$readelf_mpv" | grep -q 'libjack\.so'; then
    [[ "$joined" == *" libjack.so=0-64 "* ]] || {
      error "mpv links libjack.so but auto-detected depends lacks libjack.so=0-64: ${resolved[*]}"
      return 1
    }
  fi
  local bad
  for bad in pipewire-jack jack2 zlib-ng-compat; do
    [[ "$joined" != *" $bad "* ]] || {
      error "conflicting host package '$bad' leaked into depends: ${resolved[*]}"
      return 1
    }
  done

  depends=("${resolved[@]}" 'hicolor-icon-theme')
  msg "Auto-detected runtime dependencies: ${depends[*]}"
}
