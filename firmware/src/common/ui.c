/* The analyser on its own (image 5): see ui.h. */
#include "ui.h"

#include <math.h>
#include <string.h>

#include "engine.h"
#include "out.h"
#include "drive.h"
#include "files.h"
#include "plot.h"
#include "storage.h"
#include "sweep.h"

#if IMAGE >= 5

#define WHITE PLOT_RGB(240, 240, 240)
#define DIM PLOT_RGB(150, 150, 150)
#define WARN PLOT_RGB(255, 120, 90)
#define ONE 65536  /* the coefficients' fixed point */

uint32_t ui_host_measured;

/* The screen's brightness (percent) and the click on each touch. */
static int brightness = 50;
static bool beeping = true;
static uint32_t beep_until;

void ui_set_brightness(int percent)
{
    if (percent < 10) percent = 10;
    if (percent > 100) percent = 100;
    brightness = percent;
    engine_backlight(percent / 100.0);
}

int ui_brightness(void) { return brightness; }
void ui_set_beep(bool on) { beeping = on; }
bool ui_beep(void) { return beeping; }

/* ---- sweeping by itself ---- */

static bool running = true;
static uint32_t last_byte;
static uint16_t own_point;
static struct {
    uint32_t start, stop, measured;
    uint16_t points;
    uint8_t avg;
    bool cal;
} own;

void ui_byte(uint32_t now) { last_byte = now; }
void ui_set_running(bool on) { running = on; }
bool ui_running(void) { return running; }

/* What a sweep by itself depends on: when any of it changes, it starts again. */
static bool own_same(void)
{
    return own.start == sweep_now.start && own.stop == sweep_now.stop && own.points == sweep_now.points &&
           own.avg == sweep_averaging() && own.cal == cal_is_on() && own.measured == ui_host_measured;
}

static void own_step(uint32_t now)
{
    if (!running) return;
    if (engine_host_connected() && now - last_byte < UI_IDLE_MS) return;
    if (own_point == 0 || !own_same()) {
        own_point = 0;
        own.start = sweep_now.start;
        own.stop = sweep_now.stop;
        own.points = sweep_now.points;
        own.avg = sweep_averaging();
        own.cal = cal_is_on();
        own.measured = ui_host_measured;
    }
    /* One point a turn, so the shell answers in between; S21 when a plot shows it, or a host is
     * connected (software that reads `data 1` after the analyser has swept gets it). */
    uint32_t f = sweep_frequency(own.start, own.stop, own.points, own_point);
    struct cplx s11 = {0, 0}, s21 = {0, 0};
    bool with_s21 = plot_needs_s21() || engine_host_connected();
    if (sweep_measure(f, with_s21, &s11, &s21) == 0 && own.cal) cal_correct(f, s11, s21, &s11, &s21);
    sweep_store(own_point, own.points, s11, with_s21 ? s21 : (struct cplx){0, 0});
    if (++own_point == own.points) {
        own_point = 0;
        plot_sweep(!own.cal);
    }
}

/* ---- touch ---- */

static int32_t coef[6];
static bool calibrated;
static struct ui_touch last;
static uint32_t next_touch;
static int downs, ups;
static bool pressed;
static bool started_by_press;  /* the press that started the calibration isn't a tap on its first cross */

/* The calibration screen: the crosses to tap, the fourth to check the first three's answer. */
static const int16_t cross[4][2] = {{80, 80}, {720, 80}, {80, 400}, {720, 400}};
static int cross_step = -1;          /* the cross being tapped, or -1 */
static uint16_t cal_raw[4][2];
static uint32_t message_until;     /* a message stays up until then (0: none) */
static bool message_retry;         /* after it, the crosses again */

void ui_init(void)
{
    struct stored_settings s;
    storage_load_settings(&s);
    calibrated = s.touch_ok;
    if (calibrated) memcpy(coef, s.touch, sizeof coef);
    if (!s.rest_ok) return;
    plot_set_view(s.view < PLOT_VIEWS ? (enum plot_view)s.view : PLOT_VIEW_SWEEP);
    if (s.format_top < PLOT_FORMATS) plot_set_format(0, (enum plot_format)s.format_top);
    if (s.format_bottom < PLOT_FORMATS) plot_set_format(1, (enum plot_format)s.format_bottom);
    if (s.averaging >= 1 && s.averaging <= SWEEP_MAX_AVERAGING) sweep_set_averaging(s.averaging);
    if (s.settle_us >= 100 && s.settle_us <= 5000) engine_settle_us(s.settle_us);
    plot_set_edelay(s.edelay_ps);
    if (s.brightness) ui_set_brightness(s.brightness);
    if (s.beep) beeping = s.beep == 1;
    if (s.avg_sweeps) plot_set_avg_sweeps(s.avg_sweeps);
    if (s.smith_set) plot_set_smith_layers(s.smith_layers);
}

const char *ui_save_settings(void)
{
    struct stored_settings s = {calibrated, true, {0}, (uint8_t)plot_view(), (uint8_t)plot_format(0), (uint8_t)plot_format(1),
                                sweep_averaging(), (uint16_t)engine_settle_us(0), plot_edelay(), (uint8_t)brightness,
                                (uint8_t)(beeping ? 1 : 2), plot_avg_sweeps(), 0, plot_smith_layers(), true};
    if (calibrated) memcpy(s.touch, coef, sizeof coef);
    return storage_save_settings(&s);
}

static int screen_open(void);
bool ui_owns_screen(void) { return cross_step >= 0 || message_until != 0 || screen_open(); }

bool ui_touch_calibrated(int32_t a[6])
{
    if (calibrated) memcpy(a, coef, sizeof coef);
    return calibrated;
}

struct ui_touch ui_last_touch(void) { return last; }

static void map(uint16_t rx, uint16_t ry, int16_t *x, int16_t *y)
{
    int64_t sx = ((int64_t)coef[0] * rx + (int64_t)coef[1] * ry + coef[2]) / ONE;
    int64_t sy = ((int64_t)coef[3] * rx + (int64_t)coef[4] * ry + coef[5]) / ONE;
    *x = (int16_t)(sx < -999 ? -999 : sx > 9999 ? 9999 : sx);
    *y = (int16_t)(sy < -999 ? -999 : sy > 9999 ? 9999 : sy);
}

static void text_center(uint16_t y, const char *s, uint16_t color, uint8_t scale)
{
    while (scale > 1 && strlen(s) * 8 * scale > 790) scale--;
    uint16_t w = (uint16_t)(strlen(s) * 8 * scale);
    plot_text((uint16_t)((800 - w) / 2), y, s, color, PLOT_BG, scale);
}

static void draw_cross(int16_t x, int16_t y, int16_t arm, uint16_t color)
{
    if (x - arm < 0 || y - arm < 0 || x + arm >= 800 || y + arm >= 480) return;
    engine_screen_fill((uint16_t)(x - arm), (uint16_t)y, (uint16_t)(2 * arm + 1), 1, color);
    engine_screen_fill((uint16_t)x, (uint16_t)(y - arm), 1, (uint16_t)(2 * arm + 1), color);
}

static void draw_cal_screen(void)
{
    engine_screen_fill(0, 0, 800, 480, PLOT_BG);
    text_center(176, "Touch calibration", WHITE, 3);
    char b[48];
    memcpy(b, "Tap the centre of the cross: ", 29);
    b[29] = (char)('1' + cross_step);
    memcpy(b + 30, " of 4", 6);
    text_center(220, b, DIM, 2);
    if (cross_step > 0) {
        /* The last tap's raw reading, so a controller that doesn't answer shows. */
        size_t k = 0;
        memcpy(b, "last tap: raw ", 14);
        k = 14;
        k += fmt_u32(b + k, cal_raw[cross_step - 1][0]);
        b[k++] = ' ';
        k += fmt_u32(b + k, cal_raw[cross_step - 1][1]);
        b[k] = 0;
        text_center(252, b, DIM, 2);
    }
    draw_cross(cross[cross_step][0], cross[cross_step][1], 15, WHITE);
    engine_screen_fill((uint16_t)(cross[cross_step][0] - 1), (uint16_t)(cross[cross_step][1] - 1), 3, 3, WARN);
}

static void end_menus(void);

void ui_start_touch_calibration(void)
{
    end_menus();
    cross_step = 0;
    message_until = 0;
    plot_hold(true);
    draw_cal_screen();
}

/* Solves screen = a . (rx, ry, 1) through the first three crosses, for x and for y. */
static bool solve(int32_t a[6])
{
    double u[3], v[3];
    for (int k = 0; k < 3; k++) {
        u[k] = cal_raw[k][0];
        v[k] = cal_raw[k][1];
    }
    double d = u[0] * (v[1] - v[2]) - v[0] * (u[1] - u[2]) + (u[1] * v[2] - u[2] * v[1]);
    if (d > -1e4 && d < 1e4) return false;  /* the three taps (nearly) in a line */
    for (int axis = 0; axis < 2; axis++) {
        double s[3] = {cross[0][axis], cross[1][axis], cross[2][axis]};
        double c0 = (s[0] * (v[1] - v[2]) - v[0] * (s[1] - s[2]) + (s[1] * v[2] - s[2] * v[1])) / d;
        double c1 = (u[0] * (s[1] - s[2]) - s[0] * (u[1] - u[2]) + (u[1] * s[2] - u[2] * s[1])) / d;
        double c2 = (u[0] * (v[1] * s[2] - v[2] * s[1]) - v[0] * (u[1] * s[2] - u[2] * s[1]) + s[0] * (u[1] * v[2] - u[2] * v[1])) / d;
        a[3 * axis] = (int32_t)(c0 * ONE + (c0 < 0 ? -0.5 : 0.5));
        a[3 * axis + 1] = (int32_t)(c1 * ONE + (c1 < 0 ? -0.5 : 0.5));
        a[3 * axis + 2] = (int32_t)(c2 * ONE + (c2 < 0 ? -0.5 : 0.5));
    }
    return true;
}

static void show_message(uint32_t now, const char *line1, const char *line2, uint16_t color, bool retry)
{
    engine_screen_fill(0, 0, 800, 480, PLOT_BG);
    text_center(200, line1, color, 3);
    if (line2) text_center(244, line2, DIM, 2);
    message_until = now + 1500;
    if (!message_until) message_until = 1;
    message_retry = retry;
}

static void finish_calibration(uint32_t now)
{
    int32_t a[6];
    cross_step = -1;
    if (!solve(a)) {
        show_message(now, "That didn't work", "the taps were too close together: again", WARN, true);
        return;
    }
    /* The fourth tap must land on its cross through what the first three gave. */
    int32_t keep[6];
    memcpy(keep, coef, sizeof keep);
    memcpy(coef, a, sizeof coef);
    int16_t x, y;
    map(cal_raw[3][0], cal_raw[3][1], &x, &y);
    int dx = x - cross[3][0], dy = y - cross[3][1];
    if (dx * dx + dy * dy > 15 * 15) {
        memcpy(coef, keep, sizeof coef);
        show_message(now, "That didn't fit", "the fourth tap missed its cross: again", WARN, true);
        return;
    }
    calibrated = true;  /* coef holds the new calibration already */
    const char *why = ui_save_settings();
    show_message(now, "Touch calibrated", why ? why : "kept in flash", why ? WARN : WHITE, false);
}

/* ---- menus ---- */

/* A panel of buttons on the right of the screen (the plot stays beside it, not drawn while the
 * panel is up), and a keypad for frequencies over the whole screen. */
#define PANEL_X 600
#define PANEL_W 200
#define BUTTON_H 56
#define BUTTON_GAP 6
#define BUTTON_TOP 8
#define MAX_BUTTONS 7
#define MENU_IDLE_MS 30000  /* untouched this long, a menu closes */
#define EDGE PLOT_RGB(100, 100, 100)
#define FACE PLOT_RGB(28, 28, 28)
#define CHOSEN PLOT_RGB(40, 70, 130)

/* The panel's menus, then the screens that take the whole screen. */
enum screen {
    SCREEN_NONE, SCREEN_MAIN, SCREEN_RANGE, SCREEN_POINTS, SCREEN_VIEW, SCREEN_FORMAT, SCREEN_SCREEN, SCREEN_MARKERS,
    SCREEN_SEARCH, SCREEN_MORE,
    SCREEN_AVG, SCREEN_CAL, SCREEN_CAL2, SCREEN_FORMAT_LIST, SCREEN_LAYERS,
    SCREEN_KEYPAD, SCREEN_MEASURE, SCREEN_SLOTS, SCREEN_NOTE,
};
enum action {
    DO_OPEN, DO_RUN, DO_CLOSE, DO_FIELD, DO_POINTS, DO_VIEW, DO_AVG, DO_STANDARD, DO_DONE, DO_RESET, DO_CORRECTION, DO_SLOTS,
    DO_SLOT_FORMAT, DO_FORMAT, DO_MARKER, DO_MARKER_OFF, DO_MARKER_MODE, DO_MARKER_STEP, DO_KEEP,
    DO_TOGGLE_VIEW, DO_BRIGHTNESS, DO_BEEP, DO_SWEEPS, DO_SAVE_SWEEP, DO_FORMAT_GROUP, DO_LAYERS, DO_NOTHING,
};
static int format_slot;   /* the plot whose format is being chosen */
static int format_group;  /* and the group of formats it is chosen from */
enum field { FIELD_START, FIELD_STOP, FIELD_CENTRE, FIELD_SPAN, FIELD_DELAY, FIELD_MARKER, FIELD_CW };

struct button {
    const char *label;
    char value[16];
    uint8_t action;
    uint32_t arg;
    bool chosen;
};

static enum screen screen_now = SCREEN_NONE;
static struct button button[MAX_BUTTONS];
static int buttons;
static uint32_t menu_touched;
static enum field field;
static char entry[16];
static const char *entry_error;

static void add(const char *label, uint8_t action, uint32_t arg, bool chosen)
{
    struct button *b = &button[buttons++];
    b->label = label;
    b->value[0] = 0;
    b->action = action;
    b->arg = arg;
    b->chosen = chosen;
}

static void value_mhz(struct button *b, uint32_t hz)
{
    size_t k = fmt_fixed(b->value, hz / 1e6, 3);
    memcpy(b->value + k, " MHz", 5);
}

static void value_u32(struct button *b, uint32_t v) { b->value[fmt_u32(b->value, v)] = 0; }

static void value_text(struct button *b, const char *s)
{
    size_t n = strlen(s);
    if (n > sizeof b->value - 1) n = sizeof b->value - 1;
    memcpy(b->value, s, n);
    b->value[n] = 0;
}

static void build(enum screen s)
{
    buttons = 0;
    switch (s) {
    case SCREEN_MAIN:
        add("Range", DO_OPEN, SCREEN_RANGE, false);
        add("Points", DO_OPEN, SCREEN_POINTS, false);
        value_u32(&button[buttons - 1], sweep_now.points);
        add("Display", DO_OPEN, SCREEN_VIEW, false);
        value_text(&button[buttons - 1], plot_view() == PLOT_VIEW_SMITH ? "Smith chart" : plot_format_labels[plot_format(0)]);
        add("Markers", DO_OPEN, SCREEN_MARKERS, false);
        add("Calibrate", DO_OPEN, SCREEN_CAL, false);
        value_text(&button[buttons - 1], cal_is_on() ? "on" : cal_is_done() ? "off" : "none");
        add("Average", DO_OPEN, SCREEN_AVG, false);
        {
            /* "4 x 8": per point, and over sweeps when that is on. */
            char *v = button[buttons - 1].value;
            size_t k = fmt_u32(v, sweep_averaging());
            if (plot_avg_sweeps() > 1) {
                memcpy(v + k, " x ", 3);
                k += 3;
                k += fmt_u32(v + k, plot_avg_sweeps());
            }
            v[k] = 0;
        }
        add("More", DO_OPEN, SCREEN_MORE, false);  /* a tap beside the panel closes it */
        break;
    case SCREEN_MORE:
        add(running ? "Pause" : "Run", DO_RUN, 0, !running);
        add("Save sweep", DO_SAVE_SWEEP, 0, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    case SCREEN_MARKERS: {
        static const char *const names[] = {"Marker 1", "Marker 2", "Marker 3", "Marker 4"};
        for (int n = 0; n < PLOT_MARKERS; n++) {
            bool on;
            enum plot_marker_mode mode;
            uint32_t hz;
            int index;
            plot_marker(n, &on, &mode, &hz, &index);
            add(names[n], DO_MARKER, (uint32_t)n, n == plot_marker_active());
            if (on) value_mhz(&button[buttons - 1], hz);
            else value_text(&button[buttons - 1], "off");
        }
        add("Frequency", DO_FIELD, FIELD_MARKER, false);  /* the active marker, typed exactly */
        add("More", DO_OPEN, SCREEN_SEARCH, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    }
    case SCREEN_SEARCH: {
        bool on;
        enum plot_marker_mode mode;
        uint32_t hz;
        int index;
        plot_marker(plot_marker_active(), &on, &mode, &hz, &index);
        add("Lowest SWR", DO_MARKER_MODE, PLOT_MARK_LOWEST_SWR, on && mode == PLOT_MARK_LOWEST_SWR);
        add("Highest |S21|", DO_MARKER_MODE, PLOT_MARK_PEAK_S21, on && mode == PLOT_MARK_PEAK_S21);
        add("Lowest |S21|", DO_MARKER_MODE, PLOT_MARK_DIP_S21, on && mode == PLOT_MARK_DIP_S21);
        add("<- a point", DO_MARKER_STEP, 0, false);
        add("a point ->", DO_MARKER_STEP, 1, false);
        add("Off", DO_MARKER_OFF, 0, false);
        add("Back", DO_OPEN, SCREEN_MARKERS, false);
        break;
    }
    case SCREEN_CAL: {
        /* The standards, chosen once taken over this sweep; Done chosen once worked out. */
        struct sweep_settings r = cal_range();
        uint8_t t = r.start == sweep_now.start && r.stop == sweep_now.stop && r.points == sweep_now.points ? cal_taken() : 0;
        add("Open", DO_STANDARD, CAL_OPEN, t & (1u << CAL_OPEN));
        add("Short", DO_STANDARD, CAL_SHORT, t & (1u << CAL_SHORT));
        add("Load", DO_STANDARD, CAL_LOAD, t & (1u << CAL_LOAD));
        add("Through", DO_STANDARD, CAL_THRU, t & (1u << CAL_THRU));
        add("Done", DO_DONE, 0, cal_is_done());
        add("More", DO_OPEN, SCREEN_CAL2, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    }
    case SCREEN_CAL2:
        add("Isolation", DO_STANDARD, CAL_ISOLN, cal_taken() & (1u << CAL_ISOLN));
        add("Save in a slot", DO_SLOTS, 1, false);
        add("Load a slot", DO_SLOTS, 0, false);
        add("Correction", DO_CORRECTION, 0, false);
        value_text(&button[buttons - 1], cal_is_on() ? "on" : "off");
        add("Reset", DO_RESET, 0, false);
        add("Back", DO_OPEN, SCREEN_CAL, false);
        break;
    case SCREEN_RANGE: {
        uint32_t start = sweep_now.start, stop = sweep_now.stop;
        add("Start", DO_FIELD, FIELD_START, false);
        value_mhz(&button[buttons - 1], start);
        add("Stop", DO_FIELD, FIELD_STOP, false);
        value_mhz(&button[buttons - 1], stop);
        add("Centre", DO_FIELD, FIELD_CENTRE, false);
        value_mhz(&button[buttons - 1], start + (stop - start) / 2);
        add("Span", DO_FIELD, FIELD_SPAN, false);
        value_mhz(&button[buttons - 1], stop - start);
        add("CW", DO_FIELD, FIELD_CW, start == stop);  /* one frequency, over and over */
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    }
    case SCREEN_POINTS: {
        static const uint16_t choices[] = {51, 101, 201, 301};
        static const char *const names[] = {"51", "101", "201", "301"};
        for (int i = 0; i < 4; i++) add(names[i], DO_POINTS, choices[i], sweep_now.points == choices[i]);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    }
    case SCREEN_VIEW:
        add("View", DO_TOGGLE_VIEW, 0, false);
        value_text(&button[buttons - 1], plot_view() == PLOT_VIEW_SMITH ? "Smith chart" : "sweep");
        if (plot_view() == PLOT_VIEW_SMITH) {
            /* The plots' formats are the sweep view's; the chart has its layers instead. The place
             * of the second stays empty, so the buttons below don't move when the view changes. */
            add("Smith layers", DO_OPEN, SCREEN_LAYERS, false);
            add(NULL, DO_NOTHING, 0, false);
        } else {
            add("Top plot", DO_SLOT_FORMAT, 0, false);
            value_text(&button[buttons - 1], plot_format_labels[plot_format(0)]);
            add("Bottom plot", DO_SLOT_FORMAT, 1, false);
            value_text(&button[buttons - 1], plot_format_labels[plot_format(1)]);
        }
        add("Delay", DO_FIELD, FIELD_DELAY, plot_edelay() != 0);
        {
            int32_t ps = plot_edelay();
            char *v = button[buttons - 1].value;
            size_t k = 0;
            if (ps < 0) v[k++] = '-';
            k += fmt_u32(v + k, (uint32_t)(ps < 0 ? -ps : ps));
            memcpy(v + k, " ps", 4);
        }
        add("Screen, sound", DO_OPEN, SCREEN_SCREEN, false);
        add("Keep settings", DO_KEEP, 0, false);
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    case SCREEN_SCREEN: {
        static const char *const names[] = {"20 %", "40 %", "60 %", "80 %", "100 %"};
        for (int k = 0; k < 5; k++) add(names[k], DO_BRIGHTNESS, (uint32_t)(20 * (k + 1)), brightness == 20 * (k + 1));
        add("Beep", DO_BEEP, 0, beeping);
        value_text(&button[buttons - 1], beeping ? "on" : "off");
        add("Back", DO_OPEN, SCREEN_VIEW, false);
        break;
    }
    case SCREEN_FORMAT:
        /* The groups, as VMAT VNA's chart menus: the one holding the plot's format chosen. */
        for (int g = 0; g < PLOT_FORMAT_GROUPS; g++) {
            bool in = false;
            for (int k = 0; plot_format_groups[g][k] != PLOT_FORMATS; k++) in |= plot_format_groups[g][k] == plot_format(format_slot);
            add(plot_format_group_names[g], DO_FORMAT_GROUP, (uint32_t)g, in);
        }
        add("Back", DO_OPEN, SCREEN_VIEW, false);
        break;
    case SCREEN_FORMAT_LIST: {
        /* A group's formats; choosing one goes back to Display. Back when there is room. */
        const uint8_t *g = plot_format_groups[format_group];
        for (int k = 0; g[k] != PLOT_FORMATS; k++) add(plot_format_labels[g[k]], DO_FORMAT, g[k], plot_format(format_slot) == g[k]);
        if (buttons < MAX_BUTTONS) add("Back", DO_OPEN, SCREEN_FORMAT, false);
        break;
    }
    case SCREEN_LAYERS: {
        /* Each tap switches a layer (the grids by pairs, as the app's menu has them). */
        static const struct {
            const char *label;
            uint8_t bits;
        } layer_buttons[] = {
            {"Halves", 1u << PLOT_LAYER_HALVES},
            {"Impedance", (1u << PLOT_LAYER_R) | (1u << PLOT_LAYER_X)},
            {"Admittance", (1u << PLOT_LAYER_G) | (1u << PLOT_LAYER_B)},
            {"SWR circles", 1u << PLOT_LAYER_SWR},
            {"Return loss", 1u << PLOT_LAYER_RL},
            {"Q arcs", 1u << PLOT_LAYER_Q},
        };
        for (unsigned k = 0; k < sizeof layer_buttons / sizeof layer_buttons[0]; k++)
            add(layer_buttons[k].label, DO_LAYERS, layer_buttons[k].bits, (plot_smith_layers() & layer_buttons[k].bits) != 0);
        add("Back", DO_OPEN, SCREEN_VIEW, false);
        break;
    }
    case SCREEN_AVG:
        /* Each tap doubles it, from 16 back to 1. Per point: each point measured that often (the
         * shell's `avg`); over sweeps: the screen's running average of that many sweeps. */
        add("Per point", DO_AVG, 0, sweep_averaging() > 1);
        value_u32(&button[buttons - 1], sweep_averaging());
        add("Over sweeps", DO_SWEEPS, 0, plot_avg_sweeps() > 1);
        value_u32(&button[buttons - 1], plot_avg_sweeps());
        add("Back", DO_OPEN, SCREEN_MAIN, false);
        break;
    default:
        break;
    }
}

static uint16_t button_y(int i) { return (uint16_t)(BUTTON_TOP + i * (BUTTON_H + BUTTON_GAP)); }

static void draw_button(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const char *label, const char *value, bool chosen)
{
    engine_screen_fill(x, y, w, h, EDGE);
    engine_screen_fill((uint16_t)(x + 2), (uint16_t)(y + 2), (uint16_t)(w - 4), (uint16_t)(h - 4), chosen ? CHOSEN : FACE);
    uint16_t bg = chosen ? CHOSEN : FACE;
    if (value && value[0]) {
        plot_text((uint16_t)(x + 10), (uint16_t)(y + 7), label, DIM, bg, 2);
        plot_text((uint16_t)(x + 10), (uint16_t)(y + h - 23), value, WHITE, bg, 2);
    } else {
        plot_text((uint16_t)(x + 10), (uint16_t)(y + (h - 16) / 2), label, WHITE, bg, 2);
    }
}

static void draw_menu(void)
{
    engine_screen_fill(PANEL_X - 4, 0, PANEL_W + 4, PLOT_FOOTER_TOP, PLOT_BG);
    for (int i = 0; i < buttons; i++)
        if (button[i].label) draw_button(PANEL_X, button_y(i), PANEL_W, BUTTON_H, button[i].label, button[i].value, button[i].chosen);
}

static void open_menu(enum screen s)
{
    if (screen_now >= SCREEN_KEYPAD) {
        /* From a whole-screen one: the plot again, all of it, then the panel over its right side. */
        plot_hold(false);
        plot_flush();
        plot_hold(true);
    } else if (screen_now == SCREEN_NONE) {
        plot_hold(true);  /* the plot stays as it is beside the panel */
    }
    screen_now = s;
    build(s);
    draw_menu();
}

static void close_menu(void)
{
    /* From the panel only its place is cleared, the plot drawn back into it; from a whole-screen
     * page, everything. */
    if (screen_now >= SCREEN_KEYPAD) plot_hold(false);
    else plot_release_panel(PANEL_X - 4);
    screen_now = SCREEN_NONE;
}

/* ---- the keypad ---- */

static const char *const keys[5][4] = {
    {"7", "8", "9", "GHz"}, {"4", "5", "6", "MHz"}, {"1", "2", "3", "kHz"}, {"0", ".", "<-", "Hz"}, {"Cancel", 0, 0, 0},
};
#define KEY_X 100
#define KEY_W 140
#define KEY_H 58
#define KEY_GAP 10
#define KEY_TOP 120

static const char *const field_names[] = {"Start", "Stop", "Centre", "Span", "Electrical delay", "Marker", "CW"};

/* The active marker's frequency (0 when it is off). */
static uint32_t marker_hz(void)
{
    bool on;
    enum plot_marker_mode mode;
    uint32_t hz;
    int index;
    plot_marker(plot_marker_active(), &on, &mode, &hz, &index);
    return on ? hz : 0;
}
static bool negative;  /* the delay's sign, the keypad's +/- key */

/* The keypad's unit column: frequencies, or the delay's units and its sign. */
static const char *key_label(int r, int c)
{
    static const char *const delay_units[4] = {"ns", "ps", "+/-", 0};
    return c == 3 && r < 4 && field == FIELD_DELAY ? delay_units[r] : keys[r][c];
}

static void draw_entry(void)
{
    engine_screen_fill(0, 44, 800, 72, PLOT_BG);
    char b[24];
    size_t k = 0;
    if (field == FIELD_DELAY && negative) b[k++] = '-';
    memcpy(b + k, entry, strlen(entry));
    k += strlen(entry);
    b[k++] = '_';
    b[k] = 0;
    plot_text(KEY_X, 48, b, WHITE, PLOT_BG, 3);
    if (entry_error) {
        plot_text(KEY_X, 90, entry_error, WARN, PLOT_BG, 2);
        return;
    }
    /* What it is now. */
    memcpy(b, "now ", 4);
    if (field == FIELD_DELAY) {
        int32_t ps = plot_edelay();
        k = 4;
        if (ps < 0) b[k++] = '-';
        k += fmt_u32(b + k, (uint32_t)(ps < 0 ? -ps : ps));
        memcpy(b + k, " ps", 4);
    } else {
        uint32_t start = sweep_now.start, stop = sweep_now.stop;
        uint32_t now[] = {start, stop, start + (stop - start) / 2, stop - start, 0, marker_hz(), start};
        k = 4 + fmt_fixed(b + 4, now[field] / 1e6, 6);  /* to the hertz */
        memcpy(b + k, " MHz", 5);
    }
    plot_text(KEY_X, 90, b, DIM, PLOT_BG, 2);
}

static void open_keypad(enum field f)
{
    screen_now = SCREEN_KEYPAD;
    field = f;
    entry[0] = 0;
    entry_error = 0;
    negative = false;
    engine_screen_fill(0, 0, 800, PLOT_FOOTER_TOP, PLOT_BG);
    char b[48];
    size_t k = strlen(field_names[f]);
    memcpy(b, field_names[f], k);
    const char *rest = f == FIELD_DELAY ? ": digits, then ns or ps" : " frequency: digits, then the unit";
    memcpy(b + k, rest, strlen(rest) + 1);
    plot_text(KEY_X, 16, b, DIM, PLOT_BG, 2);
    for (int r = 0; r < 5; r++)
        for (int c = 0; c < 4; c++) {
            const char *label = key_label(r, c);
            if (!label) continue;
            uint16_t w = r == 4 ? 2 * KEY_W + KEY_GAP : KEY_W;
            draw_button((uint16_t)(KEY_X + c * (KEY_W + KEY_GAP)), (uint16_t)(KEY_TOP + r * (KEY_H + KEY_GAP)), w, KEY_H, label, 0, c == 3);
        }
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
    uint32_t start = sweep_now.start, stop = sweep_now.stop, centre = start + (stop - start) / 2, span = stop - start;
    switch (field) {
    case FIELD_START:
        start = hz;
        break;
    case FIELD_STOP:
        stop = hz;
        break;
    case FIELD_CENTRE:
        if (hz < span / 2 + ENGINE_MIN_HZ || hz > ENGINE_MAX_HZ - span / 2) return "the span doesn't fit round it";
        start = hz - span / 2;
        stop = hz + span / 2;
        break;
    case FIELD_SPAN:
        if (hz / 2 > centre - ENGINE_MIN_HZ || hz / 2 > ENGINE_MAX_HZ - centre) return "too wide round the centre";
        start = centre - hz / 2;
        stop = centre + hz / 2;
        break;
    case FIELD_DELAY:
        break;
    case FIELD_CW:
        start = stop = hz;
        break;
    case FIELD_MARKER:
        /* The active marker, on exactly this frequency (read between points where it falls between). */
        if (hz < ENGINE_MIN_HZ || hz > ENGINE_MAX_HZ) return "the analyser covers 0.05 to 3000 MHz";
        plot_marker_set(plot_marker_active(), true, PLOT_MARK_FIXED, hz);
        return 0;
    }
    if (start < ENGINE_MIN_HZ || stop > ENGINE_MAX_HZ) return "the analyser covers 0.05 to 3000 MHz";
    if (start > stop) return "the start must be below the stop";
    sweep_set(start, stop, sweep_now.points);
    return 0;
}

static void keypad_tap(int16_t x, int16_t y)
{
    int c = (x - KEY_X) / (KEY_W + KEY_GAP), r = (y - KEY_TOP) / (KEY_H + KEY_GAP);
    if (x < KEY_X || y < KEY_TOP || r > 4 || c > 3) return;
    if ((y - KEY_TOP) % (KEY_H + KEY_GAP) >= KEY_H) return;  /* between rows */
    if (r == 4) c = x < KEY_X + 2 * KEY_W + KEY_GAP ? 0 : 9;   /* Cancel is two keys wide */
    else if ((x - KEY_X) % (KEY_W + KEY_GAP) >= KEY_W) return;  /* between columns */
    if (c > 3 || !key_label(r, c)) return;
    const char *k = key_label(r, c);
    enum screen back = field == FIELD_DELAY ? SCREEN_VIEW : field == FIELD_MARKER ? SCREEN_MARKERS : SCREEN_RANGE;
    entry_error = 0;
    if (r == 4) {
        open_menu(back);
        return;
    }
    if (c == 3 && field == FIELD_DELAY && r == 2) {
        negative = !negative;  /* +/- */
    } else if (c == 3) {
        double v;
        if (!entry_value(&v)) {
            entry_error = "not a number";
        } else if (field == FIELD_DELAY) {
            double ps = v * (r == 0 ? 1000 : 1) * (negative ? -1 : 1);
            if (ps > 100000 || ps < -100000) {
                entry_error = "at most 100 ns either way";
            } else {
                plot_set_edelay((int32_t)(ps < 0 ? ps - 0.5 : ps + 0.5));
                open_menu(back);
                return;
            }
        } else {
            static const double units[] = {1e9, 1e6, 1e3, 1};
            double hz = v * units[r];
            if (hz > 4e9) {
                entry_error = "not a number";
            } else {
                entry_error = apply_field((uint32_t)(hz + 0.5));
                if (!entry_error) {
                    open_menu(back);
                    return;
                }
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

/* The buttons of a whole-screen page (measuring, the slots, a note): where, and what they do. */
enum hit_action { HIT_MEASURE, HIT_CANCEL, HIT_STOP, HIT_SLOT, HIT_OK };
struct hit {
    uint16_t x, y, w, h;
    uint8_t action;
    int8_t arg;
};
static struct hit hits[9];
static int nhits;
static enum cal_standard measuring_what;
static bool measuring;
static uint16_t drawn_progress;
static bool saving;            /* the slots page: keeping a calibration, or loading one */
static int replace_slot = -1;  /* a slot already holding something, tapped once: tap again to replace */
static enum screen note_back;

static const char *const standard_names[CAL_STANDARDS] = {"Open", "Short", "Load", "Through", "Isolation"};
static const char *const standard_hints[CAL_STANDARDS] = {
    "Put the open on port 1", "Put the short on port 1", "Put the load on port 1",
    "Join port 1 to port 2 with the through", "Put loads on port 1 and port 2",
};

static void hit_button(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const char *label, const char *value, bool chosen,
                       uint8_t action, int8_t arg)
{
    draw_button(x, y, w, h, label, value, chosen);
    hits[nhits++] = (struct hit){x, y, w, h, action, arg};
}

static void whole_screen(const char *title)
{
    nhits = 0;
    engine_screen_fill(0, 0, 800, PLOT_FOOTER_TOP, PLOT_BG);
    text_center(40, title, WHITE, 3);
}

/* "768.000 - 968.000 MHz, 301 points" */
static void range_text(char *b, struct sweep_settings r)
{
    size_t k = fmt_fixed(b, r.start / 1e6, 3);
    memcpy(b + k, " - ", 3);
    k += 3;
    k += fmt_fixed(b + k, r.stop / 1e6, 3);
    memcpy(b + k, " MHz, ", 6);
    k += 6;
    k += fmt_u32(b + k, r.points);
    memcpy(b + k, " points", 8);
}

static void open_measure(enum cal_standard which)
{
    screen_now = SCREEN_MEASURE;
    measuring_what = which;
    measuring = false;
    whole_screen(standard_names[which]);
    text_center(110, standard_hints[which], WHITE, 2);
    char b[48];
    range_text(b, sweep_now);
    text_center(140, b, DIM, 2);
    hit_button(160, 300, 220, 70, "Measure", 0, true, HIT_MEASURE, 0);
    hit_button(420, 300, 220, 70, "Cancel", 0, false, HIT_CANCEL, 0);
}

static void draw_progress(void)
{
    uint16_t total = cal_range().points, done_points = cal_progress();
    engine_screen_fill(100, 220, 600, 28, EDGE);
    engine_screen_fill(102, 222, 596, 24, FACE);
    if (total) engine_screen_fill(102, 222, (uint16_t)(596u * done_points / total), 24, CHOSEN);
    drawn_progress = done_points;
}

static void start_measuring(void)
{
    cal_begin(measuring_what);
    measuring = true;
    nhits = 0;
    engine_screen_fill(0, 170, 800, 230, PLOT_BG);
    text_center(186, "Measuring", DIM, 2);
    draw_progress();
    hit_button(290, 300, 220, 70, "Stop", 0, false, HIT_STOP, 0);
}

static enum screen cal_menu_of(enum cal_standard which) { return which == CAL_ISOLN ? SCREEN_CAL2 : SCREEN_CAL; }

static void note(const char *title, const char *line1, const char *line2, enum screen back)
{
    screen_now = SCREEN_NOTE;
    note_back = back;
    whole_screen(title);
    if (line1) text_center(120, line1, WHITE, 2);
    if (line2) text_center(150, line2, DIM, 2);
    hit_button(290, 300, 220, 70, "OK", 0, true, HIT_OK, 0);
}

bool ui_host_busy(uint16_t done, uint16_t total)
{
    static uint32_t next;
    static bool was_down;
    uint32_t now = engine_millis();
    if (done == 0) {
        next = 0;
        was_down = engine_middle_button();  /* a button held from before doesn't count */
    }
    bool down = engine_middle_button(), stop = down && !was_down;
    was_down = down;
    if (now >= next || stop) {
        next = now + 300;
        char b[64];
        size_t k = 0;
        /* At most 49 characters: the status line is 800 pixels of 16-pixel characters. */
        const char *head = stop ? "Stopped: " : "For the Mac: ";
        memcpy(b, head, strlen(head));
        k += strlen(head);
        k += fmt_u32(b + k, done);
        memcpy(b + k, " / ", 3);
        k += 3;
        k += fmt_u32(b + k, total);
        memcpy(b + k, stop ? "" : "    middle button: stop", stop ? 1 : 24);
        uint16_t x = plot_text(8, PLOT_FOOTER_TOP + 2, b, PLOT_S11_COLOR, PLOT_BG, 2);
        engine_screen_fill(x, PLOT_FOOTER_TOP + 2, (uint16_t)(800 - x), 16, PLOT_BG);
    }
    return stop;
}

void ui_updating(uint32_t done, uint32_t size)
{
    static uint32_t shown;
    if (done == 0) {
        if (screen_now == SCREEN_NONE) plot_hold(true);
        screen_now = SCREEN_NOTE;
        note_back = SCREEN_NONE;
        whole_screen("Updating the firmware");
        text_center(120, "Don't switch the analyser off", WHITE, 2);
        text_center(150, "until this says it is written", DIM, 2);
        engine_screen_fill(100, 220, 600, 28, EDGE);
        engine_screen_fill(102, 222, 596, 24, FACE);
        shown = 0;
    }
    uint32_t w = size ? (uint32_t)(596ull * done / size) : 0;
    if (w > shown) {
        engine_screen_fill((uint16_t)(102 + shown), 222, (uint16_t)(w - shown), 24, CHOSEN);
        shown = w;
    }
}

void ui_update_ended(const char *why)
{
    if (why) note("Update not written", why, "the firmware stays as it is", SCREEN_NONE);
    else note("Update written", "it installs when the analyser restarts", "(restart, or switch off and on)", SCREEN_NONE);
}

/* Menu, More, Save sweep: the sweep on the screen as the next SWEEPnnn file on the drive. A second
 * or two of writing, with nothing else going on, so a page says so first. */
static void save_sweep(void)
{
    screen_now = SCREEN_NOTE;
    whole_screen("Saving the sweep");
    text_center(120, "to the analyser's drive", DIM, 2);
    char name[13], room[40];
    const char *why = files_save_sweep(name);
    int32_t left = drive_free_bytes() - (int32_t)FILES_KEEP_FREE;
    size_t k = fmt_u32(room, (uint32_t)(left > 0 ? left / 1024 : 0));
    memcpy(room + k, " KB left for files", 19);
    if (why) note("Not saved", why, "nothing was written", SCREEN_MORE);
    else note("Saved", name, room, SCREEN_NONE);
}

/* A message from the calibration ("cal done: needs ...") without its command's name. */
static const char *bare(const char *why)
{
    const char *colon = strchr(why, ':');
    return colon && colon[1] == ' ' && colon - why < 12 ? colon + 2 : why;
}

static void measure_step(void)
{
    int r = cal_step();
    if (r == 0) {
        uint16_t total = cal_range().points;
        if (cal_progress() - drawn_progress >= (total > 50 ? total / 50 : 1)) draw_progress();
        return;
    }
    measuring = false;
    if (r > 0) open_menu(cal_menu_of(measuring_what));
    else note("Not measured", "the receiver didn't answer, or the host", "began a calibration step meanwhile", cal_menu_of(measuring_what));
}

static void draw_slots(void)
{
    whole_screen(saving ? "Keep the calibration in a slot" : "Load a slot");
    for (int i = 0; i < STORAGE_SLOTS; i++) {
        uint32_t a = 0, b = 0;
        uint16_t points = 0;
        uint8_t t = 0;
        int k = storage_slot_info(i, &a, &b, &points, &t);
        char label[8] = "Slot 0", value[16];
        label[5] = (char)('0' + i);
        if (k == 0) {
            size_t n = fmt_u32(value, a / 1000000);
            value[n++] = '-';
            n += fmt_u32(value + n, (b + 500000) / 1000000);
            value[n] = 0;
        } else {
            const char *v = k == 1 ? "empty" : k == 2 ? "stock" : "damaged";
            memcpy(value, v, strlen(v) + 1);
        }
        if (i == replace_slot) memcpy(value, "replace?", 9);
        hit_button((uint16_t)(40 + (i % 4) * 185), (uint16_t)(110 + (i / 4) * 110), 170, 90, label, value, i == replace_slot, HIT_SLOT,
                   (int8_t)i);
    }
    hit_button(40 + 3 * 185, 220, 170, 90, "Cancel", 0, false, HIT_CANCEL, 0);
    if (saving) {
        char b[48];
        range_text(b, cal_range());
        text_center(350, b, DIM, 2);
    }
}

static void open_slots(bool save)
{
    if (save && !cal_is_done()) {
        note("Nothing to keep", "work the calibration out first:", "Calibrate, then Done", SCREEN_CAL2);
        return;
    }
    screen_now = SCREEN_SLOTS;
    saving = save;
    replace_slot = -1;
    draw_slots();
}

static void slot_tap(int slot)
{
    char line[24] = "slot 0";
    line[5] = (char)('0' + slot);
    uint32_t a, b;
    uint16_t points;
    uint8_t t;
    int k = storage_slot_info(slot, &a, &b, &points, &t);
    if (saving) {
        if (k != 1 && replace_slot != slot) {
            /* It holds a calibration (ours or the stock firmware's): a second tap replaces it. */
            replace_slot = slot;
            draw_slots();
            return;
        }
        const char *why = storage_save(slot);
        note(why ? "Not kept" : "Kept", why ? bare(why) : line, 0, SCREEN_CAL2);
        return;
    }
    const char *why;
    int r = storage_recall(slot, &why);
    if (r == 0) {
        char b2[48];
        range_text(b2, sweep_now);
        note("Loaded", line, b2, SCREEN_NONE);
    } else if (r == 1) {
        note("Nothing loaded", k == 2 ? "that slot is the stock firmware's" : "that slot is empty", 0, SCREEN_CAL2);
    } else {
        note("Not loaded", bare(why), 0, SCREEN_CAL2);
    }
}

static void whole_tap(int16_t x, int16_t y)
{
    for (int i = 0; i < nhits; i++) {
        struct hit *h = &hits[i];
        if (x < h->x || y < h->y || x >= h->x + h->w || y >= h->y + h->h) continue;
        switch (h->action) {
        case HIT_MEASURE:
            start_measuring();
            return;
        case HIT_STOP:
            cal_abandon();
            measuring = false;
            open_menu(cal_menu_of(measuring_what));
            return;
        case HIT_CANCEL:
            open_menu(screen_now == SCREEN_SLOTS ? SCREEN_CAL2 : cal_menu_of(measuring_what));
            return;
        case HIT_SLOT:
            slot_tap(h->arg);
            return;
        case HIT_OK:
            if (note_back == SCREEN_NONE) close_menu();
            else open_menu(note_back);
            return;
        }
    }
}

static void menu_tap(int16_t x, int16_t y, uint32_t now)
{
    menu_touched = now;
    if (screen_now == SCREEN_NONE) {
        if (!plot_place_marker(x, y)) open_menu(SCREEN_MAIN);
        return;
    }
    if (screen_now == SCREEN_KEYPAD) {
        keypad_tap(x, y);
        return;
    }
    if (screen_now > SCREEN_KEYPAD) {
        whole_tap(x, y);
        return;
    }
    if (x < PANEL_X) {
        close_menu();  /* a tap beside the panel */
        return;
    }
    for (int i = 0; i < buttons; i++) {
        if (y < button_y(i) || y >= button_y(i) + BUTTON_H) continue;
        struct button *b = &button[i];
        switch (b->action) {
        case DO_NOTHING:
            return;
        case DO_OPEN:
            open_menu((enum screen)b->arg);
            return;
        case DO_CLOSE:
            close_menu();
            return;
        case DO_RUN:
            running = !running;
            break;
        case DO_SAVE_SWEEP:
            save_sweep();
            return;
        case DO_FIELD:
            open_keypad((enum field)b->arg);
            return;
        case DO_POINTS:
            sweep_set(sweep_now.start, sweep_now.stop, (uint16_t)b->arg);
            break;
        case DO_VIEW:
            plot_set_view((enum plot_view)b->arg);
            break;
        case DO_AVG:
            sweep_set_averaging((uint8_t)(sweep_averaging() >= 16 ? 1 : sweep_averaging() * 2));
            break;
        case DO_SWEEPS:
            plot_set_avg_sweeps((uint8_t)(plot_avg_sweeps() >= 16 ? 1 : plot_avg_sweeps() * 2));
            break;
        case DO_STANDARD:
            open_measure((enum cal_standard)b->arg);
            return;
        case DO_DONE: {
            const char *why = cal_done();
            if (why) note("Not worked out", bare(why), 0, SCREEN_CAL);
            else note("Calibration on", "worked out from the standards measured;", "More, then Save in a slot, keeps it", SCREEN_CAL);
            return;
        }
        case DO_RESET:
            cal_reset();
            break;
        case DO_CORRECTION:
            cal_enable(!cal_is_on());
            break;
        case DO_SLOTS:
            open_slots(b->arg != 0);
            return;
        case DO_MARKER:
            plot_marker_select((int)b->arg);
            break;
        case DO_MARKER_OFF: {
            bool on;
            enum plot_marker_mode mode;
            uint32_t hz;
            int index;
            plot_marker(plot_marker_active(), &on, &mode, &hz, &index);
            plot_marker_set(plot_marker_active(), false, mode, hz);
            break;
        }
        case DO_MARKER_MODE: {
            bool on;
            enum plot_marker_mode mode;
            uint32_t hz;
            int index;
            plot_marker(plot_marker_active(), &on, &mode, &hz, &index);
            plot_marker_set(plot_marker_active(), true, (enum plot_marker_mode)b->arg, hz);
            break;
        }
        case DO_MARKER_STEP:
            plot_marker_step(b->arg ? 1 : -1);
            break;
        case DO_TOGGLE_VIEW:
            plot_set_view((enum plot_view)((plot_view() + 1) % PLOT_VIEWS));
            break;
        case DO_BRIGHTNESS:
            ui_set_brightness((int)b->arg);
            break;
        case DO_BEEP:
            beeping = !beeping;
            break;
        case DO_KEEP: {
            const char *why = ui_save_settings();
            note(why ? "Not kept" : "Settings kept", why ? why : "view, plots, averaging, cable, screen, sound", why ? 0 : "loaded at power-on",
                 SCREEN_VIEW);
            return;
        }
        case DO_SLOT_FORMAT:
            format_slot = (int)b->arg;
            open_menu(SCREEN_FORMAT);
            return;
        case DO_FORMAT_GROUP:
            format_group = (int)b->arg;
            open_menu(SCREEN_FORMAT_LIST);
            return;
        case DO_LAYERS: {
            /* A pair partly on goes off; off goes on. */
            uint8_t l = plot_smith_layers(), bits = (uint8_t)b->arg;
            plot_set_smith_layers((uint8_t)((l & bits) ? l & ~bits : l | bits));
            break;
        }
        case DO_FORMAT:
            plot_set_format(format_slot, (enum plot_format)b->arg);
            plot_set_view(PLOT_VIEW_SWEEP);  /* a format is the sweep view's */
            open_menu(SCREEN_VIEW);
            return;
        }
        open_menu(screen_now);  /* the same menu, showing the new choice */
        return;
    }
}

static int screen_open(void) { return screen_now != SCREEN_NONE; }

/* Whatever menu or page is up goes, and a standard being measured is abandoned. */
static void end_menus(void)
{
    if (measuring) cal_abandon();
    measuring = false;
    screen_now = SCREEN_NONE;
}

static void touch_step(uint32_t now)
{
    if ((int32_t)(now - next_touch) < 0) return;
    next_touch = now + UI_TOUCH_MS;
    uint16_t rx, ry;
    bool down = engine_touch(&rx, &ry);
    if (down) {
        ups = 0;
        last.down = true;
        last.rx = rx;
        last.ry = ry;
        if (calibrated) map(rx, ry, &last.x, &last.y);
        if (++downs == 2 && !pressed) {
            /* Pressed: two readings in a row; a short click says so. */
            pressed = true;
            if (beeping) {
                engine_beep(true);
                beep_until = now + 25;
                if (!beep_until) beep_until = 1;
            }
            if (cross_step >= 0) {
                started_by_press = false;
                cal_raw[cross_step][0] = rx;
                cal_raw[cross_step][1] = ry;
            } else if (message_until) {
                /* a tap while a message is up waits for it */
            } else if (!calibrated) {
                ui_start_touch_calibration();
                started_by_press = true;
            } else {
                menu_tap(last.x, last.y, now);
            }
        }
        return;
    }
    downs = 0;
    last.down = false;
    if (++ups == 2 && pressed) {
        /* Released: the next cross, or the end. */
        pressed = false;
        if (started_by_press) {
            started_by_press = false;
        } else if (cross_step >= 0) {
            if (++cross_step == 4) finish_calibration(now);
            else draw_cal_screen();
        }
    }
}

void ui_poll(uint32_t now)
{
    if (beep_until && (int32_t)(now - beep_until) >= 0) {
        engine_beep(false);
        beep_until = 0;
    }
    touch_step(now);
    if (message_until && (int32_t)(now - message_until) >= 0) {
        message_until = 0;
        if (message_retry) {
            ui_start_touch_calibration();
        } else {
            plot_hold(false);
        }
    }
    if (measuring) measure_step();
    else if (screen_now != SCREEN_NONE && now - menu_touched > MENU_IDLE_MS) close_menu();
    if (!ui_owns_screen()) own_step(now);
}

#endif
