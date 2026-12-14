#include "board_h.h"

#include <libopencm3/cm3/cortex.h>
#include <libopencm3/cm3/nvic.h>
#include <libopencm3/cm3/scb.h>
#include <libopencm3/cm3/systick.h>
#include <libopencm3/cm3/vector.h>
#include <libopencm3/stm32/crs.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>

#include "../../common/out.h"

/* ST's DFU loader in ROM, and how hugen79's and DiSlord's firmwares reach it (their board.c and
 * ui.c): a word in RAM that survives the restart, checked before anything else runs, then the
 * loader's stack and its reset vector. Only the clocks after a reset are what it expects, so the
 * jump is always taken from a fresh start. */
#define DFU_ROM 0x1FFFC800u
#define DFU_STACK 0x20002250u
#define DFU_WORD (*(volatile uint32_t *)0x20003FF0u)
#define DFU_MAGIC 0xDEADBEEFu

/* How many starts in a row ended within 10 s, by a fault, the watchdog or a restart. The fourth
 * goes to the DFU loader instead, so a firmware that can't run still lets a new one in. */
#define FAILED_STARTS_TO_DFU 3
#define RUN_OK_MS 10000u

struct h_noinit {
    uint32_t starts_magic, starts, starts_check;
    /* How the last run ended. */
    uint32_t end_magic, why, stage, pc, lr, uptime_ms, sum;
};
#define STARTS_MAGIC 0x53545254u  /* "STRT" */
#define END_MAGIC 0x564D4154u     /* "VMAT" */
enum { END_NONE, END_CLEAN, END_FAULT, END_STALL };
#define STALL_MS 8000u

static struct h_noinit kept __attribute__((section(".h_noinit")));
static struct h_noinit last;  /* the previous run's ending, read at the start of this one */
static uint32_t reset_flags;
static volatile uint32_t ticks, fed, stage;
static volatile bool armed, run_ok;

/* The DFU loader, from a fresh start (interrupts on, as the loader wants them). */
static void __attribute__((noreturn, naked, noinline, used)) jump_to_dfu(void)
{
    __asm volatile(
        "cpsie i\n"
        "ldr r0, =0x20002250\n"
        "msr msp, r0\n"
        "ldr r0, =0x1FFFC804\n"
        "ldr r0, [r0]\n"
        "bx r0\n");
}

/* At reset, before RAM is set up: nothing here may use a variable. True when the jog switch is
 * held (any of its three ways) and stays held for about 30 ms. */
static bool __attribute__((noinline, used)) jog_held_at_start(void)
{
    RCC_AHBENR |= RCC_AHBENR_GPIOAEN;
    /* PA1 to PA3: inputs (their reset state) with pull-downs; the switch pulls them high. */
    GPIOA_PUPDR = (GPIOA_PUPDR & ~(0x3Fu << 2)) | (0x2Au << 2);
    for (volatile uint32_t i = 0; i < 4000; i++) {
    }
    for (int n = 0; n < 30; n++) {
        if (!(GPIOA_IDR & (7u << 1))) {
            GPIOA_PUPDR &= ~(0x3Fu << 2);
            return false;
        }
        for (volatile uint32_t i = 0; i < 2000; i++) {  /* about 1 ms at 8 MHz */
        }
    }
    return true;
}

static uint32_t starts_check(uint32_t starts) { return ~STARTS_MAGIC ^ (starts * 0x9E3779B9u); }

extern unsigned _data_loadaddr, _data, _edata, _ebss, _stack;
#define STACK_PAINT 0x5AA5C33Cu

void board_stack_used(uint32_t *used, uint32_t *room)
{
    const volatile unsigned *p = &_ebss;
    while (p < &_stack && *p == STACK_PAINT) p++;
    *room = (uint32_t)((const char *)&_stack - (const char *)&_ebss);
    *used = (uint32_t)((const char *)&_stack - (const char *)p);
}
int main(void);

/* The start: the ways to the DFU loader first, then RAM, then main. */
void reset_handler(void)
{
    if (DFU_WORD == DFU_MAGIC) {
        DFU_WORD = 0;
        jump_to_dfu();
    }
    uint32_t starts = 1;
    if (kept.starts_magic == STARTS_MAGIC && kept.starts_check == starts_check(kept.starts)) starts = kept.starts + 1;
    bool jog = jog_held_at_start();
    if (jog || starts > FAILED_STARTS_TO_DFU) {
        kept.starts_magic = 0;
        DFU_WORD = DFU_MAGIC;
        scb_reset_system();  /* and the check above takes the jump, from a fresh start */
    }
    kept.starts_magic = STARTS_MAGIC;
    kept.starts = starts;
    kept.starts_check = starts_check(starts);

    volatile unsigned *src, *dest;
    for (src = &_data_loadaddr, dest = &_data; dest < &_edata; src++, dest++) *dest = *src;
    while (dest < &_ebss) *dest++ = 0;
    /* The stack's room painted, up to 64 bytes short of where it is now, so `info` can say how deep
     * it has gone (board_stack_used). */
    uint32_t sp;
    __asm volatile("mov %0, sp" : "=r"(sp));
    while ((uint32_t)dest < sp - 64) *dest++ = STACK_PAINT;
    (void)main();
    for (;;) {
    }
}

static uint32_t end_sum(const struct h_noinit *e)
{
    const uint32_t *w = &e->end_magic;
    uint32_t s = 0x2545F491u;
    for (const uint32_t *p = w; p < &e->sum; p++) s = ((s << 5) | (s >> 27)) ^ *p;
    return s;
}

/* Notes how the run ends. `frame`: the registers stacked when the fault or the tick came, or
 * NULL; one that doesn't point into RAM isn't read. */
static void end_run(uint32_t why, const uint32_t *frame)
{
    uint32_t at = (uint32_t)frame;
    if (at < 0x20000000u || at > 0x20003EE0u) frame = 0;
    kept.end_magic = END_MAGIC;
    kept.why = why;
    kept.stage = stage;
    kept.pc = frame ? frame[6] : 0;
    kept.lr = frame ? frame[5] : 0;
    kept.uptime_ms = ticks;
    kept.sum = end_sum(&kept);
}

/* The jog switch, read every tick and taken as changed once steady for 20 ms: the presses and
 * releases are kept until the main loop takes them, so none is lost while it is busy (a long
 * drawing). */
static volatile uint8_t jog_state, jog_pressed, jog_released;
static volatile uint32_t push_down_at;
static uint8_t jog_raw, jog_steady;

__attribute__((used)) void h_tick(const uint32_t *frame)
{
    ticks++;
    if (armed && ticks - fed > STALL_MS) {
        end_run(END_STALL, frame);
        scb_reset_system();
    }
    uint8_t raw = (uint8_t)((GPIOA_IDR >> 1) & 7);
    if (raw != jog_raw) {
        jog_raw = raw;
        jog_steady = 0;
    } else if (jog_steady < 20 && ++jog_steady == 20 && raw != jog_state) {
        jog_pressed |= (uint8_t)(raw & ~jog_state);
        jog_released |= (uint8_t)(jog_state & ~raw);
        if (raw & ~jog_state & JOG_PUSH) push_down_at = ticks;
        jog_state = raw;
    }
}

/* Cortex-M0: no IT blocks; the frame is on the main stack (this firmware has no other). */
__attribute__((naked)) void sys_tick_handler(void)
{
    __asm volatile("mrs r0, msp\n\tldr r1, =h_tick\n\tbx r1\n");
}

__attribute__((used)) void h_fault(const uint32_t *frame)
{
    end_run(END_FAULT, frame);
    scb_reset_system();
}

__attribute__((naked)) void hard_fault_handler(void)
{
    __asm volatile("mrs r0, msp\n\tldr r1, =h_fault\n\tbx r1\n");
}

void watchdog_arm(void)
{
    fed = ticks;
    armed = true;
}

void watchdog_feed(void) { fed = ticks; }

void watchdog_stage(uint32_t four) { stage = four; }

void board_run_ok(void)
{
    if (run_ok || ticks < RUN_OK_MS) return;
    run_ok = true;
    kept.starts_magic = 0;  /* this start went well: the count begins again */
}

const char *board_reset_cause(void)
{
    if (reset_flags & RCC_CSR_PORRSTF) return "power-on";
    if (reset_flags & RCC_CSR_IWDGRSTF) return "independent watchdog";
    if (reset_flags & RCC_CSR_WWDGRSTF) return "window watchdog";
    if (reset_flags & RCC_CSR_SFTRSTF) return "software";
    if (reset_flags & RCC_CSR_LPWRRSTF) return "low power";
    if (reset_flags & RCC_CSR_OBLRSTF) return "option bytes";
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
    return put(out, at, n, " s");
}

void board_restart(void)
{
    end_run(END_CLEAN, 0);
    kept.starts_magic = 0;
    scb_reset_system();
}

void board_restart_dfu(void)
{
    end_run(END_CLEAN, 0);
    kept.starts_magic = 0;
    DFU_WORD = DFU_MAGIC;
    scb_reset_system();
}

void board_diag_fault(void)
{
    /* The permanently undefined instruction: a hard fault on any Cortex-M. */
    __asm volatile("udf #0");
}

void board_diag_stall(void)
{
    for (;;) {
    }
}

uint32_t millis(void) { return ticks; }

void delay_ms(uint32_t ms)
{
    uint32_t start = ticks;
    while (ticks - start < ms) {
    }
}

void delay_us(uint32_t us)
{
    /* About 4 cycles a turn at 48 MHz; generous rather than short. */
    for (volatile uint32_t i = 0; i < us * 12; i++) {
    }
}

uint8_t board_jog(void) { return jog_state; }

uint8_t board_jog_take(uint8_t *released)
{
    cm_disable_interrupts();
    uint8_t p = jog_pressed;
    *released = jog_released;
    jog_pressed = jog_released = 0;
    cm_enable_interrupts();
    return p;
}

uint32_t board_push_held_ms(void) { return (jog_state & JOG_PUSH) ? ticks - push_down_at : 0; }

void board_led(bool on)
{
    if (on) gpio_set(GPIOC, GPIO13);
    else gpio_clear(GPIOC, GPIO13);
}

void board_uid(char out[25])
{
    const uint32_t *uid = (const uint32_t *)0x1FFFF7ACu;
    for (int i = 0; i < 3; i++) fmt_hex(out + 8 * i, uid[i], 8);
    out[24] = 0;
}

uint32_t board_idcode(void) { return *(volatile uint32_t *)0x40015800u; }

uint32_t board_flash_kb(void) { return *(volatile uint16_t *)0x1FFFF7CCu; }

/* The flash access control register's address only: one wait state is the one thing this
 * firmware does with the flash interface. It never unlocks or programs it. */
#define FLASH_ACR_REG (*(volatile uint32_t *)0x40022000u)
#define FLASH_ACR_PRFTBE (1u << 4)
#define FLASH_ACR_LATENCY_1WS 1u

/* 48 MHz from the internal 8 MHz oscillator through the PLL (8 / 2 x 12), as hugen79's firmware
 * runs: the board's 8 MHz from the Si5351 changes with the bands, so the core can't use it. All
 * internal oscillators: their waits can't fail. */
static void clocks(void)
{
    rcc_osc_on(RCC_HSI);
    rcc_wait_for_osc_ready(RCC_HSI);
    rcc_set_sysclk_source(RCC_HSI);
    rcc_set_hpre(RCC_CFGR_HPRE_NODIV);
    rcc_set_ppre(RCC_CFGR_PPRE_NODIV);
    FLASH_ACR_REG = FLASH_ACR_PRFTBE | FLASH_ACR_LATENCY_1WS;
    rcc_set_pll_multiplication_factor(RCC_CFGR_PLLMUL_MUL12);
    rcc_set_pll_source(RCC_CFGR_PLLSRC_HSI_CLK_DIV2);
    rcc_osc_on(RCC_PLL);
    rcc_wait_for_osc_ready(RCC_PLL);
    rcc_set_sysclk_source(RCC_PLL);
    rcc_apb1_frequency = 48000000;
    rcc_ahb_frequency = 48000000;
}

void board_init(void)
{
    reset_flags = RCC_CSR;
    RCC_CSR |= RCC_CSR_RMVF;
    if (kept.end_magic == END_MAGIC && kept.sum == end_sum(&kept)) last = kept;
    kept.end_magic = 0;  /* this run hasn't ended */

    clocks();
    /* USB from the internal 48 MHz oscillator, trimmed by the host's start-of-frame packets. */
    rcc_osc_on(RCC_HSI48);
    rcc_wait_for_osc_ready(RCC_HSI48);
    rcc_set_usbclk_source(RCC_HSI48);
    crs_autotrim_usb_enable();

    rcc_periph_clock_enable(RCC_GPIOA);
    rcc_periph_clock_enable(RCC_GPIOB);
    rcc_periph_clock_enable(RCC_GPIOC);
    /* The debug unit's clock, so its ID register (info's MCU line, and the flash writer's check of
     * the chip) reads whether or not a debugger is attached. */
    rcc_periph_clock_enable(RCC_DBGMCU);

    /* The jog switch: inputs with pull-downs, high while held. */
    gpio_mode_setup(GPIOA, GPIO_MODE_INPUT, GPIO_PUPD_PULLDOWN, GPIO1 | GPIO2 | GPIO3);
    /* The LED. */
    gpio_mode_setup(GPIOC, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO13);
    gpio_clear(GPIOC, GPIO13);
    /* The display stays in reset (PA15 low) and deselected (PB6 high) until it is driven. */
    gpio_clear(GPIOA, GPIO15);
    gpio_mode_setup(GPIOA, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO15);
    gpio_set(GPIOB, GPIO6);
    gpio_mode_setup(GPIOB, GPIO_MODE_OUTPUT, GPIO_PUPD_NONE, GPIO6);

    /* 1 kHz tick. */
    systick_set_clocksource(STK_CSR_CLKSOURCE_AHB);
    systick_set_reload(48000000 / 1000 - 1);
    systick_interrupt_enable();
    systick_counter_enable();

    cm_enable_interrupts();
}
