#!/bin/bash
#
# Build a self-decompressing ARM64 Linux kernel Image using XZ or Zstd.
#
# Usage:
#   device/samsung/a32/zboot/build_zboot.sh \
#       [--algo xz|zstd] [--input prebuilt/Image.gz] [--output prebuilt/Image.zboot] \
#       [--twrp-root /path/to/twrp]
#
# Input may be either an uncompressed ARM64 `Image` or a gzip-compressed `Image.gz`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TWRP_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
ALGO="xz"
INPUT="$SCRIPT_DIR/../prebuilt/Image.gz"
OUTPUT=""

while [ $# -gt 0 ]; do
    case "$1" in
        --algo)      ALGO="$2"; shift 2 ;;
        --input)     INPUT="$2"; shift 2 ;;
        --output)    OUTPUT="$2"; shift 2 ;;
        --twrp-root) TWRP_ROOT="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,12p' "$0"
            exit 0
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

case "$ALGO" in
    xz|zstd) ;;
    *)
        echo "ERROR: --algo must be 'xz' or 'zstd' (got '$ALGO')" >&2
        exit 1
        ;;
esac

if [ -z "$OUTPUT" ]; then
    OUTPUT="$SCRIPT_DIR/../prebuilt/Image.zboot.$ALGO"
fi

# Locate AOSP AArch64 clang toolchain
CLANG_BIN=""
for cand in \
    "$TWRP_ROOT/prebuilts/clang/host/linux-x86/clang-r416183b1/bin" \
    "$TWRP_ROOT/prebuilts/clang/host/linux-x86/clang-r416183b/bin" \
    "$TWRP_ROOT/prebuilts/clang/host/linux-x86/clang-r383902/bin" \
    "$TWRP_ROOT/prebuilts/clang/host/linux-x86/clang-stable/bin"; do
    if [ -x "$cand/clang" ] && [ -x "$cand/ld.lld" ] && [ -x "$cand/llvm-objcopy" ]; then
        CLANG_BIN="$cand"
        break
    fi
done

if [ -z "$CLANG_BIN" ]; then
    echo "ERROR: AOSP clang/ld.lld/llvm-objcopy not found under $TWRP_ROOT/prebuilts/clang" >&2
    exit 1
fi

CLANG="$CLANG_BIN/clang"
LLD="$CLANG_BIN/ld.lld"
OBJCOPY="$CLANG_BIN/llvm-objcopy"
READELF="$CLANG_BIN/llvm-readelf"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Extract raw ARM64 Image if input is gzip-compressed
RAW_IMAGE="$WORK/Image.raw"
magic="$(od -An -tx1 -N2 "$INPUT" | tr -d ' \n')"
if [ "$magic" = "1f8b" ]; then
    gzip -dc "$INPUT" > "$RAW_IMAGE"
else
    cp "$INPUT" "$RAW_IMAGE"
fi

# 2. Compress raw kernel with chosen algorithm
PAYLOAD="$WORK/Image.$ALGO"
if [ "$ALGO" = "xz" ]; then
    # XZ Embedded uses CRC32 check by default (no BCJ needed; single-call mode)
    xz --check=crc32 --lzma2=preset=9e -T0 -c "$RAW_IMAGE" > "$PAYLOAD"
else
    zstd --ultra -22 -q -c "$RAW_IMAGE" > "$PAYLOAD"
fi

# 3. Compile freestanding AArch64 PIE boot stub
CFLAGS=(
    --target=aarch64-none-elf
    -Os
    -ffreestanding
    -fno-builtin
    -fno-stack-protector
    -fno-asynchronous-unwind-tables
    -fno-unwind-tables
    -fPIE
    -fvisibility=hidden
    -mstrict-align
    -mgeneral-regs-only
    -Wall -Wextra
    -Wno-unused-parameter
    -I"$SCRIPT_DIR/include"
)

OBJS=()
"$CLANG" "${CFLAGS[@]}" -c "$SCRIPT_DIR/head.S" -o "$WORK/head.o"
OBJS+=("$WORK/head.o")

if [ "$ALGO" = "xz" ]; then
    XZ_DIR="$TWRP_ROOT/external/magisk-prebuilt/external/xz-embedded"
    ALGO_FLAGS=(-DZBOOT_ALGO_XZ -I"$XZ_DIR")
    "$CLANG" "${CFLAGS[@]}" "${ALGO_FLAGS[@]}" -c "$SCRIPT_DIR/main.c" -o "$WORK/main.o"
    OBJS+=("$WORK/main.o")
    for src in xz_crc32.c xz_dec_lzma2.c xz_dec_stream.c; do
        "$CLANG" "${CFLAGS[@]}" "${ALGO_FLAGS[@]}" -Wno-implicit-fallthrough \
            -c "$XZ_DIR/$src" -o "$WORK/${src%.c}.o"
        OBJS+=("$WORK/${src%.c}.o")
    done
else
    ZSTD_LIB="$TWRP_ROOT/external/zstd/lib"
    ALGO_FLAGS=(
        -DZBOOT_ALGO_ZSTD
        -DZSTD_DISABLE_ASM
        -DZSTD_NO_UNUSED_FUNCTIONS
        -DZSTD_LEGACY_SUPPORT=0
        -DZSTD_FORCE_DECOMPRESS_SEQUENCES_SHORT
        -I"$SCRIPT_DIR/include"
        -I"$ZSTD_LIB"
        -I"$ZSTD_LIB/common"
        -I"$ZSTD_LIB/decompress"
    )
    "$CLANG" "${CFLAGS[@]}" "${ALGO_FLAGS[@]}" -c "$SCRIPT_DIR/main.c" -o "$WORK/main.o"
    OBJS+=("$WORK/main.o")
    ZSTD_SRCS=(
        common/debug.c
        common/entropy_common.c
        common/error_private.c
        common/fse_decompress.c
        common/xxhash.c
        common/zstd_common.c
        decompress/huf_decompress.c
        decompress/zstd_ddict.c
        decompress/zstd_decompress.c
        decompress/zstd_decompress_block.c
    )
    for src in "${ZSTD_SRCS[@]}"; do
        base="$(basename "$src" .c)"
        "$CLANG" "${CFLAGS[@]}" "${ALGO_FLAGS[@]}" -Wno-sign-compare -Wno-unused-function \
            -c "$ZSTD_LIB/$src" -o "$WORK/${base}.o"
        OBJS+=("$WORK/${base}.o")
    done
fi

# 4. Link as PIE ELF with ld.lld
"$LLD" -pie --no-dynamic-linker -z noexecstack -z max-page-size=4096 \
    -T "$SCRIPT_DIR/linker.ld" -o "$WORK/stub.elf" "${OBJS[@]}"

# 5. Verify ONLY R_AARCH64_RELATIVE (if any) relocations exist
bad_relocs="$("$READELF" -r "$WORK/stub.elf" | awk '/R_AARCH64_/ && $3 != "R_AARCH64_RELATIVE" {print}')"
if [ -n "$bad_relocs" ]; then
    echo "ERROR: unsupported dynamic relocations in stub.elf:" >&2
    echo "$bad_relocs" >&2
    exit 1
fi

# Extract __bss_end address from ELF symbol table (read full stream to avoid SIGPIPE)
BSS_END="$("$READELF" -s "$WORK/stub.elf" | awk '$NF == "__bss_end" && !found {print "0x" $2; found=1}')"
if [ -z "$BSS_END" ]; then
    echo "ERROR: could not find __bss_end symbol in stub.elf" >&2
    exit 1
fi

# 6. Extract flat binary and pack with compressed payload
"$OBJCOPY" -O binary "$WORK/stub.elf" "$WORK/stub.bin"
python3 "$SCRIPT_DIR/pack.py" \
    --stub "$WORK/stub.bin" \
    --bss-end "$BSS_END" \
    --orig-image "$RAW_IMAGE" \
    --payload "$PAYLOAD" \
    --output "$OUTPUT"

orig_in_sz="$(stat -c%s "$INPUT")"
out_sz="$(stat -c%s "$OUTPUT")"
saved="$((orig_in_sz - out_sz))"
echo "Comparison vs $(basename "$INPUT"): ${orig_in_sz} -> ${out_sz} bytes (saved ${saved} bytes / $((saved / 1024)) KiB)"
