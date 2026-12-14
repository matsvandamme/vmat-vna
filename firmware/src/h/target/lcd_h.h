/* The NanoVNA-H's ILI9341 display, 320 x 240, RGB565. */
#ifndef LCD_H_H
#define LCD_H_H

#include <stdbool.h>
#include <stdint.h>

#define H_LCD_W 320
#define H_LCD_H 240

void lcd_h_init(void);
/* Row y of the display read back (RGB565), as hugen79's capture reads it. */
bool lcd_h_read_row(uint16_t y, uint16_t *px);
void lcd_h_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color);
void lcd_h_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px);

#endif
