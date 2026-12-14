/* The NanoVNA-H's menu (image 5; docs/h-firmware.md, section 5), as the F V2's (src/common/ui.c):
 * a panel of buttons on the right of the screen (the plot stays beside it), a keypad for
 * frequencies, and whole-screen pages to measure the calibration's standards and to keep it in a
 * slot or load one. By touch, as on the F V2, or by the jog switch: up and down move the outline,
 * a push chooses. */
#ifndef MENU_H_H
#define MENU_H_H

#include <stdbool.h>
#include <stdint.h>

enum menu_key { MENU_UP, MENU_DOWN, MENU_PUSH };

bool menu_h_open(void);
/* Opens the menu's first panel and draws it; closes it (the jog switch held again). */
void menu_h_show(void);
void menu_h_close(void);
/* A jog key while it is open. */
void menu_h_key(enum menu_key k);
/* A tap at (x, y) while it is open: a button chosen; beside the panel, the menu closes. */
void menu_h_tap(int x, int y);
/* From the main loop: untouched for 30 s, the menu closes. */
void menu_h_poll(uint32_t now);

#endif
