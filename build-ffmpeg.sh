#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="$PROJECT_ROOT/vendor"

FFMPEG_DIR="$VENDOR_DIR/ffmpeg"
FFMPEG_TARBALL="$VENDOR_DIR/ffmpeg-n8.1.tar.gz"

DAV1D_DIR="$VENDOR_DIR/dav1d"
DAV1D_TARBALL="$VENDOR_DIR/dav1d-1.5.3.tar.gz"

MINGW_PREFIX="${MINGW_PREFIX:-/mingw64}"

BUILD_OS="$(uname -s)"
BUILD_MACHINE="$(uname -m)"
BUILD_TARGET_MACHINE="${MPV_TARGET_ARCH:-$BUILD_MACHINE}"

case "$BUILD_TARGET_MACHINE" in
    arm64)
        DEFAULT_FFMPEG_ARCH="aarch64"
        ;;
    *)
        DEFAULT_FFMPEG_ARCH="$BUILD_TARGET_MACHINE"
        ;;
esac

FFMPEG_ARCH="${FFMPEG_ARCH:-$DEFAULT_FFMPEG_ARCH}"

if [[ "$BUILD_OS" == MINGW* || "$BUILD_OS" == MSYS* || "$BUILD_OS" == CYGWIN* ]]; then
    DEFAULT_FFMPEG_BUILD_NAME="$(basename "$MINGW_PREFIX")"
elif [ "$BUILD_OS" = "Darwin" ]; then
    DEFAULT_FFMPEG_BUILD_NAME="macos-$BUILD_TARGET_MACHINE"
else
    DEFAULT_FFMPEG_BUILD_NAME="linux-$FFMPEG_ARCH"
fi

FFMPEG_BUILD_NAME="${FFMPEG_BUILD_NAME:-$DEFAULT_FFMPEG_BUILD_NAME}"
FFMPEG_PREFIX="${FFMPEG_PREFIX:-$VENDOR_DIR/ffmpeg-build/$FFMPEG_BUILD_NAME}"
DAV1D_PREFIX="${DAV1D_PREFIX:-$FFMPEG_PREFIX}"

FFMPEG_JOBS="${FFMPEG_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"
FFMPEG_CC="${FFMPEG_CC:-cc}"
FFMPEG_CXX="${FFMPEG_CXX:-c++}"

DAV1D_CROSS_FILE=""
FFMPEG_ENABLE_CROSS_COMPILE="0"

FFMPEG_SOURCE_URL="https://github.com/FFmpeg/FFmpeg/archive/refs/tags/n8.1.tar.gz"
DAV1D_SOURCE_URL="https://github.com/videolan/dav1d/archive/refs/tags/1.5.3.tar.gz"

echo "Build environment:"
echo "  bash version: ${BASH_VERSION:-unknown}"
echo "  build os: $BUILD_OS"
echo "  build machine: $BUILD_MACHINE"
echo "  target machine: $BUILD_TARGET_MACHINE"
echo "  ffmpeg arch: $FFMPEG_ARCH"
echo "  ffmpeg build name: $FFMPEG_BUILD_NAME"
echo "  ffmpeg prefix: $FFMPEG_PREFIX"

TARGET_OS="linux"
STRIP_PATTERN="*.so*"

if [[ "$BUILD_OS" == MINGW* || "$BUILD_OS" == MSYS* || "$BUILD_OS" == CYGWIN* ]]; then
    TARGET_OS="mingw32"
    STRIP_PATTERN="*.dll"

    if [ ! -d "$MINGW_PREFIX" ]; then
        echo "Missing mingw prefix: $MINGW_PREFIX" >&2
        echo "Run this script under MSYS2 MINGW64 environment." >&2
        exit 1
    fi

    export PATH="$MINGW_PREFIX/bin:$PATH"
    export PKG_CONFIG="${PKG_CONFIG:-$MINGW_PREFIX/bin/pkg-config}"

    PKG_CONFIG_SYSTEM_PATH="$MINGW_PREFIX/lib/pkgconfig:$MINGW_PREFIX/share/pkgconfig"
    export PKG_CONFIG_PATH="$PKG_CONFIG_SYSTEM_PATH:${PKG_CONFIG_PATH:-}"
    export PKG_CONFIG_LIBDIR="$PKG_CONFIG_SYSTEM_PATH"
else
    export PKG_CONFIG="${PKG_CONFIG:-pkg-config}"

    PKG_CONFIG_SYSTEM_PATH="/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig"
    export PKG_CONFIG_PATH="$PKG_CONFIG_SYSTEM_PATH:${PKG_CONFIG_PATH:-}"
fi

if [ "$BUILD_OS" = "Darwin" ]; then
    TARGET_OS="darwin"
    STRIP_PATTERN="*.dylib"

    VCPKG_INSTALLED_DIR="${VCPKG_INSTALLED_DIR:-$PROJECT_ROOT/vcpkg_installed}"

    if [ -z "${VCPKG_TARGET_TRIPLET:-}" ]; then
        case "$BUILD_TARGET_MACHINE" in
            arm64)
                VCPKG_TARGET_TRIPLET="arm64-osx-mp"
                ;;
            x86_64)
                VCPKG_TARGET_TRIPLET="x64-osx-mp"
                ;;
            *)
                echo "Unsupported macOS target architecture: $BUILD_TARGET_MACHINE" >&2
                exit 1
                ;;
        esac
    fi

    VCPKG_PREFIX="$VCPKG_INSTALLED_DIR/$VCPKG_TARGET_TRIPLET"

    if [ -d "$VCPKG_PREFIX" ]; then
        PKG_CONFIG_SYSTEM_PATH="$VCPKG_PREFIX/lib/pkgconfig:$VCPKG_PREFIX/share/pkgconfig:$PKG_CONFIG_SYSTEM_PATH"
        export PKG_CONFIG_PATH="$PKG_CONFIG_SYSTEM_PATH:${PKG_CONFIG_PATH:-}"
        export PKG_CONFIG_LIBDIR="$PKG_CONFIG_SYSTEM_PATH"
    fi

    if [ -z "${MACOSX_DEPLOYMENT_TARGET:-}" ]; then
        export MACOSX_DEPLOYMENT_TARGET="13.0"
    fi

    MIN_OS_FLAG="-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
    ARCH_FLAG="-arch ${BUILD_TARGET_MACHINE}"

    export CFLAGS="$ARCH_FLAG $MIN_OS_FLAG ${CFLAGS:-}"
    export CXXFLAGS="$ARCH_FLAG $MIN_OS_FLAG ${CXXFLAGS:-}"
    export LDFLAGS="$ARCH_FLAG $MIN_OS_FLAG ${LDFLAGS:-}"

    if [ "$BUILD_TARGET_MACHINE" != "$BUILD_MACHINE" ]; then
        case "$BUILD_TARGET_MACHINE" in
            arm64)
                MESON_CPU_FAMILY="aarch64"
                ;;
            x86_64)
                MESON_CPU_FAMILY="x86_64"
                ;;
            *)
                echo "Unsupported macOS cross target architecture: $BUILD_TARGET_MACHINE" >&2
                exit 1
                ;;
        esac

        CROSS_FILE="$VENDOR_DIR/meson-ffmpeg-cross-${BUILD_TARGET_MACHINE}.ini"

        cat > "$CROSS_FILE" <<EOF
[binaries]
c = '$FFMPEG_CC'
cpp = '$FFMPEG_CXX'
ar = 'ar'
strip = 'strip'
pkg-config = '$PKG_CONFIG'

[host_machine]
system = 'darwin'
cpu_family = '${MESON_CPU_FAMILY}'
cpu = '${BUILD_TARGET_MACHINE}'
endian = 'little'

[properties]
needs_exe_wrapper = true
EOF

        DAV1D_CROSS_FILE="$CROSS_FILE"
        FFMPEG_ENABLE_CROSS_COMPILE="1"
    fi
fi

echo "Resolved build configuration:"
echo "  target os: $TARGET_OS"
echo "  strip pattern: $STRIP_PATTERN"
echo "  pkg-config: $PKG_CONFIG"
echo "  pkg-config path: ${PKG_CONFIG_PATH:-}"
echo "  pkg-config libdir: ${PKG_CONFIG_LIBDIR:-}"
echo "  dav1d cross file: ${DAV1D_CROSS_FILE:-none}"
echo "  ffmpeg cross compile: $FFMPEG_ENABLE_CROSS_COMPILE"

for tool in curl tar make meson ninja pkg-config strip "$FFMPEG_CC" "$FFMPEG_CXX"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "$tool not found in PATH" >&2
        exit 1
    fi
done

if [ "$TARGET_OS" = "linux" ] && ! "$PKG_CONFIG" --exists gnutls; then
    echo "GnuTLS development files are required for HTTPS support (Ubuntu/Debian: libgnutls28-dev)" >&2
    exit 1
fi

rm -rf "$FFMPEG_PREFIX"
mkdir -p "$FFMPEG_PREFIX"

rm -rf "$DAV1D_DIR"
mkdir -p "$DAV1D_DIR"

curl --fail --location --retry 3 --retry-delay 2 --output "$DAV1D_TARBALL" "$DAV1D_SOURCE_URL"
tar -zxf "$DAV1D_TARBALL" -C "$DAV1D_DIR" --strip-components=1

echo "Building dav1d static library with prefix=$DAV1D_PREFIX"

DAV1D_MESON_SETUP_ARGS=(
    "$DAV1D_DIR/buildout"
    "$DAV1D_DIR"
    --buildtype=release
    --default-library=static
    --prefix="$DAV1D_PREFIX"
    --libdir=lib
    -Db_staticpic=true
    -Denable_tools=false
    -Denable_tests=false
)

if [ -n "$DAV1D_CROSS_FILE" ]; then
    DAV1D_MESON_SETUP_ARGS+=(--cross-file "$DAV1D_CROSS_FILE")
fi

CC="$FFMPEG_CC" CXX="$FFMPEG_CXX" meson setup "${DAV1D_MESON_SETUP_ARGS[@]}"
meson compile -C "$DAV1D_DIR/buildout" -j "$FFMPEG_JOBS"
meson install -C "$DAV1D_DIR/buildout"

export PKG_CONFIG_PATH="$DAV1D_PREFIX/lib/pkgconfig:$PKG_CONFIG_SYSTEM_PATH:${PKG_CONFIG_PATH:-}"

if [[ "$TARGET_OS" == "mingw32" ]]; then
    export PKG_CONFIG_LIBDIR="$DAV1D_PREFIX/lib/pkgconfig:$PKG_CONFIG_SYSTEM_PATH"
fi

echo "Verifying dav1d pkg-config registration..."
echo "  PKG_CONFIG_PATH=$PKG_CONFIG_PATH"
echo "  PKG_CONFIG_LIBDIR=${PKG_CONFIG_LIBDIR:-}"

if ! "$PKG_CONFIG" --exists dav1d; then
    echo "dav1d pkg-config file not found after source build" >&2
    echo "Searching for dav1d.pc under $DAV1D_PREFIX:" >&2
    find "$DAV1D_PREFIX" -name "dav1d.pc" -print >&2 || true
    exit 1
fi

rm -rf "$FFMPEG_DIR"
mkdir -p "$FFMPEG_DIR"

curl --fail --location --retry 3 --retry-delay 2 --output "$FFMPEG_TARBALL" "$FFMPEG_SOURCE_URL"
tar -zxf "$FFMPEG_TARBALL" -C "$FFMPEG_DIR" --strip-components=1

# FFmpeg n8.1 libavfilter/vsrc_gfxcapture_winrt.cpp uses
# std::system_error without including <system_error>; clang
# (CLANGARM64, libc++) rejects it while libstdc++ compiles by luck.
# Add the missing include to the downloaded source when absent.
GFXCAPTURE_SRC="$FFMPEG_DIR/libavfilter/vsrc_gfxcapture_winrt.cpp"
if [ -f "$GFXCAPTURE_SRC" ] && ! grep -q "#include <system_error>" "$GFXCAPTURE_SRC"; then
    awk 'NR==1{print "#include <system_error>"} {print}' "$GFXCAPTURE_SRC" > "$GFXCAPTURE_SRC.tmp"
    mv "$GFXCAPTURE_SRC.tmp" "$GFXCAPTURE_SRC"
fi
pushd "$FFMPEG_DIR" >/dev/null

CONFIGURE_ARGS=(
    --prefix="$FFMPEG_PREFIX"
    --target-os="$TARGET_OS"
    --arch="$FFMPEG_ARCH"
    --cc="$FFMPEG_CC"
    --cxx="$FFMPEG_CXX"
    --pkg-config="$PKG_CONFIG"
    --pkg-config-flags=--static
    --enable-shared
    --enable-small
    --disable-static
    --disable-debug
    --disable-doc
    --disable-programs
    --disable-openssl
    --disable-encoders
    --enable-encoder=mjpeg
    --disable-muxers
    --enable-gpl
    --enable-libass
    --enable-libdav1d
    --enable-libopus
    --enable-librubberband
    --enable-bzlib
    --enable-lzma
    --enable-zlib
)

if [ "$TARGET_OS" = "linux" ]; then
    CONFIGURE_ARGS+=(
        --enable-gnutls
    )
fi

if [ "$FFMPEG_ENABLE_CROSS_COMPILE" = "1" ]; then
    CONFIGURE_ARGS+=(
        --enable-cross-compile
        --host-cc=cc
    )
fi

if [ "$TARGET_OS" != "mingw32" ]; then
    CONFIGURE_ARGS+=(
        --enable-pic
    )
fi

if [ "$TARGET_OS" = "mingw32" ]; then
    VULKAN_HEADERS_PREFIX="$(bash "$PROJECT_ROOT/install-vulkan-headers.sh")"
    export CFLAGS="-I$VULKAN_HEADERS_PREFIX/include ${CFLAGS:-}"
    export CXXFLAGS="-I$VULKAN_HEADERS_PREFIX/include ${CXXFLAGS:-}"
fi

echo "Configuring FFmpeg with prefix=$FFMPEG_PREFIX"
echo "FFmpeg configure args:"
printf '  %q\n' "${CONFIGURE_ARGS[@]}"

if ! ./configure "${CONFIGURE_ARGS[@]}"; then
    if [ -f ffbuild/config.log ]; then
        echo "==== ffbuild/config.log ====" >&2
        cat ffbuild/config.log >&2
        echo "==== end ffbuild/config.log ====" >&2
    fi
    exit 1
fi

echo "Building FFmpeg with jobs=$FFMPEG_JOBS"
make -j"$FFMPEG_JOBS"
make install

echo "Stripping FFmpeg runtime libraries..."
find "$FFMPEG_PREFIX" -name "$STRIP_PATTERN" -type f -exec strip --strip-unneeded {} + 2>/dev/null || true

popd >/dev/null

if [ "$TARGET_OS" = "linux" ]; then
    bash "$PROJECT_ROOT/check-ffmpeg-https.sh" "$FFMPEG_PREFIX"
fi

echo "FFmpeg build output ready in: $FFMPEG_PREFIX"
