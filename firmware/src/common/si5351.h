/* The Si5351 below 135 MHz: CLK1 is the stimulus at f, CLK0 the LO at f + offset, from a
 * 24 MHz reference. Register values follow Silicon Labs' AN619. This module only works out
 * what to write; the board's I2C does the writing. */
#ifndef SI5351_H
#define SI5351_H

#include <stdint.h>

#define SI5351_XTAL_HZ 24000000u
#define SI5351_FIXED_PLL_HZ (32u * SI5351_XTAL_HZ)   /* 768 MHz */
/* Up to here both outputs divide the fixed PLL; above it each output gets its own PLL and an
 * integer divider, because a fractional divider must stay at 8 or more. */
#define SI5351_FIXED_PLL_MAX_HZ 95000000u
#define SI5351_MAX_HZ 135000000u

struct si5351_write {
    uint8_t reg;
    uint8_t len;
    uint8_t data[8];
};

/* The band an output plan belongs to, remembered between frequencies so the PLLs are only reset
 * when it changes. */
enum si5351_band { SI5351_BAND_NONE = 0, SI5351_BAND_FIXED_PLL = 1, SI5351_BAND_INTEGER = 2 };

/* The start-up writes: outputs off, 10 pF crystal load, both PLLs at 768 MHz and reset. Returns
 * how many writes were filled in (at most `max`). */
int si5351_init_plan(struct si5351_write *w, int max);

/* The writes that put the stimulus on f and the LO on f + offset. `band` is the band of the
 * previous plan and is updated. drive: 0 to 3 (2, 4, 6, 8 mA). Returns the number of writes,
 * or -1 for a frequency outside 10 kHz to 135 MHz. */
int si5351_plan(uint32_t f, uint32_t offset, uint8_t drive, enum si5351_band *band, struct si5351_write *w, int max);

/* The writes that switch every output off, and the band is forgotten. */
int si5351_off_plan(struct si5351_write *w, int max, enum si5351_band *band);

/* Parameters P1, P2, P3 of a ratio a + b/c (AN619 section 3.2 and 4.1). */
void si5351_params(uint32_t a, uint32_t b, uint32_t c, uint32_t *p1, uint32_t *p2, uint32_t *p3);

#endif
