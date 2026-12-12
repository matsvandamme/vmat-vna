#include "spiflash.h"

#include <libopencm3/stm32/gpio.h>

#include "../common/drive_window.h"
#include "board.h"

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

static uint8_t status(void)
{
    select();
    xfer(0x05);
    uint8_t v = xfer(0);
    deselect();
    return v;
}

/* Waits for the chip to finish an erase or a program (status bit 0), up to ms. */
static bool wait_ready(uint32_t ms)
{
    uint32_t start = millis();
    while (status() & 1)
        if (millis() - start > ms) return false;
    return true;
}

static void write_enable(void)
{
    select();
    xfer(0x06);
    deselect();
}

const char *spiflash_write_block(uint32_t block, const uint8_t *data)
{
    /* Everything is checked before a write command goes out. */
    if (!drive_block_allowed(block)) return "refused: outside the drive's window";
    if (spiflash_id() != DRIVE_KNOWN_ID) return "refused: a flash chip this writer doesn't know";
    if (!wait_ready(10)) return "the flash stays busy";
    uint32_t addr = block * DRIVE_BLOCK;

    write_enable();
    if (!(status() & 2)) return "the flash didn't take write enable";
    select();
    xfer(0x20);  /* erase 4 KB */
    xfer((uint8_t)(addr >> 16));
    xfer((uint8_t)(addr >> 8));
    xfer((uint8_t)addr);
    deselect();
    if (!wait_ready(500)) return "the erase didn't finish";  /* 45 ms typical, 400 at most */

    for (uint32_t page = 0; page < DRIVE_BLOCK; page += 256) {
        write_enable();
        select();
        xfer(0x02);  /* program a 256-byte page */
        xfer((uint8_t)((addr + page) >> 16));
        xfer((uint8_t)((addr + page) >> 8));
        xfer((uint8_t)(addr + page));
        for (uint32_t i = 0; i < 256; i++) xfer(data[page + i]);
        deselect();
        if (!wait_ready(10)) return "a page didn't finish";  /* 0.7 ms typical, 3 at most */
    }

    /* Read back, a page at a time. */
    uint8_t back[256];
    for (uint32_t page = 0; page < DRIVE_BLOCK; page += 256) {
        spiflash_read(addr + page, back, sizeof back);
        for (uint32_t i = 0; i < 256; i++)
            if (back[i] != data[page + i]) return "the block didn't read back as written";
    }
    return 0;
}
