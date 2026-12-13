/* What the shell commands ask of the hardware. The analyser's receiver implements it
 * (src/target/receiver.c); the host tests put a simulated one behind it. */
#ifndef ENGINE_H
#define ENGINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct cplx {
    double re, im;
};

/* The four receiver states of one point (docs/firmware-hardware.md, section 1). */
struct reading {
    struct cplx a1, a2, a3, a4;   /* port 1 reflection, reference, the subtracted port-1 state, port 2 */
    uint8_t gain_band;            /* the gain index states 1 to 3 ran at */
    uint8_t gain_used;            /* the gain index state 4 ended at */
    bool clipped;                 /* state 4 still clipped at the lowest gain */
};

#define ENGINE_MIN_HZ 50000u
#define ENGINE_MAX_HZ 3000000000u

/* The receiver's settling waits after a change of frequency and before port 2, in microseconds:
 * sets them when `set` isn't 0; returns them. */
uint32_t engine_settle_us(uint32_t set);
/* Measures one point: returns 0, or -1 when the hardware can't. */
int engine_measure(uint32_t freq, bool with_s21, struct reading *r);
/* The relative gain of each of the four gain steps (reference state at 2.6 GHz), measured at
 * start-up and by the `gains` command; returns 0 when they are known. */
int engine_gains(double gain[4], bool measure_again);
uint32_t engine_battery_mv(void);
/* The MCU's 96-bit unique ID as 24 hex digits, and the core and revision ID registers. */
void engine_uid(char out[25]);
uint32_t engine_mcu_idcode(void);
/* The display's three ID bytes, packed 0x00XXYYZZ. */
uint32_t engine_lcd_id(void);
/* The `lcd` command: looks at the display bus and panel by hand. */
void engine_lcd_probe(int argc, char **argv);
/* Internal flash (image 4): where to read an address (NULL outside the calibration area), the
 * one writer (erases and programs a 2 KB page inside it; NULL, or why not), and the chip's size. */
const uint8_t *engine_flash_map(uint32_t addr);
const char *engine_flash_write_page(uint32_t addr, const uint8_t *data);
uint32_t engine_flash_size_kb(void);
/* True when the host has asked to stop the command running now: a Ctrl-C (0x03) is the next byte
 * received. That byte is taken; anything else stays for the shell. */
bool engine_stop_requested(void);
/* The display, for the sweep screen (image 5): a rectangle of one colour, a rectangle of pixels
 * (RGB565, row by row), and the whole screen sent to the host as the stock `capture` does (800 x
 * 480 pixels, RGB565 low byte first, row by row, nothing else). */
void engine_screen_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color);
void engine_screen_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px);
void engine_screen_capture(void);
/* The touch controller: true while touched, with the raw 12-bit readings (image 5). */
bool engine_touch(uint16_t *rx, uint16_t *ry);
/* Whether a host has the USB port open (configured). */
bool engine_host_connected(void);
/* Milliseconds since start, and microseconds (wrapping after 71 minutes; for timing). */
uint32_t engine_millis(void);
uint32_t engine_micros(void);
/* The SPI flash's FAT volume, read only (image 5): sector n (512 bytes) into buf; false when the
 * flash doesn't answer. And the chip's ID (0xMMDD). */
bool engine_drive_read(uint32_t sector, uint8_t *buf);
uint16_t engine_drive_id(void);
/* Erases and writes one 4 KB block (8 sectors) of it, then reads it back, inside the window in
 * drive_window.h only (image 6). Returns NULL, or why not. */
const char *engine_drive_write_block(uint32_t block, const uint8_t *data);
/* True while the middle button is held (image 5). */
bool engine_middle_button(void);
/* The next byte from the host, or -1 when none has come (image 5, for `update`'s raw bytes). */
int engine_getc(void);
/* Starts the analyser again through the bootloader, as switching it on does (image 5). */
void engine_restart(void);
/* Why the analyser last started ("power-on", "software", ...), and what ended its last run (a
 * fault, a stall the watchdog ended, a restart asked for): 0 characters when nothing is known. */
const char *engine_reset_cause(void);
size_t engine_last_end(char *out, size_t n);
/* What the USB interrupt has had to put right (0.5.11), as text. */
void engine_usb_report(char *out, size_t n);
/* For testing the watchdog on the bench: 0, a deliberate fault; 1, a stall. Both restart it. */
void engine_diag(int what);
/* The beeper, on until switched off (image 5). */
void engine_beep(bool on);
/* Backlight duty 0..1. */
void engine_backlight(double duty);
double engine_backlight_duty(void);

#endif
