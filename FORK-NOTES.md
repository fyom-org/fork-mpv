# fork-mpv — Diff vs upstream `FengZeng/mpv`

This document records exactly what fyom changed when forking `FengZeng/mpv` (soia's mpv fork)
into `fyom-org/fork-mpv`. The goal is a **clean GPLv2+ libmpv tarball producer** with no
closed-source or soia-specific components.

## What was removed (closed-source / soia-specific)

1. **`vendor/soia_utils/`** — all 6 prebuilt closed-source binaries deleted:
   - `aarch64-apple-darwin/libsoia_utils.dylib`
   - `x86_64-apple-darwin/libsoia_utils.dylib`
   - `aarch64-unknown-linux-gnu/libsoia_utils.so`
   - `x86_64-unknown-linux-gnu/libsoia_utils.so`
   - `aarch64-pc-windows-msvc/libsoia_utils.dll` (+ `.dll.a`)
   - `x86_64-pc-windows-msvc/libsoia_utils.dll` (+ `.dll.a`)

2. **`vendor/config.data`** — 32-byte XOR-obfuscated soia license token (key `HTUA_AI0S`).
   Deleted. fyom has no equivalent and needs none (no license gating).

3. **`download.sh` — the soia Vulkan patch** — the `apply_patch` function and its invocation
   were removed. The patch (a) exported `ra_vk_ctx_init`/`ra_vk_ctx_uninit` with `MPV_EXPORT`
   and (b) registered a new `ra_ctx_vulkan_soia` Vulkan render-context backend for Cocoa+Swift
   builds. That backend only instantiated via the closed-source `libsoia_utils`, which no longer
   exists in this fork. The result: a stock upstream mpv build (`-Dlibmpv=true -Dcplayer=false`).
   Vulkan stays `-Dvulkan=enabled` in Meson (harmless; keeps MoltenVK in the macOS tarball as a
   future-option per assessment Q2; the *patch* that wired the soia backend is what was reverted).

4. **`package-macos-runtime.sh`** — stripped:
   - `SOIA_UTILS_DIR` / `CONFIG_DATA_SRC` variable declarations
   - `copy_soia_utils_lib()` function + its call
   - `copy_config_data()` function + its call
   - `libsoia_utils*.dylib` entries from the dependency-scan loops (2 occurrences)

5. **`package-linux-runtime.sh`** — same strips as macOS (the `copy_soia_utils_lib` +
   `copy_config_data` functions + calls + loop entries).

6. **`package-mingw64-runtime.sh`** — same strips (`copy_soia_utils_libs` +
   `copy_config_data` functions + calls + loop entries).

7. **`README.md`** — rewrote the header to describe fyom's fork + removed the
   "soia_utils runtime library" line from the output-artifacts list.

## What was kept (inherited unchanged from `FengZeng/mpv`)

- **vcpkg full-source build** (`install-vcpkg-deps.sh`, `bootstrap-vcpkg.sh`, `vcpkg-ports/`,
  `vcpkg-ports-x64/`, `vcpkg-triplets/`) — 17 dynamic ports (luajit, libarchive, freetype,
  fribidi, harfbuzz, lcms, libass, uchardet, vulkan, libbluray, libdvdnav, opus, rubberband,
  libjpeg-turbo, libiconv, shaderc, libplacebo).
- **Meson build** (`build-{macos,linux,mingw64}.sh`, `ensure-meson.sh`) —
  `-Dlibmpv=true -Dcplayer=false -Dvulkan=enabled -Dlua=enabled`.
- **macOS MoltenVK build** (cloned+built from source; install names normalized to `@rpath`).
- **4 GitHub Actions workflows** (`.github/workflows/{ci,linux-ci,macos-ci,windows-ci}.yml`) —
  6-platform matrix (macOS arm64/x64, Linux x64/arm64, Windows mingw64/clangarm64).
- **Recursive dependency bundling** (`otool -L` / `ldd` / `objdump` scan + `@rpath` rewrite).
- **sha256-gated release artifacts**.

## What was added for fyom (not in `FengZeng/mpv`)

- **Android build** (`build-android.sh`, `package-android-runtime.sh`) — NDK
  cross build of the full dependency set (FFmpeg n8.1, dav1d 1.5.3, libass,
  freetype, harfbuzz, fribidi, libunibreak, lcms2, uchardet, zimg, opus,
  libplacebo 7.387.0) as static libraries, linked into `libmpv.so` with
  MediaCodec/JNI, Android EGL, OpenSL ES, AudioTrack and 16 KB
  `PT_LOAD` alignment. Output per ABI: `lib/libmpv.so` + `include/mpv`.
- **iOS build** (`build-ios.sh`, `package-ios-runtime.sh`) — Xcode cross build
  of the same static dependency set for `iphoneos arm64` and
  `iphonesimulator arm64`, packaged as `Libmpv.xcframework` with headers,
  module map and Info.plist. Uses `ios-gl`, VideoToolbox, AudioUnit and
  SecureTransport (no Vulkan).
- **Shared mobile recipes** (`mobile-deps.sh`) — pinned dependency versions,
  meson/autotools/cmake static-build helpers, and a pkg-config wrapper that
  requests `--static` libs while hiding the C++ runtime (the final link adds
  `libc++_static` on Android and `libc++` on iOS).
- **Workflows** (`.github/workflows/{android,ios}-ci.yml`) and Android/iOS jobs
  in `ci.yml` — manual builds plus tag-release assets.
- **Windows Vulkan compatibility** — the FFmpeg and mpv build scripts install
  the same pinned Vulkan Headers as the vcpkg overlay, preventing older MSYS2
  headers from hiding `VK_KHR_PORTABILITY_SUBSET_EXTENSION_NAME`.
- **Linux HTTPS playback** — `build-ffmpeg.sh` explicitly enables GnuTLS,
  checks that FFmpeg registers the HTTPS protocol, and supports an optional
  real-URL read check. Linux workflows and the local-build instructions install
  `libgnutls28-dev` and `libunistring-dev`; the existing recursive packager
  includes their runtime dependencies.
- Mobile builds share `download.sh`; `MPV_VERSION` continues to pin the mpv
  source for every platform.

## Release tagging convention

fyom-controlled tags: `fyom-v0.41.0-r1`, `fyom-v0.41.0-r2`, … (based on upstream mpv `v0.41.0`),
and `v0.42.0-fyom` for the `v0.42.0` line. Published to `fyom-org/fork-mpv` GitHub Releases.
fyom's `scripts/runtime_libs_release_config.env` pins `MPV_RELEASE_REPO=fyom-org/fork-mpv`
+ `MPV_RELEASE_TAG=fyom-v0.41.0-r1` (update that pin separately once a `v0.42.0-fyom` release
is published).

## Upstream sync

The mpv source itself comes from `mpv-player/mpv` releases (`download.sh` pins the version);
`FengZeng/mpv` only supplies the build/packaging scripts on top. Periodically rebase those
scripts on `FengZeng/mpv` to pick up vcpkg baseline bumps. The strips above are the only
divergence — a rebase replays them cleanly because they are pure deletions + one `download.sh`
rewrite + three `package-*-runtime.sh` edits.

The `v0.42.0` bump (from `v0.41.0`) only changes version pins: `download.sh` defaults to
`MPV_VERSION=0.42.0`, and the libplacebo overlay port moves to `v7.387.0` because mpv 0.42
requires libplacebo `>=7.387.0` (the previous `v7.360.1` pin is too old). The vcpkg overlay
also pins `vulkan-headers` to `1.4.345` — the exact version libplacebo 7.387.0's submodule
locks — because the baseline pin provides 1.4.341, whose headers mismatch libplacebo's
generated Vulkan tables and fail the macOS build. All Meson options
used by the build scripts still exist in 0.42. Two CI consequences of the bump are handled in
the workflows: `build-linux.sh` now builds libplacebo 7.387.0 from source when the distro copy
is too old (Ubuntu 24.04 ships 6.338.2; the Linux jobs do not use vcpkg), and the Windows x64
job migrated from MSYS2 `MINGW64` to `UCRT64` because MSYS2 removed the `mingw64` package
environment (luajit/uchardet/libdvdnav/rubberband `target not found`); the Windows asset suffix
is now `ucrt64-x86_64`.

## License

Upstream mpv = **GPLv2+** (the `LICENSE` file in this repo). The build scripts are soia's
(GPL-3.0, inherited). The resulting libmpv tarball is GPLv2+ (mpv's license governs the binary).
fyom (GPL-3.0-only) incorporates GPLv2+ code one-way compatibly — combined work is GPL-3.0.
