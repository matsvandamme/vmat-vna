/* The SPI flash that holds the FAT volume the bootloader reads, a 2 MB W25Q16 on this unit
 * (docs/firmware-hardware.md, section 6): SPI1's remapped pins (PB3 clock, PB4 data in, PB5 data
 * out), shared with the touch controller, chip select PE1. Only this file talks to the chip
 * (tools/check_sources.py), and only spiflash_write_block() erases or programs it. */
#ifndef SPIFLASH_H
#define SPIFLASH_H

#include <stdint.h>

/* The manufacturer and device ID (command 0x90), packed 0xMMDD; 0xEF18 needs 4-byte addresses. */
uint16_t spiflash_id(void);
/* Reads n bytes from byte address addr (command 0x03). */
void spiflash_read(uint32_t addr, uint8_t *buf, uint32_t n);
/* Erases one 4 KB block and programs it with data, then reads it back. Refuses, before it sends a
 * write command, a block outside src/common/drive_window.h's window or a chip other than the W25Q16.
 * Returns NULL, or why not. */
const char *spiflash_write_block(uint32_t block, const uint8_t *data);

#endif
