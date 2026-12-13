/* A simulated receiver for the host builds. By default: an antenna resonant at 868 MHz on port 1,
 * half the signal through to port 2, a fixed leak into state 3, and an ideal analyser, so the raw
 * readings are the device's own S11 and S21.
 *
 * For calibration tests, stub_dut puts an open, short, load or through on the ports instead, and
 * stub_errors adds a known set of error terms that a calibration must take out again. */

#include <math.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "../src/common/engine.h"
#include "../src/common/out.h"
#include "stub_engine.h"

int stub_measurements;
enum stub_dut stub_dut = STUB_ANTENNA;
bool stub_errors;
double stub_noise;  /* standard deviation of the noise added to each raw reading, re and im */
int stub_slow_us;
bool (*stub_stop_hook)(void);

bool engine_stop_requested(void) { return stub_stop_hook && stub_stop_hook(); }

int (*stub_getc_hook)(void);
int engine_getc(void) { return stub_getc_hook ? stub_getc_hook() : -1; }

int stub_middle_after = -1;  /* the middle button goes down after this many reads; -1: never */
bool engine_middle_button(void) { return stub_middle_after >= 0 && stub_middle_after-- == 0 ? (stub_middle_after = 0, true) : false; }

int stub_restarts;
void engine_restart(void) { stub_restarts++; }
const char *engine_reset_cause(void) { return "power-on"; }
size_t engine_last_end(char *out, size_t n) { if (n) out[0] = 0; return 0; }
void engine_usb_report(char *out, size_t n)
{
    const char *s = "0 receptions left VALID, 0 interrupt storms";
    size_t i = 0;
    for (; s[i] && i + 1 < n; i++) out[i] = s[i];
    if (n) out[i] = 0;
}
void engine_diag(int what) { (void)what; }

uint16_t stub_screen[480][800];
bool stub_touch_down;
uint16_t stub_touch_x, stub_touch_y;

bool engine_touch(uint16_t *rx, uint16_t *ry)
{
    if (!stub_touch_down) return false;
    *rx = stub_touch_x;
    *ry = stub_touch_y;
    return true;
}

bool engine_host_connected(void) { return true; }

/* ---- a simulated SPI flash: 2 MB that wraps past its end as the W25Q16 does (so a writer that
 * strays past it overwrites the volume's start, and a test sees it), with no window of its own: the
 * window is the common code's to keep ---- */

#include "../src/common/drive_window.h"

uint8_t stub_drive[DRIVE_CHIP_SECTORS * 512] __attribute__((aligned(4096)));
bool stub_drive_present;
int stub_drive_writes;              /* blocks written */
int stub_drive_fail_at = -1;        /* this write is cut off after the erase (a power loss); -1: none */
uint32_t stub_drive_blocks_written[512];

uint16_t engine_drive_id(void) { return stub_drive_present ? DRIVE_KNOWN_ID : 0xFFFF; }

bool engine_drive_read(uint32_t sector, uint8_t *buf)
{
    if (!stub_drive_present) return false;
    memcpy(buf, stub_drive + (sector % DRIVE_CHIP_SECTORS) * 512, 512);
    return true;
}

const char *engine_drive_write_block(uint32_t b, const uint8_t *data)
{
    if (!stub_drive_present) return "the flash didn't answer";
    uint8_t *p = stub_drive + (b % (DRIVE_CHIP_SECTORS / DRIVE_BLOCK_SECTORS)) * DRIVE_BLOCK;
    stub_drive_blocks_written[b % 512]++;
    memset(p, 0xFF, DRIVE_BLOCK);  /* the erase */
    if (stub_drive_writes++ == stub_drive_fail_at) return "the simulated power went";
    memcpy(p, data, DRIVE_BLOCK);
    return 0;
}

int stub_beeps;
void engine_beep(bool on) { stub_beeps += on; }

void engine_screen_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color)
{
    for (uint32_t r = y; r < (uint32_t)y + h && r < 480; r++)
        for (uint32_t c = x; c < (uint32_t)x + w && c < 800; c++) stub_screen[r][c] = color;
}

void engine_screen_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px)
{
    if (x + w > 800 || y + h > 480) return;  /* as the analyser: a rectangle off the screen is dropped */
    for (uint32_t r = 0; r < h; r++)
        for (uint32_t c = 0; c < w; c++) stub_screen[y + r][x + c] = *px++;
}

void engine_screen_capture(void)
{
    char row[1600];
    for (int r = 0; r < 480; r++) {
        for (int c = 0; c < 800; c++) {
            row[2 * c] = (char)(stub_screen[r][c] & 0xFF);
            row[2 * c + 1] = (char)(stub_screen[r][c] >> 8);
        }
        out_write(row, sizeof row);
    }
}

uint32_t engine_millis(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

uint32_t engine_micros(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint32_t)(t.tv_sec * 1000000 + t.tv_nsec / 1000);
}

/* Gaussian noise from a fixed-seed generator, so a test run repeats exactly. */
static double gauss(void)
{
    static uint64_t x = 0x9E3779B97F4A7C15ull;
    double sum = 0;
    for (int k = 0; k < 12; k++) {  /* Irwin-Hall: near enough to normal, unit variance */
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        sum += (double)(x >> 11) / 9007199254740992.0;
    }
    return sum - 6;
}

static void polar(double mag, double rad, double *re, double *im)
{
    *re = mag * cos(rad);
    *im = mag * sin(rad);
}

/* The device's own S11 and S21 at f. */
void stub_truth(double f, double *s11r, double *s11i, double *s21r, double *s21i)
{
    *s11r = *s11i = *s21r = *s21i = 0;
    switch (stub_dut) {
    case STUB_ANTENNA: {
        /* S11 of a series resonance of 46 ohm, Q 14; half the signal reaches port 2. */
        double f0 = 868e6;
        double zr = 46, zi = 46 * 14 * (f / f0 - f0 / f);
        double nr = zr - 50, ni = zi, dr = zr + 50, di = zi;
        double d = dr * dr + di * di;
        *s11r = (nr * dr + ni * di) / d;
        *s11i = (ni * dr - nr * di) / d;
        *s21r = 0.5;
        break;
    }
    case STUB_OPEN: *s11r = 1; break;
    case STUB_SHORT: *s11r = -1; break;
    case STUB_LOAD: break;
    case STUB_THRU: *s21r = 1; break;  /* ideal, as the calibration assumes */
    }
}

/* What the analyser reads: the truth through the error terms when stub_errors is set. */
static void reads(double f, double *m11r, double *m11i, double *m21r, double *m21i)
{
    double gr, gi, tr, ti;
    stub_truth(f, &gr, &gi, &tr, &ti);
    if (!stub_errors) {
        *m11r = gr, *m11i = gi, *m21r = tr, *m21i = ti;
        return;
    }
    double ghz = f / 1e9;
    double e00r = 0.1, e00i = 0.05 * ghz;           /* directivity */
    double e11r, e11i, rr, ri, etr, eti;
    polar(0.2, ghz, &e11r, &e11i);                   /* source match */
    polar(0.9, -2 * M_PI * f * 300e-12, &rr, &ri);    /* reflection tracking e10e01 */
    polar(0.7, -2 * M_PI * f * 500e-12, &etr, &eti);  /* transmission tracking */
    double exr = 0.002, exi = -0.001;                /* isolation */
    /* 1 - e11 G */
    double dr = 1 - (e11r * gr - e11i * gi), di = -(e11r * gi + e11i * gr);
    double dd = dr * dr + di * di;
    /* e10e01 G / (1 - e11 G) */
    double nr = rr * gr - ri * gi, ni = rr * gi + ri * gr;
    *m11r = e00r + (nr * dr + ni * di) / dd;
    *m11i = e00i + (ni * dr - nr * di) / dd;
    /* ex + et S21 / (1 - e11 S11) */
    double ur = etr * tr - eti * ti, ui = etr * ti + eti * tr;
    *m21r = exr + (ur * dr + ui * di) / dd;
    *m21i = exi + (ui * dr - ur * di) / dd;
}

static uint32_t settle = 500;
uint32_t engine_settle_us(uint32_t set)
{
    if (set) settle = set;
    return settle;
}

int engine_measure(uint32_t freq, bool with_s21, struct reading *r)
{
    stub_measurements++;
    if (stub_slow_us > 0) usleep((useconds_t)stub_slow_us);
    double m11r, m11i, m21r, m21i;
    reads(freq, &m11r, &m11i, &m21r, &m21i);
    if (stub_noise > 0) {
        m11r += stub_noise * gauss();
        m11i += stub_noise * gauss();
        m21r += stub_noise * gauss();
        m21i += stub_noise * gauss();
    }
    memset(r, 0, sizeof *r);
    r->a2.re = 2.0e9;
    r->a2.im = 1.0e9;
    r->a3.re = 1.0e8;
    r->a3.im = -5.0e7;
    /* A1 = A3 + A2 x S11, so that (A1 - A3) / A2 = S11. */
    r->a1.re = r->a3.re + r->a2.re * m11r - r->a2.im * m11i;
    r->a1.im = r->a3.im + r->a2.re * m11i + r->a2.im * m11r;
    if (with_s21) {
        r->a4.re = r->a2.re * m21r - r->a2.im * m21i;
        r->a4.im = r->a2.re * m21i + r->a2.im * m21r;
    }
    r->gain_band = r->gain_used = 1;
    return 0;
}

int engine_gains(double gain[4], bool measure_again)
{
    (void)measure_again;
    for (int i = 0; i < 4; i++) gain[i] = 1e9 * pow(2, i);
    return 0;
}

uint32_t engine_battery_mv(void) { return 3910; }

void engine_uid(char out[25]) { strcpy(out, "0123456789ABCDEF01234567"); }

uint32_t engine_mcu_idcode(void) { return 0x20036410; }

uint32_t engine_lcd_id(void) { return 0x008000; }

void engine_lcd_probe(int argc, char **argv)
{
    (void)argc;
    (void)argv;
}

static double duty = 0.5;
void engine_backlight(double d) { duty = d; }
double engine_backlight_duty(void) { return duty; }

/* ---- a simulated internal flash for image 4: 0x08048000 to 0x08080000, with the same window as
 * the real writer, and a stock calibration in slot 1 (its magic, then nothing) ---- */

#include "../src/common/flash_window.h"

#define SIM_BASE 0x08048000u
#define SIM_SIZE (0x08080000u - SIM_BASE)

static uint8_t sim_flash[SIM_SIZE];
static bool sim_ready;
int stub_flash_writes;          /* pages written since the last reset */
int stub_flash_fail_after = -1; /* fail every write after this many (a cut-off save); -1: never */
uint32_t stub_flash_lowest = 0xFFFFFFFFu, stub_flash_highest;

static void sim_init(void)
{
    if (sim_ready) return;
    memset(sim_flash, 0xFF, sizeof sim_flash);
    const uint8_t stock_magic[4] = {0x86, 0x4E, 0x4F, 0x43};  /* 0x434F4E86 */
    memcpy(sim_flash + (0x08050000u - SIM_BASE), stock_magic, 4);
    sim_ready = true;
}

void stub_flash_reset(void)
{
    sim_ready = false;
    sim_init();
    stub_flash_writes = 0;
    stub_flash_fail_after = -1;
    stub_flash_lowest = 0xFFFFFFFFu;
    stub_flash_highest = 0;
}

uint8_t *stub_flash_at(uint32_t addr)
{
    sim_init();
    return addr >= SIM_BASE && addr < SIM_BASE + SIM_SIZE ? sim_flash + (addr - SIM_BASE) : 0;
}

const uint8_t *engine_flash_map(uint32_t addr)
{
    return addr >= FLASH_WINDOW_START && addr < FLASH_WINDOW_END ? stub_flash_at(addr) : 0;
}

const char *engine_flash_write_page(uint32_t addr, const uint8_t *data)
{
    sim_init();
    if (!flash_page_allowed(addr)) return "refused: outside the calibration area";
    if (stub_flash_fail_after >= 0 && stub_flash_writes >= stub_flash_fail_after) return "the simulated flash stopped";
    memcpy(stub_flash_at(addr), data, FLASH_PAGE);
    stub_flash_writes++;
    if (addr < stub_flash_lowest) stub_flash_lowest = addr;
    if (addr > stub_flash_highest) stub_flash_highest = addr;
    return 0;
}

uint32_t engine_flash_size_kb(void) { return 512; }
