/* The 16 MB SPI flash that holds the FAT volume the bootloader reads (docs/firmware-hardware.md,
 * section 6): SPI1's remapped pins (PB3 clock, PB4 data in, PB5 data out), shared with the touch
 * controller, chip select PE1. Reading only: nothing here writes or erases the chip. */
#ifndef SPIFLASH_H
#define SPIFLASH_H

#include <stdint.h>

/* The manufacturer and device ID (command 0x90), packed 0xMMDD; 0xEF18 needs 4-byte addresses. */
uint16_t spiflash_id(void);
/* Reads n bytes from byte address addr (command 0x03). */
void spiflash_read(uint32_t addr, uint8_t *buf, uint32_t n);

#endif
