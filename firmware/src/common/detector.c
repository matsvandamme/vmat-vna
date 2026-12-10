#include "detector.h"

#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

int16_t det_cos[DET_BLOCK];
int16_t det_sin[DET_BLOCK];
static int det_sign = 1;

int detector_sign(void) { return det_sign; }

/* Rounds, then moves the rounding error of the whole table onto its largest entry, so the table
 * sums to exactly zero. */
static void zero_sum(int16_t *t, const double *ideal)
{
    long sum = 0;
    int big = 0;
    for (int n = 0; n < DET_BLOCK; n++) {
        t[n] = (int16_t)lrint(ideal[n]);
        sum += t[n];
        if (fabs(ideal[n]) > fabs(ideal[big])) big = n;
    }
    t[big] = (int16_t)(t[big] - sum);
}

void detector_init(int sign)
{
    double c[DET_BLOCK], s[DET_BLOCK];
    det_sign = sign < 0 ? -1 : 1;
    for (int n = 0; n < DET_BLOCK; n++) {
        double w = 0.5 - 0.5 * cos(2.0 * M_PI * n / DET_BLOCK);   /* periodic Hann */
        double phase = 2.0 * M_PI * n / DET_CYCLE;
        c[n] = DET_AMPLITUDE * w * cos(phase);
        s[n] = DET_AMPLITUDE * w * sin(phase) * det_sign;
    }
    zero_sum(det_cos, c);
    zero_sum(det_sin, s);
}

void detector_block(const uint16_t *ring, int end, int64_t *re, int64_t *im)
{
    int64_t r = 0, i = 0;
    int start = end - DET_BLOCK;
    if (start < 0) start += DET_RING;
    for (int n = 0, k = start; n < DET_BLOCK; n++) {
        int32_t x = ring[k];
        r += (int64_t)x * det_cos[n];
        i += (int64_t)x * det_sin[n];
        if (++k == DET_RING) k = 0;
    }
    *re = r;
    *im = i;
}
