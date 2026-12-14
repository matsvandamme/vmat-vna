/* The NanoVNA-H's I2C chips: the Si5351 and the TLV320AIC3204 codec. */
#ifndef HW_H_H
#define HW_H_H

#include <stdbool.h>
#include <stdint.h>

#define HW_H_REFLECTION 0
#define HW_H_TRANSMISSION 1

void hw_h_init(void);
/* Whether a chip answers its address. */
bool hw_h_probe(uint8_t addr);
bool hw_h_si5351_ok(void);
bool hw_h_codec_ok(void);

/* Outputs off, PLL A at 832 MHz, the codec's 8 MHz clock on. */
bool hw_h_si5351_init(void);
/* The stimulus at f, the LO at f + offset. Returns the extra 1 ms blocks to wait, or -1;
 * *band_changed: the outputs were turned off and on (the codec's master clock with them). */
int hw_h_si5351_set(uint32_t f, uint32_t offset, uint8_t drive, bool *band_changed);

bool hw_h_codec_init(void);
bool hw_h_codec_select(int channel);
/* The PGAs' gain, 0 to 95 half-dB steps, left (reference) and right. */
bool hw_h_codec_gain(uint8_t left, uint8_t right);
int hw_h_codec_read(uint8_t page, uint8_t reg);
/* The next plan made from scratch (h_measure_fresh). */
void hw_h_si5351_forget(void);

/* The I2C writes that failed: [0] the Si5351's, [1] the codec's. */
extern uint32_t hw_h_i2c_failures[2];

#endif
