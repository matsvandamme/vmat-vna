/* An 8 x 8 font for printable ASCII (see font8x8.c). */
#ifndef FONT8X8_H
#define FONT8X8_H

#include <stdint.h>

#define FONT8X8_FIRST 0x20
#define FONT8X8_COUNT (0x7F - FONT8X8_FIRST)

extern const uint8_t font8x8[FONT8X8_COUNT][8];

#endif
