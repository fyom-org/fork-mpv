#!/usr/bin/env bash
# Shared cross-compilation recipes for the Android and iOS libmpv builds.
# Sourced by build-android.sh and build-ios.sh after the caller exports:
#
#   MOBILE_PLATFORM             android | ios
#   MOBILE_SRC_DIR              extracted dependency sources (shared, target-independent)
#   MOBILE_BUILD_DIR            per-target build trees
#   MOBILE_PREFIX               per-target install prefix (static dependencies)
#   MOBILE_JOBS                 parallel build jobs
#   MOBILE_PKG_CONFIG           pkg-config wrapper used for the final mpv/FFmpeg link
#   CC CXX AR RANLIB NM STRIP   cross toolchain
#   CFLAGS CXXFLAGS LDFLAGS     cross flags (include/link prefix, -fPIC, page size)
#
# Optional cross arguments:
#   MOBILE_MESON_CROSS_FILE     meson cross file for dependency builds
#   MOBILE_AUTOTOOLS_HOST_ARGS  e.g. (--host=aarch64-linux-android)
#   MOBILE_CMAKE_TOOLCHAIN_ARGS e.g. (-DCMAKE_SYSTEM_NAME=iOS ...)

set -euo pipefail

# Pinned upstream versions (kept in sync with build-ffmpeg.sh where they overlap).
FRIBIDI_VER="1.0.16"
FREETYPE_VER="2.13.3"
HARFBUZZ_VER="10.4.0"
LIBUNIBREAK_VER="6.1"
LIBASS_VER="0.17.3"
DAV1D_VER="1.5.3"
LCMS2_VER="2.17"
UCHARDET_VER="0.0.8"
ZIMG_VER="3.0.6"
OPUS_VER="1.5.2"
LIBICONV_VER="1.18"
LIBPLACEBO_VER="v7.387.0"
FFMPEG_VER="n8.1"

if [ -z "${MOBILE_PLATFORM:-}" ]; then
    echo "MOBILE_PLATFORM must be set before sourcing mobile-deps.sh" >&2
    exit 1
fi

declare -p MOBILE_AUTOTOOLS_HOST_ARGS >/dev/null 2>&1 || MOBILE_AUTOTOOLS_HOST_ARGS=()
declare -p MOBILE_CMAKE_TOOLCHAIN_ARGS >/dev/null 2>&1 || MOBILE_CMAKE_TOOLCHAIN_ARGS=()

# The final libmpv link supplies the C++ runtime explicitly, so dependency
# .pc files must not inject the host or NDK C++ runtime twice. Static flags are
# also required: every third-party dependency is a static archive and the
# final link must resolve their transitive libraries.
mobile_write_pkg_config_wrapper() {
    local wrapper="$1"
    mkdir -p "$(dirname "$wrapper")"
    cat > "$wrapper" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    case "$arg" in
        --libs|--libs-only-l|--libs-only-L|--libs-only-other)
            out="$(pkg-config --static "$@")" || exit $?
            printf '%s\n' "$out" | sed -e 's/-lstdc++//g' -e 's/-lc++//g'
            exit 0
            ;;
    esac
done
exec pkg-config "$@"
EOF
    chmod +x "$wrapper"
}

mobile_fetch() {
    local url="$1"
    local dest="$2"
    if [ -d "$dest" ]; then
        return 0
    fi
    local tmp="${dest}.download"
    local archive="${tmp}.archive"
    rm -rf "$tmp" "$archive"
    mkdir -p "$tmp"
    echo "==> Downloading $url"
    curl --fail --location --retry 3 --retry-delay 2 --output "$archive" "$url"
    tar -xf "$archive" --strip-components=1 -C "$tmp"
    rm -f "$archive"
    rm -rf "$dest"
    mv "$tmp" "$dest"
}

mobile_fetch_repo() {
    local dest="$1"
    local ref="$2"
    shift 2
    if [ -d "$dest/.git" ]; then
        return 0
    fi
    rm -rf "$dest"
    local url
    for url in "$@"; do
        echo "==> Cloning $url at $ref"
        if git clone --depth 1 --branch "$ref" --recurse-submodules \
            --shallow-submodules "$url" "$dest"; then
            return 0
        fi
        rm -rf "$dest"
    done
    echo "Failed to clone $dest at $ref" >&2
    return 1
}

mobile_meson_static() {
    local name="$1"
    shift
    local src="$MOBILE_SRC_DIR/$name"
    local build="$MOBILE_BUILD_DIR/meson/$name"
    rm -rf "$build"
    local args=(
        setup "$build" "$src"
        --prefix="$MOBILE_PREFIX"
        --libdir=lib
        --buildtype=release
        --default-library=static
        -Db_staticpic=true
    )
    if [ -n "${MOBILE_MESON_CROSS_FILE:-}" ]; then
        args+=(--cross-file "$MOBILE_MESON_CROSS_FILE")
    fi
    meson "${args[@]}" "$@"
    meson compile -C "$build" -j "$MOBILE_JOBS"
    meson install -C "$build"
}

mobile_autotools_static() {
    local name="$1"
    shift
    local src="$MOBILE_SRC_DIR/$name"
    (
        cd "$src"
        # Sources are shared between iOS slices, so drop objects built for the
        # previous slice; otherwise make installs a library for the wrong arch.
        if [ -f Makefile ]; then
            make distclean >/dev/null 2>&1 || true
        fi
        if [ ! -x ./configure ]; then
            if [ -x ./autogen.sh ]; then
                ./autogen.sh
            else
                echo "Missing ./configure and ./autogen.sh in $src" >&2
                exit 1
            fi
        fi
        ./configure \
            --prefix="$MOBILE_PREFIX" \
            --enable-static \
            --disable-shared \
            --with-pic \
            ${MOBILE_AUTOTOOLS_HOST_ARGS[@]+"${MOBILE_AUTOTOOLS_HOST_ARGS[@]}"} \
            "$@"
        make -j"$MOBILE_JOBS"
        make install
    )
}

mobile_cmake_static() {
    local name="$1"
    shift
    local src="$MOBILE_SRC_DIR/$name"
    local build="$MOBILE_BUILD_DIR/cmake/$name"
    rm -rf "$build"
    cmake -S "$src" -B "$build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$MOBILE_PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_C_COMPILER="$CC" \
        -DCMAKE_CXX_COMPILER="$CXX" \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DBUILD_SHARED_LIBS=OFF \
        ${MOBILE_CMAKE_TOOLCHAIN_ARGS[@]+"${MOBILE_CMAKE_TOOLCHAIN_ARGS[@]}"} \
        "$@"
    cmake --build "$build" -j "$MOBILE_JOBS"
    cmake --install "$build"
}

# GNU libiconv is required below Android API 28, where bionic has no iconv.
mobile_build_iconv() {
    mobile_fetch \
        "https://ftp.gnu.org/pub/gnu/libiconv/libiconv-${LIBICONV_VER}.tar.gz" \
        "$MOBILE_SRC_DIR/libiconv"
    mobile_autotools_static libiconv --disable-nls --disable-rpath
}

mobile_build_common_deps() {
    echo "==> Building static dependencies for $MOBILE_PLATFORM"

    mobile_fetch \
        "https://deb.debian.org/debian/pool/main/f/fribidi/fribidi_${FRIBIDI_VER}.orig.tar.xz" \
        "$MOBILE_SRC_DIR/fribidi"
    mobile_meson_static fribidi \
        -Ddocs=false -Dtests=false -Dbin=false

    mobile_fetch \
        "https://download.savannah.gnu.org/releases/freetype/freetype-${FREETYPE_VER}.tar.xz" \
        "$MOBILE_SRC_DIR/freetype"
    mobile_meson_static freetype \
        -Dharfbuzz=disabled -Dpng=disabled -Dbrotli=disabled \
        -Dbzip2=disabled -Dzlib=system -Dtests=disabled

    local harfbuzz_args=(
        -Dfreetype=enabled
        -Dglib=disabled
        -Dgobject=disabled
        -Dcairo=disabled
        -Dicu=disabled
        -Dgraphite=disabled
        -Dgraphite2=disabled
        -Dtests=disabled
        -Ddocs=disabled
        -Dutilities=disabled
    )
    if [ "$MOBILE_PLATFORM" = "ios" ]; then
        harfbuzz_args+=(-Dcoretext=enabled)
    fi
    mobile_fetch \
        "https://github.com/harfbuzz/harfbuzz/releases/download/${HARFBUZZ_VER}/harfbuzz-${HARFBUZZ_VER}.tar.xz" \
        "$MOBILE_SRC_DIR/harfbuzz"
    mobile_meson_static harfbuzz "${harfbuzz_args[@]}"

    mobile_fetch \
        "https://github.com/adah1972/libunibreak/releases/download/libunibreak_${LIBUNIBREAK_VER//./_}/libunibreak-${LIBUNIBREAK_VER}.tar.gz" \
        "$MOBILE_SRC_DIR/libunibreak"
    mobile_autotools_static libunibreak --disable-dependency-tracking

    local libass_args=()
    case "$MOBILE_PLATFORM" in
        android)
            libass_args=(
                --disable-fontconfig
                --disable-coretext
                --disable-directwrite
                --disable-require-system-font-provider
            )
            ;;
        ios)
            libass_args=(--enable-coretext --disable-fontconfig)
            ;;
    esac
    mobile_fetch \
        "https://github.com/libass/libass/releases/download/${LIBASS_VER}/libass-${LIBASS_VER}.tar.xz" \
        "$MOBILE_SRC_DIR/libass"
    mobile_autotools_static libass "${libass_args[@]}" --disable-libpng --disable-asm

    mobile_fetch \
        "https://code.videolan.org/videolan/dav1d/-/archive/${DAV1D_VER}/dav1d-${DAV1D_VER}.tar.bz2" \
        "$MOBILE_SRC_DIR/dav1d"
    mobile_meson_static dav1d \
        -Denable_tools=false -Denable_tests=false -Denable_examples=false

    mobile_fetch \
        "https://github.com/mm2/Little-CMS/releases/download/lcms${LCMS2_VER}/lcms2-${LCMS2_VER}.tar.gz" \
        "$MOBILE_SRC_DIR/lcms2"
    mobile_meson_static lcms2 \
        -Djpeg=disabled -Dtiff=disabled -Dutils=false -Dtests=disabled

    mobile_fetch \
        "https://www.freedesktop.org/software/uchardet/releases/uchardet-${UCHARDET_VER}.tar.xz" \
        "$MOBILE_SRC_DIR/uchardet"
    local uchardet_src="$MOBILE_SRC_DIR/uchardet"
    if grep -qE 'add_subdirectory\((test|doc)\)' "$uchardet_src/CMakeLists.txt"; then
        sed -E '/add_subdirectory\((test|doc)\)/d' "$uchardet_src/CMakeLists.txt" \
            > "$uchardet_src/CMakeLists.txt.tmp"
        mv "$uchardet_src/CMakeLists.txt.tmp" "$uchardet_src/CMakeLists.txt"
    fi
    mobile_cmake_static uchardet -DBUILD_BINARY=OFF -DTARGET_ARCHITECTURE="${ARCH:-}"
    local uchardet_pc="$MOBILE_PREFIX/lib/pkgconfig/uchardet.pc"
    if [ -f "$uchardet_pc" ] && grep -q -- '-lstdc++' "$uchardet_pc"; then
        sed 's/-lstdc++/-lc++/g' "$uchardet_pc" > "$uchardet_pc.tmp"
        mv "$uchardet_pc.tmp" "$uchardet_pc"
    fi

    mobile_fetch \
        "https://github.com/sekrit-twc/zimg/archive/refs/tags/release-${ZIMG_VER}.tar.gz" \
        "$MOBILE_SRC_DIR/zimg"
    mobile_autotools_static zimg \
        --disable-testapp --disable-example --disable-unit-test \
        STL_LIBS=-lc++

    mobile_fetch \
        "https://downloads.xiph.org/releases/opus/opus-${OPUS_VER}.tar.gz" \
        "$MOBILE_SRC_DIR/opus"
    mobile_autotools_static opus \
        --disable-extra-programs --disable-doc

    # libplacebo is a hard requirement of mpv 0.42 (gpu-next). Its glad and
    # fast_float submodules are required for the OpenGL backend.
    mobile_fetch_repo \
        "$MOBILE_SRC_DIR/libplacebo" \
        "$LIBPLACEBO_VER" \
        "https://code.videolan.org/videolan/libplacebo.git" \
        "https://github.com/haasn/libplacebo.git"
    mobile_meson_static libplacebo \
        -Dopengl=enabled \
        -Dvulkan=disabled \
        -Dd3d11=disabled \
        -Dshaderc=disabled \
        -Dglslang=disabled \
        -Dlcms=enabled \
        -Ddemos=false \
        -Dtests=false \
        -Dbench=false \
        -Dfuzz=false \
        -Dunwind=disabled \
        -Dxxhash=disabled \
        -Dlibdovi=disabled
}

mobile_build_ffmpeg() {
    local target_os="$1"
    shift
    local ffmpeg_arch="$1"
    shift
    local src="$MOBILE_SRC_DIR/ffmpeg"
    local build="$MOBILE_BUILD_DIR/ffmpeg"

    mobile_fetch \
        "https://github.com/FFmpeg/FFmpeg/archive/refs/tags/${FFMPEG_VER}.tar.gz" \
        "$src"

    rm -rf "$build"
    mkdir -p "$build"
    (
        cd "$build"
        "$src/configure" \
            --prefix="$MOBILE_PREFIX" \
            --arch="$ffmpeg_arch" \
            --target-os="$target_os" \
            --cc="$CC" \
            --cxx="$CXX" \
            --ar="$AR" \
            --ranlib="$RANLIB" \
            --nm="$NM" \
            --strip="$STRIP" \
            --pkg-config="$MOBILE_PKG_CONFIG" \
            --pkg-config-flags=--static \
            --extra-cflags="$CFLAGS" \
            --extra-ldflags="$LDFLAGS" \
            --enable-cross-compile \
            --enable-pic \
            --enable-static \
            --disable-shared \
            --disable-programs \
            --disable-doc \
            --disable-debug \
            --disable-autodetect \
            --enable-small \
            --disable-encoders \
            --enable-encoder=mjpeg \
            --disable-muxers \
            --enable-gpl \
            --enable-libass \
            --enable-libdav1d \
            --enable-libopus \
            --enable-zlib \
            --enable-iconv \
            "$@"
        make -j"$MOBILE_JOBS"
        make install
    )
}
