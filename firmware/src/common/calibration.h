/* Calibration maths for the one-path analyser: the three-term error model for S11 (directivity
 * e00, source match e11, delta = e00 e11 - e10e01) and an enhanced-response correction for S21
 * (transmission tracking et, isolation ex). The same maths as the project's vnacal.py, with
 * ideal standards: open +1, short -1, load 0, a matched through. */
#ifndef CALIBRATION_H
#define CALIBRATION_H

#include <stdbool.h>

#include "engine.h"

struct cal_terms {
    struct cplx e00, e11, delta;
    struct cplx et, ex;   /* et is zero without a through */
};

/* How far apart (as raw reflections) the open, short and load must read at every point for the
 * set to be solved: identical "standards" are refused instead of giving a meaningless answer.
 * The NanoVNA-H's raw readings are about twenty times smaller than the F V2's (on the bench, an
 * open, a short and a load 0.02 to 0.06 apart, with a noise of 0.0003 at most): its own. */
#ifdef NANOVNA_H_BOARD
#define CAL_MIN_SPREAD 0.002
#else
#define CAL_MIN_SPREAD 0.05
#endif

/* e00, e11 and delta from the raw readings of an open, a short and a load. Returns false when
 * they read too much alike to solve (CAL_MIN_SPREAD). */
bool cal_one_port(struct cplx open, struct cplx shrt, struct cplx load, struct cal_terms *t);

/* The reflection behind a raw reading. */
struct cplx cal_reflection(struct cplx m, const struct cal_terms *t);

/* The transmission behind a raw reading, given the corrected reflection of the same point.
 * Without a through (et zero) the raw reading comes back with only the isolation taken off. */
struct cplx cal_transmission(struct cplx m, struct cplx s11, const struct cal_terms *t);

/* Linear interpolation of every term: a at t = 0, b at t = 1. */
void cal_lerp(const struct cal_terms *a, const struct cal_terms *b, double t, struct cal_terms *out);

/* Complex helpers the sweep code shares. */
struct cplx c_add(struct cplx a, struct cplx b);
struct cplx c_sub(struct cplx a, struct cplx b);
struct cplx c_mul(struct cplx a, struct cplx b);
struct cplx c_div(struct cplx a, struct cplx b);
double c_abs(struct cplx a);

#endif
