#include "board.h"

#include <libopencm3/cm3/cortex.h>
#include <libopencm3/cm3/nvic.h>
#include <libopencm3/cm3/scb.h>
#include <libopencm3/cm3/systick.h>
#include <libopencm3/cm3/vector.h>
#include <libopencm3/stm32/dma.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>

/* The flash access control register's address only: setting the wait states is the one thing
 * this firmware does with the flash interface. It never unlocks or programs it. */
#define FLASH_ACR_REG (*(volatile uint32_t *)0x40022000u)
#define FLASH_ACR_PRFTBE (1u << 4)
#define FLASH_ACR_LATENCY_2WS 2u

static volatile uint32_t ticks;
static bool crystal = true;

bool board_has_crystal(void) { return crystal; }

uint8_t board_buttons(void)
{
    uint16_t in = gpio_port_read(GPIOC);
    return (uint8_t)(((in >> 7) & 1) | (((in >> 8) & 1) << 1) | (((in >> 9) & 1) << 2));
}

uint32_t millis(void) { return ticks; }

uint32_t micros(void)
{
    /* The tick count and the count-down within it, read again if a tick came in between. */
    uint32_t t, v;
    do {
        t = ticks;
        v = STK_CVR;
    } while (t != ticks);
    uint32_t reload = STK_RVR + 1;
    return t * 1000u + (reload - 1 - v) / (reload / 1000u);
}

void delay_ms(uint32_t ms)
{
    uint32_t start = ticks;
    while (ticks - start < ms) {
    }
}

void delay_exact_us(uint32_t us)
{
    /* Timed by the 1 ms tick's count-down (SysTick, one count a CPU cycle), not by a counted loop
     * whose speed depends on the flash's wait states. */
    uint32_t reload = STK_RVR + 1, needed = us * (reload / 1000);
    uint32_t t0 = ticks, v0 = STK_CVR;
    for (;;) {
        uint32_t t = ticks, v = STK_CVR;
        if (t != ticks) continue;  /* a tick in between: read both again */
        if ((t - t0) * reload + v0 - v >= needed) return;
    }
}

void delay_us(uint32_t us)
{
    /* About 6 cycles a turn at 72 MHz; generous rather than short. */
    for (volatile uint32_t i = 0; i < us * 12; i++) {
    }
}

void sys_tick_handler(void)
{
    ticks++;
    if (ticks % 500 == 0) gpio_toggle(GPIOA, GPIO8);  /* heartbeat */
}

/* Waits for a condition, giving up after about `loops` turns. */
static bool wait_for(volatile uint32_t *reg, uint32_t mask, uint32_t want, uint32_t loops)
{
    while (loops--) {
        if ((*reg & mask) == want) return true;
    }
    return false;
}

static void clocks(void)
{
    /* Run from the internal clock while the PLL is rebuilt: the bootloader left it running. */
    RCC_CR |= RCC_CR_HSION;
    wait_for(&RCC_CR, RCC_CR_HSIRDY, RCC_CR_HSIRDY, 1000000);
    RCC_CFGR &= ~RCC_CFGR_SW;  /* SW = HSI */
    wait_for(&RCC_CFGR, RCC_CFGR_SWS, 0, 1000000);
    RCC_CR &= ~RCC_CR_PLLON;
    wait_for(&RCC_CR, RCC_CR_PLLRDY, 0, 1000000);
    /* Prescalers for 72 MHz before going there: AHB /1, APB1 /2, APB2 /2, ADC /6 (6 MHz), USB
     * PLL /1.5 (48 MHz). Flash: two wait states and the prefetch buffer. */
    FLASH_ACR_REG = FLASH_ACR_PRFTBE | FLASH_ACR_LATENCY_2WS;
    RCC_CFGR = (RCC_CFGR_HPRE_NODIV << RCC_CFGR_HPRE_SHIFT) | (RCC_CFGR_PPRE_DIV2 << RCC_CFGR_PPRE1_SHIFT) |
               (RCC_CFGR_PPRE_DIV2 << RCC_CFGR_PPRE2_SHIFT) | (RCC_CFGR_ADCPRE_DIV6 << RCC_CFGR_ADCPRE_SHIFT);
    RCC_CR |= RCC_CR_HSEON;
    if (!wait_for(&RCC_CR, RCC_CR_HSERDY, RCC_CR_HSERDY, 3000000)) {
        crystal = false;  /* stay on 8 MHz HSI; the display says so */
        RCC_CR &= ~RCC_CR_HSEON;
        return;
    }
    /* PLL = 12 MHz HSE x 6 = 72 MHz. */
    RCC_CFGR |= (RCC_CFGR_PLLSRC_HSE_CLK << 16) | (RCC_CFGR_PLLMUL_PLL_CLK_MUL6 << RCC_CFGR_PLLMUL_SHIFT);
    RCC_CR |= RCC_CR_PLLON;
    wait_for(&RCC_CR, RCC_CR_PLLRDY, RCC_CR_PLLRDY, 3000000);
    RCC_CFGR = (RCC_CFGR & ~RCC_CFGR_SW) | (RCC_CFGR_SW_SYSCLKSEL_PLLCLK << RCC_CFGR_SW_SHIFT);
    wait_for(&RCC_CFGR, RCC_CFGR_SWS, RCC_CFGR_SWS_SYSCLKSEL_PLLCLK << RCC_CFGR_SWS_SHIFT, 1000000);
    rcc_ahb_frequency = 72000000;
    rcc_apb1_frequency = 36000000;
    rcc_apb2_frequency = 36000000;
}

void board_init(void)
{
    /* Interrupts are masked on entry (the bootloader masks them before the jump). Point the
     * vector table at this image, and stop what the bootloader left running. */
    SCB_VTOR = (uint32_t)&vector_table;
    STK_CSR = 0;
    SCB_ICSR = SCB_ICSR_PENDSTCLR | SCB_ICSR_PENDSVCLR;
    for (int i = 0; i < 3; i++) {
        NVIC_ICER(i) = 0xFFFFFFFF;
        NVIC_ICPR(i) = 0xFFFFFFFF;
    }
    for (int ch = 1; ch <= 7; ch++) DMA_CCR(DMA1, ch) = 0;
    for (int ch = 1; ch <= 5; ch++) DMA_CCR(DMA2, ch) = 0;
    /* Every APB peripheral back to its reset state. */
    RCC_APB1RSTR = 0xFFFFFFFF;
    RCC_APB2RSTR = 0xFFFFFFFF;
    RCC_APB1RSTR = 0;
    RCC_APB2RSTR = 0;

    clocks();

    rcc_periph_clock_enable(RCC_GPIOA);
    rcc_periph_clock_enable(RCC_GPIOB);
    rcc_periph_clock_enable(RCC_GPIOC);
    rcc_periph_clock_enable(RCC_GPIOD);
    rcc_periph_clock_enable(RCC_GPIOE);
    rcc_periph_clock_enable(RCC_AFIO);
    delay_us(10);  /* some compatible parts need a moment after a clock is enabled */

    /* JTAG off, SWD kept, as the stock firmware does (frees PB3, PB4, PA15). */
    gpio_primary_remap(AFIO_MAPR_SWJ_CFG_JTAG_OFF_SW_ON, 0);

    /* PA8: heartbeat. */
    gpio_set_mode(GPIOA, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO8);

    /* SPI2's companion chip stays deselected (PB12 high); SPI flash (PE1) and touch (PD6) too. */
    gpio_set(GPIOB, GPIO12);
    gpio_set_mode(GPIOB, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO12);
    gpio_set(GPIOE, GPIO1);
    gpio_set_mode(GPIOE, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO1);
    gpio_set(GPIOD, GPIO6);
    gpio_set_mode(GPIOD, GPIO_MODE_OUTPUT_2_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO6);
    /* The buttons: inputs with pull-downs, high while pressed (docs/firmware-hardware.md, section 8). */
    gpio_set_mode(GPIOC, GPIO_MODE_INPUT, GPIO_CNF_INPUT_PULL_UPDOWN, GPIO7 | GPIO8 | GPIO9);
    gpio_clear(GPIOC, GPIO7 | GPIO8 | GPIO9);

    /* 1 kHz tick. */
    uint32_t hz = crystal ? 72000000 : 8000000;
    systick_set_clocksource(STK_CSR_CLKSOURCE_AHB);
    systick_set_reload(hz / 1000 - 1);
    systick_interrupt_enable();
    systick_counter_enable();

    cm_enable_interrupts();
}
