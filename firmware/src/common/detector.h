/* The receiver's detector (docs/firmware-hardware.md, section 1): the IF is 12 kHz, sampled at
 * 300 kS/s, so one IF cycle is 25 samples. Each block is 50 samples (two cycles) multiplied by a
 * Hann-windowed cosine and sine and summed. The tables sum to exactly zero, so the ADC's DC
 * level drops out. */
#ifndef DETECTOR_H
#define DETECTOR_H

#include <stdint.h>

#define DET_BLOCK 50          /* samples per block: two IF cycles */
#define DET_CYCLE 25          /* samples per IF cycle */
#define DET_RING 300          /* the ADC's circular buffer: 1 ms */
#define DET_AMPLITUDE 32000   /* table peak */

extern int16_t det_cos[DET_BLOCK];
extern int16_t det_sin[DET_BLOCK];

/* Fills the tables. sign = +1 or -1 picks the direction of rotation, i.e. whether the result
 * or its complex conjugate comes out (which is right depends on the LO being above the RF). */
void detector_init(int sign);
int detector_sign(void);

/* One block: the 50 samples of `ring` that end just before index `end` (wrapping), correlated.
 * re = sum x[n] cos, im = sum x[n] sin (with the chosen sign). */
void detector_block(const uint16_t *ring, int end, int64_t *re, int64_t *im);

/* The block end to use for a write position: the last whole IF cycle, so every block starts at
 * the same phase of the sampling grid whatever the interrupt latency. */
static inline int detector_aligned_end(int write_pos) { return (write_pos / DET_CYCLE) * DET_CYCLE; }

#endif
