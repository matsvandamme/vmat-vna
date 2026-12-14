/* The NanoVNA-H open firmware's shell on a pseudo-terminal, with the simulated H
 * (tests/h_stub_engine.c), so vna.py can be tested against the firmware's real command code.
 * Prints the terminal's path on stdout, then serves until killed. */

#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

#include "../src/common/out.h"
#include "../src/common/shell.h"
#include "../src/h/commands_h.h"
#include "../src/h/h_engine.h"
#include "../src/h/menu_h.h"
#include "../src/h/screen_h.h"
#include "../src/h/touch_h.h"
#include "h_stub_engine.h"

static int master;
static char pending[4096];
static size_t head, tail;

static void receive(int timeout_ms)
{
    if (head == tail) head = tail = 0;
    struct pollfd p = {master, POLLIN, 0};
    if (tail == sizeof pending || poll(&p, 1, timeout_ms) <= 0) return;
    ssize_t n = read(master, pending + tail, sizeof pending - tail);
    if (n > 0) tail += (size_t)n;
}

static bool stop_requested(void)
{
    if (head == tail) receive(0);
    if (head == tail || pending[head] != 0x03) return false;
    head++;
    return true;
}

static void to_pty(const char *s, size_t n)
{
    while (n) {
        ssize_t k = write(master, s, n);
        if (k <= 0) return;
        s += k;
        n -= (size_t)k;
    }
}

/* Host only: `dut antenna|open|short|load|thru|none` puts that on the simulated ports, `dut errors
 * on|off` the receiver's error terms, `dut fail on|off` a receiver that doesn't answer, `dut count`
 * the points measured, `dut restarts` the restarts asked for and how many into DFU. */
static void cmd_dut(int argc, char **argv)
{
    static const char *const names[] = {"antenna", "open", "short", "load", "thru", "none"};
    if (argc == 2 && strcmp(argv[0], "errors") == 0) {
        h_stub_errors = strcmp(argv[1], "on") == 0;
        return;
    }
    if (argc == 2 && strcmp(argv[0], "fail") == 0) {
        h_stub_fail = strcmp(argv[1], "on") == 0;
        return;
    }
    if (argc == 1 && strcmp(argv[0], "count") == 0) {
        out_u32((uint32_t)h_stub_measurements);
        out_crlf();
        return;
    }
    /* `dut screen {path}`: the screen as a PPM file; `dut pixel x y`: one pixel, RGB565 in hex. */
    if (argc == 2 && strcmp(argv[0], "screen") == 0) {
        FILE *f = fopen(argv[1], "wb");
        if (f) {
            fprintf(f, "P6\n320 240\n255\n");
            for (int y = 0; y < 240; y++)
                for (int x = 0; x < 320; x++) {
                    uint16_t v = h_stub_screen[y][x];
                    unsigned char rgb[3] = {(unsigned char)((v >> 11) * 255 / 31), (unsigned char)(((v >> 5) & 63) * 255 / 63),
                                            (unsigned char)((v & 31) * 255 / 31)};
                    fwrite(rgb, 1, 3, f);
                }
            fclose(f);
        }
        return;
    }
    if (argc == 3 && strcmp(argv[0], "pixel") == 0) {
        int x = atoi(argv[1]), y = atoi(argv[2]);
        out_hex(x >= 0 && x < 320 && y >= 0 && y < 240 ? h_stub_screen[y][x] : 0, 4);
        out_crlf();
        return;
    }
#if IMAGE >= 5
    /* `dut idle {n}`: n turns of the main loop with no host busy (the own sweep a point each);
     * `dut jog`: the jog switch's push (the other screen). */
    if (argc == 2 && strcmp(argv[0], "idle") == 0) {
        for (int i = atoi(argv[1]); i > 0; i--) commands_h_own_step();
        return;
    }
    if (argc == 1 && strcmp(argv[0], "jog") == 0) {
        screen_h_toggle();
        return;
    }
    /* `dut tap {x} {y}`: a tap on the touch panel there (pressed over three polls, then let go). */
    if (argc == 3 && strcmp(argv[0], "tap") == 0) {
        h_stub_touch = true;
        h_stub_touch_x = atoi(argv[1]);
        h_stub_touch_y = atoi(argv[2]);
        for (int i = 0; i < 3; i++) {
            int16_t x, y;
            if (touch_h_poll(h_millis(), &x, &y)) screen_h_tap(x, y);
        }
        h_stub_touch = false;
        int16_t x, y;
        touch_h_poll(h_millis(), &x, &y);
        return;
    }
    /* `dut stopafter {n}`: the jog switch pushed once n more points of a menu measurement are done. */
    if (argc == 2 && strcmp(argv[0], "stopafter") == 0) {
        h_stub_push_after = atoi(argv[1]);
        return;
    }
    /* `dut menu`: a long push (the menu); `dut key up|down|push` in it. */
    if (argc == 1 && strcmp(argv[0], "menu") == 0) {
        if (menu_h_open()) menu_h_close();
        else menu_h_show();
        return;
    }
    if (argc == 2 && strcmp(argv[0], "key") == 0) {
        menu_h_key(strcmp(argv[1], "up") == 0 ? MENU_UP : strcmp(argv[1], "down") == 0 ? MENU_DOWN : MENU_PUSH);
        return;
    }
#endif
    /* `dut boot`: the screen as a start draws it (after `reset`, which the analyser would do). */
    if (argc == 1 && strcmp(argv[0], "boot") == 0) {
        screen_h_draw();
        return;
    }
    /* `dut flash fail {n}`: the n-th page written from now fails (-1: none); `dut flash writes`;
     * `dut poweroff`: what a power-off forgets (the calibration in RAM), the flash kept. */
    if (argc == 3 && strcmp(argv[0], "flash") == 0 && strcmp(argv[1], "fail") == 0) {
        int k = atoi(argv[2]);
        h_stub_flash_fail_after = k < 0 ? -1 : h_stub_flash_writes + k;
        return;
    }
    if (argc == 2 && strcmp(argv[0], "flash") == 0 && strcmp(argv[1], "writes") == 0) {
        out_u32((uint32_t)h_stub_flash_writes);
        out_crlf();
        return;
    }
    if (argc == 1 && strcmp(argv[0], "poweroff") == 0) {
        static char reset_cmd[] = "reset";
        char *args[] = {reset_cmd, NULL};
        for (int i = 0; h_commands[i].name; i++)
            if (strcmp(h_commands[i].name, "cal") == 0) h_commands[i].run(1, args);
        return;
    }
    if (argc == 1 && strcmp(argv[0], "restarts") == 0) {
        out_u32((uint32_t)h_stub_restarts);
        out_char(' ');
        out_u32((uint32_t)h_stub_dfu);
        out_crlf();
        return;
    }
    for (int i = 0; argc == 1 && i < 6; i++) {
        if (strcmp(argv[0], names[i]) == 0) {
            h_stub_dut = (enum h_stub_dut)i;
            return;
        }
    }
    out_line("usage: dut antenna|open|short|load|thru|none | dut errors on|off | dut fail on|off | dut count | dut restarts");
}

static struct shell_cmd table[48];

int main(void)
{
    int n = 0;
    while (h_commands[n].name && n < 46) {
        table[n] = h_commands[n];
        n++;
    }
    table[n++] = (struct shell_cmd){"dut", "usage: dut (host tests only)", cmd_dut};
    table[n] = (struct shell_cmd){0, 0, 0};
    master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0 || grantpt(master) || unlockpt(master)) return 1;
    int slave = open(ptsname(master), O_RDWR | O_NOCTTY);
    struct termios t;
    tcgetattr(slave, &t);
    cfmakeraw(&t);
    tcsetattr(slave, TCSANOW, &t);
    printf("%s\n", ptsname(master));
    fflush(stdout);
    out_set(to_pty);
    shell_init(table);
    h_stub_stop_hook = stop_requested;
    screen_h_draw();
    for (;;) {
        receive(100);
        screen_h_poll(h_millis());
        if (head == tail) {
            usleep(10000);
            continue;
        }
        while (head < tail) shell_input(pending[head++]);
        screen_h_flush();  /* as the main loop would draw before the next command */
    }
}
