/* What the NanoVNA-H's shell commands ask of the hardware (docs/h-firmware.md). The analyser's
 * board implements it (src/h/target/engine_h.c); the host tests put a simulated one behind it
 * (tests/h_stub_engine.c). */
#ifndef H_ENGINE_H
#define H_ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* 50 kHz to 1.5 GHz: the Si5351's fundamental to 275 MHz, then its 3rd, 5th and 7th harmonics. */
#define H_MIN_HZ 50000u
#define H_MAX_HZ 1500000000u
/* The points of one scan: 16 KB of RAM. */
#define H_MAX_POINTS 101

/* One point, raw: the reflection (port 1) and the transmission (port 2), each the receiver's
 * reading divided by the reference channel's. Returns 0, or -1 when the hardware didn't answer. */
int h_measure(uint32_t freq, float s11[2], float s21[2]);
/* The synthesiser set up from scratch (its PLLs reset, by way of 832 MHz) and one reading at
 * 200 MHz thrown away: at the start of each scan, calibration standard and own sweep. On the
 * bench H, after a standard was swapped on port 1, the harmonic bands read a reflection 30 dB
 * low until a reading below 275 MHz had been made. */
void h_measure_fresh(void);
/* The waits after a change of frequency and before the transmission reading, in 1 ms blocks of
 * 48 samples: sets them when `set` isn't 0; returns them. */
uint32_t h_settle_blocks(uint32_t set);
/* The blocks each reading is averaged over, 1 to 16 (`avg`): sets them when `set` is in range;
 * returns them. Each one is 1 ms more a reading, two readings a point. */
uint32_t h_avg_blocks(uint32_t set);
/* Which chips answer on I2C, as text ("si5351 ok, tlv320aic3204 ok"). */
void h_hw_report(char *out, size_t n);

uint32_t h_millis(void);
uint32_t h_battery_mv(void);
void h_uid(char out[25]);
uint32_t h_idcode(void);
uint32_t h_flash_kb(void);
/* True when the host has asked to stop the command running now: a Ctrl-C (0x03) is the next
 * byte received. That byte is taken; anything else stays for the shell. */
bool h_stop_requested(void);
void h_led(bool on);
/* Why it started, and how the run before ended (0 characters when nothing is known). */
const char *h_reset_cause(void);
size_t h_last_end(char *out, size_t n);
/* A restart; into ST's DFU loader when `dfu`. Neither returns on the analyser. */
void h_restart(bool dfu);
/* For the bench: 0, a deliberate fault; 1, a stall. Both restart it. */
void h_diag(int what);
/* For the bench (image 2 on): the receiver tuned to `freq`, and printed line by line: each
 * channel's detector sums (reference and receiver), the I2S status, the blocks a second and a
 * few raw I2S words. */
void h_diag_levels(uint32_t freq);
/* For the bench: the codec's receiver registers read back. */
void h_diag_codec(void);
/* For the bench (image 2 on): where the 7th harmonic takes over from the 5th (si5351_h.h), set
 * when `set` (0: never, 0.1.0's plan); returns it. Until a restart. */
uint32_t h_seventh(bool set, uint32_t hz);

/* The display, 320 x 240 (RGB565): a rectangle of one colour, a rectangle of pixels row by row. */
#define H_SCREEN_W 320
#define H_SCREEN_H 240
void h_screen_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color);
void h_screen_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px);
/* The whole screen to the host as hugen79's `capture` sends it: 320 x 240 RGB565, high byte
 * first, row by row, nothing else. */
void h_screen_capture(void);
/* The most of the stack's room used since the start, and the room (bytes). */
void h_stack_used(uint32_t *used, uint32_t *room);
/* The jog switch's push pressed since it was last looked at (image 5; taken, as the main loop
 * would take it): the Stop of a measurement from the menu. */
bool h_jog_push_taken(void);
/* The touch panel (image 5): true while pressed, with its raw readings across and down. */
bool h_touch_raw(uint16_t *rx, uint16_t *ry);
/* The watchdog fed, from a long drawing (the sweep screen's columns). */
void h_feed(void);
/* Whether a host has the USB port open (configured). */
bool h_host_connected(void);

/* The flash the slots live in (image 4, src/h/flash_window_h.h): where to read an address (NULL
 * outside the window), and the one writer, a 2 KB page at a time (NULL, or why not). */
const uint8_t *h_flash_map(uint32_t addr);
const char *h_flash_write_page(uint32_t addr, const uint8_t *data);

#endif
