/* The NanoVNA-H's touch panel (image 5), as the F V2's (src/common/ui.c): calibrated by four
 * crosses (the fourth checks the first three's answer), then each tap reported once, in screen
 * pixels. The panel itself is read through h_touch_raw. */
#ifndef TOUCH_H_H
#define TOUCH_H_H

#include <stdbool.h>
#include <stdint.h>

/* The calibration loaded at the start (settings_h), or none. */
void touch_h_init(bool calibrated, const int32_t coef[6]);
bool touch_h_calibrated(int32_t coef[6]);
/* The crosses, drawn over the whole screen. */
void touch_h_start_calibration(void);
/* While the crosses or a message after them are up, the screen is the touch module's. */
bool touch_h_owns_screen(void);
/* From the main loop, every 20 ms or so: true when a new tap landed at (x, y), on a calibrated
 * panel and not taken by the calibration. A tap on an uncalibrated panel starts the crosses. */
bool touch_h_poll(uint32_t now, int16_t *x, int16_t *y);
/* The last touch, raw and on the screen (for `touch`). */
void touch_h_last(uint16_t *rx, uint16_t *ry, int16_t *x, int16_t *y);

#endif
