/* The NanoVNA-H's detector (docs/h-firmware.md, section 3): the codec samples both mixers' 5 kHz
 * at 48 kHz, the reference channel on the left and the measured one (reflection or transmission)
 * on the right. 48 samples are 5 whole cycles; each channel's phasor is its correlation with a
 * sine and a cosine over them, and a reading is the measured phasor divided by the reference's. */
#ifndef DSP_H_H
#define DSP_H_H

#include <stdint.h>

#define DSP_H_SAMPLES 48
#define DSP_H_IF_HZ 5000u

/* 32768 sin and cos of 2 pi 5 (i + 1/2) / 48. */
extern const int16_t dsp_h_sincos[DSP_H_SAMPLES][2];

struct dsp_h_acc {
    int64_t ref_s, ref_c, samp_s, samp_c;
};

/* Adds one block of 48 stereo frames (left, right, left, ...) to acc. */
void dsp_h_block(const int16_t *frames, struct dsp_h_acc *acc);
/* The measured channel over the reference: re and im. Zero when the reference is silent. */
void dsp_h_ratio(const struct dsp_h_acc *acc, float out[2]);

#endif
