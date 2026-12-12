#include "sweep.h"

#include <math.h>
#include <string.h>

#include "calibration.h"
#if IMAGE >= 5
#include "ui.h"
#endif

struct sweep_settings sweep_now = {50000, 900000000, 101};

uint32_t sweep_frequency(uint32_t start, uint32_t stop, uint16_t points, uint16_t i)
{
    if (points < 2) return start;
    if (stop < start) return start;
    uint64_t span = (uint64_t)(stop - start);
    return start + (uint32_t)((span * i + (points - 1) / 2) / (points - 1));
}

static struct fcplx pack(struct cplx v) { return (struct fcplx){(float)v.re, (float)v.im}; }
static struct cplx unpack(struct fcplx v) { return (struct cplx){v.re, v.im}; }

/* The last scan, for `data 0` and `data 1`. */
static struct fcplx data_s11[SWEEP_MAX_POINTS], data_s21[SWEEP_MAX_POINTS];
static uint16_t data_count;

/* The calibration: raw readings of each standard over the calibration's own sweep. */
static struct fcplx standard[CAL_STANDARDS][SWEEP_MAX_POINTS];
static struct sweep_settings cal_sweep;
static uint8_t taken;
static bool done, on;

const char *const cal_words[CAL_STANDARDS] = {"open", "short", "load", "thru", "isoln"};

static bool same(struct sweep_settings a, struct sweep_settings b)
{
    return a.start == b.start && a.stop == b.stop && a.points == b.points;
}

void sweep_set(uint32_t start, uint32_t stop, uint16_t points)
{
    struct sweep_settings next = {start, stop, points};
    if (!same(next, sweep_now) && done) on = true;
    sweep_now = next;
}

void sweep_raw(const struct reading *r, struct cplx *s11, struct cplx *s21)
{
    *s11 = c_div(c_sub(r->a1, r->a3), r->a2);
    *s21 = c_div(r->a4, r->a2);
    double g[4];
    if (r->gain_used != r->gain_band && engine_gains(g, false) == 0 && g[r->gain_used] > 0) {
        double k = g[r->gain_band] / g[r->gain_used];
        s21->re *= k;
        s21->im *= k;
    }
}

static uint8_t averaging = 1;

void sweep_set_averaging(uint8_t n)
{
    if (n < 1) n = 1;
    if (n > SWEEP_MAX_AVERAGING) n = SWEEP_MAX_AVERAGING;
    averaging = n;
}

uint8_t sweep_averaging(void) { return averaging; }

int sweep_measure(uint32_t f, bool with_s21, struct cplx *s11, struct cplx *s21)
{
    struct cplx sum11 = {0, 0}, sum21 = {0, 0};
    for (uint8_t k = 0; k < averaging; k++) {
        struct reading r;
        if (engine_measure(f, with_s21, &r) != 0) return -1;
        struct cplx a, b;
        sweep_raw(&r, &a, &b);
        sum11 = c_add(sum11, a);
        sum21 = c_add(sum21, b);
    }
    *s11 = (struct cplx){sum11.re / averaging, sum11.im / averaging};
    *s21 = (struct cplx){sum21.re / averaging, sum21.im / averaging};
    return 0;
}

void sweep_store(uint16_t i, uint16_t count, struct cplx s11, struct cplx s21)
{
    if (i >= SWEEP_MAX_POINTS) return;
    data_s11[i] = pack(s11);
    data_s21[i] = pack(s21);
    data_count = count;
}

/* Where f falls on the calibration's sweep: point i and the fraction t towards point i + 1.
 * False outside it. */
static bool cal_position(uint32_t f, uint16_t *i, double *t)
{
    if (f < cal_sweep.start || f > cal_sweep.stop) return false;
    if (cal_sweep.stop == cal_sweep.start || cal_sweep.points < 2) {
        *i = 0;
        *t = 0;
        return true;
    }
    double x = (double)(f - cal_sweep.start) * (cal_sweep.points - 1) / (double)(cal_sweep.stop - cal_sweep.start);
    uint16_t k = (uint16_t)x;
    if (k >= cal_sweep.points - 1) k = (uint16_t)(cal_sweep.points - 2);
    *i = k;
    *t = x - k;
    /* The grid is rounded to the hertz: snap to a point that is the frequency. */
    if (sweep_frequency(cal_sweep.start, cal_sweep.stop, cal_sweep.points, k) == f) *t = 0;
    else if (sweep_frequency(cal_sweep.start, cal_sweep.stop, cal_sweep.points, (uint16_t)(k + 1)) == f) *t = 1;
    return true;
}

uint16_t sweep_data(int array, uint16_t i, struct cplx *v)
{
    *v = (struct cplx){0, 0};
    if (array == 0 || array == 1) {
        if (i < data_count) *v = unpack(array ? data_s21[i] : data_s11[i]);
        return data_count;
    }
    int which = array - 2;
    if (which < 0 || which >= CAL_STANDARDS || !(taken & (1u << which))) return sweep_now.points;
    uint32_t f = sweep_frequency(sweep_now.start, sweep_now.stop, sweep_now.points, i);
    uint16_t k;
    double t;
    if (f < cal_sweep.start) {
        *v = unpack(standard[which][0]);
    } else if (cal_position(f, &k, &t)) {
        struct cplx a = unpack(standard[which][k]);
        struct cplx b = unpack(standard[which][t > 0 ? k + 1 : k]);
        *v = (struct cplx){a.re + (b.re - a.re) * t, a.im + (b.im - a.im) * t};
    }
    return sweep_now.points;
}

static uint32_t changes;  /* raised by every change of the calibration in use */
uint32_t cal_generation(void) { return changes; }

void cal_reset(void)
{
    changes++;
    taken = 0;
    done = on = false;
}

static int taking = -1;      /* the standard being measured a point at a time, or -1 */
static uint16_t take_point;

void cal_begin(enum cal_standard which)
{
    if (which >= CAL_STANDARDS) return;
    changes++;
    if (taken && !same(cal_sweep, sweep_now)) taken = 0;  /* a new range: a new set */
    cal_sweep = sweep_now;
    done = on = false;
    taken &= (uint8_t)~(1u << which);  /* its old readings are being replaced */
    taking = which;
    take_point = 0;
}

int cal_step(void)
{
    if (taking < 0) return -1;
    bool transmission = taking == CAL_THRU || taking == CAL_ISOLN;
    uint32_t f = sweep_frequency(cal_sweep.start, cal_sweep.stop, cal_sweep.points, take_point);
    struct cplx s11, s21;
    if (sweep_measure(f, transmission, &s11, &s21) != 0) {
        taking = -1;
        return -1;
    }
    standard[taking][take_point] = pack(transmission ? s21 : s11);
    if (++take_point < cal_sweep.points) return 0;
    taken |= (uint8_t)(1u << taking);
    taking = -1;
    return 1;
}

void cal_abandon(void) { taking = -1; }

uint16_t cal_progress(void) { return take_point; }

int cal_take(enum cal_standard which)
{
    if (which >= CAL_STANDARDS) return -1;
    cal_begin(which);
    for (;;) {
#if IMAGE >= 5
        if (engine_stop_requested() || ui_host_busy(take_point, cal_sweep.points)) {
#else
        if (engine_stop_requested()) {
#endif
            cal_abandon();
            return -2;
        }
        int r = cal_step();
        if (r) return r > 0 ? 0 : -1;
    }
}

/* The error terms at calibration point i. */
static bool terms_at(uint16_t i, struct cal_terms *t)
{
    if (!cal_one_port(unpack(standard[CAL_OPEN][i]), unpack(standard[CAL_SHORT][i]), unpack(standard[CAL_LOAD][i]), t))
        return false;
    if (taken & (1u << CAL_ISOLN)) t->ex = unpack(standard[CAL_ISOLN][i]);
    /* The through is taken as matched and without delay: its reading less the leak is the tracking. */
    if (taken & (1u << CAL_THRU)) t->et = c_sub(unpack(standard[CAL_THRU][i]), t->ex);
    return true;
}

const char *cal_done(void)
{
    const uint8_t reflect = (1u << CAL_OPEN) | (1u << CAL_SHORT) | (1u << CAL_LOAD);
    if ((taken & reflect) != reflect) return "cal done: needs open, short and load";
    struct cal_terms t;
    for (uint16_t i = 0; i < cal_sweep.points; i++) {
        if (!terms_at(i, &t)) return "cal done: open, short and load read alike; check the standards";
    }
    changes++;
    done = on = true;
    return 0;
}

void cal_enable(bool want) { on = want && done; }

uint8_t cal_taken(void) { return taken; }
bool cal_is_done(void) { return done; }
bool cal_is_on(void) { return on; }
struct sweep_settings cal_range(void) { return cal_sweep; }

struct fcplx *cal_standard(enum cal_standard which) { return standard[which]; }

const char *cal_restore(struct sweep_settings range, uint8_t taken_mask)
{
    changes++;
    cal_sweep = range;
    taken = taken_mask;
    done = on = false;
    const char *why = cal_done();
    if (why) {
        cal_reset();
        return why;
    }
    sweep_now = range;
    return 0;
}

bool cal_correct(uint32_t f, struct cplx raw11, struct cplx raw21, struct cplx *s11, struct cplx *s21)
{
    uint16_t i;
    double frac;
    struct cal_terms t;
    if (!done || !cal_position(f, &i, &frac) || !terms_at(i, &t)) {
        *s11 = *s21 = (struct cplx){0, 0};
        return false;
    }
    if (frac > 0) {
        struct cal_terms next;
        if (!terms_at((uint16_t)(i + 1), &next)) {
            *s11 = *s21 = (struct cplx){0, 0};
            return false;
        }
        cal_lerp(&t, &next, frac, &t);
    }
    *s11 = cal_reflection(raw11, &t);
    *s21 = cal_transmission(raw21, *s11, &t);
    return true;
}
