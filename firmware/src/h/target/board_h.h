/* The NanoVNA-H's board: clocks, time, the jog switch, the LED, and the ways back to ST's DFU
 * loader (docs/h-firmware.md, sections 1 and 2). */
#ifndef BOARD_H_H
#define BOARD_H_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Clocks (48 MHz from the internal 8 MHz oscillator, USB from the internal 48 MHz one trimmed by
 * the host's frames), the 1 ms tick, the LED and the jog switch's pins, interrupts on. */
void board_init(void);

uint32_t millis(void);
void delay_ms(uint32_t ms);
/* Busy wait of at least `us` microseconds at 48 MHz. */
void delay_us(uint32_t us);

/* The jog switch: bit 0 down (PA1), bit 1 push (PA2), bit 2 up (PA3), set while held, read by the
 * 1 ms tick. */
#define JOG_DOWN 1
#define JOG_PUSH 2
#define JOG_UP 4
uint8_t board_jog(void);  /* steady for 20 ms */
/* The presses since the last call (and in *released the releases), taken. */
uint8_t board_jog_take(uint8_t *released);
/* How long the push has been held, in ms (0: it isn't). */
uint32_t board_push_held_ms(void);

void board_led(bool on);

/* The watchdog, kept by the 1 ms tick (a hardware one would run on into the DFU loader, which
 * never feeds it). Armed, it restarts the analyser when nothing has fed it for 8 s; a fault
 * restarts it too. Either way the next start says how the run ended. */
void watchdog_arm(void);
void watchdog_feed(void);
/* What the main loop is doing, four characters: STAGE("SHEL"). */
#define STAGE(s) ((uint32_t)(s)[0] << 24 | (uint32_t)(s)[1] << 16 | (uint32_t)(s)[2] << 8 | (uint32_t)(s)[3])
void watchdog_stage(uint32_t four);

/* Called from the main loop: after 10 s of running, this start counts as a good one. */
void board_run_ok(void);

/* Why the analyser last started ("power-on", "software", ...), and what ended the run before:
 * 0 characters when nothing is known. */
const char *board_reset_cause(void);
size_t board_last_end(char *out, size_t n);

/* A restart, as asked for (`reset`), and one into ST's DFU loader (`reset dfu`): the loader
 * stays until the analyser is switched off and on. */
void board_restart(void) __attribute__((noreturn));
void board_restart_dfu(void) __attribute__((noreturn));

/* For testing the above on the bench: a deliberate fault, or a stall the watchdog ends. */
void board_diag_fault(void);
void board_diag_stall(void);

void board_uid(char out[25]);
uint32_t board_idcode(void);
uint32_t board_flash_kb(void);

/* The most of the stack's room ever used since the start (painted at the start), and the room. */
void board_stack_used(uint32_t *used, uint32_t *room);

#endif
