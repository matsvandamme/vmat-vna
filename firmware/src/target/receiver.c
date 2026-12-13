#include "receiver.h"

#include <libopencm3/cm3/nvic.h>
#include <libopencm3/stm32/adc.h>
#include <libopencm3/stm32/dma.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>
#include <libopencm3/stm32/timer.h>
#include <math.h>

#include "../common/adf4350.h"
#include "../common/detector.h"
#include "../common/engine.h"
#include "../common/si5351.h"
#include "board.h"

#define IF_HZ 12000u
#define SI5351_TOP_HZ 135000000u     /* the Si5351 below, the ADF4350s from here up */
#define GAIN_TOP_HZ 2500000000u
#define SKIP_BLOCKS 4                /* settling: 0.33 ms */
#define SUM_BLOCKS 14                /* 1.17 ms */
/* A finished port-2 state weaker than this (in this detector's units: 16 x the stock firmware's
 * 1.3e8) asks for more gain. */
#define WEAK_PORT2 (1.3e8 * 16)

/* ---- the detector, fed by TIM6 at 12 kHz ---- */

static uint16_t ring[DET_RING];
static volatile int8_t skip;
static volatile uint8_t remaining;
static volatile int64_t acc_re, acc_im;
static volatile bool clipped;

void tim6_isr(void)
{
    TIM_SR(TIM6) = ~TIM_SR_UIF;
    if (!remaining) return;
    int pos = DET_RING - (int)DMA_CNDTR(DMA1, DMA_CHANNEL1);
    int end = detector_aligned_end(pos % DET_RING);
    if (skip > 0) {
        skip--;
        return;
    }
    int64_t re, im;
    detector_block(ring, end, &re, &im);
    acc_re += re;
    acc_im += im;
    for (int n = 0, k = end - DET_BLOCK < 0 ? end - DET_BLOCK + DET_RING : end - DET_BLOCK; n < DET_BLOCK; n++) {
        if (ring[k] >= 4095 || ring[k] < 101) clipped = true;
        if (++k == DET_RING) k = 0;
    }
    remaining--;
}

/* ---- pins ---- */

/* Receiver states: PC3, PC4, PB0, PA5 (section 1). */
static void state_pins(int state)
{
    static const uint8_t pattern[5][4] = {
        {0, 0, 0, 0},
        {0, 0, 0, 1},  /* 1: port 1 reflection */
        {0, 1, 0, 1},  /* 2: reference */
        {1, 0, 0, 1},  /* 3: the port-1 state subtracted from 1 */
        {0, 0, 1, 0},  /* 4: port 2 */
    };
    const uint8_t *p = pattern[state];
    p[0] ? gpio_set(GPIOC, GPIO3) : gpio_clear(GPIOC, GPIO3);
    p[1] ? gpio_set(GPIOC, GPIO4) : gpio_clear(GPIOC, GPIO4);
    p[2] ? gpio_set(GPIOB, GPIO0) : gpio_clear(GPIOB, GPIO0);
    p[3] ? gpio_set(GPIOA, GPIO5) : gpio_clear(GPIOA, GPIO5);
}

/* Gain select PC1, PC2: index 0 = 00, 1 = 01, 2 = 10, 3 = 11 (PC1 the high bit). */
static void gain_pins(uint8_t g)
{
    g & 2 ? gpio_set(GPIOC, GPIO1) : gpio_clear(GPIOC, GPIO1);
    g & 1 ? gpio_set(GPIOC, GPIO2) : gpio_clear(GPIOC, GPIO2);
}

/* ---- Si5351 on bit-banged I2C: PB8 clock, PB9 data, open drain ---- */

#define SCL GPIO8
#define SDA GPIO9

static void i2c_wait(void) { delay_us(2); }  /* about 200 kHz: inside the chip's 400 kHz (400 kHz gained nothing measurable) */

static void i2c_start(void)
{
    gpio_set(GPIOB, SDA | SCL);
    i2c_wait();
    gpio_clear(GPIOB, SDA);
    i2c_wait();
    gpio_clear(GPIOB, SCL);
    i2c_wait();
}

static void i2c_stop(void)
{
    gpio_clear(GPIOB, SDA);
    i2c_wait();
    gpio_set(GPIOB, SCL);
    i2c_wait();
    gpio_set(GPIOB, SDA);
    i2c_wait();
}

/* Sends a byte; true when the chip acknowledged. */
static bool i2c_byte(uint8_t b)
{
    for (int i = 7; i >= 0; i--) {
        (b >> i) & 1 ? gpio_set(GPIOB, SDA) : gpio_clear(GPIOB, SDA);
        i2c_wait();
        gpio_set(GPIOB, SCL);
        i2c_wait();
        gpio_clear(GPIOB, SCL);
    }
    gpio_set(GPIOB, SDA);  /* released for the acknowledge */
    i2c_wait();
    gpio_set(GPIOB, SCL);
    i2c_wait();
    bool ack = !gpio_get(GPIOB, SDA);
    gpio_clear(GPIOB, SCL);
    i2c_wait();
    return ack;
}

static bool si5351_ok;

static bool si5351_send(const struct si5351_write *w, int n)
{
    bool ok = true;
    for (int i = 0; i < n; i++) {
        i2c_start();
        bool good = i2c_byte(0xC0) && i2c_byte(w[i].reg);
        for (int k = 0; good && k < w[i].len; k++) good = i2c_byte(w[i].data[k]);
        i2c_stop();
        ok &= good;
    }
    return ok;
}

/* ---- ADF4350s: data PE3 (shared); no. 1 clock PE4, latch PE2; no. 2 clock PE5, latch PE6 ---- */

static void adf_write(int chip, uint32_t word)
{
    uint16_t clk = chip ? GPIO5 : GPIO4, le = chip ? GPIO6 : GPIO2;
    for (int i = 31; i >= 0; i--) {
        (word >> i) & 1 ? gpio_set(GPIOE, GPIO3) : gpio_clear(GPIOE, GPIO3);
        delay_us(1);
        gpio_set(GPIOE, clk);
        delay_us(1);
        gpio_clear(GPIOE, clk);
    }
    delay_us(1);
    gpio_set(GPIOE, le);
    delay_us(1);
    gpio_clear(GPIOE, le);
}

/* ---- frequency ---- */

enum source { SOURCE_NONE, SOURCE_SI5351, SOURCE_ADF4350 };
static enum source source = SOURCE_NONE;
static enum si5351_band si_band = SI5351_BAND_NONE;
static uint32_t adf_khz = 0;
/* The settling waits after a change of frequency and before port 2, in microseconds (`settle`). */
static uint32_t settle_us = 500;  /* measured on the analyser: 250 to 1000 read the same (bench 2026-12-12) */
static uint32_t adf_r4[2];  /* each chip's R4 as last written: rewritten only when it changes */
static uint32_t last_freq;

static void set_frequency(uint32_t f)
{
    /* Already there and settled (a point measured again for averaging): nothing to do. */
    if (f == last_freq && source != SOURCE_NONE) return;
    struct si5351_write w[12];
    if (f < SI5351_TOP_HZ) {
        if (source != SOURCE_SI5351) {
            for (int chip = 0; chip < 2; chip++) {
                adf_write(chip, ADF4350_OFF_R4);
                adf_write(chip, ADF4350_OFF_R0);
                adf_r4[chip] = ADF4350_OFF_R4;
            }
            adf_khz = 0;
            gpio_set(GPIOA, GPIO7);   /* PA7 = 1, PB1 = 0: the Si5351's path */
            gpio_clear(GPIOB, GPIO1);
            source = SOURCE_SI5351;
        }
        int n = si5351_plan(f, IF_HZ, 0, &si_band, w, 12);
        if (n > 0) si5351_ok = si5351_send(w, n);
    } else {
        if (source != SOURCE_ADF4350) {
            int n = si5351_off_plan(w, 12, &si_band);
            si5351_send(w, n);
            gpio_clear(GPIOA, GPIO7);
            gpio_set(GPIOB, GPIO1);
            source = SOURCE_ADF4350;
            adf_khz = 0;
        }
        uint32_t khz = f / 1000;
        if (khz != adf_khz) {
            struct adf4350_setting s;
            for (int chip = 0; chip < 2; chip++) {
                if (adf4350_setting(khz + (chip ? IF_HZ / 1000 : 0), &s) != 0) continue;
                if (s.r4 != adf_r4[chip]) {
                    adf_write(chip, s.r4);
                    adf_r4[chip] = s.r4;
                }
                adf_write(chip, s.r0);
            }
            adf_khz = khz;
        }
    }
    last_freq = f;
    delay_exact_us(settle_us);  /* settling (the stock firmware waits one tick: 0 to 1 ms) */
}

/* ---- one receiver state ---- */

static struct cplx measure_state(int state, uint8_t gain, bool *clip)
{
    state_pins(state);
    gain_pins(gain);
    nvic_disable_irq(NVIC_TIM6_IRQ);
    acc_re = acc_im = 0;
    clipped = false;
    skip = SKIP_BLOCKS;
    remaining = SUM_BLOCKS;
    nvic_enable_irq(NVIC_TIM6_IRQ);
    uint32_t start = millis();
    while (remaining && millis() - start < 20) {
    }
    struct cplx v = {(double)acc_re, (double)acc_im};
    if (clip) *clip = clipped;
    return v;
}

static uint8_t band_gain(uint32_t f) { return f < SI5351_TOP_HZ ? 0 : f <= GAIN_TOP_HZ ? 1 : 2; }

uint32_t engine_settle_us(uint32_t set)
{
    if (set) settle_us = set;
    return settle_us;
}

int engine_measure(uint32_t freq, bool with_s21, struct reading *r)
{
    if (freq < ENGINE_MIN_HZ || freq > ENGINE_MAX_HZ) return -1;
    watchdog_feed();  /* a scan or a calibration step: a point at a time, however long it runs */
    gpio_set(GPIOA, GPIO8);
    set_frequency(freq);
    uint8_t g = band_gain(freq);
    r->gain_band = r->gain_used = g;
    r->clipped = false;
    r->a3 = measure_state(3, g, 0);
    r->a2 = measure_state(2, g, 0);
    r->a1 = measure_state(1, g, 0);
    r->a4.re = r->a4.im = 0;
    if (with_s21) {
        state_pins(4);
        delay_exact_us(settle_us);  /* the port-2 switch settling */
        for (int attempt = 0; attempt < 4; attempt++) {
            bool clip;
            r->a4 = measure_state(4, g, &clip);
            double mag = hypot(r->a4.re, r->a4.im);
            if (clip && g > 0) {
                g--;
            } else if (!clip && mag < WEAK_PORT2 && g < 3) {
                g++;
            } else {
                r->clipped = clip;
                break;
            }
        }
        r->gain_used = g;
    }
    state_pins(0);
    return 0;
}

/* ---- the gain steps, measured on the reference state at 2.6 GHz ---- */

static double gains[4];
static bool gains_known;

int engine_gains(double gain[4], bool measure_again)
{
    if (measure_again || !gains_known) {
        set_frequency(2600000000u);
        for (uint8_t g = 0; g < 4; g++) {
            struct cplx v = measure_state(2, g, 0);
            gains[g] = hypot(v.re, v.im);
        }
        state_pins(0);
        gains_known = gains[0] > 0 && gains[1] > 0 && gains[2] > 0 && gains[3] > 0;
    }
    for (int i = 0; i < 4; i++) gain[i] = gains[i];
    return gains_known ? 0 : -1;
}

/* ---- battery on PC0, ADC2 channel 10 ---- */

uint32_t engine_battery_mv(void)
{
    uint32_t sum = 0;
    for (int i = 0; i < 100; i++) {
        ADC_CR2(ADC2) |= ADC_CR2_ADON;  /* starts a conversion when already on */
        uint32_t start = millis();
        while (!(ADC_SR(ADC2) & ADC_SR_EOC) && millis() - start < 5) {
        }
        sum += ADC_DR(ADC2) & 0xFFF;
    }
    /* The stock scaling: sum of 100 readings x 2400 / 145000. */
    return (uint32_t)((uint64_t)sum * 2400 / 145000);
}

/* ---- set-up ---- */

uint32_t receiver_last_freq(void) { return last_freq; }
bool receiver_si5351_ok(void) { return si5351_ok; }

static void adc_setup(void)
{
    rcc_periph_clock_enable(RCC_ADC1);
    rcc_periph_clock_enable(RCC_ADC2);
    rcc_periph_clock_enable(RCC_DMA1);
    gpio_set_mode(GPIOA, GPIO_MODE_INPUT, GPIO_CNF_INPUT_ANALOG, GPIO6);
    gpio_set_mode(GPIOC, GPIO_MODE_INPUT, GPIO_CNF_INPUT_ANALOG, GPIO0);

    /* DMA1 channel 1: ADC1 into the 300-sample ring, round and round. */
    DMA_CPAR(DMA1, DMA_CHANNEL1) = (uint32_t)&ADC_DR(ADC1);
    DMA_CMAR(DMA1, DMA_CHANNEL1) = (uint32_t)ring;
    DMA_CNDTR(DMA1, DMA_CHANNEL1) = DET_RING;
    DMA_CCR(DMA1, DMA_CHANNEL1) = DMA_CCR_MINC | DMA_CCR_CIRC | DMA_CCR_PSIZE_16BIT | DMA_CCR_MSIZE_16BIT |
                                  DMA_CCR_PL_HIGH | DMA_CCR_EN;

    /* ADC1: channel 6 (PA6), continuous, 7.5-cycle sample time: 20 ADC clocks at 6 MHz = 300 kS/s. */
    ADC_CR1(ADC1) = 0;
    ADC_SMPR2(ADC1) = ADC_SMPR_SMP_7DOT5CYC << (3 * 6);
    ADC_SQR1(ADC1) = 0;  /* one conversion */
    ADC_SQR3(ADC1) = 6;
    ADC_CR2(ADC1) = ADC_CR2_ADON;
    delay_ms(1);
    ADC_CR2(ADC1) |= ADC_CR2_RSTCAL;
    while (ADC_CR2(ADC1) & ADC_CR2_RSTCAL) {
    }
    ADC_CR2(ADC1) |= ADC_CR2_CAL;
    while (ADC_CR2(ADC1) & ADC_CR2_CAL) {
    }
    ADC_CR2(ADC1) = ADC_CR2_ADON | ADC_CR2_CONT | ADC_CR2_DMA | ADC_CR2_EXTTRIG | ADC_CR2_EXTSEL_SWSTART;
    ADC_CR2(ADC1) |= ADC_CR2_SWSTART;

    /* ADC2: single conversions of channel 10 (PC0), long sample time. */
    ADC_CR1(ADC2) = 0;
    ADC_SMPR1(ADC2) = ADC_SMPR_SMP_239DOT5CYC << 0;  /* channel 10 */
    ADC_SQR1(ADC2) = 0;
    ADC_SQR3(ADC2) = 10;
    ADC_CR2(ADC2) = ADC_CR2_ADON;
    delay_ms(1);
    ADC_CR2(ADC2) |= ADC_CR2_RSTCAL;
    while (ADC_CR2(ADC2) & ADC_CR2_RSTCAL) {
    }
    ADC_CR2(ADC2) |= ADC_CR2_CAL;
    while (ADC_CR2(ADC2) & ADC_CR2_CAL) {
    }

    /* TIM6: 72 MHz / 2 / 3000 = 12 kHz, one interrupt per IF cycle. */
    rcc_periph_clock_enable(RCC_TIM6);
    TIM_PSC(TIM6) = 1;
    TIM_ARR(TIM6) = 2999;
    TIM_DIER(TIM6) = TIM_DIER_UIE;
    TIM_EGR(TIM6) = TIM_EGR_UG;
    TIM_SR(TIM6) = 0;
    TIM_CR1(TIM6) = TIM_CR1_CEN;
    nvic_set_priority(NVIC_TIM6_IRQ, 0x00);  /* above USB */
    nvic_enable_irq(NVIC_TIM6_IRQ);
}

bool receiver_init(void)
{
    /* Receiver switches, gain, source select: outputs, all low but the switches parked. */
    gpio_set_mode(GPIOC, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO1 | GPIO2 | GPIO3 | GPIO4);
    gpio_set_mode(GPIOB, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO0 | GPIO1);
    gpio_set_mode(GPIOA, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO5 | GPIO7);
    state_pins(0);
    gain_pins(0);

    /* I2C lines: open drain, released high. */
    gpio_set(GPIOB, SCL | SDA);
    gpio_set_mode(GPIOB, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_OPENDRAIN, SCL | SDA);

    /* ADF4350 bus: data, two clocks, two latches; idle low. */
    gpio_clear(GPIOE, GPIO2 | GPIO3 | GPIO4 | GPIO5 | GPIO6);
    gpio_set_mode(GPIOE, GPIO_MODE_OUTPUT_10_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO2 | GPIO3 | GPIO4 | GPIO5 | GPIO6);
    for (int pass = 0; pass < 2; pass++) {  /* the whole list twice, as the stock firmware */
        for (int chip = 0; chip < 2; chip++) {
            for (int i = 0; i < 6; i++) adf_write(chip, adf4350_init[chip][i]);
        }
    }

    struct si5351_write w[8];
    int n = si5351_init_plan(w, 8);
    si5351_ok = si5351_send(w, n);

    detector_init(1);
    adc_setup();
    return si5351_ok;
}
