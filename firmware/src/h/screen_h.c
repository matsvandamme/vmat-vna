#include "screen_h.h"

#include <string.h>

#include "../common/font8x8.h"
#include "../common/out.h"
#include "commands_h.h"
#include "h_engine.h"
#include "version_h.h"
#if IMAGE >= 5
#include "menu_h.h"
#include "plot_h.h"
#include "touch_h.h"
#endif

#define BG SCREEN_RGB(0, 0, 0)
#define TITLE SCREEN_RGB(255, 214, 10)
#define TEXT SCREEN_RGB(240, 240, 240)
#define DIM SCREEN_RGB(150, 150, 150)
#define GOOD SCREEN_RGB(110, 220, 110)
#define WAIT SCREEN_RGB(255, 150, 60)

#define LINE_X 8
#define LABEL_W 80  /* the values start here: ten characters in */
#define FIRST_LINE 64
#define LINE_H 14

uint16_t screen_h_text(uint16_t x, uint16_t y, const char *s, uint16_t fg, uint16_t bg, uint8_t scale)
{
    /* A glyph's row at a time: 32 bytes of stack, not 512 (the Smith chart draws text deep in). */
    uint16_t line[16];
    if (scale < 1) scale = 1;
    if (scale > 2) scale = 2;
    uint16_t size = (uint16_t)(8 * scale);
    for (; *s && x + size <= H_SCREEN_W; s++, x = (uint16_t)(x + size)) {
        unsigned char c = (unsigned char)*s;
        if (c < FONT8X8_FIRST || c >= FONT8X8_FIRST + FONT8X8_COUNT) c = '?';
        const uint8_t *g = font8x8[c - FONT8X8_FIRST];
        for (uint8_t row = 0; row < 8; row++) {
            uint16_t *p = line;
            for (uint8_t col = 0; col < 8; col++)
                for (uint8_t sx = 0; sx < scale; sx++) *p++ = (g[row] >> col) & 1 ? fg : bg;
            for (uint8_t sy = 0; sy < scale; sy++) h_screen_blit(x, (uint16_t)(y + row * scale + sy), size, 1, line);
        }
    }
    return x;
}

/* One line of the status: its label, then its value, the rest of the line cleared. */
static void line(int n, const char *label, const char *value, uint16_t color)
{
    uint16_t y = (uint16_t)(FIRST_LINE + n * LINE_H);
    h_screen_fill(0, y, H_SCREEN_W, LINE_H, BG);
    screen_h_text(LINE_X, y, label, DIM, BG, 1);
    screen_h_text(label[0] ? LINE_X + LABEL_W : LINE_X, y, value, color, BG, 1);
}

static size_t put(char *b, size_t at, size_t n, const char *s)
{
    while (*s && at + 1 < n) b[at++] = *s++;
    b[at] = 0;
    return at;
}

#if IMAGE >= 2
static size_t put_mhz(char *b, size_t at, size_t n, uint32_t hz)
{
    char t[16];
    t[fmt_fixed(t, hz / 1e6, 3)] = 0;
    return put(b, at, n, t);
}
#endif

/* What the status lines showed last, to draw again only on a change. */
static struct {
    bool connected;
    uint32_t centivolts, scans;
    char cal[48];
    bool valid;
} shown;
static bool changed = true;
static uint32_t next_poll;

static void status_lines(void)
{
    char b[48];
    shown.connected = h_host_connected();
    line(0, "USB", shown.connected ? "a host has the port" : "waiting for a host", shown.connected ? GOOD : WAIT);
    shown.centivolts = (h_battery_mv() + 5) / 10;
    size_t k = fmt_fixed(b, shown.centivolts / 100.0, 2);
    put(b, k, sizeof b, " V");
    line(1, "Battery", b, TEXT);
    line(2, "Started", h_reset_cause(), TEXT);
#if IMAGE >= 2
    h_hw_report(b, sizeof b);
    line(3, "", b, strstr(b, "no ") ? WAIT : GOOD);
    uint32_t n, start, stop;
    uint16_t points;
    commands_h_last_scan(&n, &points, &start, &stop);
    shown.scans = n;
    if (!points) {
        line(4, "Scans", "none yet", DIM);
        line(5, "", "", TEXT);
    } else {
        k = fmt_u32(b, n);
        k = put(b, k, sizeof b, ", the last of ");
        k += fmt_u32(b + k, points);
        put(b, k, sizeof b, " points");
        line(4, "Scans", b, TEXT);
        k = put_mhz(b, 0, sizeof b, start);
        k = put(b, k, sizeof b, " - ");
        k = put_mhz(b, k, sizeof b, stop);
        put(b, k, sizeof b, " MHz");
        line(5, " ", b, TEXT);  /* under the value above */
    }
#endif
#if IMAGE >= 3
    commands_h_cal_text(shown.cal, sizeof shown.cal);
    line(6, "Cal", shown.cal, strstr(shown.cal, "cal'ed") ? GOOD : TEXT);
#endif
    shown.valid = true;
}

void screen_h_draw(void)
{
    h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);
    screen_h_text(LINE_X, 8, "VMAT open firmware", TITLE, BG, 2);
    screen_h_text(LINE_X, 30, "for the NanoVNA-H, " H_FW_VERSION_STRING, DIM, BG, 1);
    screen_h_text(LINE_X, 42, IMAGE >= 5 ? "Push the jog switch: the sweep screen" : IMAGE >= 3 ? "Scans and calibration; no sweep screen" :
                              IMAGE == 2 ? "Raw scans for the Mac; no sweep screen" : "USB only: nothing measured", DIM, BG, 1);
    status_lines();
    screen_h_text(LINE_X, 200, "Update: hold the jog switch while", DIM, BG, 1);
    screen_h_text(LINE_X, 212, "switching on, or `reset dfu`.", DIM, BG, 1);
    changed = false;
}

void screen_h_changed(void) { changed = true; }

void screen_h_poll(uint32_t now)
{
#if IMAGE >= 5
    menu_h_poll(now);
#endif
    if ((int32_t)(now - next_poll) < 0) return;
    next_poll = now + 500;
    screen_h_flush();
}

#if IMAGE >= 5
/* Image 5: the sweep screen once there is a sweep, the status screen before it; as on the F V2,
 * the jog switch's push (its middle button) goes between the sweep and the Smith chart. */
enum { VIEW_SWEEP, VIEW_SMITH, VIEWS };
static int view;
static uint32_t plotted_serial;
static bool plotted;
static uint32_t draw_ms[2];  /* the last drawing of the sweep screen and of the Smith chart */

void screen_h_draw_times(uint32_t *sweep_ms, uint32_t *smith_ms)
{
    *sweep_ms = draw_ms[0];
    *smith_ms = draw_ms[1];
}

void screen_h_redraw(void)
{
    plotted = false;
    shown.valid = false;  /* drawn whole, whichever comes */
    changed = true;
}

void screen_h_toggle(void)
{
    view = (view + 1) % VIEWS;
    screen_h_redraw();
}

int screen_h_view(void) { return view; }

void screen_h_tap(int x, int y)
{
    if (menu_h_open()) menu_h_tap(x, y);
    else if (!plot_h_place_marker(view, x, y)) menu_h_show();
}

void screen_h_set_view(int v)
{
    if (v >= 0 && v < VIEWS) view = v;
    screen_h_redraw();
}

/* True when the sweep or the Smith chart is up (and drawn again when a new sweep came). */
static bool plot_screen(void)
{
    struct h_shown s;
    commands_h_shown(&s);
    if (s.n < 2) return false;
    if (!plotted || s.serial != plotted_serial) {
        if (!plotted) h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);  /* from another screen */
        uint32_t t0 = h_millis();
        if (view == VIEW_SMITH) plot_h_draw_smith();
        else plot_h_draw();
        draw_ms[view == VIEW_SMITH] = h_millis() - t0;
        plotted = true;
        plotted_serial = s.serial;
        shown.valid = false;  /* the status screen drawn whole when it comes back */
    }
    return true;
}
#endif

void screen_h_flush(void)
{
#if IMAGE >= 5
    if (menu_h_open() || touch_h_owns_screen()) return;  /* the menu or the touch calibration has the screen */
    if (plot_screen()) return;
    plotted = false;
#endif
    if (!shown.valid) {
        screen_h_draw();
        return;
    }
    if (!changed && h_host_connected() == shown.connected && (h_battery_mv() + 5) / 10 == shown.centivolts) return;
    status_lines();
    changed = false;
}

void screen_h_dfu(void)
{
    h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);
    screen_h_text(LINE_X, 8, "DFU", TITLE, BG, 2);
    screen_h_text(LINE_X, 40, "Device Firmware Update mode:", TEXT, BG, 1);
    screen_h_text(LINE_X, 54, "ST's loader has the USB port.", TEXT, BG, 1);
    screen_h_text(LINE_X, 80, "To leave it, switch the analyser", DIM, BG, 1);
    screen_h_text(LINE_X, 94, "off and on.", DIM, BG, 1);
}
