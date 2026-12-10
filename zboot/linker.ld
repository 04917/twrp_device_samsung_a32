ENTRY(_start)

SECTIONS
{
    . = 0x0;

    .head : {
        KEEP(*(.head.text))
    }

    .text : ALIGN(16) {
        *(.text .text.*)
    }

    .rodata : ALIGN(16) {
        *(.rodata .rodata.*)
    }

    .rela.dyn : ALIGN(8) {
        __rela_start = .;
        *(.rela.dyn)
        __rela_end = .;
    }

    .data : ALIGN(16) {
        *(.data .data.*)
        *(.got .got.plt)
    }

    .bss (NOLOAD) : ALIGN(16) {
        __bss_start = .;
        *(.bss .bss.* COMMON)
        . = ALIGN(16);
        __bss_end = .;
    }

    /DISCARD/ : {
        *(.comment)
        *(.note.*)
        *(.eh_frame*)
        *(.interp)
        *(.dynamic)
        *(.dynsym)
        *(.dynstr)
        *(.hash)
        *(.gnu.hash)
    }
}
