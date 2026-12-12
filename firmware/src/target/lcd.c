#include "lcd.h"

#include <stdlib.h>
#include <string.h>

#include <libopencm3/stm32/fsmc.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>
#include <libopencm3/stm32/timer.h>

#include "../common/font8x8.h"
#include "../common/out.h"
#include "board.h"

/* Register select is address line A16: commands at 0x60000000, data at 0x60020000. */
#define LCD_CMD (*(volatile uint16_t *)0x60000000u)
#define LCD_DATA (*(volatile uint16_t *)0x60020000u)
#define AFIO_MAPR2_FSMC_NADV (1u << 10)

static uint32_t panel_id;

/* NT35510 style: the high byte is the register, the low byte the parameter's index. */
static void reg(uint16_t r, const uint8_t *params, uint8_t n)
{
    if (n == 0) {
        LCD_CMD = (uint16_t)(r << 8);
        return;
    }
    for (uint8_t i = 0; i < n; i++) {
        LCD_CMD = (uint16_t)((r << 8) | i);
        LCD_DATA = params[i];
    }
}

static uint8_t read_reg(uint16_t cmd)
{
    LCD_CMD = cmd;
    return (uint8_t)LCD_DATA;
}

/* The gamma curve the panel's init uses for all five gamma registers (D1 to D5, and D6). */
static const uint8_t gamma_curve[52] = {
    0x00, 0x33, 0x00, 0x34, 0x00, 0x3A, 0x00, 0x4A, 0x00, 0x5C, 0x00, 0x81, 0x00, 0xA6, 0x00, 0xE5, 0x01, 0x13, 0x01,
    0x54, 0x01, 0x82, 0x01, 0xCA, 0x02, 0x00, 0x02, 0x01, 0x02, 0x34, 0x02, 0x67, 0x02, 0x84, 0x02, 0xA4, 0x02, 0xB7,
    0x02, 0xCF, 0x02, 0xDE, 0x02, 0xF2, 0x02, 0xFE, 0x03, 0x10, 0x03, 0x33, 0x03, 0x6D,
};

/* The init sequence for panel ID 00 80 00, as register, parameter count, parameters. */
static const uint8_t init_seq[] = {
    0xF0, 5, 0x55, 0xAA, 0x52, 0x08, 0x01,  /* manufacturer command set, page 1 */
    0xB0, 3, 0x0D, 0x0D, 0x0D,
    0xB1, 3, 0x0D, 0x0D, 0x0D,
    0xB2, 3, 0x00, 0x00, 0x00,
    0xB6, 3, 0x44, 0x44, 0x44,
    0xB7, 3, 0x34, 0x34, 0x34,
    0xB8, 3, 0x34, 0x34, 0x34,
    0xBF, 1, 0x01,
    0xB3, 3, 0x0F, 0x0F, 0x0F,
    0xB9, 3, 0x34, 0x34, 0x34,
    0xB5, 3, 0x08, 0x08, 0x08,
    0xC2, 1, 0x03,
    0xBA, 3, 0x34, 0x34, 0x34,
    0xBC, 3, 0x00, 0x78, 0x00,
    0xBD, 3, 0x00, 0x78, 0x00,
    0xBE, 2, 0x00, 0x64,
    0,  /* the gamma registers go here (D1 to D6) */
    0xF0, 5, 0x55, 0xAA, 0x52, 0x08, 0x00,  /* page 0 */
    0xB5, 1, 0x50,
    0xB1, 2, 0xCC, 0x00,
    0xB6, 1, 0x05,
    0xB7, 2, 0x77, 0x77,
    0xB8, 4, 0x01, 0x03, 0x03, 0x03,
    0xBC, 3, 0x02, 0x00, 0x00,
    0xBD, 5, 0x01, 0x84, 0x1C, 0x1C, 0x00,
    0xC9, 5, 0xD0, 0x02, 0x50, 0x50, 0x50,
    0x36, 1, 0x60,  /* landscape, 800 x 480 */
    0x35, 1, 0x00,  /* tearing-effect line on */
    0xFF, 4, 0xAA, 0x55, 0x25, 0x01,
    0xFC, 3, 0x16, 0xA2, 0x26,
    0x3A, 1, 0x06,
    0x3A, 1, 0x55,  /* 16 bits a pixel, RGB565 */
};

static void bus_init(void)
{
    rcc_periph_clock_enable(RCC_FSMC);
    AFIO_MAPR2 |= AFIO_MAPR2_FSMC_NADV;
    gpio_set_mode(GPIOD, GPIO_MODE_OUTPUT_50_MHZ, GPIO_CNF_OUTPUT_ALTFN_PUSHPULL,
                  GPIO0 | GPIO1 | GPIO4 | GPIO5 | GPIO7 | GPIO8 | GPIO9 | GPIO10 | GPIO11 | GPIO14 | GPIO15);
    gpio_set_mode(GPIOE, GPIO_MODE_OUTPUT_50_MHZ, GPIO_CNF_OUTPUT_ALTFN_PUSHPULL,
                  GPIO7 | GPIO8 | GPIO9 | GPIO10 | GPIO11 | GPIO12 | GPIO13 | GPIO14 | GPIO15);
    /* Bank 1, SRAM type, 16 bits, writes on. */
    FSMC_BCR1 = (1u << 0) | (1u << 4) | (1u << 12);
}

/* Access timing: the documented write timing, and a slower one for reading the panel ID. */
static void timing(uint8_t data_setup)
{
    FSMC_BTR1 = (2u << 0) | (2u << 4) | ((uint32_t)data_setup << 8);
}

uint32_t lcd_id(void) { return panel_id; }

/* Reset: PD13 low 10 ms, high, then the panel needs 120 ms. */
static void reset_pulse(void)
{
    gpio_set_mode(GPIOD, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO13);
    gpio_clear(GPIOD, GPIO13);
    delay_ms(10);
    gpio_set(GPIOD, GPIO13);
    delay_ms(120);
}

static uint32_t read_id(void)
{
    return ((uint32_t)read_reg(0x0400) << 16) | ((uint32_t)read_reg(0x0401) << 8) | read_reg(0x0402);
}

static void send_init(void)
{
    for (unsigned i = 0; i < sizeof init_seq;) {
        uint8_t r = init_seq[i++];
        if (r == 0) {
            for (uint8_t g = 0xD1; g <= 0xD6; g++) reg(g, gamma_curve, sizeof gamma_curve);
            continue;
        }
        uint8_t n = init_seq[i++];
        reg(r, &init_seq[i], n);
        i += n;
    }
    reg(0x11, 0, 0);  /* sleep out */
    delay_ms(120);
    reg(0x29, 0, 0);  /* display on */
    delay_ms(50);
}

uint32_t lcd_init(void)
{
    bus_init();
    timing(60);
    reset_pulse();
    panel_id = read_id();
    timing(5);
    send_init();
    lcd_fill(0, 0, LCD_WIDTH, LCD_HEIGHT, 0);
    return panel_id;
}

/* The rectangle the next pixels go to (0x2C00, memory write) or come from (0x2E00, memory read). */
static void window_for(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t memory_cmd)
{
    uint16_t x1 = (uint16_t)(x + w - 1), y1 = (uint16_t)(y + h - 1);
    const uint8_t cols[4] = {(uint8_t)(x >> 8), (uint8_t)x, (uint8_t)(x1 >> 8), (uint8_t)x1};
    const uint8_t rows[4] = {(uint8_t)(y >> 8), (uint8_t)y, (uint8_t)(y1 >> 8), (uint8_t)y1};
    reg(0x2A, cols, 4);
    reg(0x2B, rows, 4);
    LCD_CMD = memory_cmd;
}

static void window(uint16_t x, uint16_t y, uint16_t w, uint16_t h) { window_for(x, y, w, h, 0x2C00); }

void lcd_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color)
{
    if (x >= LCD_WIDTH || y >= LCD_HEIGHT || !w || !h) return;
    if (x + w > LCD_WIDTH) w = (uint16_t)(LCD_WIDTH - x);
    if (y + h > LCD_HEIGHT) h = (uint16_t)(LCD_HEIGHT - y);
    window(x, y, w, h);
    for (uint32_t n = (uint32_t)w * h; n; n--) LCD_DATA = color;
}

void lcd_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px)
{
    if (x >= LCD_WIDTH || y >= LCD_HEIGHT || x + w > LCD_WIDTH || y + h > LCD_HEIGHT || !w || !h) return;
    window(x, y, w, h);
    for (uint32_t n = (uint32_t)w * h; n; n--) LCD_DATA = *px++;
}

void lcd_capture(void (*put)(const char *s, size_t n))
{
    /* Read back as RGB 888, two words a pixel: red and green, then blue and a zero byte, after
     * one dummy read (measured on this panel: 0x1234 written reads 0000 1045 A500). */
    window_for(0, 0, LCD_WIDTH, LCD_HEIGHT, 0x2E00);
    (void)LCD_DATA;
    char buf[128];
    size_t n = 0;
    for (uint32_t i = (uint32_t)LCD_WIDTH * LCD_HEIGHT; i; i--) {
        uint16_t rg = LCD_DATA, bx = LCD_DATA;
        uint16_t v = RGB565(rg >> 8, rg & 0xFF, bx >> 8);
        buf[n++] = (char)(v & 0xFF);
        buf[n++] = (char)(v >> 8);
        if (n == sizeof buf) {
            put(buf, n);
            n = 0;
        }
    }
    if (n) put(buf, n);
}

uint16_t lcd_text(uint16_t x, uint16_t y, const char *s, uint16_t fg, uint16_t bg, uint8_t scale)
{
    uint16_t size = (uint16_t)(8 * scale);
    for (; *s && x + size <= LCD_WIDTH; s++, x = (uint16_t)(x + size)) {
        unsigned char c = (unsigned char)*s;
        if (c < FONT8X8_FIRST || c >= FONT8X8_FIRST + FONT8X8_COUNT) c = '?';
        const uint8_t *g = font8x8[c - FONT8X8_FIRST];
        window(x, y, size, size);
        for (uint8_t row = 0; row < 8; row++) {
            for (uint8_t sy = 0; sy < scale; sy++) {
                for (uint8_t col = 0; col < 8; col++) {
                    uint16_t px = (g[row] >> col) & 1 ? fg : bg;
                    for (uint8_t sx = 0; sx < scale; sx++) LCD_DATA = px;
                }
            }
        }
    }
    return x;
}

/* The backlight's polarity is not known for certain, so it starts at half: visible either way. */
static double duty_now = 0.5;

void backlight_init(void)
{
    rcc_periph_clock_enable(RCC_TIM2);
    gpio_set_mode(GPIOA, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_ALTFN_PUSHPULL, GPIO2);
    /* 72 MHz / 72 = 1 MHz; 2000 counts = 500 Hz. */
    TIM_PSC(TIM2) = 71;
    TIM_ARR(TIM2) = 1999;
    TIM_CCMR2(TIM2) = TIM_CCMR2_OC3M_PWM1 | TIM_CCMR2_OC3PE;
    TIM_CCER(TIM2) = TIM_CCER_CC3E;
    backlight_set(duty_now);
    TIM_EGR(TIM2) = TIM_EGR_UG;
    TIM_CR1(TIM2) = TIM_CR1_ARPE | TIM_CR1_CEN;
}

void beeper_init(void)
{
    /* PA10, TIM1 channel 3 at 1 kHz, half duty when sounding (docs/firmware-hardware.md, section 8). */
    rcc_periph_clock_enable(RCC_TIM1);
    gpio_set_mode(GPIOA, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_ALTFN_PUSHPULL, GPIO10);
    TIM_PSC(TIM1) = 71;
    TIM_ARR(TIM1) = 999;
    TIM_CCMR2(TIM1) = TIM_CCMR2_OC3M_PWM1 | TIM_CCMR2_OC3PE;
    TIM_CCR3(TIM1) = 0;
    TIM_CCER(TIM1) = TIM_CCER_CC3E;
    TIM_BDTR(TIM1) = TIM_BDTR_MOE;  /* TIM1's outputs need the main output enable */
    TIM_EGR(TIM1) = TIM_EGR_UG;
    TIM_CR1(TIM1) = TIM_CR1_ARPE | TIM_CR1_CEN;
}

void beeper(bool on) { TIM_CCR3(TIM1) = on ? 499 : 0; }

void backlight_set(double duty)
{
    if (duty < 0) duty = 0;
    if (duty > 1) duty = 1;
    duty_now = duty;
    TIM_CCR3(TIM2) = (uint32_t)(duty * 2000 + 0.5);
}

double backlight_duty(void) { return duty_now; }

/* The `lcd` shell command: looks at the display bus and panel by hand, for bringing up a panel
 * this firmware doesn't drive yet. It writes only the display bus, its timing registers and the
 * panel's reset line. */

#define REG32(a) (*(volatile uint32_t *)(a))

static bool hex(const char *s, uint32_t *v)
{
    if (!s || !*s) return false;
    char *end;
    unsigned long x = strtoul(s, &end, 16);
    if (*end) return false;
    *v = (uint32_t)x;
    return true;
}

static void show(const char *name, uint32_t v, int digits)
{
    out_str(name);
    out_hex(v, digits);
    out_crlf();
}

static void dump(void)
{
    static const struct {
        const char *name;
        uint32_t addr;
    } regs[] = {
        {"FSMC_BCR1   ", 0xA0000000u}, {"FSMC_BTR1   ", 0xA0000004u}, {"FSMC_BWTR1  ", 0xA0000104u},
        {"RCC_AHBENR  ", 0x40021014u}, {"RCC_APB2ENR ", 0x40021018u}, {"AFIO_MAPR   ", 0x40010004u},
        {"AFIO_MAPR2  ", 0x4001001Cu}, {"GPIOD_CRL   ", 0x40011400u}, {"GPIOD_CRH   ", 0x40011404u},
        {"GPIOD_IDR   ", 0x40011408u}, {"GPIOD_ODR   ", 0x4001140Cu}, {"GPIOE_CRL   ", 0x40011800u},
        {"GPIOE_CRH   ", 0x40011804u}, {"GPIOE_IDR   ", 0x40011808u}, {"GPIOE_ODR   ", 0x4001180Cu},
    };
    for (unsigned i = 0; i < sizeof regs / sizeof regs[0]; i++) show(regs[i].name, REG32(regs[i].addr), 8);
}

static void usage(void)
{
    out_line("usage: lcd regs | id | rd {cmd16} [n] | reg {r8} [p8 ...] | cmd {w16} | data {w16}");
    out_line("       | bcr {hex} | btr {hex} | bwtr {hex} | reset | init | fill {rgb565} [x y w h]");
    out_line("       | text {rgb565} | pix {x} {y} {rgb565}");
}

void lcd_probe(int argc, char **argv)
{
    uint32_t a[6] = {0};
    for (int i = 1; i < argc && i < 7; i++) {
        if (!hex(argv[i], &a[i - 1])) {
            usage();
            return;
        }
    }
    const char *c = argc ? argv[0] : "";
    if (!strcmp(c, "regs")) {
        dump();
    } else if (!strcmp(c, "id")) {
        show("", read_id(), 6);
    } else if (!strcmp(c, "rd") && argc >= 2) {
        /* The command, then n data reads (the first is often a dummy read). */
        uint32_t n = argc >= 3 ? a[1] : 1;
        if (n < 1 || n > 16) n = 1;
        LCD_CMD = (uint16_t)a[0];
        for (uint32_t i = 0; i < n; i++) {
            out_hex(LCD_DATA, 4);
            out_char(i + 1 < n ? ' ' : '\r');
        }
        out_char('\n');
    } else if (!strcmp(c, "reg") && argc >= 2) {
        uint8_t p[5];
        for (int i = 0; i < argc - 2 && i < 5; i++) p[i] = (uint8_t)a[i + 1];
        reg((uint16_t)a[0], p, (uint8_t)(argc - 2 > 5 ? 5 : argc - 2));
    } else if (!strcmp(c, "cmd") && argc == 2) {
        LCD_CMD = (uint16_t)a[0];
    } else if (!strcmp(c, "data") && argc == 2) {
        LCD_DATA = (uint16_t)a[0];
    } else if (!strcmp(c, "bcr") && argc == 2) {
        REG32(0xA0000000u) = a[0];
    } else if (!strcmp(c, "btr") && argc == 2) {
        REG32(0xA0000004u) = a[0];
    } else if (!strcmp(c, "bwtr") && argc == 2) {
        REG32(0xA0000104u) = a[0];
    } else if (!strcmp(c, "reset")) {
        reset_pulse();
    } else if (!strcmp(c, "init")) {
        send_init();
    } else if (!strcmp(c, "fill") && (argc == 2 || argc == 6)) {
        if (argc == 6) lcd_fill((uint16_t)a[1], (uint16_t)a[2], (uint16_t)a[3], (uint16_t)a[4], (uint16_t)a[0]);
        else lcd_fill(0, 0, LCD_WIDTH, LCD_HEIGHT, (uint16_t)a[0]);
    } else if (!strcmp(c, "text") && argc == 2) {
        lcd_text(16, 400, "lcd text: the display draws", (uint16_t)a[0], 0, 3);
    } else if (!strcmp(c, "pix") && argc == 4) {
        lcd_fill((uint16_t)a[0], (uint16_t)a[1], 1, 1, (uint16_t)a[2]);
    } else {
        usage();
    }
}
