/* Prints the Si5351 writes the H firmware makes for each frequency given, one line per frequency
 * (the band carried from one to the next, as in a sweep): "f extra reg=hex,hex... reg=...", and
 * "init" for the start-up plan. "seventh=HZ" first sets where the 7th harmonic starts (0: never).
 * Checked by tests/si5351_h_check.py. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../src/h/si5351_h.h"

static void print(const char *label, int extra, const struct si5351h_write *w, int n)
{
    printf("%s %d", label, extra);
    for (int i = 0; i < n; i++) {
        printf(" %d=", w[i].reg);
        for (int k = 0; k < w[i].len; k++) printf(k ? ",%02X" : "%02X", w[i].data[k]);
    }
    printf("\n");
}

int main(int argc, char **argv)
{
    int band = SI5351H_NO_BAND;
    struct si5351h_write w[24];
    for (int i = 1; i < argc; i++) {
        if (strncmp(argv[i], "seventh=", 8) == 0) {
            si5351h_set_seventh((uint32_t)strtoul(argv[i] + 8, 0, 10));
            continue;
        }
        if (strcmp(argv[i], "init") == 0) {
            print("init", 0, w, si5351h_init_plan(w, 24));
            band = SI5351H_NO_BAND;
            continue;
        }
        uint32_t f = (uint32_t)strtoul(argv[i], 0, 10);
        int extra = 0;
        int n = si5351h_plan(f, 5000, f > SI5351H_HARMONIC_HZ ? 3 : 0, &band, &extra, w, 24);
        if (n < 0) {
            printf("%s refused\n", argv[i]);
            continue;
        }
        print(argv[i], extra, w, n);
    }
    return 0;
}
