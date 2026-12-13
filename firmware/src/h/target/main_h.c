/* The NanoVNA-H open firmware (docs/h-firmware.md): the board, USB, the receiver, then the shell
 * for ever, with the watchdog fed each turn. */
#include <stdint.h>

#include "../../common/out.h"
#include "../../common/shell.h"
#include "../../target/usb_cdc.h"
#include "../commands_h.h"
#include "../screen_h.h"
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
    screen_h_draw();
    uint32_t beat = millis();
#if IMAGE >= 5
    uint32_t last_byte = 0;
    uint8_t jog_was = board_jog();
    uint32_t jog_at = 0;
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
        /* The jog switch's push, once a press (50 ms settled): the other screen. */
        uint8_t jog = board_jog();
        if (jog != jog_was && millis() - jog_at > 50) {
            if ((jog & JOG_PUSH) && !(jog_was & JOG_PUSH)) screen_h_toggle();
            jog_was = jog;
            jog_at = millis();
        }
#endif
        screen_h_poll(millis());
        /* Alive: the LED flashes for 50 ms every 2 s (and stays lit through a scan). */
        uint32_t t = millis() - beat;
        if (t >= 2000) beat = millis();
        else board_led(t < 50);
    }
}
