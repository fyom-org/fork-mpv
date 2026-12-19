#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${PROJECT_ROOT}/vendor/mobile/ios"
PKG_NAME=""

usage() {
  cat <<'USAGE'
Usage:
  bash ./package-ios-runtime.sh [--build-dir <dir>] [--pkg-name <name>]

Package the Libmpv.xcframework produced by build-ios.sh:
  - device and simulator slices verified to depend on iOS system libraries only
  - compressed xcframework zip
  - SHA256 checksum
Defaults:
  --build-dir vendor/mobile/ios
  --pkg-name libmpv-local-ios-xcframework
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --build-dir)
      BUILD_DIR="$2"
      shift 2
      ;;
    --pkg-name)
      PKG_NAME="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [ -z "$PKG_NAME" ]; then
  PKG_NAME="libmpv-local-ios-xcframework"
fi
if [ "$(uname -s)" != "Darwin" ]; then
  echo "iOS packaging requires macOS (otool, xcodebuild)." >&2
  exit 1
fi

XCFRAMEWORK="$BUILD_DIR/Libmpv.xcframework"
if [ ! -d "$XCFRAMEWORK" ]; then
  echo "Libmpv.xcframework not found at $XCFRAMEWORK" >&2
  exit 1
fi

shopt -s nullglob
BINARIES=("$XCFRAMEWORK"/ios-*/Libmpv.framework/Libmpv)
if [ "${#BINARIES[@]}" -eq 0 ]; then
  echo "No framework binaries found under $XCFRAMEWORK" >&2
  exit 1
fi

for binary in "${BINARIES[@]}"; do
  framework_dir="$(dirname "$binary")"
  for required in Info.plist Headers/mpv/client.h Modules/module.modulemap; do
    if [ ! -e "$framework_dir/$required" ]; then
      echo "Missing $required in $framework_dir" >&2
      exit 1
    fi
  done

  echo "Verifying $binary"
  otool -L "$binary"
  bad_deps="$(otool -L "$binary" | tail -n +2 | awk '{print $1}' \
    | grep -vE '^(/usr/lib/|/System/Library/Frameworks/|@rpath/Libmpv\.framework/Libmpv$)' || true)"
  if [ -n "$bad_deps" ]; then
    echo "Non-system dynamic dependencies detected in $binary:" >&2
    echo "$bad_deps" >&2
    exit 1
  fi
done

rm -f "${PKG_NAME}.zip"
ditto -c -k --sequesterRsrc --keepParent "$XCFRAMEWORK" "${PKG_NAME}.zip"
shasum -a 256 "${PKG_NAME}.zip" > "${PKG_NAME}.zip.sha256"

echo "Created package: ${PKG_NAME}.zip"
echo "Created checksum: ${PKG_NAME}.zip.sha256"
