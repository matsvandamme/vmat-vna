/* The NanoVNA-H's menu (image 5), as the F V2's open firmware has it (src/common/ui.c), laid out
 * for 320 x 240 with the 8 x 8 font: the same panels, buttons, keypad and calibration pages, so
 * the two analysers are used the same way. Not here, for want of the hardware: saving a sweep (the
 * H has no drive), the screen's brightness and sound. Added for the H: range presets, and the
 * touch calibration under More. */
#include "menu_h.h"

#ifndef IMAGE
#define IMAGE 5
#endif
#if IMAGE >= 5

#include <string.h>

#include "../common/out.h"
#include "commands_h.h"
#include "h_engine.h"
#include "plot_h.h"
#include "screen_h.h"
#include "settings_h.h"
#include "slots_h.h"
#include "touch_h.h"

#define RGB SCREEN_RGB
#define BG RGB(0, 0, 0)
#define WHITE RGB(240, 240, 240)
#define DIM RGB(150, 150, 150)
#define WARN RGB(255, 150, 60)
#define EDGE RGB(100, 100, 100)
#define FACE RGB(28, 28, 28)
#define CHOSEN RGB(40, 70, 130)
#define FOCUS RGB(255, 214, 10)

/* The panel: up to seven buttons, label above value, on the right; a tap beside it closes it. */
#define PANEL_X 212
#define PANEL_W 108
#define BUTTON_H 28
#define BUTTON_GAP 3
#define BUTTON_TOP 3
#define MAX_BUTTONS 7
#define MENU_IDLE_MS 30000

enum screen {
    SCREEN_NONE, SCREEN_MAIN, SCREEN_RANGE, SCREEN_POINTS, SCREEN_VIEW, SCREEN_FORMAT, SCREEN_FORMAT_LIST,
    SCREEN_LAYERS, SCREEN_MARKERS, SCREEN_SEARCH, SCREEN_AVG, SCREEN_CAL, SCREEN_CAL2, SCREEN_MORE, SCREEN_PRESETS,
    /* the whole-screen pages */
    SCREEN_KEYPAD, SCREEN_MEASURE, SCREEN_SLOTS, SCREEN_NOTE,
};
enum action {
    DO_OPEN, DO_RUN, DO_FIELD, DO_POINTS, DO_VIEW, DO_AVG, DO_STANDARD, DO_DONE, DO_RESET, DO_CORRECTION, DO_SLOTS,
    DO_SLOT_FORMAT, DO_FORMAT_GROUP, DO_FORMAT, DO_LAYERS, DO_MARKER, DO_MARKER_OFF, DO_MARKER_MODE, DO_MARKER_STEP,
    DO_KEEP, DO_PRESET, DO_TOUCH_CAL, DO_SWEEPS, DO_NOTHING,
    /* the whole-screen pages' */
    DO_KEY, DO_MEASURE, DO_CANCEL, DO_STOP, DO_SLOT, DO_OK,
};
enum field { FIELD_START, FIELD_STOP, FIELD_CENTRE, FIELD_SPAN, FIELD_MARKER, FIELD_CW, FIELD_DELAY };

/* Whatever can be tapped (or chosen by the jog switch) on the screen now. */
struct hit {
    uint16_t x, y, w, h;
    uint8_t action;
    uint32_t arg;
};
#define MAX_HITS 21
static struct hit hits[MAX_HITS];
static int nhits, focus;
static enum screen screen_now = SCREEN_NONE;
static uint32_t touched;
static int format_slot, format_group;

/* The ranges a press gives: the bands an antenna is tuned for, and all of the H's. */
static const struct {
    const char *name;
    uint32_t start, stop;
} presets[] = {
    {"868 MHz ISM", 818000000u, 918000000u}, {"433 MHz ISM", 383000000u, 483000000u},
    {"2 m band", 140000000u, 150000000u},    {"70 cm band", 420000000u, 450000000u},
    {"HF 1-30 MHz", 1000000u, 30000000u},    {"All", 50000u, 1500000000u},
};

static void text(int x, int y, const char *t, uint16_t fg, uint16_t bg, uint8_t scale)
{
    screen_h_text((uint16_t)(x < 0 ? 0 : x), (uint16_t)y, t, fg, bg, scale);
}

static void center(int y, const char *t, uint16_t fg, uint8_t scale)
{
    int w = 8 * scale * (int)strlen(t);
    if (w > H_SCREEN_W && scale > 1) w = 8 * (int)strlen(t), scale = 1;
    text((H_SCREEN_W - w) / 2, y, t, fg, BG, scale);
}

static void draw_button(const struct hit *b, const char *label, const char *value, bool chosen, bool focused)
{
    uint16_t face = chosen ? CHOSEN : FACE;
    h_screen_fill(b->x, b->y, b->w, b->h, focused ? FOCUS : EDGE);
    h_screen_fill((uint16_t)(b->x + 1), (uint16_t)(b->y + 1), (uint16_t)(b->w - 2), (uint16_t)(b->h - 2), face);
    if (value && value[0]) {
        text(b->x + 3, b->y + 4, label, DIM, face, 1);
        text(b->x + 3, b->y + b->h - 12, value, WHITE, face, 1);
    } else {
        int w = 8 * (int)strlen(label);
        text(b->w > w + 6 && b->w > 120 ? b->x + (b->w - w) / 2 : b->x + 3, b->y + (b->h - 8) / 2, label, WHITE, face, 1);
    }
}

/* ---- the panel ---- */

static struct {
    const char *label;
    char value[14];
    bool chosen;
} button[MAX_BUTTONS];

static void add(const char *label, uint8_t action, uint32_t arg, bool chosen)
{
    int i = nhits++;
    hits[i] = (struct hit){PANEL_X, (uint16_t)(BUTTON_TOP + i * (BUTTON_H + BUTTON_GAP)), PANEL_W, BUTTON_H, action, arg};
    button[i].label = label;
    button[i].value[0] = 0;
    button[i].chosen = chosen;
}

static void value_text(const char *s)
{
    char *v = button[nhits - 1].value;
    size_t n = strlen(s);
    if (n > sizeof button[0].value - 1) n = sizeof button[0].value - 1;
    memcpy(v, s, n);
    v[n] = 0;
}

static void value_u32(uint32_t n)
{
    char *v = button[nhits - 1].value;
    v[fmt_u32(v, n)] = 0;
}

static void value_mhz(uint32_t hz)
{
    char *v = button[nhits - 1].value;
    size_t k = fmt_fixed(v, hz / 1e6, 3);
    memcpy(v + k, " MHz", 5);
}

static void build(enum screen s)
{
    uint32_t start, stop;
    uint16_t points;
    commands_h_sweep(&start, &stop, &points);
    nhits = 0;
    switch (s) {
    case SCREEN_MAIN: {
        add("Range", DO_OPEN, SCREEN_RANGE, false);
        add("Points", DO_OPEN, SCREEN_POINTS, false);
        value_u32(points);
        add("Display", DO_OPEN, SCREEN_VIEW, false);
        value_text(screen_h_view() ? "Smith chart" : plot_h_format_labels[plot_h_format(0)]);
        add("Markers", DO_OPEN, SCREEN_MARKERS, false);
        add("Calibrate", DO_OPEN, SCREEN_CAL, false);
        int c = commands_h_cal_state();
        value_text(c > 0 ? "on" : c == 0 ? "off" : "none");
        add("Average", DO_OPEN, SCREEN_AVG, false);
        {
            /* "4 x 8": per point, and over sweeps when that is on. */
            char *v = button[nhits - 1].value;
            size_t k = fmt_u32(v, h_avg_blocks(0));
            if (commands_h_avg_sweeps() > 1) {
                memcpy(v + k, " x ", 3);
                k += 3;
                k += fmt_u32(v + k, commands_h_avg_sweeps());
            }
            v[k] = 0;
        }
        add("More", DO_OPEN, SCREEN_MORE, false);
        break;
    }
    case SCREEN_MORE:
        add(commands_h_paused() ? "Run" : "Pause", DO_RUN, 0, commands_h_paused());
        add("Presets", DO_OPEN, SCREEN_PRESETS, false);
        add("Touch cal", DO_TOUCH_CAL, 0, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    case SCREEN_PRESETS:
        for (unsigned k = 0; k < sizeof presets / sizeof presets[0]; k++)
            add(presets[k].name, DO_PRESET, k, start == presets[k].start && stop == presets[k].stop);
        add("Back", DO_OPEN, SCREEN_MORE, false);
        break;
    case SCREEN_MARKERS: {
        static const char *const names[] = {"Marker 1", "Marker 2", "Marker 3", "Marker 4"};
        for (int n = 0; n < PH_MARKERS; n++) {
            bool on;
            enum plot_h_mark mode;
            uint32_t hz;
            int index;
            plot_h_marker(n, &on, &mode, &hz, &index);
            add(names[n], DO_MARKER, (uint32_t)n, n == plot_h_marker_active());
            if (on) value_mhz(hz);
            else value_text("off");
        }
        add("Frequency", DO_FIELD, FIELD_MARKER, false);  /* the active marker, typed exactly */
        add("More", DO_OPEN, SCREEN_SEARCH, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    }
    case SCREEN_SEARCH: {
        bool on;
        enum plot_h_mark mode;
        uint32_t hz;
        int index;
        plot_h_marker(plot_h_marker_active(), &on, &mode, &hz, &index);
        add("Lowest SWR", DO_MARKER_MODE, PH_MARK_SWR, on && mode == PH_MARK_SWR);
        add("Highest |S21|", DO_MARKER_MODE, PH_MARK_PEAK, on && mode == PH_MARK_PEAK);
        add("Lowest |S21|", DO_MARKER_MODE, PH_MARK_DIP, on && mode == PH_MARK_DIP);
        add("<- a point", DO_MARKER_STEP, 0, false);
        add("a point ->", DO_MARKER_STEP, 1, false);
        add("Off", DO_MARKER_OFF, 0, false);
        add("Back", DO_OPEN, SCREEN_MARKERS, false);
        break;
    }
    case SCREEN_CAL: {
        /* The standards, chosen once taken over this sweep; Done chosen once worked out. */
        uint8_t t = commands_h_cal_taken();
        add("Open", DO_STANDARD, H_CAL_OPEN, t & (1u << H_CAL_OPEN));
        add("Short", DO_STANDARD, H_CAL_SHORT, t & (1u << H_CAL_SHORT));
        add("Load", DO_STANDARD, H_CAL_LOAD, t & (1u << H_CAL_LOAD));
        add("Through", DO_STANDARD, H_CAL_THRU, t & (1u << H_CAL_THRU));
        add("Done", DO_DONE, 0, commands_h_cal_state() >= 0);
        add("More", DO_OPEN, SCREEN_CAL2, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    }
    case SCREEN_CAL2:
        add("Isolation", DO_STANDARD, H_CAL_ISOLN, commands_h_cal_taken() & (1u << H_CAL_ISOLN));
        add("Save to slot", DO_SLOTS, 1, false);
        add("Load a slot", DO_SLOTS, 0, false);
        add("Correction", DO_CORRECTION, 0, false);
        value_text(commands_h_cal_state() > 0 ? "on" : "off");
        add("Reset", DO_RESET, 0, false);
        add("Back", DO_OPEN, SCREEN_CAL, false);
        break;
    case SCREEN_RANGE:
        add("Start", DO_FIELD, FIELD_START, false);
        value_mhz(start);
        add("Stop", DO_FIELD, FIELD_STOP, false);
        value_mhz(stop);
        add("Centre", DO_FIELD, FIELD_CENTRE, false);
        value_mhz(start + (stop - start) / 2);
        add("Span", DO_FIELD, FIELD_SPAN, false);
        value_mhz(stop - start);
        add("CW", DO_FIELD, FIELD_CW, start == stop);  /* one frequency, over and over */
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    case SCREEN_POINTS: {
        static const uint16_t choices[] = {11, 51, 101};
        static const char *const names[] = {"11", "51", "101"};
        for (int i = 0; i < 3; i++) add(names[i], DO_POINTS, choices[i], points == choices[i]);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    }
    case SCREEN_VIEW:
        add("View", DO_VIEW, 0, false);
        value_text(screen_h_view() ? "Smith chart" : "sweep");
        if (screen_h_view()) {
            /* The chart has its layers instead of the plots' formats; the second place stays
             * empty, so the buttons below don't move when the view changes. */
            add("Smith layers", DO_OPEN, SCREEN_LAYERS, false);
            add(NULL, DO_NOTHING, 0, false);
        } else {
            add("Top plot", DO_SLOT_FORMAT, 0, false);
            value_text(plot_h_format_labels[plot_h_format(0)]);
            add("Bottom plot", DO_SLOT_FORMAT, 1, false);
            value_text(plot_h_format_labels[plot_h_format(1)]);
        }
        add("Delay", DO_FIELD, FIELD_DELAY, commands_h_edelay() != 0);
        {
            int32_t ps = commands_h_edelay();
            char *v = button[nhits - 1].value;
            size_t k = 0;
            if (ps < 0) v[k++] = '-';
            k += fmt_u32(v + k, (uint32_t)(ps < 0 ? -ps : ps));
            memcpy(v + k, " ps", 4);
        }
        add("Keep settings", DO_KEEP, 0, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    case SCREEN_FORMAT:
        /* The groups, as VMAT VNA's chart menus: the one holding the plot's format chosen. */
        for (int g = 0; g < PH_GROUPS; g++) {
            bool in = false;
            for (int k = 0; plot_h_groups[g][k] != PH_FORMATS; k++) in |= plot_h_groups[g][k] == plot_h_format(format_slot);
            add(plot_h_group_names[g], DO_FORMAT_GROUP, (uint32_t)g, in);
        }
        add("Back", DO_OPEN, SCREEN_VIEW, false);
        break;
    case SCREEN_FORMAT_LIST: {
        /* A group's formats; choosing one goes back to Display. Back when there is room. */
        const uint8_t *g = plot_h_groups[format_group];
        for (int k = 0; g[k] != PH_FORMATS; k++) add(plot_h_format_labels[g[k]], DO_FORMAT, g[k], plot_h_format(format_slot) == g[k]);
        if (nhits < MAX_BUTTONS) add("Back", DO_OPEN, SCREEN_FORMAT, false);
        break;
    }
    case SCREEN_LAYERS: {
        /* Each tap switches a layer (the grids by pairs, as the app's menu has them). */
        static const struct {
            const char *label;
            uint8_t bits;
        } layer_buttons[] = {
            {"Halves", 1u << PH_LAYER_HALVES},
            {"Impedance", (1u << PH_LAYER_R) | (1u << PH_LAYER_X)},
            {"Admittance", (1u << PH_LAYER_G) | (1u << PH_LAYER_B)},
            {"SWR circles", 1u << PH_LAYER_SWR},
            {"Return loss", 1u << PH_LAYER_RL},
            {"Q arcs", 1u << PH_LAYER_Q},
        };
        for (unsigned k = 0; k < sizeof layer_buttons / sizeof layer_buttons[0]; k++)
            add(layer_buttons[k].label, DO_LAYERS, layer_buttons[k].bits, (plot_h_layers() & layer_buttons[k].bits) != 0);
        add("Back", DO_OPEN, SCREEN_VIEW, false);
        break;
    }
    case SCREEN_AVG:
        /* Each tap doubles it, from 16 back to 1: each point measured that often (`avg`). */
        add("Per point", DO_AVG, 0, h_avg_blocks(0) > 1);
        value_u32(h_avg_blocks(0));
        add("Over sweeps", DO_SWEEPS, 0, commands_h_avg_sweeps() > 1);  /* the screen's running average */
        value_u32(commands_h_avg_sweeps());
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    default:
        break;
    }
}

static bool usable(int i) { return hits[i].action != DO_NOTHING; }

static void draw_hit(int i);

static void draw_panel(void)
{
    h_screen_fill(PANEL_X - 3, 0, PANEL_W + 3, 228, BG);
    for (int i = 0; i < nhits; i++) draw_hit(i);
}

static void open_menu(enum screen s)
{
    if (screen_now >= SCREEN_KEYPAD) {
        /* From a whole-screen page: the plot again, whole, then the panel over it (from the plot,
         * the panel goes straight over it, as on the F V2). */
        screen_now = SCREEN_NONE;
        screen_h_redraw();
        screen_h_flush();
    }
    screen_now = s;
    build(s);
    focus = 0;
    while (focus < nhits - 1 && !usable(focus)) focus++;
    draw_panel();
}

static void close_menu(void)
{
    screen_now = SCREEN_NONE;
    nhits = 0;
    screen_h_redraw();
}

/* ---- the keypad ---- */

static const char *const keys[5][4] = {
    {"7", "8", "9", "GHz"}, {"4", "5", "6", "MHz"}, {"1", "2", "3", "kHz"}, {"0", ".", "<-", "Hz"}, {"Cancel", 0, 0, 0},
};
#define KEY_X 8
#define KEY_W 72
#define KEY_H 30
#define KEY_GAP 6
#define KEY_TOP 58
static enum field field;
static char entry[16];
static const char *entry_error;
static bool negative;  /* the delay's sign, the keypad's +/- key */
static const char *const field_names[] = {"Start", "Stop", "Centre", "Span", "Marker", "CW", "Electrical delay"};

/* The keypad's unit column: frequencies, or the delay's units and its sign. */
static const char *key_label(int r, int c)
{
    static const char *const delay_units[4] = {"ns", "ps", "+/-", 0};
    return c == 3 && r < 4 && field == FIELD_DELAY ? delay_units[r] : keys[r][c];
}

static uint32_t marker_hz(void)
{
    bool on;
    enum plot_h_mark mode;
    uint32_t hz;
    int index;
    plot_h_marker(plot_h_marker_active(), &on, &mode, &hz, &index);
    return on ? hz : 0;
}

static void draw_entry(void)
{
    h_screen_fill(0, 16, H_SCREEN_W, 38, BG);
    char b[24];
    size_t k = 0;
    if (field == FIELD_DELAY && negative) b[k++] = '-';
    memcpy(b + k, entry, strlen(entry));
    k += strlen(entry);
    b[k++] = '_';
    b[k] = 0;
    text(KEY_X, 18, b, WHITE, BG, 2);
    if (entry_error) {
        text(KEY_X, 40, entry_error, WARN, BG, 1);
        return;
    }
    memcpy(b, "now ", 4);
    if (field == FIELD_DELAY) {
        int32_t ps = commands_h_edelay();
        k = 4;
        if (ps < 0) b[k++] = '-';
        k += fmt_u32(b + k, (uint32_t)(ps < 0 ? -ps : ps));
        memcpy(b + k, " ps", 4);
    } else {
        uint32_t start, stop;
        uint16_t points;
        commands_h_sweep(&start, &stop, &points);
        uint32_t now[] = {start, stop, start + (stop - start) / 2, stop - start, marker_hz(), start};
        k = 4 + fmt_fixed(b + 4, now[field] / 1e6, 6);  /* to the hertz */
        memcpy(b + k, " MHz", 5);
    }
    text(KEY_X, 40, b, DIM, BG, 1);
}

static void open_keypad(enum field f)
{
    screen_now = SCREEN_KEYPAD;
    field = f;
    entry[0] = 0;
    entry_error = 0;
    negative = false;
    nhits = 0;
    h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);
    char b[48];
    size_t k = strlen(field_names[f]);
    memcpy(b, field_names[f], k);
    const char *rest = f == FIELD_DELAY ? ": digits, then ns or ps" : ": digits, then the unit";
    memcpy(b + k, rest, strlen(rest) + 1);
    text(KEY_X, 4, b, DIM, BG, 1);
    for (int r = 0; r < 5; r++)
        for (int c = 0; c < 4; c++) {
            if (!key_label(r, c)) continue;
            uint16_t w = r == 4 ? 2 * KEY_W + KEY_GAP : KEY_W;
            hits[nhits++] = (struct hit){(uint16_t)(KEY_X + c * (KEY_W + KEY_GAP)), (uint16_t)(KEY_TOP + r * (KEY_H + KEY_GAP)),
                                         w, KEY_H, DO_KEY, (uint32_t)(r * 4 + c)};
        }
    focus = 0;
    for (int i = 0; i < nhits; i++) draw_hit(i);
    draw_entry();
}

/* The number typed; false when it isn't one. */
static bool entry_value(double *out)
{
    double v = 0, frac = 0;
    bool point = false, digits = false;
    for (const char *p = entry; *p; p++) {
        if (*p == '.') {
            if (point) return false;
            point = true;
            frac = 0.1;
        } else {
            digits = true;
            if (point) {
                v += (*p - '0') * frac;
                frac /= 10;
            } else {
                v = v * 10 + (*p - '0');
            }
        }
    }
    *out = v;
    return digits;
}

/* The range the field's new value gives, or why not. */
static const char *apply_field(uint32_t hz)
{
    uint32_t start, stop;
    uint16_t points;
    commands_h_sweep(&start, &stop, &points);
    uint32_t centre = start + (stop - start) / 2, span = stop - start;
    switch (field) {
    case FIELD_START: start = hz; break;
    case FIELD_STOP: stop = hz; break;
    case FIELD_CENTRE:
        if (hz < span / 2 + H_MIN_HZ || hz > H_MAX_HZ - span / 2) return "the span doesn't fit round it";
        start = hz - span / 2;
        stop = hz + span / 2;
        break;
    case FIELD_SPAN:
        if (hz / 2 > centre - H_MIN_HZ || hz / 2 > H_MAX_HZ - centre) return "too wide round the centre";
        start = centre - hz / 2;
        stop = centre + hz / 2;
        break;
    case FIELD_CW: start = stop = hz; break;
    case FIELD_DELAY: return 0;  /* the delay is taken in key() */
    case FIELD_MARKER:
        if (hz < H_MIN_HZ || hz > H_MAX_HZ) return "the H covers 0.05 to 1500 MHz";
        plot_h_marker_set(plot_h_marker_active(), true, PH_MARK_FIXED, hz);
        return 0;
    }
    if (start < H_MIN_HZ || stop > H_MAX_HZ) return "the H covers 0.05 to 1500 MHz";
    if (start > stop) return "the start must be below the stop";
    commands_h_set_sweep(start, stop, points);
    screen_h_changed();
    return 0;
}

static void key(int r, int c)
{
    enum screen back = field == FIELD_DELAY ? SCREEN_VIEW : field == FIELD_MARKER ? SCREEN_MARKERS : SCREEN_RANGE;
    entry_error = 0;
    if (r == 4) {
        open_menu(back);
        return;
    }
    const char *k = key_label(r, c);
    if (c == 3 && field == FIELD_DELAY && r == 2) {
        negative = !negative;  /* +/- */
    } else if (c == 3 && field == FIELD_DELAY) {
        double v;
        if (!entry_value(&v)) {
            entry_error = "not a number";
        } else {
            double ps = v * (r == 0 ? 1000 : 1) * (negative ? -1 : 1);
            if (ps > 100000 || ps < -100000) {
                entry_error = "at most 100 ns either way";
            } else {
                commands_h_set_edelay((int32_t)(ps < 0 ? ps - 0.5 : ps + 0.5));
                screen_h_redraw();
                open_menu(back);
                return;
            }
        }
    } else if (c == 3) {
        static const double units[] = {1e9, 1e6, 1e3, 1};
        double v;
        if (!entry_value(&v) || v * units[r] > 4e9) {
            entry_error = "not a number";
        } else {
            entry_error = apply_field((uint32_t)(v * units[r] + 0.5));
            if (!entry_error) {
                open_menu(back);
                return;
            }
        }
    } else if (k[0] == '<') {
        size_t n = strlen(entry);
        if (n) entry[n - 1] = 0;
    } else {
        size_t n = strlen(entry);
        if (n < 12) {
            entry[n] = k[0];
            entry[n + 1] = 0;
        }
    }
    draw_entry();
}

/* ---- calibrating from the screen ---- */

static int measuring_what;
static bool saving;            /* the slots page: keeping a calibration, or loading one */
static int replace_slot = -1;  /* a slot already holding one, tapped once: tap again to replace it */
static enum screen note_back;

static const char *const standard_names[H_CAL_STANDARDS] = {"Load", "Open", "Short", "Through", "Isolation"};
static const char *const standard_hints[H_CAL_STANDARDS] = {
    "Put the load on port 1", "Put the open on port 1", "Put the short on port 1",
    "Join port 1 to port 2 with the through", "Put a load on port 1, nothing on port 2",
};

static void whole_screen(const char *title)
{
    nhits = 0;
    h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);
    center(16, title, WHITE, 2);
}

static void page_button(uint16_t x, uint16_t y, uint16_t w, uint8_t action, uint32_t arg)
{
    hits[nhits++] = (struct hit){x, y, w, 32, action, arg};
}

static void range_text(char *b)
{
    uint32_t start, stop;
    uint16_t points;
    commands_h_sweep(&start, &stop, &points);
    size_t k = fmt_fixed(b, start / 1e6, 3);
    memcpy(b + k, " - ", 3);
    k += 3;
    k += fmt_fixed(b + k, stop / 1e6, 3);
    memcpy(b + k, " MHz, ", 6);
    k += 6;
    k += fmt_u32(b + k, points);
    memcpy(b + k, " pt", 4);
}

static void open_measure(int which)
{
    screen_now = SCREEN_MEASURE;
    measuring_what = which;
    whole_screen(standard_names[which]);
    center(56, standard_hints[which], WHITE, 1);
    char b[48];
    range_text(b);
    center(72, b, DIM, 1);
    page_button(40, 150, 110, DO_MEASURE, 0);
    page_button(170, 150, 110, DO_CANCEL, 0);
    focus = 0;
    for (int i = 0; i < nhits; i++) draw_hit(i);
}

/* After each point: the bar, and Stop by a tap on it or the jog switch's push, as the F V2's. */
static bool progress(uint16_t done, uint16_t total)
{
    h_screen_fill(30, 112, (uint16_t)(260u * done / total), 14, CHOSEN);
    h_feed();
    if (h_jog_push_taken()) return true;
    int32_t c[6];
    int16_t x, y;
    if (!touch_h_calibrated(c) || !touch_h_poll(h_millis(), &x, &y)) return false;
    const struct hit *s = &hits[0];
    return x >= s->x && x < s->x + s->w && y >= s->y && y < s->y + s->h;
}

static void note(const char *title, const char *line1, const char *line2, enum screen back)
{
    screen_now = SCREEN_NOTE;
    note_back = back;
    whole_screen(title);
    if (line1) center(60, line1, WHITE, 1);
    if (line2) center(76, line2, DIM, 1);
    page_button(105, 150, 110, DO_OK, 0);
    focus = 0;
    draw_hit(0);
}

static int cal_menu_of(int which) { return which == H_CAL_ISOLN ? SCREEN_CAL2 : SCREEN_CAL; }

static void measure(void)
{
    nhits = 0;
    h_screen_fill(0, 90, H_SCREEN_W, 150, BG);
    center(96, "Measuring", DIM, 1);
    h_screen_fill(28, 110, 264, 18, EDGE);
    h_screen_fill(30, 112, 260, 14, FACE);
    page_button(105, 150, 110, DO_STOP, 0);
    focus = 0;
    draw_hit(0);
    int r = commands_h_cal_measure(measuring_what, progress);
    if (r == 0 || r == 2) open_menu(cal_menu_of(measuring_what));  /* stopped: not taken, back to Calibrate */
    else if (r == 3) note("Not measured", "the sweep changed since the last", "standard: Reset the calibration", cal_menu_of(measuring_what));
    else note("Not measured", "the receiver didn't answer", 0, cal_menu_of(measuring_what));
}

static void draw_slots(void)
{
    whole_screen(saving ? "Keep it in a slot" : "Load a slot");
    for (int i = 0; i < H_SLOTS; i++) page_button(8, (uint16_t)(44 + i * 36), 304, DO_SLOT, (uint32_t)i);
    page_button(8, 44 + H_SLOTS * 36, 304, DO_CANCEL, 0);
    for (int i = 0; i < nhits; i++) draw_hit(i);
}

static void open_slots(bool save)
{
    screen_now = SCREEN_SLOTS;
    saving = save;
    replace_slot = -1;
    focus = 0;
    draw_slots();
}

static void slot_chosen(int n)
{
    struct slot_h_cal c = {0, 0, 0, 0, false, 0};
    int k = slots_h_load(n, &c);
    if (saving) {
        if (k != 1 && replace_slot != n) {
            replace_slot = n;  /* it holds one (or is damaged): a second tap replaces it */
            draw_slots();
            return;
        }
        const char *why = commands_h_save(n);
        char b[16] = "in slot 0";
        b[8] = (char)('0' + n);
        if (why) note("Not kept", why, 0, SCREEN_CAL2);
        else note("Kept", b, "it loads with Load a slot", SCREEN_NONE);
        return;
    }
    if (k == 1) {
        note("Empty", "nothing in that slot", 0, SCREEN_CAL2);
        return;
    }
    if (commands_h_recall(n) != 0) {
        note("Not loaded", "the slot is damaged", "or from another version", SCREEN_CAL2);
        return;
    }
    close_menu();
}

/* ---- drawing what can be tapped ---- */

static void draw_hit(int i)
{
    const struct hit *h = &hits[i];
    bool focused = i == focus;
    switch (screen_now) {
    case SCREEN_KEYPAD:
        draw_button(h, key_label((int)(h->arg / 4), (int)(h->arg % 4)), 0, h->arg % 4 == 3, focused);
        return;
    case SCREEN_MEASURE:
        draw_button(h, h->action == DO_MEASURE ? "Measure" : h->action == DO_STOP ? "Stop" : "Cancel", 0, h->action == DO_MEASURE,
                    focused);
        return;
    case SCREEN_NOTE:
        draw_button(h, "OK", 0, true, focused);
        return;
    case SCREEN_SLOTS: {
        if (h->action == DO_CANCEL) {
            draw_button(h, "Cancel", 0, false, focused);
            return;
        }
        int n = (int)h->arg;
        struct slot_h_cal c = {0, 0, 0, 0, false, 0};
        int k = slots_h_load(n, &c);
        char label[32] = "Slot 0: ", value[40];
        label[5] = (char)('0' + n);
        size_t j = 0;
        if (k == 0) {
            j = fmt_fixed(value, c.start / 1e6, 3);
            memcpy(value + j, " - ", 3);
            j += 3;
            j += fmt_fixed(value + j, c.stop / 1e6, 3);
            memcpy(value + j, " MHz, ", 6);
            j += 6;
            j += fmt_u32(value + j, c.points);
            memcpy(value + j, " pt", 4);
        } else {
            const char *t = k == 1 ? "empty" : "damaged";
            memcpy(value, t, strlen(t) + 1);
        }
        if (replace_slot == n) memcpy(label + 8, "tap again to replace", 21);
        draw_button(h, label, value, n == commands_h_cal_slot(), focused);
        return;
    }
    default:
        if (button[i].label) draw_button(h, button[i].label, button[i].value, button[i].chosen, focused);
        return;
    }
}

/* ---- choosing ---- */

static void choose(int i)
{
    const struct hit h = hits[i];
    uint32_t start, stop;
    uint16_t points;
    switch (h.action) {
    case DO_OPEN:
        if (h.arg == SCREEN_FORMAT_LIST) format_group = 0;
        open_menu((enum screen)h.arg);
        return;
    case DO_RUN:
        commands_h_set_paused(!commands_h_paused());
        break;
    case DO_PRESET:
        commands_h_sweep(&start, &stop, &points);
        commands_h_set_sweep(presets[h.arg].start, presets[h.arg].stop, points);
        screen_h_changed();
        close_menu();
        return;
    case DO_TOUCH_CAL:
        screen_now = SCREEN_NONE;
        nhits = 0;
        touch_h_start_calibration();
        return;
    case DO_FIELD:
        open_keypad((enum field)h.arg);
        return;
    case DO_POINTS:
        commands_h_sweep(&start, &stop, &points);
        commands_h_set_sweep(start, stop, (uint16_t)h.arg);
        screen_h_changed();
        break;
    case DO_VIEW:
        screen_h_set_view(!screen_h_view());
        break;
    case DO_SLOT_FORMAT:
        format_slot = (int)h.arg;
        open_menu(SCREEN_FORMAT);
        return;
    case DO_FORMAT_GROUP:
        format_group = (int)h.arg;
        open_menu(SCREEN_FORMAT_LIST);
        return;
    case DO_FORMAT:
        plot_h_set_format(format_slot, (enum plot_h_format)h.arg);
        open_menu(SCREEN_VIEW);
        return;
    case DO_LAYERS:
        plot_h_set_layers((uint8_t)(plot_h_layers() & h.arg ? plot_h_layers() & ~h.arg : plot_h_layers() | h.arg));
        break;
    case DO_AVG: {
        uint32_t a = h_avg_blocks(0);
        h_avg_blocks(a >= 16 ? 1 : 2 * a);
        break;
    }
    case DO_SWEEPS: {
        uint8_t a = commands_h_avg_sweeps();
        commands_h_set_avg_sweeps(a >= 16 ? 1 : (uint8_t)(2 * a));
        break;
    }
    case DO_MARKER:
        plot_h_marker_select((int)h.arg);
        break;
    case DO_MARKER_MODE: {
        bool on;
        enum plot_h_mark mode;
        uint32_t hz;
        int index;
        plot_h_marker(plot_h_marker_active(), &on, &mode, &hz, &index);
        plot_h_marker_set(plot_h_marker_active(), true, (enum plot_h_mark)h.arg, hz);
        break;
    }
    case DO_MARKER_STEP:
        plot_h_marker_step(h.arg ? 1 : -1);
        break;
    case DO_MARKER_OFF: {
        bool on;
        enum plot_h_mark mode;
        uint32_t hz;
        int index;
        plot_h_marker(plot_h_marker_active(), &on, &mode, &hz, &index);
        plot_h_marker_set(plot_h_marker_active(), false, mode, hz);
        break;
    }
    case DO_STANDARD:
        open_measure((int)h.arg);
        return;
    case DO_DONE: {
        const char *why = commands_h_cal_done();
        if (why) {
            note("Not worked out", why, 0, SCREEN_CAL);
            return;
        }
        break;
    }
    case DO_RESET:
        commands_h_cal_reset();
        break;
    case DO_CORRECTION:
        if (commands_h_cal_state() >= 0) commands_h_cal_switch(commands_h_cal_state() == 0);
        break;
    case DO_SLOTS:
        open_slots(h.arg != 0);
        return;
    case DO_KEEP: {
        const char *why = settings_h_save();
        note(why ? "Not kept" : "Settings kept", why ? why : "loaded at each start", 0, SCREEN_VIEW);
        return;
    }
    case DO_KEY:
        key((int)(h.arg / 4), (int)(h.arg % 4));
        return;
    case DO_MEASURE:
        measure();
        return;
    case DO_CANCEL:
        open_menu(screen_now == SCREEN_SLOTS ? SCREEN_CAL2 : cal_menu_of(measuring_what));
        return;
    case DO_SLOT:
        slot_chosen((int)h.arg);
        return;
    case DO_OK:
        if (note_back == SCREEN_NONE) close_menu();
        else open_menu(note_back);
        return;
    default:
        return;
    }
    /* The same panel again, its values as they are now. */
    if (screen_now != SCREEN_NONE && screen_now < SCREEN_KEYPAD) {
        int f = focus;
        build(screen_now);
        focus = f < nhits ? f : 0;
        draw_panel();
    }
}

/* ---- the outside ---- */

bool menu_h_open(void) { return screen_now != SCREEN_NONE; }

void menu_h_close(void)
{
    if (screen_now != SCREEN_NONE && screen_now != SCREEN_MEASURE) close_menu();
}

void menu_h_show(void)
{
    touched = h_millis();
    open_menu(SCREEN_MAIN);
}

void menu_h_key(enum menu_key k)
{
    if (screen_now == SCREEN_NONE || nhits == 0) return;
    touched = h_millis();
    if (k == MENU_PUSH) {
        choose(focus);
        return;
    }
    int was = focus;
    do focus = (focus + (k == MENU_DOWN ? 1 : nhits - 1)) % nhits;
    while (!usable(focus) && focus != was);
    draw_hit(was);
    draw_hit(focus);
}

void menu_h_tap(int x, int y)
{
    if (screen_now == SCREEN_NONE) return;
    touched = h_millis();
    for (int i = 0; i < nhits; i++) {
        const struct hit *h = &hits[i];
        if (x >= h->x && x < h->x + h->w && y >= h->y && y < h->y + h->h && usable(i)) {
            int was = focus;
            focus = i;
            if (was != i && was < nhits) draw_hit(was);
            choose(i);
            return;
        }
    }
    /* Beside the panel it closes, as on the F V2; on a whole-screen page a tap elsewhere is nothing. */
    if (screen_now < SCREEN_KEYPAD && x < PANEL_X) close_menu();
}

void menu_h_poll(uint32_t now)
{
    if (screen_now != SCREEN_NONE && screen_now != SCREEN_MEASURE && now - touched > MENU_IDLE_MS) close_menu();
}
#endif
