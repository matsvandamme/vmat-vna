/* Image 2's receiver: synthesizers, switches, ADC and the detector (docs/firmware-hardware.md,
 * sections 1 and 2). It implements engine.h's measurement functions. */
#ifndef RECEIVER_H
#define RECEIVER_H

#include <stdbool.h>
#include <stdint.h>

/* Pins, synthesizers, ADC with DMA, the 12 kHz detector clock. Returns false when the Si5351
 * didn't acknowledge on I2C. */
bool receiver_init(void);
/* What the display shows: the last frequency measured, and whether the Si5351 answers. */
uint32_t receiver_last_freq(void);
bool receiver_si5351_ok(void);

#endif
