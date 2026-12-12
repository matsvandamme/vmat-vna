/* The analyser on its own (image 5): see ui.h. */
#include "ui.h"

#include <string.h>

#include "engine.h"
#include "out.h"
#include "plot.h"
#include "storage.h"
#include "sweep.h"

#if IMAGE >= 5

#define WHITE PLOT_RGB(240, 240, 240)
#define DIM PLOT_RGB(150, 150, 150)
#define WARN PLOT_RGB(255, 120, 90)
#define ONE 65536  /* the coefficients' fixed point */

uint32_t ui_host_measured;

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
    /* One point a turn, S11 only, so the shell answers in between. */
    uint32_t f = sweep_frequency(own.start, own.stop, own.points, own_point);
    struct cplx s11 = {0, 0}, s21 = {0, 0};
    if (sweep_measure(f, false, &s11, &s21) == 0 && own.cal) cal_correct(f, s11, s21, &s11, &s21);
    sweep_store(own_point, own.points, s11, (struct cplx){0, 0});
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
static int cal_step = -1;          /* the cross being tapped, or -1 */
static uint16_t cal_raw[4][2];
static uint32_t message_until;     /* a message stays up until then (0: none) */
static bool message_retry;         /* after it, the crosses again */

void ui_init(void) { calibrated = storage_load_touch(coef); }

bool ui_owns_screen(void) { return cal_step >= 0 || message_until != 0; }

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
    b[29] = (char)('1' + cal_step);
    memcpy(b + 30, " of 4", 6);
    text_center(220, b, DIM, 2);
    if (cal_step > 0) {
        /* The last tap's raw reading, so a controller that doesn't answer shows. */
        size_t k = 0;
        memcpy(b, "last tap: raw ", 14);
        k = 14;
        k += fmt_u32(b + k, cal_raw[cal_step - 1][0]);
        b[k++] = ' ';
        k += fmt_u32(b + k, cal_raw[cal_step - 1][1]);
        b[k] = 0;
        text_center(252, b, DIM, 2);
    }
    draw_cross(cross[cal_step][0], cross[cal_step][1], 15, WHITE);
    engine_screen_fill((uint16_t)(cross[cal_step][0] - 1), (uint16_t)(cross[cal_step][1] - 1), 3, 3, WARN);
}

void ui_start_touch_calibration(void)
{
    cal_step = 0;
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
    cal_step = -1;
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
    const char *why = storage_save_touch(a);
    calibrated = true;
    show_message(now, "Touch calibrated", why ? why : "kept in flash", why ? WARN : WHITE, false);
}

/* A tap once calibrated: a small mark where it landed, with its place. */
static void tap(int16_t x, int16_t y)
{
    draw_cross(x, y, 6, WHITE);
    char b[16];
    size_t k = fmt_u32(b, (uint32_t)(x < 0 ? 0 : x));
    b[k++] = ',';
    k += fmt_u32(b + k, (uint32_t)(y < 0 ? 0 : y));
    b[k] = 0;
    if (x >= 0 && y >= 0 && x + 8 + 8 * (int)k < 800 && y + 8 < 480) plot_text((uint16_t)(x + 8), (uint16_t)(y + 8), b, WHITE, PLOT_BG, 1);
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
            /* Pressed: two readings in a row. */
            pressed = true;
            if (cal_step >= 0) {
                started_by_press = false;
                cal_raw[cal_step][0] = rx;
                cal_raw[cal_step][1] = ry;
            } else if (message_until) {
                /* a tap while a message is up waits for it */
            } else if (!calibrated) {
                ui_start_touch_calibration();
                started_by_press = true;
            } else {
                tap(last.x, last.y);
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
        } else if (cal_step >= 0) {
            if (++cal_step == 4) finish_calibration(now);
            else draw_cal_screen();
        }
    }
}

void ui_poll(uint32_t now)
{
    touch_step(now);
    if (message_until && (int32_t)(now - message_until) >= 0) {
        message_until = 0;
        if (message_retry) {
            ui_start_touch_calibration();
        } else {
            plot_hold(false);
        }
    }
    if (!ui_owns_screen()) own_step(now);
}

#endif
