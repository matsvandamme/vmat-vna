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

/* The point of lowest SWR, and its |S11|. */
static int lowest(const struct h_shown *s, double *best)
{
    int at = 0;
    *best = 2;
    for (uint16_t i = 0; i < s->n; i++) {
        double g = magnitude(s->s11[i]);
        if (g < *best) {
            *best = g;
            at = i;
        }
    }
    return at;
}

/* The header: range, points, corrected or raw, over the top `h` rows. */
static void header(const struct h_shown *s, int h)
{
    char b[LINE];
    size_t k = put_fixed(b, 0, s->start / 1e6, 3);
    k = put(b, k, " - ");
    k = put_fixed(b, k, s->stop / 1e6, 3);
    k = put(b, k, " MHz, ");
    k = put_fixed(b, k, s->n, 0);
    put(b, k, " pt");
    h_screen_fill(0, 0, H_SCREEN_W, (uint16_t)h, BG);
    screen_h_text(2, 3, b, TEXT, BG, 1);
    const char *state = !s->corrected ? "RAW" : s->outside ? "OUT CAL" : "CAL";
    screen_h_text((uint16_t)(H_SCREEN_W - 2 - 8 * strlen(state)), 3, state, s->corrected && !s->outside ? CORRECTED_COLOR : RAW_COLOR, BG, 1);
}

/* The impedance behind a reflection, on 50 ohm, R and X held within +-99999 ohm. */
static void impedance(const float g[2], double *r, double *x)
{
    double gr = g[0], gi = g[1], d = (1 - gr) * (1 - gr) + gi * gi;
    *r = d > 1e-12 ? 50 * (1 - gr * gr - gi * gi) / d : 99999;
    *x = d > 1e-12 ? 50 * 2 * gi / d : 0;
    if (*r > 99999) *r = 99999;
    if (*r < -99999) *r = -99999;
    if (*x > 99999) *x = 99999;
    if (*x < -99999) *x = -99999;
}

void plot_h_draw(void)
{
    struct h_shown s;
    commands_h_shown(&s);
    if (s.n < 2) return;
    /* Each point's rows, and the lowest SWR. */
    double best;
    marker = lowest(&s, &best);
    for (uint16_t i = 0; i < s.n; i++) {
        double g = magnitude(s.s11[i]);
        row_a[i] = row(g > 1e-5 ? 20 * log10(g) : -100, 0, -40, S11_H);
        row_b[i] = row(g < 0.999 ? (1 + g) / (1 - g) : 100, 5, 1, SWR_H);
    }
    int mark_c = s.n > 1 ? (int)lround((double)marker * (WIDTH - 1) / (s.n - 1)) : -1;
    char b[LINE];
    size_t k;
    header(&s, S11_TOP);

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
        h_feed();
    }

    /* The marker's readout: frequency, SWR, impedance. */
    double f = s.start + (double)(s.stop - s.start) * marker / (s.n - 1);
    double r, x;
    impedance(s.s11[marker], &r, &x);  /* an open against an open calibration: any size */
    double swr = best < 0.999 ? (1 + best) / (1 - best) : 999;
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
/* ---- the Smith view ---- */

/* The chart: its centre and radius; the readout to its right. */
#define SX 112
#define SY 124
#define SR 104
#define PANEL_X 228
#define SWR2_COLOR SCREEN_RGB(40, 120, 140)
#define EDGE SCREEN_RGB(130, 130, 130)

/* A circle (centre cx, cy, radius r, in pixels) where it crosses column c: marked in px (the
 * chart's rows, top first), only inside the chart when `clip`. */
/* In float, not double: the Cortex-M0 has no floating point, and this runs for every column. */
static void circle_column(uint16_t *px, int c, float cx, float cy, float r, uint16_t color, bool clip)
{
    float xl = c - 0.5f, xr = c + 0.5f;
    if (xr < cx - r || xl > cx + r) return;
    float lo = r, hi = 0;  /* the span of heights above (and below) the centre in this column */
    float edges[2] = {xl, xr};
    for (int e = 0; e < 2; e++) {
        float d = edges[e] - cx;
        if (d < -r || d > r) {
            lo = 0;  /* the column holds the circle's side */
            continue;
        }
        float h = sqrtf(r * r - d * d);
        if (h < lo) lo = h;
        if (h > hi) hi = h;
    }
    if (cx >= xl && cx <= xr) hi = r;
    for (int half = -1; half <= 1; half += 2) {
        int y0 = (int)lroundf(cy + half * lo), y1 = (int)lroundf(cy + half * hi);
        if (y0 > y1) {
            int t = y0;
            y0 = y1;
            y1 = t;
        }
        for (int y = y0; y <= y1; y++) {
            int i = y - (SY - SR);
            if (i < 0 || i > 2 * SR) continue;
            int dx = c - SX, dy = y - SY;
            if (clip && dx * dx + dy * dy > SR * SR) continue;
            px[i] = color;
        }
    }
}

static void smith_column(int c, uint16_t n, int mark)
{
    uint16_t px[2 * SR + 1];
    for (int i = 0; i <= 2 * SR; i++) px[i] = BG;
    if (c - SX >= -SR && c - SX <= SR) px[SR] = GRID;  /* the real axis */
    static const float values[] = {0.2f, 0.5f, 1, 2, 5};
    for (int k = 0; k < 5; k++) {
        float v = values[k];
        circle_column(px, c, SX + SR * v / (1 + v), SY, SR / (1 + v), GRID, false);  /* resistance v */
        circle_column(px, c, SX + SR, SY - SR / v, SR / v, GRID, true);              /* reactance +v */
        circle_column(px, c, SX + SR, SY + SR / v, SR / v, GRID, true);              /* and -v */
    }
    circle_column(px, c, SX, SY, SR / 3.0f, SWR2_COLOR, false);  /* SWR 2: |G| = 1/3 */
    circle_column(px, c, SX, SY, SR, EDGE, false);
    /* The trace: each stretch between two points where it crosses this column. */
    for (uint16_t i = 0; i + 1 < n; i++) {
        /* Integers first: most stretches are nowhere near this column. */
        int32_t ia = row_a[i] < row_a[i + 1] ? row_a[i] : row_a[i + 1], ib = row_a[i] < row_a[i + 1] ? row_a[i + 1] : row_a[i];
        if (ib < c * 16 - 8 || ia > c * 16 + 8) continue;
        float x0 = row_a[i] / 16.0f, y0 = row_b[i] / 16.0f, x1 = row_a[i + 1] / 16.0f, y1 = row_b[i + 1] / 16.0f;
        float a = x0 < x1 ? x0 : x1, b = x0 < x1 ? x1 : x0;
        float from = a > c - 0.5f ? a : c - 0.5f, to = b < c + 0.5f ? b : c + 0.5f;
        float ya = x1 == x0 ? y0 : y0 + (y1 - y0) * (from - x0) / (x1 - x0);
        float yb = x1 == x0 ? y1 : y0 + (y1 - y0) * (to - x0) / (x1 - x0);
        int lo = (int)lroundf(ya < yb ? ya : yb), hi = (int)lroundf(ya < yb ? yb : ya) + 1;
        for (int y = lo; y <= hi; y++) {
            int k = y - (SY - SR);
            if (k >= 0 && k <= 2 * SR) px[k] = S11_COLOR;
        }
    }
    /* The marker: a square round its point. */
    if (mark >= 0) {
        int mx = (int)lround(row_a[mark] / 16.0), my = (int)lround(row_b[mark] / 16.0), d = c - mx;
        if (d >= -4 && d <= 4)
            for (int y = my - 4; y <= my + 4; y++) {
                int k = y - (SY - SR);
                if (k < 0 || k > 2 * SR) continue;
                if (d == -4 || d == 4 || y == my - 4 || y == my + 4) px[k] = MARKER;
            }
    }
    h_screen_blit((uint16_t)c, SY - SR, 1, 2 * SR + 1, px);
}

static void panel_line(int line, const char *text, uint16_t color)
{
    uint16_t y = (uint16_t)(40 + 16 * line);
    h_screen_fill(PANEL_X, y, H_SCREEN_W - PANEL_X, 12, BG);
    screen_h_text(PANEL_X, y, text, color, BG, 1);
}

void plot_h_draw_smith(void)
{
    struct h_shown s;
    commands_h_shown(&s);
    if (s.n < 2) return;
    double best;
    marker = lowest(&s, &best);
    /* Each point's place, in sixteenths of a pixel (in row_a and row_b), on the edge if outside. */
    for (uint16_t i = 0; i < s.n; i++) {
        double gr = s.s11[i][0], gi = s.s11[i][1], m = sqrt(gr * gr + gi * gi);
        if (m > 1) {
            gr /= m;
            gi /= m;
        }
        row_a[i] = (int16_t)lround((SX + gr * SR) * 16);
        row_b[i] = (int16_t)lround((SY - gi * SR) * 16);
    }
    header(&s, SY - SR);
    h_screen_fill(SX + SR + 1, SY - SR, H_SCREEN_W - (SX + SR + 1), 2 * SR + 1, BG);
    h_screen_fill(0, SY + SR + 1, H_SCREEN_W, H_SCREEN_H - (SY + SR + 1), BG);
    if (SX - SR > 0) h_screen_fill(0, SY - SR, SX - SR, 2 * SR + 1, BG);
    for (int c = SX - SR; c <= SX + SR; c++) {
        smith_column(c, s.n, marker);
        h_feed();
    }

    char b[LINE];
    double f = s.start + (double)(s.stop - s.start) * marker / (s.n - 1), r, x;
    impedance(s.s11[marker], &r, &x);
    double swr = best < 0.999 ? (1 + best) / (1 - best) : 999;
    panel_line(0, "Lowest SWR", DIM);
    put(b, put_fixed(b, 0, f / 1e6, 3), " MHz");
    panel_line(1, b, TEXT);
    put_fixed(b, put(b, 0, "SWR "), swr, 2);
    panel_line(2, b, TEXT);
    put(b, put_fixed(b, put(b, 0, "R "), r, 1), "");
    panel_line(3, b, TEXT);
    put_fixed(b, put(b, 0, x < 0 ? "X -" : "X +"), fabs(x), 1);
    panel_line(4, b, TEXT);
    double w = 6.283185307179586 * f;
    if (fabs(x) < 0.05 || w <= 0) {
        panel_line(5, "", TEXT);
    } else if (x > 0) {
        put(b, put_fixed(b, put(b, 0, "L "), x / w * 1e9, 2), "nH");
        panel_line(5, b, TEXT);
    } else {
        put(b, put_fixed(b, put(b, 0, "C "), 1 / (w * -x) * 1e12, 1), "pF");
        panel_line(5, b, TEXT);
    }
    panel_line(7, "Ring: SWR 2", SWR2_COLOR);
    panel_line(9, "Push: next", DIM);
}
#endif
