#include "lcd.h"

#include <libopencm3/stm32/fsmc.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>
#include <libopencm3/stm32/timer.h>

#include "../common/font8x8.h"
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

uint32_t lcd_init(void)
{
    bus_init();
    timing(60);
    /* Reset: PD13 low 10 ms, high, then the panel needs 120 ms. */
    gpio_set_mode(GPIOD, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO13);
    gpio_clear(GPIOD, GPIO13);
    delay_ms(10);
    gpio_set(GPIOD, GPIO13);
    delay_ms(120);
    panel_id = ((uint32_t)read_reg(0x0400) << 16) | ((uint32_t)read_reg(0x0401) << 8) | read_reg(0x0402);
    timing(5);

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
    lcd_fill(0, 0, LCD_WIDTH, LCD_HEIGHT, 0);
    return panel_id;
}

static void window(uint16_t x, uint16_t y, uint16_t w, uint16_t h)
{
    uint16_t x1 = (uint16_t)(x + w - 1), y1 = (uint16_t)(y + h - 1);
    const uint8_t cols[4] = {(uint8_t)(x >> 8), (uint8_t)x, (uint8_t)(x1 >> 8), (uint8_t)x1};
    const uint8_t rows[4] = {(uint8_t)(y >> 8), (uint8_t)y, (uint8_t)(y1 >> 8), (uint8_t)y1};
    reg(0x2A, cols, 4);
    reg(0x2B, rows, 4);
    LCD_CMD = 0x2C00;
}

void lcd_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color)
{
    if (x >= LCD_WIDTH || y >= LCD_HEIGHT || !w || !h) return;
    if (x + w > LCD_WIDTH) w = (uint16_t)(LCD_WIDTH - x);
    if (y + h > LCD_HEIGHT) h = (uint16_t)(LCD_HEIGHT - y);
    window(x, y, w, h);
    for (uint32_t n = (uint32_t)w * h; n; n--) LCD_DATA = color;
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

void backlight_set(double duty)
{
    if (duty < 0) duty = 0;
    if (duty > 1) duty = 1;
    duty_now = duty;
    TIM_CCR3(TIM2) = (uint32_t)(duty * 2000 + 0.5);
}

double backlight_duty(void) { return duty_now; }
