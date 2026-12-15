#include "si5351_h.h"

#include <stdbool.h>

/* Registers and bits (Silicon Labs AN619). */
#define REG_OUTPUT_ENABLE 3
#define REG_CLK0_CONTROL 16
#define REG_PLL_A 26
#define REG_PLL_B 34
#define REG_MS0 42
#define REG_PLL_RESET 177
#define REG_CRYSTAL_LOAD 183
#define CLK_POWERDOWN 0x80
#define CLK_INTEGER 0x40
#define CLK_PLL_B 0x20
#define CLK_FROM_MS 0x0C
#define MS_DIVBY4 0x0C
#define R_DIV_1 0x00
#define R_DIV_8 0x30
#define R_DIV_64 0x60
/* 8 pF, and bits 5:0 as AN619 asks them written (010010). */
#define CRYSTAL_LOAD_8PF 0x92
/* Both PLLs reset: the value hugen79's firmware writes on a change of band. */
#define PLL_RESET_BOTH 0xAC
#define PLL_A 0
#define PLL_B 1
#define DRIVE_2MA 0

struct plan {
    struct si5351h_write *w;
    int n, max;
};

static void put(struct plan *p, uint8_t reg, const uint8_t *data, uint8_t len)
{
    if (p->n >= p->max) {
        p->n = p->max + 1;  /* too many: the caller gets -1 */
        return;
    }
    struct si5351h_write *w = &p->w[p->n++];
    w->reg = reg;
    w->len = len;
    for (uint8_t i = 0; i < len; i++) w->data[i] = data[i];
}

static void put1(struct plan *p, uint8_t reg, uint8_t v) { put(p, reg, &v, 1); }

static uint32_t gcd(uint32_t x, uint32_t y)
{
    while (y) {
        uint32_t z = x % y;
        x = y;
        y = z;
    }
    return x;
}

/* The eight bytes of a divider a + b / c (AN619 sections 3.2 and 4.1); `extra` goes with P1's top
 * bits (an output's R divider and divide-by-4). */
static void ratio_bytes(uint32_t a, uint32_t b, uint32_t c, uint8_t extra, uint8_t out[8])
{
    uint32_t p1, p2, p3;
    if (extra & MS_DIVBY4) {
        p1 = p2 = 0;
        p3 = 1;
    } else {
        uint32_t f = (128u * b) / c;
        p1 = 128u * a + f - 512u;
        p2 = 128u * b - c * f;
        p3 = c;
    }
    out[0] = (uint8_t)(p3 >> 8);
    out[1] = (uint8_t)p3;
    out[2] = (uint8_t)(((p1 >> 16) & 3) | extra);
    out[3] = (uint8_t)(p1 >> 8);
    out[4] = (uint8_t)p1;
    out[5] = (uint8_t)(((p3 >> 12) & 0xF0) | ((p2 >> 16) & 0x0F));
    out[6] = (uint8_t)(p2 >> 8);
    out[7] = (uint8_t)p2;
}

/* num / denom (below 1) as a fraction whose denominator fits the chip's 20 bits: exact when the
 * reduced one fits, else the nearest b / 1048575. (hugen79's firmware halves both until it fits,
 * which can be off by tens of hertz at the 7th harmonic.) Returns false when it rounds up to 1. */
#define DENOM_MAX 1048575u
static bool reduce(uint32_t *num, uint32_t *denom)
{
    uint32_t k = *num ? gcd(*num, *denom) : *denom;
    *num /= k;
    *denom /= k;
    if (*denom <= DENOM_MAX) return true;
    uint32_t b = (uint32_t)(((uint64_t)*num * DENOM_MAX + *denom / 2) / *denom);
    *num = b;
    *denom = DENOM_MAX;
    return b < DENOM_MAX;
}

static void pll(struct plan *p, int which, uint32_t mult, uint32_t num, uint32_t denom)
{
    uint8_t b[8];
    if (num == 0) denom = 1;
    ratio_bytes(mult, num, denom, 0, b);
    put(p, which == PLL_B ? REG_PLL_B : REG_PLL_A, b, 8);
}

static void multisynth(struct plan *p, int out, int which, uint32_t div, uint32_t num, uint32_t denom, uint8_t rdiv,
                       uint8_t drive)
{
    uint8_t b[8];
    if (num == 0) denom = 1;
    ratio_bytes(div, num, denom, (uint8_t)(rdiv | (div == 4 ? MS_DIVBY4 : 0)), b);
    put(p, (uint8_t)(REG_MS0 + 8 * out), b, 8);
    uint8_t ctl = (uint8_t)(drive | CLK_FROM_MS);
    if (which == PLL_B) ctl |= CLK_PLL_B;
    if (num == 0) ctl |= CLK_INTEGER;
    put1(p, (uint8_t)(REG_CLK0_CONTROL + out), ctl);
}

/* An output at freq from a PLL running at pll_hz: a fractional divider. */
static void from_pll(struct plan *p, int out, int which, uint32_t pll_hz, uint32_t freq, uint8_t rdiv, uint8_t drive)
{
    uint32_t div = pll_hz / freq, num = pll_hz - freq * div, denom = freq;
    if (!reduce(&num, &denom)) {
        div++;
        num = 0;
    }
    multisynth(p, out, which, div, num, denom, rdiv, drive);
}

/* An output at freq through an integer divider `div`, its PLL set to freq x div. */
static void with_div(struct plan *p, int out, int which, uint32_t freq, uint32_t div, uint8_t drive)
{
    uint32_t pll_hz = freq * div, mult = pll_hz / SI5351H_XTAL_HZ, num = pll_hz - mult * SI5351H_XTAL_HZ;
    uint32_t denom = SI5351H_XTAL_HZ;
    if (!reduce(&num, &denom)) {
        mult++;
        num = 0;
    }
    pll(p, which, mult, num, denom);
    multisynth(p, out, which, div, 0, 1, R_DIV_1, drive);
}

static void outputs_off(struct plan *p)
{
    static const uint8_t off[3] = {CLK_POWERDOWN, CLK_POWERDOWN, CLK_POWERDOWN};
    put1(p, REG_OUTPUT_ENABLE, 0xFF);
    put(p, REG_CLK0_CONTROL, off, 3);
}

int si5351h_init_plan(struct si5351h_write *w, int max)
{
    struct plan p = {w, 0, max};
    outputs_off(&p);
    put1(&p, REG_CRYSTAL_LOAD, CRYSTAL_LOAD_8PF);
    pll(&p, PLL_A, SI5351H_PLL_HZ / SI5351H_XTAL_HZ, 0, 1);
    put1(&p, REG_PLL_RESET, 0xA0);
    multisynth(&p, 2, PLL_A, SI5351H_PLL_HZ / SI5351H_MCLK_HZ, 0, 1, R_DIV_1, DRIVE_2MA);
    put1(&p, REG_OUTPUT_ENABLE, 0x00);
    return p.n > max ? -1 : p.n;
}

static uint32_t seventh_hz = SI5351H_SEVENTH_HZ;

void si5351h_set_seventh(uint32_t hz) { seventh_hz = hz; }

uint32_t si5351h_seventh(void) { return seventh_hz; }

void si5351h_harmonics(uint32_t f, uint32_t *rf, uint32_t *lo)
{
    if (seventh_hz && f >= seventh_hz) {
        *rf = 7;
        *lo = 9;
    } else if (f >= 3 * SI5351H_HARMONIC_HZ) {
        *rf = 5;
        *lo = 7;
    } else if (f >= SI5351H_HARMONIC_HZ) {
        *rf = 3;
        *lo = 5;
    } else {
        *rf = *lo = 1;
    }
}

/* The LO's own even divider from 4, its PLL kept from 600 MHz: in the harmonic bands the LO runs at
 * f / 5 or f / 7, far below the stimulus, and with the stimulus's divider (hugen79's plan) its PLL
 * fell to 360 MHz. On the bench H a PLL that low didn't always lock when stepped to from the point
 * before (a load read 0.0005 instead of 0.018 at 868 MHz until a change of band reset it). The
 * stimulus's own PLL is 600 MHz to 1.1 GHz by its divider (6 or 4) up to 1.375 GHz. */
#define PLL_MIN_HZ 600000000u
static uint32_t lo_divider(uint32_t lo)
{
    uint32_t d = 4;
    while ((uint64_t)lo * d < PLL_MIN_HZ) d += 2;
    return d;
}

int si5351h_plan(uint32_t f, uint32_t offset, uint8_t drive, int *band, int *extra_blocks, struct si5351h_write *w, int max)
{
    if (f < 10000 || f > 1600000000u || drive > 3) return -1;
    struct plan p = {w, 0, max};
    uint32_t rf_h, lo_h;
    si5351h_harmonics(f, &rf_h, &lo_h);
    uint32_t rf = f / rf_h, lo = (f + offset) / lo_h;
    int b = rf <= 100000000u ? 0 : rf < 150000000u ? 1 : 2;
    uint32_t lo_div = b ? lo_divider(lo) : 0;
    /* What a change resets the PLLs for: the band and, with it, the LO's divider and the
     * harmonic (from the 5th to the 7th the band and divider stay, but the stimulus's PLL falls
     * from 1.1 GHz to 786 MHz, the kind of step the bench H's Si5351 didn't take without a reset). */
    int key = b | (int)(lo_div << 2) | (int)(rf_h << 10);
    uint8_t rdiv = R_DIV_1;
    uint32_t rmul = 1;
    if (rf <= 500000u) {
        rdiv = R_DIV_64;
        rmul = 64;
    } else if (rf <= 4000000u) {
        rdiv = R_DIV_8;
        rmul = 8;
    }
    int was = *band, was_b = was < 0 ? -1 : was & 3;
    if (was != key) outputs_off(&p);
    if (b == 0) {
        /* Both outputs and the codec's clock divide PLL A at 832 MHz. Coming from band 2, PLL A is
         * set twice, as hugen79's firmware does. */
        if (was_b == 1 || was_b == 2) pll(&p, PLL_A, SI5351H_PLL_HZ / SI5351H_XTAL_HZ, 0, 1);
        if (was_b == 2) pll(&p, PLL_A, SI5351H_PLL_HZ / SI5351H_XTAL_HZ, 0, 1);
        from_pll(&p, 0, PLL_A, SI5351H_PLL_HZ, lo * rmul, rdiv, drive);
        from_pll(&p, 1, PLL_A, SI5351H_PLL_HZ, rf * rmul, rdiv, drive);
        from_pll(&p, 2, PLL_A, SI5351H_PLL_HZ, SI5351H_MCLK_HZ, R_DIV_1, DRIVE_2MA);
    } else {
        /* A PLL for each output: the stimulus's at 6 or 4 times its frequency, the LO's at its own
         * divider; the codec's clock from PLL B. */
        uint32_t div = b == 1 ? 6 : 4;
        int twice = (b == 1 && was_b == 2) ? 2 : 1;
        if (was != key && was_b != 0) {
            /* From one of these bands to another (or to another LO divider): both PLLs to
             * 832 MHz and reset first, as on the way into band 0. Straight from a stimulus PLL
             * at 1.08 GHz (810 MHz) to 940 MHz, the bench H's Si5351 gave no IF at all, reset
             * or not, until it had been through band 0. From an unknown state (the start, or
             * h_measure_fresh) the same way. */
            pll(&p, PLL_A, SI5351H_PLL_HZ / SI5351H_XTAL_HZ, 0, 1);
            pll(&p, PLL_B, SI5351H_PLL_HZ / SI5351H_XTAL_HZ, 0, 1);
            put1(&p, REG_PLL_RESET, PLL_RESET_BOTH);
        }
        for (int k = 0; k < twice; k++) {
            with_div(&p, 0, PLL_A, lo, lo_div, drive);
            with_div(&p, 1, PLL_B, rf, div, drive);
        }
        from_pll(&p, 2, PLL_B, rf * div, SI5351H_MCLK_HZ, R_DIV_1, DRIVE_2MA);
    }
    int extra = 0;
    if (was != key) {
        put1(&p, REG_PLL_RESET, PLL_RESET_BOTH);
        put1(&p, REG_OUTPUT_ENABLE, 0x00);
        extra += 1;
    }
    if (b == 0) extra += 1;
    if (p.n > max) return -1;
    *band = key;
    *extra_blocks = extra;
    return p.n;
}
