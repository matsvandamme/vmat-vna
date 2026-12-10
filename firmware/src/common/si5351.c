#include "si5351.h"

/* Register numbers (AN619). */
enum {
    REG_OUTPUT_ENABLE = 3,
    REG_CLK0_CONTROL = 16,
    REG_PLLA = 26,
    REG_PLLB = 34,
    REG_MS0 = 42,
    REG_MS1 = 50,
    REG_PLL_RESET = 177,
    REG_CRYSTAL_LOAD = 183,
};

/* CLKx control bits. */
#define CLK_POWER_DOWN 0x80
#define CLK_INTEGER 0x40
#define CLK_FROM_PLLB 0x20
#define CLK_SRC_MULTISYNTH 0x0C

#define DENOMINATOR 1048575u   /* the largest 20-bit c */

void si5351_params(uint32_t a, uint32_t b, uint32_t c, uint32_t *p1, uint32_t *p2, uint32_t *p3)
{
    uint32_t f = (uint32_t)(((uint64_t)128 * b) / c);
    *p1 = 128 * a + f - 512;
    *p2 = (uint32_t)((uint64_t)128 * b - (uint64_t)c * f);
    *p3 = c;
}

/* The eight bytes of a PLL or MultiSynth register block; r_code and divby4 apply to MultiSynths. */
static void block(struct si5351_write *w, uint8_t reg, uint32_t a, uint32_t b, uint32_t c, uint8_t r_code)
{
    uint32_t p1, p2, p3;
    si5351_params(a, b, c, &p1, &p2, &p3);
    w->reg = reg;
    w->len = 8;
    w->data[0] = (uint8_t)(p3 >> 8);
    w->data[1] = (uint8_t)p3;
    w->data[2] = (uint8_t)((r_code << 4) | ((p1 >> 16) & 3));
    w->data[3] = (uint8_t)(p1 >> 8);
    w->data[4] = (uint8_t)p1;
    w->data[5] = (uint8_t)(((p3 >> 12) & 0xF0) | ((p2 >> 16) & 0x0F));
    w->data[6] = (uint8_t)(p2 >> 8);
    w->data[7] = (uint8_t)p2;
}

static void one(struct si5351_write *w, uint8_t reg, uint8_t value)
{
    w->reg = reg;
    w->len = 1;
    w->data[0] = value;
}

/* A ratio num/den as a + b/c with c = DENOMINATOR (or 1 when it is a whole number). */
static void ratio(uint64_t num, uint64_t den, uint32_t *a, uint32_t *b, uint32_t *c)
{
    *a = (uint32_t)(num / den);
    uint64_t rem = num % den;
    if (rem == 0) {
        *b = 0;
        *c = 1;
        return;
    }
    *c = DENOMINATOR;
    *b = (uint32_t)((rem * DENOMINATOR + den / 2) / den);
    if (*b >= DENOMINATOR) {   /* rounded up to the next whole number */
        *a += 1;
        *b = 0;
        *c = 1;
    }
}

int si5351_init_plan(struct si5351_write *w, int max)
{
    if (max < 6) return 0;
    int n = 0;
    one(&w[n++], REG_OUTPUT_ENABLE, 0xFF);
    w[n].reg = REG_CLK0_CONTROL;  /* CLK0 to CLK2 powered down */
    w[n].len = 3;
    w[n].data[0] = w[n].data[1] = w[n].data[2] = CLK_POWER_DOWN;
    n++;
    one(&w[n++], REG_CRYSTAL_LOAD, 0xC0);  /* 10 pF */
    block(&w[n++], REG_PLLA, 32, 0, 1, 0);
    block(&w[n++], REG_PLLB, 32, 0, 1, 0);
    one(&w[n++], REG_PLL_RESET, 0xA0);
    return n;
}

int si5351_off_plan(struct si5351_write *w, int max, enum si5351_band *band)
{
    if (max < 2) return 0;
    one(&w[0], REG_OUTPUT_ENABLE, 0xFF);
    w[1].reg = REG_CLK0_CONTROL;
    w[1].len = 3;
    w[1].data[0] = w[1].data[1] = w[1].data[2] = CLK_POWER_DOWN;
    *band = SI5351_BAND_NONE;
    return 2;
}

/* The output R divider for a stimulus frequency, as its register code (0 = /1, 3 = /8, 6 = /64). */
static uint8_t r_code_for(uint32_t f)
{
    if (f < 500000) return 6;
    if (f < 4000000) return 3;
    return 0;
}

int si5351_plan(uint32_t f, uint32_t offset, uint8_t drive, enum si5351_band *band, struct si5351_write *w, int max)
{
    if (f < 10000 || f > SI5351_MAX_HZ || max < 8) return -1;
    uint32_t lo = f + offset;
    uint8_t idrv = drive & 3;
    int n = 0;
    uint32_t a, b, c;

    if (lo <= SI5351_FIXED_PLL_MAX_HZ) {
        uint8_t r = r_code_for(f);
        uint32_t rdiv = 1u << r;
        if (*band != SI5351_BAND_FIXED_PLL) {
            block(&w[n++], REG_PLLA, 32, 0, 1, 0);
        }
        /* Both outputs divide PLL A: divider = PLL / (f x R). */
        ratio(SI5351_FIXED_PLL_HZ, (uint64_t)lo * rdiv, &a, &b, &c);
        block(&w[n++], REG_MS0, a, b, c, r);
        ratio(SI5351_FIXED_PLL_HZ, (uint64_t)f * rdiv, &a, &b, &c);
        block(&w[n++], REG_MS1, a, b, c, r);
        if (*band != SI5351_BAND_FIXED_PLL) {
            w[n].reg = REG_CLK0_CONTROL;
            w[n].len = 2;
            w[n].data[0] = CLK_SRC_MULTISYNTH | idrv;  /* CLK0: PLL A, fractional */
            w[n].data[1] = CLK_SRC_MULTISYNTH | idrv;  /* CLK1: PLL A, fractional */
            n++;
            one(&w[n++], REG_PLL_RESET, 0xA0);
            one(&w[n++], REG_OUTPUT_ENABLE, 0xFC);  /* CLK0 and CLK1 on */
            *band = SI5351_BAND_FIXED_PLL;
        }
        return n;
    }

    /* Each output its own PLL at d x its frequency, d the even divider that keeps both PLLs
     * between 600 and 900 MHz. */
    uint32_t d = (uint64_t)lo * 8 <= 900000000u ? 8 : 6;
    ratio((uint64_t)lo * d, SI5351_XTAL_HZ, &a, &b, &c);
    block(&w[n++], REG_PLLA, a, b, c, 0);
    ratio((uint64_t)f * d, SI5351_XTAL_HZ, &a, &b, &c);
    block(&w[n++], REG_PLLB, a, b, c, 0);
    /* The divider can change within the band (8 below 112.5 MHz, 6 above): written every time. */
    block(&w[n++], REG_MS0, d, 0, 1, 0);
    block(&w[n++], REG_MS1, d, 0, 1, 0);
    if (*band != SI5351_BAND_INTEGER) {
        w[n].reg = REG_CLK0_CONTROL;
        w[n].len = 2;
        w[n].data[0] = CLK_INTEGER | CLK_SRC_MULTISYNTH | idrv;                  /* CLK0 from PLL A */
        w[n].data[1] = CLK_INTEGER | CLK_FROM_PLLB | CLK_SRC_MULTISYNTH | idrv;  /* CLK1 from PLL B */
        n++;
        one(&w[n++], REG_PLL_RESET, 0xA0);
        one(&w[n++], REG_OUTPUT_ENABLE, 0xFC);
        *band = SI5351_BAND_INTEGER;
    }
    return n;
}
