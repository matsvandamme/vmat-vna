/* Reads lines of raw readings from stdin and prints what the firmware's calibration maths makes of
 * them, for tests/cal_vs_vnacal.py:
 *   in:  open short load thru isoln m11 m21   (each as re im: 14 numbers)
 *   out: s11 s21 (re im), or "refused" */
#include <stdio.h>

#include "../src/common/calibration.h"

int main(void)
{
    double v[14];
    for (;;) {
        for (int i = 0; i < 14; i++) {
            if (scanf("%lf", &v[i]) != 1) return 0;
        }
        struct cplx c[7];
        for (int i = 0; i < 7; i++) c[i] = (struct cplx){v[2 * i], v[2 * i + 1]};
        struct cal_terms t;
        if (!cal_one_port(c[0], c[1], c[2], &t)) {
            printf("refused\n");
            continue;
        }
        t.ex = c[4];
        t.et = c_sub(c[3], c[4]);
        struct cplx s11 = cal_reflection(c[5], &t);
        struct cplx s21 = cal_transmission(c[6], s11, &t);
        printf("%.15g %.15g %.15g %.15g\n", s11.re, s11.im, s21.re, s21.im);
    }
}
