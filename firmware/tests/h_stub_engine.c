/* A simulated NanoVNA-H behind h_engine.h, for the host tests: a device on each port (open,
 * short, load, a through, an antenna with a dip, or nothing) seen through a receiver with error
 * terms of its own, so a calibration has something to take out. */
#include "h_stub_engine.h"

#include <math.h>
#include <string.h>
#include <time.h>

#include "../src/common/out.h"
#include "../src/h/h_engine.h"

enum h_stub_dut h_stub_dut = H_DUT_LOAD;
bool h_stub_errors = true;
bool h_stub_fail;
long h_stub_measurements;
int h_stub_restarts, h_stub_dfu;
bool (*h_stub_stop_hook)(void);

static uint32_t settle = 3;

static uint32_t avg = 1;

uint32_t h_avg_blocks(uint32_t set)
{
    if (set >= 1 && set <= 16) avg = set;
    return avg;
}

uint32_t h_settle_blocks(uint32_t set)
{
    if (set) settle = set;
    return settle;
}

/* Complex numbers in doubles, the simulation's own. */
typedef struct {
    double re, im;
} z;
static z zadd(z a, z b) { return (z){a.re + b.re, a.im + b.im}; }
static z zsub(z a, z b) { return (z){a.re - b.re, a.im - b.im}; }
static z zmul(z a, z b) { return (z){a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re}; }
static z zdiv(z a, z b)
{
    double d = b.re * b.re + b.im * b.im;
    return (z){(a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d};
}
static z zpolar(double r, double ph) { return (z){r * cos(ph), r * sin(ph)}; }

/* What is on the ports at f: S11 and S21. */
static void device(double f, z *s11, z *s21)
{
    *s21 = (z){0, 0};
    switch (h_stub_dut) {
    case H_DUT_OPEN: *s11 = (z){1, 0}; break;
    case H_DUT_SHORT: *s11 = (z){-1, 0}; break;
    case H_DUT_LOAD: *s11 = (z){0, 0}; break;
    case H_DUT_THRU:
        *s11 = (z){0, 0};
        *s21 = zpolar(1, -2 * M_PI * f * 1e-9);  /* 1 ns of cable */
        break;
    case H_DUT_ANTENNA: {
        /* A dip at 868 MHz: |S11| from 0.9 down to 0.1. */
        double x = (f - 868e6) / 30e6;
        *s11 = zpolar(0.1 + 0.8 * (x * x / (1 + x * x)), atan(x));
        break;
    }
    default: *s11 = (z){0, 0}; break;
    }
}

int h_measure(uint32_t freq, float s11[2], float s21[2])
{
    if (h_stub_fail || freq < H_MIN_HZ || freq > H_MAX_HZ) return -1;
    h_stub_measurements++;
    double f = freq;
    z g, t;
    device(f, &g, &t);
    z m11 = g, m21 = t;
    if (h_stub_errors) {
        /* The raw readings of an H are small, as the bench H's (2026-12-14, at 868 MHz: a load
         * 0.018, an open 0.06, a short 0.0005, a through -12.6 dB): a bridge that loses most of
         * the signal, with directivity, source match and tracking that wander with frequency. */
        double u = f / 1.5e9;
        z e00 = zpolar(0.015 + 0.01 * u, 1.0 + 3 * u);
        z e11 = zpolar(0.3 + 0.2 * u, -0.5 + 2 * u);
        z e10e01 = zpolar(0.045 - 0.015 * u, -2 * M_PI * f * 2e-9);
        z et = zpolar(0.3 - 0.1 * u, -2 * M_PI * f * 3e-9);
        z ex = zpolar(0.001, 0.3);
        z one = {1, 0};
        z denom = zsub(one, zmul(e11, g));
        m11 = zadd(e00, zdiv(zmul(e10e01, g), denom));
        m21 = zadd(ex, zdiv(zmul(et, t), denom));
    }
    s11[0] = (float)m11.re;
    s11[1] = (float)m11.im;
    s21[0] = (float)m21.re;
    s21[1] = (float)m21.im;
    return 0;
}

void h_hw_report(char *out, size_t n) { strncpy(out, "si5351 ok, tlv320aic3204 ok, i2s ok (simulated)", n - 1), out[n - 1] = 0; }

uint32_t h_millis(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)(ts.tv_sec * 1000 + ts.tv_nsec / 1000000);
}

uint32_t h_battery_mv(void) { return 4012; }
void h_uid(char out[25]) { strcpy(out, "0123456789ABCDEF01234567"); }
uint32_t h_idcode(void) { return 0x20006448u; }
uint32_t h_flash_kb(void) { return 128; }
bool h_stop_requested(void) { return h_stub_stop_hook && h_stub_stop_hook(); }
void h_led(bool on) { (void)on; }
const char *h_reset_cause(void) { return "power-on"; }
size_t h_last_end(char *out, size_t n)
{
    if (n) out[0] = 0;
    return 0;
}

void h_restart(bool dfu)
{
    h_stub_restarts++;
    if (dfu) h_stub_dfu++;
}

void h_diag(int what) { (void)what; }
void h_diag_codec(void) { out_line("codec: simulated"); }
void h_measure_fresh(void) {}

/* The jog switch pushed once that many more points have been measured (-1: never). */
int h_stub_push_after = -1;
bool h_jog_push_taken(void)
{
    if (h_stub_push_after < 0) return false;
    if (h_stub_push_after-- > 0) return false;
    h_stub_push_after = -1;
    return true;
}
void h_stack_used(uint32_t *used, uint32_t *room)
{
    *used = 0;
    *room = 0;
}

/* The panel: pressed at a screen point, read through a made-up raw mapping (flipped across, with
 * an offset and a slope of its own) that the calibration has to undo. */
bool h_stub_touch;
int h_stub_touch_x, h_stub_touch_y;
bool h_touch_raw(uint16_t *rx, uint16_t *ry)
{
    if (!h_stub_touch) return false;
    *rx = (uint16_t)(3800 - h_stub_touch_x * 11);
    *ry = (uint16_t)(300 + h_stub_touch_y * 14);
    return true;
}
void h_diag_levels(uint32_t freq)
{
    (void)freq;
    out_line("levels: simulated");
}
static uint32_t stub_seventh = 1375000000u;
uint32_t h_seventh(bool set, uint32_t hz)
{
    if (set) stub_seventh = hz;
    return stub_seventh;
}

uint16_t h_stub_screen[H_SCREEN_H][H_SCREEN_W] = {{0}};

void h_screen_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color)
{
    for (uint16_t r = y; r < y + h && r < H_SCREEN_H; r++)
        for (uint16_t c = x; c < x + w && c < H_SCREEN_W; c++) h_stub_screen[r][c] = color;
}

void h_screen_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px)
{
    for (uint16_t r = 0; r < h; r++)
        for (uint16_t c = 0; c < w; c++)
            if (y + r < H_SCREEN_H && x + c < H_SCREEN_W) h_stub_screen[y + r][x + c] = px[r * w + c];
}

bool h_host_connected(void) { return true; }
void h_feed(void) {}

extern void out_write(const char *s, size_t n);

void h_screen_capture(void)
{
    for (int y = 0; y < 240; y++)
        for (int x = 0; x < 320; x++) {
            char b[2] = {(char)(h_stub_screen[y][x] >> 8), (char)h_stub_screen[y][x]};
            out_write(b, 2);
        }
}

/* The flash window, 32 KB, erased to begin with; a write can be made to fail after n pages. */
uint8_t h_stub_flash[32 * 1024] = {0};
int h_stub_flash_writes, h_stub_flash_fail_after = -1;
static bool flash_ready;

const uint8_t *h_flash_map(uint32_t addr)
{
    if (!flash_ready) {
        memset(h_stub_flash, 0xFF, sizeof h_stub_flash);
        flash_ready = true;
    }
    return addr >= 0x08018000u && addr < 0x08020000u ? h_stub_flash + (addr - 0x08018000u) : 0;
}

const char *h_flash_write_page(uint32_t addr, const uint8_t *data)
{
    uint8_t *at = (uint8_t *)h_flash_map(addr);
    if (!at || addr % 2048) return "refused: outside the calibration area";
    if (h_stub_flash_fail_after >= 0 && h_stub_flash_writes >= h_stub_flash_fail_after) {
        memset(at, 0xFF, 2048);  /* erased, then the power went */
        return "programming failed";
    }
    h_stub_flash_writes++;
    memcpy(at, data, 2048);
    return 0;
}
