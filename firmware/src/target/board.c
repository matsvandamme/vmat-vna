#include "board.h"

#include <libopencm3/cm3/cortex.h>
#include <libopencm3/cm3/nvic.h>
#include <libopencm3/cm3/scb.h>
#include <libopencm3/cm3/systick.h>
#include <libopencm3/cm3/vector.h>
#include <libopencm3/stm32/dma.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>

#include "../common/out.h"
#include "usb_cdc.h"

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

/* What ended the last run, in RAM the start-up code doesn't clear (.runend, a region of its own
 * after .bss), checked by a magic word and a checksum: a restart keeps it, a power-off loses it,
 * and anything the bootloader might leave there reads as nothing. */
struct run_end {
    uint32_t magic;
    uint32_t why;    /* END_CLEAN, END_FAULT or END_STALL */
    uint32_t stage;  /* four characters: what the main loop was doing */
    uint32_t pc, lr, cfsr, hfsr, mmfar, bfar, uptime_ms;
    uint32_t xpsr;     /* its exception number: non-zero when it was in an interrupt */
    uint32_t usb[5];   /* ISTR, EP0R to EP2R, CNTR: what a USB interrupt was doing (0.5.11) */
    uint32_t sum;
};
#define END_MAGIC 0x564D4154u  /* "VMAT" */
enum { END_NONE, END_CLEAN, END_FAULT, END_STALL };
#define STALL_MS 8000u

static struct run_end ended __attribute__((section(".runend")));
static struct run_end last;  /* the previous run's, read at the start of this one */
static uint32_t reset_flags;
static volatile uint32_t fed, stage;
static volatile bool armed;

static uint32_t end_sum(const struct run_end *e)
{
    const uint32_t *w = (const uint32_t *)e;
    uint32_t s = 0x2545F491u;
    for (size_t i = 0; i < sizeof *e / 4 - 1; i++) s = ((s << 5) | (s >> 27)) ^ w[i];
    return s;
}

/* Notes how the run ends. `frame`: the registers the processor stacked when the fault or the
 * tick came, or NULL; one that doesn't point into RAM isn't read (a fault from a broken stack). */
static void end_run(uint32_t why, const uint32_t *frame)
{
    uint32_t at = (uint32_t)frame;
    if (at < 0x20000000u || at > 0x2000FFE0u) frame = 0;  /* RAM, less the eight stacked words */
    ended.magic = END_MAGIC;
    ended.why = why;
    ended.stage = stage;
    ended.pc = frame ? frame[6] : 0;
    ended.lr = frame ? frame[5] : 0;
    ended.cfsr = SCB_CFSR;
    ended.hfsr = SCB_HFSR;
    ended.mmfar = SCB_MMFAR;
    ended.bfar = SCB_BFAR;
    ended.uptime_ms = ticks;
    ended.xpsr = frame ? frame[7] : 0;
    usb_cdc_registers(ended.usb);
    ended.sum = end_sum(&ended);
}

/* The 1 ms tick, above USB: it counts on while a USB interrupt keeps firing or the main loop is
 * stuck, and ends the run when nothing has fed the watchdog for STALL_MS. The handler only hands
 * on the stacked registers, so a stall can say where the processor was. */
__attribute__((used)) void tick(const uint32_t *frame)
{
    ticks++;
    if (ticks % 500 == 0) gpio_toggle(GPIOA, GPIO8);  /* heartbeat */
    if (armed && ticks - fed > STALL_MS) {
        end_run(END_STALL, frame);
        scb_reset_system();
    }
}

__attribute__((naked)) void sys_tick_handler(void)
{
    __asm volatile("tst lr, #4\n\tite eq\n\tmrseq r0, msp\n\tmrsne r0, psp\n\tb tick\n");
}

/* A fault: noted, then a restart, instead of libopencm3's endless loop. */
__attribute__((used)) void fault(const uint32_t *frame)
{
    end_run(END_FAULT, frame);
    scb_reset_system();
}

#define TO_FAULT __asm volatile("tst lr, #4\n\tite eq\n\tmrseq r0, msp\n\tmrsne r0, psp\n\tb fault\n")
__attribute__((naked)) void hard_fault_handler(void) { TO_FAULT; }
__attribute__((naked)) void mem_manage_handler(void) { TO_FAULT; }
__attribute__((naked)) void bus_fault_handler(void) { TO_FAULT; }
__attribute__((naked)) void usage_fault_handler(void) { TO_FAULT; }

void watchdog_start_of_run(void)
{
    reset_flags = RCC_CSR;
    RCC_CSR |= RCC_CSR_RMVF;
    if (ended.magic == END_MAGIC && ended.sum == end_sum(&ended)) last = ended;
    ended.magic = 0;  /* this run hasn't ended */
}

void watchdog_arm(void)
{
    fed = ticks;
    armed = true;
}

void watchdog_feed(void) { fed = ticks; }

void watchdog_stage(uint32_t four) { stage = four; }

void watchdog_clean_end(void) { end_run(END_CLEAN, 0); }

const char *board_reset_cause(void)
{
    if (reset_flags & RCC_CSR_PORRSTF) return "power-on";
    if (reset_flags & RCC_CSR_IWDGRSTF) return "independent watchdog";
    if (reset_flags & RCC_CSR_WWDGRSTF) return "window watchdog";
    if (reset_flags & RCC_CSR_SFTRSTF) return "software";
    if (reset_flags & RCC_CSR_LPWRRSTF) return "low power";
    if (reset_flags & RCC_CSR_PINRSTF) return "reset pin";
    return "unknown";
}

static size_t put(char *out, size_t at, size_t n, const char *s)
{
    while (*s && at + 1 < n) out[at++] = *s++;
    out[at] = 0;
    return at;
}

static size_t put_hex(char *out, size_t at, size_t n, uint32_t v)
{
    char b[12] = "0x";
    b[2 + fmt_hex(b + 2, v, 8)] = 0;
    return put(out, at, n, b);
}

size_t board_last_end(char *out, size_t n)
{
    size_t at = put(out, 0, n, "");
    if (last.why == END_CLEAN) return put(out, at, n, "restart asked for");
    if (last.why != END_FAULT && last.why != END_STALL) return at;
    at = put(out, at, n, last.why == END_FAULT ? "fault at pc " : "watchdog: stalled at pc ");
    at = put_hex(out, at, n, last.pc);
    at = put(out, at, n, ", lr ");
    at = put_hex(out, at, n, last.lr);
    char where[5] = {(char)(last.stage >> 24), (char)(last.stage >> 16), (char)(last.stage >> 8), (char)last.stage, 0};
    for (int i = 0; i < 4; i++) if (where[i] < ' ' || where[i] > '~') where[i] = '?';
    at = put(out, at, n, ", in ");
    at = put(out, at, n, where);
    at = put(out, at, n, ", after ");
    char b[12];
    b[fmt_u32(b, last.uptime_ms / 1000)] = 0;
    at = put(out, at, n, b);
    at = put(out, at, n, " s");
    if (last.xpsr & 0x1FF) {
        /* In an interrupt (16 and on: an IRQ; 36 the USB one): the USB block's state. */
        at = put(out, at, n, "; in exception ");
        b[fmt_u32(b, last.xpsr & 0x1FF)] = 0;
        at = put(out, at, n, b);
        static const char *const names[5] = {", istr ", " ep0 ", " ep1 ", " ep2 ", " cntr "};
        for (int i = 0; i < 5; i++) {
            at = put(out, at, n, names[i]);
            at = put_hex(out, at, n, last.usb[i]);
        }
    }
    if (last.why == END_FAULT) {
        at = put(out, at, n, "; cfsr ");
        at = put_hex(out, at, n, last.cfsr);
        at = put(out, at, n, " hfsr ");
        at = put_hex(out, at, n, last.hfsr);
        at = put(out, at, n, " bfar ");
        at = put_hex(out, at, n, last.bfar);
        at = put(out, at, n, " mmfar ");
        at = put_hex(out, at, n, last.mmfar);
    }
    return at;
}

void board_diag_fault(void) { __asm volatile("udf #0"); }

void board_diag_stall(void)
{
    for (;;) {
    }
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
