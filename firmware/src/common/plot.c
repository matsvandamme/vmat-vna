/* The sweep screen (image 5), drawn without a frame buffer: the analyser has 64 KB of RAM and the
 * screen 768 KB. The plots and the Smith chart are drawn a column at a time (grid, trace and
 * marker composed in a column of pixels, then sent), and text a character at a time. The
 * analyser's core has no floating-point unit, so the Smith chart's circles and trace are worked
 * out per column in whole numbers, in sixteenths of a pixel. */
#include "plot.h"

#include <math.h>
#include <string.h>

#include "engine.h"
#include "font8x8.h"
#include "out.h"
#include "sweep.h"

void plot_impedance(struct cplx g, double *r, double *x)
{
    /* Z / 50 = (1 + G) / (1 - G) */
    double dr = 1 - g.re, di = -g.im, dd = dr * dr + di * di;
    if (dd < 1e-12) {
        *r = 1e6;
        *x = 0;
        return;
    }
    *r = 50 * ((1 + g.re) * dr + g.im * di) / dd;
    *x = 50 * (g.im * dr - (1 + g.re) * di) / dd;
}

#if IMAGE >= 5

const char *const plot_view_names[PLOT_VIEWS] = {"sweep", "smith"};

#define SCREEN_WIDTH 800
#define TEXT_COLOR PLOT_RGB(240, 240, 240)
#define DIM_COLOR PLOT_RGB(150, 150, 150)
#define RAW_COLOR PLOT_RGB(255, 120, 90)
#define CORRECTED_COLOR PLOT_RGB(124, 155, 255)

#define S11_DIVISION 21
#define SWR_DIVISION 20
#define X_DIVISION 72
#define HEADER_Y 4
#define XLABEL_Y (PLOT_SWR_TOP + PLOT_SWR_HEIGHT + 4)
#define READOUT_Y (XLABEL_Y + 24)
/* Each plot's name above it, in its trace's colour. */
#define TITLE_ABOVE 20
/* The Smith view's readout, right of the chart. */
#define PANEL_X 464
/* Rows in the sweep view are kept in eighths of a pixel; the Smith chart works in sixteenths. */
#define SUB 8
#define Q 16
/* A reflection as kept: 1.0 is 8192. */
#define GAMMA_ONE 8192
#define TWO_PI 6.283185307179586

static bool shown;
static uint32_t draw_ms;
static enum plot_view view = PLOT_VIEW_SWEEP;
static int scales_for = -1;  /* the view whose fixed parts are on the screen */
static bool held;

/* What the screen shows: one scan, or the parts of a sweep taken one after the other (each
 * starting a step after the last one ended), up to PLOT_MAX_POINTS. Each point's reflection, and
 * the point of lowest SWR. */
static int16_t gamma_re[PLOT_MAX_POINTS], gamma_im[PLOT_MAX_POINTS];
static uint16_t count;
static uint32_t first_hz, last_hz;
static double step_hz;
static bool shown_raw;
static bool outside_cal;  /* a corrected sweep with points outside the calibration (read as zeros) */
static uint16_t best;
static double best_g;
static struct cplx best_gamma;
/* Worked out from the reflections for the view being drawn: rows in the two plots, or the
 * Smith chart's x and y. */
static int16_t at_a[PLOT_MAX_POINTS], at_b[PLOT_MAX_POINTS];

bool plot_shown(void) { return shown; }
uint32_t plot_draw_ms(void) { return draw_ms; }
enum plot_view plot_view(void) { return view; }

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

/* Text over what was there, then the rest of its line (to `to`) cleared: a line drawn again
 * doesn't go black first and flash. */
static uint16_t line_text(uint16_t x, uint16_t y, const char *s, uint16_t fg, uint8_t scale, uint16_t to)
{
    uint16_t end = plot_text(x, y, s, fg, PLOT_BG, scale);
    if (end < to) engine_screen_fill(end, y, (uint16_t)(to - end), (uint16_t)(8 * scale), PLOT_BG);
    return end;
}

/* Labels inside a plot or the chart (the markers' numbers, the SWR circles' values), drawn into
 * each column as it is built rather than over it afterwards, so they don't blink while the
 * columns are drawn again. */
struct label {
    int16_t x, y;
    char t[4];
    uint16_t color;
};
#define LABELS 7
static struct label labels_in[LABELS];
static int nlabels;

static void add_label(int x, int y, const char *t, uint16_t color)
{
    if (nlabels == LABELS) return;
    struct label *l = &labels_in[nlabels++];
    l->x = (int16_t)x;
    l->y = (int16_t)y;
    strncpy(l->t, t, sizeof l->t - 1);
    l->t[sizeof l->t - 1] = 0;
    l->color = color;
}

/* The labels' pixels in screen column x of a column of `height` rows from screen row `top`. */
static void label_column(uint16_t *column, int top, int height, int x)
{
    for (int k = 0; k < nlabels; k++) {
        const struct label *l = &labels_in[k];
        int dx = x - l->x, len = (int)strlen(l->t);
        if (dx < 0 || dx >= 8 * len) continue;
        unsigned char ch = (unsigned char)l->t[dx / 8];
        if (ch < FONT8X8_FIRST || ch >= FONT8X8_FIRST + FONT8X8_COUNT) continue;
        const uint8_t *g = font8x8[ch - FONT8X8_FIRST];
        for (int row = 0; row < 8; row++) {
            int y = l->y + row - top;
            if (y >= 0 && y < height) column[y] = (g[row] >> (dx % 8)) & 1 ? l->color : PLOT_BG;
        }
    }
}

/* A frequency in MHz with three decimals. */
static size_t fmt_mhz(char *b, uint32_t hz) { return fmt_fixed(b, hz / 1e6, 3); }

static size_t put(char *b, size_t k, const char *s)
{
    size_t n = strlen(s);
    memcpy(b + k, s, n + 1);
    return k + n;
}

static double magnitude(uint16_t i) { return hypot(gamma_re[i], gamma_im[i]) / GAMMA_ONE; }

static uint32_t frequency_of(uint16_t i) { return (uint32_t)lround(first_hz + step_hz * i); }

/* ---- markers ----
 *
 * Four markers: each stays at a frequency, or follows the lowest SWR, the highest or the lowest
 * |S21| from sweep to sweep. Marker 1 follows the lowest SWR to begin with. One is active: the one a
 * tap places and the readout describes. */

struct marker {
    bool on;
    enum plot_marker_mode mode;
    uint32_t hz;
};
static struct marker markers[PLOT_MARKERS] = {{true, PLOT_MARK_LOWEST_SWR, 0}};
static int active;
static int mark_index[PLOT_MARKERS] = {-1, -1, -1, -1};  /* the point each is on in the sweep shown, or -1 */
static int mark_x[PLOT_MARKERS], mark_y[PLOT_MARKERS];    /* sweep view: its column; Smith: its pixel */

static int index_of_hz(uint32_t hz)
{
    if (count < 2) return -1;
    double t = ((double)hz - first_hz) / step_hz;
    if (t < -0.5 || t > count - 0.5) return -1;
    long i = lround(t);
    return (int)(i < 0 ? 0 : i >= count ? count - 1 : i);
}

static struct cplx gamma_at(uint16_t i)
{
    if (i == best) return best_gamma;
    return (struct cplx){(double)gamma_re[i] / GAMMA_ONE, (double)gamma_im[i] / GAMMA_ONE};
}

static int16_t s21_db[PLOT_MAX_POINTS];
#define S21_NONE (-32000)

/* Where marker n is on the sweep shown (-1: nowhere); one that follows something takes its
 * frequency. */
static int resolve_marker(int n)
{
    struct marker *m = &markers[n];
    if (!m->on || count < 2) return -1;
    int i = -1;
    switch (m->mode) {
    case PLOT_MARK_FIXED:
        return index_of_hz(m->hz);
    case PLOT_MARK_LOWEST_SWR:
        i = best;
        break;
    case PLOT_MARK_PEAK_S21:
    case PLOT_MARK_DIP_S21:
        for (uint16_t k = 0; k < count; k++) {
            if (s21_db[k] == S21_NONE) continue;
            if (i < 0 || (m->mode == PLOT_MARK_PEAK_S21 ? s21_db[k] > s21_db[i] : s21_db[k] < s21_db[i])) i = k;
        }
        break;
    }
    if (i >= 0) m->hz = frequency_of((uint16_t)i);
    return i;
}

/* What marker n reads: its frequency, the reflection there and |S21| in dB (NAN when not
 * measured). A marker set to a frequency between two points reads between them (interpolated);
 * false when it is off or outside the sweep. */
static bool marker_reading(int n, double *f, struct cplx *g, double *db21)
{
    int i = mark_index[n];
    if (i < 0) return false;
    *f = frequency_of((uint16_t)i);
    *g = gamma_at((uint16_t)i);
    *db21 = s21_db[i] != S21_NONE ? s21_db[i] / 100.0 : NAN;
    if (markers[n].mode != PLOT_MARK_FIXED || count < 2) return true;
    double t = ((double)markers[n].hz - first_hz) / step_hz;
    if (t < 0 || t > count - 1) return true;
    int i0 = (int)t;
    if (i0 > count - 2) i0 = count - 2;
    double u = t - i0;
    struct cplx a = gamma_at((uint16_t)i0), b = gamma_at((uint16_t)(i0 + 1));
    *f = markers[n].hz;
    *g = (struct cplx){a.re + (b.re - a.re) * u, a.im + (b.im - a.im) * u};
    if (s21_db[i0] != S21_NONE && s21_db[i0 + 1] != S21_NONE) *db21 = (s21_db[i0] + (s21_db[i0 + 1] - s21_db[i0]) * u) / 100.0;
    return true;
}

static void resolve_markers(void)
{
    for (int n = 0; n < PLOT_MARKERS; n++) mark_index[n] = resolve_marker(n);
}

static uint16_t marker_color(int n) { return n == active ? PLOT_MARKER : PLOT_RGB(130, 130, 130); }

/* ---- the sweep view: two plots, each in one of the formats ---- */

const char *const plot_format_names[PLOT_FORMATS] = {
    "s11db", "swr", "s11phase", "r", "x", "s21db", "s21phase",
    "delay", "z", "zphase", "q", "l", "c", "g", "b", "mismatch", "power",
};
const char *const plot_format_labels[PLOT_FORMATS] = {
    "|S11| dB", "SWR", "S11 phase", "R", "X", "|S21| dB", "S21 phase",
    "Group delay", "|Z|", "Z phase", "Q", "L series", "C series", "G", "B", "Mismatch", "Power in",
};
static const char *const format_titles[PLOT_FORMATS] = {
    "|S11| in dB", "SWR", "S11 phase in degrees", "R in ohm", "X in ohm", "|S21| in dB", "S21 phase in degrees",
    "S21 group delay in ns", "|Z| in ohm", "Z phase in degrees", "Q (|X| / R)", "Series L in nH", "Series C in pF",
    "G in mS", "B in mS", "Mismatch loss in dB", "Power delivered in %",
};
static const uint16_t format_colors[PLOT_FORMATS] = {
    PLOT_S11_COLOR, PLOT_SWR_COLOR, PLOT_RGB(230, 120, 230), PLOT_RGB(110, 220, 110),
    PLOT_RGB(255, 150, 60), PLOT_RGB(170, 150, 255), PLOT_RGB(90, 210, 190),
    PLOT_RGB(120, 200, 255), PLOT_RGB(200, 230, 120), PLOT_RGB(240, 160, 200), PLOT_RGB(255, 190, 90),
    PLOT_RGB(255, 120, 120), PLOT_RGB(120, 170, 255), PLOT_RGB(190, 140, 255), PLOT_RGB(160, 120, 230),
    PLOT_RGB(230, 200, 140), PLOT_RGB(140, 230, 170),
};
const char *const plot_format_group_names[PLOT_FORMAT_GROUPS] = {"Reflection", "Impedance", "Admittance", "S21, port 2"};
const uint8_t plot_format_groups[PLOT_FORMAT_GROUPS][8] = {
    {PLOT_FORMAT_S11DB, PLOT_FORMAT_SWR, PLOT_FORMAT_S11PHASE, PLOT_FORMAT_MISMATCH, PLOT_FORMAT_POWER, PLOT_FORMATS},
    {PLOT_FORMAT_R, PLOT_FORMAT_X, PLOT_FORMAT_Z, PLOT_FORMAT_ZPHASE, PLOT_FORMAT_Q, PLOT_FORMAT_L, PLOT_FORMAT_C, PLOT_FORMATS},
    {PLOT_FORMAT_G, PLOT_FORMAT_B, PLOT_FORMATS},
    {PLOT_FORMAT_S21DB, PLOT_FORMAT_S21PHASE, PLOT_FORMAT_GROUP_DELAY, PLOT_FORMATS},
};
static enum plot_format slot_format[2] = {PLOT_FORMAT_S11DB, PLOT_FORMAT_SWR};
static double scale_top[2], scale_bottom[2];   /* each plot's scale, top and bottom */
static double seen_lo[2], seen_hi[2];          /* what the sweep spans, for a plot that scales itself */

/* S21 as kept: hundredths of a dB (s21_db, with the markers) and of a degree; S21_NONE where it
 * wasn't measured. */
static int16_t s21_deg[PLOT_MAX_POINTS];

enum plot_format plot_format(int slot) { return slot_format[slot ? 1 : 0]; }
bool plot_format_uses_s21(enum plot_format f)
{
    return f == PLOT_FORMAT_S21DB || f == PLOT_FORMAT_S21PHASE || f == PLOT_FORMAT_GROUP_DELAY;
}
bool plot_needs_s21(void) { return plot_format_uses_s21(slot_format[0]) || plot_format_uses_s21(slot_format[1]); }

static double clamp(double v, double limit) { return v > limit ? limit : v < -limit ? -limit : v; }

/* The points the group delay at i is taken over: two each side, fewer at the ends. */
static void delay_span(uint16_t i, uint16_t *a, uint16_t *b)
{
    *a = i >= 2 ? (uint16_t)(i - 2) : 0;
    *b = i + 2 < count ? (uint16_t)(i + 2) : (uint16_t)(count ? count - 1 : 0);
}

/* S21's group delay at point i in ns: minus its phase's turning over the span, each step's
 * difference taken within +-180 degrees, over 360 times the span's frequency. */
static double group_delay_ns(uint16_t i)
{
    uint16_t a, b;
    delay_span(i, &a, &b);
    if (b <= a || step_hz <= 0) return 0;
    double turn = 0;
    for (uint16_t k = a; k < b; k++) {
        double d = (s21_deg[k + 1] - s21_deg[k]) / 100.0;
        while (d > 180) d -= 360;
        while (d < -180) d += 360;
        turn += d;
    }
    return clamp(-turn / 360 / (step_hz * (b - a)) * 1e9, 1e6);
}

/* Point i in a format; R and X kept within +-10 kohm (an open is "very high", not a number), and
 * the others within limits of their own, for the same reason. */
static double value_of(enum plot_format f, uint16_t i)
{
    double g, r, x;
    if (f >= PLOT_FORMAT_Z && f <= PLOT_FORMAT_C) {
        plot_impedance((struct cplx){(double)gamma_re[i] / GAMMA_ONE, (double)gamma_im[i] / GAMMA_ONE}, &r, &x);
        double w = TWO_PI * frequency_of(i);
        switch (f) {
        case PLOT_FORMAT_Z: return clamp(hypot(r, x), 1e4);
        case PLOT_FORMAT_ZPHASE: return atan2(x, r) * (360 / TWO_PI);
        case PLOT_FORMAT_Q: return r > 1e-3 ? clamp(fabs(x) / r, 1000) : 1000;
        case PLOT_FORMAT_L: return x > 0 && w > 0 ? clamp(x / w * 1e9, 1e5) : 0;
        default: return x < 0 && w > 0 ? clamp(-1 / (w * x) * 1e12, 1e5) : 0;
        }
    }
    if (f == PLOT_FORMAT_G || f == PLOT_FORMAT_B) {
        /* Y = (1 - G) / (50 (1 + G)), in mS. */
        struct cplx gm = {(double)gamma_re[i] / GAMMA_ONE, (double)gamma_im[i] / GAMMA_ONE};
        double dr = 1 + gm.re, di = gm.im, d = dr * dr + di * di, nr = 1 - gm.re, ni = -gm.im;
        if (d < 1e-12) return f == PLOT_FORMAT_G ? 1000 : 0;
        double yr = (nr * dr + ni * di) / d / 50 * 1000, yi = (ni * dr - nr * di) / d / 50 * 1000;
        return clamp(f == PLOT_FORMAT_G ? yr : yi, 1000);
    }
    switch (f) {
    case PLOT_FORMAT_GROUP_DELAY:
        return group_delay_ns(i);
    case PLOT_FORMAT_MISMATCH:
        g = magnitude(i);
        return g * g < 1 - 1e-4 ? -10 * log10(1 - g * g) : 40;
    case PLOT_FORMAT_POWER:
        g = magnitude(i);
        return g < 1 ? (1 - g * g) * 100 : 0;
    case PLOT_FORMAT_S11DB:
        g = magnitude(i);
        return g > 1e-5 ? 20 * log10(g) : -100;
    case PLOT_FORMAT_SWR:
        g = magnitude(i);
        return g < 0.999 ? (1 + g) / (1 - g) : 1e3;
    case PLOT_FORMAT_S11PHASE:
        return atan2(gamma_im[i], gamma_re[i]) * (360 / TWO_PI);
    case PLOT_FORMAT_R:
    case PLOT_FORMAT_X:
        plot_impedance((struct cplx){(double)gamma_re[i] / GAMMA_ONE, (double)gamma_im[i] / GAMMA_ONE}, &r, &x);
        g = f == PLOT_FORMAT_R ? r : x;
        return g > 1e4 ? 1e4 : g < -1e4 ? -1e4 : g;
    case PLOT_FORMAT_S21DB:
        return s21_db[i] / 100.0;
    case PLOT_FORMAT_S21PHASE:
        return s21_deg[i] / 100.0;
    default:
        return 0;
    }
}

/* Whether point i has a value in a format: S21 measured there (and round it, for the delay); a
 * reactance of the part's sign for L and C. Points without one don't set a scale. */
static bool has_value(enum plot_format f, uint16_t i)
{
    if (f == PLOT_FORMAT_GROUP_DELAY) {
        uint16_t a, b;
        delay_span(i, &a, &b);
        for (uint16_t k = a; k <= b; k++)
            if (s21_db[k] == S21_NONE) return false;
        return b > a;
    }
    if (plot_format_uses_s21(f)) return s21_db[i] != S21_NONE;
    if (f == PLOT_FORMAT_L || f == PLOT_FORMAT_C) {
        double r, x;
        plot_impedance((struct cplx){(double)gamma_re[i] / GAMMA_ONE, (double)gamma_im[i] / GAMMA_ONE}, &r, &x);
        return f == PLOT_FORMAT_L ? x > 0 : x < 0;
    }
    return true;
}

/* The least a plot that scales itself spans top to bottom, so a flat trace isn't blown up. */
static double least_span(enum plot_format f)
{
    switch (f) {
    case PLOT_FORMAT_X: return 40;
    case PLOT_FORMAT_Q: return 2;
    case PLOT_FORMAT_G:
    case PLOT_FORMAT_B: return 4;
    case PLOT_FORMAT_MISMATCH: return 1;
    case PLOT_FORMAT_GROUP_DELAY: return 2;
    case PLOT_FORMAT_L:
    case PLOT_FORMAT_C: return 10;
    default: return 20;
    }
}

/* The fixed scales: |S11| 0 to -40 dB, SWR 5 to 1, phase +-180 degrees, the impedance's phase
 * +-90, the power delivered 100 to 0 %. */
static bool fixed_scale(enum plot_format f, double *top, double *bottom)
{
    switch (f) {
    case PLOT_FORMAT_S11DB:
        *top = 0;
        *bottom = -40;
        return true;
    case PLOT_FORMAT_SWR:
        *top = 5;
        *bottom = 1;
        return true;
    case PLOT_FORMAT_S11PHASE:
    case PLOT_FORMAT_S21PHASE:
        *top = 180;
        *bottom = -180;
        return true;
    case PLOT_FORMAT_ZPHASE:
        *top = 90;
        *bottom = -90;
        return true;
    case PLOT_FORMAT_POWER:
        *top = 100;
        *bottom = 0;
        return true;
    default:
        return false;
    }
}

/* A scale of four label steps of 1, 2 or 5 times a power of ten that holds lo to hi. */
static void nice_scale(double lo, double hi, double *top, double *bottom)
{
    if (!(hi >= lo) || !isfinite(lo) || !isfinite(hi)) {
        lo = -1;
        hi = 1;
    }
    if (hi - lo < 1e-6) {
        lo -= 1;
        hi += 1;
    }
    static const double m[] = {1, 2, 5};
    for (double p = 0.01; p < 1e9; p *= 10)
        for (int k = 0; k < 3; k++) {
            double step = m[k] * p, t = ceil(hi / step) * step, b = t - 4 * step;
            if (b <= lo) {
                *top = t;
                *bottom = b;
                return;
            }
        }
    *top = hi;
    *bottom = lo;
}

static int16_t row_of(int slot, double v, int height)
{
    double t = (scale_top[slot] - v) / (scale_top[slot] - scale_bottom[slot]);
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    return (int16_t)lround(t * (height - 1) * SUB);
}

/* Columns are taken in halves here, so a column's edges (c - 0.5, c + 0.5) are whole numbers: a
 * position X (in half-columns, 0 to HALVES) is point X (n - 1) / HALVES. All in integers: the
 * processor has no floating point, and this runs for every column of every plot. */
#define HALVES (2 * (PLOT_WIDTH - 1))

/* A trace's row at half-column x, in 1/(SUB HALVES) pixels, between the points. */
static int32_t trace_at(const int16_t *y, uint16_t n, uint32_t x)
{
    uint32_t num = x * (uint32_t)(n - 1), i = num / HALVES, frac = num % HALVES;
    if (i >= (uint32_t)n - 1) return (int32_t)y[n - 1] * HALVES;
    return (int32_t)y[i] * HALVES + (int32_t)(y[i + 1] - y[i]) * (int32_t)frac;
}

/* The rows a trace covers in column c: from its value at the column's left edge to the right one,
 * and every point inside, so neither a steep stretch nor a narrow dip between columns is lost. */
static void trace_rows(const int16_t *y, uint16_t n, uint16_t c, int height, int *lo, int *hi)
{
    uint32_t left = c > 0 ? 2u * c - 1 : 0, right = c < PLOT_WIDTH - 1 ? 2u * c + 1 : HALVES;
    int32_t a = trace_at(y, n, left), b = trace_at(y, n, right);
    int32_t mn = a < b ? a : b, mx = a < b ? b : a;
    /* The points inside: from ceil(left (n - 1) / HALVES) to floor(right (n - 1) / HALVES). */
    uint32_t first = (left * (uint32_t)(n - 1) + HALVES - 1) / HALVES, last = right * (uint32_t)(n - 1) / HALVES;
    for (uint32_t i = first; i <= last && i < n; i++) {
        int32_t v = (int32_t)y[i] * HALVES;
        if (v < mn) mn = v;
        if (v > mx) mx = v;
    }
    /* Rows are never negative (row_of keeps them inside the plot): rounding is adding a half. */
    const int32_t unit = SUB * HALVES;
    *lo = (int)((mn + unit / 2) / unit);
    *hi = (int)((mx + unit / 2) / unit);
    if (*hi == *lo) *hi = *lo + 1;  /* two pixels thick where it runs flat */
    if (*hi > height - 1) {
        *hi = height - 1;
        if (*lo > *hi - 1) *lo = *hi - 1;
    }
}

/* Column c of a plot: grid, the marker's dotted line, the trace. */
static void sweep_column(uint16_t top, int height, int division, const int16_t *y, uint16_t color, uint16_t c)
{
    uint16_t column[PLOT_S11_HEIGHT > PLOT_SWR_HEIGHT ? PLOT_S11_HEIGHT : PLOT_SWR_HEIGHT];
    if (c % X_DIVISION == 0) {
        for (int r = 0; r < height; r++) column[r] = PLOT_GRID;
    } else {
        /* A grid row every division: counted, not divided, for every pixel. */
        for (int r = 0, k = 0; r < height; r++, k++) {
            if (k == division) k = 0;
            column[r] = k == 0 ? PLOT_GRID : PLOT_BG;
        }
    }
    for (int n = PLOT_MARKERS - 1; n >= 0; n--)  /* the active one last, over the others */
        if (n != active && mark_index[n] >= 0 && mark_x[n] == c)
            for (int r = 1; r < height; r += 3) column[r] = marker_color(n);
    if (mark_index[active] >= 0 && mark_x[active] == c)
        for (int r = 1; r < height; r += 3) column[r] = PLOT_MARKER;
    int lo, hi;
    trace_rows(y, count, c, height, &lo, &hi);
    for (int r = lo; r <= hi; r++) column[r] = color;
    if (top == PLOT_S11_TOP) label_column(column, top, height, PLOT_LEFT + c);
    engine_screen_blit((uint16_t)(PLOT_LEFT + c), top, 1, (uint16_t)height, column);
}

static void sweep_scales(void)
{
    static const char hint[] = "tap a plot: marker, elsewhere: menu";
    plot_text((uint16_t)(PLOT_LEFT + PLOT_WIDTH - 8 * (sizeof hint - 1)), PLOT_S11_TOP - TITLE_ABOVE + 4, hint, DIM_COLOR, PLOT_BG, 1);
}

/* Each plot's title in its trace's colour, and the five labels of its scale. */
static void sweep_labels(void)
{
    for (int slot = 0; slot < 2; slot++) {
        uint16_t top = slot ? PLOT_SWR_TOP : PLOT_S11_TOP;
        int height = slot ? PLOT_SWR_HEIGHT : PLOT_S11_HEIGHT;
        int division = slot ? SWR_DIVISION : S11_DIVISION;
        enum plot_format f = slot_format[slot];
        line_text(PLOT_LEFT, (uint16_t)(top - TITLE_ABOVE), format_titles[f], format_colors[f], 2, PLOT_LEFT + 400);
        /* The scale's labels over the old ones; cleared only round them, so nothing flashes. */
        double step = (scale_top[slot] - scale_bottom[slot]) / 4;
        bool whole = fabs(step - round(step)) < 1e-9 && fabs(scale_top[slot] - round(scale_top[slot])) < 1e-9;
        int done = top - 8;  /* the rows of the scale's strip seen to so far */
        for (int k = 0; k < 5; k++) {
            char b[16];
            b[fmt_fixed(b, scale_top[slot] - k * step, whole ? 0 : 1)] = 0;
            uint8_t size = strlen(b) <= 3 ? 2 : 1;
            uint16_t w = text_width(b, size);
            int x = PLOT_LEFT - 6 - w, y = top + k * 2 * division - 4 * size;
            if (y > done) engine_screen_fill(0, (uint16_t)done, PLOT_LEFT, (uint16_t)(y - done), PLOT_BG);
            if (x > 0) engine_screen_fill(0, (uint16_t)y, (uint16_t)x, (uint16_t)(8 * size), PLOT_BG);
            line_text((uint16_t)x, (uint16_t)y, b, DIM_COLOR, size, PLOT_LEFT);
            done = y + 8 * size;
        }
        if (done < top + height + 8) engine_screen_fill(0, (uint16_t)done, PLOT_LEFT, (uint16_t)(top + height + 8 - done), PLOT_BG);
    }
}

static void sweep_text(void)
{
    /* The frequency axis: start, centre and stop. */
    char b[64];
    uint32_t axis[3] = {first_hz, (uint32_t)lround((first_hz + (double)last_hz) / 2), last_hz};
    uint16_t at = 0;
    for (int i = 0; i < 3; i++) {
        b[fmt_mhz(b, axis[i])] = 0;
        uint16_t w = text_width(b, 2);
        uint16_t x = (uint16_t)(PLOT_LEFT + i * (PLOT_WIDTH - 1) / 2);
        x = i == 0 ? x : i == 1 ? (uint16_t)(x - w / 2) : (uint16_t)(x - w + 1);
        if (x > at) engine_screen_fill(at, XLABEL_Y, (uint16_t)(x - at), 16, PLOT_BG);  /* only the gaps */
        at = plot_text(x, XLABEL_Y, b, DIM_COLOR, PLOT_BG, 2);
    }
    if (at < SCREEN_WIDTH) engine_screen_fill(at, XLABEL_Y, (uint16_t)(SCREEN_WIDTH - at), 16, PLOT_BG);

    /* The active marker: where, the SWR, the impedance, and |S21| when a plot shows it. */
    size_t k;
    double f, db21;
    struct cplx g;
    if (!marker_reading(active, &f, &g, &db21)) {
        k = put(b, 0, "Marker ");
        b[k++] = (char)('1' + active);
        put(b, k, markers[active].on ? " is outside the sweep" : " is off");
    } else {
        double r, x, m = hypot(g.re, g.im);
        plot_impedance(g, &r, &x);
        b[0] = 'M';
        b[1] = (char)('1' + active);
        b[2] = ' ';
        k = 3 + fmt_mhz(b + 3, (uint32_t)f);
        k = put(b, k, " MHz SWR ");
        k += fmt_fixed(b + k, m < 0.999 ? (1 + m) / (1 - m) : 999, 2);
        k = put(b, k, " ");
        k += fmt_fixed(b + k, r, 1);
        k = put(b, k, x < -0.05 ? "-j" : "+j");
        k += fmt_fixed(b + k, fabs(x), 1);
        if (plot_needs_s21() && !isnan(db21)) {
            k = put(b, k, " S21 ");
            k += fmt_fixed(b + k, db21, 1);
            put(b, k, "dB");
        } else {
            put(b, k, " ohm");
        }
    }
    engine_screen_fill(0, READOUT_Y, 8, 16, PLOT_BG);
    line_text(8, READOUT_Y, b, TEXT_COLOR, 2, SCREEN_WIDTH);
}

/* ---- the Smith view ---- */

static uint32_t isqrt(uint32_t v)
{
    uint32_t r = 0, bit = 1u << 30;
    while (bit > v) bit >>= 2;
    while (bit) {
        if (v >= r + bit) {
            v -= r + bit;
            r = (r >> 1) + bit;
        } else {
            r >>= 1;
        }
        bit >>= 2;
    }
    return r;
}

/* A circle of the chart, in sixteenths of a pixel; `clip`: only its part inside the chart;
 * `dash`: 0 solid, 1 dashed, 2 dotted. */
struct ring {
    int32_t x, y, r;
    uint16_t color;
    bool clip;
    uint8_t dash;
};

#define RINGS 48
/* The SWR circles: centred on the chart, radius (SWR - 1) / (SWR + 1); return-loss circles,
 * radius 10^(-RL / 20); arcs of constant Q through the chart's two ends. */
static const double swr_circles[] = {1.5, 2, 3};
static const double rl_circles[] = {6, 10, 15, 20};
static const double q_arcs[] = {0.5, 1, 2, 5};
#define SWR_COLOR PLOT_RGB(40, 120, 140)
#define RL_COLOR PLOT_RGB(120, 120, 120)
#define ADMITTANCE_COLOR PLOT_RGB(120, 80, 170)
#define Q_COLOR PLOT_RGB(190, 130, 50)
#define INDUCTIVE_BG PLOT_RGB(32, 20, 12)
#define CAPACITIVE_BG PLOT_RGB(10, 20, 34)

static uint8_t layers = PLOT_LAYERS_DEFAULT;
const char *const plot_layer_names[PLOT_LAYERS] = {"halves", "r", "x", "g", "b", "swr", "rl", "q"};
uint8_t plot_smith_layers(void) { return layers; }
static bool layer(enum plot_layer l) { return (layers >> l) & 1; }

static int rings(struct ring *out)
{
    static const double values[] = {0.2, 0.5, 1, 2, 5};
    const double R = PLOT_SMITH_R * (double)Q, cx = PLOT_SMITH_X * (double)Q, cy = PLOT_SMITH_Y * (double)Q;
    int n = 0;
    out[n++] = (struct ring){(int32_t)cx, (int32_t)cy, (int32_t)R, PLOT_EDGE, false, 0};
    /* Drawn after the grid (the rings go last to first), so they stay whole where they cross it:
     * SWR and return loss over Q, Q over the admittance grid, that over the impedance grid. */
    if (layer(PLOT_LAYER_SWR))
        for (int i = 0; i < 3; i++) {
            double s = swr_circles[i];
            out[n++] = (struct ring){(int32_t)cx, (int32_t)cy, (int32_t)lround(R * (s - 1) / (s + 1)), SWR_COLOR, false, 0};
        }
    if (layer(PLOT_LAYER_RL))
        for (int i = 0; i < 4; i++)
            out[n++] = (struct ring){(int32_t)cx, (int32_t)cy, (int32_t)lround(R * pow(10, -rl_circles[i] / 20)), RL_COLOR, false, 2};
    if (layer(PLOT_LAYER_Q))
        for (int i = 0; i < 4; i++) {
            /* Q: centre (0, +-1 / Q), radius sqrt(1 + 1 / Q^2), inside the chart only. */
            double q = q_arcs[i], r = sqrt(1 + 1 / (q * q));
            out[n++] = (struct ring){(int32_t)cx, (int32_t)lround(cy - R / q), (int32_t)lround(R * r), Q_COLOR, true, 1};
            out[n++] = (struct ring){(int32_t)cx, (int32_t)lround(cy + R / q), (int32_t)lround(R * r), Q_COLOR, true, 1};
        }
    for (int i = 0; i < 5; i++) {
        double v = values[i];
        /* Conductance v: centre (-v / (1 + v), 0), radius 1 / (1 + v); susceptance +-v: centre
         * (-1, +-1 / v), radius 1 / v, inside the chart only: the impedance grid mirrored. */
        if (layer(PLOT_LAYER_G))
            out[n++] = (struct ring){(int32_t)lround(cx - R * v / (1 + v)), (int32_t)cy, (int32_t)lround(R / (1 + v)), ADMITTANCE_COLOR, false, 1};
        if (layer(PLOT_LAYER_B)) {
            out[n++] = (struct ring){(int32_t)lround(cx - R), (int32_t)lround(cy - R / v), (int32_t)lround(R / v), ADMITTANCE_COLOR, true, 1};
            out[n++] = (struct ring){(int32_t)lround(cx - R), (int32_t)lround(cy + R / v), (int32_t)lround(R / v), ADMITTANCE_COLOR, true, 1};
        }
    }
    for (int i = 0; i < 5; i++) {
        double v = values[i];
        /* Resistance v: centre (v / (1 + v), 0), radius 1 / (1 + v). */
        if (layer(PLOT_LAYER_R))
            out[n++] = (struct ring){(int32_t)lround(cx + R * v / (1 + v)), (int32_t)cy, (int32_t)lround(R / (1 + v)), PLOT_GRID, false, 0};
        /* Reactance +v and -v: centre (1, +-1 / v), radius 1 / v, inside the chart only. */
        if (layer(PLOT_LAYER_X)) {
            out[n++] = (struct ring){(int32_t)lround(cx + R), (int32_t)lround(cy - R / v), (int32_t)lround(R / v), PLOT_GRID, true, 0};
            out[n++] = (struct ring){(int32_t)lround(cx + R), (int32_t)lround(cy + R / v), (int32_t)lround(R / v), PLOT_GRID, true, 0};
        }
    }
    return n;
}

/* Whether pixel (c, py) of a dashed (1) or dotted (2) circle is left out: counted along the
 * circle, by x where it runs more across than up and down, by y elsewhere, so the dashes come out
 * even whichever way it runs. */
static bool dashed_off(const struct ring *g, int c, int py)
{
    int32_t dx = c * Q - g->x, dy = py * Q - g->y;
    int along = (dy < 0 ? -dy : dy) > (dx < 0 ? -dx : dx) ? c : py;
    if (g->dash == 1) return (along / 4) % 2 == 1;
    return along % 3 != 0;
}

/* Sets rows from y0 to y1 (sixteenths, either order) in a column of the chart, in a colour; with
 * `clip`, only inside the chart's outer circle; a dashed or dotted ring's pattern from `g`. */
static void mark_dashed(uint16_t *column, int c, int32_t y0, int32_t y1, uint16_t color, bool clip, int thick,
                        const struct ring *g)
{
    if (y0 > y1) {
        int32_t t = y0;
        y0 = y1;
        y1 = t;
    }
    int lo = (int)((y0 + Q / 2) >> 4), hi = (int)((y1 + Q / 2) >> 4) + thick;
    if (lo < PLOT_SMITH_Y - PLOT_SMITH_R) lo = PLOT_SMITH_Y - PLOT_SMITH_R;
    if (hi > PLOT_SMITH_Y + PLOT_SMITH_R) hi = PLOT_SMITH_Y + PLOT_SMITH_R;
    int dx = c - PLOT_SMITH_X;
    for (int py = lo; py <= hi; py++) {
        int i = py - (PLOT_SMITH_Y - PLOT_SMITH_R);
        if (i < 0 || i > 2 * PLOT_SMITH_R) continue;
        int dy = py - PLOT_SMITH_Y;
        if (clip && dx * dx + dy * dy > PLOT_SMITH_R * PLOT_SMITH_R) continue;
        if (g && g->dash && dashed_off(g, c, py)) continue;
        column[i] = color;
    }
}

static void mark(uint16_t *column, int c, int32_t y0, int32_t y1, uint16_t color, bool clip, int thick)
{
    mark_dashed(column, c, y0, y1, color, clip, thick, NULL);
}

/* A circle where it crosses column c: each half (above and below its centre) from its height at
 * the column's left edge to the right one, through its top or bottom when that is inside. */
static void ring_column(uint16_t *column, int c, const struct ring *g)
{
    int32_t xl = c * Q - Q / 2, xr = c * Q + Q / 2;
    if (xr < g->x - g->r || xl > g->x + g->r) return;
    int32_t ys[4];
    int n = 0;
    int32_t edges[2] = {xl, xr};
    for (int e = 0; e < 2; e++) {
        int32_t d = edges[e] - g->x;
        if (d < -g->r || d > g->r) continue;
        ys[n++] = (int32_t)isqrt((uint32_t)g->r * (uint32_t)g->r - (uint32_t)(d * d));
    }
    if ((g->x - g->r >= xl && g->x - g->r <= xr) || (g->x + g->r >= xl && g->x + g->r <= xr)) ys[n++] = 0;  /* its side */
    if (g->x >= xl && g->x <= xr) ys[n++] = g->r;                                                          /* its top */
    int32_t lo = ys[0], hi = ys[0];
    for (int i = 1; i < n; i++) {
        if (ys[i] < lo) lo = ys[i];
        if (ys[i] > hi) hi = ys[i];
    }
    mark_dashed(column, c, g->y - hi, g->y - lo, g->color, g->clip, 0, g);
    mark_dashed(column, c, g->y + lo, g->y + hi, g->color, g->clip, 0, g);
}

static struct ring ring[RINGS];
static int nrings;

/* Point i's place on the chart, in sixteenths; one outside the chart (a raw reading can be) is
 * drawn on its edge. */
static void smith_point(uint16_t i)
{
    int32_t re = gamma_re[i], im = gamma_im[i];
    uint32_t m = isqrt((uint32_t)(re * re) + (uint32_t)(im * im));
    if (m > GAMMA_ONE) {
        re = re * GAMMA_ONE / (int32_t)m;
        im = im * GAMMA_ONE / (int32_t)m;
    }
    at_a[i] = (int16_t)(PLOT_SMITH_X * Q + re * (PLOT_SMITH_R * Q) / GAMMA_ONE);
    at_b[i] = (int16_t)(PLOT_SMITH_Y * Q - im * (PLOT_SMITH_R * Q) / GAMMA_ONE);
}

static void smith_column(int c)
{
    uint16_t column[2 * PLOT_SMITH_R + 1];
    if (layer(PLOT_LAYER_HALVES)) {
        /* Inside the chart, the inductive half (above the line) warm, the capacitive one cool. */
        int dx = c - PLOT_SMITH_X;
        for (int i = 0; i <= 2 * PLOT_SMITH_R; i++) {
            int dy = i - PLOT_SMITH_R;
            column[i] = dx * dx + dy * dy > PLOT_SMITH_R * PLOT_SMITH_R ? PLOT_BG : dy < 0 ? INDUCTIVE_BG : CAPACITIVE_BG;
        }
    } else {
        for (int i = 0; i <= 2 * PLOT_SMITH_R; i++) column[i] = PLOT_BG;
    }
    mark(column, c, PLOT_SMITH_Y * Q, PLOT_SMITH_Y * Q, PLOT_GRID, true, 0);  /* the real axis */
    for (int k = nrings - 1; k >= 0; k--) ring_column(column, c, &ring[k]);  /* the outer circle last */
    /* The trace: each stretch between two points, where it crosses this column. */
    int32_t xl = c * Q - Q / 2, xr = c * Q + Q / 2;
    for (uint16_t i = 0; i + 1 < count; i++) {
        int32_t x0 = at_a[i], x1 = at_a[i + 1], y0 = at_b[i], y1 = at_b[i + 1];
        if ((x0 < xl && x1 < xl) || (x0 > xr && x1 > xr)) continue;
        if (x0 == x1) {
            mark(column, c, y0, y1, PLOT_S11_COLOR, false, 1);
            continue;
        }
        int32_t a = x0 < x1 ? x0 : x1, b = x0 < x1 ? x1 : x0;
        int32_t from = a > xl ? a : xl, to = b < xr ? b : xr;
        int32_t ya = y0 + (y1 - y0) * (from - x0) / (x1 - x0), yb = y0 + (y1 - y0) * (to - x0) / (x1 - x0);
        mark(column, c, ya, yb, PLOT_S11_COLOR, false, 1);
    }
    /* The markers: a small square round each, the active one last. */
    for (int k = 0; k <= PLOT_MARKERS; k++) {
        int n = k < PLOT_MARKERS ? k : active;
        if ((k < PLOT_MARKERS && n == active) || mark_index[n] < 0) continue;
        int d = c - mark_x[n], my = mark_y[n];
        if (d < -5 || d > 5) continue;
        uint16_t color = marker_color(n);
        if (d == -5 || d == 5) {
            mark(column, c, (my - 5) * Q, (my + 5) * Q, color, false, 0);
        } else {
            mark(column, c, (my - 5) * Q, (my - 5) * Q, color, false, 0);
            mark(column, c, (my + 5) * Q, (my + 5) * Q, color, false, 0);
        }
    }
    label_column(column, PLOT_SMITH_Y - PLOT_SMITH_R, 2 * PLOT_SMITH_R + 1, c);
    engine_screen_blit((uint16_t)c, PLOT_SMITH_Y - PLOT_SMITH_R, 1, 2 * PLOT_SMITH_R + 1, column);
}

static void smith_scales(void)
{
    /* What the layers on are, each in its colour, above the hints. */
    static const struct {
        uint8_t layer;
        const char *text;
        uint16_t color;
    } legend[] = {
        {PLOT_LAYER_SWR, "SWR circles: 1.5, 2, 3", SWR_COLOR},
        {PLOT_LAYER_RL, "Return loss: 6, 10, 15, 20 dB", RL_COLOR},
        {PLOT_LAYER_Q, "Q arcs: 0.5, 1, 2, 5", Q_COLOR},
        {PLOT_LAYER_G, "Admittance grid (G, B)", ADMITTANCE_COLOR},
        {PLOT_LAYER_HALVES, "Warm: inductive, cool: capacitive", PLOT_RGB(200, 160, 120)},
    };
    uint16_t y = 360;
    for (int i = (int)(sizeof legend / sizeof legend[0]) - 1; i >= 0; i--) {
        bool on = layer((enum plot_layer)legend[i].layer) || (legend[i].layer == PLOT_LAYER_G && layer(PLOT_LAYER_B));
        if (!on) continue;
        y = (uint16_t)(y - 12);
        plot_text(PANEL_X, y, legend[i].text, legend[i].color, PLOT_BG, 1);
    }
    plot_text(PANEL_X, 376, "Tap the chart: marker", DIM_COLOR, PLOT_BG, 1);
    plot_text(PANEL_X, 392, "Tap here: menu", DIM_COLOR, PLOT_BG, 1);
    plot_text(PANEL_X, 408, "Middle button: sweep view", DIM_COLOR, PLOT_BG, 1);
    plot_text(PANEL_X, 40, "Smith chart, 50 ohm", PLOT_S11_COLOR, PLOT_BG, 2);
}

static void panel_line(int line, const char *label, const char *value)
{
    uint16_t y = (uint16_t)(104 + 26 * line);
    uint16_t x = plot_text(PANEL_X, y, label, DIM_COLOR, PLOT_BG, 2);
    x = plot_text(x, y, value, TEXT_COLOR, PLOT_BG, 2);
    if (x < SCREEN_WIDTH) engine_screen_fill(x, y, (uint16_t)(SCREEN_WIDTH - x), 16, PLOT_BG);
}

static void smith_text(void)
{
    /* The active marker: frequency, SWR, return loss, impedance, and what it is like. */
    static const char *const modes[] = {"", ": lowest SWR", ": highest S21", ": lowest S21"};
    char b[32];
    memcpy(b, "Marker 1", 9);
    b[7] = (char)('1' + active);
    put(b, 8, modes[markers[active].mode]);
    line_text(PANEL_X, 72, b, DIM_COLOR, 2, SCREEN_WIDTH);
    double f, db21;
    struct cplx g;
    if (!marker_reading(active, &f, &g, &db21)) {
        for (int line = 0; line < 6; line++) panel_line(line, "", line ? "" : markers[active].on ? "outside the sweep" : "off");
        return;
    }
    double r, x, m = hypot(g.re, g.im);
    plot_impedance(g, &r, &x);
    double swr = m < 0.999 ? (1 + m) / (1 - m) : 999;
    put(b, fmt_mhz(b, (uint32_t)f), " MHz");
    panel_line(0, "", b);
    b[fmt_fixed(b, swr, 2)] = 0;
    panel_line(1, "SWR  ", b);
    put(b, fmt_fixed(b, m > 1e-5 ? -20 * log10(m) : 100, 1), " dB");
    panel_line(2, "RL   ", b);
    put(b, fmt_fixed(b, r, 1), " ohm");
    panel_line(3, "R    ", b);
    size_t k = put(b, 0, x < -0.05 ? "-" : "+");
    put(b, k + fmt_fixed(b + k, fabs(x), 1), " ohm");
    panel_line(4, "X    ", b);
    /* The reactance as the part that would give it at this frequency. */
    if (fabs(x) < 0.05) {
        panel_line(5, "", "no reactance");
    } else if (x > 0) {
        put(b, fmt_fixed(b, x / (TWO_PI * f) * 1e9, 2), " nH");
        panel_line(5, "L    ", b);
    } else {
        put(b, fmt_fixed(b, 1 / (TWO_PI * f * -x) * 1e12, 2), " pF");
        panel_line(5, "C    ", b);
    }
}

/* ---- both views ---- */

/* The labels drawn with the columns: in the sweep view the markers' numbers at the top of their
 * lines; on the Smith chart each SWR circle's value just below it on the left and the markers'
 * numbers beside their squares, kept inside the chart's columns. */
static void chart_labels(bool smith)
{
    nlabels = 0;
    if (!smith) {
        for (int n = 0; n < PLOT_MARKERS; n++) {
            if (mark_index[n] < 0 || mark_x[n] + 12 >= PLOT_WIDTH) continue;
            char t[2] = {(char)('1' + n), 0};
            add_label(PLOT_LEFT + mark_x[n] + 3, PLOT_S11_TOP + 2, t, marker_color(n));
        }
        return;
    }
    static const char *const swr_labels[] = {"1.5", "2", "3"};
    for (int i = 0; i < 3 && layer(PLOT_LAYER_SWR); i++) {
        double s = swr_circles[i];
        int r = (int)lround(PLOT_SMITH_R * (s - 1) / (s + 1));
        add_label(PLOT_SMITH_X - r - 26, PLOT_SMITH_Y + 3, swr_labels[i], SWR_COLOR);
    }
    for (int n = 0; n < PLOT_MARKERS; n++) {
        if (mark_index[n] < 0) continue;
        char t[2] = {(char)('1' + n), 0};
        int x = mark_x[n] + 8, y = mark_y[n] - 14;
        if (x + 8 > PLOT_SMITH_X + PLOT_SMITH_R + 1) x = mark_x[n] - 16;  /* on the left, inside */
        if (y < PLOT_SMITH_Y - PLOT_SMITH_R) y = PLOT_SMITH_Y - PLOT_SMITH_R;
        add_label(x, y, t, marker_color(n));
    }
}

/* Takes in the scan just made: the next part of the sweep on the screen, or a new sweep. */
/* ---- electrical delay ----
 *
 * The screen shows S11 and S21 turned by e^(j 2 pi f t): a delay t (in picoseconds; for S11 the
 * round trip) takes out a cable's turning, as the stock firmware's edelay does. Only the screen:
 * `scan` and `data` answer as measured. */

static int32_t edelay_ps;

int32_t plot_edelay(void) { return edelay_ps; }

static struct cplx turned(struct cplx v, double f, double ps)
{
    double a = TWO_PI * f * ps * 1e-12, c = cos(a), s = sin(a);
    return (struct cplx){v.re * c - v.im * s, v.re * s + v.im * c};
}

static int16_t wrap_centidegrees(double deg100)
{
    deg100 = fmod(deg100, 36000);
    if (deg100 > 18000) deg100 -= 36000;
    if (deg100 < -18000) deg100 += 36000;
    return (int16_t)lround(deg100);
}

/* ---- averaging over sweeps ----
 *
 * The screen can show a running average of the last 1 to 16 sweeps of the same range: a new sweep
 * (or its parts, as the app takes a long one) is blended into what is shown, the k-th with weight
 * 1/k up to the number chosen. Slow drift between sweeps, which averaging each point can't take
 * out, goes down this way. Only the screen: `scan` and `data` answer as measured. */

static uint8_t avg_sweeps = 1;
static uint16_t sweeps_seen;  /* sweeps blended into what is shown, at most avg_sweeps */
static uint16_t write_end;    /* where the last scan taken in ended */

uint8_t plot_avg_sweeps(void) { return avg_sweeps; }

void plot_set_avg_sweeps(uint8_t n)
{
    if (n < 1) n = 1;
    if (n > 16) n = 16;
    avg_sweeps = n;
    if (sweeps_seen > n) sweeps_seen = n;
}

static struct cplx s21_at(uint16_t i)
{
    double m = pow(10, s21_db[i] / 2000.0), a = s21_deg[i] / 100.0 * (TWO_PI / 360);
    return (struct cplx){m * cos(a), m * sin(a)};
}

/* Takes in the scan just made: the next part of the sweep on the screen, the same sweep again
 * (blended in when averaging), or a new sweep. */
static void take(bool raw)
{
    struct cplx v;
    uint16_t n = sweep_data(0, 0, &v);
    if (n > SWEEP_MAX_POINTS) n = SWEEP_MAX_POINTS;
    double step = (double)(sweep_now.stop - sweep_now.start) / (n - 1);
    bool same_kind = count > 0 && raw == shown_raw && fabs(step - step_hz) <= 2;
    bool next = same_kind && write_end + n <= PLOT_MAX_POINTS && fabs((double)sweep_now.start - ((double)last_hz + step_hz)) <= 2;
    bool again = !next && same_kind && n <= count && fabs((double)sweep_now.start - first_hz) <= 2;
    uint16_t pos = 0;
    if (next) {
        pos = write_end;
    } else if (again) {
        if (sweeps_seen < avg_sweeps) sweeps_seen++;
    } else {
        count = 0;
        first_hz = sweep_now.start;
        step_hz = step;
        shown_raw = raw;
        sweeps_seen = 1;
    }
    double w = 1.0 / (sweeps_seen ? sweeps_seen : 1);  /* the new sweep's weight where one is shown already */
    for (uint16_t i = 0; i < n; i++) {
        uint16_t at = (uint16_t)(pos + i);
        bool blend = at < count && w < 1;
        double f = sweep_frequency(sweep_now.start, sweep_now.stop, n, i);
        sweep_data(0, i, &v);
        if (edelay_ps) v = turned(v, f, edelay_ps);
        if (blend) {
            struct cplx old = {(double)gamma_re[at] / GAMMA_ONE, (double)gamma_im[at] / GAMMA_ONE};
            v = (struct cplx){old.re + (v.re - old.re) * w, old.im + (v.im - old.im) * w};
        }
        double re = v.re * GAMMA_ONE, im = v.im * GAMMA_ONE;
        gamma_re[at] = (int16_t)(re > 32767 ? 32767 : re < -32767 ? -32767 : lround(re));
        gamma_im[at] = (int16_t)(im > 32767 ? 32767 : im < -32767 ? -32767 : lround(im));
        struct cplx t;
        sweep_data(1, i, &t);
        if (hypot(t.re, t.im) > 0) {
            if (edelay_ps) t = turned(t, f, edelay_ps);
            if (blend && s21_db[at] != S21_NONE) {
                struct cplx old = s21_at(at);
                t = (struct cplx){old.re + (t.re - old.re) * w, old.im + (t.im - old.im) * w};
            }
            double m21 = hypot(t.re, t.im);
            double db = m21 > 0 ? 20 * log10(m21) * 100 : -31000, deg = atan2(t.im, t.re) * (36000 / TWO_PI);
            s21_db[at] = (int16_t)(db > 32000 ? 32000 : db < -31000 ? -31000 : lround(db));
            s21_deg[at] = wrap_centidegrees(deg);
        } else {
            s21_db[at] = S21_NONE;
            s21_deg[at] = 0;
        }
    }
    if (pos + n > count) count = (uint16_t)(pos + n);
    write_end = (uint16_t)(pos + n);
    last_hz = sweep_now.stop;
    /* The lowest SWR over all of it; a corrected point that reads exactly zero is outside the
     * calibration (the stock firmware's answer there), not a perfect match. */
    uint32_t least = 0xFFFFFFFFu;
    outside_cal = false;
    for (uint16_t i = 0; i < count; i++) {
        int32_t a = gamma_re[i], b = gamma_im[i];
        uint32_t m2 = (uint32_t)(a * a) + (uint32_t)(b * b);
        if (!raw && m2 == 0) {
            outside_cal = true;
            continue;
        }
        if (m2 < least) {
            least = m2;
            best = i;
        }
    }
    best_gamma = (struct cplx){(double)gamma_re[best] / GAMMA_ONE, (double)gamma_im[best] / GAMMA_ONE};
    best_g = hypot(best_gamma.re, best_gamma.im);
}

enum stage { ST_IDLE, ST_PREP, ST_SCALES, ST_HEADER, ST_COLS_A, ST_COLS_B, ST_TEXT };
static enum stage stage = ST_IDLE;
bool plot_drawing(void) { return stage != ST_IDLE; }
static void start(void);

/* ---- drawing, a step at a time ----
 *
 * A sweep is drawn in steps (the rows or the chart's places, 64 points at a time; the fixed parts;
 * the header; a column; the text), so the main loop can draw between commands without holding the
 * shell up for long: plot_poll runs steps for up to 10 ms, plot_flush runs them all. A new sweep,
 * view or screen starts the drawing again. */

enum clear { CLEAR_NONE, CLEAR_PANEL, CLEAR_ALL };
static uint16_t progress;
static uint32_t busy_ms;
static enum clear clear_mode = CLEAR_NONE;
static uint16_t clear_from;

static bool prep_rows;  /* the first step's second pass: the rows, once the scales are known */

static void start(void)
{
    if (count < 2) return;
    stage = ST_PREP;
    progress = 0;
    busy_ms = 0;
    prep_rows = false;
    for (int slot = 0; slot < 2; slot++) {
        seen_lo[slot] = 1e300;
        seen_hi[slot] = -1e300;
    }
}

static void header(void)
{
    char b[64];
    size_t k = fmt_mhz(b, first_hz);
    k = put(b, k, " - ");
    k += fmt_mhz(b + k, last_hz);
    k = put(b, k, " MHz, ");
    k += fmt_u32(b + k, count);
    put(b, k, " points");
    /* Over the old line, cleared only round its text, so it doesn't flash. */
    const char *state = shown_raw ? "RAW" : outside_cal ? "OUTSIDE CAL" : "CORRECTED";
    uint16_t state_x = (uint16_t)(SCREEN_WIDTH - 8 - text_width(state, 2));
    engine_screen_fill(0, 0, SCREEN_WIDTH, HEADER_Y, PLOT_BG);
    engine_screen_fill(0, HEADER_Y + 16, SCREEN_WIDTH, PLOT_S11_TOP - TITLE_ABOVE - 4 - HEADER_Y - 16, PLOT_BG);
    engine_screen_fill(0, HEADER_Y, 8, 16, PLOT_BG);
    line_text(8, HEADER_Y, b, TEXT_COLOR, 2, state_x);
    line_text(state_x, HEADER_Y, state, shown_raw || outside_cal ? RAW_COLOR : CORRECTED_COLOR, 2, SCREEN_WIDTH);
}

static void step(void)
{
    bool smith = view == PLOT_VIEW_SMITH;
    switch (stage) {
    case ST_IDLE:
        return;
    case ST_PREP: {
        uint16_t end = (uint16_t)(progress + 64 < count ? progress + 64 : count);
        for (uint16_t i = progress; i < end; i++) {
            if (smith) {
                smith_point(i);
            } else if (!prep_rows) {
                /* First what a plot that scales itself has to hold. */
                for (int slot = 0; slot < 2; slot++) {
                    double t, b;
                    if (fixed_scale(slot_format[slot], &t, &b) || !has_value(slot_format[slot], i)) continue;
                    double v = value_of(slot_format[slot], i);
                    if (v < seen_lo[slot]) seen_lo[slot] = v;
                    if (v > seen_hi[slot]) seen_hi[slot] = v;
                }
            } else {
                at_a[i] = row_of(0, value_of(slot_format[0], i), PLOT_S11_HEIGHT);
                at_b[i] = row_of(1, value_of(slot_format[1], i), PLOT_SWR_HEIGHT);
            }
        }
        progress = end;
        if (progress < count) return;
        if (!smith && !prep_rows) {
            for (int slot = 0; slot < 2; slot++)
                if (!fixed_scale(slot_format[slot], &scale_top[slot], &scale_bottom[slot])) {
                    if (seen_lo[slot] > seen_hi[slot]) {
                        /* No point with a value: an empty S21 plot from -80 dB, or (L, C, the
                         * delay) one from 0. */
                        bool db = slot_format[slot] == PLOT_FORMAT_S21DB;
                        seen_lo[slot] = db ? -80 : 0;
                        seen_hi[slot] = db ? 0 : least_span(slot_format[slot]);
                    }
                    /* At least least_span top to bottom: a flat trace isn't blown up. */
                    double least = least_span(slot_format[slot]), mid = (seen_lo[slot] + seen_hi[slot]) / 2;
                    if (seen_hi[slot] - seen_lo[slot] < least) {
                        seen_lo[slot] = mid - least / 2;
                        seen_hi[slot] = mid + least / 2;
                    }
                    nice_scale(seen_lo[slot], seen_hi[slot], &scale_top[slot], &scale_bottom[slot]);
                }
            prep_rows = true;
            progress = 0;
            return;
        }
        resolve_markers();
        for (int n = 0; n < PLOT_MARKERS; n++) {
            double f, db21;
            struct cplx g;
            if (!marker_reading(n, &f, &g, &db21)) continue;
            if (smith) {
                double m = hypot(g.re, g.im);
                if (m > 1) {
                    g.re /= m;
                    g.im /= m;
                }
                mark_x[n] = (int)lround(PLOT_SMITH_X + g.re * PLOT_SMITH_R);
                mark_y[n] = (int)lround(PLOT_SMITH_Y - g.im * PLOT_SMITH_R);
            } else {
                mark_x[n] = (int)lround((f - first_hz) / ((double)last_hz - first_hz) * (PLOT_WIDTH - 1));
            }
        }
        if (smith) nrings = rings(ring);
        chart_labels(smith);
        stage = ST_SCALES;
        return;
    }
    case ST_SCALES:
        if (scales_for != (int)view || clear_mode == CLEAR_ALL) {
            engine_screen_fill(0, 0, SCREEN_WIDTH, PLOT_FOOTER_TOP, PLOT_BG);
        } else if (clear_mode == CLEAR_PANEL) {
            /* Only where a menu's panel was: the rest is drawn over without a flash. */
            engine_screen_fill(clear_from, 0, (uint16_t)(SCREEN_WIDTH - clear_from), PLOT_FOOTER_TOP, PLOT_BG);
        }
        if (scales_for != (int)view || clear_mode != CLEAR_NONE) {
            if (smith) smith_scales();
            else sweep_scales();
        }
        scales_for = (int)view;
        clear_mode = CLEAR_NONE;
        shown = true;
        stage = ST_HEADER;
        return;
    case ST_HEADER:
        header();
        if (!smith) sweep_labels();
        stage = ST_COLS_A;
        progress = 0;
        return;
    case ST_COLS_A:
        if (smith) {
            smith_column(PLOT_SMITH_X - PLOT_SMITH_R + progress);
            if (++progress > 2 * PLOT_SMITH_R) stage = ST_TEXT;
        } else {
            sweep_column(PLOT_S11_TOP, PLOT_S11_HEIGHT, S11_DIVISION, at_a, format_colors[slot_format[0]], progress);
            if (++progress == PLOT_WIDTH) {
                stage = ST_COLS_B;
                progress = 0;
            }
        }
        return;
    case ST_COLS_B:
        sweep_column(PLOT_SWR_TOP, PLOT_SWR_HEIGHT, SWR_DIVISION, at_b, format_colors[slot_format[1]], progress);
        if (++progress == PLOT_WIDTH) stage = ST_TEXT;
        return;
    case ST_TEXT:
        if (smith) smith_text();
        else sweep_text();
        stage = ST_IDLE;
        return;
    }
}

/* Where a whole drawing's time went, by stage, in microseconds (`drawtime`). */
static uint32_t stage_us[ST_TEXT + 1], last_stage_us[ST_TEXT + 1];

static void run(uint32_t budget_ms)
{
    if (held || stage == ST_IDLE) return;
    uint32_t began = engine_millis();
    while (stage != ST_IDLE) {
        enum stage was = stage;
        uint32_t t = engine_micros();
        step();
        stage_us[was] += engine_micros() - t;
        if (budget_ms && engine_millis() - began >= budget_ms) break;
    }
    busy_ms += engine_millis() - began;
    if (stage == ST_IDLE) {
        draw_ms = busy_ms;
        memcpy(last_stage_us, stage_us, sizeof stage_us);
        memset(stage_us, 0, sizeof stage_us);
    }
}

void plot_draw_times(uint32_t us[6])
{
    for (int k = ST_PREP; k <= ST_TEXT; k++) us[k - ST_PREP] = last_stage_us[k];
}

void plot_poll(void) { run(10); }
void plot_flush(void) { run(0); }

void plot_sweep(bool raw)
{
    struct cplx v;
    if (sweep_data(0, 0, &v) < 2) return;
    take(raw);
    start();
}

void plot_marker(int n, bool *on, enum plot_marker_mode *mode, uint32_t *hz, int *index)
{
    *index = resolve_marker(n);  /* now, whether or not the screen has been drawn since */
    *on = markers[n].on;
    *mode = markers[n].mode;
    *hz = markers[n].hz;
}

int plot_marker_active(void) { return active; }

bool plot_marker_value(int n, double *f, struct cplx *g)
{
    if (n < 0 || n >= PLOT_MARKERS) return false;
    mark_index[n] = resolve_marker(n);
    double db21;
    return marker_reading(n, f, g, &db21);
}

void plot_marker_set(int n, bool on, enum plot_marker_mode mode, uint32_t hz)
{
    if (n < 0 || n >= PLOT_MARKERS) return;
    markers[n] = (struct marker){on, mode, hz};
    /* The active one switched off: the first that is still on takes over. */
    for (int k = 0; !markers[active].on && k < PLOT_MARKERS; k++)
        if (markers[k].on) active = k;
    start();
}

void plot_marker_select(int n)
{
    if (n < 0 || n >= PLOT_MARKERS) return;
    active = n;
    if (!markers[n].on) markers[n] = (struct marker){true, PLOT_MARK_FIXED, (uint32_t)(first_hz + (last_hz - first_hz) / 2)};
    start();
}

void plot_marker_step(int by)
{
    if (count < 2) return;
    /* Off: the first step only switches it on (in the middle), so it can be seen before it moves. */
    if (!markers[active].on) return plot_marker_select(active);
    /* From where it is now: one that follows the lowest SWR or a peak starts at that point. */
    int at = resolve_marker(active);
    int i = (at >= 0 ? at : index_of_hz(markers[active].hz)) + by;
    if (i < 0) i = 0;
    if (i >= count) i = count - 1;
    markers[active] = (struct marker){true, PLOT_MARK_FIXED, frequency_of((uint16_t)i)};
    start();
}

bool plot_place_marker(int x, int y)
{
    if (count < 2) return false;
    int best_i = -1;
    if (view == PLOT_VIEW_SMITH) {
        int dx = x - PLOT_SMITH_X, dy = y - PLOT_SMITH_Y;
        /* A little outside the circle still counts: opens, shorts and resonators sit on its edge. */
        if (dx * dx + dy * dy > (PLOT_SMITH_R + 10) * (PLOT_SMITH_R + 10)) return false;
        /* The point drawn nearest the tap. */
        int32_t tx = x * Q, ty = y * Q;
        uint32_t near = 0xFFFFFFFFu;
        for (uint16_t i = 0; i < count; i++) {
            smith_point(i);
            int32_t ex = (at_a[i] - tx) / 4, ey = (at_b[i] - ty) / 4;
            uint32_t d = (uint32_t)(ex * ex) + (uint32_t)(ey * ey);
            if (d < near) {
                near = d;
                best_i = i;
            }
        }
    } else {
        bool in_plot = x >= PLOT_LEFT && x < PLOT_LEFT + PLOT_WIDTH &&
                       ((y >= PLOT_S11_TOP && y < PLOT_S11_TOP + PLOT_S11_HEIGHT) || (y >= PLOT_SWR_TOP && y < PLOT_SWR_TOP + PLOT_SWR_HEIGHT));
        if (!in_plot) return false;
        best_i = (int)lroundf((float)(x - PLOT_LEFT) * (count - 1) / (PLOT_WIDTH - 1));
    }
    markers[active] = (struct marker){true, PLOT_MARK_FIXED, frequency_of((uint16_t)best_i)};
    start();
    return true;
}

uint16_t plot_file_points(bool *raw, bool *with_s21)
{
    *raw = shown_raw;
    *with_s21 = count > 0;
    for (uint16_t i = 0; i < count; i++)
        if (s21_db[i] == S21_NONE) *with_s21 = false;
    return count;
}

void plot_file_point(uint16_t i, uint32_t *hz, struct cplx *s11, struct cplx *s21)
{
    double f = first_hz + step_hz * i;
    *hz = frequency_of(i);
    /* As measured: the electrical delay the screen turns them by, taken out again. */
    *s11 = turned((struct cplx){(double)gamma_re[i] / GAMMA_ONE, (double)gamma_im[i] / GAMMA_ONE}, f, -edelay_ps);
    *s21 = s21_db[i] == S21_NONE ? (struct cplx){0, 0} : turned(s21_at(i), f, -edelay_ps);
}

void plot_set_edelay(int32_t ps)
{
    if (ps == edelay_ps) return;
    /* What is on the screen turns by the difference, point by point. */
    double d = (double)ps - edelay_ps;
    for (uint16_t i = 0; i < count; i++) {
        double f = first_hz + step_hz * i;
        struct cplx g = turned((struct cplx){(double)gamma_re[i] / GAMMA_ONE, (double)gamma_im[i] / GAMMA_ONE}, f, d);
        gamma_re[i] = (int16_t)lround(g.re * GAMMA_ONE);
        gamma_im[i] = (int16_t)lround(g.im * GAMMA_ONE);
        if (s21_db[i] != S21_NONE) s21_deg[i] = wrap_centidegrees(s21_deg[i] + TWO_PI * f * d * 1e-12 * (36000 / TWO_PI));
    }
    if (count) best_gamma = turned(best_gamma, frequency_of(best), d);
    edelay_ps = ps;
    start();
}

void plot_set_format(int slot, enum plot_format f)
{
    if (f >= PLOT_FORMATS) return;
    slot_format[slot ? 1 : 0] = f;
    start();
}

void plot_set_smith_layers(uint8_t l)
{
    if (l == layers) return;
    layers = l;
    clear_mode = CLEAR_ALL;  /* the legend changes with them */
    start();
}

void plot_set_view(enum plot_view v)
{
    if (v >= PLOT_VIEWS || v == view) return;
    view = v;
    start();
}

void plot_hold(bool on)
{
    held = on;
    if (on) return;
    if (count >= 2) {
        clear_mode = CLEAR_ALL;
        start();
    } else {
        engine_screen_fill(0, 0, SCREEN_WIDTH, 480, PLOT_BG);
        shown = false;  /* the firmware's status screen comes back */
    }
}

void plot_release_panel(uint16_t x)
{
    held = false;
    if (count < 2) {
        engine_screen_fill(0, 0, SCREEN_WIDTH, 480, PLOT_BG);
        shown = false;
        return;
    }
    if (clear_mode != CLEAR_ALL) {
        clear_mode = CLEAR_PANEL;
        clear_from = x;
    }
    start();
}

#endif
