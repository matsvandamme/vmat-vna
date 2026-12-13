/* NanoVNA-H open firmware (docs/h-firmware.md): an STM32F072CB with 128 KB of flash and 16 KB of
 * RAM, and no bootloader of SYSJOINT's kind. The image starts the flash at 0x08000000, where ST's
 * DFU loader in ROM (0x1FFFC800) writes it, and stays below 0x08018000: the top 32 KB are left
 * for settings and calibration slots, which this firmware doesn't write yet. */

MEMORY
{
    rom (rx) : ORIGIN = 0x08000000, LENGTH = 96K
    /* .data, .bss and the stack below 0x20003F00. */
    ram (rwx) : ORIGIN = 0x20000000, LENGTH = 0x3F00
    /* Kept across a restart (the start-up code never clears it): the way to DFU asked for, the
     * count of starts that didn't get far, and how the last run ended (board_h.c). The DFU word
     * sits at 0x20003FF0, where hugen79's and DiSlord's firmwares keep theirs. */
    noinit (rw) : ORIGIN = 0x20003F00, LENGTH = 256
}

/* The stack starts below the record. */
_stack = 0x20003F00;

INCLUDE cortex-m-generic.ld

SECTIONS
{
    .noinit (NOLOAD) : {
        KEEP(*(.h_noinit))
    } >noinit
}
