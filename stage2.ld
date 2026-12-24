OUTPUT_FORMAT(binary)
ENTRY(_start16)

SECTIONS
{
    . = 0x8000;
    .text : {
        *(.text)
    }
    .rodata : {
        *(.rodata*)
    }
    .data : {
        *(.data*)
    }
    /DISCARD/ : {
        *(.comment)
        *(.note*)
        *(.eh_frame*)
    }
}
