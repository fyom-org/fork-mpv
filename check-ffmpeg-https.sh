#!/usr/bin/env bash

set -euo pipefail

PREFIX="${1:?usage: bash ./check-ffmpeg-https.sh FFMPEG_PREFIX [HTTPS_URL]}"
HTTPS_URL="${2:-}"
PKG_CONFIG="${PKG_CONFIG:-pkg-config}"
CC="${CC:-cc}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:${PKG_CONFIG_PATH:-}"

cat > "$TMP_DIR/check-https.c" <<'EOF'
#include <stdio.h>
#include <libavformat/avformat.h>
#include <libavformat/avio.h>

int main(int argc, char **argv) {
    const char *protocol = avio_find_protocol_name("https://example.com/video.mkv");
    if (protocol == NULL) {
        fputs("HTTPS protocol is not registered\n", stderr);
        return 1;
    }
    printf("HTTPS protocol is registered as: %s\n", protocol);

    if (argc > 1) {
        AVIOContext *context = NULL;
        unsigned char buffer[16];
        int result;
        avformat_network_init();
        result = avio_open(&context, argv[1], AVIO_FLAG_READ);
        if (result < 0) {
            fprintf(stderr, "HTTPS open failed: %d\n", result);
            return 1;
        }
        result = avio_read(context, buffer, sizeof(buffer));
        avio_closep(&context);
        avformat_network_deinit();
        if (result <= 0) {
            fprintf(stderr, "HTTPS read failed: %d\n", result);
            return 1;
        }
        printf("HTTPS read succeeded: %d bytes\n", result);
    }
    return 0;
}
EOF

"$CC" $("$PKG_CONFIG" --cflags libavformat) "$TMP_DIR/check-https.c" \
    -o "$TMP_DIR/check-https" -Wl,-rpath,"$PREFIX/lib" -Wl,-rpath-link,"$PREFIX/lib" \
    $("$PKG_CONFIG" --libs libavformat libavcodec libavutil)
if [ -n "$HTTPS_URL" ]; then
    LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}" "$TMP_DIR/check-https" "$HTTPS_URL"
else
    LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}" "$TMP_DIR/check-https"
fi
