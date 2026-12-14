#include "storage.h"

#include <stddef.h>
#include <string.h>

#include "engine.h"
#include "flash_window.h"
#include "sweep.h"

struct header {
    uint32_t magic;
    uint16_t version, points;
    uint32_t start, stop;
    uint8_t taken, reserved[3];
    uint32_t length;  /* payload bytes after the header */
    uint32_t crc;     /* CRC-32 of the payload */
    uint32_t reserved2;
};
_Static_assert(sizeof(struct header) == 32, "the header is 32 bytes");

uint32_t storage_crc32(uint32_t crc, const uint8_t *p, uint32_t n)
{
    crc = ~crc;
    while (n--) {
        crc ^= *p++;
        for (int k = 0; k < 8; k++) crc = crc & 1 ? (crc >> 1) ^ 0xEDB88320u : crc >> 1;
    }
    return ~crc;
}

static uint32_t slot_address(int slot) { return STORAGE_BASE + (uint32_t)slot * STORAGE_SLOT_SPACING; }

/* The standards a mask holds, in the stored order. Returns how many. */
static int standards_in(uint8_t taken, int which[CAL_STANDARDS])
{
    int n = 0;
    for (int k = 0; k < CAL_STANDARDS; k++) {
        if (taken & (1u << k)) which[n++] = k;
    }
    return n;
}

static uint8_t page[FLASH_PAGE];

/* The slot the calibration in use was saved in or loaded from, while it is still that one. */
static int slot_used = -1;
static uint32_t slot_generation;

int storage_slot_in_use(void) { return slot_used >= 0 && slot_generation == cal_generation() ? slot_used : -1; }

static void note_slot(int slot)
{
    slot_used = slot;
    slot_generation = cal_generation();
}

const char *storage_save(int slot)
{
    if (slot < 0 || slot >= STORAGE_SLOTS) return "slots are 0 to 6";
    if (!cal_is_done()) return "no calibration to keep: make one first (cal done)";
    struct sweep_settings r = cal_range();
    int which[CAL_STANDARDS];
    int n = standards_in(cal_taken(), which);
    uint32_t per = (uint32_t)r.points * sizeof(struct fcplx);
    uint32_t length = (uint32_t)n * per, total = sizeof(struct header) + length;
    uint32_t pages = (total + FLASH_PAGE - 1) / FLASH_PAGE;
    if (pages * FLASH_PAGE > STORAGE_SLOT_SPACING) return "too large for a slot";

    struct header h = {STORAGE_MAGIC, STORAGE_VERSION, r.points, r.start, r.stop, cal_taken(), {0, 0, 0}, length, 0, 0};
    for (int k = 0; k < n; k++) h.crc = storage_crc32(h.crc, (const uint8_t *)cal_standard((enum cal_standard)which[k]), per);

    /* The first page is emptied first and written last: a save cut short leaves no magic, so the
     * slot reads as empty, never as a calibration with half its readings. */
    uint32_t base = slot_address(slot);
    memset(page, 0xFF, sizeof page);
    const char *why = engine_flash_write_page(base, page);
    if (why) return why;
    for (uint32_t p = pages; p-- > 0;) {
        for (uint32_t i = 0; i < FLASH_PAGE; i++) {
            uint32_t pos = p * FLASH_PAGE + i;
            if (pos < sizeof h) {
                page[i] = ((const uint8_t *)&h)[pos];
            } else if (pos < total) {
                uint32_t k = pos - sizeof h;
                page[i] = ((const uint8_t *)cal_standard((enum cal_standard)which[k / per]))[k % per];
            } else {
                page[i] = 0xFF;
            }
        }
        why = engine_flash_write_page(base + p * FLASH_PAGE, page);
        if (why) return why;
    }

    /* Read back through the same path a recall takes. */
    const uint8_t *stored = engine_flash_map(base);
    if (!stored || memcmp(stored, &h, sizeof h) != 0 || storage_crc32(0, stored + sizeof h, length) != h.crc)
        return "the slot didn't read back as written";
    note_slot(slot);
    return 0;
}

int storage_recall(int slot, const char **why)
{
    *why = 0;
    if (slot < 0 || slot >= STORAGE_SLOTS) {
        *why = "slots are 0 to 6";
        return -1;
    }
    const uint8_t *p = engine_flash_map(slot_address(slot));
    if (!p) return 1;
    struct header h;
    memcpy(&h, p, sizeof h);
    if (h.magic != STORAGE_MAGIC) return 1;  /* empty, or the stock firmware's */
    int which[CAL_STANDARDS];
    int n = standards_in(h.taken, which);
    uint32_t per = (uint32_t)h.points * sizeof(struct fcplx);
    const uint8_t reflect = (1u << CAL_OPEN) | (1u << CAL_SHORT) | (1u << CAL_LOAD);
    if (h.version != STORAGE_VERSION) {
        *why = "the slot was saved by another version of this firmware";
        return -1;
    }
    if (h.points < SWEEP_MIN_POINTS || h.points > SWEEP_MAX_POINTS || h.stop < h.start || h.start < ENGINE_MIN_HZ ||
        h.stop > ENGINE_MAX_HZ || (h.taken & reflect) != reflect || h.taken >> CAL_STANDARDS ||
        h.length != (uint32_t)n * per || sizeof h + h.length > STORAGE_SLOT_SPACING) {
        *why = "the slot's header is damaged";
        return -1;
    }
    if (storage_crc32(0, p + sizeof h, h.length) != h.crc) {
        *why = "the slot's readings are damaged (checksum)";
        return -1;
    }
    for (int k = 0; k < n; k++) memcpy(cal_standard((enum cal_standard)which[k]), p + sizeof h + (uint32_t)k * per, per);
    struct sweep_settings range = {h.start, h.stop, h.points};
    *why = cal_restore(range, h.taken);
    if (*why) return -1;
    note_slot(slot);
    return 0;
}

int storage_slot_info(int slot, uint32_t *start, uint32_t *stop, uint16_t *points, uint8_t *taken)
{
    if (slot < 0 || slot >= STORAGE_SLOTS) return -1;
    const uint8_t *p = engine_flash_map(slot_address(slot));
    if (!p) return 1;
    struct header h;
    memcpy(&h, p, sizeof h);
    if (h.magic == 0x434F4E86u) return 2;  /* the stock firmware's */
    if (h.magic != STORAGE_MAGIC) return 1;
    if (h.version != STORAGE_VERSION || h.points < SWEEP_MIN_POINTS || h.points > SWEEP_MAX_POINTS || h.stop < h.start) return -1;
    *start = h.start;
    *stop = h.stop;
    *points = h.points;
    *taken = h.taken;
    return 0;
}

/* ---- image 5's settings page ----
 *
 * Version 1 held the touch calibration only; version 2 adds what the screen shows and how the
 * analyser sweeps. A version-1 page still gives its touch calibration. */

struct page_v1 {
    uint32_t magic, version;
    int32_t touch[6];
    uint32_t crc;  /* over the bytes before it */
};

struct page_v2 {
    uint32_t magic, version;
    int32_t touch[6];
    uint8_t has_touch, view, format_top, format_bottom, averaging, brightness, beep, avg_sweeps;
    uint16_t settle_us, reserved2;
    int32_t edelay_ps;
    uint32_t crc;  /* over the bytes before it */
};

/* Version 3: version 2's fields, then the TDR's velocity factor; from 0.5.10 the Smith chart's
 * layers in what were reserved bytes, which earlier firmwares wrote as 0 (smith_set false). */
struct page_v3 {
    struct page_v2 v2;  /* its crc field unused: the CRC is at the end */
    uint8_t vf_percent, smith_layers, smith_set, reserved;
    uint32_t crc;       /* over the bytes before it */
};

const char *storage_save_settings(const struct stored_settings *in)
{
    struct page_v3 page3;
    memset(&page3, 0, sizeof page3);
    struct page_v2 p;
    memset(&p, 0, sizeof p);
    p.magic = STORAGE_SETTINGS_MAGIC;
    p.version = 3;
    memcpy(p.touch, in->touch, sizeof p.touch);
    p.has_touch = in->touch_ok;
    p.view = in->view;
    p.format_top = in->format_top;
    p.format_bottom = in->format_bottom;
    p.averaging = in->averaging;
    p.settle_us = in->settle_us;
    p.edelay_ps = in->edelay_ps;
    p.brightness = in->brightness;
    p.beep = in->beep;
    p.avg_sweeps = in->avg_sweeps;
    page3.v2 = p;
    page3.vf_percent = in->vf_percent;
    page3.smith_layers = in->smith_layers;
    page3.smith_set = in->smith_set ? 1 : 0;
    page3.crc = storage_crc32(0, (const uint8_t *)&page3, offsetof(struct page_v3, crc));
    memset(page, 0xFF, sizeof page);
    memcpy(page, &page3, sizeof page3);
    const char *why = engine_flash_write_page(FLASH_SETTINGS_PAGE, page);
    if (why) return why;
    const uint8_t *stored = engine_flash_map(FLASH_SETTINGS_PAGE);
    if (!stored || memcmp(stored, &page3, sizeof page3) != 0) return "the settings didn't read back as written";
    return 0;
}

static void from_v2(const struct page_v2 *v, struct stored_settings *out)
{
    memcpy(out->touch, v->touch, sizeof v->touch);
    out->touch_ok = v->has_touch != 0;
    out->rest_ok = true;
    out->view = v->view;
    out->format_top = v->format_top;
    out->format_bottom = v->format_bottom;
    out->averaging = v->averaging;
    out->settle_us = v->settle_us;
    out->edelay_ps = v->edelay_ps;
    out->brightness = v->brightness;
    out->beep = v->beep;
    out->avg_sweeps = v->avg_sweeps;
}

void storage_load_settings(struct stored_settings *out)
{
    memset(out, 0, sizeof *out);
    const uint8_t *p = engine_flash_map(FLASH_SETTINGS_PAGE);
    if (!p) return;
    uint32_t head[2];
    memcpy(head, p, sizeof head);
    if (head[0] != STORAGE_SETTINGS_MAGIC) return;
    if (head[1] == 1) {
        struct page_v1 v;
        memcpy(&v, p, sizeof v);
        if (storage_crc32(0, (const uint8_t *)&v, offsetof(struct page_v1, crc)) != v.crc) return;
        memcpy(out->touch, v.touch, sizeof v.touch);
        out->touch_ok = true;
    } else if (head[1] == 2) {
        struct page_v2 v;
        memcpy(&v, p, sizeof v);
        if (storage_crc32(0, (const uint8_t *)&v, offsetof(struct page_v2, crc)) != v.crc) return;
        from_v2(&v, out);
    } else if (head[1] == 3) {
        struct page_v3 v;
        memcpy(&v, p, sizeof v);
        if (storage_crc32(0, (const uint8_t *)&v, offsetof(struct page_v3, crc)) != v.crc) return;
        from_v2(&v.v2, out);
        out->vf_percent = v.vf_percent;
        out->smith_layers = v.smith_layers;
        out->smith_set = v.smith_set == 1;
    }
}
