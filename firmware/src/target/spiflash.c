#include "spiflash.h"

#include <libopencm3/stm32/gpio.h>

#define CLK GPIO3   /* PB3 */
#define MISO GPIO4  /* PB4: the flash's data out */
#define MOSI GPIO5  /* PB5 */
#define CS GPIO1    /* PE1 */

static uint16_t id;

/* One byte each way, most significant bit first, clock idle low (mode 0), as fast as the pins go:
 * the chip takes far faster than these few MHz. */
static uint8_t xfer(uint8_t out)
{
    uint8_t in = 0;
    for (int i = 7; i >= 0; i--) {
        if (out & (1u << i)) GPIO_BSRR(GPIOB) = MOSI;
        else GPIO_BRR(GPIOB) = MOSI;
        GPIO_BSRR(GPIOB) = CLK;
        in = (uint8_t)((in << 1) | ((GPIO_IDR(GPIOB) & MISO) ? 1 : 0));
        GPIO_BRR(GPIOB) = CLK;
    }
    return in;
}

static void select(void)
{
    /* The pins as the touch driver leaves them: clock and data out push-pull, data in floating. */
    gpio_set_mode(GPIOB, GPIO_MODE_OUTPUT_10_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, CLK | MOSI);
    gpio_set_mode(GPIOB, GPIO_MODE_INPUT, GPIO_CNF_INPUT_FLOAT, MISO);
    gpio_clear(GPIOB, CLK);
    gpio_set(GPIOD, GPIO6);   /* the touch controller deselected */
    gpio_clear(GPIOE, CS);
}

static void deselect(void) { gpio_set(GPIOE, CS); }

uint16_t spiflash_id(void)
{
    select();
    xfer(0x90);
    xfer(0);
    xfer(0);
    xfer(0);
    uint16_t v = (uint16_t)(xfer(0) << 8);
    v |= xfer(0);
    deselect();
    id = v;
    return v;
}

void spiflash_read(uint32_t addr, uint8_t *buf, uint32_t n)
{
    if (!id) spiflash_id();
    select();
    xfer(0x03);
    if (id == 0xEF18) xfer((uint8_t)(addr >> 24));
    xfer((uint8_t)(addr >> 16));
    xfer((uint8_t)(addr >> 8));
    xfer((uint8_t)addr);
    while (n--) *buf++ = xfer(0);
    deselect();
}
