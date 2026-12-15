/* The NanoVNA-H's Si5351 (docs/h-firmware.md, section 3): a 26 MHz crystal; CLK0 the LO at f +
 * offset, CLK1 the stimulus at f, CLK2 the codec's 8 MHz master clock. From 275 MHz the mixers
 * use harmonics: the stimulus's 3rd against the LO's 5th, from 825 MHz the 5th against the 7th,
 * and from 1.375 GHz the 7th against the 9th, so the outputs run at f / 3 and (f + offset) / 5,
 * f / 5 and (f + offset) / 7, or f / 7 and (f + offset) / 9. This module only works out what to
 * write (as AN619 has it); the board's I2C writes it.
 *
 * Not 300 MHz, hugen79's default: an output above 150 MHz runs its PLL at 4 times its frequency,
 * and the bench H's Si5351 lost its output above a PLL of about 1.13 GHz (a fundamental of
 * 284 MHz). At 275 MHz the PLL stays at 1.1 GHz or below up to 1.375 GHz; above that the 5th
 * harmonic would need more (0.1.0's readings got weak there), so the 7th takes over, its PLL at
 * 786 to 857 MHz up to 1.5 GHz. `diag seventh` moves that start, 0 for 0.1.0's plan. */
#ifndef SI5351_H_H
#define SI5351_H_H

#include <stdint.h>

#define SI5351H_XTAL_HZ 26000000u
#define SI5351H_PLL_HZ (32u * SI5351H_XTAL_HZ)  /* 832 MHz, band 0 */
#define SI5351H_MCLK_HZ 8000000u
#define SI5351H_HARMONIC_HZ 275000000u
#define SI5351H_SEVENTH_HZ 1375000000u

/* Where the 7th harmonic takes over from the 5th (SI5351H_SEVENTH_HZ at the start); 0: never,
 * the 5th up to the top, as 0.1.0 had it. For the bench, to compare the two on one H. */
void si5351h_set_seventh(uint32_t hz);
uint32_t si5351h_seventh(void);

struct si5351h_write {
    uint8_t reg;
    uint8_t len;
    uint8_t data[8];
};

/* The output band: 0 with both outputs from one PLL at 832 MHz (fundamental to 100 MHz), 1 and 2
 * with a PLL each and a divider of 6 or 4. -1 before the first plan. */
#define SI5351H_NO_BAND (-1)

/* The start-up writes: outputs off, crystal load, PLL A at 832 MHz and reset, CLK2 at 8 MHz on.
 * Returns how many (at most max). */
int si5351h_init_plan(struct si5351h_write *w, int max);

/* The writes for a measurement at f with the LO `offset` above it. `band` is the band of the plan
 * before and is updated. drive: 0 to 3 (2 to 8 mA). Returns the number of writes, or -1 for a
 * frequency the plan can't make. *extra_blocks: how many 1 ms blocks more to wait (a change of
 * band, the lowest band). */
int si5351h_plan(uint32_t f, uint32_t offset, uint8_t drive, int *band, int *extra_blocks, struct si5351h_write *w, int max);

/* Which harmonic of the stimulus and of the LO the receiver uses at f: 1 and 1, 3 and 5, 5 and
 * 7, or 7 and 9. */
void si5351h_harmonics(uint32_t f, uint32_t *rf, uint32_t *lo);

#endif
