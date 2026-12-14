/* The simulated NanoVNA-H's controls, for the host tests. */
#ifndef H_STUB_ENGINE_H
#define H_STUB_ENGINE_H

#include <stdbool.h>
#include <stdint.h>

enum h_stub_dut { H_DUT_ANTENNA, H_DUT_OPEN, H_DUT_SHORT, H_DUT_LOAD, H_DUT_THRU, H_DUT_NONE };

extern enum h_stub_dut h_stub_dut;
/* The receiver's own error terms on (as an H's raw readings are) or off (ideal). */
extern bool h_stub_errors;
/* Every measurement fails, as with a receiver that doesn't answer. */
extern bool h_stub_fail;
extern long h_stub_measurements;
/* Restarts asked for, and how many of them into DFU. */
extern int h_stub_restarts, h_stub_dfu;
/* The simulated flash window (0x08018000 on), the pages written, and a write that fails (and
 * leaves its page erased) once that many have been written; -1: none fails. */
extern uint8_t h_stub_flash[32 * 1024];
extern int h_stub_flash_writes, h_stub_flash_fail_after;
/* The simulated display, row by row. */
extern uint16_t h_stub_screen[240][320];
/* h_stop_requested asks this (the host shell's next byte, if it is a Ctrl-C). */
extern bool (*h_stub_stop_hook)(void);
/* The touch panel: pressed at (x, y) on the screen. */
extern bool h_stub_touch;
/* The jog switch's push, once that many more points of a menu measurement are measured (-1: never). */
extern int h_stub_push_after;
extern int h_stub_touch_x, h_stub_touch_y;

#endif
