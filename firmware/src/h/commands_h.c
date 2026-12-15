/* The NanoVNA-H open firmware's shell commands (docs/h-firmware.md, section 4). The framing and
 * the commands software already sends to an H keep their meaning: `scan` with an output mask as
 * DiSlord's firmware has it (one reply, no read-back), `frequencies` and `data` as hugen79's,
 * `sweep`, `cal`, `vbat`, `info`, `version`, `reset`. */
#include "commands_h.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "../common/out.h"
#include "../common/shell.h"
#include "h_engine.h"
#include "screen_h.h"
#include "version_h.h"
#if IMAGE >= 3
#include "../common/calibration.h"
#endif
#if IMAGE >= 4
#include "slots_h.h"
#endif
#if IMAGE >= 5
#include "plot_h.h"
#include "settings_h.h"
#include "touch_h.h"
#endif

#if IMAGE >= 2
/* The analyser's own sweep: what `sweep` sets and the calibration steps measure over. */
static uint32_t sweep_start = 50000000, sweep_stop = 900000000;
static uint16_t sweep_points = H_MAX_POINTS;
static bool paused;

/* The last scan: its frequencies and readings (corrected when the calibration was applied). */
static uint32_t freqs[H_MAX_POINTS];
static float meas[2][H_MAX_POINTS][2];
static uint16_t meas_points;
static uint32_t scans;

#if IMAGE >= 5
/* The sweep on the screen, and the analyser's own one being measured into it, kept as the F V2's
 * screen keeps them: S11 to 1/8192, S21 in hundredths of a dB and of a degree. */
static struct h_point shown[H_MAX_POINTS], next[H_MAX_POINTS];
static uint16_t shown_n, own_next;
static uint32_t shown_start, shown_stop, shown_serial;
static bool shown_corrected, shown_outside, own_outside, own_corrected;
#endif

/* Scan output mask bits, as DiSlord's firmware has them. 16 and 32 (its electrical delay and S21
 * offset) are taken and ignored: this firmware has neither. */
#define MASK_FREQ 1
#define MASK_S11 2
#define MASK_S21 4
#define MASK_RAW 8
#define MASK_KNOWN 63

static bool parse_u32(const char *s, uint32_t *v)
{
    char *end;
    if (!s || !*s || *s == '-') return false;
    unsigned long x = strtoul(s, &end, 10);
    if (*end) return false;
    *v = (uint32_t)x;
    return true;
}

/* The n points from start to stop, the step rounded down as the stock firmwares do. */
static uint32_t point_hz(uint32_t start, uint32_t stop, uint16_t n, uint16_t i)
{
    if (n < 2) return start;
    return start + (uint32_t)(((uint64_t)(stop - start) * i) / (n - 1));
}

#if IMAGE >= 5
static int16_t clamp16(double v) { return (int16_t)(v > 32000 ? 32000 : v < -32000 ? -32000 : lround(v)); }

#define PI 3.14159265358979

/* The electrical delay the screen takes out, and its averaging over sweeps, as the F V2's
 * (src/common/plot.c): only the screen; `scan` and `data` answer as measured. */
static int32_t edelay_ps;
static uint8_t avg_sweeps = 1, sweeps_seen;

static int16_t centidegrees(double deg100)
{
    long d = lround(deg100) % 36000;  /* in integers: fmod would bring the soft-float library's own */
    if (d > 18000) d -= 36000;
    if (d < -18000) d += 36000;
    return (int16_t)d;
}

/* A point as the screen keeps it: S11 and S21 turned by e^(j 2 pi f t) (for S11 the round trip). */
/* Cosine and sine of a, by a polynomial within +-pi/2 (to about 1e-7): the library's, double or
 * float, would add 4 to 8 KB of soft-float code and tables to a 96 KB image. */
static void cos_sin(double a, float *c, float *s)
{
    a -= 2 * PI * floor(a / (2 * PI) + 0.5);  /* -pi to pi */
    float sign = 1;
    if (a > PI / 2) a = PI - a, sign = -1;
    else if (a < -PI / 2) a = -PI - a, sign = -1;
    float x = (float)a, x2 = x * x;
    *s = x * (1 - x2 / 6 * (1 - x2 / 20 * (1 - x2 / 42 * (1 - x2 / 72 * (1 - x2 / 110)))));
    *c = sign * (1 - x2 / 2 * (1 - x2 / 12 * (1 - x2 / 30 * (1 - x2 / 56 * (1 - x2 / 90 * (1 - x2 / 132))))));
}

/* The angle a delay turns f by, and its cosine and sine. */
static double turn(uint32_t f, double ps, float *c, float *s)
{
    double a = 2 * PI * f * ps * 1e-12;
    cos_sin(a, c, s);
    return a;
}

static void keep(struct h_point *p, const float s11[2], const float s21[2], uint32_t f)
{
    float c, s;
    double a = turn(f, edelay_ps, &c, &s);
    p->g[0] = clamp16((s11[0] * c - s11[1] * s) * H_GAMMA_ONE);
    p->g[1] = clamp16((s11[0] * s + s11[1] * c) * H_GAMMA_ONE);
    double m = sqrt((double)s21[0] * s21[0] + (double)s21[1] * s21[1]);
    p->s21_db = clamp16(m > 1e-9 ? 2000 * log10(m) : -18000);
    p->s21_deg = centidegrees(atan2(s21[1], s21[0]) * (18000 / PI) + a * (18000 / PI));
}

static void s21_of(const struct h_point *p, double *re, double *im)
{
    float m = powf(10, p->s21_db / 2000.0f), c, s;
    cos_sin(p->s21_deg * (PI / 18000), &c, &s);
    *re = m * c;
    *im = m * s;
}

/* A whole sweep (in next) shown: over the one shown when it is of the same range and correction,
 * a running average of the last avg_sweeps (the new one weighed 1 / sweeps so far, at most 1 / n). */
static void show(uint16_t n, uint32_t start, uint32_t stop, bool corrected, bool outside)
{
    if (n != shown_n || start != shown_start || stop != shown_stop || corrected != shown_corrected) sweeps_seen = 0;
    if (sweeps_seen < avg_sweeps) sweeps_seen++;
    double w = 1.0 / sweeps_seen;
    for (uint16_t i = 0; i < n; i++) {
        if (w >= 1) {
            shown[i] = next[i];
            continue;
        }
        struct h_point *o = &shown[i];
        const struct h_point *v = &next[i];
        o->g[0] = clamp16(o->g[0] + (v->g[0] - o->g[0]) * w);
        o->g[1] = clamp16(o->g[1] + (v->g[1] - o->g[1]) * w);
        double ar, ai, br, bi;
        s21_of(o, &ar, &ai);
        s21_of(v, &br, &bi);
        double re = ar + (br - ar) * w, im = ai + (bi - ai) * w, m = sqrt(re * re + im * im);
        o->s21_db = clamp16(m > 1e-9 ? 2000 * log10(m) : -18000);
        o->s21_deg = centidegrees(atan2(im, re) * (18000 / PI));
    }
    shown_n = n;
    shown_start = start;
    shown_stop = stop;
    shown_corrected = corrected;
    shown_outside = outside;
    shown_serial++;
}

int32_t commands_h_edelay(void) { return edelay_ps; }

void commands_h_set_edelay(int32_t ps)
{
    /* The sweep shown turned by the difference; the own sweep's part measured starts again. */
    double d = (double)ps - edelay_ps;
    for (uint16_t i = 0; i < shown_n; i++) {
        float c, s;
        double a = turn(point_hz(shown_start, shown_stop, shown_n, i), d, &c, &s);
        double re = shown[i].g[0], im = shown[i].g[1];
        shown[i].g[0] = clamp16(re * c - im * s);
        shown[i].g[1] = clamp16(re * s + im * c);
        shown[i].s21_deg = centidegrees(shown[i].s21_deg + a * (18000 / PI));
    }
    edelay_ps = ps;
    own_next = 0;
    shown_serial++;
}

uint8_t commands_h_avg_sweeps(void) { return avg_sweeps; }
void commands_h_set_avg_sweeps(uint8_t n)
{
    if (n >= 1 && n <= 16) avg_sweeps = n;
    sweeps_seen = 0;
}
#endif

#endif

#if IMAGE >= 3
/* The calibration, over the analyser's own sweep: the raw standards measured, then (at `cal
 * done`) the error terms worked out in their place, point by point. Floats: 16 KB of RAM. */
enum { CAL_LOAD, CAL_OPEN, CAL_SHORT, CAL_THRU, CAL_ISOLN, CAL_N };
static const char *const cal_names[CAL_N] = {"load", "open", "short", "thru", "isoln"};
static float cal[CAL_N][H_MAX_POINTS][2];
static uint8_t cal_taken;    /* bit per standard measured since `cal reset` */
static bool cal_solved, cal_applied;
static int8_t cal_slot = -1;  /* the slot the calibration in use was saved to or recalled from */
static uint32_t cal_start, cal_stop;
static uint16_t cal_points;
/* After `cal done` the arrays hold e00, e11, delta, et, ex, in this order. */
enum { T_E00, T_E11, T_DELTA, T_ET, T_EX };

/* What changed the calibration and when, the last 16 changes since the start (`diag cal`). The
 * state after each: the standards taken, worked out, applied. */
enum { EV_MEASURE, EV_TAKEN, EV_STOPPED, EV_FAILED, EV_DONE, EV_RESET, EV_ON, EV_OFF, EV_RECALL, EV_SAVE };
static const char *const ev_names[] = {"measure", "taken", "stopped", "failed", "done", "reset", "on", "off", "recall", "save"};
static struct {
    uint32_t ms;
    uint8_t what, arg, taken, state;
} cal_log[16];
static uint16_t cal_logged;

static void log_cal(int what, int arg)
{
    cal_log[cal_logged % 16].ms = h_millis();
    cal_log[cal_logged % 16].what = (uint8_t)what;
    cal_log[cal_logged % 16].arg = (uint8_t)arg;
    cal_log[cal_logged % 16].taken = cal_taken;
    cal_log[cal_logged % 16].state = (uint8_t)(cal_solved | cal_applied << 1);
    cal_logged++;
}

static struct cplx cx(const float v[2]) { return (struct cplx){v[0], v[1]}; }

/* The terms at f, interpolated between the calibration's points; false outside its range. */
static bool terms_at(uint32_t f, struct cal_terms *t)
{
    if (!cal_solved || f < cal_start || f > cal_stop) return false;
    double pos = cal_points < 2 || cal_stop == cal_start ? 0 : (double)(f - cal_start) * (cal_points - 1) / (cal_stop - cal_start);
    int i = (int)pos;
    if (i >= cal_points - 1) i = cal_points - 1;
    struct cal_terms a = {cx(cal[T_E00][i]), cx(cal[T_E11][i]), cx(cal[T_DELTA][i]), cx(cal[T_ET][i]), cx(cal[T_EX][i])};
    if (i == cal_points - 1 || pos == i) {
        *t = a;
        return true;
    }
    struct cal_terms b = {cx(cal[T_E00][i + 1]), cx(cal[T_E11][i + 1]), cx(cal[T_DELTA][i + 1]), cx(cal[T_ET][i + 1]),
                          cx(cal[T_EX][i + 1])};
    cal_lerp(&a, &b, pos - i, t);
    return true;
}

static void correct(uint32_t f, float s11[2], float s21[2])
{
    struct cal_terms t;
    if (!cal_applied || !terms_at(f, &t)) {
        /* Outside the calibration: zeros, so a corrected scan can't pass for a measured one. */
        s11[0] = s11[1] = s21[0] = s21[1] = 0;
        return;
    }
    struct cplx g = cal_reflection(cx(s11), &t);
    struct cplx tr = cal_transmission(cx(s21), g, &t);
    s11[0] = (float)g.re;
    s11[1] = (float)g.im;
    s21[0] = (float)tr.re;
    s21[1] = (float)tr.im;
}
#endif

#if IMAGE >= 2
/* One scan into freqs and meas. Returns the points measured, or -1 when the hardware failed;
 * fewer than n when stopped by a Ctrl-C. Prints each point as it is measured when mask asks. */
static int run_scan(uint32_t start, uint32_t stop, uint16_t n, uint32_t mask)
{
    h_led(true);
    meas_points = 0;
    h_measure_fresh();
    for (uint16_t i = 0; i < n; i++) {
        uint32_t f = point_hz(start, stop, n, i);
        float s11[2], s21[2];
        if (h_measure(f, s11, s21) != 0) {
            h_led(false);
            return -1;
        }
#if IMAGE >= 3
        if (!(mask & MASK_RAW) && cal_applied) correct(f, s11, s21);
#endif
        freqs[i] = f;
        meas[0][i][0] = s11[0];
        meas[0][i][1] = s11[1];
        meas[1][i][0] = s21[0];
        meas[1][i][1] = s21[1];
        meas_points = (uint16_t)(i + 1);
        if (mask & (MASK_FREQ | MASK_S11 | MASK_S21)) {
            bool first = true;
            if (mask & MASK_FREQ) {
                out_u32(f);
                first = false;
            }
            for (int k = 0; k < 2; k++) {
                if (!(mask & (k ? MASK_S21 : MASK_S11))) continue;
                if (!first) out_char(' ');
                out_fixed(meas[k][i][0], 9);
                out_char(' ');
                out_fixed(meas[k][i][1], 9);
                first = false;
            }
            out_crlf();
        }
        if (h_stop_requested()) break;
    }
    h_led(false);
    scans++;
#if IMAGE >= 5
    /* A whole scan is what the screen shows next (the own sweep starts again from its start). */
    if (meas_points == n) {
        for (uint16_t i = 0; i < n; i++) keep(&next[i], meas[0][i], meas[1][i], freqs[i]);
        bool corrected = false;
#if IMAGE >= 3
        corrected = !(mask & MASK_RAW) && cal_applied;
#endif
        show(n, start, stop, corrected, corrected && (start < cal_start || stop > cal_stop));
        own_next = 0;
    }
#endif
    screen_h_changed();
    return meas_points;
}

#if IMAGE >= 5
bool commands_h_own_step(void)
{
    if (paused) return false;
    /* The sweep or the correction changed under it: from its start again, so a sweep shown is
     * all of one range and all corrected or all raw. */
    if (own_next >= sweep_points || (own_next && own_corrected != cal_applied)) own_next = 0;
    if (own_next == 0) {
        h_measure_fresh();
        own_outside = false;
        own_corrected = cal_applied;  /* as its points are measured, not as it ends */
    }
    uint32_t f = point_hz(sweep_start, sweep_stop, sweep_points, own_next);
    float s11[2], s21[2];
    if (h_measure(f, s11, s21) != 0) return false;
    if (own_corrected) {
        if (f < cal_start || f > cal_stop) own_outside = true;
        correct(f, s11, s21);
    }
    /* Measured into its own place, the sweep before staying on the screen; shown when whole. */
    keep(&next[own_next], s11, s21, f);
    if (++own_next < sweep_points) return false;
    show(sweep_points, sweep_start, sweep_stop, own_corrected, own_outside);
    own_next = 0;
    return true;
}

void commands_h_sweep(uint32_t *start, uint32_t *stop, uint16_t *points)
{
    *start = sweep_start;
    *stop = sweep_stop;
    *points = sweep_points;
}

bool commands_h_set_sweep(uint32_t start, uint32_t stop, uint16_t points)
{
    if (start < H_MIN_HZ || stop > H_MAX_HZ || start > stop || points < 1 || points > H_MAX_POINTS) return false;
    sweep_start = start;
    sweep_stop = stop;
    sweep_points = points;
    own_next = 0;
    return true;
}

int commands_h_cal_state(void) { return cal_solved ? (cal_applied ? 1 : 0) : -1; }
bool commands_h_paused(void) { return paused; }
void commands_h_set_paused(bool on) { paused = on; }
int commands_h_cal_slot(void) { return cal_solved ? cal_slot : -1; }

void commands_h_cal_switch(bool on)
{
    if (cal_solved) cal_applied = on;
    own_next = 0;
    log_cal(on ? EV_ON : EV_OFF, 1);
}

void commands_h_shown(struct h_shown *out)
{
    out->p = shown;
    out->n = shown_n;
    out->start = shown_start;
    out->stop = shown_stop;
    out->corrected = shown_corrected;
    out->outside = shown_outside;
    out->serial = shown_serial;
}
#endif

#endif

/* The words of `cal`'s answer, into out. */
void commands_h_cal_text(char *out, size_t n)
{
    size_t at = 0;
    out[0] = 0;
#if IMAGE >= 3
    const char *words[CAL_N + 1];
    int w = 0;
    for (int k = 0; k < CAL_N; k++)
        if (cal_taken & (1u << k)) words[w++] = cal_names[k];
    if (cal_applied) words[w++] = "cal'ed";
    if (!w) words[w++] = "none";
    for (int i = 0; i < w; i++) {
        for (const char *p = i ? " " : ""; *p && at + 1 < n; p++) out[at++] = *p;
        for (const char *p = words[i]; *p && at + 1 < n; p++) out[at++] = *p;
    }
    out[at] = 0;
#else
    (void)at;
    (void)n;
#endif
}

void commands_h_last_scan(uint32_t *n, uint16_t *points, uint32_t *start, uint32_t *stop)
{
#if IMAGE >= 2
    *n = scans;
    *points = meas_points;
    *start = meas_points ? freqs[0] : 0;
    *stop = meas_points ? freqs[meas_points - 1] : 0;
#else
    *n = 0;
    *points = 0;
    *start = *stop = 0;
#endif
}

static void cmd_help(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    shell_help();
}

static void cmd_version(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    out_line(H_FW_VERSION_STRING);
}

static void cmd_info(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    /* "Board:" as hugen79's firmware says it, so software knows the analyser; no "[p:" in the
     * Version line, which is how DiSlord's is told apart. */
    out_line("Board:        NanoVNA-H");
    out_line("Firmware:     " H_FW_DESCRIPTION);
    out_line("Version:      " H_FW_VERSION_STRING);
    out_line("Build time:   " __DATE__ " - " __TIME__);
    out_line("License:      GPL-3.0-or-later");
    out_str("Reset:        ");
    out_line(h_reset_cause());
    char why[120];
    if (h_last_end(why, sizeof why)) {
        out_str("Last run:     ");
        out_line(why);
    }
    out_str("MCU:          IDCODE 0x");
    out_hex(h_idcode(), 8);
    out_str(", flash ");
    out_u32(h_flash_kb());
    out_line(" KB");
#if IMAGE >= 2
    char hw[80];
    h_hw_report(hw, sizeof hw);
    out_str("Chips:        ");
    out_line(hw);
#endif
#if IMAGE >= 5
    uint32_t sweep_ms, smith_ms;
    screen_h_draw_times(&sweep_ms, &smith_ms);
    out_str("Drawing:      sweep screen ");
    out_u32(sweep_ms);
    out_str(" ms, Smith chart ");
    out_u32(smith_ms);
    out_line(" ms (the last of each)");
#endif
    uint32_t used, room;
    h_stack_used(&used, &room);
    if (room) {
        out_str("Stack:        ");
        out_u32(used);
        out_str(" of ");
        out_u32(room);
        out_line(" bytes used at most");
    }
}

static void cmd_sn(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    char uid[25];
    h_uid(uid);
    out_line(uid);
}

static void cmd_vbat(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    out_u32(h_battery_mv());
    out_line(" mV");
}

static void cmd_reset(int argc, char **argv)
{
    if (argc == 1 && strcmp(argv[0], "dfu") == 0) {
        out_line("Performing reset to DFU mode");
        screen_h_dfu();
        h_restart(true);
        return;
    }
    if (argc != 0) {
        out_line("usage: reset [dfu]");
        return;
    }
    h_restart(false);
}

/* `capture`: the screen, as hugen79's and DiSlord's send it (320 x 240, RGB565, high byte first). */
static void cmd_capture(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    h_screen_capture();
}

static void cmd_diag(int argc, char **argv)
{
    if (argc == 1 && strcmp(argv[0], "fault") == 0) {
        out_line("diag: a fault now; the analyser restarts and `info` says where");
        h_diag(0);
    } else if (argc == 1 && strcmp(argv[0], "stall") == 0) {
        out_line("diag: stalling; the watchdog restarts the analyser in 8 s");
        h_diag(1);
    } else if (argc == 1 && strcmp(argv[0], "codec") == 0) {
        h_diag_codec();
    } else if (argc == 2 && strcmp(argv[0], "levels") == 0) {
        h_diag_levels((uint32_t)strtoul(argv[1], 0, 10));
#if IMAGE >= 2
    } else if ((argc == 1 || argc == 2) && strcmp(argv[0], "seventh") == 0) {
        /* Where the 7th harmonic starts (0: never, 0.1.0's plan), until a restart. */
        uint32_t hz = 0;
        if (argc == 2 && (!parse_u32(argv[1], &hz) || (hz && (hz < 825000000u || hz > H_MAX_HZ)))) {
            out_line("diag seventh: 0, or 825000000 to 1500000000 Hz");
            return;
        }
        out_str("seventh: ");
        out_u32(h_seventh(argc == 2, hz));
        out_crlf();
#endif
#if IMAGE >= 3
    } else if (argc == 1 && strcmp(argv[0], "cal") == 0) {
        /* "ms what arg: taken solved applied", oldest first. */
        for (uint16_t i = cal_logged > 16 ? cal_logged - 16 : 0; i < cal_logged; i++) {
            out_u32(cal_log[i % 16].ms);
            out_char(' ');
            out_str(ev_names[cal_log[i % 16].what]);
            out_char(' ');
            out_u32(cal_log[i % 16].arg);
            out_str(": ");
            out_u32(cal_log[i % 16].taken);
            out_char(' ');
            out_u32(cal_log[i % 16].state & 1);
            out_char(' ');
            out_u32(cal_log[i % 16].state >> 1);
            out_crlf();
        }
#endif
    } else {
        out_line("usage: diag fault|stall|levels {Hz}|codec|cal|seventh [Hz]");
    }
}

#if IMAGE >= 2
static void cmd_sweep(int argc, char **argv)
{
    if (argc == 0) {
        out_u32(sweep_start);
        out_char(' ');
        out_u32(sweep_stop);
        out_char(' ');
        out_u32(sweep_points);
        out_crlf();
        return;
    }
    /* A zero leaves that value as it is (as DiSlord's firmware takes `sweep 0 0 101`). */
    uint32_t v[3] = {sweep_start, sweep_stop, sweep_points};
    if (argc > 3) goto usage;
    for (int i = 0; i < argc; i++) {
        uint32_t x;
        if (!parse_u32(argv[i], &x)) goto usage;
        if (x) v[i] = x;
    }
    if (v[0] < H_MIN_HZ || v[1] > H_MAX_HZ || v[0] > v[1] || v[2] < 1 || v[2] > H_MAX_POINTS) goto usage;
    sweep_start = v[0];
    sweep_stop = v[1];
    sweep_points = (uint16_t)v[2];
#if IMAGE >= 5
    own_next = 0;  /* the own sweep begins again on the new one */
#endif
    return;
usage:
    out_line("usage: sweep {start(Hz)} [stop(Hz)] [points]");
}

static void cmd_scan(int argc, char **argv)
{
    uint32_t start, stop, points = H_MAX_POINTS, mask = 0;
    if (argc < 2 || argc > 4 || !parse_u32(argv[0], &start) || !parse_u32(argv[1], &stop) ||
        (argc > 2 && !parse_u32(argv[2], &points)) || (argc > 3 && !parse_u32(argv[3], &mask)))
        goto usage;
    if (start < H_MIN_HZ || stop > H_MAX_HZ || start > stop || points < 1 || points > H_MAX_POINTS || mask > MASK_KNOWN)
        goto usage;
    if (run_scan(start, stop, (uint16_t)points, mask) < 0) out_line("scan: the receiver didn't answer");
    return;
usage:
    out_line("usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]");
}

static void cmd_frequencies(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    for (uint16_t i = 0; i < meas_points; i++) {
        out_u32(freqs[i]);
        out_crlf();
    }
}

static void cmd_data(int argc, char **argv)
{
    uint32_t sel = 0;
    if (argc > 1 || (argc == 1 && !parse_u32(argv[0], &sel))) sel = 99;
    if (sel <= 1) {
        for (uint16_t i = 0; i < meas_points; i++) {
            out_fixed(meas[sel][i][0], 9);
            out_char(' ');
            out_fixed(meas[sel][i][1], 9);
            out_crlf();
        }
        return;
    }
#if IMAGE >= 3
    if (sel >= 2 && sel < 2 + CAL_N) {
        for (uint16_t i = 0; i < cal_points; i++) {
            out_fixed(cal[sel - 2][i][0], 9);
            out_char(' ');
            out_fixed(cal[sel - 2][i][1], 9);
            out_crlf();
        }
        return;
    }
#endif
    out_line("usage: data [array]");
}

static void cmd_pause(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    paused = true;
}

static void cmd_resume(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    paused = false;
}

/* `avg [1-16]`: each reading averaged over that many blocks of 48 samples (1 ms each), as the
 * F V2's open firmware's `avg`; without a number it prints it. */
static void cmd_avg(int argc, char **argv)
{
    uint32_t v = 0;
    if (argc > 1 || (argc == 1 && (!parse_u32(argv[0], &v) || v < 1 || v > 16))) {
        out_line("usage: avg [1-16]");
        return;
    }
    uint32_t now = h_avg_blocks(v);
    if (argc == 0) {
        out_u32(now);
        out_crlf();
    }
}

static void cmd_settle(int argc, char **argv)
{
    uint32_t v = 0;
    /* At least 2: with 1, the first block averaged could be from before the frequency changed. */
    if (argc > 1 || (argc == 1 && (!parse_u32(argv[0], &v) || v < 2 || v > 50))) {
        out_line("usage: settle [blocks of 1 ms, 2 to 50]");
        return;
    }
    out_u32(h_settle_blocks(v));
    out_crlf();
}
#endif

#if IMAGE >= 3
static void cal_status(void)
{
    char t[48];
    commands_h_cal_text(t, sizeof t);
    out_line(t);
}

const char *commands_h_cal_done(void)
{
    uint8_t need = (1u << CAL_LOAD) | (1u << CAL_OPEN) | (1u << CAL_SHORT);
    if ((cal_taken & need) != need) {
        return "the calibration needs open, short and load";
    }
    for (uint16_t i = 0; i < cal_points; i++) {
        struct cal_terms t;
        if (!cal_one_port(cx(cal[CAL_OPEN][i]), cx(cal[CAL_SHORT][i]), cx(cal[CAL_LOAD][i]), &t)) {
            return "open, short and load read too much alike";
        }
    }
    for (uint16_t i = 0; i < cal_points; i++) {
        struct cal_terms t;
        cal_one_port(cx(cal[CAL_OPEN][i]), cx(cal[CAL_SHORT][i]), cx(cal[CAL_LOAD][i]), &t);
        if (cal_taken & (1u << CAL_ISOLN)) t.ex = cx(cal[CAL_ISOLN][i]);
        if (cal_taken & (1u << CAL_THRU)) t.et = c_sub(cx(cal[CAL_THRU][i]), t.ex);
        const struct cplx *v[5] = {&t.e00, &t.e11, &t.delta, &t.et, &t.ex};
        for (int k = 0; k < 5; k++) {
            cal[k][i][0] = (float)v[k]->re;
            cal[k][i][1] = (float)v[k]->im;
        }
    }
    cal_solved = cal_applied = true;
    cal_slot = -1;
    log_cal(EV_DONE, 0);
    screen_h_changed();
    return 0;
}

int commands_h_cal_measure(int k, bool (*progress)(uint16_t done, uint16_t total))
{
    log_cal(EV_MEASURE, k);
    if (cal_solved) {
        /* Measuring again after `cal done` starts a new calibration. */
        cal_solved = cal_applied = false;
        cal_taken = 0;
    }
    if (cal_taken && (cal_start != sweep_start || cal_stop != sweep_stop || cal_points != sweep_points)) {
        log_cal(EV_FAILED, 3);
        return 3;
    }
    cal_start = sweep_start;
    cal_stop = sweep_stop;
    cal_points = sweep_points;
    h_measure_fresh();
    for (uint16_t i = 0; i < cal_points; i++) {
        float s11[2], s21[2];
        if (h_measure(point_hz(cal_start, cal_stop, cal_points, i), s11, s21) != 0) {
            log_cal(EV_FAILED, 1);
            return 1;
        }
        const float *v = (k == CAL_THRU || k == CAL_ISOLN) ? s21 : s11;
        cal[k][i][0] = v[0];
        cal[k][i][1] = v[1];
        /* Stopped (the point it stopped after, to 255): by the host, or from the screen. */
        bool host = h_stop_requested();
        if (host || (progress && progress((uint16_t)(i + 1), cal_points))) {
            log_cal(EV_STOPPED, i < 255 ? i : 255);
            return 2;
        }
    }
    cal_taken |= (uint8_t)(1u << k);
    log_cal(EV_TAKEN, k);
    screen_h_changed();
    return 0;
}

uint8_t commands_h_cal_taken(void)
{
    return cal_start == sweep_start && cal_stop == sweep_stop && cal_points == sweep_points ? cal_taken : 0;
}

void commands_h_cal_reset(void)
{
    cal_taken = 0;
    cal_solved = cal_applied = false;
    log_cal(EV_RESET, 0);
    screen_h_changed();
}

static void cmd_cal(int argc, char **argv)
{
    if (argc == 0) {
        cal_status();
        return;
    }
    if (argc != 1) goto usage;
    for (int k = 0; k < CAL_N; k++) {
        if (strcmp(argv[0], cal_names[k]) != 0) continue;
        static const char *const why[4] = {0, ": the receiver didn't answer", ": stopped; the standard isn't taken",
                                           ": the sweep changed since the last standard: cal reset first"};
        int r = commands_h_cal_measure(k, 0);
        if (r) {
            out_str("cal ");
            out_str(cal_names[k]);
            out_line(why[r]);
        }
        return;
    }
    screen_h_changed();
    if (strcmp(argv[0], "done") == 0) {
        const char *why = commands_h_cal_done();
        if (why) {
            out_str("cal done: ");
            out_line(why);
        }
    } else if (strcmp(argv[0], "reset") == 0) {
        commands_h_cal_reset();
    } else if (strcmp(argv[0], "on") == 0) {
        if (cal_solved) cal_applied = true;
        else out_line("cal on: no calibration to switch on");
        log_cal(EV_ON, 0);
    } else if (strcmp(argv[0], "off") == 0) {
        cal_applied = false;
        log_cal(EV_OFF, 0);
    } else {
        goto usage;
    }
    return;
usage:
    out_line("usage: cal [load|open|short|thru|isoln|done|reset|on|off]");
}
#endif

#if IMAGE >= 4
/* `save n`: the calibration worked out (its terms, range and state) into slot n (0 to 4).
 * `recall n`: slot n's calibration in place of the one in use, and its range the analyser's own
 * sweep. A refusal starts with the command and a colon. */
static bool slot_number(int argc, char **argv, uint32_t *n)
{
    return argc == 1 && parse_u32(argv[0], n) && *n < H_SLOTS;
}

const char *commands_h_save(int n)
{
    if (!cal_solved) return "no calibration to keep (cal done first)";
    struct slot_h_cal c = {cal_start, cal_stop, cal_points, cal_taken, cal_applied, cal};
    const char *why = slots_h_save(n, &c);
    if (!why) cal_slot = (int8_t)n;
    log_cal(EV_SAVE, why ? 0x80 | n : n);
    return why;
}

static void cmd_save(int argc, char **argv)
{
    uint32_t n;
    if (!slot_number(argc, argv, &n)) {
        out_line("usage: save {slot 0-4}");
        return;
    }
    const char *why = commands_h_save((int)n);
    if (why) {
        out_str("save: ");
        out_line(why);
    }
}

static void cmd_recall(int argc, char **argv)
{
    uint32_t n;
    if (!slot_number(argc, argv, &n)) {
        out_line("usage: recall {slot 0-4}");
        return;
    }
    int r = commands_h_recall((int)n);
    if (r == 1) out_line("recall: the slot is empty");
    else if (r < 0) out_line("recall: the slot is damaged or from another version");
}

int commands_h_recall(int n)
{
    /* Read into the arrays only once it is known whole: a damaged slot leaves the one in use. */
    struct slot_h_cal c = {0, 0, 0, 0, false, cal};
    int r = slots_h_load(n, &c);
    if (r) {
        log_cal(EV_RECALL, 0x80 | n);
        return r;
    }
    cal_start = c.start;
    cal_stop = c.stop;
    cal_points = c.points;
    cal_taken = c.taken;
    cal_solved = true;
    cal_applied = c.applied;
    cal_slot = (int8_t)n;
    sweep_start = c.start;
    sweep_stop = c.stop;
    sweep_points = c.points;
#if IMAGE >= 5
    own_next = 0;
#endif
    log_cal(EV_RECALL, n);
    screen_h_changed();
    return 0;
}
#endif

#if IMAGE >= 5
/* The F V2's screen commands, in its words (src/common/commands.c). */

/* `view [sweep|smith]`: what the screen shows. */
static void cmd_view(int argc, char **argv)
{
    static const char *const names[2] = {"sweep", "smith"};
    if (argc == 0) {
        out_line(names[screen_h_view()]);
        return;
    }
    for (int v = 0; v < 2; v++)
        if (argc == 1 && strcmp(argv[0], names[v]) == 0) {
            screen_h_set_view(v);
            return;
        }
    out_line("usage: view [sweep|smith]");
}

/* `traces [top] [bottom]`: the sweep view's two plots. */
static void cmd_traces(int argc, char **argv)
{
    for (int slot = 0; slot < argc; slot++) {
        int f = 0;
        while (f < PH_FORMATS && strcmp(argv[slot], plot_h_format_names[f]) != 0) f++;
        if (f == PH_FORMATS || argc > 2) {
            out_str("usage: traces [");
            for (int k = 0; k < PH_FORMATS; k++) {
                if (k) out_char('|');
                out_str(plot_h_format_names[k]);
            }
            out_line("] [the same, for the lower plot]");
            return;
        }
    }
    for (int slot = 0; slot < argc; slot++) {
        int f = 0;
        while (strcmp(argv[slot], plot_h_format_names[f]) != 0) f++;
        plot_h_set_format(slot, (enum plot_h_format)f);
    }
    if (argc == 0) {
        out_str(plot_h_format_names[plot_h_format(0)]);
        out_char(' ');
        out_line(plot_h_format_names[plot_h_format(1)]);
    }
}

/* `smith [layer on|off ...]`: the Smith chart's layers; without words, those that are on. */
static void cmd_smith(int argc, char **argv)
{
    uint8_t l = plot_h_layers();
    if (argc % 2) goto usage;
    for (int i = 0; i < argc; i += 2) {
        int k = 0;
        while (k < PH_LAYERS && strcmp(argv[i], plot_h_layer_names[k]) != 0) k++;
        bool on = strcmp(argv[i + 1], "on") == 0;
        if (k == PH_LAYERS || (!on && strcmp(argv[i + 1], "off") != 0)) goto usage;
        l = (uint8_t)(on ? l | (1u << k) : l & ~(1u << k));
    }
    if (argc) {
        plot_h_set_layers(l);
        return;
    }
    bool any = false;
    for (int k = 0; k < PH_LAYERS; k++) {
        if (!((l >> k) & 1)) continue;
        if (any) out_char(' ');
        out_str(plot_h_layer_names[k]);
        any = true;
    }
    out_line(any ? "" : "none");
    return;
usage:
    out_line("usage: smith [halves|r|x|g|b|swr|rl|q on|off] ...");
}

/* `edelay [ps]`, `avgsweeps [1|2|4|8|16]`, `cwfreq {Hz}`, as the F V2's. */
static void cmd_edelay(int argc, char **argv)
{
    if (argc == 0) {
        out_i32(commands_h_edelay());
        out_crlf();
        return;
    }
    char *end;
    long ps = argc == 1 ? strtol(argv[0], &end, 10) : 0;
    if (argc != 1 || *end || ps > 100000 || ps < -100000) {
        out_line("usage: edelay {value} (picoseconds, -100000 to 100000)");
        return;
    }
    commands_h_set_edelay((int32_t)ps);
    screen_h_redraw();
}

static void cmd_avgsweeps(int argc, char **argv)
{
    uint32_t n;
    if (argc == 1 && parse_u32(argv[0], &n) && n >= 1 && n <= 16 && (n & (n - 1)) == 0) {
        commands_h_set_avg_sweeps((uint8_t)n);
        return;
    }
    if (argc != 0) {
        out_line("usage: avgsweeps [1|2|4|8|16]");
        return;
    }
    out_u32(commands_h_avg_sweeps());
    out_crlf();
}

static void cmd_cwfreq(int argc, char **argv)
{
    uint32_t f;
    if (argc != 1 || !parse_u32(argv[0], &f) || f < H_MIN_HZ || f > H_MAX_HZ) {
        out_line("usage: cwfreq {frequency(Hz)}");
        return;
    }
    commands_h_set_sweep(f, f, sweep_points);
    screen_h_changed();
}

/* `trace`, in the stock firmware's words, on the two plots (0 the upper, 1 the lower), as the F
 * V2's: `trace` lists them as "n format channel"; logmag, phase, swr, delay, smith, channel. */
static void cmd_trace(int argc, char **argv)
{
    static const char *const usage = "usage: trace [0|1|2|3|all] [logmag|phase|smith|linear|delay|swr|scale|refpos|channel|off] [{value}]";
    if (argc == 0) {
        for (int slot = 0; slot < 2; slot++) {
            enum plot_h_format f = plot_h_format(slot);
            out_u32((uint32_t)slot);
            out_str(f == PH_SWR ? " swr" : f == PH_S11PHASE || f == PH_S21PHASE ? " phase" : f == PH_DELAY ? " delay"
                    : f == PH_S11DB || f == PH_S21DB ? " logmag" : " ");
            if (f != PH_SWR && f != PH_S11PHASE && f != PH_S21PHASE && f != PH_DELAY && f != PH_S11DB && f != PH_S21DB)
                out_str(plot_h_format_names[f]);
            out_line(f == PH_S21DB || f == PH_S21PHASE || f == PH_DELAY ? " 1" : " 0");
        }
        return;
    }
    uint32_t t, ch;
    if (!parse_u32(argv[0], &t) || t > 3 || argc < 2) {
        out_line(usage);
        return;
    }
    if (t > 1) {
        out_line("trace: this firmware has two traces, 0 (the upper plot) and 1 (the lower)");
        return;
    }
    int slot = (int)t;
    enum plot_h_format f = plot_h_format(slot);
    bool s21 = f == PH_S21DB || f == PH_S21PHASE || f == PH_DELAY;
    const char *w = argv[1];
    if (argc == 3) {
        if (!parse_u32(argv[2], &ch) || ch > 1) {
            out_line(usage);
            return;
        }
        s21 = ch == 1;
    }
    bool phase = f == PH_S11PHASE || f == PH_S21PHASE;
    if (strcmp(w, "channel") == 0) {
        if (argc != 3) {
            out_line(usage);
            return;
        }
        plot_h_set_format(slot, phase ? (s21 ? PH_S21PHASE : PH_S11PHASE) : (s21 ? PH_S21DB : PH_S11DB));
    } else if (strcmp(w, "logmag") == 0) {
        plot_h_set_format(slot, s21 ? PH_S21DB : PH_S11DB);
        screen_h_set_view(0);
    } else if (strcmp(w, "phase") == 0) {
        plot_h_set_format(slot, s21 ? PH_S21PHASE : PH_S11PHASE);
        screen_h_set_view(0);
    } else if (strcmp(w, "swr") == 0) {
        plot_h_set_format(slot, PH_SWR);
        screen_h_set_view(0);
    } else if (strcmp(w, "smith") == 0) {
        screen_h_set_view(1);
    } else if (strcmp(w, "delay") == 0) {
        plot_h_set_format(slot, PH_DELAY);  /* the stock firmware's delay: S21's group delay */
        screen_h_set_view(0);
    } else if (!strcmp(w, "linear") || !strcmp(w, "scale") || !strcmp(w, "refpos") || !strcmp(w, "off")) {
        out_str("trace: ");
        out_str(w);
        out_line(" isn't shown by this firmware (formats: logmag, phase, swr, delay, smith; see traces)");
    } else {
        out_line(usage);
    }
}

/* `marker`: each marker that is on, as "n index frequency"; `marker n` makes it the active one;
 * `marker n on|off|swr|peak|dip|{index}|freq {Hz}|value`, as the F V2's. */
static void cmd_marker(int argc, char **argv)
{
    static const char *const usage = "usage: marker [1-4] [on|off|swr|peak|dip|{index}|freq {Hz}|value]";
    bool on;
    enum plot_h_mark mode;
    uint32_t hz, n, index;
    int at;
    if (argc == 0) {
        for (int k = 0; k < PH_MARKERS; k++) {
            plot_h_marker(k, &on, &mode, &hz, &at);
            if (!on) continue;
            out_u32((uint32_t)k + 1);
            out_char(' ');
            out_i32(at);
            out_char(' ');
            out_u32(hz);
            out_crlf();
        }
        return;
    }
    if (!parse_u32(argv[0], &n) || n < 1 || n > PH_MARKERS || argc > 3) {
        out_line(usage);
        return;
    }
    int k = (int)n - 1;
    plot_h_marker(k, &on, &mode, &hz, &at);
    if (argc == 3) {
        if (strcmp(argv[1], "freq") != 0 || !parse_u32(argv[2], &hz) || hz < H_MIN_HZ || hz > H_MAX_HZ) {
            out_line(usage);
            return;
        }
        plot_h_marker_set(k, true, PH_MARK_FIXED, hz);
    } else if (argc == 1 || strcmp(argv[1], "on") == 0) {
        plot_h_marker_select(k);
    } else if (strcmp(argv[1], "off") == 0) {
        plot_h_marker_set(k, false, mode, hz);
    } else if (strcmp(argv[1], "value") == 0) {
        double f, g[2];
        if (!plot_h_marker_value(k, &f, g)) {
            out_line("marker: off, or outside the sweep shown");
            return;
        }
        out_u32((uint32_t)(f + 0.5));
        out_char(' ');
        out_fixed(g[0], 6);
        out_char(' ');
        out_fixed(g[1], 6);
        out_crlf();
    } else if (strcmp(argv[1], "swr") == 0 || strcmp(argv[1], "peak") == 0 || strcmp(argv[1], "dip") == 0) {
        plot_h_marker_set(k, true, argv[1][0] == 's' ? PH_MARK_SWR : argv[1][0] == 'p' ? PH_MARK_PEAK : PH_MARK_DIP, hz);
    } else if (parse_u32(argv[1], &index)) {
        struct h_shown s;
        commands_h_shown(&s);
        if (index >= s.n) {
            out_line("marker: the sweep hasn't that many points");
            return;
        }
        plot_h_marker_set(k, true, PH_MARK_FIXED, point_hz(s.start, s.stop, s.n, (uint16_t)index));
    } else {
        out_line(usage);
    }
}
#endif

#if IMAGE >= 5
/* `touch`: the calibration and the last touch (raw, then on the screen); `touch cal`: the crosses. */
static void cmd_touch(int argc, char **argv)
{
    if (argc == 1 && strcmp(argv[0], "cal") == 0) {
        touch_h_start_calibration();
        return;
    }
    if (argc) {
        out_line("usage: touch [cal]");
        return;
    }
    int32_t a[6];
    if (touch_h_calibrated(a)) {
        out_str("calibrated");
        for (int k = 0; k < 6; k++) {
            out_char(' ');
            out_i32(a[k]);
        }
        out_crlf();
    } else {
        out_line("not calibrated: tap the screen, or `touch cal`");
    }
    uint16_t rx, ry;
    int16_t x, y;
    touch_h_last(&rx, &ry, &x, &y);
    out_str("last touch: raw ");
    out_u32(rx);
    out_char(' ');
    out_u32(ry);
    out_str(", screen ");
    out_i32(x);
    out_char(' ');
    out_i32(y);
    out_crlf();
}

/* `saveconfig`: the settings kept (the touch calibration, the view, the plots, avg, settle). */
static void cmd_saveconfig(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    const char *why = settings_h_save();
    if (why) {
        out_str("saveconfig: ");
        out_line(why);
    }
}
#endif

const struct shell_cmd h_commands[] = {
    {"help", "usage: help", cmd_help},
    {"version", "usage: version", cmd_version},
    {"info", "usage: firmware and board info", cmd_info},
    {"SN", "usage: MCU unique ID", cmd_sn},
    {"vbat", "usage: battery voltage in mV", cmd_vbat},
    {"reset", "usage: reset [dfu]", cmd_reset},
    {"diag", "usage: diag fault|stall|levels {Hz}|codec|cal|seventh [Hz]: the watchdog (fault, stall restart it), the receiver, the calibration's last changes, where the 7th harmonic starts", cmd_diag},
    {"capture", "usage: capture: the screen, 320 x 240 RGB565, high byte first", cmd_capture},
#if IMAGE >= 2
    {"sweep", "usage: sweep [start(Hz)] [stop(Hz)] [points]", cmd_sweep},
    {"scan", "usage: scan {start(Hz)} {stop(Hz)} [points] [outmask: 1 freq, 2 S11, 4 S21, 8 raw]", cmd_scan},
    {"frequencies", "usage: frequencies", cmd_frequencies},
    {"data", "usage: data [0|1]: the last scan's S11 or S21", cmd_data},
    {"pause", "usage: pause", cmd_pause},
    {"resume", "usage: resume", cmd_resume},
    {"settle", "usage: settle [blocks of 1 ms]", cmd_settle},
    {"avg", "usage: avg [1-16]: blocks averaged per reading", cmd_avg},
#endif
#if IMAGE >= 3
    {"cal", "usage: cal [load|open|short|thru|isoln|done|reset|on|off]", cmd_cal},
#endif
#if IMAGE >= 4
    {"save", "usage: save {slot 0-4}: the calibration in a slot", cmd_save},
    {"recall", "usage: recall {slot 0-4}: a slot's calibration and range", cmd_recall},
#endif
#if IMAGE >= 5
    {"view", "usage: view [sweep|smith]: what the screen shows", cmd_view},
    {"traces", "usage: traces [top] [bottom]: the sweep view's two plots", cmd_traces},
    {"smith", "usage: smith [layer on|off] ...: the Smith chart's layers", cmd_smith},
    {"trace", "usage: trace [0|1] [logmag|phase|smith|swr|channel] [{value}]", cmd_trace},
    {"cwfreq", "usage: cwfreq {frequency(Hz)}", cmd_cwfreq},
    {"avgsweeps", "usage: avgsweeps [1|2|4|8|16]: the screen's average over sweeps", cmd_avgsweeps},
    {"edelay", "usage: edelay {value} (picoseconds)", cmd_edelay},
    {"marker", "usage: marker [1-4] [on|off|swr|peak|dip|{index}|freq {Hz}|value]", cmd_marker},
    {"touch", "usage: touch [cal]: the touch calibration and the last touch", cmd_touch},
    {"saveconfig", "usage: saveconfig: the settings kept", cmd_saveconfig},
#endif
    {NULL, NULL, NULL},
};

void commands_h_init(void)
{
#if IMAGE >= 2
    (void)paused;
#endif
    shell_init(h_commands);
}
