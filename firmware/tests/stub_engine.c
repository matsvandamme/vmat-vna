/* A simulated receiver for the host builds: an antenna resonant at 868 MHz on port 1, half the
 * signal through to port 2, and a fixed leak into state 3. */

#include <math.h>
#include <string.h>

#include "../src/common/engine.h"

int stub_measurements;

int engine_measure(uint32_t freq, bool with_s21, struct reading *r)
{
    stub_measurements++;
    double f = freq, f0 = 868e6;
    /* S11 of a series resonance of 46 ohm, Q 14. */
    double zr = 46, zi = 46 * 14 * (f / f0 - f0 / f);
    double nr = zr - 50, ni = zi, dr = zr + 50, di = zi;
    double d = dr * dr + di * di;
    double gr = (nr * dr + ni * di) / d, gi = (ni * dr - nr * di) / d;
    memset(r, 0, sizeof *r);
    r->a2.re = 2.0e9;
    r->a2.im = 1.0e9;
    r->a3.re = 1.0e8;
    r->a3.im = -5.0e7;
    /* A1 = A3 + A2 x S11, so that (A1 - A3) / A2 = S11. */
    r->a1.re = r->a3.re + r->a2.re * gr - r->a2.im * gi;
    r->a1.im = r->a3.im + r->a2.re * gi + r->a2.im * gr;
    if (with_s21) {
        r->a4.re = r->a2.re * 0.5;
        r->a4.im = r->a2.im * 0.5;
    }
    r->gain_band = r->gain_used = 1;
    return 0;
}

int engine_gains(double gain[4], bool measure_again)
{
    (void)measure_again;
    for (int i = 0; i < 4; i++) gain[i] = 1e9 * pow(2, i);
    return 0;
}

uint32_t engine_battery_mv(void) { return 3910; }

void engine_uid(char out[25]) { strcpy(out, "0123456789ABCDEF01234567"); }

uint32_t engine_mcu_idcode(void) { return 0x20036410; }

uint32_t engine_lcd_id(void) { return 0x008000; }

void engine_lcd_probe(int argc, char **argv)
{
    (void)argc;
    (void)argv;
}

static double duty = 0.5;
void engine_backlight(double d) { duty = d; }
double engine_backlight_duty(void) { return duty; }
