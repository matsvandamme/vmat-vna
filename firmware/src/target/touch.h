/* The touch controller: XPT2046 style, on SPI1's remapped pins (PB3 clock, PB4 data in, PB5 data
 * out), chip select PD6, pen-down on PB6 (low while touched); docs/firmware-hardware.md, section 5.
 * Driven by hand on the pins; the SPI flash on the same lines stays deselected (PE1 high). */
#ifndef TOUCH_H
#define TOUCH_H

#include <stdbool.h>
#include <stdint.h>

void touch_init(void);
/* True while touched, with steady raw 12-bit readings of the two axes (commands 0xD0 and 0x90). */
bool touch_read(uint16_t *x, uint16_t *y);

#endif
