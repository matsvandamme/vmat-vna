/* The part of the NanoVNA-H's internal flash this firmware may write (image 4): the top 32 KB,
 * 0x08018000 to 0x08020000, in 2 KB pages. The image itself stays below it (ld/nanovna-h.ld). Its
 * five calibration slots take three pages each, from the bottom (slots_h.c); the last page is
 * left. On the user's H this area held DiSlord's settings and slots: they are in the whole-flash
 * backup (docs/h-firmware.md, section 8). */
#ifndef FLASH_WINDOW_H_H
#define FLASH_WINDOW_H_H

#include <stdbool.h>
#include <stdint.h>

#define H_FLASH_PAGE 2048u
#define H_FLASH_WINDOW_START 0x08018000u
#define H_FLASH_WINDOW_END 0x08020000u

static inline bool h_flash_page_allowed(uint32_t addr)
{
    return addr % H_FLASH_PAGE == 0 && addr >= H_FLASH_WINDOW_START && addr < H_FLASH_WINDOW_END;
}

#endif
