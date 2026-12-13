/* The simulated NanoVNA-H's controls, for the host tests. */
#ifndef H_STUB_ENGINE_H
#define H_STUB_ENGINE_H

#include <stdbool.h>

enum h_stub_dut { H_DUT_ANTENNA, H_DUT_OPEN, H_DUT_SHORT, H_DUT_LOAD, H_DUT_THRU, H_DUT_NONE };

extern enum h_stub_dut h_stub_dut;
/* The receiver's own error terms on (as an H's raw readings are) or off (ideal). */
extern bool h_stub_errors;
/* Every measurement fails, as with a receiver that doesn't answer. */
extern bool h_stub_fail;
extern long h_stub_measurements;
/* Restarts asked for, and how many of them into DFU. */
extern int h_stub_restarts, h_stub_dfu;
/* h_stop_requested asks this (the host shell's next byte, if it is a Ctrl-C). */
extern bool (*h_stub_stop_hook)(void);

#endif
