/* The NanoVNA-H's side of h_engine.h: the receiver (Si5351, codec, I2S into the detector), the
 * battery, the chip's identity, restarts (docs/h-firmware.md, section 3). */
#include "../h_engine.h"

#include <string.h>

#include <libopencm3/cm3/cortex.h>
#include <libopencm3/cm3/nvic.h>
#include <libopencm3/stm32/adc.h>
#include <libopencm3/stm32/dma.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>
#include <libopencm3/stm32/spi.h>

#include "../../common/out.h"
#include "../../target/usb_cdc.h"
#include "../dsp_h.h"
#include "../flash_window_h.h"
#include "board_h.h"
#include "engine_h.h"
#if IMAGE >= 4
#include "flash_h.h"
#endif
#include "hw_h.h"
#include "../si5351_h.h"
#include "lcd_h.h"

/* The LO this far above the stimulus: the 5 kHz the detector looks for. */
#define IF_OFFSET_HZ DSP_H_IF_HZ
/* The codec's gains change every 300 MHz, as in hugen79's firmware. */
#define GAIN_STRETCH_HZ 300000000u

static bool si_ok, codec_ok, i2s_ok;

#if IMAGE >= 2
/* Two halves of 48 stereo frames: the DMA fills one while the other is read. */
static int16_t rx[2 * 2 * DSP_H_SAMPLES];
static volatile int wait_blocks;
/* The blocks a reading takes in (`avg`): the last ones of its wait, summed. */
static volatile int avg_blocks = 1;
static struct dsp_h_acc acc;
static volatile uint32_t blocks_seen;
/* For `diag levels`: the I2S restarts, and the overruns and frame errors that asked for them. */
static uint32_t restarts, overruns, frame_errors;

void dma1_channel4_7_dma2_channel3_5_isr(void)
{
    uint32_t isr = DMA1_ISR;
    const int16_t *half = 0;
    if (isr & DMA_ISR_HTIF(DMA_CHANNEL4)) half = rx;
    if (isr & DMA_ISR_TCIF(DMA_CHANNEL4)) half = rx + 2 * DSP_H_SAMPLES;
    /* Only the flags seen: one that comes after the read stays for the next interrupt. Not the
     * global flag: on the F0 clearing it clears the others with it. */
    DMA1_IFCR = isr & (DMA_ISR_HTIF(DMA_CHANNEL4) | DMA_ISR_TCIF(DMA_CHANNEL4) | DMA_ISR_TEIF(DMA_CHANNEL4));
    if (!half) return;
    blocks_seen++;
    if (wait_blocks > 0) {
        if (wait_blocks <= avg_blocks) dsp_h_block(half, &acc);
        wait_blocks--;
    }
}

#define I2S_DR (*(volatile uint16_t *)&SPI_DR(SPI2))  /* read at the size of its words */
#define SR_FRE (1u << 8)                              /* an I2S frame error (slave) */

/* I2S2 as the codec's slave, receiving, 16 bits in Philips framing (the codec sends 32 bit clocks
 * a frame, 16 a channel); the DMA (channel 4) round and round the two halves. Started on a
 * right-channel word, so each frame is left then right. Run again whenever the codec's clock has
 * stopped (a change of band turns the Si5351's outputs off, the codec's master clock with them):
 * a word cut short then could leave the two channels swapped for good. */
static bool i2s_restart(void)
{
    restarts++;
    nvic_disable_irq(NVIC_DMA1_CHANNEL4_7_DMA2_CHANNEL3_5_IRQ);
    SPI_CR2(SPI2) &= ~SPI_CR2_RXDMAEN;
    SPI_I2SCFGR(SPI2) = 0;
    DMA_CCR(DMA1, DMA_CHANNEL4) = 0;
    (void)I2S_DR;
    (void)SPI_SR(SPI2);  /* DR then SR: an overrun cleared */

    SPI_I2SCFGR(SPI2) = SPI_I2SCFGR_I2SMOD | (SPI_I2SCFGR_I2SCFG_SLAVE_RECEIVE << SPI_I2SCFGR_I2SCFG_LSB);
    DMA_CPAR(DMA1, DMA_CHANNEL4) = (uint32_t)&SPI_DR(SPI2);
    DMA_CMAR(DMA1, DMA_CHANNEL4) = (uint32_t)rx;
    DMA_CNDTR(DMA1, DMA_CHANNEL4) = sizeof rx / sizeof rx[0];
    DMA_CCR(DMA1, DMA_CHANNEL4) = DMA_CCR_MINC | DMA_CCR_CIRC | DMA_CCR_MSIZE_16BIT | DMA_CCR_PSIZE_16BIT |
                                  DMA_CCR_HTIE | DMA_CCR_TCIE | DMA_CCR_PL_HIGH;
    DMA_CCR(DMA1, DMA_CHANNEL4) |= DMA_CCR_EN;

    /* A slave in Philips framing counts its bits from the first WS edge after it is enabled, and
     * must be enabled while WS is high (RM0091, I2S slave mode); enabled at any other moment it
     * can count from the middle of a word and stay out by those bits (the bench saw 8: each
     * word half one sample, half the other). So: WS low, then the enable just after it rises.
     * Up to 30 ms for the codec's PLL after its master clock returns. */
    uint32_t t0 = millis();
    while (GPIOB_IDR & GPIO12) {
        if (millis() - t0 > 30) return false;  /* no frame clock: the codec isn't running */
    }
    cm_disable_interrupts();
    for (uint32_t i = 0; !(GPIOB_IDR & GPIO12); i++) {
        if (i > 2000) {  /* a frame is 21 us; this is several */
            cm_enable_interrupts();
            return false;
        }
    }
    SPI_I2SCFGR(SPI2) |= SPI_I2SCFGR_I2SE;
    cm_enable_interrupts();
    while (!(SPI_SR(SPI2) & SPI_SR_RXNE)) {
        if (millis() - t0 > 30) return false;  /* no bit clock: the codec isn't running */
    }
    /* Word by word to a right one; from reading it to the DMA taking over, nothing may come in
     * between (a word lasts 10 us), so with interrupts off, one word at a time. */
    for (int words = 0; words < 64; words++) {
        cm_disable_interrupts();
        uint32_t i = 0;
        while (!(SPI_SR(SPI2) & SPI_SR_RXNE)) {
            if (++i > 2000) {
                cm_enable_interrupts();
                return false;  /* the clock stopped again */
            }
        }
        uint32_t sr = SPI_SR(SPI2);
        (void)I2S_DR;
        if (sr & SPI_SR_CHSIDE) {  /* a right word just came: the next is left */
            SPI_CR2(SPI2) |= SPI_CR2_RXDMAEN;
            cm_enable_interrupts();
            nvic_set_priority(NVIC_DMA1_CHANNEL4_7_DMA2_CHANNEL3_5_IRQ, 0x80);
            nvic_enable_irq(NVIC_DMA1_CHANNEL4_7_DMA2_CHANNEL3_5_IRQ);
            return true;
        }
        cm_enable_interrupts();
    }
    return false;
}

static void i2s_pins(void)
{
    rcc_periph_clock_enable(RCC_SPI2);
    rcc_periph_clock_enable(RCC_DMA1);
    gpio_mode_setup(GPIOB, GPIO_MODE_AF, GPIO_PUPD_NONE, GPIO12 | GPIO13 | GPIO15);
    gpio_set_af(GPIOB, GPIO_AF0, GPIO12 | GPIO13 | GPIO15);
}

/* One reading: `blocks` blocks of waiting, then the detector over `avg` blocks more, summed. */
static bool capture(uint32_t blocks, float out[2])
{
    blocks += (uint32_t)avg_blocks - 1;
    /* An overrun or a frame error since the last reading: the channels may have slipped. */
    uint32_t sr = SPI_SR(SPI2);
    if (sr & (SPI_SR_OVR | SR_FRE)) {
        if (sr & SPI_SR_OVR) overruns++;
        if (sr & SR_FRE) frame_errors++;
        if (!i2s_restart()) {
            i2s_ok = false;
            return false;
        }
    }
    nvic_disable_irq(NVIC_DMA1_CHANNEL4_7_DMA2_CHANNEL3_5_IRQ);
    acc = (struct dsp_h_acc){0, 0, 0, 0};
    wait_blocks = (int)blocks;
    nvic_enable_irq(NVIC_DMA1_CHANNEL4_7_DMA2_CHANNEL3_5_IRQ);
    uint32_t t0 = millis();
    while (wait_blocks > 0) {
        if (millis() - t0 > blocks + 20) {
            wait_blocks = 0;
            return false;
        }
    }
    dsp_h_ratio(&acc, out);
    return true;
}

/* The PGAs' gain by stretch of 300 MHz, left (reference) and right, from hugen79's firmware: the
 * harmonics are weaker the higher they go. */
static const uint8_t gains[6][2] = {{5, 5}, {42, 40}, {52, 50}, {80, 78}, {90, 88}, {95, 93}};
static int gain_stretch = -1;
/* 3: on the bench, 2 left the Si5351 short of settled (|S11| of a load spread 0.009 above
 * 825 MHz, 0.0016 below); 3 took it to 0.0003 and 0.00005, and more gained nothing. */
static uint32_t settle = 3;

uint32_t h_avg_blocks(uint32_t set)
{
    if (set >= 1 && set <= 16) avg_blocks = (int)set;
    return (uint32_t)avg_blocks;
}

uint32_t h_settle_blocks(uint32_t set)
{
    if (set) settle = set;
    return settle;
}

/* The Si5351, the codec and the I2S capture brought up, tried for about 100 ms: at the start, and
 * again from h_measure while one of them isn't up. A chip that doesn't take its writes is
 * reported as not answering; nothing here waits without a limit. */
static void bring_up(void)
{
    for (int tries = 0; tries < 4 && !(si_ok && codec_ok && i2s_ok); tries++) {
        if (!si_ok) {
            si_ok = hw_h_si5351_init();
            codec_ok = i2s_ok = false;
            delay_ms(10);  /* the codec's 8 MHz settles */
        }
        if (si_ok && !codec_ok) {
            codec_ok = hw_h_codec_init();
            i2s_ok = false;
            gain_stretch = -1;
        }
        if (codec_ok && !i2s_ok) i2s_ok = i2s_restart();
        if (!(si_ok && codec_ok && i2s_ok)) delay_ms(15);
    }
}

#endif

#if IMAGE < 2
uint32_t h_avg_blocks(uint32_t set)
{
    (void)set;
    return 1;
}
#endif

void h_measure_fresh(void)
{
#if IMAGE >= 2
    /* And one reading thrown away at 200 MHz (the stimulus at 2 mA, no harmonics): on the bench,
     * after a standard was swapped on port 1 the harmonic bands read a reflection 30 dB low
     * (a load 0.0004, not 0.018, at 868 MHz), a PLL reset or not, until one reading below
     * 275 MHz had been made. */
    float s11[2], s21[2];
    hw_h_si5351_forget();
    (void)h_measure(200000000u, s11, s21);
#endif
}

int h_measure(uint32_t freq, float s11[2], float s21[2])
{
#if IMAGE < 2
    (void)freq;
    (void)s11;
    (void)s21;
    return -1;
#else
    if (freq < H_MIN_HZ || freq > H_MAX_HZ) return -1;
    if (!(si_ok && codec_ok && i2s_ok)) bring_up();
    if (!(si_ok && codec_ok && i2s_ok)) return -1;
    uint32_t blocks = settle;
    int stretch = (int)(freq / GAIN_STRETCH_HZ);
    if (stretch > 5) stretch = 5;
    if (stretch != gain_stretch) {
        if (!hw_h_codec_gain(gains[stretch][0], gains[stretch][1])) {
            gain_stretch = -1;
            return -1;
        }
        gain_stretch = stretch;
        blocks += 10;
    }
    bool band_changed;
    int extra = hw_h_si5351_set(freq, IF_OFFSET_HZ, freq >= SI5351H_HARMONIC_HZ ? 3 : 0, &band_changed);
    if (extra < 0) {
        si_ok = false;  /* brought up again at the next reading */
        return -1;
    }
    blocks += (uint32_t)extra;
    /* The outputs were off for the change of band, the codec's clock with them. The capture
     * isn't started again for it, as hugen79's firmware doesn't: on the bench each restart was
     * a chance for the slave to lock half a word out. An overrun or a frame error still
     * restarts it (capture). */
    (void)band_changed;
    if (!hw_h_codec_select(HW_H_REFLECTION) || !capture(blocks, s11)) return -1;
    if (!hw_h_codec_select(HW_H_TRANSMISSION) || !capture(blocks + 1, s21)) return -1;
    watchdog_feed();
    return 0;
#endif
}

static size_t put(char *out, size_t at, size_t n, const char *s)
{
    while (*s && at + 1 < n) out[at++] = *s++;
    out[at] = 0;
    return at;
}

void h_hw_report(char *out, size_t n)
{
    size_t at = put(out, 0, n, "si5351 ");
    at = put(out, at, n, si_ok ? "ok" : "no answer");
    at = put(out, at, n, ", tlv320aic3204 ");
    at = put(out, at, n, codec_ok ? "ok" : "no answer");
    at = put(out, at, n, ", i2s ");
    put(out, at, n, i2s_ok ? "ok" : "no clock");
}

/* The battery through the ADC's VBAT input (half the voltage), scaled by the internal reference
 * and its factory value at 3.3 V. On the H the battery reaches VBAT through a diode (D2). */
#define VREFINT_CAL (*(volatile uint16_t *)0x1FFFF7BAu)

static bool adc_ready;

static void adc_start(void)
{
    rcc_osc_on(RCC_HSI14);
    rcc_wait_for_osc_ready(RCC_HSI14);
    rcc_periph_clock_enable(RCC_ADC);
    ADC_CFGR2(ADC1) = 0;  /* asynchronous clock: HSI14 */
    ADC_CR(ADC1) = ADC_CR_ADCAL;
    for (uint32_t i = 0; ADC_CR(ADC1) & ADC_CR_ADCAL; i++) {
        if (i > 100000) return;
    }
    ADC_CR(ADC1) = ADC_CR_ADEN;
    for (uint32_t i = 0; !(ADC_ISR(ADC1) & ADC_ISR_ADRDY); i++) {
        if (i > 100000) return;
    }
    ADC_SMPR1(ADC1) = 7;  /* 239.5 cycles: the internal channels want at least 4 us */
    ADC_CCR(ADC1) |= ADC_CCR_VBATEN | ADC_CCR_VREFEN;
    adc_ready = true;
}

static uint32_t adc_read(uint32_t channel)
{
    ADC_CHSELR(ADC1) = 1u << channel;
    ADC_CR(ADC1) |= ADC_CR_ADSTART;
    for (uint32_t i = 0; !(ADC_ISR(ADC1) & ADC_ISR_EOC); i++) {
        if (i > 100000) return 0;
    }
    return ADC_DR(ADC1);
}

uint32_t h_battery_mv(void)
{
    if (!adc_ready) return 0;
    uint32_t vref = adc_read(17), vbat = adc_read(18);
    if (!vref) return 0;
    /* VDDA = 3.3 V x VREFINT_CAL / vref; VBAT = 2 x VDDA x vbat / 4095. */
    return (uint32_t)((2ull * 3300u * VREFINT_CAL * vbat) / ((uint64_t)vref * 4095u));
}

#if IMAGE >= 5
/* The resistive touch panel, read as hugen79's firmware reads it: X+ PA6 (ADC 6), Y+ PA7 (ADC 7),
 * X- PB0, Y- PB1. Pressed when Y+ (pulled down) reads above 2000 with the X plate driven high;
 * then each plate driven in turn and read through the other, 2 ms to settle. */
#define TOUCH_THRESHOLD 2000

static void touch_sense(void)
{
    gpio_mode_setup(GPIOB, GPIO_MODE_INPUT, GPIO_PUPD_PULLDOWN, GPIO1);
    gpio_mode_setup(GPIOA, GPIO_MODE_INPUT, GPIO_PUPD_PULLDOWN, GPIO7);
    gpio_set(GPIOB, GPIO0);
    gpio_mode_setup(GPIOB, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO0);
    gpio_set(GPIOA, GPIO6);
    gpio_mode_setup(GPIOA, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO6);
}

bool h_touch_raw(uint16_t *raw_x, uint16_t *raw_y)
{
    if (!adc_ready) return false;
    touch_sense();
    delay_us(100);
    if (adc_read(7) <= TOUCH_THRESHOLD) return false;
    /* Across: the Y plate driven, read on X+. */
    gpio_mode_setup(GPIOB, GPIO_MODE_INPUT, GPIO_PUPD_PULLDOWN, GPIO0);
    gpio_mode_setup(GPIOA, GPIO_MODE_INPUT, GPIO_PUPD_PULLDOWN, GPIO6);
    gpio_set(GPIOB, GPIO1);
    gpio_mode_setup(GPIOB, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO1);
    gpio_clear(GPIOA, GPIO7);
    gpio_mode_setup(GPIOA, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO7);
    delay_ms(2);
    *raw_x = (uint16_t)adc_read(6);
    /* Down: the X plate driven, read on Y+. */
    gpio_mode_setup(GPIOB, GPIO_MODE_INPUT, GPIO_PUPD_PULLDOWN, GPIO1);
    gpio_mode_setup(GPIOA, GPIO_MODE_INPUT, GPIO_PUPD_PULLDOWN, GPIO7);
    gpio_clear(GPIOB, GPIO0);
    gpio_mode_setup(GPIOB, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO0);
    gpio_set(GPIOA, GPIO6);
    gpio_mode_setup(GPIOA, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO6);
    delay_ms(2);
    *raw_y = (uint16_t)adc_read(7);
    /* Still pressed after both: a reading taken as it lifted is dropped. */
    touch_sense();
    delay_us(100);
    return adc_read(7) > TOUCH_THRESHOLD;
}
#endif

uint32_t h_millis(void) { return millis(); }
void h_stack_used(uint32_t *used, uint32_t *room) { board_stack_used(used, room); }

bool h_jog_push_taken(void)
{
    uint8_t released;
    return (board_jog_take(&released) & JOG_PUSH) != 0;
}
void h_uid(char out[25]) { board_uid(out); }
uint32_t h_idcode(void) { return board_idcode(); }
uint32_t h_flash_kb(void) { return board_flash_kb(); }
bool h_stop_requested(void) { return usb_cdc_take(3); }
void h_led(bool on) { board_led(on); }
const char *h_reset_cause(void) { return board_reset_cause(); }
size_t h_last_end(char *out, size_t n) { return board_last_end(out, n); }

void h_restart(bool dfu)
{
    delay_ms(20);  /* the reply on its way to the host first */
    if (dfu) board_restart_dfu();
    board_restart();
}

void h_screen_fill(uint16_t x, uint16_t y, uint16_t w, uint16_t h, uint16_t color) { lcd_h_fill(x, y, w, h, color); }
void h_screen_blit(uint16_t x, uint16_t y, uint16_t w, uint16_t h, const uint16_t *px) { lcd_h_blit(x, y, w, h, px); }
bool h_host_connected(void) { return usb_cdc_configured(); }
void h_feed(void) { watchdog_feed(); }

void h_screen_capture(void)
{
    uint16_t row[H_LCD_W];  /* one row at a time: the stack has little to spare */
    for (uint16_t y = 0; y < H_LCD_H; y++) {
        if (!lcd_h_read_row(y, row)) memset(row, 0, sizeof row);  /* a display not there: black */
        /* High byte first, in place. */
        for (uint16_t x = 0; x < H_LCD_W; x++) row[x] = (uint16_t)((row[x] >> 8) | (row[x] << 8));
        usb_cdc_write((const char *)row, sizeof row);
    }
}

const uint8_t *h_flash_map(uint32_t addr)
{
    return addr >= H_FLASH_WINDOW_START && addr < H_FLASH_WINDOW_END ? (const uint8_t *)addr : 0;
}

#if IMAGE >= 4
const char *h_flash_write_page(uint32_t addr, const uint8_t *data) { return flash_write_page(addr, data); }
#else
const char *h_flash_write_page(uint32_t addr, const uint8_t *data)
{
    (void)addr;
    (void)data;
    return "this image doesn't write flash";
}
#endif

void h_diag(int what)
{
    delay_ms(20);
    if (what == 0) board_diag_fault();
    else board_diag_stall();
}

#if IMAGE >= 2
static size_t put_num(char *b, size_t at, double v)
{
    b[at++] = ' ';
    return at + fmt_fixed(b + at, v, 0);
}

void h_diag_levels(uint32_t freq)
{
    float s11[2], s21[2];
    if (h_measure(freq, s11, s21) < 0) {
        out_line("levels: no reading (a chip didn't answer)");
        return;
    }
    char b[160];
    size_t k;
    for (int ch = 0; ch < 2; ch++) {
        float r[2];
        if (!hw_h_codec_select(ch) || !capture(settle, r)) {
            out_line("levels: the capture stopped");
            return;
        }
        k = 0;
        k = put(b, k, sizeof b, ch ? "S21 ref s c, rx s c:" : "S11 ref s c, rx s c:");
        k = put_num(b, k, (double)acc.ref_s);
        k = put_num(b, k, (double)acc.ref_c);
        k = put_num(b, k, (double)acc.samp_s);
        k = put_num(b, k, (double)acc.samp_c);
        b[k] = 0;
        out_line(b);
    }
    uint32_t sr = SPI_SR(SPI2), seen = blocks_seen, t0 = millis();
    while (millis() - t0 < 100) {
    }
    seen = blocks_seen - seen;
    int16_t words[16];
    memcpy(words, rx, sizeof words);  /* while the DMA writes: a glimpse, not a block */
    k = put(b, 0, sizeof b, "SPI2 SR 0x");
    k += fmt_hex(b + k, sr, 4);
    k = put(b, k, sizeof b, ", blocks in 100 ms:");
    k = put_num(b, k, seen);
    k = put(b, k, sizeof b, ", restarts");
    k = put_num(b, k, restarts);
    k = put(b, k, sizeof b, ", overruns");
    k = put_num(b, k, overruns);
    k = put(b, k, sizeof b, ", frame errors");
    k = put_num(b, k, frame_errors);
    k = put(b, k, sizeof b, "; I2C failures: Si5351");
    k = put_num(b, k, hw_h_i2c_failures[0]);
    k = put(b, k, sizeof b, ", codec");
    k = put_num(b, k, hw_h_i2c_failures[1]);
    b[k] = 0;
    out_line(b);
    k = put(b, 0, sizeof b, "words:");
    for (int i = 0; i < 16; i++) k = put_num(b, k, words[i]);
    b[k] = 0;
    out_line(b);
}

/* The codec's registers that set the receiver, read back: page.register=value. */
void h_diag_codec(void)
{
    static const uint8_t regs[][2] = {{0, 0x04}, {0, 0x05}, {0, 0x1B}, {0, 0x1E}, {0, 0x24}, {0, 0x2A}, {0, 0x2C},
                                      {0, 0x3D}, {0, 0x51}, {0, 0x52}, {0, 0x53}, {0, 0x54}, {1, 0x01}, {1, 0x02},
                                      {1, 0x0A}, {1, 0x34}, {1, 0x36}, {1, 0x37}, {1, 0x39}, {1, 0x3B}, {1, 0x3C},
                                      {1, 0x3D}, {1, 0x3E}, {1, 0x47}, {1, 0x7B}};
    char b[160];
    size_t k = put(b, 0, sizeof b, "codec:");
    for (unsigned i = 0; i < sizeof regs / sizeof regs[0]; i++) {
        int v = hw_h_codec_read(regs[i][0], regs[i][1]);
        b[k++] = ' ';
        b[k++] = (char)('0' + regs[i][0]);
        b[k++] = '.';
        k += fmt_hex(b + k, regs[i][1], 2);
        b[k++] = '=';
        if (v < 0) k = put(b, k, sizeof b, "??");
        else k += fmt_hex(b + k, (uint32_t)v, 2);
        if (k > sizeof b - 12) {
            b[k] = 0;
            out_line(b);
            k = put(b, 0, sizeof b, "codec:");
        }
    }
    b[k] = 0;
    out_line(b);
}

uint32_t h_seventh(bool set, uint32_t hz)
{
    /* The next plan takes it: the harmonic is part of what a change of band resets for. */
    if (set) si5351h_set_seventh(hz);
    return si5351h_seventh();
}
#else
void h_diag_levels(uint32_t freq)
{
    (void)freq;
    out_line("levels: image 2 on");
}
void h_diag_codec(void) { out_line("codec: image 2 on"); }
uint32_t h_seventh(bool set, uint32_t hz)
{
    (void)set;
    (void)hz;
    return 0;
}
#endif

void engine_h_init(void)
{
    lcd_h_init();
    adc_start();
#if IMAGE >= 2
    hw_h_init();
    i2s_pins();
    bring_up();
#endif
}
