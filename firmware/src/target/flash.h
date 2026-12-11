/* Internal flash writes, image 4 only (flash.c). */
#ifndef FLASH_H
#define FLASH_H

#include <stdint.h>

/* Erases the 2 KB page at addr and programs it with data, reading every half-word back. Refuses
 * a page outside the calibration area (src/common/flash_window.h), and a chip it doesn't know,
 * before unlocking anything.
 * Returns NULL, or why not. */
const char *flash_write_page(uint32_t addr, const uint8_t *data);

/* The flash size the chip reports, in KB. */
uint32_t flash_size_kb(void);

#endif
