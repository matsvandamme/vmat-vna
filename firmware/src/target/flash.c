/* The one function in the firmware that writes internal flash (image 4).
 *
 * flash_write_page() erases one 2 KB page and programs it with new contents, and refuses, before
 * it unlocks anything, every page outside the window in src/common/flash_window.h: the bootloader,
 * the firmware itself and the stock settings page can't be reached through it. It is the only code
 * that holds the flash unlock keys; tools/check_image.py refuses an image with the keys anywhere
 * else, and the option-byte keys anywhere at all. Everything it does is inside its own body, so the
 * keys stay inside it. Registers as in ST's RM0008 (FPEC), which the stock firmware also uses on this
 * unit's 1 MB chip for the same addresses. */

#include "flash.h"

#include <stdbool.h>

#include "../common/flash_window.h"
#include "board.h"

#define FLASH_KEYR (*(volatile uint32_t *)0x40022004u)
#define FLASH_SR (*(volatile uint32_t *)0x4002200Cu)
#define FLASH_CR (*(volatile uint32_t *)0x40022010u)
#define FLASH_AR (*(volatile uint32_t *)0x40022014u)
#define FLASH_SIZE_KB (*(volatile uint16_t *)0x1FFFF7E0u)  /* the chip's flash size, read-only */
#define DBGMCU_IDCODE (*(volatile uint32_t *)0xE0042000u)  /* the core's ID register, read-only */

/* The 1 MB part on the unit this firmware was brought up on (2026-12-11; its ID matches Artery's
 * AT32F403A). The stock firmware programs it with these same registers at these same addresses. */
#define KNOWN_1MB_IDCODE 0x70050344u

#define SR_BSY (1u << 0)
#define SR_PGERR (1u << 2)
#define SR_WRPRTERR (1u << 4)
#define SR_EOP (1u << 5)
#define CR_PG (1u << 0)
#define CR_PER (1u << 1)
#define CR_STRT (1u << 6)
#define CR_LOCK (1u << 7)

uint32_t flash_size_kb(void) { return FLASH_SIZE_KB; }

/* A chip whose flash this writer knows: one that reports 512 KB (the STM32F103xE the board was
 * designed for, and its clones), or the 1 MB part above. Any other is refused. */
static inline __attribute__((always_inline)) bool known_chip(void)
{
    uint32_t kb = FLASH_SIZE_KB;
    return kb == 512 || (kb == 1024 && DBGMCU_IDCODE == KNOWN_1MB_IDCODE);
}

const char *flash_write_page(uint32_t addr, const uint8_t *data)
{
    /* Everything is checked before the flash is unlocked. */
    if (!flash_page_allowed(addr)) return "refused: outside the calibration area";
    if (!known_chip()) return "refused: a chip this writer doesn't know (see the MCU line of info)";

    const char *why = 0;
    volatile uint16_t *page = (volatile uint16_t *)addr;
    uint32_t start;

    /* Not busy, no flags left over. */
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

    /* Erase the page. */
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
    for (uint32_t i = 0; i < FLASH_PAGE / 2; i++) {
        if (page[i] != 0xFFFF) {
            why = "the page didn't erase";
            goto out;
        }
    }

    /* Program it, half-word by half-word, each read back. Erased half-words are left as they are. */
    for (uint32_t i = 0; i < FLASH_PAGE / 2; i++) {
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
