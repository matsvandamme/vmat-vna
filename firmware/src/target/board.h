/* The board: clocks, time, pins shared by every image (docs/firmware-hardware.md, sections 0 and 8). */
#ifndef BOARD_H
#define BOARD_H

#include <stdbool.h>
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

#endif
