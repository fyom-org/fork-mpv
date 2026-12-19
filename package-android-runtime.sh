#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR=""
OUT_DIR="${PROJECT_ROOT}/release"
PKG_NAME=""

usage() {
  cat <<'USAGE'
Usage:
  bash ./package-android-runtime.sh --build-dir <dir> [--out-dir <dir>] [--pkg-name <name>]

Build a self-contained Android runtime package from a build-android.sh tree
(<dir>/lib/libmpv.so and <dir>/include/mpv/*.h):
  - libmpv.so with 16 KB ELF page alignment
  - DT_NEEDED restricted to Android NDK system libraries
  - public mpv headers
  - LICENSE
  - SHA256 checksum
Defaults:
  --out-dir release
  --pkg-name libmpv-local-android
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --build-dir)
      BUILD_DIR="$2"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="$2"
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

if [ -z "$BUILD_DIR" ]; then
  echo "--build-dir is required (e.g. vendor/mobile/android-arm64-v8a)" >&2
  usage
  exit 1
fi
if [ -z "$PKG_NAME" ]; then
  PKG_NAME="libmpv-local-android"
fi
if [ ! -f "$BUILD_DIR/lib/libmpv.so" ]; then
  echo "libmpv.so not found in $BUILD_DIR/lib" >&2
  exit 1
fi
if [ ! -d "$BUILD_DIR/include/mpv" ]; then
  echo "mpv headers not found in $BUILD_DIR/include/mpv" >&2
  exit 1
fi

find_readelf() {
  local candidate
  if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" ]; then
    candidate="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -maxdepth 3 \
      -name 'llvm-readelf' 2>/dev/null | head -n 1)"
    if [ -n "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  fi
  command -v llvm-readelf 2>/dev/null || command -v readelf 2>/dev/null || true
}

READELF="$(find_readelf)"
if [ -z "$READELF" ]; then
  echo "llvm-readelf/readelf not found; set ANDROID_NDK_HOME" >&2
  exit 1
fi

SO="$BUILD_DIR/lib/libmpv.so"

echo "Verifying $SO"
"$READELF" -h "$SO" | grep -E 'Class:|Machine:'

echo "==> Checking 16 KB ELF PT_LOAD alignment:"
# -W: without it llvm-readelf wraps long LOAD rows, hiding the Align column.
"$READELF" -lW "$SO" | awk '/^[[:space:]]*LOAD/{print}'
while read -r line; do
  align="${line##* }"
  [ -n "$align" ] || continue
  if (( align < 16384 )); then
    echo "PT_LOAD segment is not 16 KB aligned: $line" >&2
    exit 1
  fi
done < <("$READELF" -lW "$SO" | awk '/^[[:space:]]*LOAD/{print}')

echo "==> Checking dynamic dependencies:"
BAD_DEPS=""
while IFS= read -r dep; do
  [ -n "$dep" ] || continue
  echo "  $dep"
  case "$dep" in
    libc.so|libm.so|libdl.so|libz.so|liblog.so|libandroid.so|libEGL.so|libGLESv2.so|libGLESv3.so|libOpenSLES.so|libaaudio.so|libmediandk.so)
      ;;
    *)
      BAD_DEPS="${BAD_DEPS}${BAD_DEPS:+$'\n'}${dep}"
      ;;
  esac
done < <("$READELF" -dW "$SO" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
if [ -n "$BAD_DEPS" ]; then
  echo "Non-system dynamic dependencies detected:" >&2
  echo "$BAD_DEPS" >&2
  exit 1
fi

LIB_DIR="$OUT_DIR/lib"
INCLUDE_DIR="$OUT_DIR/include"
rm -rf "$LIB_DIR" "$INCLUDE_DIR"
mkdir -p "$LIB_DIR" "$INCLUDE_DIR"
cp "$SO" "$LIB_DIR/libmpv.so"
chmod 755 "$LIB_DIR/libmpv.so"
cp -R "$BUILD_DIR/include/mpv" "$INCLUDE_DIR/"
cp "$PROJECT_ROOT/LICENSE" "$OUT_DIR/LICENSE"

tar -czf "${PKG_NAME}.tar.gz" -C "$OUT_DIR" .
if command -v sha256sum >/dev/null 2>&1; then
  sha256sum "${PKG_NAME}.tar.gz" > "${PKG_NAME}.tar.gz.sha256"
else
  shasum -a 256 "${PKG_NAME}.tar.gz" > "${PKG_NAME}.tar.gz.sha256"
fi

echo "Created package: ${PKG_NAME}.tar.gz"
echo "Created checksum: ${PKG_NAME}.tar.gz.sha256"
