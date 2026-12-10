#include "adf4350.h"

const uint32_t adf4350_init[2][6] = {
    /* R5: digital lock detect. R4: band-select clock /85, output on, +5 dBm (stimulus) or -4 dBm (LO).
     * R3: clock divider 6. R2: R = 1, charge pump code 15, positive PFD. R1: 8/9 prescaler,
     * MOD 2000. R0: placeholder until a frequency is set. */
    {0x00400005, 0x00A5503C, 0x00000033, 0x04005E42, 0x08003E81, 0x00008000},
    {0x00400005, 0x00A55024, 0x00000033, 0x04005E42, 0x08003E81, 0x00008000},
};

int adf4350_setting(uint32_t khz, struct adf4350_setting *s)
{
    if (khz < 34375 || khz > ADF4350_MAX_KHZ) return -1;  /* VCO 2.2 GHz / 64 at the bottom */
    /* The output divider, by the stock thresholds. (At 135 MHz this puts the VCO at 2.16 GHz,
     * a little under the datasheet's 2.2 GHz; the stock firmware runs it so.) */
    static const uint32_t above[] = {2200000, 1100000, 550000, 275000, 134000, 68750};
    uint8_t code = 6;
    for (uint8_t i = 0; i < 6; i++) {
        if (khz > above[i]) {
            code = i;
            break;
        }
    }
    s->div_code = code;
    s->divider = (uint8_t)(1u << code);
    /* VCO = f x divider = 24 MHz x (INT + FRAC / 2000), so INT + FRAC / 2000 = f x divider / 12 kHz. */
    uint32_t x = (uint32_t)(((uint64_t)khz * s->divider) / 12);
    s->integer = (uint16_t)(x / 2000);
    s->frac = (uint16_t)(x % 2000);
    s->r0 = ((uint32_t)s->integer << 15) | ((uint32_t)s->frac << 3);
    /* +2 dBm below 1.2 GHz, +5 dBm from there up; divider select in bits 22:20. */
    uint32_t r4 = khz < 1200000 ? 0x00A55034u : 0x00A5503Cu;
    s->r4 = (r4 & ~(7u << 20)) | ((uint32_t)code << 20);
    return 0;
}
