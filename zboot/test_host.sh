#!/bin/bash
#
# Host verification test for zboot_decompress() on both XZ and Zstd payloads
# against the real prebuilt/Image.gz kernel (bit-for-bit SHA-256 verification).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TWRP_ROOT="${1:-$(cd "$SCRIPT_DIR/../../../.." && pwd)}"
INPUT="${2:-$SCRIPT_DIR/../prebuilt/Image.gz}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

RAW_IMAGE="$WORK/Image.raw"
gzip -dc "$INPUT" > "$RAW_IMAGE"
ORIG_SHA="$(sha256sum "$RAW_IMAGE" | awk '{print $1}')"
echo "Original raw Image SHA-256: $ORIG_SHA ($(stat -c%s "$RAW_IMAGE") bytes)"

cat > "$WORK/host_runner.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>

int zboot_decompress(void *dst, size_t dst_cap,
                     const void *src, size_t src_len,
                     void *heap, size_t heap_size);

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    size_t orig_size = strtoull(argv[2], NULL, 0);
    FILE *fp = fopen(argv[1], "rb");
    if (!fp) return 3;
    fseek(fp, 0, SEEK_END);
    size_t src_len = (size_t)ftell(fp);
    fseek(fp, 0, SEEK_SET);
    void *src = malloc(src_len);
    if (fread(src, 1, src_len, fp) != src_len) return 4;
    fclose(fp);

    void *dst = calloc(1, orig_size);
    size_t heap_size = 2 * 1024 * 1024;
    void *heap = malloc(heap_size);
    int rc = zboot_decompress(dst, orig_size, src, src_len, heap, heap_size);
    if (rc != 0) {
        fprintf(stderr, "zboot_decompress failed: rc=%d\n", rc);
        return 5;
    }
    FILE *out = fopen(argv[3], "wb");
    if (!out || fwrite(dst, 1, orig_size, out) != orig_size) return 6;
    fclose(out);
    free(heap);
    free(dst);
    free(src);
    return 0;
}
EOF

RAW_SZ="$(stat -c%s "$RAW_IMAGE")"

# --- Test XZ ---
echo "Testing XZ..."
xz --check=crc32 --lzma2=preset=9e -T0 -c "$RAW_IMAGE" > "$WORK/Image.xz"
XZ_DIR="$TWRP_ROOT/external/magisk-prebuilt/external/xz-embedded"
clang -O2 -DZBOOT_ALGO_XZ -DZBOOT_HOST_TEST -I"$XZ_DIR" \
    "$WORK/host_runner.c" "$SCRIPT_DIR/main.c" \
    "$XZ_DIR/xz_crc32.c" "$XZ_DIR/xz_dec_lzma2.c" "$XZ_DIR/xz_dec_stream.c" \
    -o "$WORK/test_xz"
"$WORK/test_xz" "$WORK/Image.xz" "$RAW_SZ" "$WORK/out_xz.raw"
XZ_SHA="$(sha256sum "$WORK/out_xz.raw" | awk '{print $1}')"
if [ "$XZ_SHA" != "$ORIG_SHA" ]; then
    echo "ERROR: XZ SHA-256 mismatch!" >&2
    exit 1
fi
echo "  XZ bit-for-bit SHA-256 MATCH!"

# --- Test Zstd ---
echo "Testing Zstd..."
zstd --ultra -22 -q -c "$RAW_IMAGE" > "$WORK/Image.zst"
ZSTD_LIB="$TWRP_ROOT/external/zstd/lib"
clang -O2 -DZBOOT_ALGO_ZSTD -DZBOOT_HOST_TEST -DZSTD_DISABLE_ASM -DZSTD_LEGACY_SUPPORT=0 \
    -I"$ZSTD_LIB" -I"$ZSTD_LIB/common" -I"$ZSTD_LIB/decompress" \
    "$WORK/host_runner.c" "$SCRIPT_DIR/main.c" \
    "$ZSTD_LIB/common/debug.c" "$ZSTD_LIB/common/entropy_common.c" \
    "$ZSTD_LIB/common/error_private.c" "$ZSTD_LIB/common/fse_decompress.c" \
    "$ZSTD_LIB/common/xxhash.c" "$ZSTD_LIB/common/zstd_common.c" \
    "$ZSTD_LIB/decompress/huf_decompress.c" "$ZSTD_LIB/decompress/zstd_ddict.c" \
    "$ZSTD_LIB/decompress/zstd_decompress.c" "$ZSTD_LIB/decompress/zstd_decompress_block.c" \
    -o "$WORK/test_zstd"
"$WORK/test_zstd" "$WORK/Image.zst" "$RAW_SZ" "$WORK/out_zstd.raw"
ZSTD_SHA="$(sha256sum "$WORK/out_zstd.raw" | awk '{print $1}')"
if [ "$ZSTD_SHA" != "$ORIG_SHA" ]; then
    echo "ERROR: Zstd SHA-256 mismatch!" >&2
    exit 1
fi
echo "  Zstd bit-for-bit SHA-256 MATCH!"
