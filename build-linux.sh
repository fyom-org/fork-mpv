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

# mpv 0.42 requires wayland-client >= 1.23.0 and wayland-protocols
# >= 1.38. Ubuntu 24.04 ships wayland 1.22 / protocols 1.36, so build
# both from source when the installed versions are too old.
WAYLAND_VERSION="1.24.0"
WAYLAND_PREFIX="$VENDOR_DIR/wayland-$WAYLAND_VERSION"
if [ -f "$WAYLAND_PREFIX/lib/pkgconfig/wayland-client.pc" ]; then
    export PKG_CONFIG_PATH="$WAYLAND_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"
    export PATH="$WAYLAND_PREFIX/bin:$PATH"
    export LD_LIBRARY_PATH="$WAYLAND_PREFIX/lib:${LD_LIBRARY_PATH:-}"
elif ! pkg-config --atleast-version="$WAYLAND_VERSION" wayland-client 2>/dev/null; then
    echo "Building wayland v$WAYLAND_VERSION from source..."
    WAYLAND_SRC="$VENDOR_DIR/wayland-src"
    if [ ! -d "$WAYLAND_SRC/.git" ]; then
        rm -rf "$WAYLAND_SRC"
        git clone --depth 1 --branch "$WAYLAND_VERSION" \
            https://gitlab.freedesktop.org/wayland/wayland.git "$WAYLAND_SRC"
    fi
    rm -rf "$WAYLAND_SRC/build"
    meson setup "$WAYLAND_SRC/build" "$WAYLAND_SRC" \
        --prefix="$WAYLAND_PREFIX" \
        --buildtype=release \
        -Dlibdir=lib \
        -Ddocumentation=false \
        -Dtests=false
    meson compile -C "$WAYLAND_SRC/build"
    meson install -C "$WAYLAND_SRC/build"
    export PKG_CONFIG_PATH="$WAYLAND_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"
    export PATH="$WAYLAND_PREFIX/bin:$PATH"
    export LD_LIBRARY_PATH="$WAYLAND_PREFIX/lib:${LD_LIBRARY_PATH:-}"
fi

WAYLAND_PROTOCOLS_VERSION="1.41"
WAYLAND_PROTOCOLS_PREFIX="$VENDOR_DIR/wayland-protocols-$WAYLAND_PROTOCOLS_VERSION"
if [ -f "$WAYLAND_PROTOCOLS_PREFIX/share/pkgconfig/wayland-protocols.pc" ]; then
    export PKG_CONFIG_PATH="$WAYLAND_PROTOCOLS_PREFIX/share/pkgconfig:$PKG_CONFIG_PATH"
elif ! pkg-config --atleast-version="$WAYLAND_PROTOCOLS_VERSION" wayland-protocols 2>/dev/null; then
    echo "Building wayland-protocols $WAYLAND_PROTOCOLS_VERSION from source..."
    WP_SRC="$VENDOR_DIR/wayland-protocols-src"
    if [ ! -d "$WP_SRC/.git" ]; then
        rm -rf "$WP_SRC"
        git clone --depth 1 --branch "$WAYLAND_PROTOCOLS_VERSION" \
            https://gitlab.freedesktop.org/wayland/wayland-protocols.git "$WP_SRC"
    fi
    rm -rf "$WP_SRC/build"
    meson setup "$WP_SRC/build" "$WP_SRC" \
        --prefix="$WAYLAND_PROTOCOLS_PREFIX" \
        --buildtype=release \
        -Dtests=false
    meson compile -C "$WP_SRC/build"
    meson install -C "$WP_SRC/build"
    export PKG_CONFIG_PATH="$WAYLAND_PROTOCOLS_PREFIX/share/pkgconfig:$PKG_CONFIG_PATH"
fi

# mpv 0.42 requires vulkan >= 1.4.309. Ubuntu 24.04 ships 1.3.275, so
# build Vulkan-Headers and Vulkan-Loader when the installed loader is
# too old.
VULKAN_VERSION="1.4.371"
VULKAN_PREFIX="$VENDOR_DIR/vulkan-$VULKAN_VERSION"
if [ -f "$VULKAN_PREFIX/lib/pkgconfig/vulkan.pc" ]; then
    export PKG_CONFIG_PATH="$VULKAN_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"
    export LD_LIBRARY_PATH="$VULKAN_PREFIX/lib:${LD_LIBRARY_PATH:-}"
elif ! pkg-config --atleast-version="$VULKAN_VERSION" vulkan 2>/dev/null; then
    echo "Building Vulkan-Headers and Vulkan-Loader v$VULKAN_VERSION from source..."
    VH_SRC="$VENDOR_DIR/Vulkan-Headers-src"
    VL_SRC="$VENDOR_DIR/Vulkan-Loader-src"
    if [ ! -d "$VH_SRC/CMakeLists.txt" ]; then
        rm -rf "$VH_SRC"
        mkdir -p "$VH_SRC"
        curl --fail --location --retry 3 --retry-delay 2 \
            --output "$VENDOR_DIR/Vulkan-Headers.tar.gz" \
            "https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/v$VULKAN_VERSION.tar.gz"
        tar -zxf "$VENDOR_DIR/Vulkan-Headers.tar.gz" -C "$VH_SRC" --strip-components=1
    fi
    cmake -S "$VH_SRC" -B "$VH_SRC/build" \
        -DCMAKE_INSTALL_PREFIX="$VULKAN_PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_BUILD_TYPE=Release
    cmake --build "$VH_SRC/build"
    cmake --install "$VH_SRC/build"
    if [ ! -d "$VL_SRC/CMakeLists.txt" ]; then
        rm -rf "$VL_SRC"
        mkdir -p "$VL_SRC"
        curl --fail --location --retry 3 --retry-delay 2 \
            --output "$VENDOR_DIR/Vulkan-Loader.tar.gz" \
            "https://github.com/KhronosGroup/Vulkan-Loader/archive/refs/tags/v$VULKAN_VERSION.tar.gz"
        tar -zxf "$VENDOR_DIR/Vulkan-Loader.tar.gz" -C "$VL_SRC" --strip-components=1
    fi
    rm -rf "$VL_SRC/build"
    cmake -S "$VL_SRC" -B "$VL_SRC/build" \
        -DCMAKE_INSTALL_PREFIX="$VULKAN_PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_BUILD_TYPE=Release \
        -DVULKAN_HEADERS_INSTALL_DIR="$VULKAN_PREFIX" \
        -DBUILD_TESTS=OFF
    cmake --build "$VL_SRC/build"
    cmake --install "$VL_SRC/build"
    export PKG_CONFIG_PATH="$VULKAN_PREFIX/lib/pkgconfig:$PKG_CONFIG_PATH"
    export LD_LIBRARY_PATH="$VULKAN_PREFIX/lib:${LD_LIBRARY_PATH:-}"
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
