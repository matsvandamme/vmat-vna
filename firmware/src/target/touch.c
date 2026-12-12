#include "touch.h"

#include <libopencm3/stm32/gpio.h>

#include "board.h"

#define CLK GPIO3
#define DIN GPIO4   /* the controller's data out, read here */
#define DOUT GPIO5  /* the controller's data in */
#define PEN GPIO6
#define CS GPIO6    /* on GPIOD */
#define SAMPLES 7

void touch_init(void)
{
    gpio_clear(GPIOB, CLK | DOUT);
    gpio_set_mode(GPIOB, GPIO_MODE_OUTPUT_10_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, CLK | DOUT);
    gpio_set_mode(GPIOB, GPIO_MODE_INPUT, GPIO_CNF_INPUT_FLOAT, DIN);
    /* The pen line: input with a pull-up; the controller pulls it low while touched. */
    gpio_set_mode(GPIOB, GPIO_MODE_INPUT, GPIO_CNF_INPUT_PULL_UPDOWN, PEN);
    gpio_set(GPIOB, PEN);
    gpio_set(GPIOD, CS);  /* board_init made it an output, high */
}

/* One conversion: the command's eight bits out, then sixteen in, the result in bits 14 to 3. */
static uint16_t convert(uint8_t command)
{
    for (int i = 7; i >= 0; i--) {
        if (command & (1u << i)) gpio_set(GPIOB, DOUT);
        else gpio_clear(GPIOB, DOUT);
        delay_us(1);
        gpio_set(GPIOB, CLK);
        delay_us(1);
        gpio_clear(GPIOB, CLK);
    }
    gpio_clear(GPIOB, DOUT);
    delay_us(2);  /* the conversion's busy clock */
    uint16_t v = 0;
    for (int i = 0; i < 16; i++) {
        gpio_set(GPIOB, CLK);
        delay_us(1);
        v = (uint16_t)((v << 1) | (gpio_get(GPIOB, DIN) ? 1 : 0));
        gpio_clear(GPIOB, CLK);
        delay_us(1);
    }
    return (uint16_t)((v >> 3) & 0xFFF);
}

static void sort(uint16_t *v, int n)
{
    for (int i = 1; i < n; i++)
        for (int j = i; j > 0 && v[j - 1] > v[j]; j--) {
            uint16_t t = v[j];
            v[j] = v[j - 1];
            v[j - 1] = t;
        }
}

bool touch_read(uint16_t *x, uint16_t *y)
{
    /* PB6 is only meaningful between conversions: the controller pulls it low during one. */
    if (gpio_get(GPIOB, PEN)) return false;
    uint16_t xs[SAMPLES], ys[SAMPLES];
    gpio_clear(GPIOD, CS);
    for (int i = 0; i < SAMPLES; i++) {
        xs[i] = convert(0xD0);
        ys[i] = convert(0x90);
    }
    gpio_set(GPIOD, CS);
    delay_us(10);
    if (gpio_get(GPIOB, PEN)) return false;  /* let go while reading */
    sort(xs, SAMPLES);
    sort(ys, SAMPLES);
    /* The middle three of each; a reading that wanders, or sits at the ends, isn't a touch. */
    if (xs[SAMPLES / 2 + 1] - xs[SAMPLES / 2 - 1] > 40 || ys[SAMPLES / 2 + 1] - ys[SAMPLES / 2 - 1] > 40) return false;
    uint16_t mx = (uint16_t)((xs[SAMPLES / 2 - 1] + xs[SAMPLES / 2] + xs[SAMPLES / 2 + 1]) / 3);
    uint16_t my = (uint16_t)((ys[SAMPLES / 2 - 1] + ys[SAMPLES / 2] + ys[SAMPLES / 2 + 1]) / 3);
    if (mx < 30 || mx > 4065 || my < 30 || my > 4065) return false;
    *x = mx;
    *y = my;
    return true;
}
