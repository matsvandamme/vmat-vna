/* The firmware's shell on a pseudo-terminal, with the simulated receiver, so software that talks
 * to the analyser (vna.py) can be tested against the firmware's real command code. Prints the
 * terminal's path on stdout, then serves until killed. */

#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

#include "../src/common/commands.h"
#include "../src/common/detector.h"
#include "../src/common/out.h"
#include "../src/common/shell.h"
#include "stub_engine.h"
#if IMAGE >= 5
#include "../src/common/drive.h"
#include "../src/common/plot.h"
#include "../src/common/storage.h"
#include "../src/common/ui.h"
#endif

static int master;
/* Received and not yet given to the shell. */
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

/* engine_stop_requested, as on the analyser: the next byte, taken if it is a Ctrl-C. */
static bool stop_requested(void)
{
    if (head == tail) receive(0);
    if (head == tail || pending[head] != 0x03) return false;
    head++;
    return true;
}

/* engine_getc, as on the analyser: the next byte, or -1 (after waiting a little for one). */
static int next_byte(void)
{
    if (head == tail) receive(1);
    return head == tail ? -1 : (unsigned char)pending[head++];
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

/* Host only: `dut antenna|open|short|load|thru` puts that on the simulated ports, `dut errors on|off`
 * switches the simulated analyser's error terms, `dut noise {sd}` adds noise to every raw reading,
 * `dut slow {us}` makes each point take that long, and `dut count` prints how many points the
 * receiver has measured. */
static void cmd_dut(int argc, char **argv)
{
    static const char *const names[] = {"antenna", "open", "short", "load", "thru"};
    if (argc == 2 && strcmp(argv[0], "errors") == 0) {
        stub_errors = strcmp(argv[1], "on") == 0;
        return;
    }
    if (argc == 2 && strcmp(argv[0], "noise") == 0) {
        stub_noise = atof(argv[1]);
        return;
    }
#if IMAGE >= 5
    /* `dut touch {rx} {ry}` touches the simulated screen with those raw readings, `dut touch up`
     * lets go; `dut idle {n}` runs n turns of the main loop 25 ms apart, with no byte from the host
     * for longer than UI_IDLE_MS (a clock of its own that only goes forward). */
    if (argc >= 2 && strcmp(argv[0], "touch") == 0) {
        stub_touch_down = argc == 3;
        if (argc == 3) {
            stub_touch_x = (uint16_t)atoi(argv[1]);
            stub_touch_y = (uint16_t)atoi(argv[2]);
        }
        return;
    }
    if (argc == 2 && strcmp(argv[0], "idle") == 0) {
        static uint32_t clock;
        if (clock < engine_millis() + UI_IDLE_MS) clock = engine_millis() + UI_IDLE_MS;
        for (int i = atoi(argv[1]); i > 0; i--) {
            clock += 25;
            ui_poll(clock);
        }
        return;
    }
#endif
#if IMAGE >= 5
    /* `dut boot`: what a power-on does with the settings page (its touch calibration and settings). */
    if (argc == 1 && strcmp(argv[0], "boot") == 0) {
        ui_init();
        return;
    }
    /* `dut beeps`: how often the beeper was switched on; `dut backlight`: its duty in percent. */
    /* The SPI flash: `dut drive load {path}` takes its first 2 MB (the chip); `dut drive save {path}`
     * writes them; `dut drive fail {n}` cuts write n (from 0) off after its erase; `dut drive writes`
     * prints the blocks written as "block count ..."; `dut drive create {name} {path} [crc]` writes
     * that file's bytes as a new file, 1000 at a time (the crc given, or the right one). */
    /* `dut middle {n}`: the middle button goes down after n more reads (and stays down). */
    if (argc == 2 && strcmp(argv[0], "middle") == 0) {
        stub_middle_after = atoi(argv[1]);
        return;
    }
    if (argc >= 1 && strcmp(argv[0], "drive") == 0) {
        if (argc == 3 && strcmp(argv[1], "load") == 0) {
            FILE *f = fopen(argv[2], "rb");
            memset(stub_drive, 0xFF, sizeof stub_drive);
            stub_drive_present = f && fread(stub_drive, 1, sizeof stub_drive, f) > 0;
            if (f) fclose(f);
            stub_drive_writes = 0;
            stub_drive_fail_at = -1;
            memset(stub_drive_blocks_written, 0, sizeof stub_drive_blocks_written);
        } else if (argc == 3 && strcmp(argv[1], "save") == 0) {
            FILE *f = fopen(argv[2], "wb");
            if (f) {
                fwrite(stub_drive, 1, sizeof stub_drive, f);
                fclose(f);
            }
        } else if (argc == 3 && strcmp(argv[1], "fail") == 0) {
            stub_drive_fail_at = atoi(argv[2]);
        } else if (argc == 2 && strcmp(argv[1], "restarts") == 0) {
            out_u32((uint32_t)stub_restarts);
            out_crlf();
        } else if (argc == 2 && strcmp(argv[1], "writes") == 0) {
            for (int b = 0; b < 512; b++)
                if (stub_drive_blocks_written[b]) {
                    out_u32((uint32_t)b);
                    out_char(' ');
                    out_u32(stub_drive_blocks_written[b]);
                    out_char(' ');
                }
            out_crlf();
        } else if ((argc == 4 || argc == 5) && strcmp(argv[1], "create") == 0) {
            FILE *f = fopen(argv[3], "rb");
            static uint8_t data[2 << 20] __attribute__((aligned(4096)));
            size_t n = f ? fread(data, 1, sizeof data, f) : 0;
            if (f) fclose(f);
            uint32_t crc = argc == 5 ? (uint32_t)strtoul(argv[4], 0, 16) : storage_crc32(0, data, (uint32_t)n);
            const char *why = drive_create_begin(argv[2], (uint32_t)n, 0);
            for (size_t k = 0; !why && k < n; k += 1000) why = drive_create_write(data + k, (uint32_t)(n - k < 1000 ? n - k : 1000));
            if (!why) why = drive_create_finish(crc);
            out_line(why ? why : "ok");
        }
        return;
    }
    if (argc == 1 && strcmp(argv[0], "beeps") == 0) {
        out_u32((uint32_t)stub_beeps);
        out_crlf();
        return;
    }
    if (argc == 1 && strcmp(argv[0], "backlight") == 0) {
        out_u32((uint32_t)(engine_backlight_duty() * 100 + 0.5));
        out_crlf();
        return;
    }
#endif
    if (argc == 2 && strcmp(argv[0], "slow") == 0) {
        stub_slow_us = atoi(argv[1]);
        return;
    }
    if (argc == 1 && strcmp(argv[0], "count") == 0) {
        out_u32((uint32_t)stub_measurements);
        out_crlf();
        return;
    }
    for (int i = 0; argc == 1 && i < 5; i++) {
        if (strcmp(argv[0], names[i]) == 0) {
            stub_dut = (enum stub_dut)i;
            return;
        }
    }
    out_line("usage: dut antenna|open|short|load|thru | dut errors on|off | dut noise {sd} | dut slow {us} | dut count");
}

static struct shell_cmd table[64];

int main(void)
{
    /* The firmware's commands, and `dut`. */
    int n = 0;
    while (commands[n].name && n < 62) {
        table[n] = commands[n];
        n++;
    }
    table[n++] = (struct shell_cmd){"dut", "usage: dut (host tests only)", cmd_dut};
    table[n] = (struct shell_cmd){0, 0, 0};
    master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0 || grantpt(master) || unlockpt(master)) return 1;
    /* Raw on our side too: what the shell sends must arrive byte for byte. */
    int slave = open(ptsname(master), O_RDWR | O_NOCTTY);
    struct termios t;
    tcgetattr(slave, &t);
    cfmakeraw(&t);
    tcsetattr(slave, TCSANOW, &t);
    printf("%s\n", ptsname(master));
    fflush(stdout);
    detector_init(1);
    out_set(to_pty);
    shell_init(table);
    stub_stop_hook = stop_requested;
    stub_getc_hook = next_byte;
#if IMAGE >= 5
    ui_init();
#endif
    for (;;) {
        receive(-1);
        if (head == tail) {
            usleep(10000);  /* nobody has the other end open yet */
            continue;
        }
        while (head < tail) {
#if IMAGE >= 5
            ui_byte(engine_millis());
#endif
            shell_input(pending[head++]);
        }
#if IMAGE >= 5
        plot_flush();  /* as the analyser's main loop would draw before the next command */
#endif
    }
}
