/* The shell's commands for the image being built (IMAGE 1 or 2). */
#ifndef COMMANDS_H
#define COMMANDS_H

#include <stdint.h>

#include "shell.h"

extern const struct shell_cmd commands[];

/* The sweep `sweep` and `scan` keep, and what the display shows of the last point measured. */
struct sweep_settings {
    uint32_t start, stop;
    uint16_t points;
};
extern struct sweep_settings sweep_now;

/* The frequency of point i of n between start and stop, rounded to the hertz. */
uint32_t sweep_frequency(uint32_t start, uint32_t stop, uint16_t points, uint16_t i);

#endif
