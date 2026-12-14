/* The NanoVNA-H's five calibration slots in its flash (image 4; docs/h-firmware.md, section 4). */
#ifndef SLOTS_H_H
#define SLOTS_H_H

#include <stdbool.h>
#include <stdint.h>

#include "h_engine.h"

#define H_SLOTS 5

/* A calibration as kept: its sweep, the standards taken, whether it was applied, and its five
 * error terms (e00, e11, delta, et, ex) at each point. */
struct slot_h_cal {
    uint32_t start, stop;
    uint16_t points;
    uint8_t taken;
    bool applied;
    float (*terms)[H_MAX_POINTS][2];  /* [5][H_MAX_POINTS][2], the caller's */
};

/* Keeps c in slot n: its pages written last to first, so a cut-off save leaves the slot refused
 * (its header's CRC no longer matching), never wrong. Returns NULL, or why not. */
const char *slots_h_save(int n, const struct slot_h_cal *c);
/* Slot n into c (its terms into c->terms; with c->terms NULL, only what it holds): 0, or 1 empty,
 * -1 damaged (or another version). */
int slots_h_load(int n, struct slot_h_cal *c);

uint32_t slots_h_crc32(uint32_t crc, const uint8_t *p, uint32_t n);
/* The one page buffer (2 KB of the 16 KB of RAM), lent to the settings page while it is written. */
uint8_t *slots_h_page_buffer(void);

#endif
