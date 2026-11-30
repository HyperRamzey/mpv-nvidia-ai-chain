#!/usr/bin/env bash
# =============================================================================
# build-win.sh — build a portable Windows x86_64 bundle for mpv-dovi-vfx
# under MSYS2 (UCRT64 / MINGW64 / CLANG64). UNTESTED ON LIVE WINDOWS.
#
# Reuses the PKGBUILD's pinned commits (mpv, libplacebo, FFmpeg, glad,
# fast_float, Vulkan-Headers, nv-codec-headers) and applies vfx-filters.patch
# so Windows carries the exact same DoVi FEL + VFX filter stack.
#
# CUDA SDK & runtime:
#   * If CUDA_PATH / CUDA_HOME is set with include/{cuda,nvrtc}.h and
#     lib/x64/{cuda,nvrtc}.lib, those are used.
#   * Otherwise, official NVIDIA CUDA 12.8.1 Windows redistributable archives
#     (cuda_cudart + cuda_nvrtc, SHA256-verified) are fetched so CI runners
#     need no full CUDA Toolkit installer; nvrtc64_120_0.dll and
#     nvrtc-builtins64_128.dll are bundled into the portable .zip.
#   * NVIDIA Maxine VFX DLLs (NVVideoEffects.dll, NVCVImage.dll, etc.) are
#     loaded at runtime via vfx_loader.c (no VFX SDK needed at build time).
#
# Usage (from MSYS2 UCRT64 / MINGW64 shell):
#   packaging/win/build-win.sh
#   OUTDIR=/path   where the .zip is written          (default: <repo>/dist-win)
#   WORKDIR=/path  scratch tree                       (default: <repo>/build/win)
#   JOBS=n         parallel make jobs                 (default: nproc)
#   KEEP=1         keep scratch tree (no initial clean)
# =============================================================================
set -euo pipefail
# pkgver, pkgrel and _* pins come from the PKGBUILD, which is sourced at run
# time (dynamic source), hence the targeted SC2154 annotations below.

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=${WORKDIR:-$root/build/win}
out=${OUTDIR:-$root/dist-win}

srcdir=$work/src
stage=$work/stage
prefix=$srcdir/prefix
cuda_home=$work/cuda

# Official CUDA 12.8.1 Windows x86_64 redistributables (headers + import libs
# + runtime NVRTC DLLs). Used automatically when CUDA_PATH is unset.
CUDA_CUDART_URL="https://developer.download.nvidia.com/compute/cuda/redist/cuda_cudart/windows-x86_64/cuda_cudart-windows-x86_64-12.8.90-archive.zip"
CUDA_CUDART_SHA256="4a39058fd8519444a81cfc7ae055d136f48d1a31ffa41ae255b35b2edd61e13b"
CUDA_NVRTC_URL="https://developer.download.nvidia.com/compute/cuda/redist/cuda_nvrtc/windows-x86_64/cuda_nvrtc-windows-x86_64-12.8.93-archive.zip"
CUDA_NVRTC_SHA256="a63302a077f0248a743a1a7caa7dbd80d0fac56c6cfa9c41fa05fac9b7e5eda5"

msg() { printf '==> %s\n' "$*"; }
warning() { printf 'WARNING: %s\n' "$*" >&2; }
error() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Environment & toolchain checks
# ---------------------------------------------------------------------------
case "${MSYSTEM:-}" in
    UCRT64|MINGW64|CLANG64) ;;
    *) warning "Expected MSYS2 UCRT64/MINGW64/CLANG64 shell (MSYSTEM='${MSYSTEM:-unset}')" ;;
esac

for tool in git curl tar unzip meson ninja pkg-config python3 gcc g++ make \
            nasm patch objdump cygpath sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || error "missing build tool: $tool"
done

if [ "${KEEP:-0}" = 1 ]; then
    msg "Keeping scratch tree $work"
else
    rm -rf "$work"
fi
rm -rf "$stage"
mkdir -p "$srcdir" "$stage" "$out" "$prefix" "$cuda_home/include" "$cuda_home/lib/x64" "$cuda_home/bin"

# ---------------------------------------------------------------------------
# CUDA headers, import libs (cuda.lib / nvrtc.lib) & NVRTC runtime DLLs
# ---------------------------------------------------------------------------
setup_cuda() {
    local cand=""
    for var in CUDA_PATH CUDA_HOME CUDA_ROOT; do
        if [ -n "${!var:-}" ]; then
            cand=$(cygpath -u "${!var}")
            if [ -f "$cand/include/cuda.h" ] && [ -f "$cand/include/nvrtc.h" ] && \
               [ -f "$cand/lib/x64/cuda.lib" ] && [ -f "$cand/lib/x64/nvrtc.lib" ]; then
                msg "Using existing CUDA toolkit at $cand"
                cp -f "$cand/include/cuda.h" "$cand/include/nvrtc.h" "$cuda_home/include/"
                cp -f "$cand/lib/x64/cuda.lib" "$cand/lib/x64/nvrtc.lib" "$cuda_home/lib/x64/"
                find "$cand/bin" -maxdepth 1 -type f -iname 'nvrtc*.dll' \
                     ! -iname '*.alt.dll' -exec cp -f {} "$cuda_home/bin/" \; || true
                return 0
            fi
        fi
    done

    msg "Fetching official CUDA 12.8.1 Windows x86_64 redistributables (cudart + nvrtc)"
    local cudart_zip="$srcdir/cuda_cudart.zip"
    local nvrtc_zip="$srcdir/cuda_nvrtc.zip"
    curl -fL --retry 3 -o "$cudart_zip" "$CUDA_CUDART_URL"
    printf '%s  %s\n' "$CUDA_CUDART_SHA256" "$cudart_zip" | sha256sum -c -
    curl -fL --retry 3 -o "$nvrtc_zip" "$CUDA_NVRTC_URL"
    printf '%s  %s\n' "$CUDA_NVRTC_SHA256" "$nvrtc_zip" | sha256sum -c -

    local tmp_ext="$srcdir/cuda-extract"
    rm -rf "$tmp_ext"
    mkdir -p "$tmp_ext"
    unzip -q "$cudart_zip" -d "$tmp_ext"
    unzip -q "$nvrtc_zip" -d "$tmp_ext"

    local cudart_dir nvrtc_dir
    cudart_dir=$(find "$tmp_ext" -maxdepth 1 -type d -name 'cuda_cudart-*' | head -1)
    nvrtc_dir=$(find "$tmp_ext" -maxdepth 1 -type d -name 'cuda_nvrtc-*' | head -1)
    [ -f "$cudart_dir/include/cuda.h" ] || error "cuda.h missing from cudart archive"
    [ -f "$nvrtc_dir/include/nvrtc.h" ] || error "nvrtc.h missing from nvrtc archive"

    cp -rf "$cudart_dir/include/"* "$cuda_home/include/"
    cp -rf "$nvrtc_dir/include/"* "$cuda_home/include/"
    cp -f "$cudart_dir/lib/x64/cuda.lib" "$cuda_home/lib/x64/"
    cp -f "$nvrtc_dir/lib/x64/nvrtc.lib" "$cuda_home/lib/x64/"
    # Skip nvrtc64_120_0.alt.dll: the redist archive ships a second 87 MB copy
    # of the JIT compiler that nothing links against.
    find "$nvrtc_dir/bin" -maxdepth 1 -type f -iname 'nvrtc*.dll' \
         ! -iname '*.alt.dll' -exec cp -f {} "$cuda_home/bin/" \;
}

setup_cuda
# nvrtc is a runtime DT_NEEDED of the filters, so the DLL must be in the zip.
ls "$cuda_home/bin/"nvrtc*.dll >/dev/null 2>&1 \
    || error "no nvrtc*.dll found in $cuda_home/bin"
cuda_home_win=$(cygpath -m "$cuda_home")
export CUDA_HOME="$cuda_home_win" CUDA_PATH="$cuda_home_win"
export CFLAGS="${CFLAGS:--O2 -pipe}"
export CXXFLAGS="${CXXFLAGS:-$CFLAGS}"

# ---------------------------------------------------------------------------
# Pinned sources, straight from the PKGBUILD
# ---------------------------------------------------------------------------
# shellcheck source=../../PKGBUILD
source "$root/PKGBUILD"

sha_for() {
    local target=$1 i
    # shellcheck disable=SC2154
    for ((i = 0; i < ${#source[@]}; i++)); do
        if [[ "${source[i]}" == *"$target"* ]]; then
            # shellcheck disable=SC2154
            printf '%s\n' "${sha256sums[i]}"
            return 0
        fi
    done
    error "no sha256 entry in PKGBUILD for $target"
}

clone_pinned() {
    local url=$1 commit=$2 dir=$3
    if [ -d "$dir/.git" ]; then
        return 0
    fi
    msg "Cloning $dir @ ${commit:0:12}"
    git init -q "$dir"
    git -C "$dir" remote add origin "$url"
    git -C "$dir" fetch -q --depth=1 origin "$commit"
    git -C "$dir" checkout -q FETCH_HEAD
}

# shellcheck disable=SC2154
clone_pinned "https://github.com/mpv-player/mpv.git" "$_mpvcommit" "$srcdir/mpv"
# shellcheck disable=SC2154
clone_pinned "https://code.videolan.org/videolan/libplacebo.git" "$_lpcommit" "$srcdir/libplacebo"
# shellcheck disable=SC2154
clone_pinned "https://github.com/FFmpeg/nv-codec-headers.git" "$_nvcodecheaders" "$srcdir/nv-codec-headers"
# shellcheck disable=SC2154
clone_pinned "https://github.com/Dav1dde/glad.git" "$_gladcommit" "$srcdir/glad"
# shellcheck disable=SC2154
clone_pinned "https://github.com/fastfloat/fast_float.git" "$_fastfloatcommit" "$srcdir/fast_float"
# shellcheck disable=SC2154
clone_pinned "https://github.com/KhronosGroup/Vulkan-Headers.git" "$_vkheaderscommit" "$srcdir/Vulkan-Headers"

# shellcheck disable=SC2154
ffmpeg_tar="$srcdir/ffmpeg-${_ffmpegver}.tar.xz"
if [ ! -f "$ffmpeg_tar" ]; then
    msg "Downloading FFmpeg ${_ffmpegver}"
    curl -fL --retry 3 -o "$ffmpeg_tar" \
        "https://ffmpeg.org/releases/ffmpeg-${_ffmpegver}.tar.xz"
    printf '%s  %s\n' "$(sha_for "ffmpeg-")" "$ffmpeg_tar" | sha256sum -c -
fi
if [ ! -d "$srcdir/ffmpeg-${_ffmpegver}" ]; then
    tar -xf "$ffmpeg_tar" -C "$srcdir"
fi

# ---------------------------------------------------------------------------
# Prepare mpv + libplacebo submodules
# ---------------------------------------------------------------------------
# The patched file is the marker: a clean clone never has it, and a KEEP=1
# re-run must not apply the same patch twice. `git diff` is not usable here
# because the patch itself is a tracked-file modification.
if [ ! -f "$srcdir/mpv/video/filter/vf_dlssnr.c" ]; then
    msg "Applying vfx-filters.patch to mpv"
    patch -d "$srcdir/mpv" -Np1 -i "$root/vfx-filters.patch"
fi

git -C "$srcdir/libplacebo" config submodule.3rdparty/glad.url "$srcdir/glad"
git -C "$srcdir/libplacebo" config submodule.3rdparty/fast_float.url "$srcdir/fast_float"
git -C "$srcdir/libplacebo" config submodule.3rdparty/Vulkan-Headers.url "$srcdir/Vulkan-Headers"
git -C "$srcdir/libplacebo" -c protocol.file.allow=always submodule update --init \
    3rdparty/glad 3rdparty/fast_float 3rdparty/Vulkan-Headers

# ---------------------------------------------------------------------------
# Build static libplacebo & FFmpeg, then mpv + libmpv-2.dll
# ---------------------------------------------------------------------------
jobs=${JOBS:-$(nproc)}
prefix_win=$(cygpath -m "$prefix")
sys_prefix=${MINGW_PREFIX:-/ucrt64}
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig:$sys_prefix/lib/pkgconfig"

vk_inc="$srcdir/libplacebo/3rdparty/Vulkan-Headers/include"
[ -f "$vk_inc/vulkan/vulkan_core.h" ] || error "Vulkan-Headers submodule missing at $vk_inc"
vk_header=$(sed -n 's/^#define VK_HEADER_VERSION \([0-9]*\)$/\1/p' "$vk_inc/vulkan/vulkan_core.h")
vk_api=$(sed -n 's/^#define VK_HEADER_VERSION_COMPLETE VK_MAKE_API_VERSION(0, \([0-9]*\), \([0-9]*\), VK_HEADER_VERSION)$/\1.\2/p' "$vk_inc/vulkan/vulkan_core.h")
vk_version="${vk_api:-1.4}.$vk_header"
mkdir -p "$prefix/lib/pkgconfig"
cat > "$prefix/lib/pkgconfig/vulkan.pc" <<EOF
prefix=$prefix_win
Name: Vulkan
Description: Vulkan loader with the headers pinned by libplacebo
Version: $vk_version
Libs: -lvulkan-1
Cflags: -I$(cygpath -m "$vk_inc")
EOF

msg "Installing nv-codec-headers"
make -C "$srcdir/nv-codec-headers" install PREFIX="$prefix"

msg "Building libplacebo (static, FEL-capable)"
meson setup "$srcdir/libplacebo/build-lp" "$srcdir/libplacebo" \
    --prefix="$prefix_win" \
    --libdir=lib \
    --buildtype=plain \
    --default-library=static \
    -Dvulkan=enabled \
    -Dshaderc=enabled \
    -Ddovi=enabled \
    -Dlibdovi=enabled \
    -Dlcms=enabled \
    -Dopengl=enabled \
    -Dd3d11=enabled \
    -Dglslang=disabled \
    -Ddemos=false \
    -Dtests=false \
    -Dbench=false \
    -Dfuzz=false \
    -Dunwind=disabled
meson compile -C "$srcdir/libplacebo/build-lp" -j"$jobs"
meson install -C "$srcdir/libplacebo/build-lp"

if grep -q '^Libs\.private:' "$prefix/lib/pkgconfig/libplacebo.pc"; then
    sed -i 's/^Libs\.private:.*/& -lstdc++/' "$prefix/lib/pkgconfig/libplacebo.pc"
else
    printf 'Libs.private: -lstdc++\n' >> "$prefix/lib/pkgconfig/libplacebo.pc"
fi

pl_api=$(sed -n 's/^#define PL_API_VER \([0-9]*\)$/\1/p' "$prefix/include/libplacebo/config.h")
[ -n "$pl_api" ] && [ "$pl_api" -ge 387 ] \
    || error "libplacebo PL_API_VER=${pl_api:-unset}, need >= 387"
grep -q '^#define PL_HAVE_LIBDOVI 1$' "$prefix/include/libplacebo/config.h" \
    || error "libplacebo built without libdovi"

msg "Building FFmpeg (static, ${_ffmpegver})"
(
    cd "$srcdir/ffmpeg-${_ffmpegver}"
    ./configure \
        --prefix="$prefix" \
        --disable-shared \
        --enable-static \
        --disable-doc \
        --disable-debug \
        --disable-programs \
        --pkg-config-flags=--static \
        --extra-cflags="-fno-lto -I$prefix_win/include" \
        --extra-ldflags="-L$prefix_win/lib" \
        --enable-libdav1d \
        --enable-libvpx \
        --enable-libplacebo \
        --enable-vulkan \
        --enable-d3d11va \
        --enable-dxva2 \
        --enable-ffnvcodec \
        --enable-nvdec \
        --enable-cuvid \
        --enable-schannel \
        --enable-libxml2
    make -j"$jobs"
    make install
)

msg "Building mpv (static libplacebo + FFmpeg, Windows VFX filters)"
meson setup "$srcdir/mpv/build" "$srcdir/mpv" \
    --prefix=/ \
    --buildtype=plain \
    --wrap-mode=nodownload \
    -Dlibmpv=true \
    -Dvulkan=enabled \
    -Dshaderc=enabled \
    -Dd3d11=enabled \
    -Dlua=luajit \
    -Djavascript=disabled \
    -Dmanpage-build=disabled \
    -Dhtml-build=disabled \
    -Dpdf-build=disabled
meson compile -C "$srcdir/mpv/build" -j"$jobs"

grep -q 'VFX filters: enabled' "$srcdir/mpv/build/meson-logs/meson-log.txt" \
    || error "VFX filters were not enabled in Windows mpv build"

# ---------------------------------------------------------------------------
# Verify self-contained linkage (no shared libav* / libplacebo) & stage zip
# ---------------------------------------------------------------------------
for bin in "$srcdir/mpv/build/mpv.exe" "$srcdir/mpv/build/libmpv-2.dll"; do
    [ -f "$bin" ] || error "missing build artifact: $bin"
    if objdump -p "$bin" | grep -Eqi 'DLL Name:.*(avcodec|avfilter|avformat|avutil|placebo)'; then
        objdump -p "$bin" | grep -Ei 'DLL Name:' >&2
        error "$bin links shared FFmpeg or libplacebo"
    fi
done

cp -f "$srcdir/mpv/build/mpv.exe" "$stage/"
# mpv.com is the console wrapper and exists only for win32-subsystem=windows.
if [ -f "$srcdir/mpv/build/mpv.com" ]; then
    cp -f "$srcdir/mpv/build/mpv.com" "$stage/"
fi
cp -f "$srcdir/mpv/build/libmpv-2.dll" "$stage/"
find "$cuda_home/bin" -maxdepth 1 -type f -iname 'nvrtc*.dll' \
     ! -iname '*.alt.dll' -exec cp -f {} "$stage/" \;

# Bundle the MSYS2 runtime and Vulkan loader DLLs required by mpv.exe /
# libmpv-2.dll. OS/GPU DLLs (d3d11.dll, nvcuda.dll) are not in the MSYS2 bin
# directory and are left to Windows and the NVIDIA driver.
python3 - "$stage" "$sys_prefix/bin" <<'PY'
import os, re, shutil, subprocess, sys

stage_dir, msys_bin = sys.argv[1], sys.argv[2]
seen = set()
queue = [os.path.join(stage_dir, f) for f in os.listdir(stage_dir)
         if f.lower().endswith((".exe", ".dll"))]
dll_re = re.compile(r"DLL Name:\s+(\S+)")

while queue:
    path = queue.pop(0)
    if path in seen or not os.path.exists(path):
        continue
    seen.add(path)
    out = subprocess.check_output(["objdump", "-p", path], text=True, errors="replace")
    for m in dll_re.finditer(out):
        name = m.group(1)
        src = os.path.join(msys_bin, name)
        if not os.path.isfile(src):
            # Case-insensitive fallback check
            matches = [e for e in os.listdir(msys_bin) if e.lower() == name.lower()]
            if matches:
                src = os.path.join(msys_bin, matches[0])
                name = matches[0]
            else:
                continue
        dst = os.path.join(stage_dir, name)
        if not os.path.exists(dst):
            shutil.copy2(src, dst)
            queue.append(dst)
PY

mkdir -p "$stage/portable_config/scripts" "$stage/portable_config/shaders"
cp -f "$root/ai.conf" "$stage/portable_config/ai.conf"
cp -f "$root/input.conf" "$stage/portable_config/input.conf"
cp -f "$root/scripts/vfg-sync.lua" "$root/scripts/nr-toggle.lua" "$root/scripts/beam-sim.lua" \
    "$stage/portable_config/scripts/"
cp -f "$root/shaders/crt-beam-sim.glsl" "$stage/portable_config/shaders/"
cp -f "$root/packaging/win/mpv-ai.cmd" "$stage/mpv-ai.cmd"
cp -f "$root/README.md" "$root/LICENSE.md" "$stage/"

mpv_ver=$(git -C "$srcdir/mpv" describe --always --tags --match 'v[0-9]*' | sed -e 's/^v//' -e 's/-/_/g')
# shellcheck disable=SC2154
zip_name="${pkgname}-${mpv_ver}-${pkgrel}-win64.zip"
zip_path="$out/$zip_name"
rm -f "$zip_path"
python3 - "$stage" "$zip_path" <<'PY'
import os, sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(dst, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for base, _, files in os.walk(src):
        for f in sorted(files):
            full = os.path.join(base, f)
            rel = os.path.relpath(full, src)
            zf.write(full, rel)
PY

(cd "$out" && sha256sum "$zip_name" > "${zip_name}.sha256")
msg "Windows portable bundle staged at $zip_path (untested on live Windows)"
