/* The NanoVNA-H's sweep screen (image 5; docs/h-firmware.md, section 5), laid out as the F V2's
 * open firmware lays out its own (src/common/plot.c), on 320 x 240 with the 8 x 8 font: the range
 * and whether the readings are corrected at the top; two plots, each any of the seventeen formats
 * VMAT VNA's charts have, titled in its colour, with the F V2's scales; the frequency axis; the
 * active marker's readout; a status line. Or the sweep on a Smith chart. Drawn a column at a time
 * through h_screen_blit, without a frame buffer: 16 KB of RAM. */
#include "plot_h.h"

#ifndef IMAGE
#define IMAGE 5
#endif
#if IMAGE >= 5

#include <math.h>
#include <string.h>

#include "../common/font8x8.h"
#include "../common/out.h"
#include "commands_h.h"
#include "h_engine.h"
#include "screen_h.h"
#include "touch_h.h"

#define RGB SCREEN_RGB
#define BG RGB(0, 0, 0)
#define GRID RGB(60, 60, 60)
#define TEXT RGB(240, 240, 240)
#define DIM RGB(150, 150, 150)
#define MARK_ACTIVE RGB(240, 240, 240)
#define MARK_OTHER RGB(130, 130, 130)
#define RAW_COLOR RGB(255, 120, 90)
#define CORRECTED_COLOR RGB(124, 155, 255)
#define TWO_PI 6.283185307179586

/* The sweep view: ten divisions of 27 pixels across, four of 20 down each plot. */
#define LEFT 40
#define WIDTH 271
#define DIV_X 27
#define PLOT_H 81
#define DIV_Y 20
#define TITLE_ABOVE 10
static const uint16_t plot_top[2] = {22, 116};
#define XLABEL_Y 200
#define READOUT_Y 212
#define STATUS_Y 228

/* ---- the formats, as the F V2's ---- */

const char *const plot_h_format_names[PH_FORMATS] = {
    "s11db", "swr", "s11phase", "r", "x", "s21db", "s21phase",
    "delay", "z", "zphase", "q", "l", "c", "g", "b", "mismatch", "power",
};
const char *const plot_h_format_labels[PH_FORMATS] = {
    "|S11| dB", "SWR", "S11 phase", "R", "X", "|S21| dB", "S21 phase",
    "Group delay", "|Z|", "Z phase", "Q", "L series", "C series", "G", "B", "Mismatch", "Power in",
};
static const char *const titles[PH_FORMATS] = {
    "|S11| in dB", "SWR", "S11 phase in degrees", "R in ohm", "X in ohm", "|S21| in dB", "S21 phase in degrees",
    "S21 group delay in ns", "|Z| in ohm", "Z phase in degrees", "Q (|X| / R)", "Series L in nH", "Series C in pF",
    "G in mS", "B in mS", "Mismatch loss in dB", "Power delivered in %",
};
static const uint16_t colors[PH_FORMATS] = {
    RGB(255, 214, 10), RGB(64, 200, 255), RGB(230, 120, 230), RGB(110, 220, 110),
    RGB(255, 150, 60), RGB(170, 150, 255), RGB(90, 210, 190),
    RGB(120, 200, 255), RGB(200, 230, 120), RGB(240, 160, 200), RGB(255, 190, 90),
    RGB(255, 120, 120), RGB(120, 170, 255), RGB(190, 140, 255), RGB(160, 120, 230),
    RGB(230, 200, 140), RGB(140, 230, 170),
};
const char *const plot_h_group_names[PH_GROUPS] = {"Reflection", "Impedance", "Admittance", "S21, port 2"};
const uint8_t plot_h_groups[PH_GROUPS][8] = {
    {PH_S11DB, PH_SWR, PH_S11PHASE, PH_MISMATCH, PH_POWER, PH_FORMATS},
    {PH_R, PH_X, PH_Z, PH_ZPHASE, PH_Q, PH_L, PH_C, PH_FORMATS},
    {PH_G, PH_B, PH_FORMATS},
    {PH_S21DB, PH_S21PHASE, PH_DELAY, PH_FORMATS},
};

static uint8_t formats[2] = {PH_S11DB, PH_SWR};
static double scale_top[2], scale_bottom[2];
static int16_t rows[2][H_MAX_POINTS];  /* each point's row in each plot, in eighths; or its place on the chart */
#define SUB 8

enum plot_h_format plot_h_format(int slot) { return (enum plot_h_format)formats[slot ? 1 : 0]; }

void plot_h_set_format(int slot, enum plot_h_format f)
{
    if (f < PH_FORMATS) formats[slot ? 1 : 0] = (uint8_t)f;
    screen_h_redraw();
}

/* The sweep being drawn. */
static struct h_shown s;

static double freq_of(int i) { return s.n < 2 ? s.start : s.start + (double)(s.stop - s.start) * i / (s.n - 1); }
static double gre(int i) { return (double)s.p[i].g[0] / H_GAMMA_ONE; }
static double gim(int i) { return (double)s.p[i].g[1] / H_GAMMA_ONE; }
static double gmag(int i) { return hypot(gre(i), gim(i)); }
static double clamp(double v, double limit) { return v > limit ? limit : v < -limit ? -limit : v; }

/* The impedance behind a reflection, on 50 ohm, R and X held within +-10 kohm. */
static void impedance(double gr, double gi, double *r, double *x)
{
    double d = (1 - gr) * (1 - gr) + gi * gi;
    *r = d > 1e-12 ? clamp(50 * (1 - gr * gr - gi * gi) / d, 1e4) : 1e4;
    *x = d > 1e-12 ? clamp(100 * gi / d, 1e4) : 0;
}

/* S21's group delay at point i in ns, over two points each side, as the F V2's. */
static double group_delay_ns(int i)
{
    int a = i >= 2 ? i - 2 : 0, b = i + 2 < s.n ? i + 2 : s.n - 1;
    double step = s.n > 1 ? (double)(s.stop - s.start) / (s.n - 1) : 0;
    if (b <= a || step <= 0) return 0;
    double turn = 0;
    for (int k = a; k < b; k++) {
        double d = (s.p[k + 1].s21_deg - s.p[k].s21_deg) / 100.0;
        while (d > 180) d -= 360;
        while (d < -180) d += 360;
        turn += d;
    }
    return clamp(-turn / 360 / (step * (b - a)) * 1e9, 1e6);
}

static double value_of(int f, int i)
{
    double g, r, x;
    switch (f) {
    case PH_S11DB:
        g = gmag(i);
        return g > 1e-5 ? 20 * log10(g) : -100;
    case PH_SWR:
        g = gmag(i);
        return g < 0.999 ? (1 + g) / (1 - g) : 1e3;
    case PH_S11PHASE: return atan2(gim(i), gre(i)) * (360 / TWO_PI);
    case PH_S21DB: return s.p[i].s21_db / 100.0;
    case PH_S21PHASE: return s.p[i].s21_deg / 100.0;
    case PH_DELAY: return group_delay_ns(i);
    case PH_MISMATCH:
        g = gmag(i);
        return g * g < 1 - 1e-4 ? -10 * log10(1 - g * g) : 40;
    case PH_POWER:
        g = gmag(i);
        return g < 1 ? (1 - g * g) * 100 : 0;
    case PH_G:
    case PH_B: {
        /* Y = (1 - G) / (50 (1 + G)), in mS. */
        double dr = 1 + gre(i), di = gim(i), d = dr * dr + di * di, nr = 1 - gre(i), ni = -gim(i);
        if (d < 1e-12) return f == PH_G ? 1000 : 0;
        return clamp((f == PH_G ? nr * dr + ni * di : ni * dr - nr * di) / d / 50 * 1000, 1000);
    }
    default:
        break;
    }
    impedance(gre(i), gim(i), &r, &x);
    double w = TWO_PI * freq_of(i);
    switch (f) {
    case PH_R: return r;
    case PH_X: return x;
    case PH_Z: return clamp(hypot(r, x), 1e4);
    case PH_ZPHASE: return atan2(x, r) * (360 / TWO_PI);
    case PH_Q: return r > 1e-3 ? clamp(fabs(x) / r, 1000) : 1000;
    case PH_L: return x > 0 && w > 0 ? clamp(x / w * 1e9, 1e5) : 0;
    default: return x < 0 && w > 0 ? clamp(-1 / (w * x) * 1e12, 1e5) : 0;
    }
}

/* The F V2's fixed scales: |S11| 0 to -40 dB, SWR 5 to 1, phase +-180, the impedance's phase
 * +-90, the power delivered 100 to 0 %; the others scale themselves. */
static bool fixed_scale(int f, double *top, double *bottom)
{
    switch (f) {
    case PH_S11DB: *top = 0, *bottom = -40; return true;
    case PH_SWR: *top = 5, *bottom = 1; return true;
    case PH_S11PHASE:
    case PH_S21PHASE: *top = 180, *bottom = -180; return true;
    case PH_ZPHASE: *top = 90, *bottom = -90; return true;
    case PH_POWER: *top = 100, *bottom = 0; return true;
    default: return false;
    }
}

/* Four label steps of 1, 2 or 5 times a power of ten that hold lo to hi, as the F V2's. */
static void nice_scale(double lo, double hi, double *top, double *bottom)
{
    if (!(hi >= lo)) lo = -1, hi = 1;
    if (hi - lo < 1e-6) lo -= 1, hi += 1;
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

/* ---- the markers ---- */

static struct {
    bool on;
    uint8_t mode;
    uint32_t hz;
} markers[PH_MARKERS] = {{true, PH_MARK_SWR, 0}};
static int active;

static int index_of_hz(uint32_t hz)
{
    if (s.n < 2 || s.stop <= s.start) return s.n == 1 ? 0 : -1;
    double t = ((double)hz - s.start) * (s.n - 1) / (s.stop - s.start);
    if (t < -0.5 || t > s.n - 0.5) return -1;
    long i = lround(t);
    return (int)(i < 0 ? 0 : i >= s.n ? s.n - 1 : i);
}

/* Where marker n is on the sweep shown (-1: nowhere); one that follows something takes its
 * frequency. */
static int resolve(int n)
{
    if (!markers[n].on || s.n < 1) return -1;
    if (markers[n].mode == PH_MARK_FIXED) return index_of_hz(markers[n].hz);
    int at = 0;
    for (int i = 1; i < s.n; i++) {
        bool better;
        if (markers[n].mode == PH_MARK_SWR) better = gmag(i) < gmag(at);
        else if (markers[n].mode == PH_MARK_PEAK) better = s.p[i].s21_db > s.p[at].s21_db;
        else better = s.p[i].s21_db < s.p[at].s21_db;
        if (better) at = i;
    }
    markers[n].hz = (uint32_t)lround(freq_of(at));
    return at;
}

static void fetch(void) { commands_h_shown(&s); }

void plot_h_marker(int n, bool *on, enum plot_h_mark *mode, uint32_t *hz, int *index)
{
    fetch();
    *index = resolve(n);
    *on = markers[n].on;
    *mode = (enum plot_h_mark)markers[n].mode;
    *hz = markers[n].hz;
}

int plot_h_marker_active(void) { return active; }

void plot_h_marker_set(int n, bool on, enum plot_h_mark mode, uint32_t hz)
{
    markers[n].on = on;
    markers[n].mode = (uint8_t)mode;
    markers[n].hz = hz;
    if (on) active = n;
    else if (n == active)
        for (int k = 0; k < PH_MARKERS; k++)
            if (markers[k].on) {
                active = k;
                break;
            }
    screen_h_redraw();
}

void plot_h_marker_select(int n)
{
    if (!markers[n].on) {
        fetch();
        markers[n].on = true;
        markers[n].mode = PH_MARK_FIXED;
        markers[n].hz = s.n ? (uint32_t)lround(freq_of(s.n / 2)) : 0;
    }
    active = n;
    screen_h_redraw();
}

void plot_h_marker_step(int by)
{
    fetch();
    if (s.n < 2) return;
    if (!markers[active].on) {
        plot_h_marker_select(active);
        return;
    }
    int i = resolve(active);
    if (i < 0) i = by > 0 ? -1 : s.n;
    i += by;
    if (i < 0) i = 0;
    if (i > s.n - 1) i = s.n - 1;
    markers[active].mode = PH_MARK_FIXED;
    markers[active].hz = (uint32_t)lround(freq_of(i));
    screen_h_redraw();
}

static void place(int i)
{
    markers[active].on = true;
    markers[active].mode = PH_MARK_FIXED;
    markers[active].hz = (uint32_t)lround(freq_of(i));
    screen_h_redraw();
}

#define SX 110
#define SY 120
#define SR 100

bool plot_h_place_marker(int view, int x, int y)
{
    fetch();
    if (s.n < 2) return false;
    if (view == 0) {
        bool on_plot = false;
        for (int slot = 0; slot < 2; slot++) on_plot |= y >= plot_top[slot] && y < plot_top[slot] + PLOT_H;
        if (!on_plot || x < LEFT || x >= LEFT + WIDTH) return false;
        place((int)lround((double)(x - LEFT) * (s.n - 1) / (WIDTH - 1)));
        return true;
    }
    int dx = x - SX, dy = y - SY;
    if (dx * dx + dy * dy > SR * SR) return false;
    /* The point drawn nearest the tap. */
    int best = 0;
    double best_d = 1e30;
    for (int i = 0; i < s.n; i++) {
        double gr = gre(i), gi = gim(i), m = hypot(gr, gi);
        if (m > 1) gr /= m, gi /= m;
        double ex = SX + gr * SR - x, ey = SY - gi * SR - y, d = ex * ex + ey * ey;
        if (d < best_d) best_d = d, best = i;
    }
    place(best);
    return true;
}

bool plot_h_marker_value(int n, double *f, double g[2])
{
    fetch();
    int i = resolve(n);
    if (i < 0) return false;
    *f = freq_of(i);
    g[0] = gre(i);
    g[1] = gim(i);
    return true;
}

/* ---- text ---- */

#define LINE 48

static size_t put(char *b, size_t at, const char *t)
{
    while (*t && at + 1 < LINE) b[at++] = *t++;
    b[at] = 0;
    return at;
}

static size_t put_fixed(char *b, size_t at, double v, int decimals)
{
    char t[24];
    t[fmt_fixed(t, v, decimals)] = 0;
    return put(b, at, t);
}

static int text(int x, int y, const char *t, uint16_t color)
{
    if (x < 0) x = 0;
    return screen_h_text((uint16_t)x, (uint16_t)y, t, color, BG, 1);
}

/* Labels inside a plot or the chart (the markers' numbers, the SWR circles' values), drawn into
 * each column as it is built rather than over it afterwards, so they don't blink when the column
 * is drawn again. */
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

/* The labels' pixels in column c of a column of `height` rows from screen row `top`. */
static void label_column(uint16_t *px, int top, int height, int c)
{
    for (int k = 0; k < nlabels; k++) {
        const struct label *l = &labels_in[k];
        int dx = c - l->x, len = (int)strlen(l->t);
        if (dx < 0 || dx >= 8 * len) continue;
        unsigned char ch = (unsigned char)l->t[dx / 8];
        if (ch < FONT8X8_FIRST || ch >= FONT8X8_FIRST + FONT8X8_COUNT) continue;
        const uint8_t *g = font8x8[ch - FONT8X8_FIRST];
        for (int row = 0; row < 8; row++) {
            int y = l->y + row - top;
            if (y >= 0 && y < height && (g[row] >> (dx % 8)) & 1) px[y] = l->color;  /* the tint shows round it */
        }
    }
}

/* Text over what was there, then the rest of its line (to `to`) cleared: as the F V2 draws its
 * lines, so a line drawn again doesn't go black first and flash. */
static void line_text(int x, int y, const char *t, uint16_t color, int to)
{
    int end = text(x, y, t, color);
    if (end < to) h_screen_fill((uint16_t)end, (uint16_t)y, (uint16_t)(to - end), 8, BG);
}

/* The header, as the F V2's: the range and points, and on the right whether corrected. */
static void header(void)
{
    char b[LINE];
    const char *state = !s.corrected ? "RAW" : s.outside ? "OUTSIDE CAL" : "CORRECTED";
    int room = H_SCREEN_W / 8 - (int)strlen(state) - 1;
    for (int decimals = 3; decimals >= 0; decimals -= 3) {
        size_t k = put_fixed(b, 0, s.start / 1e6, decimals);
        k = put(b, k, " - ");
        k = put_fixed(b, k, s.stop / 1e6, decimals);
        k = put(b, k, " MHz, ");
        k = put_fixed(b, k, s.n, 0);
        k = put(b, k, decimals ? " points" : " pt");
        if ((int)k <= room) break;
    }
    int state_x = H_SCREEN_W - 8 * (int)strlen(state);
    line_text(0, 1, b, TEXT, state_x);
    text(state_x, 1, state, s.corrected && !s.outside ? CORRECTED_COLOR : RAW_COLOR);
}

/* The status line, as the F V2's: USB, the calibration (and its slot), the averaging, the battery. */
static void status_line(void)
{
    char b[LINE];
    size_t k = put(b, 0, h_host_connected() ? "USB" : "no USB");
    int cal = commands_h_cal_state(), slot = commands_h_cal_slot();
    k = put(b, k, cal < 0 ? "  no cal" : cal ? "  cal on" : "  cal off");
    if (cal >= 0 && slot >= 0) {
        k = put(b, k, " (slot ");
        k = put_fixed(b, k, slot, 0);
        k = put(b, k, ")");
    }
    k = put(b, k, "  avg ");
    k = put_fixed(b, k, h_avg_blocks(0), 0);
    k = put(b, k, "  ");
    k = put_fixed(b, k, h_battery_mv() / 1000.0, 2);
    put(b, k, " V");
    line_text(0, STATUS_Y + 2, b, DIM, H_SCREEN_W);
}

/* The active marker's readout, as the F V2's: "M1 868.000 MHz SWR 1.36 40.3-j9.7 ohm", with
 * |S21| instead of "ohm" when a plot shows S21. */
static void readout(int y, int at)
{
    char b[LINE];
    size_t k;
    if (at < 0) {
        k = put(b, 0, "Marker ");
        b[k++] = (char)('1' + active);
        put(b, k, markers[active].on ? " is outside the sweep" : " is off");
    } else {
        double g = gmag(at), r, x;
        impedance(gre(at), gim(at), &r, &x);
        b[0] = 'M';
        b[1] = (char)('1' + active);
        b[2] = ' ';
        b[3] = 0;
        k = put_fixed(b, 3, freq_of(at) / 1e6, 3);
        double swr = g < 0.999 ? (1 + g) / (1 - g) : 999;
        k = put(b, k, " MHz SWR ");
        k = put_fixed(b, k, swr, swr < 100 ? 2 : 0);
        k = put(b, k, " ");
        /* 40 characters on this screen (the F V2's has 50): large values without decimals. */
        k = put_fixed(b, k, r, fabs(r) < 1000 ? 1 : 0);
        k = put(b, k, x < -0.05 ? "-j" : "+j");
        k = put_fixed(b, k, fabs(x), fabs(x) < 1000 ? 1 : 0);
        bool s21 = formats[0] == PH_S21DB || formats[0] == PH_S21PHASE || formats[0] == PH_DELAY || formats[1] == PH_S21DB ||
                   formats[1] == PH_S21PHASE || formats[1] == PH_DELAY;
        if (s21) {
            k = put(b, k, " S21 ");
            k = put_fixed(b, k, s.p[at].s21_db / 100.0, 1);
            put(b, k, "dB");
        } else {
            if (k + 4 <= H_SCREEN_W / 8) put(b, k, " ohm");
        }
    }
    line_text(0, y + 1, b, TEXT, H_SCREEN_W);
}

/* ---- the sweep view ---- */

static int16_t row_of(int slot, double v)
{
    double t = (scale_top[slot] - v) / (scale_top[slot] - scale_bottom[slot]);
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    return (int16_t)lround(t * (PLOT_H - 1) * SUB);
}

/* The rows a trace covers in column c: from where it is at the column's left edge to the right
 * one, and every point in between, so a narrow dip isn't lost. */
static void span(const int16_t *r, int c, int *lo, int *hi)
{
    double left = (c - 0.5) * (s.n - 1) / (WIDTH - 1), right = (c + 0.5) * (s.n - 1) / (WIDTH - 1);
    if (left < 0) left = 0;
    if (right > s.n - 1) right = s.n - 1;
    int i0 = (int)left, i1 = (int)right;
    double a = r[i0] + (i0 + 1 < s.n ? (r[i0 + 1] - r[i0]) * (left - i0) : 0);
    double b = r[i1] + (i1 + 1 < s.n ? (r[i1 + 1] - r[i1]) * (right - i1) : 0);
    double mn = a < b ? a : b, mx = a < b ? b : a;
    for (int i = i0 + 1; i <= i1; i++) {
        if (r[i] < mn) mn = r[i];
        if (r[i] > mx) mx = r[i];
    }
    *lo = (int)lround(mn / SUB);
    *hi = (int)lround(mx / SUB);
    if (*hi == *lo) *hi = *lo + 1;  /* two pixels where it runs flat */
}

static int mark_at[PH_MARKERS], mark_col[PH_MARKERS];

static void column(int slot, int c)
{
    uint16_t px[PLOT_H];
    bool vertical = c % DIV_X == 0;
    for (int r = 0; r < PLOT_H; r++) px[r] = vertical || r % DIV_Y == 0 || r == PLOT_H - 1 ? GRID : BG;
    for (int n = PH_MARKERS - 1; n >= 0; n--)  /* the active one drawn last, over the others */
        if (n != active && mark_col[n] == c)
            for (int r = 1; r < PLOT_H; r += 3) px[r] = MARK_OTHER;
    if (mark_col[active] == c)
        for (int r = 1; r < PLOT_H; r += 3) px[r] = MARK_ACTIVE;
    int lo, hi;
    span(rows[slot], c, &lo, &hi);
    if (hi > PLOT_H - 1) hi = PLOT_H - 1;
    for (int r = lo; r <= hi; r++) px[r] = colors[formats[slot]];
    if (slot == 0) label_column(px, plot_top[0], PLOT_H, LEFT + c);
    h_screen_blit((uint16_t)(LEFT + c), plot_top[slot], 1, PLOT_H, px);
}

/* Each plot's title in its trace's colour, and the five labels of its scale. */
static void labels(int slot)
{
    int top = plot_top[slot];
    /* The F V2's hint beside the upper title, as short as the title leaves room for. */
    int32_t c[6];
    const char *hint = slot ? "" : touch_h_calibrated(c) ? "tap: menu" : "hold: menu";
    int hint_x = LEFT + WIDTH - 8 * (int)strlen(hint);
    if (LEFT > 0) h_screen_fill(0, (uint16_t)(top - TITLE_ABOVE), LEFT, 8, BG);
    line_text(LEFT, top - TITLE_ABOVE, titles[formats[slot]], colors[formats[slot]], hint_x);
    line_text(hint_x, top - TITLE_ABOVE, hint, DIM, H_SCREEN_W);
    double step = (scale_top[slot] - scale_bottom[slot]) / 4;
    bool whole = fabs(step - round(step)) < 1e-9 && fabs(scale_top[slot] - round(scale_top[slot])) < 1e-9;
    for (int k = 0; k < 5; k++) {
        char b[16];
        b[fmt_fixed(b, scale_top[slot] - k * step, whole ? 0 : 1)] = 0;
        int y = top + k * DIV_Y - 4;
        if (y < top) y = top;
        if (y > top + PLOT_H - 8) y = top + PLOT_H - 8;
        int x = LEFT - 3 - 8 * (int)strlen(b);
        if (x > 0) h_screen_fill(0, (uint16_t)y, (uint16_t)x, 8, BG);  /* what a longer label left */
        text(x, y, b, DIM);
    }
}

void plot_h_draw(void)
{
    fetch();
    if (s.n < 2) return;
    /* The scales: fixed, or 1-2-5 steps round what the sweep spans. */
    for (int slot = 0; slot < 2; slot++) {
        if (!fixed_scale(formats[slot], &scale_top[slot], &scale_bottom[slot])) {
            double lo = 1e300, hi = -1e300;
            for (int i = 0; i < s.n; i++) {
                double v = value_of(formats[slot], i);
                if (v < lo) lo = v;
                if (v > hi) hi = v;
            }
            nice_scale(lo, hi, &scale_top[slot], &scale_bottom[slot]);
        }
        for (int i = 0; i < s.n; i++) rows[slot][i] = row_of(slot, value_of(formats[slot], i));
        h_feed();
    }
    for (int n = 0; n < PH_MARKERS; n++) {
        mark_at[n] = resolve(n);
        mark_col[n] = mark_at[n] < 0 ? -1 : (int)lround((double)mark_at[n] * (WIDTH - 1) / (s.n - 1));
    }

    header();
    for (int slot = 0; slot < 2; slot++) labels(slot);
    h_screen_fill(LEFT + WIDTH, 12, H_SCREEN_W - LEFT - WIDTH, XLABEL_Y - 12, BG);
    h_screen_fill(LEFT, (uint16_t)(plot_top[0] + PLOT_H), WIDTH, (uint16_t)(plot_top[1] - TITLE_ABOVE - plot_top[0] - PLOT_H), BG);
    h_screen_fill(0, (uint16_t)(plot_top[1] + PLOT_H), H_SCREEN_W, (uint16_t)(XLABEL_Y - plot_top[1] - PLOT_H), BG);
    /* The markers' numbers at the top of their lines, drawn with the columns. */
    nlabels = 0;
    for (int n = 0; n < PH_MARKERS; n++) {
        if (mark_col[n] < 0 || mark_col[n] + 11 >= WIDTH) continue;
        char t[2] = {(char)('1' + n), 0};
        add_label(LEFT + mark_col[n] + 2, plot_top[0] + 2, t, n == active ? MARK_ACTIVE : MARK_OTHER);
    }
    for (int c = 0; c < WIDTH; c++) {
        column(0, c);
        column(1, c);
        if (c % 32 == 0) h_feed();
    }

    /* The frequency axis: start, centre and stop. */
    char b[LINE];
    double axis[3] = {s.start, (s.start + (double)s.stop) / 2, s.stop};
    int at = 0;
    for (int i = 0; i < 3; i++) {
        size_t w = put_fixed(b, 0, axis[i] / 1e6, 3);
        int x = LEFT + i * (WIDTH - 1) / 2;
        x = i == 0 ? x : i == 1 ? x - 4 * (int)w : x - 8 * (int)w + 1;
        if (x > at) h_screen_fill((uint16_t)at, XLABEL_Y + 1, (uint16_t)(x - at), 8, BG);  /* only the gaps */
        at = text(x, XLABEL_Y + 1, b, DIM);
    }
    if (at < H_SCREEN_W) h_screen_fill((uint16_t)at, XLABEL_Y + 1, (uint16_t)(H_SCREEN_W - at), 8, BG);
    readout(READOUT_Y, mark_at[active]);
    h_screen_fill(0, READOUT_Y + 10, H_SCREEN_W, STATUS_Y - READOUT_Y - 10, BG);
    status_line();
}

/* ---- the Smith view ---- */

/* The chart: its centre and radius (SX, SY, SR above); the panel to its right. */
#define PANEL_X 220
#define EDGE RGB(130, 130, 130)
/* The F V2's layer colours. */
#define SWR_COLOR RGB(40, 120, 140)
#define RL_COLOR RGB(120, 120, 120)
#define ADMITTANCE_COLOR RGB(120, 80, 170)
#define Q_COLOR RGB(190, 130, 50)
/* The halves' tints brighter than the F V2's (32, 20, 12 and 10, 20, 34): on the H's small TN
 * panel those read as black. */
#define INDUCTIVE_BG RGB(80, 46, 16)
#define CAPACITIVE_BG RGB(16, 46, 88)

const char *const plot_h_layer_names[PH_LAYERS] = {"halves", "r", "x", "g", "b", "swr", "rl", "q"};
static uint8_t layers = PH_LAYERS_DEFAULT;
uint8_t plot_h_layers(void) { return layers; }
void plot_h_set_layers(uint8_t l)
{
    layers = l;
    screen_h_redraw();
}
static bool layer(int l) { return (layers >> l) & 1; }

/* A circle of the chart in pixels; `clip`: only its part inside the chart; `dash`: 0 solid,
 * 1 dashed, 2 dotted. */
struct ring {
    int16_t x, y, r;  /* quarter pixels: 480 bytes for the 48, on the stack while the chart is drawn */
    uint16_t color;
    uint8_t clip, dash;
};
#define QP(v) ((int16_t)lroundf((v) * 4))
#define RINGS 48
static const float swr_circles[] = {1.5f, 2, 3};
static const float rl_circles[] = {6, 10, 15, 20};
static const float q_arcs[] = {0.5f, 1, 2, 5};

/* The rings the layers on draw, as the F V2's, the outer circle first; drawn last to first, so
 * SWR and return loss stay whole over Q, Q over the admittance grid, that over the impedance one. */
static int rings(struct ring *out)
{
    static const float values[] = {0.2f, 0.5f, 1, 2, 5};
    const float R = SR, cx = SX, cy = SY;
    int n = 0;
    out[n++] = (struct ring){QP(cx), QP(cy), QP(R), EDGE, 0, 0};
    if (layer(PH_LAYER_SWR))
        for (int i = 0; i < 3; i++) out[n++] = (struct ring){QP(cx), QP(cy), QP(R * (swr_circles[i] - 1) / (swr_circles[i] + 1)), SWR_COLOR, 0, 0};
    if (layer(PH_LAYER_RL))
        for (int i = 0; i < 4; i++) out[n++] = (struct ring){QP(cx), QP(cy), QP(R * powf(10, -rl_circles[i] / 20)), RL_COLOR, 0, 2};
    if (layer(PH_LAYER_Q))
        for (int i = 0; i < 4; i++) {
            /* Q: centre (0, +-1 / Q), radius sqrt(1 + 1 / Q^2), inside the chart only. */
            float q = q_arcs[i], r = sqrtf(1 + 1 / (q * q));
            out[n++] = (struct ring){QP(cx), QP(cy - R / q), QP(R * r), Q_COLOR, 1, 1};
            out[n++] = (struct ring){QP(cx), QP(cy + R / q), QP(R * r), Q_COLOR, 1, 1};
        }
    for (int i = 0; i < 5; i++) {
        float v = values[i];
        /* Conductance v and susceptance +-v: the impedance grid mirrored, dashed. */
        if (layer(PH_LAYER_G)) out[n++] = (struct ring){QP(cx - R * v / (1 + v)), QP(cy), QP(R / (1 + v)), ADMITTANCE_COLOR, 0, 1};
        if (layer(PH_LAYER_B)) {
            out[n++] = (struct ring){QP(cx - R), QP(cy - R / v), QP(R / v), ADMITTANCE_COLOR, 1, 1};
            out[n++] = (struct ring){QP(cx - R), QP(cy + R / v), QP(R / v), ADMITTANCE_COLOR, 1, 1};
        }
    }
    for (int i = 0; i < 5; i++) {
        float v = values[i];
        /* Resistance v: centre (v / (1 + v), 0), radius 1 / (1 + v); reactance +-v: centre
         * (1, +-1 / v), radius 1 / v, inside the chart only. */
        if (layer(PH_LAYER_R)) out[n++] = (struct ring){QP(cx + R * v / (1 + v)), QP(cy), QP(R / (1 + v)), GRID, 0, 0};
        if (layer(PH_LAYER_X)) {
            out[n++] = (struct ring){QP(cx + R), QP(cy - R / v), QP(R / v), GRID, 1, 0};
            out[n++] = (struct ring){QP(cx + R), QP(cy + R / v), QP(R / v), GRID, 1, 0};
        }
    }
    return n;
}

/* Whether pixel (c, y) of a dashed (1) or dotted (2) ring is left out: counted along it, by x
 * where it runs more across than up and down, by y elsewhere, as the F V2's. */
static bool dashed_off(const struct ring *g, int c, int y)
{
    float dx = c - g->x / 4.0f, dy = y - g->y / 4.0f;
    int along = fabsf(dy) > fabsf(dx) ? c : y;
    if (g->dash == 1) return (along / 3) % 2 == 1;
    return along % 3 != 0;
}

/* A ring where it crosses column c: each half from its height at the column's left edge to the
 * right one, through its top or bottom when that is inside. In float: the Cortex-M0 has no
 * floating point, and doubles would be slower still. */
static void ring_column(uint16_t *px, int c, const struct ring *g)
{
    float gx = g->x / 4.0f, gy = g->y / 4.0f, gr = g->r / 4.0f;
    float xl = c - 0.5f, xr = c + 0.5f;
    if (xr < gx - gr || xl > gx + gr) return;
    float lo = gr, hi = 0;
    float edges[2] = {xl, xr};
    for (int e = 0; e < 2; e++) {
        float d = edges[e] - gx;
        if (d < -gr || d > gr) {
            lo = 0;  /* the column holds the ring's side */
            continue;
        }
        float h = sqrtf(gr * gr - d * d);
        if (h < lo) lo = h;
        if (h > hi) hi = h;
    }
    if (gx >= xl && gx <= xr) hi = gr;
    for (int half = -1; half <= 1; half += 2) {
        int y0 = (int)lroundf(gy + half * lo), y1 = (int)lroundf(gy + half * hi);
        if (y0 > y1) {
            int t = y0;
            y0 = y1;
            y1 = t;
        }
        if (y0 < SY - SR) y0 = SY - SR;
        if (y1 > SY + SR) y1 = SY + SR;
        for (int y = y0; y <= y1; y++) {
            int dx = c - SX, dy = y - SY;
            if (g->clip && dx * dx + dy * dy > SR * SR) continue;
            if (g->dash && dashed_off(g, c, y)) continue;
            px[y - (SY - SR)] = g->color;
        }
    }
}

static void smith_column(int c, const struct ring *ring, int n)
{
    uint16_t px[2 * SR + 1];
    int dx = c - SX;
    for (int i = 0; i <= 2 * SR; i++) {
        int dy = i - SR;
        px[i] = !layer(PH_LAYER_HALVES) || dx * dx + dy * dy > SR * SR ? BG : dy < 0 ? INDUCTIVE_BG : CAPACITIVE_BG;
    }
    if (dx >= -SR && dx <= SR) px[SR] = GRID;  /* the real axis */
    for (int k = n - 1; k >= 0; k--) ring_column(px, c, &ring[k]);  /* the outer circle last */
    /* The trace: each stretch between two points where it crosses this column. */
    for (int i = 0; i + 1 < s.n; i++) {
        /* Integers first: most stretches are nowhere near this column. */
        int32_t ia = rows[0][i] < rows[0][i + 1] ? rows[0][i] : rows[0][i + 1];
        int32_t ib = rows[0][i] < rows[0][i + 1] ? rows[0][i + 1] : rows[0][i];
        if (ib < c * 16 - 8 || ia > c * 16 + 8) continue;
        float x0 = rows[0][i] / 16.0f, y0 = rows[1][i] / 16.0f, x1 = rows[0][i + 1] / 16.0f, y1 = rows[1][i + 1] / 16.0f;
        float a = x0 < x1 ? x0 : x1, b = x0 < x1 ? x1 : x0;
        float from = a > c - 0.5f ? a : c - 0.5f, to = b < c + 0.5f ? b : c + 0.5f;
        float ya = x1 == x0 ? y0 : y0 + (y1 - y0) * (from - x0) / (x1 - x0);
        float yb = x1 == x0 ? y1 : y0 + (y1 - y0) * (to - x0) / (x1 - x0);
        int lo = (int)lroundf(ya < yb ? ya : yb), hi = (int)lroundf(ya < yb ? yb : ya) + 1;
        for (int y = lo; y <= hi; y++) {
            int k = y - (SY - SR);
            if (k >= 0 && k <= 2 * SR) px[k] = colors[PH_S11DB];
        }
    }
    /* The markers: a square round each point, the active one last. */
    for (int k = 0; k <= PH_MARKERS; k++) {
        int m = k < PH_MARKERS ? k : active;
        if ((k < PH_MARKERS && m == active) || mark_at[m] < 0) continue;
        int mx = (int)lround(rows[0][mark_at[m]] / 16.0), my = (int)lround(rows[1][mark_at[m]] / 16.0), d = c - mx;
        if (d < -4 || d > 4) continue;
        for (int y = my - 4; y <= my + 4; y++) {
            int i = y - (SY - SR);
            if (i < 0 || i > 2 * SR) continue;
            if (d == -4 || d == 4 || y == my - 4 || y == my + 4) px[i] = m == active ? MARK_ACTIVE : MARK_OTHER;
        }
    }
    label_column(px, SY - SR, 2 * SR + 1, c);
    h_screen_blit((uint16_t)c, SY - SR, 1, 2 * SR + 1, px);
}

static void panel_line(int line, const char *t, uint16_t color)
{
    line_text(PANEL_X, 14 + 14 * line, t, color, H_SCREEN_W);
}

void plot_h_draw_smith(void)
{
    fetch();
    if (s.n < 2) return;
    /* Each point's place, in sixteenths of a pixel (in rows[0] and rows[1]), on the edge if outside. */
    for (int i = 0; i < s.n; i++) {
        double gr = gre(i), gi = gim(i), m = hypot(gr, gi);
        if (m > 1) {
            gr /= m;
            gi /= m;
        }
        rows[0][i] = (int16_t)lround((SX + gr * SR) * 16);
        rows[1][i] = (int16_t)lround((SY - gi * SR) * 16);
    }
    for (int n = 0; n < PH_MARKERS; n++) mark_at[n] = resolve(n);
    header();
    /* Only where no text is (the panel's lines clear their own ends): nothing goes black and back. */
    h_screen_fill(SX + SR + 1, 11, PANEL_X - (SX + SR + 1), STATUS_Y - 11, BG);
    h_screen_fill(0, 11, PANEL_X, SY - SR - 11, BG);
    h_screen_fill(0, SY + SR + 1, SX + SR + 1, STATUS_Y - (SY + SR + 1), BG);
    if (SX - SR > 0) h_screen_fill(0, SY - SR, SX - SR, 2 * SR + 1, BG);
    /* Each SWR circle's value on the left of it, just below the line (1.5 just above, where the
     * small chart has no room beside 2), and the markers' numbers by their squares: drawn with the
     * chart's columns. */
    nlabels = 0;
    static const char *const swr_labels[] = {"1.5", "2", "3"};
    for (int i = 0; i < 3 && layer(PH_LAYER_SWR); i++) {
        int r = (int)lroundf(SR * (swr_circles[i] - 1) / (swr_circles[i] + 1));
        add_label(SX - r - 8 * (int)strlen(swr_labels[i]) - 1, i == 0 ? SY - 9 : SY + 2, swr_labels[i], SWR_COLOR);
    }
    for (int m = 0; m < PH_MARKERS; m++) {
        if (mark_at[m] < 0) continue;
        char t[2] = {(char)('1' + m), 0};
        int x = (int)lround(rows[0][mark_at[m]] / 16.0) + 6, y = (int)lround(rows[1][mark_at[m]] / 16.0) - 12;
        if (y < SY - SR) y = SY - SR;
        if (x > SX + SR - 8) x = (int)lround(rows[0][mark_at[m]] / 16.0) - 14;  /* on the left, inside */
        add_label(x, y, t, m == active ? MARK_ACTIVE : MARK_OTHER);
    }
    struct ring ring[RINGS];  /* on the stack while the chart is drawn only: RAM is short */
    int n = rings(ring);
    for (int c = SX - SR; c <= SX + SR; c++) {
        smith_column(c, ring, n);
        if (c % 32 == 0) h_feed();
    }

    /* The active marker, read out beside the chart, as the F V2's panel. */
    char b[LINE];
    int at = mark_at[active];
    panel_line(0, "Smith 50 ohm", colors[PH_S11DB]);
    b[0] = 'M';
    b[1] = (char)('1' + active);
    b[2] = 0;
    put(b, 2, markers[active].mode == PH_MARK_SWR ? " SWR min" : markers[active].mode == PH_MARK_PEAK ? " S21 max"
              : markers[active].mode == PH_MARK_DIP ? " S21 min" : "");
    panel_line(1, b, DIM);
    if (at < 0) {
        panel_line(2, markers[active].on ? "outside" : "off", TEXT);
        for (int line = 3; line < 8; line++) panel_line(line, "", TEXT);
    } else {
        double f = freq_of(at), r, x, g = gmag(at);
        impedance(gre(at), gim(at), &r, &x);
        put(b, put_fixed(b, 0, f / 1e6, 3), " MHz");
        panel_line(2, b, TEXT);
        double swr = g < 0.999 ? (1 + g) / (1 - g) : 999;
        put_fixed(b, put(b, 0, "SWR "), swr, swr < 100 ? 2 : 0);
        panel_line(3, b, TEXT);
        put(b, put_fixed(b, put(b, 0, "RL  "), g > 1e-5 ? -20 * log10(g) : 100, 1), " dB");
        panel_line(4, b, TEXT);
        put_fixed(b, put(b, 0, "R   "), r, fabs(r) < 1000 ? 1 : 0);
        panel_line(5, b, TEXT);
        put_fixed(b, put(b, 0, x < 0 ? "X  -" : "X  +"), fabs(x), fabs(x) < 1000 ? 1 : 0);
        panel_line(6, b, TEXT);
        double w = TWO_PI * f;
        if (fabs(x) < 0.05 || w <= 0) panel_line(7, "no reactance", TEXT);
        else if (x > 0) {
            put(b, put_fixed(b, put(b, 0, "L   "), x / w * 1e9, 2), " nH");
            panel_line(7, b, TEXT);
        } else {
            put(b, put_fixed(b, put(b, 0, "C   "), 1 / (w * -x) * 1e12, 2), " pF");
            panel_line(7, b, TEXT);
        }
    }
    /* What the layers on are, each in its colour, then the hints. */
    static const struct {
        uint8_t layer;
        const char *text;
        uint16_t color;
    } legend[] = {
        {PH_LAYER_SWR, "SWR 1.5 2 3", SWR_COLOR},
        {PH_LAYER_RL, "RL 6-20 dB", RL_COLOR},
        {PH_LAYER_Q, "Q .5 1 2 5", Q_COLOR},
        {PH_LAYER_G, "G, B grid", ADMITTANCE_COLOR},
        {PH_LAYER_HALVES, "warm: L", RGB(200, 160, 120)},
        {PH_LAYER_HALVES, "cool: C", RGB(120, 160, 200)},
    };
    int line = 9;
    for (unsigned i = 0; i < sizeof legend / sizeof legend[0]; i++) {
        bool on = layer(legend[i].layer) || (legend[i].layer == PH_LAYER_G && layer(PH_LAYER_B));
        if (on && line < 15) panel_line(line++, legend[i].text, legend[i].color);
    }
    while (line < 15) panel_line(line++, "", TEXT);
    status_line();
}
#endif
