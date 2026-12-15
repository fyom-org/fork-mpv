#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="$PROJECT_ROOT/vendor"
MPV_DIR="$VENDOR_DIR/mpv"
BUILD_DIR="$MPV_DIR/buildout"
BUILD_MACHINE="$(uname -m)"
case "$BUILD_MACHINE" in
    arm64) FFMPEG_BUILD_ARCH="aarch64" ;;
    *) FFMPEG_BUILD_ARCH="$BUILD_MACHINE" ;;
esac
FFMPEG_BUILD_NAME="${FFMPEG_BUILD_NAME:-linux-$FFMPEG_BUILD_ARCH}"
FFMPEG_PREFIX="${FFMPEG_PREFIX:-$PROJECT_ROOT/vendor/ffmpeg-build/$FFMPEG_BUILD_NAME}"

if [ ! -d "$MPV_DIR" ]; then
    echo "Missing mpv source: $MPV_DIR"
    echo "Run: ./download.sh"
    exit 1
fi

for tool in meson ninja pkg-config; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "$tool not found in PATH" >&2
        exit 1
    fi
done

BUILD_ARCH="$(uname -m)"
case "$BUILD_ARCH" in
    x86_64|aarch64|arm64) ;;
    *)
        echo "Warning: unverified Linux arch: $BUILD_ARCH" >&2
        ;;
esac

if [ -d "$FFMPEG_PREFIX" ]; then
    export PKG_CONFIG_PATH="$FFMPEG_PREFIX/lib/pkgconfig:/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig:${PKG_CONFIG_PATH:-}"
    export LD_LIBRARY_PATH="$FFMPEG_PREFIX/lib:${LD_LIBRARY_PATH:-}"
else
    export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig:${PKG_CONFIG_PATH:-}"
fi
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$PROJECT_ROOT/.cache}"
mkdir -p "$XDG_CACHE_HOME"

# mpv 0.42 requires libplacebo >= 7.387.0. Ubuntu 24.04 ships 6.338.2,
# which is too old, so build the pinned libplacebo from source (with its
# submodules: Vulkan-Headers and glad for the OpenGL loader) when no
# satisfying copy is installed.
LIBPLACEBO_VERSION="7.387.0"
LIBPLACEBO_PREFIX="$VENDOR_DIR/libplacebo-$LIBPLACEBO_VERSION"
if [ -f "$LIBPLACEBO_PREFIX/lib/pkgconfig/libplacebo.pc" ]; then
    export PKG_CONFIG_PATH="$LIBPLACEBO_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"
    export LD_LIBRARY_PATH="$LIBPLACEBO_PREFIX/lib:${LD_LIBRARY_PATH:-}"
elif ! pkg-config --atleast-version="$LIBPLACEBO_VERSION" libplacebo 2>/dev/null; then
    echo "Building libplacebo v$LIBPLACEBO_VERSION from source..."
    LIBPLACEBO_SRC="$VENDOR_DIR/libplacebo-src"
    if [ ! -d "$LIBPLACEBO_SRC/.git" ]; then
        rm -rf "$LIBPLACEBO_SRC"
        git clone --depth 1 --branch "v$LIBPLACEBO_VERSION" \
            https://github.com/haasn/libplacebo.git "$LIBPLACEBO_SRC"
        git -C "$LIBPLACEBO_SRC" submodule update --init --depth 1
    fi
    rm -rf "$LIBPLACEBO_SRC/build"
    meson setup "$LIBPLACEBO_SRC/build" "$LIBPLACEBO_SRC" \
        --prefix="$LIBPLACEBO_PREFIX" \
        --buildtype=release \
        -Dlibdir=lib \
        -Dvulkan=enabled \
        -Dopengl=enabled \
        -Dshaderc=enabled \
        -Ddemos=false \
        -Dtests=false \
        -Dbench=false \
        -Dfuzz=false
    meson compile -C "$LIBPLACEBO_SRC/build"
    meson install -C "$LIBPLACEBO_SRC/build"
    export PKG_CONFIG_PATH="$LIBPLACEBO_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"
    export LD_LIBRARY_PATH="$LIBPLACEBO_PREFIX/lib:${LD_LIBRARY_PATH:-}"
fi

echo "Building with FFMPEG_PREFIX=$FFMPEG_PREFIX (exists: $([ -d "$FFMPEG_PREFIX" ] && echo yes || echo no))"
echo "Using PKG_CONFIG_PATH=$PKG_CONFIG_PATH"

cd "$MPV_DIR"

MESON_ARGS=(
    --buildtype=release
    -Dlibmpv=true
    -Dcplayer=false
    -Dlua=enabled
    -Dvulkan=enabled
    -Dwayland=enabled
    -Dx11=enabled
    -Dpulse=enabled
)

if [ ! -d "$BUILD_DIR" ]; then
    echo "Configuring Meson..."
    meson setup buildout "${MESON_ARGS[@]}"
else
    echo "Reconfiguring Meson (wipe old options)..."
    meson setup buildout --reconfigure "${MESON_ARGS[@]}"
fi

echo "Building..."
meson compile -C buildout

SO_COUNT="$(ls -1 "$BUILD_DIR"/libmpv*.so* 2>/dev/null | wc -l | tr -d ' ')"
if [ "$SO_COUNT" = "0" ]; then
    echo "Build finished but no libmpv*.so* found in $BUILD_DIR" >&2
    exit 1
fi

echo "Build output ready in: $BUILD_DIR"
