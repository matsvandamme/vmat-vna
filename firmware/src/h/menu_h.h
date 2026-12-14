/* The NanoVNA-H's jog-switch menu (image 5; docs/h-firmware.md, section 5): range presets, the
 * point count and the calibration, on the analyser without a host. */
#ifndef MENU_H_H
#define MENU_H_H

#include <stdbool.h>

enum menu_key { MENU_UP, MENU_DOWN, MENU_PUSH };

bool menu_h_open(void);
/* Opens the menu (a long push) and draws it. */
void menu_h_show(void);
/* A key while it is open: up and down move, a push chooses. Closing it leaves the screen to be
 * drawn again (screen_h_toggle's way). */
void menu_h_key(enum menu_key k);
/* A tap at (x, y) while it is open: on an item, that item chosen; anywhere else, it closes. */
void menu_h_tap(int x, int y);

#endif
