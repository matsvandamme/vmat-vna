/* NanoVNA-F V2 app image for SYSJOINT's Bootloader V2.0 (docs/firmware-study.md, section 2):
 * linked at 0x08010000, after the 64 KB bootloader, and kept below 0x08048000, where the stock
 * settings and calibration slots start (229 376 bytes). RAM: 64 KB. */

MEMORY
{
    rom (rx) : ORIGIN = 0x08010000, LENGTH = 229376
    /* .data and .bss below 0x2000D000, so the linker refuses a build whose variables would reach
     * the record below; the stack takes the rest, down from the top. */
    ram (rwx) : ORIGIN = 0x20000000, LENGTH = 0xD000
    /* What ended the last run (board.c), which the start-up code never clears: a restart keeps
     * it. Between the variables and the stack, away from the bootloader's stack at the top. */
    noinit (rw) : ORIGIN = 0x2000D000, LENGTH = 256
}

/* The initial stack pointer, 8 bytes below the top of the 64 KB that are really there: the
 * bootloader accepts any value in 0x20000000-0x2001FFFF. */
_stack = 0x20010000 - 8;

INCLUDE cortex-m-generic.ld

SECTIONS
{
    .runend (NOLOAD) : {
        KEEP(*(.runend))
    } >noinit
}
