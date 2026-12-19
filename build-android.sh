#!/usr/bin/env bash
# Builds a self-contained libmpv.so for Android with the NDK toolchain.
#
# Usage:
#   ./build-android.sh [arm64-v8a|x86_64]
#
# Environment variables:
#   ANDROID_NDK_HOME   Android NDK path (falls back to ANDROID_NDK_ROOT or $ANDROID_HOME/ndk/*)
#   ANDROID_API        Minimum Android API level (default: 26)
#
# Output:
#   vendor/mobile/android-<abi>/lib/libmpv.so
#   vendor/mobile/android-<abi>/include/mpv/*.h
#
# Every third-party dependency (FFmpeg, libass, freetype, libplacebo, ...) is
# linked statically, so the only DT_NEEDED entries are Android system libraries.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="$PROJECT_ROOT/vendor"
ABI_ARG="${1:-arm64-v8a}"
ANDROID_API="${ANDROID_API:-26}"

case "$ABI_ARG" in
    arm64-v8a|arm64|aarch64)
        ANDROID_ABI="arm64-v8a"
        ARCH="aarch64"
        FFMPEG_ARCH="aarch64"
        TRIPLE="aarch64-linux-android"
        CLANG_TARGET="aarch64-linux-android${ANDROID_API}"
        MESON_CPU_FAMILY="aarch64"
        MESON_CPU="aarch64"
        ELF_MACHINE="AArch64"
        ;;
    x86_64|amd64)
        ANDROID_ABI="x86_64"
        ARCH="x86_64"
        FFMPEG_ARCH="x86_64"
        TRIPLE="x86_64-linux-android"
        CLANG_TARGET="x86_64-linux-android${ANDROID_API}"
        MESON_CPU_FAMILY="x86_64"
        MESON_CPU="x86_64"
        ELF_MACHINE="Advanced Micro Devices X86-64"
        ;;
    *)
        echo "Unsupported Android ABI: $ABI_ARG (want arm64-v8a/arm64 or x86_64/amd64)" >&2
        exit 1
        ;;
esac

if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
    if [[ -n "${ANDROID_NDK_ROOT:-}" ]]; then
        ANDROID_NDK_HOME="$ANDROID_NDK_ROOT"
    elif [[ -n "${ANDROID_HOME:-}" && -d "$ANDROID_HOME/ndk" ]]; then
        ANDROID_NDK_HOME="$(find "$ANDROID_HOME/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)"
    fi
fi
if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME" ]]; then
    echo "Android NDK not found. Set ANDROID_NDK_HOME to an NDK installation." >&2
    exit 1
fi
export ANDROID_NDK_HOME

case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) HOST_TAG="linux-x86_64" ;;
    Darwin-arm64|Darwin-x86_64) HOST_TAG="darwin-x86_64" ;;
    *)
        echo "Unsupported build host $(uname -s)-$(uname -m) for the Android NDK" >&2
        exit 1
        ;;
esac

TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG"
if [[ ! -d "$TOOLCHAIN" ]]; then
    echo "NDK LLVM toolchain not found at $TOOLCHAIN" >&2
    exit 1
fi
SYSROOT="$TOOLCHAIN/sysroot"

if [[ ! -d "$VENDOR_DIR/mpv" ]]; then
    echo "Missing mpv source: $VENDOR_DIR/mpv" >&2
    echo "Run: ./download.sh" >&2
    exit 1
fi

for tool in meson ninja pkg-config cmake curl git tar make; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "$tool not found in PATH" >&2
        exit 1
    fi
done

MOBILE_PLATFORM=android
MOBILE_SRC_DIR="$VENDOR_DIR/mobile/src"
MOBILE_BUILD_DIR="$VENDOR_DIR/mobile/android-$ANDROID_ABI/build"
MOBILE_PREFIX="$VENDOR_DIR/mobile/android-$ANDROID_ABI/prefix"
MOBILE_OUT_DIR="$VENDOR_DIR/mobile/android-$ANDROID_ABI"
MOBILE_JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"

rm -rf "$MOBILE_BUILD_DIR" "$MOBILE_PREFIX"
mkdir -p "$MOBILE_SRC_DIR" "$MOBILE_BUILD_DIR" "$MOBILE_PREFIX" "$MOBILE_BUILD_DIR/bin"

export CC="$TOOLCHAIN/bin/${CLANG_TARGET}-clang"
export CXX="$TOOLCHAIN/bin/${CLANG_TARGET}-clang++"
export AR="$TOOLCHAIN/bin/llvm-ar"
export RANLIB="$TOOLCHAIN/bin/llvm-ranlib"
export NM="$TOOLCHAIN/bin/llvm-nm"
export STRIP="$TOOLCHAIN/bin/llvm-strip"
export READELF="$TOOLCHAIN/bin/llvm-readelf"
export CFLAGS="-O2 -fPIC -I$MOBILE_PREFIX/include"
export CXXFLAGS="$CFLAGS"
export CPPFLAGS="-I$MOBILE_PREFIX/include"
export LDFLAGS="-L$MOBILE_PREFIX/lib -Wl,-z,max-page-size=16384"
export PKG_CONFIG_LIBDIR="$MOBILE_PREFIX/lib/pkgconfig"
export PKG_CONFIG_PATH=""
export PKG_CONFIG="pkg-config"

MOBILE_PKG_CONFIG="$MOBILE_BUILD_DIR/bin/pkg-config-static"
source "$PROJECT_ROOT/mobile-deps.sh"
mobile_write_pkg_config_wrapper "$MOBILE_PKG_CONFIG"

MOBILE_MESON_CROSS_FILE="$MOBILE_BUILD_DIR/android-cross.ini"
cat > "$MOBILE_MESON_CROSS_FILE" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$AR'
strip = '$STRIP'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-O2', '-fPIC', '-I$MOBILE_PREFIX/include']
cpp_args = ['-O2', '-fPIC', '-I$MOBILE_PREFIX/include']
c_link_args = ['-L$MOBILE_PREFIX/lib', '-Wl,-z,max-page-size=16384']
cpp_link_args = ['-L$MOBILE_PREFIX/lib', '-Wl,-z,max-page-size=16384']

[properties]
needs_exe_wrapper = true

[host_machine]
system = 'android'
cpu_family = '$MESON_CPU_FAMILY'
cpu = '$MESON_CPU'
endian = 'little'
EOF

MOBILE_MPV_CROSS_FILE="$MOBILE_BUILD_DIR/mpv-android-cross.ini"
sed "s|pkg-config = 'pkg-config'|pkg-config = '$MOBILE_PKG_CONFIG'|" \
    "$MOBILE_MESON_CROSS_FILE" > "$MOBILE_MPV_CROSS_FILE"

MOBILE_AUTOTOOLS_HOST_ARGS=(--host="$TRIPLE")
MOBILE_CMAKE_TOOLCHAIN_ARGS=(
    -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake"
    -DANDROID_ABI="$ANDROID_ABI"
    -DANDROID_PLATFORM="android-$ANDROID_API"
    -DANDROID_STL=c++_static
)

echo "Building libmpv for Android/$ANDROID_ABI (API $ANDROID_API)"
echo "  NDK:      $ANDROID_NDK_HOME"
echo "  work dir: $MOBILE_OUT_DIR"
echo "  jobs:     $MOBILE_JOBS"

if [ "$ANDROID_API" -lt 28 ]; then
    mobile_build_iconv
fi

mobile_build_common_deps

mobile_build_ffmpeg android "$FFMPEG_ARCH" \
    --enable-jni \
    --enable-mediacodec \
    --disable-vulkan

echo "==> Building libmpv"
meson setup "$MOBILE_BUILD_DIR/mpv" "$VENDOR_DIR/mpv" \
    --cross-file "$MOBILE_MPV_CROSS_FILE" \
    --prefix="$MOBILE_PREFIX" \
    --libdir=lib \
    --buildtype=release \
    --default-library=shared \
    -Dlibmpv=true \
    -Dcplayer=false \
    -Dbuild-date=false \
    -Dtests=false \
    -Dlua=disabled \
    -Djavascript=disabled \
    -Drubberband=disabled \
    -Dvapoursynth=disabled \
    -Dlibarchive=disabled \
    -Dlibbluray=disabled \
    -Ddvdnav=disabled \
    -Ddvda=disabled \
    -Ddvbin=disabled \
    -Dcdda=disabled \
    -Djpeg=disabled \
    -Dlibcurl=disabled \
    -Dsubrandr=disabled \
    -Duchardet=enabled \
    -Dzimg=enabled \
    -Diconv=enabled \
    -Dzlib=enabled \
    -Dlcms2=enabled \
    -Dgl=enabled \
    -Degl=disabled \
    -Degl-android=enabled \
    -Dplain-gl=enabled \
    -Dandroid-media-ndk=enabled \
    -Dopensles=enabled \
    -Dvulkan=disabled \
    -Dwayland=disabled \
    -Dx11=disabled \
    -Dxv=disabled \
    -Ddrm=disabled \
    -Dgbm=disabled \
    -Dvaapi=disabled \
    -Dvaapi-drm=disabled \
    -Dvaapi-wayland=disabled \
    -Dvaapi-x11=disabled \
    -Dvaapi-win32=disabled \
    -Dvdpau=disabled \
    -Dvdpau-gl-x11=disabled \
    -Dcuda-hwaccel=disabled \
    -Dcuda-interop=disabled \
    -Dcaca=disabled \
    -Dsixel=disabled \
    -Dshaderc=disabled \
    -Dspirv-cross=disabled \
    -Dlibavdevice=disabled \
    -Dcplugins=disabled \
    -Dalsa=disabled \
    -Dpulse=disabled \
    -Dpipewire=disabled \
    -Djack=disabled \
    -Dopenal=disabled \
    -Doss-audio=disabled \
    -Dsndio=disabled \
    -Dsdl2-audio=disabled \
    -Dsdl2-video=disabled \
    -Dsdl2-gamepad=disabled \
    -Degl-drm=disabled \
    -Degl-wayland=disabled \
    -Degl-x11=disabled \
    -Dgl-x11=disabled \
    -Ddmabuf-wayland=disabled \
    -Dd3d11=disabled \
    -Ddirect3d=disabled \
    -Dhtml-build=disabled \
    -Dmanpage-build=disabled \
    -Dpdf-build=disabled \
    -Dc_link_args="['-L$MOBILE_PREFIX/lib','-Wl,-z,max-page-size=16384','-lc++_static','-lc++abi','-Wl,--gc-sections','-Wl,--undefined=av_jni_set_java_vm','-Wl,--export-dynamic-symbol=av_jni_set_java_vm','-landroid','-lEGL','-lGLESv2','-lGLESv3','-lOpenSLES','-lmediandk','-llog','-lz','-lm','-ldl']"

meson compile -C "$MOBILE_BUILD_DIR/mpv" -j "$MOBILE_JOBS"
meson install -C "$MOBILE_BUILD_DIR/mpv"

BUILT_SO="$(find "$MOBILE_PREFIX/lib" -maxdepth 1 -name 'libmpv.so*' -type f | head -n 1)"
if [ -z "$BUILT_SO" ]; then
    echo "libmpv.so not found in $MOBILE_PREFIX/lib" >&2
    exit 1
fi

rm -rf "$MOBILE_OUT_DIR/lib" "$MOBILE_OUT_DIR/include"
mkdir -p "$MOBILE_OUT_DIR/lib" "$MOBILE_OUT_DIR/include"
cp "$BUILT_SO" "$MOBILE_OUT_DIR/lib/libmpv.so"
chmod 755 "$MOBILE_OUT_DIR/lib/libmpv.so"
"$STRIP" --strip-unneeded "$MOBILE_OUT_DIR/lib/libmpv.so"
cp -R "$MOBILE_PREFIX/include/mpv" "$MOBILE_OUT_DIR/include/"

echo "==> Verifying libmpv.so"
if ! "$READELF" -h "$MOBILE_OUT_DIR/lib/libmpv.so" | grep -q "$ELF_MACHINE"; then
    echo "Unexpected ELF machine in $MOBILE_OUT_DIR/lib/libmpv.so" >&2
    exit 1
fi
# awk consumes the whole symbol table; grep -q would exit early, kill nm with
# SIGPIPE, and trip pipefail even when the symbol is present.
if ! "$NM" -D --defined-only "$MOBILE_OUT_DIR/lib/libmpv.so" \
    | awk '$NF == "mpv_create" { found = 1 } END { exit !found }'; then
    echo "mpv_create is not exported from $MOBILE_OUT_DIR/lib/libmpv.so" >&2
    exit 1
fi

echo "==> SHA-256:"
sha256sum "$MOBILE_OUT_DIR/lib/libmpv.so" 2>/dev/null || shasum -a 256 "$MOBILE_OUT_DIR/lib/libmpv.so"
echo "Done: $MOBILE_OUT_DIR/lib/libmpv.so"
