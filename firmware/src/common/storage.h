/* The calibration slots in internal flash (image 4): slot n at the stock firmware's slot n
 * address, 30 KB apart from 0x08048800, using only the pages a calibration needs.
 *
 * A slot: a 32-byte header (magic, version, the sweep, which standards, the payload's length and
 * CRC-32), then the raw readings of each standard taken, as float pairs, in the order open, short,
 * load, through, isolation. The magic is not the stock firmware's (0x434F4E86), so the stock
 * firmware takes these slots for empty, and a stock slot is empty to this firmware. */
#ifndef STORAGE_H
#define STORAGE_H

#include <stdbool.h>
#include <stdint.h>

#define STORAGE_SLOTS 7
#define STORAGE_BASE 0x08048800u
#define STORAGE_SLOT_SPACING 0x7800u  /* 30 KB, as the stock firmware's slots */
#define STORAGE_MAGIC 0x33414D56u     /* "VMA3" */
#define STORAGE_VERSION 1u

/* Keeps the calibration in use in a slot. Returns NULL, or why not. */
const char *storage_save(int slot);

/* Loads a slot's calibration and its sweep and switches it on. Returns 0, 1 when the slot holds
 * none of this firmware's calibrations (empty, or a stock one: nothing changes), or -1 when it
 * holds one that is damaged (*why says how; nothing changes). */
int storage_recall(int slot, const char **why);

/* Image 5's settings page (FLASH_SETTINGS_PAGE), under its own magic and a CRC-32: the touch
 * calibration as six coefficients (screen x = (a0 rx + a1 ry + a2) / 65536, screen y the same with
 * a3 to a5), and what the screen shows and how the analyser sweeps. Saving writes the one page;
 * loading says what it found (nothing for an empty or damaged page; the touch calibration only
 * from a version-1 page). */
#define STORAGE_SETTINGS_MAGIC 0x53414D56u  /* "VMAS" */
struct stored_settings {
    bool touch_ok, rest_ok;
    int32_t touch[6];
    uint8_t view, format_top, format_bottom, averaging;
    uint16_t settle_us;
    int32_t edelay_ps;
    uint8_t brightness;  /* percent; 0: not set (a page from before it was kept) */
    uint8_t beep;        /* 1 on, 2 off; 0: not set */
    uint8_t avg_sweeps;  /* the screen's average over sweeps, 1 to 16; 0: not set */
    uint8_t vf_percent;  /* version 3's byte for a TDR view's velocity factor, no longer used; 0 */
    uint8_t smith_layers;  /* the Smith chart's layers (plot.h), when smith_set (0.5.10 on) */
    bool smith_set;
};
const char *storage_save_settings(const struct stored_settings *s);
void storage_load_settings(struct stored_settings *s);

/* What a slot holds, from its header, for choosing one: 0 one of this firmware's calibrations (its
 * sweep and standards), 1 empty, 2 the stock firmware's, -1 damaged or another version. */
int storage_slot_info(int slot, uint32_t *start, uint32_t *stop, uint16_t *points, uint8_t *taken);

/* The slot the calibration in use was saved in or loaded from, or -1 (none, or it has changed since). */
int storage_slot_in_use(void);

/* CRC-32 (the zlib one), for the tests too. */
uint32_t storage_crc32(uint32_t crc, const uint8_t *p, uint32_t n);

#endif
