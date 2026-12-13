/* The parts of the engine interface every image has: identity, display ID, backlight. */

#include <libopencm3/cm3/scb.h>
#include <libopencm3/stm32/desig.h>

#include "../common/engine.h"
#include "../common/out.h"
#include "board.h"
#include "lcd.h"
#include "usb_cdc.h"
#if IMAGE >= 5
#include "spiflash.h"
#include "touch.h"
#endif
#if IMAGE >= 4
#include "../common/flash_window.h"
#include "flash.h"
#endif

#define DBGMCU_IDCODE (*(volatile uint32_t *)0xE0042000u)

void engine_uid(char out[25])
{
    uint32_t id[3];
    desig_get_unique_id(id);
    for (int i = 0; i < 3; i++) fmt_hex(out + 8 * i, id[i], 8);
    out[24] = 0;
}

uint32_t engine_mcu_idcode(void) { return DBGMCU_IDCODE; }

uint32_t engine_lcd_id(void) { return lcd_id(); }

void engine_lcd_probe(int argc, char **argv) { lcd_probe(argc, argv); }

bool engine_stop_requested(void) { return usb_cdc_take(0x03); }

void engine_screen_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color) { lcd_fill(x, y, w, h, color); }

void engine_screen_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px) { lcd_blit(x, y, w, h, px); }

void engine_screen_capture(void) { lcd_capture(out_write); }

uint32_t engine_millis(void) { return millis(); }
uint32_t engine_micros(void) { return micros(); }

bool engine_host_connected(void) { return usb_cdc_configured(); }

#if IMAGE >= 5
bool engine_touch(uint16_t *rx, uint16_t *ry) { return touch_read(rx, ry); }

uint16_t engine_drive_id(void) { return spiflash_id(); }

bool engine_drive_read(uint32_t sector, uint8_t *buf)
{
    uint16_t id = spiflash_id();
    if (id == 0x0000 || id == 0xFFFF) return false;  /* nothing answers */
    if (sector >= 32768) return false;
    spiflash_read(sector * 512, buf, 512);
    return true;
}

const char *engine_drive_write_block(uint32_t block, const uint8_t *data) { return spiflash_write_block(block, data); }

int engine_getc(void) { return usb_cdc_getc(); }

bool engine_middle_button(void) { return (board_buttons() & BUTTON_MIDDLE) != 0; }

void engine_restart(void)
{
    delay_ms(200);  /* the last reply on its way to the host */
    watchdog_clean_end();
    scb_reset_system();
}
#endif

const char *engine_reset_cause(void) { return board_reset_cause(); }

size_t engine_last_end(char *out, size_t n) { return board_last_end(out, n); }
void engine_usb_report(char *out, size_t n) { usb_cdc_report(out, n); }

void engine_diag(int what)
{
    delay_ms(200);  /* the reply on its way to the host first */
    if (what == 0) board_diag_fault();
    board_diag_stall();
}

void engine_backlight(double duty) { backlight_set(duty); }

void engine_beep(bool on) { beeper(on); }

double engine_backlight_duty(void) { return backlight_duty(); }

#if IMAGE >= 4
const uint8_t *engine_flash_map(uint32_t addr)
{
    return addr >= FLASH_WINDOW_START && addr < FLASH_WINDOW_END ? (const uint8_t *)addr : 0;
}

const char *engine_flash_write_page(uint32_t addr, const uint8_t *data) { return flash_write_page(addr, data); }

uint32_t engine_flash_size_kb(void) { return flash_size_kb(); }
#endif

#if IMAGE == 1
/* Image 1 measures nothing. */
int engine_measure(uint32_t freq, bool with_s21, struct reading *r)
{
    (void)freq;
    (void)with_s21;
    (void)r;
    return -1;
}

int engine_gains(double gain[4], bool measure_again)
{
    (void)gain;
    (void)measure_again;
    return -1;
}

uint32_t engine_battery_mv(void) { return 0; }
#endif
