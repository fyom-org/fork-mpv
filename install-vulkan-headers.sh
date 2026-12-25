#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="$PROJECT_ROOT/vendor"
VERSION="${VULKAN_HEADERS_VERSION:-1.4.345}"
PREFIX="${VULKAN_HEADERS_PREFIX:-$VENDOR_DIR/vulkan-headers-$VERSION}"
SOURCE_DIR="$VENDOR_DIR/Vulkan-Headers-$VERSION-src"
ARCHIVE="$VENDOR_DIR/vulkan-headers-$VERSION.tar.gz"

if [ ! -f "$PREFIX/include/vulkan/vulkan_core.h" ]; then
    rm -rf "$SOURCE_DIR" "$PREFIX"
    mkdir -p "$SOURCE_DIR" "$PREFIX"
    curl --fail --location --retry 3 --retry-delay 2 \
        --output "$ARCHIVE" \
        "https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/v$VERSION.tar.gz"
    tar -zxf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
    cp -a "$SOURCE_DIR/include" "$PREFIX/"
fi

if ! grep -R -q 'VK_KHR_PORTABILITY_SUBSET_EXTENSION_NAME' "$PREFIX/include/vulkan"; then
    echo "Vulkan Headers $VERSION lacks VK_KHR_PORTABILITY_SUBSET_EXTENSION_NAME" >&2
    exit 1
fi

printf '%s\n' "$PREFIX"
