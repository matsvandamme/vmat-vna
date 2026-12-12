#include "files.h"

#if IMAGE >= 5  /* the sweep on the screen is image 5's */

#include <string.h>

#include "drive.h"
#include "out.h"
#include "plot.h"
#include "storage.h"
#include "version.h"

/* Line k of the file: three lines of header, then a point a line. Returns its length. */
static size_t line(uint16_t k, bool raw, bool s2p, uint16_t points, char *b)
{
    size_t n = 0;
    if (k == 0) {
        static const char head[] = "! VMAT VNA open firmware " FW_VERSION_STRING ", NanoVNA-F V2\n";
        memcpy(b, head, sizeof head - 1);
        return sizeof head - 1;
    }
    if (k == 1) {
        memcpy(b, "! ", 2);
        n = 2 + fmt_u32(b + 2, points);
        const char *what = raw ? " points, raw (uncorrected)\n" : " points, corrected by the analyser\n";
        memcpy(b + n, what, strlen(what));
        return n + strlen(what);
    }
    if (k == 2) {
        static const char opt[] = "# HZ S RI R 50\n";
        memcpy(b, opt, sizeof opt - 1);
        return sizeof opt - 1;
    }
    uint32_t hz;
    struct cplx s11, s21;
    plot_file_point((uint16_t)(k - 3), &hz, &s11, &s21);
    n = fmt_u32(b, hz);
    double v[8] = {s11.re, s11.im, s21.re, s21.im, 0, 0, 0, 0};
    for (int i = 0; i < (s2p ? 8 : 2); i++) {
        b[n++] = ' ';
        n += fmt_fixed(b + n, v[i], 7);
    }
    b[n++] = '\n';
    return n;
}

/* The highest number among the SWEEPnnn files in the root. */
static void highest(const char *name, uint32_t size, uint8_t attributes, uint16_t cluster, void *ctx)
{
    (void)size;
    (void)attributes;
    (void)cluster;
    uint32_t *top = ctx;
    if (strncmp(name, "SWEEP", 5) != 0 || strlen(name) != 12 || name[8] != '.') return;
    uint32_t n = 0;
    for (int i = 5; i < 8; i++) {
        if (name[i] < '0' || name[i] > '9') return;
        n = n * 10 + (uint32_t)(name[i] - '0');
    }
    if (n > *top) *top = n;
}

const char *files_save_sweep(char name[13])
{
    bool raw, s2p;
    uint16_t points = plot_file_points(&raw, &s2p);
    if (points < 2) return "no sweep on the screen yet";
    if (drive_has("UPDATE.BIN")) return FILES_UPDATE_WAITING;
    uint32_t top = 0;
    if (drive_list(highest, &top) < 0) return "the drive can't be read";
    if (top >= 999) return "SWEEP999 is taken: delete some files first";
    memcpy(name, "SWEEP", 5);
    name[5] = (char)('0' + (top + 1) / 100);
    name[6] = (char)('0' + (top + 1) / 10 % 10);
    name[7] = (char)('0' + (top + 1) % 10);
    memcpy(name + 8, s2p ? ".S2P" : ".S1P", 5);

    /* Twice through the same lines: their length and CRC first (the writer needs the size before
     * the bytes), then the bytes, whose CRC the writer checks against the first. */
    char b[160];
    uint32_t size = 0, crc = 0;
    uint16_t lines = (uint16_t)(points + 3);
    for (uint16_t k = 0; k < lines; k++) {
        size_t n = line(k, raw, s2p, points, b);
        size += (uint32_t)n;
        crc = storage_crc32(crc, (const uint8_t *)b, (uint32_t)n);
    }
    const char *why = drive_create_begin(name, size, FILES_KEEP_FREE);
    for (uint16_t k = 0; !why && k < lines; k++) {
        size_t n = line(k, raw, s2p, points, b);
        why = drive_create_write((const uint8_t *)b, (uint32_t)n);
    }
    if (!why) why = drive_create_finish(crc);
    if (why) drive_create_abandon();
    return why;
}

#endif
