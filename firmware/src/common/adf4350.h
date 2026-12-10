/* The two ADF4350 synthesizers, as the board drives them (docs/firmware-hardware.md, section 2):
 * 24 MHz phase-detector frequency, MOD 2000, fundamental output, frequency set in whole kHz. */
#ifndef ADF4350_H
#define ADF4350_H

#include <stdint.h>

#define ADF4350_MIN_KHZ 135000u   /* the board uses them from 135 MHz up */
#define ADF4350_MAX_KHZ 4400000u

/* Initialisation, R5 first and R0 last, for the stimulus (index 0) and the LO (index 1). */
extern const uint32_t adf4350_init[2][6];

struct adf4350_setting {
    uint32_t r4;        /* output divider and power */
    uint32_t r0;        /* INT and FRAC */
    uint8_t divider;    /* 1, 2, 4 ... 64 */
    uint8_t div_code;   /* 0 to 6 */
    uint16_t frac;
    uint16_t integer;
};

/* The two words that set a frequency, given in whole kHz. Returns 0, or -1 outside the range. */
int adf4350_setting(uint32_t khz, struct adf4350_setting *s);

/* R4 and R0 that switch a chip's output off, for the frequencies the Si5351 covers. */
#define ADF4350_OFF_R4 0x00000004u
#define ADF4350_OFF_R0 0x00000000u

#endif
