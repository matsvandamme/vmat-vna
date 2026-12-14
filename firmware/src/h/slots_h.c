#include "slots_h.h"

#include <stddef.h>
#include <string.h>

#include "flash_window_h.h"

/* A slot: three pages from the window's start, slot n at n x 6 KB. The header, then the terms
 * as floats, [5][points][2]; the CRC (zlib's) over the header before it and the terms. */
#define SLOT_PAGES 3
#define SLOT_MAGIC 0x48544C53u  /* "SLTH" */
#define SLOT_VERSION 1

struct header {
    uint32_t magic, version, start, stop;
    uint16_t points;
    uint8_t taken, applied;
    uint32_t crc;
};

uint32_t slots_h_crc32(uint32_t crc, const uint8_t *p, uint32_t n)
{
    crc = ~crc;
    while (n--) {
        crc ^= *p++;
        for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1)));
    }
    return ~crc;
}

static uint32_t slot_addr(int n) { return H_FLASH_WINDOW_START + (uint32_t)n * SLOT_PAGES * H_FLASH_PAGE; }

/* The byte at offset k of the slot as it is to be written: the header, then the terms. */
static uint8_t byte_at(const struct header *h, const struct slot_h_cal *c, uint32_t k)
{
    if (k < sizeof *h) return ((const uint8_t *)h)[k];
    k -= sizeof *h;
    uint32_t per_term = (uint32_t)c->points * 2 * sizeof(float);
    if (k >= 5 * per_term) return 0xFF;
    const uint8_t *t = (const uint8_t *)c->terms[k / per_term];
    return t[k % per_term];
}

static uint32_t terms_crc(uint32_t crc, const struct slot_h_cal *c)
{
    for (int t = 0; t < 5; t++) crc = slots_h_crc32(crc, (const uint8_t *)c->terms[t], (uint32_t)c->points * 2 * sizeof(float));
    return crc;
}

static uint8_t page[H_FLASH_PAGE];

uint8_t *slots_h_page_buffer(void) { return page; }

const char *slots_h_save(int n, const struct slot_h_cal *c)
{
    if (n < 0 || n >= H_SLOTS) return "no such slot";
    if (c->points < 1 || c->points > H_MAX_POINTS) return "no calibration to keep";
    struct header h = {SLOT_MAGIC, SLOT_VERSION, c->start, c->stop, c->points, c->taken, c->applied ? 1 : 0, 0};
    h.crc = terms_crc(slots_h_crc32(0, (const uint8_t *)&h, offsetof(struct header, crc)), c);
    /* The pages it needs (two for 101 points), last to first. */
    uint32_t bytes = sizeof h + 5u * c->points * 2 * sizeof(float);
    int pages = (int)((bytes + H_FLASH_PAGE - 1) / H_FLASH_PAGE);
    for (int p = pages - 1; p >= 0; p--) {
        for (uint32_t i = 0; i < H_FLASH_PAGE; i++) page[i] = byte_at(&h, c, (uint32_t)p * H_FLASH_PAGE + i);
        const char *why = h_flash_write_page(slot_addr(n) + (uint32_t)p * H_FLASH_PAGE, page);
        if (why) return why;
    }
    return 0;
}

int slots_h_load(int n, struct slot_h_cal *c)
{
    if (n < 0 || n >= H_SLOTS) return -1;
    const uint8_t *at = h_flash_map(slot_addr(n));
    if (!at) return -1;
    struct header h;
    memcpy(&h, at, sizeof h);
    if (h.magic == 0xFFFFFFFFu) return 1;
    if (h.magic != SLOT_MAGIC || h.version != SLOT_VERSION || h.points < 1 || h.points > H_MAX_POINTS) return -1;
    /* Checked whole before anything is taken. */
    uint32_t per_term = (uint32_t)h.points * 2 * sizeof(float);
    uint32_t crc = slots_h_crc32(0, (const uint8_t *)&h, offsetof(struct header, crc));
    crc = slots_h_crc32(crc, at + sizeof h, 5 * per_term);
    if (crc != h.crc) return -1;
    c->start = h.start;
    c->stop = h.stop;
    c->points = h.points;
    c->taken = h.taken;
    c->applied = h.applied != 0;
    if (c->terms)
        for (int t = 0; t < 5; t++) memcpy(c->terms[t], at + sizeof h + t * per_term, per_term);
    return 0;
}
