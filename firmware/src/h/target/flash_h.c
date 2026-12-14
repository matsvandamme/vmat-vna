/* The one function in the H's firmware that writes internal flash (image 4).
 *
 * flash_write_page() erases one 2 KB page and programs it with new contents, and refuses, before
 * it unlocks anything, every page outside the window in src/h/flash_window_h.h: the firmware itself
 * can't be reached through it. It is the only code that holds the flash unlock keys;
 * tools/check_image.py refuses an image with the keys anywhere else, and the option-byte keys
 * anywhere at all. Registers as in ST's RM0091 (the F0's flash interface, at the F1's addresses). */

#include "flash_h.h"

#include <stdbool.h>

#include "../flash_window_h.h"
#include "board_h.h"

#define FLASH_KEYR (*(volatile uint32_t *)0x40022004u)
#define FLASH_SR (*(volatile uint32_t *)0x4002200Cu)
#define FLASH_CR (*(volatile uint32_t *)0x40022010u)
#define FLASH_AR (*(volatile uint32_t *)0x40022014u)
#define FLASH_SIZE_KB (*(volatile uint16_t *)0x1FFFF7CCu)  /* the chip's flash size, read-only */
#define DBGMCU_IDCODE (*(volatile uint32_t *)0x40015800u)  /* the chip's ID register, read-only */

#define SR_BSY (1u << 0)
#define SR_PGERR (1u << 2)
#define SR_WRPRTERR (1u << 4)
#define SR_EOP (1u << 5)
#define CR_PG (1u << 0)
#define CR_PER (1u << 1)
#define CR_STRT (1u << 6)
#define CR_LOCK (1u << 7)

/* The chip this writer knows: an STM32F07x (device ID 0x448) with 128 KB, as the H's. The bench H
 * (2026-12-14) reports 64 KB in its flash-size register, but ST's DFU loader maps 128 KB on it and
 * DiSlord's firmware ran code and kept its calibrations above 64 KB: accepted too, at the owner's
 * word. Every half-word written is read back, and the erase checked, so a page that won't take
 * a write says so. */
static inline __attribute__((always_inline)) bool known_chip(void)
{
    return (FLASH_SIZE_KB == 128 || FLASH_SIZE_KB == 64) && (DBGMCU_IDCODE & 0xFFFu) == 0x448u;
}

const char *flash_write_page(uint32_t addr, const uint8_t *data)
{
    /* Everything is checked before the flash is unlocked. */
    if (!h_flash_page_allowed(addr)) return "refused: outside the calibration area";
    if (!known_chip()) return "refused: a chip this writer doesn't know (see the MCU line of info)";

    const char *why = 0;
    volatile uint16_t *page = (volatile uint16_t *)addr;
    uint32_t start;

    start = millis();
    while (FLASH_SR & SR_BSY) {
        if (millis() - start > 100) return "the flash stays busy";
    }
    FLASH_SR = SR_PGERR | SR_WRPRTERR | SR_EOP;

    /* The keys only when it is locked: written to an unlocked controller they count as a wrong
     * sequence, which locks it until the next reset. */
    if (FLASH_CR & CR_LOCK) {
        FLASH_KEYR = 0x45670123u;
        FLASH_KEYR = 0xCDEF89ABu;
    }
    if (FLASH_CR & CR_LOCK) {
        why = "the flash didn't unlock";
        goto out;
    }

    FLASH_CR = CR_PER;
    FLASH_AR = addr;
    FLASH_CR = CR_PER | CR_STRT;
    start = millis();
    while (FLASH_SR & SR_BSY) {
        if (millis() - start > 100) {
            why = "the erase didn't finish";
            goto out;
        }
    }
    FLASH_CR = 0;
    if (FLASH_SR & SR_WRPRTERR) {
        why = "refused by the chip: the page is write-protected";
        goto out;
    }
    for (uint32_t i = 0; i < H_FLASH_PAGE / 2; i++) {
        if (page[i] != 0xFFFF) {
            why = "the page didn't erase";
            goto out;
        }
    }
    watchdog_feed();

    /* Program it, half-word by half-word, each read back. Erased half-words are left as they are. */
    for (uint32_t i = 0; i < H_FLASH_PAGE / 2; i++) {
        uint16_t v = (uint16_t)(data[2 * i] | (data[2 * i + 1] << 8));
        if (v == 0xFFFF) continue;
        FLASH_CR = CR_PG;
        page[i] = v;
        start = millis();
        while (FLASH_SR & SR_BSY) {
            if (millis() - start > 10) {
                why = "programming didn't finish";
                goto out;
            }
        }
        FLASH_CR = 0;
        if (FLASH_SR & (SR_PGERR | SR_WRPRTERR)) {
            why = FLASH_SR & SR_WRPRTERR ? "refused by the chip: the page is write-protected" : "programming failed";
            goto out;
        }
        if (page[i] != v) {
            why = "a written half-word didn't read back";
            goto out;
        }
    }

out:
    FLASH_CR = CR_LOCK;  /* locked again on every way out */
    FLASH_SR = SR_PGERR | SR_WRPRTERR | SR_EOP;
    return why;
}
