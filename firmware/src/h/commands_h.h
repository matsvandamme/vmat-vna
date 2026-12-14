/* The NanoVNA-H open firmware's shell commands. */
#ifndef COMMANDS_H_H
#define COMMANDS_H_H

#include <stdbool.h>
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

/* Image 5. The analyser's own sweep, a point at a time (from the main loop while no host is
 * busy, unless paused): measures the next point; true when that finished a sweep. */
bool commands_h_own_step(void);
/* The sweep the screen shows: the last whole one, its own or a host's scan; S11 as measured
 * (corrected when the calibration was applied). n is 0 before the first. outside: corrected
 * points beyond the calibration's range, read as zeros. */
#define H_GAMMA_ONE 8192
struct h_point {
    int16_t g[2];             /* S11, re and im, times H_GAMMA_ONE */
    int16_t s21_db, s21_deg;  /* |S21| in hundredths of a dB, its phase in hundredths of a degree */
};
struct h_shown {
    const struct h_point *p;
    uint16_t n;
    uint32_t start, stop;
    bool corrected, outside;
    uint32_t serial;  /* counts the sweeps shown, so the screen knows a new one */
};
void commands_h_shown(struct h_shown *out);
/* The analyser's own sweep, and setting it (false when out of range), as `sweep` does. */
void commands_h_sweep(uint32_t *start, uint32_t *stop, uint16_t *points);
bool commands_h_set_sweep(uint32_t start, uint32_t stop, uint16_t points);
/* The calibration: -1 none worked out, 0 off, 1 on; and switching it (as `cal on|off`). */
int commands_h_cal_state(void);
/* The electrical delay the screen takes out (picoseconds) and its average over sweeps (1 to 16),
 * as the F V2's: only the screen. */
int32_t commands_h_edelay(void);
void commands_h_set_edelay(int32_t ps);
uint8_t commands_h_avg_sweeps(void);
void commands_h_set_avg_sweeps(uint8_t n);
/* The analyser's own sweep paused (as `pause` and `resume`). */
bool commands_h_paused(void);
void commands_h_set_paused(bool on);
/* The slot the calibration in use came from or went to (-1: none, or not since worked out). */
int commands_h_cal_slot(void);

/* The calibration from the screen's menu, as `cal`, `save` and `recall` do it. The standards, in
 * `cal`'s order; a standard measured over the analyser's own sweep (progress called after each
 * point, and true from it stops): 0, or 1 the receiver failed, 2 stopped (by the host's Ctrl-C or
 * progress; the standard isn't taken), 3 the sweep changed since the last standard;
 * those taken over the sweep as it is (bit per standard); worked out (NULL, or why not); reset. */
enum { H_CAL_LOAD, H_CAL_OPEN, H_CAL_SHORT, H_CAL_THRU, H_CAL_ISOLN, H_CAL_STANDARDS };
int commands_h_cal_measure(int k, bool (*progress)(uint16_t done, uint16_t total));
uint8_t commands_h_cal_taken(void);
const char *commands_h_cal_done(void);
void commands_h_cal_reset(void);
/* Slot n: kept (NULL, or why not); recalled (0, 1 empty, -1 damaged). */
const char *commands_h_save(int n);
int commands_h_recall(int n);
void commands_h_cal_switch(bool on);

#endif
