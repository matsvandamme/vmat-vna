/* The NanoVNA-H open firmware (docs/h-firmware.md): the board, USB, the receiver, then the shell
 * for ever, with the watchdog fed each turn. */
#include <stdint.h>

#include "../../common/out.h"
#include "../../common/shell.h"
#include "../../target/usb_cdc.h"
#include "../commands_h.h"
#include "../menu_h.h"
#include "../plot_h.h"
#include "../screen_h.h"
#include "../settings_h.h"
#include "../touch_h.h"
#include "board_h.h"
#include "engine_h.h"

static void to_usb(const char *s, size_t n) { usb_cdc_write(s, n); }

int main(void)
{
    board_init();
    watchdog_arm();  /* from here on, a hang ends in a restart (and counts as a start that failed) */
    usb_cdc_init();
    out_set(to_usb);
    commands_h_init();
    engine_h_init();
#if IMAGE >= 4
    /* As the F V2's (and the stock firmwares): it starts calibrated, slot 0's calibration and
     * range loaded when the slot holds one of this firmware's (empty or damaged: nothing). */
    (void)commands_h_recall(0);
#endif
#if IMAGE >= 5
    settings_h_load();  /* the touch calibration, the view and the plots, as kept */
#endif
    screen_h_draw();
    uint32_t beat = millis();
#if IMAGE >= 5
    uint32_t last_byte = 0, last_touch = 0;
    bool push_long = false;
#endif
    for (;;) {
        watchdog_feed();
        watchdog_stage(STAGE("SHEL"));
        int c = usb_cdc_getc();
        if (c >= 0) shell_input((char)c);
        board_run_ok();
#if IMAGE >= 5
        if (c >= 0) last_byte = millis();
        /* Its own sweep, a point a turn, while no host has sent a byte for 5 s (or none is there). */
        if (!usb_cdc_configured() || millis() - last_byte > 5000) {
            watchdog_stage(STAGE("OWN "));
            commands_h_own_step();
        }
        /* The jog switch (read by the tick, nothing lost while a drawing runs). In the menu: the
         * switch's down moves the outline up and its up down (as the owner's H wants it), a push
         * chooses. Otherwise, as the F V2's buttons: up and down step the active marker right and
         * left, a short push switches between the sweep and the Smith chart; held 0.8 s, the
         * menu. */
        uint8_t released, pressed = board_jog_take(&released);
        if (pressed & JOG_PUSH) push_long = false;  /* a new press, before its release is looked at */
        if (menu_h_open()) {
            if (pressed & JOG_DOWN) menu_h_key(MENU_UP);
            if (pressed & JOG_UP) menu_h_key(MENU_DOWN);
            if ((released & JOG_PUSH) && !push_long) menu_h_key(MENU_PUSH);
        } else {
            if (pressed & JOG_UP) plot_h_marker_step(1);
            if (pressed & JOG_DOWN) plot_h_marker_step(-1);
            if ((released & JOG_PUSH) && !push_long) screen_h_toggle();
        }
        if (!push_long && board_push_held_ms() > 800) {
            push_long = true;  /* its release does nothing more */
            if (!menu_h_open()) menu_h_show();
            else menu_h_close();  /* held again: closed, as a tap beside it closes it on the F V2 */
        }
        /* The touch panel, every 20 ms: a tap as on the F V2 (the first on an uncalibrated panel
         * starts the crosses). */
        if (millis() - last_touch >= 20) {
            last_touch = millis();
            int16_t tx, ty;
            if (touch_h_poll(last_touch, &tx, &ty)) screen_h_tap(tx, ty);
        }
#endif
        screen_h_poll(millis());
        /* Alive: the LED flashes for 50 ms every 2 s (and stays lit through a scan). */
        uint32_t t = millis() - beat;
        if (t >= 2000) beat = millis();
        else board_led(t < 50);
    }
}
