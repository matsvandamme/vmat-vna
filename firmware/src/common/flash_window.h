/* Where the firmware may write internal flash, and nowhere else (image 4).
 *
 * The 512 KB of flash: the bootloader at 0x08000000-0x0800FFFF (never written: there is no way
 * back from that over USB), the firmware from 0x08010000, the stock settings page at 0x08048000
 * (touch calibration; never written either), the stock firmware's seven calibration slots from
 * 0x08048800 to 0x0807CFFF, and 12 KB it doesn't use up to the end at 0x08080000.
 *
 * Image 4 keeps its calibrations in the slot area, slot n at the stock slot n's address, and uses
 * the last page for its flash self-test. So the one writer (src/target/flash.c) takes a 2 KB page
 * from 0x08048800 to 0x0807F800 and refuses every other address before it unlocks anything. */
#ifndef FLASH_WINDOW_H
#define FLASH_WINDOW_H

#include <stdbool.h>
#include <stdint.h>

#define FLASH_PAGE 2048u
#define FLASH_WINDOW_START 0x08048800u  /* the stock slot 0; the settings page below stays untouched */
#define FLASH_WINDOW_END 0x08080000u    /* the end of the 512 KB */
#define FLASH_TEST_PAGE 0x0807F800u     /* the last page: outside every slot */
/* Image 5's own settings (the touch calibration): the first page after slot 6, inside the window.
 * The stock firmware's `clearconfig` range covers it too, which only empties it. */
#define FLASH_SETTINGS_PAGE 0x0807D000u

/* True for the address of a whole page inside the window. */
static inline bool flash_page_allowed(uint32_t addr)
{
    return addr % FLASH_PAGE == 0 && addr >= FLASH_WINDOW_START && addr <= FLASH_WINDOW_END - FLASH_PAGE;
}

#endif
