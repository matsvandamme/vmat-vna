#include "calibration.h"

#include <math.h>

struct cplx c_add(struct cplx a, struct cplx b) { return (struct cplx){a.re + b.re, a.im + b.im}; }

struct cplx c_sub(struct cplx a, struct cplx b) { return (struct cplx){a.re - b.re, a.im - b.im}; }

struct cplx c_mul(struct cplx a, struct cplx b)
{
    return (struct cplx){a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re};
}

struct cplx c_div(struct cplx a, struct cplx b)
{
    double d = b.re * b.re + b.im * b.im;
    if (d == 0) return (struct cplx){0, 0};
    return (struct cplx){(a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d};
}

double c_abs(struct cplx a) { return hypot(a.re, a.im); }

bool cal_one_port(struct cplx open, struct cplx shrt, struct cplx load, struct cal_terms *t)
{
    if (c_abs(c_sub(open, shrt)) < CAL_MIN_SPREAD || c_abs(c_sub(open, load)) < CAL_MIN_SPREAD ||
        c_abs(c_sub(shrt, load)) < CAL_MIN_SPREAD)
        return false;
    /* Each standard g gives e00 + g m e11 - g delta = m. With g = 0 for the load, e00 is the load's
     * reading; open (+1) and short (-1) added give 2 e00 + (mo - ms) e11 = mo + ms. */
    t->e00 = load;
    struct cplx two_load = {2 * load.re, 2 * load.im};
    t->e11 = c_div(c_sub(c_add(open, shrt), two_load), c_sub(open, shrt));
    /* From the open: delta = e00 + mo e11 - mo. */
    t->delta = c_sub(c_add(t->e00, c_mul(open, t->e11)), open);
    t->et = t->ex = (struct cplx){0, 0};
    return true;
}

struct cplx cal_reflection(struct cplx m, const struct cal_terms *t)
{
    return c_div(c_sub(m, t->e00), c_sub(c_mul(m, t->e11), t->delta));
}

struct cplx cal_transmission(struct cplx m, struct cplx s11, const struct cal_terms *t)
{
    struct cplx d = c_sub(m, t->ex);
    if (t->et.re == 0 && t->et.im == 0) return d;
    struct cplx one_minus = c_sub((struct cplx){1, 0}, c_mul(t->e11, s11));
    return c_div(c_mul(d, one_minus), t->et);
}

static struct cplx lerp(struct cplx a, struct cplx b, double t)
{
    return (struct cplx){a.re + (b.re - a.re) * t, a.im + (b.im - a.im) * t};
}

void cal_lerp(const struct cal_terms *a, const struct cal_terms *b, double t, struct cal_terms *out)
{
    out->e00 = lerp(a->e00, b->e00, t);
    out->e11 = lerp(a->e11, b->e11, t);
    out->delta = lerp(a->delta, b->delta, t);
    out->et = lerp(a->et, b->et, t);
    out->ex = lerp(a->ex, b->ex, t);
}
