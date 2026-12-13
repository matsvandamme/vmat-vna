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
    for (;;) {
        watchdog_feed();
        watchdog_stage(STAGE("SHEL"));
        int c = usb_cdc_getc();
        if (c >= 0) shell_input((char)c);
        board_run_ok();
        screen_h_poll(millis());
        /* Alive: the LED flashes for 50 ms every 2 s (and stays lit through a scan). */
        uint32_t t = millis() - beat;
        if (t >= 2000) beat = millis();
        else board_led(t < 50);
    }
}
