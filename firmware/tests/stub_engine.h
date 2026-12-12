/* The simulated receiver's settings (tests/stub_engine.c). */
#ifndef STUB_ENGINE_H
#define STUB_ENGINE_H

#include <stdbool.h>

enum stub_dut { STUB_ANTENNA, STUB_OPEN, STUB_SHORT, STUB_LOAD, STUB_THRU };

extern int stub_measurements;
extern enum stub_dut stub_dut;
extern bool stub_errors;
extern double stub_noise;
/* Each point takes this long, in microseconds (to test stopping a scan part-way). */
extern int stub_slow_us;
/* Asked by engine_stop_requested; the host shell sets it. */
extern bool (*stub_stop_hook)(void);
extern int (*stub_getc_hook)(void);  /* engine_getc's bytes */
extern int stub_restarts;            /* engine_restart calls */
extern int stub_middle_after;        /* the middle button down after this many reads; -1: never */

/* The device's own S11 and S21 at f, whatever the error terms. */
void stub_truth(double f, double *s11r, double *s11i, double *s21r, double *s21i);

/* The simulated touch controller (image 5): down, with these raw readings. */
extern bool stub_touch_down;
extern int stub_beeps;  /* how many times the beeper was switched on */
extern uint8_t stub_drive[4096 * 512];  /* the SPI flash: 2 MB, wrapping */
extern bool stub_drive_present;
extern int stub_drive_writes, stub_drive_fail_at;
extern uint32_t stub_drive_blocks_written[512];
extern uint16_t stub_touch_x, stub_touch_y;

/* The simulated screen (image 5), RGB565. */
#include <stdint.h>
extern uint16_t stub_screen[480][800];

/* The simulated internal flash (image 4). */
#include <stdint.h>
extern int stub_flash_writes;
extern int stub_flash_fail_after;
extern uint32_t stub_flash_lowest, stub_flash_highest;
void stub_flash_reset(void);
uint8_t *stub_flash_at(uint32_t addr);

#endif
