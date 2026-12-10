/*
 * Bare-metal position-independent AArch64 self-decompressing kernel stub.
 *
 * Exposes a standard 64-byte ARM64 Linux Image header so bootloaders (MTK LK,
 * U-Boot, etc.) treat the output as a normal uncompressed ARM64 Image:
 *   x0 = physical address of DTB
 *   x1 = x2 = x3 = 0
 *   MMU off, D-cache off/clean, EL1 or EL2
 *
 * Boot flow:
 *   1. Save x0..x3 and runtime LOAD_ADDR (= adr _start).
 *   2. Copy stub + compressed payload to RELOC_ADDR = LOAD_ADDR + safe_span
 *      (2 MiB aligned, strictly above the uncompressed kernel's image_size).
 *   3. Jump into relocated code, zero .bss, apply R_AARCH64_RELATIVE fixups.
 *   4. Enable a temporary 1:1 identity-mapped MMU + D-cache + I-cache covering
 *      ONLY the 1 GiB DRAM block(s) used by [LOAD_ADDR, heap_end] (leaving MMIO
 *      unmapped so no speculative device accesses can occur).
 *   5. Call zboot_decompress() to expand XZ or Zstd payload into LOAD_ADDR.
 *   6. Clean & invalidate D-cache (dc civac) over [LOAD_ADDR, LOAD_ADDR + raw_size),
 *      disable MMU + D-cache, invalidate TLB + I-cache.
 *   7. Restore x0 (DTB), zero x1..x3, and branch to LOAD_ADDR.
 */

.section ".head.text", "ax"
.global _start
_start:
    /* 64-byte ARM64 Linux kernel Image header (patched by pack.py) */
    b       _stub_entry                 /* 0x00: code0 (executable branch) */
    .long   0                           /* 0x04: code1 */
    .quad   0x00080000                  /* 0x08: text_offset (patched) */
    .quad   0x00000000                  /* 0x10: image_size  (patched) */
    .quad   0x0000000a                  /* 0x18: flags       (patched) */
    .quad   0                           /* 0x20: res2 */
    .quad   0                           /* 0x28: res3 */
    .quad   0                           /* 0x30: res4 */
    .ascii  "ARM\x64"                   /* 0x38: magic */
    .long   0                           /* 0x3c: res5 */

/* 32-byte zboot metadata block at fixed offset 0x40 (patched by pack.py) */
.global _zboot_meta
_zboot_meta:
    .quad   0                           /* 0x40: orig_image_size */
    .quad   0                           /* 0x48: orig_raw_size */
    .quad   0                           /* 0x50: payload_offset */
    .quad   0                           /* 0x58: payload_size */

.text
.align 4
_stub_entry:
    /* Preserve ARM64 boot registers */
    mov     x20, x0                     /* x20 = DTB physical address */
    adr     x19, _start                 /* x19 = LOAD_ADDR */

    /* Load metadata fields */
    adr     x0, _zboot_meta
    ldp     x24, x25, [x0, #0]          /* x24 = orig_image_size, x25 = orig_raw_size */
    ldp     x26, x27, [x0, #16]         /* x26 = payload_offset,  x27 = payload_size */

    /* total_blob_size = align_up(payload_offset + payload_size, 16) */
    add     x28, x26, x27
    add     x28, x28, #15
    and     x28, x28, #~15

    /* safe_span = max(orig_image_size, orig_raw_size, total_blob_size), align up to 2 MiB */
    mov     x1, x24
    cmp     x1, x25
    csel    x1, x25, x1, lo
    cmp     x1, x28
    csel    x1, x28, x1, lo
    ldr     x2, =0x1fffff
    add     x1, x1, x2
    bic     x1, x1, x2

    /* RELOC_ADDR (x29) = LOAD_ADDR + safe_span (2 MiB aligned offset -> preserves 4K alignment) */
    add     x29, x19, x1

    /* Forward copy [LOAD_ADDR, LOAD_ADDR + total_blob_size) -> [RELOC_ADDR, ...) */
    mov     x0, x29
    mov     x1, x19
    mov     x2, x28
1:
    cbz     x2, 2f
    ldp     x3, x4, [x1], #16
    stp     x3, x4, [x0], #16
    sub     x2, x2, #16
    b       1b
2:
    /* Clean copied stub text to PoU in case bootloader left D-cache enabled */
    mrs     x3, ctr_el0
    ubfx    x3, x3, #16, #4
    mov     x2, #4
    lsl     x2, x2, x3
    sub     x3, x2, #1
    bic     x0, x29, x3
    add     x1, x29, x26
21:
    dc      cvau, x0
    add     x0, x0, x2
    cmp     x0, x1
    b.lo    21b
    dsb     sy
    ic      iallu
    dsb     sy
    isb

    /* Jump into the relocated copy at _relocated */
    adr     x0, _relocated
    sub     x0, x0, x19
    add     x0, x29, x0
    br      x0

.align 4
_relocated:
    /* Zero .bss inside the relocated image */
    adrp    x0, __bss_start
    add     x0, x0, :lo12:__bss_start
    adrp    x1, __bss_end
    add     x1, x1, :lo12:__bss_end
3:
    cmp     x0, x1
    b.hs    4f
    str     xzr, [x0], #8
    b       3b
4:
    /* Apply R_AARCH64_RELATIVE relocations relative to RELOC_ADDR (x29) */
    adrp    x0, __rela_start
    add     x0, x0, :lo12:__rela_start
    adrp    x1, __rela_end
    add     x1, x1, :lo12:__rela_end
5:
    cmp     x0, x1
    b.hs    6f
    ldp     x2, x3, [x0], #16           /* x2 = r_offset, x3 = r_info */
    ldr     x4, [x0], #8                /* x4 = r_addend */
    and     x3, x3, #0xffffffff
    cmp     x3, #1027                   /* R_AARCH64_RELATIVE */
    b.ne    5b
    add     x2, x29, x2
    add     x4, x29, x4
    str     x4, [x2]
    b       5b
6:
    /*
     * Scratch workspace layout starting at work_base = align_up(RELOC_ADDR + total_blob_size, 64 KiB):
     *   [work_base + 0x00000, work_base + 0x01000): 4 KiB L1 page table (512 x 1 GiB blocks)
     *   [work_base + 0x01000, work_base + 0x40000): 252 KiB stack
     *   [work_base + 0x40000, work_base + 0x240000): 2 MiB bump allocator heap
     */
    add     x21, x29, x28
    ldr     x0, =0xffff
    add     x21, x21, x0
    bic     x21, x21, x0                /* x21 = work_base (64 KiB aligned) */

    add     x0, x21, #0x40000           /* stack_top */
    mov     sp, x0

    mov     x22, x0                     /* x22 = heap_start */
    ldr     x23, =0x200000              /* x23 = heap_size (2 MiB) */

    /* Try to enable temporary 1:1 identity MMU + D-cache + I-cache (x18 = 1 if enabled) */
    mov     x18, #0
    mov     x0, x21                     /* page_table */
    mov     x1, x19                     /* map_start = LOAD_ADDR */
    add     x2, x22, x23                /* map_end   = heap_start + heap_size */
    bl      _mmu_enable_temp
    mov     x18, x0

    /* Call C decompressor:
     *   int zboot_decompress(void *dst, size_t dst_cap,
     *                        const void *src, size_t src_len,
     *                        void *heap, size_t heap_size)
     */
    mov     x0, x19                     /* dst = LOAD_ADDR */
    mov     x1, x25                     /* dst_cap = orig_raw_size */
    add     x2, x29, x26                /* src = RELOC_ADDR + payload_offset */
    mov     x3, x27                     /* src_len = payload_size */
    mov     x4, x22                     /* heap = heap_start */
    mov     x5, x23                     /* heap_size = 2 MiB */
    bl      zboot_decompress
    cbnz    x0, _panic_hang

    /* Clean and invalidate D-cache over the decompressed kernel [LOAD_ADDR, LOAD_ADDR + orig_raw_size) */
    mrs     x3, ctr_el0
    ubfx    x3, x3, #16, #4             /* DminLine log2 words */
    mov     x2, #4
    lsl     x2, x2, x3                  /* x2 = dcache line size in bytes */
    sub     x3, x2, #1                  /* alignment mask */

    bic     x0, x19, x3
    add     x1, x19, x25
7:
    dc      civac, x0
    add     x0, x0, x2
    cmp     x0, x1
    b.lo    7b
    dsb     sy

    /* Disable temporary MMU + D-cache if we enabled it */
    cbz     x18, 8f
    bl      _mmu_disable_temp
8:
    /* Invalidate entire instruction cache before jumping to real kernel */
    ic      iallu
    dsb     sy
    isb

    /* Hand off to real ARM64 Linux kernel per Documentation/arm64/booting.rst */
    mov     x0, x20                     /* DTB physical address */
    mov     x1, xzr
    mov     x2, xzr
    mov     x3, xzr
    br      x19

_panic_hang:
    wfe
    b       _panic_hang

/*
 * int _mmu_enable_temp(void *pt_4k, uintptr_t map_start, uintptr_t map_end)
 *
 * Maps ONLY the 1 GiB blocks overlapping [map_start, map_end) as 1:1 Normal
 * Write-Back Cacheable memory (leaving MMIO unmapped). Supports EL1 and EL2.
 * Returns 1 if we turned MMU on, 0 if skipped (e.g. already on or EL3).
 */
.align 4
_mmu_enable_temp:
    mrs     x4, CurrentEL
    lsr     x4, x4, #2
    cmp     x4, #1
    b.eq    .Lcheck_el1
    cmp     x4, #2
    b.eq    .Lcheck_el2
    mov     x0, #0
    ret

.Lcheck_el1:
    mrs     x5, sctlr_el1
    tst     x5, #1                      /* MMU already enabled? */
    b.ne    .Lskip_mmu
    b       .Lbuild_pt

.Lcheck_el2:
    mrs     x5, hcr_el2
    tst     x5, #(1 << 34)              /* Skip temp MMU if VHE (E2H) is active */
    b.ne    .Lskip_mmu
    mrs     x5, sctlr_el2
    tst     x5, #1                      /* MMU already enabled? */
    b.ne    .Lskip_mmu

.Lbuild_pt:
    /* Zero 4 KiB L1 page table (512 entries = 0 = invalid) */
    mov     x6, x0
    add     x7, x0, #4096
.Lzero_pt:
    stp     xzr, xzr, [x6], #16
    cmp     x6, x7
    b.lo    .Lzero_pt

    /* Fill 1 GiB block descriptors for indices [start >> 30, (end - 1) >> 30] */
    lsr     x6, x1, #30                 /* first 1 GiB index */
    sub     x7, x2, #1
    lsr     x7, x7, #30                 /* last 1 GiB index */
    /* Block flags: AF(1<<10) | ISH(3<<8) | AttrIndx0(0<<2) | Block(1) = 0x701 */
    mov     x8, #0x701
.Lfill_pt:
    cmp     x6, #512
    b.hs    .Lpt_done
    lsl     x9, x6, #30
    orr     x9, x9, x8
    str     x9, [x0, x6, lsl #3]
    add     x6, x6, #1
    cmp     x6, x7
    b.ls    .Lfill_pt
.Lpt_done:
    dsb     ish

    /* Read PA range from ID_AA64MMFR0_EL1[3:0], clamp to <= 5 */
    mrs     x6, id_aa64mmfr0_el1
    and     x6, x6, #0xf
    cmp     x6, #5
    mov     x7, #5
    csel    x6, x7, x6, hi

    /* MAIR Attr0 = 0xFF (Normal WB non-transient R/W allocate) */
    mov     x7, #0xff

    cmp     x4, #2
    b.eq    .Lenable_el2

    /* EL1 MMU setup: T0SZ=25 (39-bit VA -> L1 1GiB blocks), IRGN0=WBWA, ORGN0=WBWA, SH0=ISH, TG0=4K, EPD1=1 */
    msr     mair_el1, x7
    ldr     x8, =0x00803519             /* EPD1(1<<23) | SH0(3<<12) | ORGN0(1<<10) | IRGN0(1<<8) | T0SZ(25) */
    orr     x8, x8, x6, lsl #32         /* IPS[34:32] */
    msr     tcr_el1, x8
    msr     ttbr0_el1, x0
    dsb     ish
    isb
    tlbi    vmalle1
    dsb     ish
    isb
    mrs     x5, sctlr_el1
    orr     x5, x5, #(1 << 0)           /* M: MMU enable */
    orr     x5, x5, #(1 << 2)           /* C: D-cache enable */
    orr     x5, x5, #(1 << 12)          /* I: I-cache enable */
    msr     sctlr_el1, x5
    isb
    mov     x0, #1
    ret

.Lenable_el2:
    /* EL2 MMU setup: RES1 bits (1<<31)|(1<<23), PS[18:16], SH0=ISH, ORGN0=WBWA, IRGN0=WBWA, TG0=4K, T0SZ=25 */
    msr     mair_el2, x7
    ldr     x8, =0x80803519
    orr     x8, x8, x6, lsl #16         /* PS[18:16] */
    msr     tcr_el2, x8
    msr     ttbr0_el2, x0
    dsb     ish
    isb
    tlbi    alle2
    dsb     ish
    isb
    mrs     x5, sctlr_el2
    orr     x5, x5, #(1 << 0)           /* M */
    orr     x5, x5, #(1 << 2)           /* C */
    orr     x5, x5, #(1 << 12)          /* I */
    msr     sctlr_el2, x5
    isb
    mov     x0, #1
    ret

.Lskip_mmu:
    mov     x0, #0
    ret

/*
 * void _mmu_disable_temp(void)
 * Disables MMU + D-cache and invalidates TLB for EL1 or EL2.
 */
.align 4
_mmu_disable_temp:
    mrs     x4, CurrentEL
    lsr     x4, x4, #2
    cmp     x4, #2
    b.eq    .Ldisable_el2

    mrs     x5, sctlr_el1
    bic     x5, x5, #(1 << 0)           /* M */
    bic     x5, x5, #(1 << 2)           /* C */
    msr     sctlr_el1, x5
    dsb     sy
    isb
    tlbi    vmalle1
    dsb     sy
    isb
    ret

.Ldisable_el2:
    mrs     x5, sctlr_el2
    bic     x5, x5, #(1 << 0)           /* M */
    bic     x5, x5, #(1 << 2)           /* C */
    msr     sctlr_el2, x5
    dsb     sy
    isb
    tlbi    alle2
    dsb     sy
    isb
    ret
