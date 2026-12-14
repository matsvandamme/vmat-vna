/* The NanoVNA-H's touch panel (image 5): the F V2's calibration (src/common/ui.c) on 320 x 240.
 * Screen = a . (rx, ry, 1) for x and for y, a in 16.16 fixed point, solved through the first three
 * crosses; the fourth must land within 6 pixels of its cross through that answer. */
#include "touch_h.h"

#ifndef IMAGE
#define IMAGE 5
#endif
#if IMAGE >= 5

#include <string.h>

#include "../common/out.h"
#include "h_engine.h"
#include "screen_h.h"
#include "settings_h.h"

#define ONE 65536
#define BG SCREEN_RGB(0, 0, 0)
#define WHITE SCREEN_RGB(240, 240, 240)
#define DIM SCREEN_RGB(150, 150, 150)
#define WARN SCREEN_RGB(255, 150, 60)

static int32_t coef[6];
static bool calibrated;
static bool down;                /* the panel was pressed at the last poll */
static int presses;              /* polls in a row it has read pressed */
static uint16_t last_rx, last_ry;
static int16_t last_x = -1, last_y = -1;

static const int16_t cross[4][2] = {{32, 32}, {288, 32}, {32, 208}, {288, 208}};
static int step = -1;            /* the cross being tapped, or -1 */
static uint16_t cal_raw[4][2];
static uint32_t message_until;   /* a message stays up until then (0: none) */
static bool message_retry;       /* after it, the crosses again */

void touch_h_init(bool ok, const int32_t c[6])
{
    calibrated = ok;
    if (ok) memcpy(coef, c, sizeof coef);
}

bool touch_h_calibrated(int32_t c[6])
{
    if (calibrated) memcpy(c, coef, sizeof coef);
    return calibrated;
}

bool touch_h_owns_screen(void) { return step >= 0 || message_until != 0; }

void touch_h_last(uint16_t *rx, uint16_t *ry, int16_t *x, int16_t *y)
{
    *rx = last_rx;
    *ry = last_ry;
    *x = last_x;
    *y = last_y;
}

static void map(uint16_t rx, uint16_t ry, int16_t *x, int16_t *y)
{
    int64_t sx = ((int64_t)coef[0] * rx + (int64_t)coef[1] * ry + coef[2]) / ONE;
    int64_t sy = ((int64_t)coef[3] * rx + (int64_t)coef[4] * ry + coef[5]) / ONE;
    *x = (int16_t)(sx < -999 ? -999 : sx > 9999 ? 9999 : sx);
    *y = (int16_t)(sy < -999 ? -999 : sy > 9999 ? 9999 : sy);
}

static void center(uint16_t y, const char *t, uint16_t color)
{
    size_t n = strlen(t);
    screen_h_text((uint16_t)(n * 8 < H_SCREEN_W ? (H_SCREEN_W - n * 8) / 2 : 0), y, t, color, BG, 1);
}

static void draw_crosses(void)
{
    h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);
    center(96, "Touch calibration", WHITE);
    char b[40] = "Tap the centre of the cross: ? of 4";
    b[29] = (char)('1' + step);
    center(112, b, DIM);
    if (step > 0) {
        /* The last tap's raw reading, so a panel that doesn't answer shows. */
        size_t k = 0;
        memcpy(b, "last tap: raw ", 14);
        k = 14;
        k += fmt_u32(b + k, cal_raw[step - 1][0]);
        b[k++] = ' ';
        k += fmt_u32(b + k, cal_raw[step - 1][1]);
        b[k] = 0;
        center(128, b, DIM);
    }
    int x = cross[step][0], y = cross[step][1];
    h_screen_fill((uint16_t)(x - 10), (uint16_t)y, 21, 1, WHITE);
    h_screen_fill((uint16_t)x, (uint16_t)(y - 10), 1, 21, WHITE);
    h_screen_fill((uint16_t)(x - 1), (uint16_t)(y - 1), 3, 3, WARN);
}

void touch_h_start_calibration(void)
{
    step = 0;
    message_until = 0;
    draw_crosses();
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

static void message(uint32_t now, const char *line1, const char *line2, uint16_t color, bool retry)
{
    h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);
    center(104, line1, color);
    if (line2) center(120, line2, DIM);
    message_until = now + 1500;
    if (!message_until) message_until = 1;
    message_retry = retry;
}

static void finish(uint32_t now)
{
    int32_t a[6];
    step = -1;
    if (!solve(a)) {
        message(now, "That didn't work", "the taps were too close: again", WARN, true);
        return;
    }
    /* The fourth tap must land on its cross through what the first three gave. */
    int32_t keep[6];
    memcpy(keep, coef, sizeof keep);
    memcpy(coef, a, sizeof coef);
    int16_t x, y;
    map(cal_raw[3][0], cal_raw[3][1], &x, &y);
    int dx = x - cross[3][0], dy = y - cross[3][1];
    if (dx * dx + dy * dy > 6 * 6) {
        memcpy(coef, keep, sizeof coef);
        message(now, "That didn't fit", "the fourth tap missed: again", WARN, true);
        return;
    }
    calibrated = true;
    const char *why = settings_h_save();
    message(now, "Touch calibrated", why ? why : "kept in flash", why ? WARN : WHITE, false);
}

bool touch_h_poll(uint32_t now, int16_t *x, int16_t *y)
{
    if (message_until && (int32_t)(now - message_until) >= 0) {
        message_until = 0;
        if (message_retry) touch_h_start_calibration();
        else screen_h_redraw();
    }
    uint16_t rx, ry;
    bool pressed = h_touch_raw(&rx, &ry);
    if (!pressed) {
        down = false;
        presses = 0;
        return false;
    }
    /* Two readings pressed in a row, then one tap per press. */
    if (down || ++presses < 2) return false;
    down = true;
    last_rx = rx;
    last_ry = ry;
    if (step >= 0) {
        cal_raw[step][0] = rx;
        cal_raw[step][1] = ry;
        if (++step < 4) draw_crosses();
        else finish(now);
        return false;
    }
    if (message_until) return false;
    if (!calibrated) {
        touch_h_start_calibration();
        return false;
    }
    map(rx, ry, &last_x, &last_y);
    *x = last_x;
    *y = last_y;
    return true;
}
#endif
