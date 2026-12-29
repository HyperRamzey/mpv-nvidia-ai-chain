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
#     lib/x64/{cuda,nvrtc}.lib, those are used (-maxdepth 2 supports CUDA 13
#     bin/x64/ layouts as well as CUDA 12 bin/).
#   * Otherwise, official NVIDIA CUDA 12.9.2 Windows redistributable archives
#     (cuda_cudart 12.9.79 + cuda_nvrtc 12.9.86, SHA256-verified) are fetched,
#     bundling nvrtc*.dll + LICENSE-NVIDIA-NVRTC.txt into the portable .zip.
#   * vulkan-1.dll is NEVER bundled so Windows loads the GPU driver's Vulkan
#     loader from System32.
#
# Usage (from MSYS2 UCRT64 / MINGW64 shell):
#   packaging/win/build-win.sh
#   OUTDIR=/path   where the .zip is written          (default: <repo>/dist-win)
#   WORKDIR=/path  scratch tree                       (default: <repo>/build/win)
#   JOBS=n         parallel make jobs                 (default: nproc)
#   KEEP=1         keep scratch tree (no initial clean)
# =============================================================================
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=${WORKDIR:-$root/build/win}
out=${OUTDIR:-$root/dist-win}

srcdir=$work/src
stage=$work/stage
prefix=$srcdir/prefix
cuda_home=$work/cuda

# Official CUDA 12.9.2 Windows x86_64 redistributables (driver-side NVRTC PTX/
# SASS disk cache + broad R570+ compatibility).
CUDA_CUDART_URL="https://developer.download.nvidia.com/compute/cuda/redist/cuda_cudart/windows-x86_64/cuda_cudart-windows-x86_64-12.9.79-archive.zip"
CUDA_CUDART_SHA256="179e9c43b0735ffe67207b3da556eb5a0c50f3047961882b7657d3b822d34ef8"
CUDA_NVRTC_URL="https://developer.download.nvidia.com/compute/cuda/redist/cuda_nvrtc/windows-x86_64/cuda_nvrtc-windows-x86_64-12.9.86-archive.zip"
CUDA_NVRTC_SHA256="1aa0644fa53c8ca34cdc73db17bcc73530557bdd3f582c7bfdbd7916c8b48f65"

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
            nasm patch objdump strip cygpath sha256sum; do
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
                # -maxdepth 2 covers both CUDA 12 (bin/) and CUDA 13 (bin/x64/).
                find "$cand/bin" -maxdepth 2 -type f -iname 'nvrtc*.dll' \
                     ! -iname '*.alt.dll' -exec cp -f {} "$cuda_home/bin/" \; || true
                if [ -f "$cand/EULA.txt" ]; then
                    cp -f "$cand/EULA.txt" "$cuda_home/LICENSE-NVIDIA-NVRTC.txt"
                fi
                return 0
            fi
        fi
    done

    msg "Fetching official CUDA 12.9.2 Windows x86_64 redistributables (cudart + nvrtc)"
    local cudart_zip="$srcdir/cuda_cudart.zip"
    local nvrtc_zip="$srcdir/cuda_nvrtc.zip"
    [ -f "$cudart_zip" ] || curl -fL --retry 3 -o "$cudart_zip" "$CUDA_CUDART_URL"
    printf '%s  %s\n' "$CUDA_CUDART_SHA256" "$cudart_zip" | sha256sum -c -
    [ -f "$nvrtc_zip" ] || curl -fL --retry 3 -o "$nvrtc_zip" "$CUDA_NVRTC_URL"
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

    cp -Rf "$cudart_dir/include/"* "$cuda_home/include/"
    cp -Rf "$nvrtc_dir/include/"* "$cuda_home/include/"
    cp -f "$cudart_dir/lib/x64/cuda.lib" "$cuda_home/lib/x64/"
    cp -f "$nvrtc_dir/lib/x64/nvrtc.lib" "$cuda_home/lib/x64/"
    find "$nvrtc_dir/bin" -maxdepth 2 -type f -iname 'nvrtc*.dll' \
         ! -iname '*.alt.dll' -exec cp -f {} "$cuda_home/bin/" \;
    if [ -f "$nvrtc_dir/LICENSE" ]; then
        cp -f "$nvrtc_dir/LICENSE" "$cuda_home/LICENSE-NVIDIA-NVRTC.txt"
    fi
}

setup_cuda
ls "$cuda_home/bin/"nvrtc*.dll >/dev/null 2>&1 \
    || error "no nvrtc*.dll found in $cuda_home/bin"
cuda_home_win=$(cygpath -m "$cuda_home")
export CUDA_HOME="$cuda_home_win" CUDA_PATH="$cuda_home_win"
sys_prefix=${MINGW_PREFIX:-/ucrt64}
if [ "${CCACHE_DISABLE:-0}" != 1 ] && command -v ccache >/dev/null 2>&1 \
    && [ -d "$sys_prefix/lib/ccache/bin" ]; then
    export PATH="$sys_prefix/lib/ccache/bin:$PATH"
fi

# PE/COFF has no ELF semantic interposition, so omit -fno-semantic-interposition
# (which can trigger target warnings on MinGW GCC) and use -O3 + section GC.
base_cflags="${CFLAGS:--O3 -pipe}"
export CFLAGS="$base_cflags -ffunction-sections -fdata-sections"
export CXXFLAGS="${CXXFLAGS:-$base_cflags} -ffunction-sections -fdata-sections"

# Export CC_LD/CXX_LD alongside -fuse-ld=lld so Meson's LLVMDynamicLinker probes
# linker flags (such as --allow-shlib-undefined, unsupported by MinGW ld.lld)
# against ld.lld rather than falling back to GNU ld.bfd during feature detection.
win_ldflags="-Wl,--gc-sections"
if [[ "${LDFLAGS:-}" != *-fuse-ld=* && -z "${CC_LD:-}" && -z "${CXX_LD:-}" ]] \
    && command -v ld.lld >/dev/null 2>&1; then
    lld_probe="$work/lld-probe.exe"
    lld_dll_probe="$work/lld-probe.dll"
    if printf 'int main(void){return 0;}\n' \
        | gcc -x c - -fuse-ld=lld -Wl,--gc-sections -o "$lld_probe" >/dev/null 2>&1 \
        && printf 'int f(void){return 0;}\n' \
        | gcc -x c - -shared -fuse-ld=lld -Wl,--gc-sections -o "$lld_dll_probe" >/dev/null 2>&1; then
        win_ldflags="-fuse-ld=lld $win_ldflags"
        export CC_LD=lld CXX_LD=lld
        msg "Using lld linker (CC_LD=lld, -fuse-ld=lld)"
    fi
    rm -f "$lld_probe" "$lld_dll_probe"
fi
export LDFLAGS="${LDFLAGS:+$LDFLAGS }$win_ldflags"

# ---------------------------------------------------------------------------
# Pinned sources, straight from the PKGBUILD
# ---------------------------------------------------------------------------
# shellcheck source=../../PKGBUILD
source "$root/PKGBUILD"

clone_pinned() {
    local url=$1 commit=$2 dir=$3 full=${4:-0} sparse_ffmpeg=${5:-0}
    if [ ! -d "$dir/.git" ]; then
        msg "Cloning $dir @ ${commit:0:12}"
        git init -q "$dir"
        git -C "$dir" remote add origin "$url"
        if [ "$sparse_ffmpeg" = 1 ]; then
            git -C "$dir" sparse-checkout set --no-cone '/*' '!tests/ref/fate'
        fi
    fi
    if ! git -C "$dir" cat-file -e "${commit}^{commit}" 2>/dev/null; then
        if [ "$full" = 1 ]; then
            git -C "$dir" fetch -q origin
            git -C "$dir" fetch -q origin "$commit" 2>/dev/null || true
        elif [ "$sparse_ffmpeg" = 1 ]; then
            git -C "$dir" fetch -q --depth=1 --filter=blob:none origin "$commit" 2>/dev/null \
                || git -C "$dir" fetch -q --filter=blob:none origin
        else
            git -C "$dir" fetch -q --depth=1 origin "$commit" 2>/dev/null \
                || git -C "$dir" fetch -q origin
        fi
    fi
    git -C "$dir" checkout -q --force --detach "$commit"
    [ "$(git -C "$dir" rev-parse HEAD)" = "$commit" ] \
        || error "checkout of $commit failed in $dir"
}

# shellcheck disable=SC2154
clone_pinned "https://github.com/mpv-player/mpv.git" "$_mpvcommit" "$srcdir/mpv" 0
# shellcheck disable=SC2154
clone_pinned "https://code.videolan.org/videolan/libplacebo.git" "$_lpcommit" "$srcdir/libplacebo" 0
# shellcheck disable=SC2154
clone_pinned "https://github.com/FFmpeg/nv-codec-headers.git" "$_nvcodecheaders" "$srcdir/nv-codec-headers" 0
# Full fetch for small libplacebo submodules so gitlink checkout always succeeds.
# shellcheck disable=SC2154
clone_pinned "https://github.com/Dav1dde/glad.git" "$_gladcommit" "$srcdir/glad" 1
# shellcheck disable=SC2154
clone_pinned "https://github.com/fastfloat/fast_float.git" "$_fastfloatcommit" "$srcdir/fast_float" 1
# shellcheck disable=SC2154
clone_pinned "https://github.com/KhronosGroup/Vulkan-Headers.git" "$_vkheaderscommit" "$srcdir/Vulkan-Headers" 1
# Blobless sparse checkout skips ~1.5 GB of FATE reference blobs on NTFS.
# shellcheck disable=SC2154
clone_pinned "https://github.com/FFmpeg/FFmpeg.git" "$_ffmpegcommit" "$srcdir/FFmpeg" 0 1

# ---------------------------------------------------------------------------
# Prepare mpv + libplacebo submodules
# ---------------------------------------------------------------------------
git -C "$srcdir/mpv" reset --hard -q HEAD
git -C "$srcdir/mpv" clean -fdq -e build
msg "Applying vfx-filters.patch to mpv"
patch -d "$srcdir/mpv" -Np1 -F0 -i "$root/vfx-filters.patch"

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
    -Db_ndebug=true \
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

sed -i 's/^Libs:.*/& -lstdc++/' "$prefix/lib/pkgconfig/libplacebo.pc"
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

# shellcheck disable=SC2154
msg "Building FFmpeg (static, ${_ffmpegver} @ ${_ffmpegcommit:0:8})"
(
    cd "$srcdir/FFmpeg"
    # Playback-safe prune matching PKGBUILD (libpostproc was removed in FFmpeg 8+).
    ./configure \
        --prefix="$prefix" \
        --disable-shared \
        --enable-static \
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
        --pkg-config-flags=--static \
        --extra-cflags="-fno-lto -O3 -ffunction-sections -fdata-sections -I$prefix_win/include" \
        --extra-ldflags="-L$prefix_win/lib $win_ldflags" \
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
MSYS2_ARG_CONV_EXCL="--prefix=" meson setup "$srcdir/mpv/build" "$srcdir/mpv" \
    --prefix=/ \
    --buildtype=plain \
    -Db_ndebug=true \
    --wrap-mode=nodownload \
    -Dlibmpv=true \
    -Dlibavdevice=disabled \
    -Dvfx=enabled \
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
# Verify self-contained linkage & exports (no SIGPIPE inversion!)
# ---------------------------------------------------------------------------
for bin in "$srcdir/mpv/build/mpv.exe" "$srcdir/mpv/build/libmpv-2.dll"; do
    [ -f "$bin" ] || error "missing build artifact: $bin"
    obj_out=$(objdump -p "$bin")
    if grep -Eqi 'DLL Name:.*(avcodec|avdevice|avfilter|avformat|avutil|swscale|swresample|placebo)' <<<"$obj_out"; then
        printf '%s\n' "$obj_out" | grep -Ei 'DLL Name:' >&2
        error "$bin links shared FFmpeg or libplacebo"
    fi
done

libmpv_exports=$(objdump -p "$srcdir/mpv/build/libmpv-2.dll")
grep -q 'mpv_client_api_version' <<<"$libmpv_exports" \
    || error "libmpv-2.dll does not export mpv_client_api_version"

cp -f "$srcdir/mpv/build/mpv.exe" "$stage/"
if [ -f "$srcdir/mpv/build/mpv.com" ]; then
    cp -f "$srcdir/mpv/build/mpv.com" "$stage/"
fi
cp -f "$srcdir/mpv/build/libmpv-2.dll" "$stage/"
strip --strip-unneeded "$stage/libmpv-2.dll"
strip "$stage/mpv.exe"
[ -f "$stage/mpv.com" ] && strip "$stage/mpv.com"

find "$cuda_home/bin" -maxdepth 2 -type f -iname 'nvrtc*.dll' \
     ! -iname '*.alt.dll' -exec cp -f {} "$stage/" \;
if [ -f "$cuda_home/LICENSE-NVIDIA-NVRTC.txt" ]; then
    cp -f "$cuda_home/LICENSE-NVIDIA-NVRTC.txt" "$stage/"
fi

# Bundle MSYS2 runtime DLLs required by mpv.exe / libmpv-2.dll, explicitly
# excluding system/driver loaders such as vulkan-1.dll (must come from System32).
python3 - "$stage" "$sys_prefix/bin" <<'PY'
import os, re, shutil, subprocess, sys

stage_dir, msys_bin = sys.argv[1], sys.argv[2]
FORBIDDEN = {"vulkan-1.dll", "nvcuda.dll", "d3d11.dll", "dxgi.dll", "opengl32.dll"}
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
        if name.lower() in FORBIDDEN:
            continue
        src = os.path.join(msys_bin, name)
        if not os.path.isfile(src):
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

[ ! -f "$stage/vulkan-1.dll" ] \
    || error "vulkan-1.dll must not be bundled (shadows NVIDIA System32 Vulkan loader)"

mkdir -p "$stage/portable_config/scripts" "$stage/portable_config/shaders"
cp -f "$root/ai.conf" "$stage/portable_config/ai.conf"
cp -f "$root/input.conf" "$stage/portable_config/input.conf"
cp -f "$root/scripts/vfg-sync.lua" "$root/scripts/nr-toggle.lua" "$root/scripts/beam-sim.lua" \
    "$stage/portable_config/scripts/"
cp -f "$root/shaders/crt-beam-sim.glsl" "$stage/portable_config/shaders/"
cp -f "$root/packaging/win/mpv-ai.cmd" "$stage/mpv-ai.cmd"
cp -f "$root/README.md" "$root/LICENSE.md" "$stage/"

# Use PKGBUILD's pinned pkgver so shallow tagless clones never degrade to a raw SHA.
# shellcheck disable=SC2154
zip_name="${pkgname}-${pkgver}-${pkgrel}-win64.zip"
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
