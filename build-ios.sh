#!/usr/bin/env bash
# Builds a self-contained Libmpv.xcframework for iOS.
#
# Usage:
#   ./build-ios.sh
#
# Environment variables:
#   IOS_DEPLOYMENT_TARGET   Minimum iOS version (default: 16.0)
#   BUILD_SIM_X86_64        Set to 1 to add an x86_64 simulator slice (default: 0)
#   MPV_VERSION             Overrides the version recorded in the framework Info.plist
#
# Output:
#   vendor/mobile/ios/Libmpv.xcframework
#
# Every third-party dependency (FFmpeg, libass, freetype, libplacebo, ...) is
# linked statically, so the only dynamic dependencies are iOS system libraries
# and frameworks.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="$PROJECT_ROOT/vendor"
IOS_MIN="${IOS_DEPLOYMENT_TARGET:-16.0}"
BUILD_SIM_X86_64="${BUILD_SIM_X86_64:-0}"
MPV_VERSION="${MPV_VERSION:-$(cat "$VENDOR_DIR/mpv/.mpv-version" 2>/dev/null || echo "0.0.0")}"

if [ "$(uname -s)" != "Darwin" ]; then
    echo "The iOS build requires macOS with Xcode." >&2
    exit 1
fi

if [ ! -d "$VENDOR_DIR/mpv" ]; then
    echo "Missing mpv source: $VENDOR_DIR/mpv" >&2
    echo "Run: ./download.sh" >&2
    exit 1
fi

for tool in xcrun xcodebuild meson ninja pkg-config cmake curl git tar make; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "$tool not found in PATH" >&2
        exit 1
    fi
done

MOBILE_PLATFORM=ios
MOBILE_SRC_DIR="$VENDOR_DIR/mobile/src"
MOBILE_JOBS="$(sysctl -n hw.ncpu)"
MOBILE_PKG_CONFIG="$VENDOR_DIR/mobile/bin/pkg-config-static"

mkdir -p "$MOBILE_SRC_DIR" "$(dirname "$MOBILE_PKG_CONFIG")"

source "$PROJECT_ROOT/mobile-deps.sh"
mobile_write_pkg_config_wrapper "$MOBILE_PKG_CONFIG"

package_framework() {
    local fw_dir="$1"
    local binary_src="$2"
    local headers_src="$3"
    local platform_name="$4"

    rm -rf "$fw_dir"
    mkdir -p "$fw_dir/Headers/mpv" "$fw_dir/Modules"
    cp "$binary_src" "$fw_dir/Libmpv"
    chmod 755 "$fw_dir/Libmpv"
    cp "$headers_src"/mpv/*.h "$fw_dir/Headers/mpv/"

    cat > "$fw_dir/Modules/module.modulemap" <<'EOF'
framework module Libmpv {
    header "mpv/client.h"
    header "mpv/render.h"
    header "mpv/render_gl.h"
    header "mpv/stream_cb.h"
    export *
}
EOF

    cat > "$fw_dir/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Libmpv</string>
    <key>CFBundleIdentifier</key>
    <string>org.fyom.Libmpv</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Libmpv</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>${MPV_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${MPV_VERSION}</string>
    <key>MinimumOSVersion</key>
    <string>${IOS_MIN}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>${platform_name}</string>
    </array>
</dict>
</plist>
EOF
}

verify_slice() {
    local binary="$1"
    local slice_id="$2"
    local bad_deps exports

    echo "==> Verifying $slice_id dynamic dependencies:"
    otool -L "$binary"
    bad_deps="$(otool -L "$binary" | tail -n +2 | awk '{print $1}' \
        | grep -vE '^(/usr/lib/|/System/Library/Frameworks/|@rpath/Libmpv\.framework/Libmpv$)' || true)"
    if [ -n "$bad_deps" ]; then
        echo "Non-system dynamic dependencies detected in $slice_id:" >&2
        echo "$bad_deps" >&2
        exit 1
    fi

    echo "==> Verifying $slice_id exported symbols:"
    exports="$(nm -gU "$binary")"
    local sym
    for sym in _mpv_create _mpv_initialize _mpv_command \
        _mpv_render_context_create _mpv_render_context_render _mpv_terminate_destroy; do
        if ! grep -q " T ${sym}$" <<< "$exports"; then
            echo "Missing required exported symbol $sym in $slice_id" >&2
            exit 1
        fi
    done
}

build_slice() {
    local sdk="$1"
    local arch="$2"
    local slice_id="$sdk-$arch"
    local slice_dir="$VENDOR_DIR/mobile/ios-$slice_id"
    local build_dir="$slice_dir/build"
    local prefix="$slice_dir/prefix"
    local sdk_path cc_bin cxx_bin ar_bin ranlib_bin strip_bin nm_bin
    local target_triple min_flag cpu_family ffmpeg_arch autotools_host

    echo "==> Building libmpv for iOS slice $slice_id (min iOS $IOS_MIN)"
    rm -rf "$slice_dir"
    mkdir -p "$build_dir" "$prefix" "$slice_dir/bin"

    sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    cc_bin="$(xcrun --sdk "$sdk" --find clang)"
    cxx_bin="$(xcrun --sdk "$sdk" --find clang++)"
    ar_bin="$(xcrun --sdk "$sdk" --find ar)"
    ranlib_bin="$(xcrun --sdk "$sdk" --find ranlib)"
    strip_bin="$(xcrun --sdk "$sdk" --find strip)"
    nm_bin="$(xcrun --sdk "$sdk" --find nm)"

    if [ "$sdk" = "iphoneos" ]; then
        min_flag="-miphoneos-version-min=$IOS_MIN"
        target_triple="${arch}-apple-ios${IOS_MIN}"
    else
        min_flag="-mios-simulator-version-min=$IOS_MIN"
        target_triple="${arch}-apple-ios${IOS_MIN}-simulator"
    fi

    export ARCH="$arch"
    case "$arch" in
        arm64)
            cpu_family="aarch64"
            ffmpeg_arch="arm64"
            autotools_host="aarch64-apple-darwin"
            ;;
        x86_64)
            cpu_family="x86_64"
            ffmpeg_arch="x86_64"
            autotools_host="x86_64-apple-darwin"
            ;;
        *)
            echo "Unsupported iOS arch: $arch" >&2
            exit 1
            ;;
    esac

    cat > "$slice_dir/bin/cc" <<EOF
#!/usr/bin/env bash
exec "$cc_bin" -arch "$arch" -isysroot "$sdk_path" $min_flag -target "$target_triple" "\$@"
EOF
    cat > "$slice_dir/bin/cxx" <<EOF
#!/usr/bin/env bash
exec "$cxx_bin" -arch "$arch" -isysroot "$sdk_path" $min_flag -target "$target_triple" "\$@"
EOF
    chmod +x "$slice_dir/bin/cc" "$slice_dir/bin/cxx"

    MOBILE_BUILD_DIR="$build_dir"
    MOBILE_PREFIX="$prefix"
    export MOBILE_BUILD_DIR MOBILE_PREFIX
    export CC="$slice_dir/bin/cc"
    export CXX="$slice_dir/bin/cxx"
    export AR="$ar_bin"
    export RANLIB="$ranlib_bin"
    export STRIP="$strip_bin"
    export NM="$nm_bin"
    export CFLAGS="-O2 -fPIC -I$prefix/include"
    export CXXFLAGS="$CFLAGS"
    export OBJCFLAGS="$CFLAGS"
    export CPPFLAGS="-I$prefix/include"
    export LDFLAGS="-L$prefix/lib"
    export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
    export PKG_CONFIG_PATH=""
    export PKG_CONFIG="pkg-config"
    export MACOS_SDK="$sdk_path"
    MACOS_SDK_VERSION="$(xcrun --sdk "$sdk" --show-sdk-version)"
    export MACOS_SDK_VERSION

    MOBILE_AUTOTOOLS_HOST_ARGS=(--host="$autotools_host")
    MOBILE_CMAKE_TOOLCHAIN_ARGS=(
        -DCMAKE_SYSTEM_NAME=iOS
        -DCMAKE_OSX_SYSROOT="$sdk_path"
        -DCMAKE_OSX_ARCHITECTURES="$arch"
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN"
    )

    MOBILE_MESON_CROSS_FILE="$build_dir/ios-cross.ini"
    cat > "$MOBILE_MESON_CROSS_FILE" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
objc = '$CC'
ar = '$AR'
strip = '$STRIP'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-O2', '-fPIC', '-I$prefix/include']
cpp_args = ['-O2', '-fPIC', '-I$prefix/include']
objc_args = ['-O2', '-fPIC', '-I$prefix/include']
c_link_args = ['-L$prefix/lib']
cpp_link_args = ['-L$prefix/lib']

[properties]
needs_exe_wrapper = true

[host_machine]
system = 'darwin'
subsystem = 'ios'
cpu_family = '$cpu_family'
cpu = '$arch'
endian = 'little'
EOF

    MOBILE_MPV_CROSS_FILE="$build_dir/mpv-ios-cross.ini"
    sed "s|pkg-config = 'pkg-config'|pkg-config = '$MOBILE_PKG_CONFIG'|" \
        "$MOBILE_MESON_CROSS_FILE" > "$MOBILE_MPV_CROSS_FILE"

    mobile_build_common_deps

    mobile_build_ffmpeg darwin "$ffmpeg_arch" \
        --disable-avdevice \
        --enable-videotoolbox \
        --enable-audiotoolbox \
        --enable-securetransport \
        --disable-vulkan

    echo "==> Building libmpv"
    meson setup "$build_dir/mpv" "$VENDOR_DIR/mpv" \
        --cross-file "$MOBILE_MPV_CROSS_FILE" \
        --prefix="$prefix" \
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
        -Dios-gl=enabled \
        -Dplain-gl=enabled \
        -Dvideotoolbox-gl=disabled \
        -Dvideotoolbox-pl=disabled \
        -Daudiounit=enabled \
        -Davfoundation=disabled \
        -Dcoreaudio=disabled \
        -Dcocoa=disabled \
        -Dswift-build=disabled \
        -Dmacos-cocoa-cb=disabled \
        -Dmacos-media-player=disabled \
        -Dmacos-touchbar=disabled \
        -Dvulkan=disabled \
        -Dandroid-media-ndk=disabled \
        -Dopensles=disabled \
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
        -Degl-android=disabled \
        -Dgl-x11=disabled \
        -Ddmabuf-wayland=disabled \
        -Dd3d11=disabled \
        -Ddirect3d=disabled \
        -Dhtml-build=disabled \
        -Dmanpage-build=disabled \
        -Dpdf-build=disabled \
        -Dc_link_args="['-L$prefix/lib','-Wl,-dead_strip','-lc++','-framework','AVFoundation','-framework','AudioToolbox','-framework','CoreFoundation','-framework','CoreGraphics','-framework','CoreMedia','-framework','CoreText','-framework','CoreVideo','-framework','Foundation','-framework','IOSurface','-framework','OpenGLES','-framework','QuartzCore','-framework','Security','-framework','UIKit','-framework','VideoToolbox']"

    meson compile -C "$build_dir/mpv" -j "$MOBILE_JOBS"
    meson install -C "$build_dir/mpv"

    local built_dylib
    built_dylib="$(find "$prefix/lib" -maxdepth 1 -name 'libmpv*.dylib' -type f | head -n 1)"
    if [ -z "$built_dylib" ]; then
        echo "libmpv dylib not found in $prefix/lib for $slice_id" >&2
        exit 1
    fi

    cp "$built_dylib" "$slice_dir/Libmpv"
    chmod 755 "$slice_dir/Libmpv"
    install_name_tool -id "@rpath/Libmpv.framework/Libmpv" "$slice_dir/Libmpv"
    "$strip_bin" -x "$slice_dir/Libmpv"

    verify_slice "$slice_dir/Libmpv" "$slice_id"
}

build_slice iphoneos arm64
build_slice iphonesimulator arm64

SIM_BIN="$VENDOR_DIR/mobile/ios-iphonesimulator-arm64/Libmpv"
if [ "$BUILD_SIM_X86_64" = "1" ]; then
    build_slice iphonesimulator x86_64
    lipo -create \
        "$VENDOR_DIR/mobile/ios-iphonesimulator-arm64/Libmpv" \
        "$VENDOR_DIR/mobile/ios-iphonesimulator-x86_64/Libmpv" \
        -output "$VENDOR_DIR/mobile/Libmpv-sim-universal"
    SIM_BIN="$VENDOR_DIR/mobile/Libmpv-sim-universal"
    verify_slice "$SIM_BIN" "iphonesimulator-universal"
fi

echo "==> Packaging Libmpv.xcframework"
FW_ROOT="$VENDOR_DIR/mobile/ios-frameworks"
FW_IOS="$FW_ROOT/iphoneos/Libmpv.framework"
FW_SIM="$FW_ROOT/iphonesimulator/Libmpv.framework"
package_framework "$FW_IOS" "$VENDOR_DIR/mobile/ios-iphoneos-arm64/Libmpv" \
    "$VENDOR_DIR/mobile/ios-iphoneos-arm64/prefix/include" "iPhoneOS"
package_framework "$FW_SIM" "$SIM_BIN" \
    "$VENDOR_DIR/mobile/ios-iphonesimulator-arm64/prefix/include" "iPhoneSimulator"

XCFRAMEWORK="$VENDOR_DIR/mobile/ios/Libmpv.xcframework"
rm -rf "$XCFRAMEWORK"
mkdir -p "$(dirname "$XCFRAMEWORK")"
xcodebuild -create-xcframework \
    -framework "$FW_IOS" \
    -framework "$FW_SIM" \
    -output "$XCFRAMEWORK"

echo "Done: $XCFRAMEWORK"
ls -1 "$XCFRAMEWORK"
