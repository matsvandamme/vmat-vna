/* The NanoVNA-H's I2C bus and the two chips on it: the Si5351 (0x60) and the TLV320AIC3204 codec
 * (0x18) (docs/h-firmware.md, section 3). Every wait has a time limit: a chip that doesn't answer
 * makes a measurement fail, never the firmware hang. */
#include "hw_h.h"

#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/i2c.h>
#include <libopencm3/stm32/rcc.h>

#include "../si5351_h.h"
#include "board_h.h"

#define SI5351_ADDR 0x60
#define CODEC_ADDR 0x18
/* 400 kHz from the internal 8 MHz clock: hugen79's I2C timing value. */
#define I2C_TIMING 0x00300506u
/* About 2 ms of polling at 48 MHz. */
#define I2C_LOOPS 20000u

/* For `diag levels`: the writes that failed, by chip. */
uint32_t hw_h_i2c_failures[2];

static void failed(uint8_t addr) { hw_h_i2c_failures[addr == CODEC_ADDR]++; }

static bool wait_flag(uint32_t mask)
{
    for (uint32_t i = 0; i < I2C_LOOPS; i++) {
        uint32_t isr = I2C_ISR(I2C1);
        if (isr & (I2C_ISR_NACKF | I2C_ISR_BERR | I2C_ISR_ARLO)) return false;
        if (isr & mask) return true;
    }
    return false;
}

/* After a failure: the bus released and the block started again. */
static void recover(void)
{
    I2C_CR1(I2C1) &= ~I2C_CR1_PE;
    for (volatile int i = 0; i < 100; i++) {
    }
    I2C_ICR(I2C1) = 0x3F38;  /* every flag */
    I2C_CR1(I2C1) |= I2C_CR1_PE;
}

static bool write_bytes(uint8_t addr, const uint8_t *d, uint8_t n)
{
    for (uint32_t i = 0; I2C_ISR(I2C1) & I2C_ISR_BUSY; i++) {
        if (i > I2C_LOOPS) {
            recover();
            return false;
        }
    }
    I2C_ICR(I2C1) = 0x3F38;
    I2C_CR2(I2C1) = ((uint32_t)addr << 1) | ((uint32_t)n << I2C_CR2_NBYTES_SHIFT) | I2C_CR2_AUTOEND | I2C_CR2_START;
    for (uint8_t i = 0; i < n; i++) {
        if (!wait_flag(I2C_ISR_TXIS)) {
            failed(addr);
            recover();
            return false;
        }
        I2C_TXDR(I2C1) = d[i];
    }
    if (!wait_flag(I2C_ISR_STOPF)) {
        failed(addr);
        recover();
        return false;
    }
    I2C_ICR(I2C1) = I2C_ICR_STOPCF;
    return true;
}

/* One of the codec's registers read back on `page` (for `diag codec`); -1 when it doesn't answer.
 * The page is left at 0, as everything else here expects. */
int hw_h_codec_read(uint8_t page, uint8_t reg)
{
    uint8_t sel[2] = {0x00, page};
    if (!write_bytes(CODEC_ADDR, sel, 2)) return -1;
    int v = -1;
    for (uint32_t i = 0; I2C_ISR(I2C1) & I2C_ISR_BUSY; i++) {
        if (i > I2C_LOOPS) {
            recover();
            goto back;
        }
    }
    I2C_ICR(I2C1) = 0x3F38;
    I2C_CR2(I2C1) = ((uint32_t)CODEC_ADDR << 1) | (1u << I2C_CR2_NBYTES_SHIFT) | I2C_CR2_START;  /* the register, no stop */
    if (!wait_flag(I2C_ISR_TXIS)) {
        recover();
        goto back;
    }
    I2C_TXDR(I2C1) = reg;
    if (!wait_flag(I2C_ISR_TC)) {
        recover();
        goto back;
    }
    I2C_CR2(I2C1) = ((uint32_t)CODEC_ADDR << 1) | I2C_CR2_RD_WRN | (1u << I2C_CR2_NBYTES_SHIFT) | I2C_CR2_AUTOEND |
                    I2C_CR2_START;  /* a repeated start, one byte back */
    if (!wait_flag(I2C_ISR_RXNE)) {
        recover();
        goto back;
    }
    v = (int)(I2C_RXDR(I2C1) & 0xFF);
    if (!wait_flag(I2C_ISR_STOPF)) {
        recover();
        v = -1;
        goto back;
    }
    I2C_ICR(I2C1) = I2C_ICR_STOPCF;
back:
    sel[1] = 0;
    if (!write_bytes(CODEC_ADDR, sel, 2)) return -1;
    return v;
}

bool hw_h_probe(uint8_t addr)
{
    /* A write of nothing: the chip answers its address or doesn't. */
    for (uint32_t i = 0; I2C_ISR(I2C1) & I2C_ISR_BUSY; i++) {
        if (i > I2C_LOOPS) {
            recover();
            return false;
        }
    }
    I2C_ICR(I2C1) = 0x3F38;
    I2C_CR2(I2C1) = ((uint32_t)addr << 1) | I2C_CR2_AUTOEND | I2C_CR2_START;
    bool stopped = false, nack = false;
    for (uint32_t i = 0; i < I2C_LOOPS; i++) {
        uint32_t isr = I2C_ISR(I2C1);
        if (isr & I2C_ISR_NACKF) nack = true;
        if (isr & I2C_ISR_STOPF) {
            stopped = true;
            break;
        }
    }
    I2C_ICR(I2C1) = 0x3F38;
    if (!stopped) recover();
    return stopped && !nack;
}

bool hw_h_si5351_ok(void) { return hw_h_probe(SI5351_ADDR); }
bool hw_h_codec_ok(void) { return hw_h_probe(CODEC_ADDR); }

static bool si_apply(const struct si5351h_write *w, int n)
{
    bool ok = true;
    for (int i = 0; i < n; i++) {
        uint8_t b[9];
        b[0] = w[i].reg;
        for (uint8_t k = 0; k < w[i].len; k++) b[1 + k] = w[i].data[k];
        ok &= write_bytes(SI5351_ADDR, b, (uint8_t)(w[i].len + 1));
    }
    return ok;
}

static bool codec(uint8_t reg, uint8_t v)
{
    uint8_t b[2] = {reg, v};
    return write_bytes(CODEC_ADDR, b, 2);
}

/* The codec's start-up, register by register as edy555's and hugen79's tlv320aic3204.c has it:
 * its PLL from the 8 MHz on MCLK to 86.016 MHz, ADCs at 48 kHz (OSR 128), BCLK and WCLK driven
 * by the codec (32 bit clocks a frame, 16 a channel), the left ADC on IN2 (the reference mixer) and the right on IN3
 * (reflection) or IN1 (transmission), 10 kohm inputs, the PGAs at their lowest gain. A page
 * change is register 0. 0xFF marks the 40 ms the references need. */
static const uint8_t codec_init[][2] = {
    {0x00, 0x00}, {0x01, 0x01},                 /* page 0, software reset */
    {0x04, 0x43},                               /* PLL clock high, from MCLK, codec clock from PLL */
    {0x05, 0x91}, {0x06, 0x0A}, {0x07, 29}, {0x08, 96}, /* PLL on, P = 1, R = 1, J = 10, D = 7520 */
    {0x0B, 0x82}, {0x0C, 0x87},                 /* NDAC 2, MDAC 7 */
    {0x0D, 0x00}, {0x0E, 0x80},                 /* DAC OSR 128 */
    {0x3C, 0x08},                               /* DAC processing block 8 */
    {0x1B, 0x0C},                               /* I2S, 16 bits, BCLK and WCLK outputs */
    {0x1E, 0x80 + 28},                          /* BCLK = DAC_CLK (43.008 MHz) / 28: 1.536 MHz, 32 a frame */
    {0x25, 0xEE},                               /* DAC power */
    {0x00, 0x01},                               /* page 1 */
    {0x01, 0x08},                               /* crude AVdd off */
    {0x02, 0x01},                               /* master analogue power control */
    {0x7B, 0x01},                               /* reference charging 40 ms */
    {0x0A, 0x33},                               /* input common mode 0.9 V, headphone 1.65 V */
    {0x00, 0x00},                               /* page 0 */
    {0x12, 0x87}, {0x13, 0x82},                 /* NADC 7, MADC 2 */
    {0x14, 0x80},                               /* ADC OSR 128 */
    {0x3D, 0x01},                               /* ADC processing block 1 */
    {0x00, 0x01},                               /* page 1 */
    {0x3D, 0x00},                               /* ADC power tune PTM_R4 */
    {0x47, 0x32},                               /* MicPGA start-up delay 3.1 ms */
    {0x7B, 0x01},                               /* reference charging 40 ms */
    {0x34, 0x10}, {0x36, 0x10},                 /* IN2L to left +, IN2R to left -, 10 kohm */
    {0x37, 0x04}, {0x39, 0x04},                 /* IN3R to right +, IN3L to right -, 10 kohm */
    {0x3B, 5}, {0x3C, 5},                       /* left and right PGA unmuted, 2.5 dB */
    {0xFF, 40},                                 /* the 40 ms */
    {0x00, 0x00},                               /* page 0 */
    {0x51, 0xC0},                               /* both ADCs on */
    {0x52, 0x00},                               /* both ADCs unmuted */
};

bool hw_h_codec_init(void)
{
    bool ok = true;
    for (unsigned i = 0; i < sizeof codec_init / sizeof codec_init[0]; i++) {
        if (codec_init[i][0] == 0xFF) delay_ms(codec_init[i][1]);
        else ok &= codec(codec_init[i][0], codec_init[i][1]);
    }
    return ok;
}

bool hw_h_codec_select(int channel)
{
    /* The right ADC's input: IN3 (reflection, port 1) or IN1 (transmission, port 2). */
    bool ok = codec(0x00, 0x01);
    if (channel == HW_H_REFLECTION) ok &= codec(0x37, 0x04) && codec(0x39, 0x04);
    else ok &= codec(0x37, 0x40) && codec(0x39, 0x10);
    return codec(0x00, 0x00) && ok;
}

bool hw_h_codec_gain(uint8_t left, uint8_t right)
{
    if (left > 95) left = 95;
    if (right > 95) right = 95;
    return codec(0x00, 0x01) && codec(0x3B, left) && codec(0x3C, right) && codec(0x00, 0x00);
}

static int band = SI5351H_NO_BAND;

void hw_h_si5351_forget(void) { band = SI5351H_NO_BAND; }

bool hw_h_si5351_init(void)
{
    struct si5351h_write w[12];
    int n = si5351h_init_plan(w, 12);
    band = SI5351H_NO_BAND;
    return n > 0 && si_apply(w, n);
}

int hw_h_si5351_set(uint32_t f, uint32_t offset, uint8_t drive, bool *band_changed)
{
    struct si5351h_write w[24];
    int extra = 0, was = band;
    int n = si5351h_plan(f, offset, drive, &band, &extra, w, 24);
    *band_changed = band != was;
    if (n < 0) return -1;
    if (!si_apply(w, n)) {
        band = SI5351H_NO_BAND;  /* the next plan starts from scratch */
        return -1;
    }
    return extra;
}

void hw_h_init(void)
{
    /* I2C1 on PB8 (SCL) and PB9 (SDA), alternate function 1, open drain; its clock the internal
     * 8 MHz, which stays the same whatever the core runs at. */
    rcc_periph_clock_enable(RCC_I2C1);
    rcc_set_i2c_clock_hsi(I2C1);
    gpio_mode_setup(GPIOB, GPIO_MODE_AF, GPIO_PUPD_PULLUP, GPIO8 | GPIO9);
    gpio_set_output_options(GPIOB, GPIO_OTYPE_OD, GPIO_OSPEED_HIGH, GPIO8 | GPIO9);
    gpio_set_af(GPIOB, GPIO_AF1, GPIO8 | GPIO9);
    I2C_CR1(I2C1) = 0;
    I2C_TIMINGR(I2C1) = I2C_TIMING;
    I2C_CR1(I2C1) = I2C_CR1_PE;
}
