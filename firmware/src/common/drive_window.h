/* Where the firmware may write the SPI flash, and nowhere else (image 6).
 *
 * The chip is a 2 MB Winbond W25Q16 (ID 0xEF14), erased and written in 4 KB blocks, though the FAT
 * volume on it says 16 MB: a sector past 2 MB lands back on the start, over the boot sector, the FAT
 * or the root directory (docs/firmware-hardware.md, section 6). Block 0 holds the boot sector and the
 * first FAT sectors; an erase there cut short by a power loss leaves a volume the bootloader can't
 * mount. So the one writer (src/target/spiflash.c) takes a whole block from 1 to 511, on the chip it
 * knows, and refuses everything else before it sends a write command. */
#ifndef DRIVE_WINDOW_H
#define DRIVE_WINDOW_H

#include <stdbool.h>
#include <stdint.h>

#define DRIVE_BLOCK 4096u                         /* the chip's erase block */
#define DRIVE_BLOCK_SECTORS (DRIVE_BLOCK / 512u)
#define DRIVE_CHIP_SECTORS 4096u                  /* 2 MB: all there is */
#define DRIVE_KNOWN_ID 0xEF14u                    /* W25Q16 */
#define DRIVE_FIRST_BLOCK 1u                      /* never block 0 */

static inline bool drive_block_allowed(uint32_t block)
{
    return block >= DRIVE_FIRST_BLOCK && block < DRIVE_CHIP_SECTORS / DRIVE_BLOCK_SECTORS;
}

#endif
