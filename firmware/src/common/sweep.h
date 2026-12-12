/* The sweep: its settings, the data arrays the stock shell exposes (`data 0` to `6`), and the
 * calibration kept in RAM (image 3). The arrays hold floats to fit RAM; the maths is double. */
#ifndef SWEEP_H
#define SWEEP_H

#include <stdbool.h>
#include <stdint.h>

#include "engine.h"

#define SWEEP_MIN_POINTS 11
#define SWEEP_MAX_POINTS 301

/* The sweep `sweep` and `scan` keep, and what the display shows of the last point measured. */
struct sweep_settings {
    uint32_t start, stop;
    uint16_t points;
};
extern struct sweep_settings sweep_now;

/* The frequency of point i of n between start and stop, rounded to the hertz. */
uint32_t sweep_frequency(uint32_t start, uint32_t stop, uint16_t points, uint16_t i);

/* Sets the sweep. A change of range or point count switches a worked-out calibration back on,
 * as the stock firmware does (software relies on it). */
void sweep_set(uint32_t start, uint32_t stop, uint16_t points);

/* Raw S11 = (A1 - A3) / A2 and S21 = A4 / A2, the latter brought back to the gain the reference
 * was measured at when the gains are known. */
void sweep_raw(const struct reading *r, struct cplx *s11, struct cplx *s21);

/* Averaging (images 3 on): each point measured this many times and the raw S11 and S21 averaged
 * as complex numbers, as the stock firmware averages its ratios. 1 to SWEEP_MAX_AVERAGING. */
#define SWEEP_MAX_AVERAGING 16
void sweep_set_averaging(uint8_t n);
uint8_t sweep_averaging(void);

/* One point as `scan` and the calibration steps take it: measured `averaging` times, the raw S11
 * and S21 averaged. Returns 0, or -1 when the receiver fails. */
int sweep_measure(uint32_t f, bool with_s21, struct cplx *s11, struct cplx *s21);

/* What `scan` keeps of each point for `data 0` and `data 1`. */
void sweep_store(uint16_t i, uint16_t count, struct cplx s11, struct cplx s21);

/* Point i of data array 0 to 6 for the current sweep: 0 and 1 the last scan's S11 and S21,
 * 2 to 6 the raw readings of open, short, load, through and isolation, resampled to the current
 * sweep (below the calibrated range the first point repeats, above it they are zero, as in the
 * stock firmware). Returns how many points the array has. */
uint16_t sweep_data(int array, uint16_t i, struct cplx *v);

/* ---- calibration, in RAM ---- */

/* A complex number as the arrays keep it. */
struct fcplx {
    float re, im;
};

enum cal_standard { CAL_OPEN, CAL_SHORT, CAL_LOAD, CAL_THRU, CAL_ISOLN, CAL_STANDARDS };

/* The stock words for each standard, in the order `cal` lists them. */
extern const char *const cal_words[CAL_STANDARDS];

/* Empties the calibration: nothing taken, correction off. */
void cal_reset(void);

/* Measures one standard over the current sweep (S11 for open, short and load, S21 for through and
 * isolation). A standard taken over a different sweep than the ones before it starts a new set.
 * Taking a standard undoes a worked-out calibration until `cal done`. Returns 0, -1 when the
 * receiver fails, or -2 when the host stopped it (a Ctrl-C): then the standard isn't taken. */
int cal_take(enum cal_standard which);

/* The same a point at a time (the screen's calibration, which mustn't hold up the shell):
 * cal_begin, then cal_step until it returns 1 (taken) or -1 (the receiver failed, or another
 * step began meanwhile: not taken); cal_abandon stops it, not taken. cal_progress: points done. */
void cal_begin(enum cal_standard which);
int cal_step(void);
void cal_abandon(void);
uint16_t cal_progress(void);

/* Works the calibration out from what was taken and switches it on. Returns NULL, or why not. */
const char *cal_done(void);

/* Switches a worked-out calibration on or off; on has no effect without one. */
void cal_enable(bool on);

uint8_t cal_taken(void);   /* bit n: standard n taken */
/* Counts the changes of the calibration (a step begun, reset, worked out, restored), so whoever
 * noted where it came from can tell whether it is still the same one. */
uint32_t cal_generation(void);
bool cal_is_done(void);
bool cal_is_on(void);
struct sweep_settings cal_range(void);

/* For storage (image 4): a standard's raw readings, SWEEP_MAX_POINTS long, of which the
 * calibration's sweep uses the first ones. */
struct fcplx *cal_standard(enum cal_standard which);

/* Puts a stored calibration back after its readings were copied into cal_standard(): its sweep,
 * what was taken. Works it out, switches it on and makes its sweep the current one, as the stock
 * firmware's recall does. Returns NULL, or why not (then nothing is calibrated). */
const char *cal_restore(struct sweep_settings range, uint8_t taken_mask);

/* Corrected S11 and S21 at f from raw readings. Returns false, and zeros, outside the calibrated
 * range: the stock firmware answers zeros there, and software reads zeros as "outside". */
bool cal_correct(uint32_t f, struct cplx raw11, struct cplx raw21, struct cplx *s11, struct cplx *s21);

#endif
