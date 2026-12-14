/* The NanoVNA-H's display: an ILI9341, 320 x 240 in landscape, on SPI1 (PB3 clock, PB5 data out,
 * PB4 in) with chip select PB6, data/command PB7 and reset PA15 (docs/h-firmware.md, section 1).
 * Its start-up sequence is hugen79's (ili9341.c). Every wait has a limit: a display that doesn't
 * take its bytes leaves a blank screen, never a hung firmware. */
#include "lcd_h.h"

#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>
#include <libopencm3/stm32/spi.h>

#include "board_h.h"

#define CS_LOW() gpio_clear(GPIOB, GPIO6)
#define CS_HIGH() gpio_set(GPIOB, GPIO6)
#define DC_CMD() gpio_clear(GPIOB, GPIO7)
#define DC_DATA() gpio_set(GPIOB, GPIO7)

static bool ready;

static void wait_flag_clear(uint32_t flag)
{
    for (uint32_t i = 0; (SPI_SR(SPI1) & flag) && i < 10000; i++) {
    }
}

static void wait_tx_room(void)
{
    for (uint32_t i = 0; !(SPI_SR(SPI1) & SPI_SR_TXE) && i < 10000; i++) {
    }
}

/* Frames of 8 or 16 bits (CR2's data size). */
static void bits(int n)
{
    wait_flag_clear(SPI_SR_BSY);
    SPI_CR2(SPI1) = (SPI_CR2(SPI1) & ~0x0F00u) | (n == 16 ? 0x0F00u : 0x0700u);
}

static void send8(uint8_t v)
{
    wait_tx_room();
    *(volatile uint8_t *)&SPI_DR(SPI1) = v;
}

static void send16(uint16_t v)
{
    wait_tx_room();
    *(volatile uint16_t *)&SPI_DR(SPI1) = v;  /* written at the size of its frames */
}

static void command(uint8_t cmd, int len, const uint8_t *data)
{
    bits(8);
    CS_LOW();
    DC_CMD();
    send8(cmd);
    wait_flag_clear(SPI_SR_BSY);
    DC_DATA();
    while (len-- > 0) send8(*data++);
    wait_flag_clear(SPI_SR_BSY);
}

/* cmd, length, data ...; 0 ends it. hugen79's ili9341_init_seq. */
static const uint8_t init_seq[] = {
    0xCF, 3, 0x00, 0x83, 0x30,                   /* power control B */
    0xED, 4, 0x64, 0x03, 0x12, 0x81,             /* power-on sequence */
    0xE8, 3, 0x85, 0x01, 0x79,                   /* driver timing A */
    0xCB, 5, 0x39, 0x2C, 0x00, 0x34, 0x02,       /* power control A */
    0xF7, 1, 0x20,                               /* pump ratio */
    0xEA, 2, 0x00, 0x00,                         /* driver timing B */
    0xC0, 1, 0x26,                               /* power control 1 */
    0xC1, 1, 0x11,                               /* power control 2 */
    0xC5, 2, 0x35, 0x3E,                         /* VCOM 1 */
    0xC7, 1, 0xBE,                               /* VCOM 2 */
    0x36, 1, 0x28,                               /* memory access: landscape */
    0x3A, 1, 0x55,                               /* 16 bits a pixel */
    0xB1, 2, 0x00, 0x1B,                         /* frame rate */
    0xF2, 1, 0x08,                               /* 3-gamma off */
    0x26, 1, 0x01,                               /* gamma curve 1 */
    0xE0, 15, 0x1F, 0x1A, 0x18, 0x0A, 0x0F, 0x06, 0x45, 0x87, 0x32, 0x0A, 0x07, 0x02, 0x07, 0x05, 0x00,
    0xE1, 15, 0x00, 0x25, 0x27, 0x05, 0x10, 0x09, 0x3A, 0x78, 0x4D, 0x05, 0x18, 0x0D, 0x38, 0x3A, 0x1F,
    0x2A, 4, 0x00, 0x00, 0x01, 0x3F,             /* columns 0 to 319 */
    0x2B, 4, 0x00, 0x00, 0x00, 0xEF,             /* rows 0 to 239 */
    0xB7, 1, 0x06,                               /* entry mode */
    0xB6, 4, 0x0A, 0x82, 0x27, 0x00,             /* display function */
    0x11, 0,                                     /* sleep out */
    0,
};

void lcd_h_init(void)
{
    rcc_periph_clock_enable(RCC_SPI1);
    gpio_mode_setup(GPIOB, GPIO_MODE_AF, GPIO_PUPD_NONE, GPIO3 | GPIO4 | GPIO5);
    gpio_set_output_options(GPIOB, GPIO_OTYPE_PP, GPIO_OSPEED_HIGH, GPIO3 | GPIO5);
    gpio_set_af(GPIOB, GPIO_AF0, GPIO3 | GPIO4 | GPIO5);
    gpio_set(GPIOB, GPIO6 | GPIO7);
    gpio_mode_setup(GPIOB, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO6 | GPIO7);
    gpio_set_output_options(GPIOB, GPIO_OTYPE_PP, GPIO_OSPEED_HIGH, GPIO6 | GPIO7);
    /* Master, software chip select, 24 MHz (the clock over 2), mode 0; 8-bit frames to begin with,
     * the receive flag at a quarter full. */
    SPI_CR1(SPI1) = 0;
    SPI_CR1(SPI1) = SPI_CR1_MSTR | SPI_CR1_SSM | SPI_CR1_SSI;
    SPI_CR2(SPI1) = 0x0700 | SPI_CR2_FRXTH;
    SPI_CR1(SPI1) |= SPI_CR1_SPE;

    gpio_clear(GPIOA, GPIO15);  /* reset (board_init left it low) */
    delay_ms(10);
    gpio_set(GPIOA, GPIO15);
    delay_ms(10);
    command(0x01, 0, 0);  /* software reset */
    delay_ms(5);
    command(0x28, 0, 0);  /* display off */
    for (const uint8_t *p = init_seq; *p; p += 2 + p[1]) {
        command(p[0], p[1], p + 2);
        delay_ms(5);
    }
    delay_ms(100);
    command(0x29, 0, 0);  /* display on */
    CS_HIGH();
    ready = true;
}

static void window(uint16_t x, uint16_t y, uint16_t w, uint16_t h)
{
    uint8_t xx[4] = {(uint8_t)(x >> 8), (uint8_t)x, (uint8_t)((x + w - 1) >> 8), (uint8_t)(x + w - 1)};
    uint8_t yy[4] = {(uint8_t)(y >> 8), (uint8_t)y, (uint8_t)((y + h - 1) >> 8), (uint8_t)(y + h - 1)};
    command(0x2A, 4, xx);
    command(0x2B, 4, yy);
    command(0x2C, 0, 0);
    bits(16);
}

/* One byte out and one in. */
static uint8_t exchange(uint8_t v)
{
    wait_tx_room();
    *(volatile uint8_t *)&SPI_DR(SPI1) = v;
    for (uint32_t i = 0; !(SPI_SR(SPI1) & SPI_SR_RXNE) && i < 10000; i++) {
    }
    return *(volatile uint8_t *)&SPI_DR(SPI1);
}

bool lcd_h_read_row(uint16_t y, uint16_t *px)
{
    if (!ready) return false;
    /* As hugen79's ili9341_read_memory: the row's window, memory read (0x2E), a dummy byte, then
     * three bytes a pixel (6 bits of each colour, high-aligned). */
    uint8_t xx[4] = {0, 0, (uint8_t)((H_LCD_W - 1) >> 8), (uint8_t)(H_LCD_W - 1)};
    uint8_t yy[4] = {(uint8_t)(y >> 8), (uint8_t)y, (uint8_t)(y >> 8), (uint8_t)y};
    command(0x2A, 4, xx);
    command(0x2B, 4, yy);
    command(0x2E, 0, 0);
    bits(8);
    for (uint32_t i = 0; (SPI_SR(SPI1) & SPI_SR_RXNE) && i < 64; i++) (void)*(volatile uint8_t *)&SPI_DR(SPI1);
    (void)exchange(0);
    for (uint16_t i = 0; i < H_LCD_W; i++) {
        uint8_t r = exchange(0), g = exchange(0), b = exchange(0);
        px[i] = (uint16_t)(((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3));
    }
    wait_flag_clear(SPI_SR_BSY);
    CS_HIGH();
    return true;
}

void lcd_h_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color)
{
    if (!ready || !w || !h) return;
    window(x, y, w, h);
    for (uint32_t n = (uint32_t)w * h; n; n--) send16(color);
    wait_flag_clear(SPI_SR_BSY);
    CS_HIGH();
}

void lcd_h_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px)
{
    if (!ready || !w || !h) return;
    window(x, y, w, h);
    for (uint32_t n = (uint32_t)w * h; n; n--) send16(*px++);
    wait_flag_clear(SPI_SR_BSY);
    CS_HIGH();
}
