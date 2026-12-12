/* The analyser on its own (image 5): it sweeps by itself when no host is talking to it, and it
 * takes touches: first a touch calibration (four crosses), then taps. Common code, polled from the
 * main loop and from the host tests; nothing here waits, so the shell always answers. */
#ifndef UI_H
#define UI_H

#include <stdbool.h>
#include <stdint.h>

#define UI_IDLE_MS 5000  /* no byte from the host for this long: the analyser sweeps by itself */
#define UI_TOUCH_MS 20   /* how often the touch controller is read */

/* Loads the touch calibration. */
void ui_init(void);
/* A byte from the host arrived. */
void ui_byte(uint32_t now);
/* One turn of the main loop: the touch controller, the calibration screen, a point of the sweep. */
void ui_poll(uint32_t now);
/* True while the touch calibration has the screen (the sweep isn't drawn then). */
bool ui_owns_screen(void);

/* Sweeping by itself: `resume` and `pause`. */
void ui_set_running(bool on);
bool ui_running(void);
/* The host's scans and calibration steps count up here: a sweep by itself starts again after one. */
extern uint32_t ui_host_measured;

/* Keeps the touch calibration and the settings (view, plots, averaging, settling, electrical delay)
 * in the settings page, loaded at power-on. Returns NULL, or why not. */
const char *ui_save_settings(void);

/* The screen's brightness in percent (10 to 100), and the click on each touch (`beep on|off`). */
void ui_set_brightness(int percent);
int ui_brightness(void);
void ui_set_beep(bool on);
bool ui_beep(void);

/* Between the points of a scan or a calibration step for the host: "For the Mac: n / total" and the
 * progress on the status line (a few times a second), and true when the middle button was pressed
 * since the last call, to stop it. done 0 starts it. */
bool ui_host_busy(uint16_t done, uint16_t total);

/* `update`'s screen: done of size bytes written (0 puts the page up: don't switch off), and its end,
 * NULL or why not (a note with OK). Nothing else is drawn meanwhile: the main loop waits for it. */
void ui_updating(uint32_t done, uint32_t size);
void ui_update_ended(const char *why);

/* The touch calibration: start it; whether there is one, and its coefficients. */
void ui_start_touch_calibration(void);
bool ui_touch_calibrated(int32_t a[6]);

/* The last touch: raw, and where it is on the screen when calibrated; down while touched. */
struct ui_touch {
    bool down;
    uint16_t rx, ry;
    int16_t x, y;
};
struct ui_touch ui_last_touch(void);

#endif
