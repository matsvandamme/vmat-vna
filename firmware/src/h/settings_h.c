/* The NanoVNA-H's settings page (image 5): one 2 KB page at the top of the flash window, through
 * the one writer (src/h/target/flash_h.c), with the slots' page buffer. */
#include "settings_h.h"

#ifndef IMAGE
#define IMAGE 5
#endif
#if IMAGE >= 5

#include <stddef.h>
#include <string.h>

#include "flash_window_h.h"
#include "h_engine.h"
#include "plot_h.h"
#include "screen_h.h"
#include "slots_h.h"
#include "touch_h.h"

#define SETTINGS_ADDR (H_FLASH_WINDOW_END - H_FLASH_PAGE)
#define SETTINGS_MAGIC 0x31534856u  /* "VHS1" */
#define SETTINGS_VERSION 1

struct settings {
    uint32_t magic;
    uint16_t version, size;
    uint8_t touch_ok, view, format[2];
    int32_t touch[6];
    uint8_t settle, avg, smith_layers, smith_set;
    uint32_t crc;  /* of everything before it */
};

void settings_h_load(void)
{
    const uint8_t *at = h_flash_map(SETTINGS_ADDR);
    if (!at) return;
    struct settings s;
    memcpy(&s, at, sizeof s);
    if (s.magic != SETTINGS_MAGIC || s.version != SETTINGS_VERSION || s.size != sizeof s ||
        s.crc != slots_h_crc32(0, (const uint8_t *)&s, offsetof(struct settings, crc)))
        return;
    touch_h_init(s.touch_ok == 1, s.touch);
    if (s.format[0] < PH_FORMATS) plot_h_set_format(0, (enum plot_h_format)s.format[0]);
    if (s.format[1] < PH_FORMATS) plot_h_set_format(1, (enum plot_h_format)s.format[1]);
    screen_h_set_view(s.view);
    if (s.settle >= 2 && s.settle <= 50) h_settle_blocks(s.settle);
    if (s.avg >= 1 && s.avg <= 16) h_avg_blocks(s.avg);
    if (s.smith_set == 1) plot_h_set_layers(s.smith_layers);
}

const char *settings_h_save(void)
{
    struct settings s;
    memset(&s, 0, sizeof s);
    s.magic = SETTINGS_MAGIC;
    s.version = SETTINGS_VERSION;
    s.size = sizeof s;
    s.touch_ok = touch_h_calibrated(s.touch) ? 1 : 0;
    s.view = (uint8_t)screen_h_view();
    s.format[0] = (uint8_t)plot_h_format(0);
    s.format[1] = (uint8_t)plot_h_format(1);
    s.settle = (uint8_t)h_settle_blocks(0);
    s.avg = (uint8_t)h_avg_blocks(0);
    s.smith_layers = plot_h_layers();
    s.smith_set = 1;
    s.crc = slots_h_crc32(0, (const uint8_t *)&s, offsetof(struct settings, crc));
    uint8_t *page = slots_h_page_buffer();
    memset(page, 0xFF, H_FLASH_PAGE);
    memcpy(page, &s, sizeof s);
    return h_flash_write_page(SETTINGS_ADDR, page);
}
#endif
