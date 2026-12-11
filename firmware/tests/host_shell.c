/* The firmware's shell on a pseudo-terminal, with the simulated receiver, so software that talks
 * to the analyser (vna.py) can be tested against the firmware's real command code. Prints the
 * terminal's path on stdout, then serves until killed. */

#include <fcntl.h>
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

static int master;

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
 * and `dut count` prints how many points the receiver has measured. */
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
    out_line("usage: dut antenna|open|short|load|thru | dut errors on|off | dut noise {sd} | dut count");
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
    char buf[256];
    for (;;) {
        ssize_t n = read(master, buf, sizeof buf);
        if (n < 0) {
            usleep(10000);  /* nobody has the other end open yet */
            continue;
        }
        for (ssize_t i = 0; i < n; i++) shell_input(buf[i]);
    }
}
