/* The board: clocks, time, pins shared by every image (docs/firmware-hardware.md, sections 0 and 8). */
#ifndef BOARD_H
#define BOARD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Takes over from the bootloader: vector table, peripherals back to reset, 72 MHz from the
 * 12 MHz crystal, a 1 kHz tick, the heartbeat on PA8, interrupts on. */
void board_init(void);
/* False when the crystal didn't start: the board then runs from the internal 8 MHz clock and
 * USB can't work. */
bool board_has_crystal(void);

/* The three buttons, PC7, PC8 (the middle one) and PC9: bits 0 to 2, set while pressed. */
#define BUTTON_MIDDLE 2
/* The side buttons: PC9 is the left one, PC7 the right (found on the bench, 2026-12-12). */
#define BUTTON_LEFT 4
#define BUTTON_RIGHT 1
uint8_t board_buttons(void);

uint32_t millis(void);
/* Microseconds since start (wraps after 71 minutes). */
uint32_t micros(void);
void delay_ms(uint32_t ms);
/* A wait of `us` microseconds, timed by the SysTick counter. */
void delay_exact_us(uint32_t us);
/* Busy wait of about `us` microseconds at 72 MHz (at least that long; a counted loop). */
void delay_us(uint32_t us);

/* The watchdog, kept by the 1 ms tick (no hardware watchdog: once started, that one would run on
 * into the bootloader after a restart). Armed, it restarts the analyser when nothing has fed it
 * for 8 s, and a fault restarts it too; either way it notes what ended the run (board.c). */
void watchdog_start_of_run(void);  /* first thing in main: reads what ended the last run */
void watchdog_arm(void);
void watchdog_feed(void);
/* What the main loop is doing, four characters (a breadcrumb for a stall): STAGE("SHEL"). */
#define STAGE(s) ((uint32_t)(s)[0] << 24 | (uint32_t)(s)[1] << 16 | (uint32_t)(s)[2] << 8 | (uint32_t)(s)[3])
void watchdog_stage(uint32_t four);
/* A restart asked for (`restart`): the next start reports it as such. */
void watchdog_clean_end(void);
/* Why the analyser last started: "power-on", "software", "reset pin", ... ("unknown" if the
 * bootloader cleared the flags). */
const char *board_reset_cause(void);
/* What ended the last run, as text; 0 characters when nothing is known (after a power-on). */
size_t board_last_end(char *out, size_t n);
/* For testing the above on the bench: a deliberate fault, or a stall the watchdog ends. */
void board_diag_fault(void);
void board_diag_stall(void);

#endif
