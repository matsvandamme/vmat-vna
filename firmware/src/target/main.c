/* The open firmware's start: display, USB serial port with the shell, and in image 2 the receiver.
 * Licensed GPL-3.0-or-later (firmware/LICENSE). */

#include <string.h>

#include "../common/commands.h"
#include "../common/engine.h"
#include "../common/out.h"
#include "../common/shell.h"
#include "../common/sweep.h"
#if IMAGE >= 4
#include "../common/storage.h"
#endif
#if IMAGE >= 5
#include "../common/plot.h"
#include "../common/ui.h"
#include "touch.h"
#endif
#include "../common/version.h"
#include "board.h"
#include "lcd.h"
#include "usb_cdc.h"
#if IMAGE >= 2
#include "receiver.h"
#endif

#define FG RGB565(240, 240, 240)
#define DIM RGB565(150, 150, 150)
#define ACCENT RGB565(124, 155, 255)
#define BG 0
#define SCALE 2
#define ROW(n) ((uint16_t)(16 + (n) * 24))

static void line(int row, const char *label, const char *value, uint16_t color)
{
    uint16_t x = lcd_text(16, ROW(row), label, DIM, BG, SCALE);
    x = lcd_text(x, ROW(row), value, color, BG, SCALE);
    lcd_fill(x, ROW(row), (uint16_t)(LCD_WIDTH - x), 16, BG);  /* clears what a longer value left */
}

static void hex_line(int row, const char *label, uint32_t v, int digits)
{
    char b[12];
    b[fmt_hex(b, v, digits)] = 0;
    line(row, label, b, FG);
}

#if IMAGE >= 5
/* Below the sweep screen, once it is up: the USB link, the calibration and the averaging. */
static void footer(void)
{
    char b[80];
    size_t n = 0;
    const char *usb = usb_cdc_configured() ? "USB connected" : "USB waiting";
    memcpy(b, usb, strlen(usb));
    n += strlen(usb);
    const char *cal = cal_is_on() ? "  cal on" : cal_is_done() ? "  cal off" : "  no cal";
    memcpy(b + n, cal, strlen(cal));
    n += strlen(cal);
    int slot = storage_slot_in_use();
    if (slot >= 0 && cal_is_done()) {
        memcpy(b + n, " (slot ", 7);
        n += 7;
        b[n++] = (char)('0' + slot);
        b[n++] = ')';
    }
    memcpy(b + n, "  avg ", 6);
    n += 6;
    n += fmt_u32(b + n, sweep_averaging());
    /* The battery, read every 5 s (100 conversions). */
    static uint32_t mv, next_mv;
    if (millis() >= next_mv) {
        next_mv = millis() + 5000;
        mv = engine_battery_mv();
    }
    if (mv) {
        memcpy(b + n, "  ", 2);
        n += 2;
        n += fmt_fixed(b + n, mv / 1000.0, 2);
        memcpy(b + n, " V", 3);
    } else {
        b[n] = 0;
    }
    struct ui_touch t = ui_last_touch();
    if (t.down) {
        /* While touched: the touch controller's raw reading, and where that is on the screen. */
        n = 0;
        memcpy(b, "touch: raw ", 11);
        n = 11;
        n += fmt_u32(b + n, t.rx);
        b[n++] = ' ';
        n += fmt_u32(b + n, t.ry);
        int32_t a[6];
        if (ui_touch_calibrated(a)) {
            memcpy(b + n, "  at ", 5);
            n += 5;
            n += fmt_u32(b + n, (uint32_t)(t.x < 0 ? 0 : t.x));
            b[n++] = ',';
            n += fmt_u32(b + n, (uint32_t)(t.y < 0 ? 0 : t.y));
        }
        b[n] = 0;
    }
    uint16_t x = lcd_text(8, PLOT_FOOTER_TOP + 2, b, DIM, BG, SCALE);
    lcd_fill(x, PLOT_FOOTER_TOP + 2, (uint16_t)(LCD_WIDTH - x), 16, BG);
}
#endif

#if IMAGE >= 5
/* -1, 1 or 0 for the side buttons in `b`: left, right, neither or both. */
static int side(uint8_t b)
{
    return ((b & BUTTON_RIGHT) ? 1 : 0) - ((b & BUTTON_LEFT) ? 1 : 0);
}

/* The middle button steps through the views; the side buttons step the active marker a point
 * left or right. A button counts once it reads the same twice, 10 ms apart; it acts when pressed.
 * A side button held steps again each time the screen has been drawn (a step redraws it: on a
 * timer the drawing would start over and over and show nothing), by more points the longer it is
 * held. */
static void buttons(void)
{
    static uint32_t next, held_since;
    static uint8_t last, stable;
    if (millis() < next) return;
    next = millis() + 10;
    uint8_t now = board_buttons();
    if (now == last && now != stable) {
        uint8_t pressed = (uint8_t)(now & ~stable);
        stable = now;
        if (pressed & BUTTON_MIDDLE) plot_set_view((enum plot_view)((plot_view() + 1) % PLOT_VIEWS));
        if (side(pressed) && !ui_owns_screen()) {
            plot_marker_step(side(pressed));
            held_since = millis();
        }
    } else if (now == stable && side(stable) && !ui_owns_screen() && !plot_drawing() && millis() - held_since > 400) {
        uint32_t held = millis() - held_since;
        plot_marker_step(side(stable) * (held > 4000 ? 10 : held > 2500 ? 5 : held > 1200 ? 2 : 1));
    }
    last = now;
}
#endif

static void status(void)
{
#if IMAGE >= 5
    if (plot_shown() || ui_owns_screen()) return footer();
#endif
    char b[48];
    size_t n = fmt_u32(b, millis() / 1000);
    memcpy(b + n, " s", 3);
    line(8, "Running:   ", b, FG);
    line(9, "USB:       ", usb_cdc_configured() ? "connected" : "waiting for the host", usb_cdc_configured() ? ACCENT : DIM);
#if IMAGE >= 2
    n = fmt_u32(b, receiver_last_freq());
    memcpy(b + n, " Hz", 4);
#if IMAGE >= 3
    if (sweep_averaging() > 1) {
        n += 3;
        memcpy(b + n, ", averaging ", 12);
        n += 12;
        b[n + fmt_u32(b + n, sweep_averaging())] = 0;
    }
#endif
    line(11, "Last point:", b, FG);
#endif
#if IMAGE >= 3
    /* The calibration: what is taken, and whether it is in use. */
    n = 0;
    for (int k = 0; k < CAL_STANDARDS; k++) {
        if (!(cal_taken() & (1u << k))) continue;
        size_t w = strlen(cal_words[k]);
        memcpy(b + n, cal_words[k], w);
        n += w;
        b[n++] = ' ';
    }
    const char *state = cal_is_on() ? (IMAGE >= 4 ? "- on" : "- on (RAM)") : cal_is_done() ? "- off" : n ? "- not done" : "none";
    memcpy(b + n, state, strlen(state) + 1);
    line(12, "Calibration:", b, cal_is_on() ? ACCENT : FG);
#endif
}

int main(void)
{
    watchdog_start_of_run();
    board_init();
    backlight_init();
    /* USB first: whatever the display or the receiver does, the shell is there. */
    usb_cdc_init();
    out_set(usb_cdc_write);
    shell_init(commands);
    uint32_t id = lcd_init();

    lcd_text(16, ROW(0), "NanoVNA-F V2 open firmware", ACCENT, BG, 3);
    line(2, "Version:   ", FW_VERSION_STRING, FG);
#if IMAGE == 1
    line(3, "Image:     ", "1, display and USB only", FG);
#elif IMAGE == 2
    line(3, "Image:     ", "2, receiver diagnostics (raw, no calibration)", FG);
#elif IMAGE == 3
    line(3, "Image:     ", "3, sweeps and calibration (kept in RAM)", FG);
#elif IMAGE == 4
    line(3, "Image:     ", "4, sweeps, calibration and saved slots", FG);
#else
    line(3, "Image:     ", "5, image 4 and the sweep on this screen", FG);
#endif
    hex_line(4, "Panel ID:  ", id, 6);
    hex_line(5, "MCU ID:    ", engine_mcu_idcode(), 8);
    char uid[25];
    engine_uid(uid);
    line(6, "Unique ID: ", uid, FG);
    line(7, "Clock:     ", board_has_crystal() ? "72 MHz from the 12 MHz crystal" : "NO CRYSTAL: 8 MHz internal, no USB",
         board_has_crystal() ? FG : RGB565(255, 90, 80));
    line(13, "", "GPL-3.0-or-later. Serial: help, info, version.", DIM);

#if IMAGE >= 2
    bool synth = receiver_init();
    line(10, "Si5351:    ", synth ? "answers on I2C" : "NO ANSWER on I2C", synth ? FG : RGB565(255, 90, 80));
    double g[4];
    engine_gains(g, true);
#if IMAGE >= 4
    /* The stock firmware starts calibrated: this one loads slot 0 when it holds one of its own. */
    const char *ignored;
    storage_recall(0, &ignored);
#endif
#if IMAGE >= 5
    touch_init();
    beeper_init();
    ui_init();
#endif
#endif

    uint32_t next = 0;
    watchdog_arm();
    for (;;) {
        watchdog_feed();
        watchdog_stage(STAGE("SHEL"));
        int c = usb_cdc_getc();
        if (c >= 0) {
#if IMAGE >= 5
            ui_byte(millis());
#endif
            shell_input((char)c);
            continue;
        }
#if IMAGE >= 5
        watchdog_stage(STAGE("BUTN"));
        buttons();
        watchdog_stage(STAGE("PLOT"));
        plot_poll();
        watchdog_stage(STAGE("UI  "));
        ui_poll(millis());
#endif
        if (millis() >= next) {
            next = millis() + 500;
            watchdog_stage(STAGE("STAT"));
            status();
        }
    }
}
