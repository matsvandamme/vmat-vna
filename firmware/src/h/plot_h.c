/* The NanoVNA-H's sweep screen (image 5; docs/h-firmware.md, section 5): the sweep shown
 * (commands_h_shown) as |S11| in dB and SWR, one above the other, with the range, whether the
 * readings are corrected, and a marker on the point of lowest SWR. Drawn a column at a time
 * through h_screen_blit, without a frame buffer: 16 KB of RAM. */
#include "plot_h.h"

#ifndef IMAGE
#define IMAGE 5
#endif
#if IMAGE >= 5

#include <math.h>
#include <string.h>

#include "../common/out.h"
#include "commands_h.h"
#include "h_engine.h"
#include "screen_h.h"

#define BG SCREEN_RGB(0, 0, 0)
#define GRID SCREEN_RGB(60, 60, 60)
#define TEXT SCREEN_RGB(240, 240, 240)
#define DIM SCREEN_RGB(150, 150, 150)
#define S11_COLOR SCREEN_RGB(255, 214, 10)
#define SWR_COLOR SCREEN_RGB(64, 200, 255)
#define MARKER SCREEN_RGB(240, 240, 240)
#define RAW_COLOR SCREEN_RGB(255, 120, 90)
#define CORRECTED_COLOR SCREEN_RGB(124, 155, 255)

/* The two plots: |S11| 0 to -40 dB (10 dB a division), SWR 5 to 1 (1 a division); four
 * divisions across. */
#define LEFT 36
#define WIDTH 281
#define S11_TOP 18
#define S11_H 101
#define SWR_TOP 130
#define SWR_H 89
#define FOOTER_Y 226

static int16_t row_a[H_MAX_POINTS], row_b[H_MAX_POINTS];  /* each point's row in each plot */
static int marker = -1;                                    /* the point of lowest SWR */

static double magnitude(const float g[2]) { return sqrt((double)g[0] * g[0] + (double)g[1] * g[1]); }

static int16_t row(double v, double top, double bottom, int h)
{
    double t = (top - v) / (top - bottom);
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    return (int16_t)lround(t * (h - 1));
}

/* The rows a trace covers in column c: from where it is at the column's left edge to the right
 * one, and every point in between, so a narrow dip isn't lost. */
static void span(const int16_t *rows, uint16_t n, int c, int *lo, int *hi)
{
    double left = (c - 0.5) * (n - 1) / (WIDTH - 1), right = (c + 0.5) * (n - 1) / (WIDTH - 1);
    if (left < 0) left = 0;
    if (right > n - 1) right = n - 1;
    int i0 = (int)left, i1 = (int)right;
    double a = rows[i0] + (i0 + 1 < n ? (rows[i0 + 1] - rows[i0]) * (left - i0) : 0);
    double b = rows[i1] + (i1 + 1 < n ? (rows[i1 + 1] - rows[i1]) * (right - i1) : 0);
    double mn = a < b ? a : b, mx = a < b ? b : a;
    for (int i = i0 + 1; i <= i1; i++) {
        if (rows[i] < mn) mn = rows[i];
        if (rows[i] > mx) mx = rows[i];
    }
    *lo = (int)lround(mn);
    *hi = (int)lround(mx);
    if (*hi == *lo) *hi = *lo + 1;  /* two pixels where it runs flat */
}

static void column(int c, int top, int h, int division, const int16_t *rows, uint16_t n, uint16_t color, int mark_c)
{
    uint16_t px[S11_H > SWR_H ? S11_H : SWR_H];
    bool vertical = c % ((WIDTH - 1) / 4) == 0;
    for (int r = 0; r < h; r++) px[r] = vertical || r % division == 0 || r == h - 1 ? GRID : BG;
    if (c == mark_c)
        for (int r = 1; r < h; r += 3) px[r] = MARKER;
    int lo, hi;
    span(rows, n, c, &lo, &hi);
    if (hi > h - 1) hi = h - 1;
    for (int r = lo; r <= hi; r++) px[r] = color;
    h_screen_blit((uint16_t)(LEFT + c), (uint16_t)top, 1, (uint16_t)h, px);
}

#define LINE 64  /* a line's buffer: 40 characters fit the screen; the rest is cut */

static size_t put(char *b, size_t at, const char *s)
{
    while (*s && at + 1 < LINE) b[at++] = *s++;
    b[at] = 0;
    return at;
}

/* A number into b at `at`, as fmt_fixed writes it, only if it fits. */
static size_t put_fixed(char *b, size_t at, double v, int decimals)
{
    char t[24];
    t[fmt_fixed(t, v, decimals)] = 0;
    return put(b, at, t);
}

void plot_h_draw(void)
{
    struct h_shown s;
    commands_h_shown(&s);
    if (s.n < 2) return;
    /* Each point's rows, and the lowest SWR. */
    double best = 2;
    marker = 0;
    for (uint16_t i = 0; i < s.n; i++) {
        double g = magnitude(s.s11[i]);
        row_a[i] = row(g > 1e-5 ? 20 * log10(g) : -100, 0, -40, S11_H);
        row_b[i] = row(g < 0.999 ? (1 + g) / (1 - g) : 100, 5, 1, SWR_H);
        if (g < best) {
            best = g;
            marker = i;
        }
    }
    int mark_c = s.n > 1 ? (int)lround((double)marker * (WIDTH - 1) / (s.n - 1)) : -1;

    /* The header: range, points, corrected or raw. */
    char b[LINE];
    size_t k = put_fixed(b, 0, s.start / 1e6, 3);
    k = put(b, k, " - ");
    k = put_fixed(b, k, s.stop / 1e6, 3);
    k = put(b, k, " MHz, ");
    k = put_fixed(b, k, s.n, 0);
    put(b, k, " pt");
    h_screen_fill(0, 0, H_SCREEN_W, S11_TOP, BG);
    screen_h_text(2, 3, b, TEXT, BG, 1);
    const char *state = !s.corrected ? "RAW" : s.outside ? "OUT CAL" : "CAL";
    screen_h_text((uint16_t)(H_SCREEN_W - 2 - 8 * strlen(state)), 3, state, s.corrected && !s.outside ? CORRECTED_COLOR : RAW_COLOR, BG, 1);

    /* The scales' labels. */
    h_screen_fill(0, 14, LEFT, FOOTER_Y - 14, BG);
    static const char *const s11_labels[] = {"0", "-10", "-20", "-30", "-40"};
    static const char *const swr_labels[] = {"5", "4", "3", "2", "1"};
    for (int i = 0; i < 5; i++) {
        screen_h_text((uint16_t)(LEFT - 2 - 8 * strlen(s11_labels[i])), (uint16_t)(S11_TOP + i * 25 - 3), s11_labels[i], S11_COLOR, BG, 1);
        screen_h_text((uint16_t)(LEFT - 2 - 8 * strlen(swr_labels[i])), (uint16_t)(SWR_TOP + i * 22 - 3), swr_labels[i], SWR_COLOR, BG, 1);
    }
    h_screen_fill(LEFT, (uint16_t)(S11_TOP + S11_H), WIDTH, SWR_TOP - S11_TOP - S11_H, BG);
    h_screen_fill(LEFT, (uint16_t)(SWR_TOP + SWR_H), WIDTH, FOOTER_Y - SWR_TOP - SWR_H, BG);

    for (int c = 0; c < WIDTH; c++) {
        column(c, S11_TOP, S11_H, 25, row_a, s.n, S11_COLOR, mark_c);
        column(c, SWR_TOP, SWR_H, 22, row_b, s.n, SWR_COLOR, mark_c);
    }

    /* The marker's readout: frequency, SWR, impedance. */
    double f = s.start + (double)(s.stop - s.start) * marker / (s.n - 1);
    double gr = s.s11[marker][0], gi = s.s11[marker][1], d = (1 - gr) * (1 - gr) + gi * gi;
    double r = d > 1e-12 ? 50 * (1 - gr * gr - gi * gi) / d : 1e4, x = d > 1e-12 ? 50 * 2 * gi / d : 0;
    double swr = best < 0.999 ? (1 + best) / (1 - best) : 999;
    /* R and X within +-99999 ohm: an open read against an open calibration can be any size. */
    if (r > 99999) r = 99999;
    if (r < -99999) r = -99999;
    if (x > 99999) x = 99999;
    if (x < -99999) x = -99999;
    k = put(b, 0, "SWR ");
    k = put_fixed(b, k, swr, 2);
    k = put(b, k, "  ");
    k = put_fixed(b, k, f / 1e6, 3);
    k = put(b, k, " MHz  ");
    k = put_fixed(b, k, r, 1);
    k = put(b, k, x < 0 ? "-j" : "+j");
    put_fixed(b, k, fabs(x), 1);
    h_screen_fill(0, FOOTER_Y, H_SCREEN_W, H_SCREEN_H - FOOTER_Y, BG);
    screen_h_text(2, FOOTER_Y + 3, b, MARKER, BG, 1);
}
#endif
