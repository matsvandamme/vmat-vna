/* The NanoVNA-H open firmware's shell commands. */
#ifndef COMMANDS_H_H
#define COMMANDS_H_H

#include <stddef.h>
#include <stdint.h>

#include "../common/shell.h"

/* The command table, ended by an entry whose name is NULL. */
extern const struct shell_cmd h_commands[];

/* Hands the command table to the shell (src/common/shell.c). */
void commands_h_init(void);

/* For the screen: how many scans so far, and the last one's points and range (0 points: none);
 * the calibration as `cal` says it ("load open short cal'ed", "none"; "" before image 3). */
void commands_h_last_scan(uint32_t *scans, uint16_t *points, uint32_t *start, uint32_t *stop);
void commands_h_cal_text(char *out, size_t n);

#endif
