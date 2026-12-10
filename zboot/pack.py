#!/usr/bin/env python3
"""
Pack a compiled ARM64 zboot stub + compressed kernel payload (XZ or Zstd) into
a bootable self-decompressing ARM64 Linux Image with a valid 64-byte header.
"""

import argparse
import struct
import sys

ARM64_MAGIC = b"ARM\x64"
TWO_MIB = 2 * 1024 * 1024
WORKSPACE_PAD = 4 * 1024 * 1024  # page table + 252 KiB stack + 2 MiB heap + headroom


def align_up(val: int, align: int) -> int:
    return (val + align - 1) & ~(align - 1)


def main() -> int:
    ap = argparse.ArgumentParser(description="Pack ARM64 self-decompressing kernel Image")
    ap.add_argument("--stub", required=True, help="Raw stub binary from llvm-objcopy -O binary")
    ap.add_argument("--bss-end", required=True, type=lambda x: int(x, 0),
                    help="__bss_end offset from stub ELF so payload sits strictly after .bss")
    ap.add_argument("--orig-image", required=True, help="Uncompressed ARM64 Linux Image")
    ap.add_argument("--payload", required=True, help="Compressed payload (.xz or .zst)")
    ap.add_argument("--output", required=True, help="Output self-decompressing ARM64 Image")
    args = ap.parse_args()

    stub = bytearray(open(args.stub, "rb").read())
    orig_hdr = open(args.orig_image, "rb").read(64)
    orig_raw_size = len(open(args.orig_image, "rb").read())
    payload = open(args.payload, "rb").read()

    if len(orig_hdr) < 64:
        sys.exit("ERROR: original kernel Image is smaller than 64 bytes")
    if len(stub) < 0x60:
        sys.exit("ERROR: stub binary is too small")

    _, _, orig_text_offset, orig_image_size, orig_flags, _, _, _, orig_magic, _ = (
        struct.unpack("<IIQQQQQQ4sI", orig_hdr)
    )
    if orig_magic != ARM64_MAGIC:
        sys.exit(f"ERROR: original kernel magic is {orig_magic!r}, expected {ARM64_MAGIC!r}")
    if stub[0x38:0x3c] != ARM64_MAGIC:
        sys.exit(f"ERROR: stub magic is {bytes(stub[0x38:0x3c])!r}, expected {ARM64_MAGIC!r}")

    # Pad stub strictly past __bss_end (aligned to 16 bytes) so zeroing .bss at
    # boot can never touch the compressed payload.
    payload_offset = align_up(max(len(stub), args.bss_end), 16)
    if payload_offset > len(stub):
        stub.extend(b"\x00" * (payload_offset - len(stub)))

    payload_size = len(payload)
    total_blob_size = align_up(payload_offset + payload_size, 16)

    # Compute total RAM span needed by bootloader (uncompressed kernel + relocated stub + workspace)
    safe_span = align_up(max(orig_image_size, orig_raw_size, total_blob_size), TWO_MIB)
    wrapper_image_size = align_up(safe_span + total_blob_size + WORKSPACE_PAD, TWO_MIB)

    # Patch 64-byte ARM64 Linux Image header in stub (preserve code0/code1/magic)
    struct.pack_into("<QQQ", stub, 0x08, orig_text_offset, wrapper_image_size, orig_flags)

    # Patch 32-byte _zboot_meta block at 0x40
    struct.pack_into("<QQQQ", stub, 0x40, orig_image_size, orig_raw_size, payload_offset, payload_size)

    out = bytes(stub) + payload
    with open(args.output, "wb") as fp:
        fp.write(out)

    print(
        f"Packed {args.output}: total={len(out):,} bytes ({len(out)/1048576:.2f} MiB) "
        f"[stub={payload_offset:,} B, payload={payload_size:,} B, "
        f"orig_raw={orig_raw_size:,} B, wrapper_image_size=0x{wrapper_image_size:x}]"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
