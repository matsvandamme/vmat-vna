#include "commands.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "detector.h"
#include "engine.h"
#include "out.h"
#include "version.h"

#define MIN_POINTS 11
#define MAX_POINTS 301

struct sweep_settings sweep_now = {50000, 900000000, 101};

uint32_t sweep_frequency(uint32_t start, uint32_t stop, uint16_t points, uint16_t i)
{
    if (points < 2) return start;
    if (stop < start) return start;
    uint64_t span = (uint64_t)(stop - start);
    return start + (uint32_t)((span * i + (points - 1) / 2) / (points - 1));
}

/* A whole number from the shell, in range; false if it isn't one. */
static bool number(const char *s, uint32_t lo, uint32_t hi, uint32_t *v)
{
    if (!s || !*s) return false;
    char *end;
    unsigned long long x = strtoull(s, &end, 10);
    if (*end || x < lo || x > hi) return false;
    *v = (uint32_t)x;
    return true;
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
    out_line(FW_VERSION_STRING);
}

static void cmd_info(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    /* The first lines keep the stock layout, which software parses. */
    out_line("Model:        NanoVNA-F_V2");
    out_line("Frequency:    50k ~ 3GHz");
    out_line("Build time:   " __DATE__ " - " __TIME__);
    out_line("Firmware:     " FW_DESCRIPTION);
    out_line("License:      GPL-3.0-or-later");
}

static void cmd_sn(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    char uid[25];
    engine_uid(uid);
    out_line(uid);
}

static void cmd_lcd_id(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    out_hex(engine_lcd_id(), 6);
    out_crlf();
}

static void cmd_lcd(int argc, char **argv) { engine_lcd_probe(argc, argv); }

static void cmd_resolution(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    out_line("800,480");
}

static void cmd_pwm(int argc, char **argv)
{
    if (argc != 1) {
        out_str("usage: pwm {0.0-1.0}, now ");
        out_fixed(engine_backlight_duty(), 2);
        out_crlf();
        return;
    }
    /* A decimal like 0.5 or 1 (no library strtod: it needs a heap). */
    double d = 0, scale = 1;
    bool point = false, digits = false, bad = false;
    for (const char *p = argv[0]; *p; p++) {
        if (*p == '.' && !point) {
            point = true;
        } else if (*p >= '0' && *p <= '9') {
            digits = true;
            if (point) {
                scale /= 10;
                d += (*p - '0') * scale;
            } else {
                d = d * 10 + (*p - '0');
            }
        } else {
            bad = true;
        }
    }
    if (bad || !digits || d > 1) {
        out_line("usage: pwm {0.0-1.0}");
        return;
    }
    engine_backlight(d);
}

#if IMAGE >= 2
static struct cplx cdiv(struct cplx a, struct cplx b)
{
    double d = b.re * b.re + b.im * b.im;
    struct cplx r = {0, 0};
    if (d > 0) {
        r.re = (a.re * b.re + a.im * b.im) / d;
        r.im = (a.im * b.re - a.re * b.im) / d;
    }
    return r;
}

/* Raw S11 = (A1 - A3) / A2 and S21 = A4 / A2, the latter brought back to the gain the
 * reference was measured at when the gains are known. */
static void raw_s(const struct reading *r, struct cplx *s11, struct cplx *s21)
{
    struct cplx d = {r->a1.re - r->a3.re, r->a1.im - r->a3.im};
    *s11 = cdiv(d, r->a2);
    *s21 = cdiv(r->a4, r->a2);
    double g[4];
    if (r->gain_used != r->gain_band && engine_gains(g, false) == 0 && g[r->gain_used] > 0) {
        double k = g[r->gain_band] / g[r->gain_used];
        s21->re *= k;
        s21->im *= k;
    }
}

#endif

static void cmd_sweep(int argc, char **argv)
{
    if (argc == 0) {
        out_u32(sweep_now.start);
        out_char(' ');
        out_u32(sweep_now.stop);
        out_char(' ');
        out_u32(sweep_now.points);
        out_crlf();
        return;
    }
    uint32_t a, b = sweep_now.stop, n = sweep_now.points;
    if (!number(argv[0], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &a) || (argc > 1 && !number(argv[1], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &b)) ||
        (argc > 2 && !number(argv[2], 1, 100000, &n))) {
        out_line("usage: sweep [start(Hz)] [stop(Hz)] [points]");
        return;
    }
    if (n < MIN_POINTS || n > MAX_POINTS) {
        out_line("sweep points exceeds range 11 - 301");
        return;
    }
    sweep_now.start = a;
    sweep_now.stop = b;
    sweep_now.points = (uint16_t)n;
}

#if IMAGE >= 2
static void cmd_frequencies(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    for (uint16_t i = 0; i < sweep_now.points; i++) {
        out_u32(sweep_frequency(sweep_now.start, sweep_now.stop, sweep_now.points, i));
        out_crlf();
    }
}

static void cmd_scan(int argc, char **argv)
{
    uint32_t a, b, n = sweep_now.points, mask = 0;
    if (argc < 2 || !number(argv[0], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &a) || !number(argv[1], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &b) ||
        (argc > 2 && !number(argv[2], 1, 100000, &n)) || (argc > 3 && !number(argv[3], 0, 255, &mask))) {
        out_line("usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]");
        return;
    }
    if (n < MIN_POINTS || n > MAX_POINTS) {
        out_line("sweep points exceeds range 11 - 301");
        return;
    }
    if (b < a) {
        uint32_t t = a;
        a = b;
        b = t;
    }
    sweep_now.start = a;
    sweep_now.stop = b;
    sweep_now.points = (uint16_t)n;
    /* No data arrays in this image: each point is printed as it is measured. */
    for (uint16_t i = 0; i < n; i++) {
        uint32_t f = sweep_frequency(a, b, (uint16_t)n, i);
        struct reading r;
        struct cplx s11 = {0, 0}, s21 = {0, 0};
        if (engine_measure(f, (mask & 4) != 0, &r) == 0) raw_s(&r, &s11, &s21);
        if (!(mask & 7)) continue;
        if (mask & 1) {
            out_u32(f);
            out_char(' ');
        }
        if (mask & 2) {
            out_fixed(s11.re, 6);
            out_char(' ');
            out_fixed(s11.im, 6);
            out_char(' ');
        }
        if (mask & 4) {
            out_fixed(s21.re, 6);
            out_char(' ');
            out_fixed(s21.im, 6);
            out_char(' ');
        }
        out_crlf();
    }
}

#endif

/* `cal`: this image has no calibration; it takes the words the stock firmware does and does
 * nothing with them, so software that switches the correction on and off keeps working. */
static void cmd_cal(int argc, char **argv)
{
    static const char *const words[] = {"load", "open", "short", "thru", "done", "reset", "on", "off"};
    if (argc == 0) return;  /* nothing calibrated */
    for (size_t i = 0; i < sizeof words / sizeof *words; i++) {
        if (strcmp(argv[0], words[i]) == 0) return;
    }
    out_line("usage: cal [load|open|short|thru|done|reset|on|off]");
}

#if IMAGE >= 2
static void cmd_vbat(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    out_u32(engine_battery_mv());
    out_line(" mV");
}

static void print_ratio(const char *name, struct cplx v)
{
    out_str(name);
    out_fixed(v.re, 6);
    out_char(' ');
    out_fixed(v.im, 6);
    out_str("  |");
    out_fixed(sqrt(v.re * v.re + v.im * v.im), 6);
    out_line("|");
}

static void cmd_ratios(int argc, char **argv)
{
    uint32_t f;
    if (argc != 1 || !number(argv[0], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &f)) {
        out_line("usage: ratios {frequency(Hz)}");
        return;
    }
    struct reading r;
    if (engine_measure(f, true, &r) != 0) {
        out_line("measurement failed");
        return;
    }
    print_ratio("A1/A2 ", cdiv(r.a1, r.a2));
    print_ratio("A3/A2 ", cdiv(r.a3, r.a2));
    print_ratio("A4/A2 ", cdiv(r.a4, r.a2));
    struct cplx s11, s21;
    raw_s(&r, &s11, &s21);
    print_ratio("S11   ", s11);
    print_ratio("S21   ", s21);
    out_str("|A2|   ");
    out_fixed(sqrt(r.a2.re * r.a2.re + r.a2.im * r.a2.im), 0);
    out_crlf();
    out_str("gain   band ");
    out_u32(r.gain_band);
    out_str(", port 2 ");
    out_u32(r.gain_used);
    out_line(r.clipped ? ", clipped" : "");
}

static void cmd_gains(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    double g[4];
    if (engine_gains(g, true) != 0) {
        out_line("gain measurement failed");
        return;
    }
    for (int i = 0; i < 4; i++) {
        out_str("gain ");
        out_u32((uint32_t)i);
        out_str(": |A2| ");
        out_fixed(g[i], 0);
        out_str("  ");
        out_fixed(g[1] > 0 ? 20 * log10(g[i] / g[1]) : 0, 2);
        out_line(" dB from step 1");
    }
}

static void cmd_ifsign(int argc, char **argv)
{
    if (argc == 1 && (strcmp(argv[0], "1") == 0 || strcmp(argv[0], "-1") == 0)) {
        detector_init(argv[0][0] == '-' ? -1 : 1);
        return;
    }
    out_str("usage: ifsign [1|-1], now ");
    out_i32(detector_sign());
    out_crlf();
}

#endif

const struct shell_cmd commands[] = {
    {"help", "lists all the registered commands", cmd_help},
    {"version", "usage: Show firmware version", cmd_version},
    {"info", "usage: firmware and board info", cmd_info},
    {"SN", "usage: MCU unique ID", cmd_sn},
    {"LCD_ID", "usage: LCD ID", cmd_lcd_id},
    {"resolution", "usage: LCD resolution", cmd_resolution},
    {"lcd", "usage: lcd regs|id|rd|reg|cmd|data|bcr|btr|bwtr|reset|init|fill|text|pix (display bring-up)", cmd_lcd},
    {"pwm", "usage: pwm {0.0-1.0}", cmd_pwm},
    {"sweep", "usage: sweep [start(Hz)] [stop(Hz)] [points]", cmd_sweep},
    {"cal", "usage: cal [load|open|short|thru|done|reset|on|off] (no calibration in this image)", cmd_cal},
#if IMAGE >= 2
    {"frequencies", "usage: frequencies", cmd_frequencies},
    {"scan", "usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]", cmd_scan},
    {"vbat", "usage: show battery level", cmd_vbat},
    {"ratios", "usage: ratios {frequency(Hz)}: the receiver states as ratios", cmd_ratios},
    {"gains", "usage: gains: measure the four gain steps at 2.6 GHz", cmd_gains},
    {"ifsign", "usage: ifsign [1|-1]: direction of the detector's rotation", cmd_ifsign},
#endif
    {NULL, NULL, NULL},
};
