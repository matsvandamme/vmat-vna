#include "dsp_h.h"

const int16_t dsp_h_sincos[DSP_H_SAMPLES][2] = {
    {10533, 31029}, {27246, 18205}, {32698, -2143}, {24636, -21605},
    {6393, -32138}, {-14493, -29389}, {-29389, -14493}, {-32138, 6393},
    {-21605, 24636}, {-2143, 32698}, {18205, 27246}, {31029, 10533},
    {31029, -10533}, {18205, -27246}, {-2143, -32698}, {-21605, -24636},
    {-32138, -6393}, {-29389, 14493}, {-14493, 29389}, {6393, 32138},
    {24636, 21605}, {32698, 2143}, {27246, -18205}, {10533, -31029},
    {-10533, -31029}, {-27246, -18205}, {-32698, 2143}, {-24636, 21605},
    {-6393, 32138}, {14493, 29389}, {29389, 14493}, {32138, -6393},
    {21605, -24636}, {2143, -32698}, {-18205, -27246}, {-31029, -10533},
    {-31029, 10533}, {-18205, 27246}, {2143, 32698}, {21605, 24636},
    {32138, 6393}, {29389, -14493}, {14493, -29389}, {-6393, -32138},
    {-24636, -21605}, {-32698, -2143}, {-27246, 18205}, {-10533, 31029},
};

void dsp_h_block(const int16_t *frames, struct dsp_h_acc *acc)
{
    int64_t rs = 0, rc = 0, ss = 0, sc = 0;
    for (int i = 0; i < DSP_H_SAMPLES; i++) {
        int32_t ref = frames[2 * i], smp = frames[2 * i + 1];
        int32_t s = dsp_h_sincos[i][0], c = dsp_h_sincos[i][1];
        /* Each product fits 31 bits; 48 of them at full scale don't fit 32, so the sums are 64. */
        rs += ref * s / 16;
        rc += ref * c / 16;
        ss += smp * s / 16;
        sc += smp * c / 16;
    }
    acc->ref_s += rs;
    acc->ref_c += rc;
    acc->samp_s += ss;
    acc->samp_c += sc;
}

void dsp_h_ratio(const struct dsp_h_acc *acc, float out[2])
{
    float rs = (float)acc->ref_s, rc = (float)acc->ref_c, ss = (float)acc->samp_s, sc = (float)acc->samp_c;
    float rr = rs * rs + rc * rc;
    if (rr == 0) {
        out[0] = out[1] = 0;
        return;
    }
    out[0] = (sc * rc + ss * rs) / rr;
    out[1] = (ss * rc - sc * rs) / rr;
}
