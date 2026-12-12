/* The 800 x 480 display: NT35510 on FSMC bank 1 (docs/firmware-hardware.md, section 5). */
#ifndef LCD_H
#define LCD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define LCD_WIDTH 800
#define LCD_HEIGHT 480

#define RGB565(r, g, b) ((uint16_t)((((r) & 0xF8) << 8) | (((g) & 0xFC) << 3) | ((b) >> 3)))

/* Bus, reset, panel ID, init sequence for panel 00 80 00. Returns the ID bytes packed 0x00XXYYZZ. */
uint32_t lcd_init(void);
uint32_t lcd_id(void);
void lcd_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color);
/* A rectangle of pixels, RGB565 row by row. */
void lcd_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px);
/* The whole screen read back from the panel, handed over as RGB565 low byte first, row by row. */
void lcd_capture(void (*put)(const char *s, size_t n));
/* Text with the 8 x 8 font scaled by `scale`; returns the x after the last character. */
uint16_t lcd_text(uint16_t x, uint16_t y, const char *s, uint16_t fg, uint16_t bg, uint8_t scale);

/* The `lcd` shell command: bus and panel by hand (bring-up). */
void lcd_probe(int argc, char **argv);

/* The beeper on PA10: TIM1 channel 3, 1 kHz; beeper(true) sounds it until beeper(false). */
void beeper_init(void);
void beeper(bool on);

/* Backlight on PA2: TIM2 channel 3, 500 Hz, duty 0 to 1. */
void backlight_init(void);
void backlight_set(double duty);
double backlight_duty(void);

#endif
