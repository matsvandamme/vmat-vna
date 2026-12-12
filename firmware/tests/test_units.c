/* Host tests of the firmware's portable parts: ADF4350 settings, number output, the detector
 * and sweep frequencies. Built and run by firmware/test.sh. */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../src/common/adf4350.h"
#include "../src/common/commands.h"
#include "../src/common/detector.h"
#include "../src/common/out.h"
#include "../src/common/plot.h"

static int checks, failures;

#define CHECK(cond, ...)                                       \
    do {                                                       \
        checks++;                                              \
        if (!(cond)) {                                         \
            failures++;                                        \
            printf("  FAIL %s:%d: ", __FILE__, __LINE__);      \
            printf(__VA_ARGS__);                               \
            printf("\n");                                      \
        }                                                      \
    } while (0)

/* The ADF4350 values established from the stock firmware (docs/firmware-hardware.md, section 2),
 * worked out by hand for a few frequencies. */
static void test_adf4350(void)
{
    static const struct {
        uint32_t khz, r0, r4;
        uint8_t divider;
    } cases[] = {
        /* 868 MHz: /4, x = 868000 * 4 / 12 = 289333: INT 144, FRAC 1333; +2 dBm. */
        {868000, (144u << 15) | (1333u << 3), 0x00A55034, 4},
        /* The LO 12 kHz above: x = 289337: FRAC 1337. */
        {868012, (144u << 15) | (1337u << 3), 0x00A55034, 4},
        /* 2.6 GHz: /1, x = 216666: INT 108, FRAC 666; +5 dBm, divider code 0. */
        {2600000, (108u << 15) | (666u << 3), 0x0085503C, 1},
        /* 1.5 GHz: /2, x = 250000: INT 125, FRAC 0; +5 dBm. */
        {1500000, (125u << 15), 0x0095503C, 2},
        /* 500 MHz: /8, x = 333333: INT 166, FRAC 1333; +2 dBm. */
        {500000, (166u << 15) | (1333u << 3), 0x00B55034, 8},
        /* 140 MHz: /16, x = 186666: INT 93, FRAC 666. */
        {140000, (93u << 15) | (666u << 3), 0x00C55034, 16},
        /* 1.2 GHz is where the power steps up. */
        {1199999, 0, 0x00955034, 2},
        {1200000, 0, 0x0095503C, 2},
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        struct adf4350_setting s;
        CHECK(adf4350_setting(cases[i].khz, &s) == 0, "%u kHz in range", cases[i].khz);
        if (cases[i].r0) CHECK(s.r0 == cases[i].r0, "%u kHz: R0 %08X, want %08X", cases[i].khz, s.r0, cases[i].r0);
        CHECK(s.r4 == cases[i].r4, "%u kHz: R4 %08X, want %08X", cases[i].khz, s.r4, cases[i].r4);
        CHECK(s.divider == cases[i].divider, "%u kHz: divider %u", cases[i].khz, s.divider);
    }
    /* Everywhere: VCO between 2.16 and 4.4 GHz, and the LO exactly 12 kHz above the stimulus. */
    int bad = 0;
    for (uint32_t khz = 135000; khz <= 3000000; khz += 997) {
        struct adf4350_setting a, b;
        adf4350_setting(khz, &a);
        adf4350_setting(khz + 12, &b);
        uint32_t xa = a.integer * 2000u + a.frac, xb = b.integer * 2000u + b.frac;
        double vco = xa * 12e3;
        if (vco < 2.16e9 || vco > 4.4e9 || a.divider != b.divider || xb - xa != a.divider || a.integer < 75) bad++;
    }
    CHECK(bad == 0, "%d frequencies with the VCO out of range or the LO not 12 kHz above", bad);
    struct adf4350_setting s;
    CHECK(adf4350_setting(5000000, &s) != 0, "above the range");
}

static char outbuf[4096];
static size_t outlen;
static void capture(const char *s, size_t n)
{
    if (outlen + n < sizeof outbuf) {
        memcpy(outbuf + outlen, s, n);
        outlen += n;
        outbuf[outlen] = 0;
    }
}

static const char *fixed(double v, int d)
{
    static char b[40];
    b[fmt_fixed(b, v, d)] = 0;
    return b;
}

static void test_output(void)
{
    CHECK(strcmp(fixed(-0.662474, 6), "-0.662474") == 0, "%s", fixed(-0.662474, 6));
    CHECK(strcmp(fixed(0.6265995, 6), "0.626600") == 0, "rounding: %s", fixed(0.6265995, 6));
    CHECK(strcmp(fixed(-0.0000001, 6), "0.000000") == 0, "no minus on zero: %s", fixed(-0.0000001, 6));
    CHECK(strcmp(fixed(1.9999996, 6), "2.000000") == 0, "carry: %s", fixed(1.9999996, 6));
    CHECK(strcmp(fixed(12.5, 0), "13") == 0, "no decimals: %s", fixed(12.5, 0));
    CHECK(strcmp(fixed(0.000012, 6), "0.000012") == 0, "leading zeros: %s", fixed(0.000012, 6));
    char b[16];
    b[fmt_hex(b, 0x008000, 6)] = 0;
    CHECK(strcmp(b, "008000") == 0, "hex: %s", b);
    outlen = 0;
    out_set(capture);
    out_u32(3000000000u);
    out_char(' ');
    out_i32(-42);
    CHECK(strcmp(outbuf, "3000000000 -42") == 0, "%s", outbuf);
}

/* A 12 kHz tone at 300 kS/s: 25 samples a cycle. */
static void tone(uint16_t *ring, double dc, double amplitude, double phase)
{
    for (int n = 0; n < DET_RING; n++) ring[n] = (uint16_t)lrint(dc + amplitude * cos(2 * M_PI * n / DET_CYCLE + phase));
}

static void test_detector(void)
{
    static uint16_t ring[DET_RING];
    int64_t re, im;
    for (int sign = -1; sign <= 1; sign += 2) {
        detector_init(sign);
        long sc = 0, ss = 0;
        for (int n = 0; n < DET_BLOCK; n++) {
            sc += det_cos[n];
            ss += det_sin[n];
        }
        CHECK(sc == 0 && ss == 0, "tables sum to zero (%ld, %ld)", sc, ss);

        /* DC drops out exactly. */
        for (int n = 0; n < DET_RING; n++) ring[n] = 2048;
        detector_block(ring, 150, &re, &im);
        CHECK(re == 0 && im == 0, "DC alone gives %lld %lld", (long long)re, (long long)im);

        /* A tone of amplitude A and phase phi comes out as A x 400000 x e^(-j sign phi). */
        double A = 1000, phi = 0.7;
        tone(ring, 2048, A, phi);
        detector_block(ring, 150, &re, &im);
        double mag = hypot((double)re, (double)im), ph = atan2((double)im, (double)re);
        CHECK(fabs(mag / (A * DET_AMPLITUDE * 12.5) - 1) < 2e-3, "magnitude %.0f", mag);
        CHECK(fabs(ph + sign * phi) < 2e-3, "sign %d: phase %.4f, want %.4f", sign, ph, -sign * phi);

        /* A block that wraps round the ring reads the same as one that doesn't. */
        int64_t re2, im2;
        detector_block(ring, 25, &re2, &im2);
        CHECK(llabs(re2 - re) < 64 && llabs(im2 - im) < 64, "wrapped block %lld %lld vs %lld %lld", (long long)re2,
              (long long)im2, (long long)re, (long long)im);

        /* Ratios: a second tone at a third of the amplitude, 1 rad later. */
        tone(ring, 2000, A / 3, phi + 1);
        detector_block(ring, 150, &re2, &im2);
        double r_re = ((double)re2 * re + (double)im2 * im) / ((double)re * re + (double)im * im);
        double r_im = ((double)im2 * re - (double)re2 * im) / ((double)re * re + (double)im * im);
        CHECK(fabs(hypot(r_re, r_im) - 1.0 / 3) < 1e-3, "ratio magnitude %.4f", hypot(r_re, r_im));
        CHECK(fabs(atan2(r_im, r_re) + sign * 1.0) < 2e-3, "ratio phase %.4f", atan2(r_im, r_re));

        /* A full-scale tone doesn't overflow. */
        tone(ring, 2047.5, 2047.5, 0);
        detector_block(ring, 300, &re, &im);
        CHECK(fabs(hypot((double)re, (double)im) / (2047.5 * DET_AMPLITUDE * 12.5) - 1) < 2e-3, "full scale");
    }
    detector_init(1);
    /* Blocks end on a whole IF cycle. */
    CHECK(detector_aligned_end(0) == 0 && detector_aligned_end(24) == 0 && detector_aligned_end(25) == 25 &&
              detector_aligned_end(299) == 275,
          "aligned ends");
}

static void test_frequencies(void)
{
    CHECK(sweep_frequency(700000000, 1000000000, 101, 0) == 700000000, "first");
    CHECK(sweep_frequency(700000000, 1000000000, 101, 100) == 1000000000, "last");
    CHECK(sweep_frequency(700000000, 1000000000, 101, 1) == 703000000, "step");
    CHECK(sweep_frequency(50000, 3000000000u, 301, 300) == 3000000000u, "the full band");
    CHECK(sweep_frequency(1000000, 1000003, 3, 1) == 1000002, "rounded: %u", sweep_frequency(1000000, 1000003, 3, 1));
    CHECK(sweep_frequency(868000000, 868000000, 11, 5) == 868000000, "one frequency");
}

/* The impedance the screen's readout gives for a reflection: against Z = 50 (1 + G) / (1 - G)
 * worked out for impedances with both parts. */
static void test_impedance(void)
{
    static const double z[][2] = {{50, 0}, {46, 0}, {25, 30}, {100, -75}, {12.5, -3}, {40.3, 7.1}};
    for (size_t i = 0; i < sizeof z / sizeof z[0]; i++) {
        /* G = (Z - 50) / (Z + 50) */
        double nr = z[i][0] - 50, ni = z[i][1], dr = z[i][0] + 50, di = z[i][1], dd = dr * dr + di * di;
        struct cplx g = {(nr * dr + ni * di) / dd, (ni * dr - nr * di) / dd};
        double r, x;
        plot_impedance(g, &r, &x);
        CHECK(fabs(r - z[i][0]) < 1e-9 && fabs(x - z[i][1]) < 1e-9, "Z %g%+gj gave %g%+gj", z[i][0], z[i][1], r, x);
    }
    double r, x;
    plot_impedance((struct cplx){1, 0}, &r, &x);
    CHECK(r >= 1e5, "an open: very high");
}

int main(void)
{
    test_impedance();
    test_adf4350();
    test_output();
    test_detector();
    test_frequencies();
    if (failures) printf("FAIL test_units: %d of %d checks failed\n", failures, checks);
    else printf("ok   test_units: %d checks\n", checks);
    return failures != 0;
}
