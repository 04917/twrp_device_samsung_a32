# ARM64 Self-Decompressing Kernel Stub (`zboot`) for Galaxy A32

Upstream Linux on `arm64` does not provide a built-in `zImage` self-decompressor,
and the Samsung/MTK LK bootloader only recognizes raw `Image` or `Image.gz`.
This stub wraps an `arm64` Linux `Image` compressed with **XZ** (`xz-embedded`)
or **Zstd** (`external/zstd`) behind a valid 64-byte ARM64 Linux boot header so
the bootloader treats it as a normal uncompressed `Image`.

## Size Savings on Galaxy A32 (`prebuilt/Image.gz`)

| Format | Size | vs `Image.gz` | Stub overhead |
|---|---:|---:|---:|
| Raw `Image` | `36,704,272` B (35.00 MiB) | — | — |
| `Image.gz` (gzip) | `15,502,353` B (14.78 MiB) | baseline | — |
| `Image.zboot.zst` (`--ultra -22`) | `13,313,850` B (12.70 MiB) | **-2.09 MiB** | 54.2 KiB |
| `Image.zboot.xz` (`preset=9e`, CRC32) | `11,966,016` B (11.41 MiB) | **-3.37 MiB** | 10.3 KiB |

## How It Works

1. **Header**: Offset `0x00..0x3F` is a standard ARM64 Linux kernel header (`b _stub_entry`, original `text_offset`, expanded `image_size`, original `flags`, `"ARM\x64"` magic at `0x38`). Offset `0x40..0x5F` stores the original image size, raw size, payload offset, and payload size.
2. **Self-relocation**: Saves `x0` (DTB physical address) and runtime `LOAD_ADDR` (`adr _start`), copies the stub + compressed payload to `RELOC_ADDR = LOAD_ADDR + align_up(max(orig_image_size, orig_raw_size, blob_size), 2 MiB)` (above the uncompressed kernel + BSS, well below ramdisk at `0x47c80000`), cleans to PoU, invalidates I-cache, and branches into the relocated copy.
3. **PIE & BSS**: Zeros `.bss` (payload is placed strictly past `__bss_end`) and applies any `R_AARCH64_RELATIVE` entries in `.rela.dyn`.
4. **Temporary Identity MMU + Cache**: For EL1 or non-VHE EL2 when MMU is off, builds a minimal 4 KiB L1 page table mapping **only** the 1 GiB DRAM block(s) overlapping `[LOAD_ADDR, heap_end)` as Normal Write-Back Cacheable (leaving MMIO `< 0x40000000` unmapped) and enables `M | C | I` for fast decompression. Compiled with `-mstrict-align -mgeneral-regs-only` so it is also safe if MMU setup is skipped.
5. **Decompress & Handoff**: Expands the XZ or Zstd payload into `LOAD_ADDR`, verifies the decompressed `"ARM\x64"` magic, runs `dc civac` across `[LOAD_ADDR, LOAD_ADDR + orig_raw_size)`, disables the temporary MMU/D-cache, invalidates TLB and I-cache, restores `x0` (DTB) with `x1=x2=x3=0`, and jumps to `LOAD_ADDR`.

## Usage

### Automatic integration in TWRP build

Set `TW_ZBOOT_KERNEL_ALGO` in `BoardConfig.mk` (or override on the `m` command line):

```makefile
TW_ZBOOT_KERNEL_ALGO ?= xz   # xz | zstd | none
```

### Standalone build & host verification

```bash
# Verify XZ and Zstd decompression bit-for-bit against prebuilt/Image.gz on host:
device/samsung/a32/zboot/test_host.sh

# Build standalone self-decompressing ARM64 kernel Images:
device/samsung/a32/zboot/build_zboot.sh --algo xz   --output /tmp/Image.zboot.xz
device/samsung/a32/zboot/build_zboot.sh --algo zstd --output /tmp/Image.zboot.zst
```
