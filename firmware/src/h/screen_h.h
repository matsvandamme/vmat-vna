/* The NanoVNA-H's screen (docs/h-firmware.md, section 5): what the firmware is and what it is
 * doing, in text, since it has no sweep screen yet; and the message before the DFU loader. Drawn
 * through h_screen_fill and h_screen_blit, so the host tests draw the same screen into memory. */
#ifndef SCREEN_H_H
#define SCREEN_H_H

#include <stdbool.h>
#include <stdint.h>

#define SCREEN_RGB(r, g, b) ((uint16_t)((((r) & 0xF8) << 8) | (((g) & 0xFC) << 3) | ((b) >> 3)))

/* Text in the 8 x 8 font, `scale` times larger (1 or 2), on a background; returns the x after it. */
uint16_t screen_h_text(uint16_t x, uint16_t y, const char *s, uint16_t fg, uint16_t bg, uint8_t scale);

/* The whole status screen, drawn again. */
void screen_h_draw(void);
/* From the main loop: draws again what has changed (the USB link, the battery, a scan, the
 * calibration), at most every half second. `now`: milliseconds. */
void screen_h_poll(uint32_t now);
/* The same now, whenever it was last drawn. */
void screen_h_flush(void);
/* Something the status screen shows has changed: drawn at the next poll. */
void screen_h_changed(void);
/* Image 5: the sweep or the Smith chart (the jog switch's push switches; the status screen shows
 * until there is a sweep); for `view`, 0 the sweep, 1 the Smith chart. */
void screen_h_toggle(void);
int screen_h_view(void);
/* Image 5: a tap, as on the F V2: in the menu, its item; on a plot or the chart, the active
 * marker there; anywhere else, the menu. */
void screen_h_tap(int x, int y);
void screen_h_set_view(int v);
/* Image 5: how long the last drawing of each took, ms (0: not drawn yet), for `info`. */
void screen_h_draw_times(uint32_t *sweep_ms, uint32_t *smith_ms);
/* Image 5: everything drawn again at the next poll (after the menu). */
void screen_h_redraw(void);
/* The message before the DFU loader takes over. */
void screen_h_dfu(void);

#endif
