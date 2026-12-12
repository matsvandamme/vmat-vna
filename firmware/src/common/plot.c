/* The sweep screen (image 5), drawn without a frame buffer: the analyser has 64 KB of RAM and the
 * screen 768 KB. Each plot is drawn a column at a time (grid, trace and marker composed in a
 * column of pixels, then sent), and text a character at a time. */
#include "plot.h"

#include <math.h>
#include <string.h>

#include "engine.h"
#include "font8x8.h"
#include "out.h"
#include "sweep.h"

#if IMAGE >= 5

#define SCREEN_WIDTH 800
#define TEXT_COLOR PLOT_RGB(240, 240, 240)
#define DIM_COLOR PLOT_RGB(150, 150, 150)
#define RAW_COLOR PLOT_RGB(255, 120, 90)
#define CORRECTED_COLOR PLOT_RGB(124, 155, 255)
#define MARKER_COLOR PLOT_RGB(240, 240, 240)

#define S11_DIVISION 21
#define SWR_DIVISION 20
#define X_DIVISION 72
#define HEADER_Y 4
#define XLABEL_Y (PLOT_SWR_TOP + PLOT_SWR_HEIGHT + 4)
#define READOUT_Y (XLABEL_Y + 24)
/* Each plot's name above it, in its trace's colour. */
#define TITLE_ABOVE 20

static bool shown;
static uint32_t draw_ms;
/* Each point's position in the two plots, in pixel rows from the plot's top. */
static float y_s11[SWEEP_MAX_POINTS], y_swr[SWEEP_MAX_POINTS];

bool plot_shown(void) { return shown; }
uint32_t plot_draw_ms(void) { return draw_ms; }

uint16_t plot_text(uint16_t x, uint16_t y, const char *s, uint16_t fg, uint16_t bg, uint8_t scale)
{
    uint16_t glyph[24 * 24];
    if (scale < 1) scale = 1;
    if (scale > 3) scale = 3;
    uint16_t size = (uint16_t)(8 * scale);
    for (; *s && x + size <= SCREEN_WIDTH; s++, x = (uint16_t)(x + size)) {
        unsigned char c = (unsigned char)*s;
        if (c < FONT8X8_FIRST || c >= FONT8X8_FIRST + FONT8X8_COUNT) c = '?';
        const uint8_t *g = font8x8[c - FONT8X8_FIRST];
        uint16_t *p = glyph;
        for (uint8_t row = 0; row < 8; row++)
            for (uint8_t sy = 0; sy < scale; sy++)
                for (uint8_t col = 0; col < 8; col++)
                    for (uint8_t sx = 0; sx < scale; sx++) *p++ = (g[row] >> col) & 1 ? fg : bg;
        engine_screen_blit(x, y, size, size, glyph);
    }
    return x;
}

static uint16_t text_width(const char *s, uint8_t scale) { return (uint16_t)(strlen(s) * 8 * scale); }

/* A frequency in MHz with three decimals. */
static size_t fmt_mhz(char *b, uint32_t hz) { return fmt_fixed(b, hz / 1e6, 3); }

/* Where |S11| and the SWR fall in their plots: rows from the top, inside the plot. */
static float row_s11(double g)
{
    double db = g > 1e-5 ? 20 * log10(g) : -100;
    if (db > 0) db = 0;
    if (db < -40) db = -40;
    return (float)(-db / 40 * (PLOT_S11_HEIGHT - 1));
}

static float row_swr(double g)
{
    double swr = g < 0.999 ? (1 + g) / (1 - g) : 1e3;
    if (swr > 5) swr = 5;
    return (float)((5 - swr) / 4 * (PLOT_SWR_HEIGHT - 1));
}

/* A trace's position at a fractional column (0 to PLOT_WIDTH - 1), between the points. */
static float trace_at(const float *y, uint16_t n, float column)
{
    float at = column * (float)(n - 1) / (PLOT_WIDTH - 1);
    if (at <= 0) return y[0];
    if (at >= n - 1) return y[n - 1];
    uint16_t i = (uint16_t)at;
    return y[i] + (y[i + 1] - y[i]) * (at - (float)i);
}

/* The rows a trace covers in column c: from its value at the column's left edge to the right one,
 * and every point inside, so neither a steep stretch nor a narrow dip between columns is lost. */
static void trace_rows(const float *y, uint16_t n, uint16_t c, int height, int *lo, int *hi)
{
    float left = c > 0 ? (float)c - 0.5f : 0, right = c < PLOT_WIDTH - 1 ? (float)c + 0.5f : (float)(PLOT_WIDTH - 1);
    float a = trace_at(y, n, left), b = trace_at(y, n, right);
    float mn = a < b ? a : b, mx = a < b ? b : a;
    float per = (float)(n - 1) / (PLOT_WIDTH - 1);
    for (int i = (int)ceilf(left * per); i <= (int)floorf(right * per) && i < n; i++) {
        if (y[i] < mn) mn = y[i];
        if (y[i] > mx) mx = y[i];
    }
    *lo = (int)lroundf(mn);
    *hi = (int)lroundf(mx);
    if (*hi == *lo) *hi = *lo + 1;  /* two pixels thick where it runs flat */
    if (*hi > height - 1) {
        *hi = height - 1;
        if (*lo > *hi - 1) *lo = *hi - 1;
    }
}

static void draw_plot(uint16_t top, int height, int division, const float *y, uint16_t n, uint16_t color, int marker)
{
    uint16_t column[PLOT_S11_HEIGHT > PLOT_SWR_HEIGHT ? PLOT_S11_HEIGHT : PLOT_SWR_HEIGHT];
    for (uint16_t c = 0; c < PLOT_WIDTH; c++) {
        bool line = c % X_DIVISION == 0;
        for (int r = 0; r < height; r++) column[r] = line || r % division == 0 ? PLOT_GRID : PLOT_BG;
        if (c == marker)
            for (int r = 1; r < height; r += 3) column[r] = MARKER_COLOR;
        int lo, hi;
        trace_rows(y, n, c, height, &lo, &hi);
        for (int r = lo; r <= hi; r++) column[r] = color;
        engine_screen_blit((uint16_t)(PLOT_LEFT + c), top, 1, (uint16_t)height, column);
    }
}

/* What doesn't change between sweeps: the plots' scales. */
static void draw_scales(void)
{
    engine_screen_fill(0, 0, SCREEN_WIDTH, PLOT_FOOTER_TOP, PLOT_BG);
    plot_text(PLOT_LEFT, PLOT_S11_TOP - TITLE_ABOVE, "|S11| in dB", PLOT_S11_COLOR, PLOT_BG, 2);
    plot_text(PLOT_LEFT, PLOT_SWR_TOP - TITLE_ABOVE, "SWR", PLOT_SWR_COLOR, PLOT_BG, 2);
    static const char *const db[] = {"0", "-10", "-20", "-30", "-40"};
    for (int k = 0; k < 5; k++) {
        uint16_t w = text_width(db[k], 2);
        plot_text((uint16_t)(PLOT_LEFT - 6 - w), (uint16_t)(PLOT_S11_TOP + k * 2 * S11_DIVISION - 8), db[k], DIM_COLOR, PLOT_BG, 2);
    }
    static const char *const swr[] = {"5", "4", "3", "2", "1"};
    for (int k = 0; k < 5; k++) {
        uint16_t w = text_width(swr[k], 2);
        plot_text((uint16_t)(PLOT_LEFT - 6 - w), (uint16_t)(PLOT_SWR_TOP + k * 2 * SWR_DIVISION - 8), swr[k], DIM_COLOR, PLOT_BG, 2);
    }
}

void plot_sweep(bool raw)
{
    uint32_t began = engine_millis();
    struct cplx v;
    uint16_t n = sweep_data(0, 0, &v);
    if (n < 2) return;
    if (n > SWEEP_MAX_POINTS) n = SWEEP_MAX_POINTS;
    uint16_t best = 0;
    double best_g = 2;
    for (uint16_t i = 0; i < n; i++) {
        sweep_data(0, i, &v);
        double g = hypot(v.re, v.im);
        y_s11[i] = row_s11(g);
        y_swr[i] = row_swr(g);
        if (g < best_g) {
            best_g = g;
            best = i;
        }
    }
    if (!shown) draw_scales();
    shown = true;

    /* The header: the range, the points, and whether the readings are corrected. */
    char b[64];
    size_t k = fmt_mhz(b, sweep_now.start);
    memcpy(b + k, " - ", 3);
    k += 3;
    k += fmt_mhz(b + k, sweep_now.stop);
    memcpy(b + k, " MHz, ", 6);
    k += 6;
    k += fmt_u32(b + k, n);
    memcpy(b + k, " points", 8);
    engine_screen_fill(0, 0, SCREEN_WIDTH, PLOT_S11_TOP - TITLE_ABOVE - 4, PLOT_BG);
    plot_text(8, HEADER_Y, b, TEXT_COLOR, PLOT_BG, 2);
    const char *state = raw ? "RAW" : "CORRECTED";
    plot_text((uint16_t)(SCREEN_WIDTH - 8 - text_width(state, 2)), HEADER_Y, state, raw ? RAW_COLOR : CORRECTED_COLOR, PLOT_BG, 2);

    /* The plots, the marker on the point of lowest SWR, and each plot's name. */
    int marker = (int)lroundf((float)best * (PLOT_WIDTH - 1) / (float)(n - 1));
    draw_plot(PLOT_S11_TOP, PLOT_S11_HEIGHT, S11_DIVISION, y_s11, n, PLOT_S11_COLOR, marker);
    draw_plot(PLOT_SWR_TOP, PLOT_SWR_HEIGHT, SWR_DIVISION, y_swr, n, PLOT_SWR_COLOR, marker);

    /* The frequency axis: start, centre and stop. */
    engine_screen_fill(0, XLABEL_Y, SCREEN_WIDTH, 16, PLOT_BG);
    uint32_t mid = sweep_frequency(sweep_now.start, sweep_now.stop, 3, 1);
    uint32_t f[3] = {sweep_now.start, mid, sweep_now.stop};
    for (int i = 0; i < 3; i++) {
        b[fmt_mhz(b, f[i])] = 0;
        uint16_t w = text_width(b, 2);
        uint16_t x = (uint16_t)(PLOT_LEFT + i * (PLOT_WIDTH - 1) / 2);
        x = i == 0 ? x : i == 1 ? (uint16_t)(x - w / 2) : (uint16_t)(x - w + 1);
        plot_text(x, XLABEL_Y, b, DIM_COLOR, PLOT_BG, 2);
    }

    /* The lowest SWR, where it is and the impedance there. */
    sweep_data(0, best, &v);
    double dr = 1 - v.re, di = -v.im, dd = dr * dr + di * di;
    double r = dd > 1e-12 ? 50 * ((1 + v.re) * dr - v.im * di) / dd : 1e6;
    double x = dd > 1e-12 ? 50 * ((1 + v.re) * di + v.im * dr) / dd : 0;
    double swr = best_g < 0.999 ? (1 + best_g) / (1 - best_g) : 999;
    memcpy(b, "Lowest SWR ", 11);
    k = 11;
    k += fmt_fixed(b + k, swr, 2);
    memcpy(b + k, " at ", 4);
    k += 4;
    k += fmt_mhz(b + k, sweep_frequency(sweep_now.start, sweep_now.stop, n, best));
    memcpy(b + k, " MHz, ", 6);
    k += 6;
    k += fmt_fixed(b + k, r, 1);
    memcpy(b + k, x < -0.05 ? " - j" : " + j", 4);
    k += 4;
    k += fmt_fixed(b + k, fabs(x), 1);
    memcpy(b + k, " ohm", 5);
    engine_screen_fill(0, READOUT_Y, SCREEN_WIDTH, 16, PLOT_BG);
    plot_text(8, READOUT_Y, b, TEXT_COLOR, PLOT_BG, 2);

    draw_ms = engine_millis() - began;
}

#endif
