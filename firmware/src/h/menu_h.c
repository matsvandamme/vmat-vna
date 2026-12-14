#include "menu_h.h"

#include <string.h>

#include "../common/out.h"
#include "commands_h.h"
#include "h_engine.h"
#include "screen_h.h"

#ifndef IMAGE
#define IMAGE 5
#endif
#if IMAGE >= 5

#define BG SCREEN_RGB(0, 0, 0)
#define TEXT SCREEN_RGB(240, 240, 240)
#define DIM SCREEN_RGB(150, 150, 150)
#define CHOSEN SCREEN_RGB(40, 70, 130)
#define TITLE SCREEN_RGB(255, 214, 10)
#define ROW_H 18
#define FIRST_ROW 28

/* The ranges a press gives: the bands an antenna is tuned for, and all of the H's. */
static const struct {
    const char *name;
    uint32_t start, stop;
} presets[] = {
    {"868 MHz ISM", 818000000u, 918000000u},
    {"433 MHz ISM", 383000000u, 483000000u},
    {"2 m band", 140000000u, 150000000u},
    {"70 cm band", 420000000u, 450000000u},
    {"HF 1-30 MHz", 1000000u, 30000000u},
    {"All: 0.05-1500 MHz", 50000u, 1500000000u},
};
#define PRESETS (int)(sizeof presets / sizeof presets[0])
enum { ITEM_POINTS = PRESETS, ITEM_CAL, ITEM_CLOSE, ITEMS };

static bool open;
static int at;

bool menu_h_open(void) { return open; }

static void item_text(int i, char *b, size_t n)
{
    b[0] = 0;
    if (i < PRESETS) {
        strncpy(b, presets[i].name, n - 1);
        b[n - 1] = 0;
        return;
    }
    uint32_t start, stop;
    uint16_t points;
    commands_h_sweep(&start, &stop, &points);
    const char *t = 0;
    char num[8];
    switch (i) {
    case ITEM_POINTS:
        num[fmt_u32(num, points)] = 0;
        strcpy(b, "Points: ");
        strcat(b, num);
        return;
    case ITEM_CAL: {
        int c = commands_h_cal_state();
        t = c < 0 ? "Calibration: none" : c ? "Calibration: on" : "Calibration: off";
        break;
    }
    default:
        t = "Close";
        break;
    }
    strncpy(b, t, n - 1);
    b[n - 1] = 0;
}

static void draw_row(int i)
{
    char b[32];
    item_text(i, b, sizeof b);
    uint16_t y = (uint16_t)(FIRST_ROW + i * ROW_H), bg = i == at ? CHOSEN : BG;
    h_screen_fill(0, y, H_SCREEN_W, ROW_H, bg);
    screen_h_text(12, (uint16_t)(y + 5), b, TEXT, bg, 1);
}

void menu_h_show(void)
{
    open = true;
    at = 0;
    h_screen_fill(0, 0, H_SCREEN_W, H_SCREEN_H, BG);
    screen_h_text(8, 6, "Menu", TITLE, BG, 2);
    screen_h_text(80, 10, "up/down, push: choose", DIM, BG, 1);
    for (int i = 0; i < ITEMS; i++) draw_row(i);
}

static void close_menu(void)
{
    open = false;
    screen_h_redraw();
}

void menu_h_key(enum menu_key k)
{
    if (!open) return;
    if (k == MENU_UP || k == MENU_DOWN) {
        int was = at;
        at = (at + (k == MENU_DOWN ? 1 : ITEMS - 1)) % ITEMS;
        draw_row(was);
        draw_row(at);
        return;
    }
    uint32_t start, stop;
    uint16_t points;
    commands_h_sweep(&start, &stop, &points);
    if (at < PRESETS) {
        commands_h_set_sweep(presets[at].start, presets[at].stop, points);
        close_menu();
    } else if (at == ITEM_POINTS) {
        commands_h_set_sweep(start, stop, points == H_MAX_POINTS ? 51 : H_MAX_POINTS);
        draw_row(at);
    } else if (at == ITEM_CAL) {
        int c = commands_h_cal_state();
        if (c >= 0) commands_h_cal_switch(!c);
        draw_row(at);
    } else {
        close_menu();
    }
}

void menu_h_tap(int x, int y)
{
    (void)x;
    if (!open) return;
    int i = y < FIRST_ROW ? -1 : (y - FIRST_ROW) / ROW_H;
    if (i < 0 || i >= ITEMS) {
        close_menu();  /* a tap beside the menu closes it, as on the F V2 */
        return;
    }
    int was = at;
    at = i;
    draw_row(was);
    menu_h_key(MENU_PUSH);
}
#endif
