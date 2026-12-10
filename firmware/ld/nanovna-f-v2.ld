/* NanoVNA-F V2 app image for SYSJOINT's Bootloader V2.0 (docs/firmware-study.md, section 2):
 * linked at 0x08010000, after the 64 KB bootloader, and kept below 0x08048000, where the stock
 * settings and calibration slots start (229 376 bytes). RAM: 64 KB. */

MEMORY
{
    rom (rx) : ORIGIN = 0x08010000, LENGTH = 229376
    ram (rwx) : ORIGIN = 0x20000000, LENGTH = 64K
}

/* The initial stack pointer, 8 bytes below the top of RAM: the bootloader accepts any value in
 * 0x20000000-0x2001FFFF; this keeps it inside the 64 KB that are really there. */
_stack = ORIGIN(ram) + LENGTH(ram) - 8;

INCLUDE cortex-m-generic.ld
