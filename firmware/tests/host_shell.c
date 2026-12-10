/* The firmware's shell on a pseudo-terminal, with the simulated receiver, so software that talks
 * to the analyser (vna.py) can be tested against the firmware's real command code. Prints the
 * terminal's path on stdout, then serves until killed. */

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <termios.h>
#include <unistd.h>

#include "../src/common/commands.h"
#include "../src/common/detector.h"
#include "../src/common/out.h"
#include "../src/common/shell.h"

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

int main(void)
{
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
    shell_init(commands);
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
