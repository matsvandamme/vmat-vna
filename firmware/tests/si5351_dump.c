/* Prints the Si5351 writes the firmware makes for each frequency given, one line per frequency:
 * "f reg=hex,hex... reg=..." with the band carried from one frequency to the next, as in a sweep.
 * "init" and "off" print those plans. Compared against tests/si5351_ref.py by firmware/test.sh. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../src/common/si5351.h"

static void print(const char *label, const struct si5351_write *w, int n)
{
    printf("%s", label);
    for (int i = 0; i < n; i++) {
        printf(" %d=", w[i].reg);
        for (int k = 0; k < w[i].len; k++) printf(k ? ",%02X" : "%02X", w[i].data[k]);
    }
    printf("\n");
}

int main(int argc, char **argv)
{
    enum si5351_band band = SI5351_BAND_NONE;
    struct si5351_write w[16];
    for (int i = 1; i < argc; i++) {
        int n;
        if (strcmp(argv[i], "init") == 0) {
            n = si5351_init_plan(w, 16);
        } else if (strcmp(argv[i], "off") == 0) {
            n = si5351_off_plan(w, 16, &band);
        } else {
            n = si5351_plan((uint32_t)strtoul(argv[i], NULL, 10), 12000, 0, &band, w, 16);
        }
        print(argv[i], w, n < 0 ? 0 : n);
    }
    return 0;
}
