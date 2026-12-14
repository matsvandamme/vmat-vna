#include "commands.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "calibration.h"
#include "detector.h"
#include "engine.h"
#include "out.h"
#include "version.h"
#if IMAGE >= 4
#include "flash_window.h"
#include "storage.h"
#endif
#if IMAGE >= 5
#include "drive.h"
#include "files.h"
#include "plot.h"
#include "storage.h"
#include "ui.h"
#endif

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
    /* Why it last started, and what ended the run before (a fault, a stall the watchdog ended). */
    out_str("Reset:        ");
    out_line(engine_reset_cause());
    char why[320];
    if (engine_last_end(why, sizeof why)) {
        out_str("Last run:     ");
        out_line(why);
    }
    engine_usb_report(why, sizeof why);
    out_str("USB:          ");
    out_line(why);
#if IMAGE >= 4
    /* Which chip: the core's ID register and the flash size it reports (the writer refuses
     * anything but 512 KB). */
    out_str("MCU:          IDCODE 0x");
    out_hex(engine_mcu_idcode(), 8);
    out_str(", flash ");
    out_u32(engine_flash_size_kb());
    out_line(" KB");
#endif
}

/* `diag fault|stall`: tests the watchdog on the bench. Either restarts the analyser, and `info`
 * then says how the run ended. */
static void cmd_diag(int argc, char **argv)
{
    if (argc == 1 && strcmp(argv[0], "fault") == 0) {
        out_line("diag: a fault now; the analyser restarts and `info` says where");
        engine_diag(0);
    } else if (argc == 1 && strcmp(argv[0], "stall") == 0) {
        out_line("diag: stalling; the watchdog restarts the analyser in 8 s");
        engine_diag(1);
    } else {
        out_line("usage: diag fault|stall");
    }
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
    if (n < SWEEP_MIN_POINTS || n > SWEEP_MAX_POINTS) {
        out_line("sweep points exceeds range 11 - 301");
        return;
    }
    sweep_set(a, b, (uint16_t)n);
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

/* `scan` output mask: the stock bits, and one more for raw readings whatever the calibration. */
#define MASK_FREQ 1
#define MASK_S11 2
#define MASK_S21 4
#define MASK_RAW 16

static void print_pair(struct cplx v)
{
    out_fixed(v.re, 6);
    out_char(' ');
    out_fixed(v.im, 6);
    out_char(' ');
}

static void cmd_scan(int argc, char **argv)
{
    uint32_t a, b, n = sweep_now.points, mask = 0;
    if (argc < 2 || !number(argv[0], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &a) || !number(argv[1], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &b) ||
        (argc > 2 && !number(argv[2], 1, 100000, &n)) || (argc > 3 && !number(argv[3], 0, 255, &mask))) {
        out_line("usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]");
        return;
    }
    if (n < SWEEP_MIN_POINTS || n > SWEEP_MAX_POINTS) {
        out_line("sweep points exceeds range 11 - 301");
        return;
    }
    if (b < a) {
        uint32_t t = a;
        a = b;
        b = t;
    }
    sweep_set(a, b, (uint16_t)n);
#if IMAGE >= 5
    ui_host_measured++;  /* a sweep the analyser makes by itself starts again after this */
#endif
    bool print = (mask & (MASK_FREQ | MASK_S11 | MASK_S21)) != 0;
    /* S21 when it is printed, or when nothing is: then the result is read with `data`. */
    bool with_s21 = (mask & MASK_S21) || !print;
    bool raw = (mask & MASK_RAW) || !cal_is_on();
    for (uint16_t i = 0; i < n; i++) {
        /* A Ctrl-C from the host stops it between points: the points so far, then this line. So
         * does the analyser's middle button, which is all it reads meanwhile. */
#if IMAGE >= 5
        if (engine_stop_requested() || ui_host_busy(i, (uint16_t)n)) {
#else
        if (engine_stop_requested()) {
#endif
            out_line("scan: stopped");
            return;
        }
        uint32_t f = sweep_frequency(a, b, (uint16_t)n, i);
        struct cplx s11 = {0, 0}, s21 = {0, 0};
        if (sweep_measure(f, with_s21, &s11, &s21) == 0 && !raw)
            cal_correct(f, s11, s21, &s11, &s21);  /* zeros outside the calibrated range */
        sweep_store(i, (uint16_t)n, s11, s21);
        if (!print) continue;
        if (mask & MASK_FREQ) {
            out_u32(f);
            out_char(' ');
        }
        if (mask & MASK_S11) print_pair(s11);
        if (mask & MASK_S21) print_pair(s21);
        out_crlf();
    }
#if IMAGE >= 5
    /* A whole scan is shown on the screen (a stopped one isn't). */
    plot_sweep(raw);
#endif
}

static void cmd_data(int argc, char **argv)
{
    uint32_t array = 0;
    if (argc > 1 || (argc == 1 && !number(argv[0], 0, 6, &array))) {
        out_line("usage: data [array]");
        return;
    }
    struct cplx v;
    uint16_t n = sweep_data((int)array, 0, &v);
    for (uint16_t i = 0; i < n; i++) {
        sweep_data((int)array, i, &v);
        out_fixed(v.re, 6);
        out_char(' ');
        out_fixed(v.im, 6);
        out_crlf();
    }
}

#endif

#if IMAGE >= 3
/* `avg [1-16]`: how many times each point is measured and averaged, for `scan` and the calibration
 * steps. Without a number it prints the setting. Each step multiplies the time a sweep takes. */
static void cmd_avg(int argc, char **argv)
{
    uint32_t n;
    if (argc == 0) {
        out_u32(sweep_averaging());
        out_crlf();
        return;
    }
    if (argc != 1 || !number(argv[0], 1, SWEEP_MAX_AVERAGING, &n)) {
        out_line("usage: avg [1-16]");
        return;
    }
    sweep_set_averaging((uint8_t)n);
}

/* `cal`: the stock words, but each step measures its standard over the current sweep (the stock
 * firmware copies the last scan instead), and the result lives in RAM until power-off. */
static void cmd_cal(int argc, char **argv)
{
    if (argc == 0) {
        /* What has been taken, in the stock order, then "cal'ed" once it is worked out. */
        static const enum cal_standard order[] = {CAL_LOAD, CAL_OPEN, CAL_SHORT, CAL_THRU, CAL_ISOLN};
        bool any = false;
        for (size_t i = 0; i < sizeof order / sizeof *order; i++) {
            if (!(cal_taken() & (1u << order[i]))) continue;
            if (any) out_char(' ');
            out_str(cal_words[order[i]]);
            any = true;
        }
        if (cal_is_done()) out_str(any ? " cal'ed" : "cal'ed");
        if (any || cal_is_done()) out_crlf();
        return;
    }
    if (argc == 1) {
        for (int k = 0; k < CAL_STANDARDS; k++) {
            if (strcmp(argv[0], cal_words[k]) == 0) {
#if IMAGE >= 5
                ui_host_measured++;
#endif
                int r = cal_take((enum cal_standard)k);
                if (r == -2) out_line("cal: stopped");
                else if (r != 0) out_line("cal: the receiver failed");
                return;
            }
        }
        if (strcmp(argv[0], "done") == 0) {
            const char *why = cal_done();
            if (why) out_line(why);
            return;
        }
        if (strcmp(argv[0], "reset") == 0) {
            cal_reset();
            return;
        }
        if (strcmp(argv[0], "on") == 0 || strcmp(argv[0], "off") == 0) {
            cal_enable(argv[0][1] == 'n');
            return;
        }
    }
    out_line("usage: cal [load|open|short|thru|isoln|done|reset|on|off]");
}

#if IMAGE >= 4
/* A slot number: 0 to 6 only (the stock firmware reads a word that isn't a number as slot 0). */
static bool slot_arg(int argc, char **argv, const char *usage, int *slot)
{
    uint32_t n;
    if (argc != 1 || !number(argv[0], 0, STORAGE_SLOTS - 1, &n)) {
        out_line(usage);
        return false;
    }
    *slot = (int)n;
    return true;
}

/* `save {0-6}`: the calibration in use into a slot of internal flash. Nothing printed when it
 * worked, as in the stock firmware; a line starting "save:" when not. */
static void cmd_save(int argc, char **argv)
{
    int slot;
    if (!slot_arg(argc, argv, "usage: save {id}", &slot)) return;
    const char *why = storage_save(slot);
    if (why) {
        out_str("save: ");
        out_line(why);
    }
}

/* `recall {0-6}`: a slot's calibration and its sweep, switched on. An empty slot (or one the stock
 * firmware wrote) changes nothing and prints nothing, as in the stock firmware. */
static void cmd_recall(int argc, char **argv)
{
    int slot;
    if (!slot_arg(argc, argv, "usage: recall {id}", &slot)) return;
    const char *why;
    if (storage_recall(slot, &why) < 0) {
        out_str("recall: ");
        out_line(why);
    }
}

/* `flash test`: erases, writes and reads back the last page of flash, which no slot uses, then
 * erases it again. The first thing to run on a new unit, before any `save`. */
static void cmd_flash(int argc, char **argv)
{
    if (argc != 1 || strcmp(argv[0], "test") != 0) {
        out_line("usage: flash test");
        return;
    }
    static uint8_t pattern[FLASH_PAGE];
    for (uint32_t i = 0; i < FLASH_PAGE; i++) pattern[i] = (uint8_t)(i * 7 + 0x5A);
    const char *why = engine_flash_write_page(FLASH_TEST_PAGE, pattern);
    const uint8_t *back = engine_flash_map(FLASH_TEST_PAGE);
    if (!why && (!back || memcmp(back, pattern, FLASH_PAGE) != 0)) why = "the page didn't read back as written";
    for (uint32_t i = 0; i < FLASH_PAGE; i++) pattern[i] = 0xFF;
    const char *erase = engine_flash_write_page(FLASH_TEST_PAGE, pattern);
    if (why || erase) {
        out_str("flash test: ");
        out_line(why ? why : erase);
        return;
    }
    out_line("flash test: ok, page 0x0807F800 erased, written, read back and erased again");
}
#else
/* No storage in this image: the calibration is kept until power-off. Both say so, in a line that
 * starts with the command's name, which VMAT VNA and vna.py report as a refusal. */
static void cmd_save(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    out_line("save: this firmware keeps its calibration in RAM until power-off; nothing was saved");
}

static void cmd_recall(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    out_line("recall: this firmware has no saved calibrations");
}
#endif
#else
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
#endif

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
    print_ratio("A1/A2 ", c_div(r.a1, r.a2));
    print_ratio("A3/A2 ", c_div(r.a3, r.a2));
    print_ratio("A4/A2 ", c_div(r.a4, r.a2));
    struct cplx s11, s21;
    sweep_raw(&r, &s11, &s21);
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
        out_fixed(g[i] / 1e6, 3);  /* in millions: the number printer stops at 4e9 */
        out_str(" M  ");
        out_fixed(g[1] > 0 ? 20 * log10(g[i] / g[1]) : 0, 2);
        out_line(" dB from step 1");
    }
}

/* `settle [us]`: the receiver's settling waits (after a change of frequency, before port 2), 100 to
 * 5000 microseconds; without a number it prints them. For measuring how short they may be. */
static void cmd_settle(int argc, char **argv)
{
    uint32_t us;
    if (argc == 1 && number(argv[0], 100, 5000, &us)) {
        engine_settle_us(us);
        return;
    }
    if (argc != 0) {
        out_line("usage: settle [100-5000] (microseconds)");
        return;
    }
    out_u32(engine_settle_us(0));
    out_crlf();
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

#if IMAGE >= 5
/* `view [sweep|smith]`: what the screen shows the sweep as (the middle button steps through
 * them too); without a word it prints the view. */
static void cmd_view(int argc, char **argv)
{
    if (argc == 0) {
        out_line(plot_view_names[plot_view()]);
        return;
    }
    for (int v = 0; argc == 1 && v < PLOT_VIEWS; v++) {
        if (strcmp(argv[0], plot_view_names[v]) == 0) {
            plot_set_view((enum plot_view)v);
            return;
        }
    }
    out_line("usage: view [sweep|smith]");
}

/* `pause` and `resume`, as in the stock firmware: the analyser stops or starts sweeping by itself
 * (which it does when no host has sent anything for UI_IDLE_MS). */
static void cmd_pause(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    ui_set_running(false);
}

static void cmd_resume(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    ui_set_running(true);
}

/* `touch`: the touch calibration's coefficients (or none) and the last touch; `touch cal` puts the
 * calibration on the screen. */
static void cmd_touch(int argc, char **argv)
{
    if (argc == 1 && strcmp(argv[0], "cal") == 0) {
        ui_start_touch_calibration();
        return;
    }
    if (argc != 0) {
        out_line("usage: touch [cal]");
        return;
    }
    int32_t a[6];
    if (ui_touch_calibrated(a)) {
        out_str("calibrated");
        for (int i = 0; i < 6; i++) {
            out_char(' ');
            out_i32(a[i]);
        }
        out_crlf();
    } else {
        out_line("not calibrated");
    }
    struct ui_touch t = ui_last_touch();
    out_str(t.down ? "down raw " : "up, last raw ");
    out_u32(t.rx);
    out_char(' ');
    out_u32(t.ry);
    out_str(" at ");
    out_i32(t.x);
    out_char(' ');
    out_i32(t.y);
    out_crlf();
}

/* `traces [top] [bottom]`: what the sweep view's two plots show (s11db, swr, s11phase, r, x, s21db,
 * s21phase, delay, z, zphase, q, l, c, g, b, mismatch, power); without words it prints them. */
static void cmd_traces(int argc, char **argv)
{
    for (int slot = 0; slot < argc && slot < 2; slot++) {
        int f = 0;
        while (f < PLOT_FORMATS && strcmp(argv[slot], plot_format_names[f]) != 0) f++;
        if (f == PLOT_FORMATS || argc > 2) {
            out_str("usage: traces [");
            for (int k = 0; k < PLOT_FORMATS; k++) {
                if (k) out_char('|');
                out_str(plot_format_names[k]);
            }
            out_line("] [the same, for the lower plot]");
            return;
        }
    }
    for (int slot = 0; slot < argc; slot++) {
        int f = 0;
        while (strcmp(argv[slot], plot_format_names[f]) != 0) f++;
        plot_set_format(slot, (enum plot_format)f);
    }
    if (argc == 0) {
        out_str(plot_format_names[plot_format(0)]);
        out_char(' ');
        out_line(plot_format_names[plot_format(1)]);
    }
}

/* `smith [layer on|off ...]`: the Smith chart's layers (halves, r, x, g, b, swr, rl, q); without
 * words it prints those that are on. */
static void cmd_smith(int argc, char **argv)
{
    uint8_t l = plot_smith_layers();
    if (argc % 2) goto usage;
    for (int i = 0; i < argc; i += 2) {
        int k = 0;
        while (k < PLOT_LAYERS && strcmp(argv[i], plot_layer_names[k]) != 0) k++;
        bool on = strcmp(argv[i + 1], "on") == 0;
        if (k == PLOT_LAYERS || (!on && strcmp(argv[i + 1], "off") != 0)) goto usage;
        l = (uint8_t)(on ? l | (1u << k) : l & ~(1u << k));
    }
    if (argc) {
        plot_set_smith_layers(l);
        return;
    }
    bool any = false;
    for (int k = 0; k < PLOT_LAYERS; k++) {
        if (!((l >> k) & 1)) continue;
        if (any) out_char(' ');
        out_str(plot_layer_names[k]);
        any = true;
    }
    out_line(any ? "" : "none");
    return;
usage:
    out_line("usage: smith [halves|r|x|g|b|swr|rl|q on|off] ...");
}

/* `marker`: each marker that is on, as "n index frequency" (the point on the sweep shown, -1 when
 * outside it). `marker n` makes it the active one; `marker n on|off`, `marker n {index}` puts it on
 * that point, `marker n swr|peak|dip` makes it follow the lowest SWR, the highest or the lowest
 * |S21|. */
static void cmd_marker(int argc, char **argv)
{
    uint32_t n, index;
    bool on;
    enum plot_marker_mode mode;
    uint32_t hz;
    int at;
    if (argc == 0) {
        for (int k = 0; k < PLOT_MARKERS; k++) {
            plot_marker(k, &on, &mode, &hz, &at);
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
    if (argc == 3 && strcmp(argv[1], "freq") == 0 && number(argv[0], 1, PLOT_MARKERS, &n) &&
        number(argv[2], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &hz)) {
        /* Exactly on that frequency, read between points where it falls between. */
        plot_marker_set((int)n - 1, true, PLOT_MARK_FIXED, hz);
        return;
    }
    if (argc > 2 || !number(argv[0], 1, PLOT_MARKERS, &n)) {
        out_line("usage: marker [1-4] [on|off|swr|peak|dip|{index}|freq {Hz}]");
        return;
    }
    int k = (int)n - 1;
    plot_marker(k, &on, &mode, &hz, &at);
    if (argc == 2 && strcmp(argv[1], "value") == 0) {
        /* "frequency re im": the reflection at the marker, read between points where it falls between. */
        double f;
        struct cplx g;
        if (!plot_marker_value(k, &f, &g)) {
            out_line("marker: off, or outside the sweep shown");
            return;
        }
        out_u32((uint32_t)(f + 0.5));
        out_char(' ');
        out_fixed(g.re, 6);
        out_char(' ');
        out_fixed(g.im, 6);
        out_crlf();
        return;
    }
    if (argc == 1 || strcmp(argv[1], "on") == 0) {
        plot_marker_select(k);
    } else if (strcmp(argv[1], "off") == 0) {
        plot_marker_set(k, false, mode, hz);
    } else if (strcmp(argv[1], "swr") == 0 || strcmp(argv[1], "peak") == 0 || strcmp(argv[1], "dip") == 0) {
        enum plot_marker_mode m = argv[1][0] == 's' ? PLOT_MARK_LOWEST_SWR : argv[1][0] == 'p' ? PLOT_MARK_PEAK_S21 : PLOT_MARK_DIP_S21;
        plot_marker_set(k, true, m, hz);
    } else if (number(argv[1], 0, SWEEP_MAX_POINTS * 8, &index)) {
        uint32_t start = sweep_now.start, stop = sweep_now.stop;
        uint16_t points = sweep_now.points;
        if (index >= points) {
            out_line("marker: the sweep hasn't that many points");
            return;
        }
        plot_marker_set(k, true, PLOT_MARK_FIXED, sweep_frequency(start, stop, points, (uint16_t)index));
    } else {
        out_line("usage: marker [1-4] [on|off|swr|peak|dip|{index}|freq {Hz}]");
    }
}

/* `trace`, in the stock firmware's words, on this firmware's two plots: trace 0 is the upper, 1 the
 * lower. `trace` lists them as "n format channel"; `trace n logmag|phase [channel]`, `trace n swr`,
 * `trace n channel 0|1` (S11 or S21), `trace n smith` (the Smith view). What the stock firmware has
 * and this one doesn't (traces 2 and 3, linear, delay, scale, refpos, off) is answered as such. */
static void cmd_trace(int argc, char **argv)
{
    static const char *const usage = "usage: trace [0|1|2|3|all] [logmag|phase|smith|linear|delay|swr|scale|refpos|channel|off] [{value}]";
    if (argc == 0) {
        for (int slot = 0; slot < 2; slot++) {
            enum plot_format f = plot_format(slot);
            out_u32((uint32_t)slot);
            out_str(f == PLOT_FORMAT_SWR ? " swr" : f == PLOT_FORMAT_S11PHASE || f == PLOT_FORMAT_S21PHASE ? " phase"
                    : f == PLOT_FORMAT_GROUP_DELAY ? " delay" : f == PLOT_FORMAT_S11DB || f == PLOT_FORMAT_S21DB ? " logmag"
                    : " ");
            if (f != PLOT_FORMAT_SWR && f != PLOT_FORMAT_S11PHASE && f != PLOT_FORMAT_S21PHASE && f != PLOT_FORMAT_GROUP_DELAY &&
                f != PLOT_FORMAT_S11DB && f != PLOT_FORMAT_S21DB)
                out_str(plot_format_names[f]);
            out_line(plot_format_uses_s21(f) ? " 1" : " 0");
        }
        return;
    }
    uint32_t t, ch;
    if (!number(argv[0], 0, 3, &t) || argc < 2) {
        out_line(usage);
        return;
    }
    if (t > 1) {
        out_line("trace: this firmware has two traces, 0 (the upper plot) and 1 (the lower)");
        return;
    }
    int slot = (int)t;
    enum plot_format f = plot_format(slot);
    bool s21 = plot_format_uses_s21(f);
    const char *w = argv[1];
    if (strcmp(w, "channel") == 0) {
        if (argc != 3 || !number(argv[2], 0, 1, &ch)) {
            out_line(usage);
            return;
        }
        s21 = ch == 1;
        bool phase = f == PLOT_FORMAT_S11PHASE || f == PLOT_FORMAT_S21PHASE;
        plot_set_format(slot, phase ? (s21 ? PLOT_FORMAT_S21PHASE : PLOT_FORMAT_S11PHASE) : (s21 ? PLOT_FORMAT_S21DB : PLOT_FORMAT_S11DB));
        return;
    }
    if (argc == 3) {
        if (!number(argv[2], 0, 1, &ch)) {
            out_line(usage);
            return;
        }
        s21 = ch == 1;
    }
    if (strcmp(w, "logmag") == 0) {
        plot_set_format(slot, s21 ? PLOT_FORMAT_S21DB : PLOT_FORMAT_S11DB);
        plot_set_view(PLOT_VIEW_SWEEP);
    } else if (strcmp(w, "phase") == 0) {
        plot_set_format(slot, s21 ? PLOT_FORMAT_S21PHASE : PLOT_FORMAT_S11PHASE);
        plot_set_view(PLOT_VIEW_SWEEP);
    } else if (strcmp(w, "swr") == 0) {
        plot_set_format(slot, PLOT_FORMAT_SWR);
        plot_set_view(PLOT_VIEW_SWEEP);
    } else if (strcmp(w, "smith") == 0) {
        plot_set_view(PLOT_VIEW_SMITH);
    } else if (strcmp(w, "delay") == 0) {
        /* The stock firmware's delay: S21's group delay. */
        plot_set_format(slot, PLOT_FORMAT_GROUP_DELAY);
        plot_set_view(PLOT_VIEW_SWEEP);
    } else if (!strcmp(w, "linear") || !strcmp(w, "scale") || !strcmp(w, "refpos") || !strcmp(w, "off")) {
        out_str("trace: ");
        out_str(w);
        out_line(" isn't shown by this firmware (formats: logmag, phase, swr, delay, smith; see traces)");
    } else {
        out_line(usage);
    }
}

/* `edelay [ps]`: the electrical delay the screen takes out of S11 and S21 (only the screen); without
 * a number it prints it. Picoseconds, within +-100 ns. */
static void cmd_edelay(int argc, char **argv)
{
    if (argc == 0) {
        out_i32(plot_edelay());
        out_crlf();
        return;
    }
    char *end;
    long ps = argc == 1 ? strtol(argv[0], &end, 10) : 0;
    if (argc != 1 || *end || ps > 100000 || ps < -100000) {
        out_line("usage: edelay {value} (picoseconds, -100000 to 100000)");
        return;
    }
    plot_set_edelay((int32_t)ps);
}

/* `saveconfig`: keeps the settings (view, plots, averaging, settling, electrical delay, and the touch
 * calibration) in this firmware's settings page, loaded at power-on. Nothing printed when it worked. */
static void cmd_saveconfig(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    const char *why = ui_save_settings();
    if (why) {
        out_str("saveconfig: ");
        out_line(why);
    }
}

/* `avgsweeps [1|2|4|8|16]`: the screen's running average over that many sweeps (only the screen);
 * without a number it prints it. */
static void cmd_avgsweeps(int argc, char **argv)
{
    uint32_t n;
    if (argc == 1 && number(argv[0], 1, 16, &n) && (n & (n - 1)) == 0) {
        plot_set_avg_sweeps((uint8_t)n);
        return;
    }
    if (argc != 0) {
        out_line("usage: avgsweeps [1|2|4|8|16]");
        return;
    }
    out_u32(plot_avg_sweeps());
    out_crlf();
}

/* `beep on|off`, as in the stock firmware: the click on each touch; without a word it prints it. */
static void cmd_beep(int argc, char **argv)
{
    if (argc == 1 && (strcmp(argv[0], "on") == 0 || strcmp(argv[0], "off") == 0)) {
        ui_set_beep(argv[0][1] == 'n');
        return;
    }
    if (argc == 0) {
        out_line(ui_beep() ? "on" : "off");
        return;
    }
    out_line("usage: beep on/off");
}

/* `cwfreq {Hz}`: one frequency, measured over and over (a sweep that starts and stops there). */
static void cmd_cwfreq(int argc, char **argv)
{
    uint32_t f;
    if (argc != 1 || !number(argv[0], ENGINE_MIN_HZ, ENGINE_MAX_HZ, &f)) {
        out_line("usage: cwfreq {frequency(Hz)}");
        return;
    }
    sweep_set(f, f, sweep_now.points);
}

/* `drive`: the SPI flash's FAT volume (the bootloader's drive): the chip's ID, the
 * layout, and the root directory as "name size". `drive read {sector} {count}`: count sectors (1 to
 * 2048) as raw bytes, framed as `capture`: the echo and a line end, count x 512 bytes, the prompt. */
static void list_one(const char *name, uint32_t size, uint8_t attributes, uint16_t cluster, void *ctx)
{
    (void)cluster;
    (void)ctx;
    out_str(name);
    out_str(attributes & 0x10 ? " folder" : " ");
    if (!(attributes & 0x10)) out_u32(size);
    out_crlf();
}

static void cmd_drive(int argc, char **argv)
{
    uint32_t first, n;
    if (argc == 3 && strcmp(argv[0], "read") == 0 && number(argv[1], 0, 32767, &first) && number(argv[2], 1, 2048, &n)) {
        static uint8_t buf[512];
        for (uint32_t s = first; s < first + n; s++) {
            if (!engine_drive_read(s, buf)) memset(buf, 0xFF, sizeof buf);
            out_write((const char *)buf, sizeof buf);
        }
        return;
    }
    if (argc != 0) {
        out_line("usage: drive [read {sector} {count}]");
        return;
    }
    out_str("id ");
    out_hex(engine_drive_id(), 4);
    out_crlf();
    struct drive_info d;
    const char *why = drive_info(&d);
    if (why) {
        out_str("drive: ");
        out_line(why);
        return;
    }
    out_str("fat");
    out_u32(d.fat_bits);
    out_str(", ");
    out_u32(d.sectors);
    out_str(" sectors, ");
    out_u32(d.per_cluster);
    out_str(" a cluster, ");
    out_u32(d.clusters);
    out_str(" clusters, ");
    out_u32(d.fats);
    out_str(" FATs of ");
    out_u32(d.fat_sectors);
    out_str(", root at ");
    out_u32(d.root_sector);
    out_str(" (");
    out_u32(d.root_entries);
    out_str(" entries), data at ");
    out_u32(d.data_sector);
    out_crlf();
    drive_list(list_one, 0);
}

/* `files`: the plain files in the drive's root as "NAME size", then "free {bytes}": what saved
 * sweeps can still take (what is kept free for updates left out). `file read NAME`: its bytes,
 * framed as `capture` (the echo, exactly its size in bytes, the prompt); the size is the one
 * `files` gave. `file delete NAME`: one this firmware wrote. `file save`: the sweep on the screen as
 * the next SWEEPnnn.S1P or .S2P, and its name. A refusal is "file ...: why". */
static void list_plain(const char *name, uint32_t size, uint8_t attributes, uint16_t cluster, void *ctx)
{
    (void)cluster;
    (void)ctx;
    if (attributes & 0x1E) return;  /* hidden, system, label, folder */
    out_str(name);
    out_char(' ');
    out_u32(size);
    out_crlf();
}

static void cmd_files(int argc, char **argv)
{
    (void)argv;
    if (argc != 0) {
        out_line("usage: files");
        return;
    }
    if (drive_list(list_plain, 0) < 0) {
        out_line("files: the drive can't be read");
        return;
    }
    int32_t room = drive_free_bytes();
    out_str("free ");
    out_u32(room > (int32_t)FILES_KEEP_FREE ? (uint32_t)room - FILES_KEEP_FREE : 0);
    out_crlf();
}

static void file_out(const uint8_t *p, uint32_t n) { out_write((const char *)p, n); }

static void cmd_file(int argc, char **argv)
{
    const char *why = 0;
    if (argc == 2 && strcmp(argv[0], "read") == 0) {
        if (drive_read_file(argv[1], file_out) < 0) out_line("file read: no such file");
        return;
    }
    if (argc == 2 && strcmp(argv[0], "delete") == 0) {
        /* Itself it may go (its entry goes first); nothing else while it waits. */
        char want[13];
        size_t k = 0;
        for (; argv[1][k] && k < 12; k++) want[k] = (char)(argv[1][k] >= 'a' && argv[1][k] <= 'z' ? argv[1][k] - 32 : argv[1][k]);
        want[k] = 0;
        why = strcmp(want, "UPDATE.BIN") != 0 && drive_has("UPDATE.BIN") ? FILES_UPDATE_WAITING : drive_delete(argv[1]);
    } else if (argc == 1 && strcmp(argv[0], "save") == 0) {
        char name[13];
        why = files_save_sweep(name);
        if (!why) out_line(name);
    } else {
        out_line("usage: file read|delete {NAME} | file save");
        return;
    }
    if (why) {
        out_str("file ");
        out_str(argv[0]);
        out_str(": ");
        out_line(why);
    }
}

/* `update {size} {crc32}`: a new firmware for the bootloader, written as update.bin on its drive;
 * it takes it at the next start (`restart`). size bytes follow in pieces of UPDATE_PIECE: the
 * analyser answers "ready" once it has checked what it can, then "ok" after each piece, so the host
 * never sends more than the receive buffer holds; the CRC-32 is storage_crc32's, in hex. Before a
 * byte goes to the drive: the size (1 KB up to the stock firmware's limit), and in the first piece
 * the stack pointer inside RAM and the reset vector inside the image, as tools/check_image.py does.
 * No byte for UPDATE_WAIT_MS ends it. A refusal is "update: why"; the end, "update: written". */
#define UPDATE_PIECE 256u
#define UPDATE_MAX 229376u
#define UPDATE_WAIT_MS 3000u

static const char *update_receive(uint8_t *buf, uint32_t n)
{
    uint32_t last = engine_millis();
    for (uint32_t got = 0; got < n;) {
        int c = engine_getc();
        if (c >= 0) {
            buf[got++] = (uint8_t)c;
            last = engine_millis();
        } else if (engine_millis() - last > UPDATE_WAIT_MS) {
            return "the bytes stopped coming";
        }
    }
    return 0;
}

static void cmd_update(int argc, char **argv)
{
    uint32_t size, crc;
    char *end = 0;
    if (argc != 2 || !number(argv[0], 1024, UPDATE_MAX, &size) || !*argv[1] ||
        (crc = (uint32_t)strtoul(argv[1], &end, 16), *end)) {
        out_line("usage: update {size, 1024 to 229376} {crc32, hex}");
        return;
    }
    const char *why = drive_create_begin("UPDATE.BIN", size, 0);
    if (why) {
        out_str("update: ");
        out_line(why);
        return;
    }
    out_line("ready");
    ui_updating(0, size);
    static uint8_t piece[UPDATE_PIECE];
    for (uint32_t done = 0; done < size && !why; done += UPDATE_PIECE) {
        uint32_t n = size - done < UPDATE_PIECE ? size - done : UPDATE_PIECE;
        why = update_receive(piece, n);
        if (!why && done == 0) {
            uint32_t sp = (uint32_t)piece[0] | (uint32_t)piece[1] << 8 | (uint32_t)piece[2] << 16 | (uint32_t)piece[3] << 24;
            uint32_t pc = (uint32_t)piece[4] | (uint32_t)piece[5] << 8 | (uint32_t)piece[6] << 16 | (uint32_t)piece[7] << 24;
            if (sp < 0x20000400u || sp > 0x20010000u) why = "not a firmware for this analyser (its stack isn't in RAM)";
            else if (!(pc & 1) || pc < 0x08010000u || pc >= 0x08010000u + size) why = "not a firmware for this analyser (its start isn't inside it)";
        }
        if (!why) why = drive_create_write(piece, n);
        if (!why) {
            out_line("ok");
            ui_updating(done + n, size);
        }
    }
    if (!why) why = drive_create_finish(crc);
    ui_update_ended(why);
    if (why) {
        drive_create_abandon();
        out_str("update: ");
        out_line(why);
        return;
    }
    out_line("update: written; `restart` installs it");
}

/* `restart`: the analyser starts again, through the bootloader (which installs update.bin). */
static void cmd_restart(int argc, char **argv)
{
    (void)argv;
    if (argc != 0) {
        out_line("usage: restart");
        return;
    }
    out_line("restarting");
    engine_restart();
}

/* `drawtime`: how long the last whole drawing of the screen took, and where: "total_ms prep scales
 * header columns_a columns_b text" (the stages in microseconds). */
static void cmd_drawtime(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    uint32_t us[6];
    plot_draw_times(us);
    uint32_t total = 0;
    for (int k = 0; k < 6; k++) total += us[k];
    out_u32(total / 1000);
    for (int k = 0; k < 6; k++) {
        out_char(' ');
        out_u32(us[k]);
    }
    out_crlf();
}

/* `capture`: the screen, as the stock firmware sends it (docs/device-protocol.md, Screenshot). */
static void cmd_capture(int argc, char **argv)
{
    (void)argc;
    (void)argv;
    plot_flush();  /* the latest sweep, drawn whole */
    engine_screen_capture();
}
#endif

const struct shell_cmd commands[] = {
    {"help", "lists all the registered commands", cmd_help},
    {"version", "usage: Show firmware version", cmd_version},
    {"info", "usage: firmware and board info", cmd_info},
    {"diag", "usage: diag fault|stall: test the watchdog (either restarts the analyser)", cmd_diag},
    {"SN", "usage: MCU unique ID", cmd_sn},
    {"LCD_ID", "usage: LCD ID", cmd_lcd_id},
    {"resolution", "usage: LCD resolution", cmd_resolution},
    {"lcd", "usage: lcd regs|id|rd|reg|cmd|data|bcr|btr|bwtr|reset|init|fill|text|pix (display bring-up)", cmd_lcd},
    {"pwm", "usage: pwm {0.0-1.0}", cmd_pwm},
    {"sweep", "usage: sweep [start(Hz)] [stop(Hz)] [points]", cmd_sweep},
#if IMAGE >= 3
#if IMAGE >= 4
    {"cal", "usage: cal [load|open|short|thru|isoln|done|reset|on|off]", cmd_cal},
#else
    {"cal", "usage: cal [load|open|short|thru|isoln|done|reset|on|off] (kept in RAM)", cmd_cal},
#endif
#else
    {"cal", "usage: cal [load|open|short|thru|done|reset|on|off] (no calibration in this image)", cmd_cal},
#endif
#if IMAGE >= 2
    {"frequencies", "usage: frequencies", cmd_frequencies},
    {"scan", "usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]", cmd_scan},
    {"vbat", "usage: show battery level", cmd_vbat},
    {"ratios", "usage: ratios {frequency(Hz)}: the receiver states as ratios", cmd_ratios},
    {"gains", "usage: gains: measure the four gain steps at 2.6 GHz", cmd_gains},
    {"ifsign", "usage: ifsign [1|-1]: direction of the detector's rotation", cmd_ifsign},
    {"settle", "usage: settle [100-5000]: the receiver's settling waits, microseconds", cmd_settle},
    {"data", "usage: data [array]", cmd_data},
#endif
#if IMAGE >= 3
    {"avg", "usage: avg [1-16]: measurements averaged per point", cmd_avg},
#endif
#if IMAGE >= 5
    {"capture", "usage: capture", cmd_capture},
    {"drawtime", "usage: drawtime: the last drawing's time, ms, then each stage's in us", cmd_drawtime},
    {"drive", "usage: drive [read {sector} {count}]: the SPI flash's FAT volume", cmd_drive},
    {"update", "usage: update {size} {crc32}: a new firmware, written as update.bin on the drive", cmd_update},
    {"files", "usage: files: the files on the drive, and the room left", cmd_files},
    {"file", "usage: file read|delete {NAME} | file save: a file on the drive", cmd_file},
    {"restart", "usage: restart: start again through the bootloader (it installs update.bin)", cmd_restart},
    {"view", "usage: view [sweep|smith]: what the screen shows", cmd_view},
    {"traces", "usage: traces [top] [bottom]: the sweep view's two plots", cmd_traces},
    {"smith", "usage: smith [layer on|off] ...: the Smith chart's layers", cmd_smith},
    {"marker", "usage: marker [1-4] [on|off|swr|peak|dip|{index}|freq {Hz}]", cmd_marker},
    {"trace", "usage: trace [0|1] [logmag|phase|smith|swr|channel] [{value}]", cmd_trace},
    {"cwfreq", "usage: cwfreq {frequency(Hz)}", cmd_cwfreq},
    {"beep", "usage: beep on/off", cmd_beep},
    {"avgsweeps", "usage: avgsweeps [1|2|4|8|16]: the screen's average over sweeps", cmd_avgsweeps},
    {"edelay", "usage: edelay {value} (picoseconds)", cmd_edelay},
    {"saveconfig", "usage: saveconfig: keep the settings for the next power-on", cmd_saveconfig},
    {"pause", "usage: pause: stop sweeping by itself", cmd_pause},
    {"resume", "usage: resume: sweep by itself when no host is talking", cmd_resume},
    {"touch", "usage: touch [cal]: the touch calibration and the last touch", cmd_touch},
#endif
#if IMAGE >= 4
    {"save", "usage: save {id}", cmd_save},
    {"recall", "usage: recall {id}", cmd_recall},
    {"flash", "usage: flash test", cmd_flash},
#elif IMAGE == 3
    {"save", "usage: save {id} (no storage in this image)", cmd_save},
    {"recall", "usage: recall {id} (no storage in this image)", cmd_recall},
#endif
    {NULL, NULL, NULL},
};
