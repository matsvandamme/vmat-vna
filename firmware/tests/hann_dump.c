/* Prints the detector's tables, one "cos sin" pair per line, for tests/hann_vs_stock.py. */
#include <stdio.h>

#include "../src/common/detector.h"

int main(void)
{
    detector_init(1);
    for (int n = 0; n < DET_BLOCK; n++) printf("%d %d\n", det_cos[n], det_sin[n]);
    return 0;
}
