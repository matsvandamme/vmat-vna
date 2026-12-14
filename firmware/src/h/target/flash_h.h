/* The H's one flash writer (image 4): one 2 KB page inside src/h/flash_window_h.h. */
#ifndef FLASH_H_H
#define FLASH_H_H

#include <stdint.h>

/* Erases the page at addr and programs it with data (2 KB), each half-word read back. Returns
 * NULL, or why not. */
const char *flash_write_page(uint32_t addr, const uint8_t *data);

#endif
