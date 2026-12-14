/* Image 4's storage on the Mac: the flash window's refusals, and saving and recalling slots in a
 * simulated flash (tests/stub_engine.c) with the simulated analyser's calibration.
 *
 *   cc -DIMAGE=4 tests/test_storage.c src/common/... tests/stub_engine.c -lm */

#include <stdio.h>
#include <string.h>

#include "../src/common/flash_window.h"
#include "../src/common/storage.h"
#include "../src/common/sweep.h"
#include "stub_engine.h"

static int checks, failed;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failed++;
        printf("  FAIL %s\n", what);
    }
}

/* A calibration like the app makes: open, short, load and a through over the given sweep. */
static void calibrate(uint32_t start, uint32_t stop, uint16_t points, int through)
{
    sweep_set(start, stop, points);
    cal_reset();
    enum stub_dut duts[] = {STUB_OPEN, STUB_SHORT, STUB_LOAD, STUB_THRU};
    enum cal_standard steps[] = {CAL_OPEN, CAL_SHORT, CAL_LOAD, CAL_THRU};
    for (int k = 0; k < (through ? 4 : 3); k++) {
        stub_dut = duts[k];
        cal_take(steps[k]);
    }
    stub_dut = STUB_ANTENNA;
    check(cal_done() == 0, "the calibration works out");
}

static int same_standards(uint8_t taken, uint16_t points, struct fcplx saved[CAL_STANDARDS][SWEEP_MAX_POINTS])
{
    for (int k = 0; k < CAL_STANDARDS; k++) {
        if (taken & (1u << k) && memcmp(saved[k], cal_standard((enum cal_standard)k), points * sizeof(struct fcplx)) != 0)
            return 0;
    }
    return 1;
}

static struct fcplx saved[CAL_STANDARDS][SWEEP_MAX_POINTS];

int main(void)
{
    /* The window: whole pages from the stock slot 0 to the last page, nothing else. */
    check(!flash_page_allowed(0x08000000u), "the bootloader is refused");
    check(!flash_page_allowed(0x0800F800u), "the bootloader's last page is refused");
    check(!flash_page_allowed(0x08010000u), "the firmware is refused");
    check(!flash_page_allowed(0x08047800u), "the firmware's last page is refused");
    check(!flash_page_allowed(0x08048000u), "the stock settings page (touch calibration) is refused");
    check(flash_page_allowed(0x08048800u), "slot 0's first page is allowed");
    check(flash_page_allowed(0x0807F800u), "the last page (the self-test's) is allowed");
    check(!flash_page_allowed(0x08080000u), "past the end is refused");
    check(!flash_page_allowed(0x08048801u), "a page that isn't whole is refused");
    check(!flash_page_allowed(0x08049000u + 2u), "an address inside a page is refused");
    check(!flash_page_allowed(0x1FFFF800u), "the option bytes are refused");
    check(!flash_page_allowed(0xFFFFF800u), "wrapping round is refused");
    const char *why = engine_flash_write_page(0x08048000u, (const uint8_t *)saved);
    check(why != 0, "the simulated writer refuses the settings page too");

    stub_flash_reset();
    stub_errors = true;

    /* Nothing to save yet. */
    cal_reset();
    check(storage_save(2) != 0, "save without a calibration is refused");
    check(stub_flash_writes == 0, "and nothing is written");

    /* Save slot 2: only its own pages, never the settings page or another slot. */
    calibrate(858000000u, 878000000u, 101, 1);
    for (int k = 0; k < CAL_STANDARDS; k++) memcpy(saved[k], cal_standard((enum cal_standard)k), sizeof saved[k]);
    uint8_t taken = cal_taken();
    check(storage_save(2) == 0, "save slot 2");
    uint32_t slot2 = STORAGE_BASE + 2 * STORAGE_SLOT_SPACING;
    check(stub_flash_lowest == slot2, "the first page written is slot 2's");
    check(stub_flash_highest < slot2 + STORAGE_SLOT_SPACING, "nothing past slot 2");
    /* 32 + 4 standards x 101 points x 8 bytes = 3264 bytes: two pages, the first one twice. */
    check(stub_flash_writes == 3, "two pages, the first emptied first and written last");
    check(stub_flash_at(0x08048000u)[0] == 0xFF, "the settings page is untouched");

    /* Recall into an empty calibration: the same readings, the sweep back, switched on. */
    cal_reset();
    sweep_set(100000000u, 200000000u, 51);
    check(storage_recall(2, &why) == 0, "recall slot 2");
    check(cal_is_on() && cal_taken() == taken, "the calibration is in use, with what was taken");
    check(same_standards(taken, 101, saved), "the readings are bit for bit the ones saved");
    check(sweep_now.start == 858000000u && sweep_now.stop == 878000000u && sweep_now.points == 101, "the slot's sweep");

    /* An empty slot, and one the stock firmware wrote (slot 1 has its magic): nothing changes. */
    cal_reset();
    check(storage_recall(3, &why) == 1 && !cal_is_done(), "an empty slot is empty");
    check(storage_recall(1, &why) == 1 && !cal_is_done(), "a stock slot is empty to this firmware");
    check(storage_recall(7, &why) == -1, "slot 7 is refused");

    /* The stock firmware's magic is not ours: it reads our slots as empty. */
    uint32_t stock_magic = 0x434F4E86u, ours;
    memcpy(&ours, stub_flash_at(slot2), 4);
    check(ours != stock_magic, "our magic isn't the stock one");

    /* A damaged reading: refused, the calibration in use stays as it was. */
    calibrate(858000000u, 878000000u, 101, 0);
    uint8_t before = cal_taken();
    stub_flash_at(slot2 + 1000)[0] ^= 0x40;
    check(storage_recall(2, &why) == -1 && why && strstr(why, "checksum"), "a damaged slot is refused");
    check(cal_is_on() && cal_taken() == before, "and the calibration in use is kept");
    stub_flash_at(slot2 + 1000)[0] ^= 0x40;

    /* A save cut short: the slot reads as empty, never half-written. */
    calibrate(700000000u, 1000000000u, 301, 1);
    stub_flash_writes = 0;
    stub_flash_fail_after = 3;  /* the emptied first page and two of six pages */
    check(storage_save(4) != 0, "the cut-off save says so");
    stub_flash_fail_after = -1;
    check(storage_recall(4, &why) == 1, "and the slot reads as empty");

    /* The largest: 301 points, five standards. */
    calibrate(700000000u, 1000000000u, 301, 1);
    sweep_set(700000000u, 1000000000u, 301);
    stub_dut = STUB_LOAD;
    cal_take(CAL_ISOLN);
    stub_dut = STUB_ANTENNA;
    check(cal_done() == 0, "with isolation");
    for (int k = 0; k < CAL_STANDARDS; k++) memcpy(saved[k], cal_standard((enum cal_standard)k), sizeof saved[k]);
    check(storage_save(6) == 0, "301 points and five standards fit slot 6");
    check(stub_flash_highest < 0x0807D000u, "and stay below the stock slots' end");
    cal_reset();
    check(storage_recall(6, &why) == 0 && same_standards(0x1F, 301, saved), "and come back");

    /* Image 5's settings page: the touch calibration, after slot 6, under its own magic. */
    check(flash_page_allowed(FLASH_SETTINGS_PAGE) && FLASH_SETTINGS_PAGE >= STORAGE_BASE + STORAGE_SLOTS * STORAGE_SLOT_SPACING,
          "the settings page is inside the window, past the last slot");
    struct stored_settings kept = {true, false, {12345, -6789, 1000000, -42, 99999, -3000000}, 1, 5, 6, 4, 500, -1200, 60, 2, 8, 75, 0xA5, true}, back;
    stub_flash_reset();  /* erases the simulated flash */
    check(storage_save(6) == 0, "a calibration in slot 6 beside it");
    storage_load_settings(&back);
    check(!back.touch_ok && !back.rest_ok, "an erased settings page holds nothing");
    int writes = stub_flash_writes;
    stub_flash_lowest = 0xFFFFFFFFu;
    stub_flash_highest = 0;
    check(storage_save_settings(&kept) == 0, "the settings are kept");
    check(stub_flash_writes == writes + 1 && stub_flash_lowest == FLASH_SETTINGS_PAGE && stub_flash_highest == FLASH_SETTINGS_PAGE,
          "in one page, the settings page");
    storage_load_settings(&back);
    check(back.touch_ok && back.rest_ok && memcmp(back.touch, kept.touch, sizeof kept.touch) == 0 && back.view == 1 &&
              back.format_top == 5 && back.format_bottom == 6 && back.averaging == 4 && back.settle_us == 500 && back.edelay_ps == -1200 && back.brightness == 60 && back.beep == 2 && back.avg_sweeps == 8 && back.vf_percent == 75 &&
              back.smith_layers == 0xA5 && back.smith_set,
          "and come back, the Smith chart's layers too");
    /* A page from before 0.5.10 had zeros where the layers are: not set, so the defaults stay. */
    kept.smith_layers = 0;
    kept.smith_set = false;
    check(storage_save_settings(&kept) == 0, "kept again");
    storage_load_settings(&back);
    check(back.rest_ok && !back.smith_set, "a page without the layers leaves them unset");
    stub_flash_at(FLASH_SETTINGS_PAGE)[10] ^= 1;
    storage_load_settings(&back);
    check(!back.touch_ok && !back.rest_ok, "a damaged page is refused");
    /* A version-1 page (the touch calibration only), as image 5 step 3a wrote it. */
    uint32_t v1[9] = {STORAGE_SETTINGS_MAGIC, 1, 11, 22, 33, 44, 55, 66, 0};
    v1[8] = storage_crc32(0, (const uint8_t *)v1, 32);
    memset(stub_flash_at(FLASH_SETTINGS_PAGE), 0xFF, FLASH_PAGE);
    memcpy(stub_flash_at(FLASH_SETTINGS_PAGE), v1, sizeof v1);
    storage_load_settings(&back);
    check(back.touch_ok && !back.rest_ok && back.touch[0] == 11 && back.touch[5] == 66, "a version-1 page gives its touch calibration");
    /* A version-2 page (52 bytes, the CRC over the first 48), as image 5 wrote it before the TDR. */
    uint8_t v2[52] = {0};
    uint32_t w[2] = {STORAGE_SETTINGS_MAGIC, 2};
    int32_t touch2[6] = {1, 2, 3, 4, 5, 6};
    memcpy(v2, w, 8);
    memcpy(v2 + 8, touch2, 24);
    uint8_t bytes[8] = {1, 2, 3, 4, 8, 40, 1, 4};  /* has_touch view formats averaging brightness beep avg_sweeps */
    memcpy(v2 + 32, bytes, 8);
    uint16_t settle = 750;
    int32_t edelay = -500;
    memcpy(v2 + 40, &settle, 2);
    memcpy(v2 + 44, &edelay, 4);
    uint32_t crc2 = storage_crc32(0, v2, 48);
    memcpy(v2 + 48, &crc2, 4);
    memset(stub_flash_at(FLASH_SETTINGS_PAGE), 0xFF, FLASH_PAGE);
    memcpy(stub_flash_at(FLASH_SETTINGS_PAGE), v2, sizeof v2);
    storage_load_settings(&back);
    check(back.touch_ok && back.rest_ok && back.touch[5] == 6 && back.view == 2 && back.format_bottom == 4 && back.averaging == 8 &&
              back.brightness == 40 && back.beep == 1 && back.avg_sweeps == 4 && back.settle_us == 750 && back.edelay_ps == -500 &&
              back.vf_percent == 0,
          "a version-2 page gives all it held, the velocity factor not set");
    check(storage_recall(6, &why) == 0, "and the slots don't notice any of it");

    /* The slot the calibration in use came from, while it is still that one. */
    check(storage_slot_in_use() == 6, "loaded from slot 6");
    cal_enable(false);
    check(storage_slot_in_use() == 6, "switched off and on is still slot 6's");
    cal_reset();
    check(storage_slot_in_use() == -1, "reset: from no slot");
    check(storage_recall(6, &why) == 0 && storage_slot_in_use() == 6, "loaded again");

    printf("%s test_storage: %d checks%s\n", failed ? "FAIL" : "ok  ", checks, failed ? ", some failed" : "");
    return failed ? 1 : 0;
}
