# Bench, 2026-12-12: the receiver's settling waits

The short screwed on port 1, port 2 open, `avg 1`. Raw sweeps of 201 points over 1-130 MHz (the
Si5351), 140-1000 MHz and 1000-3000 MHz (the ADF4350s), twice each, timed through `vna.py`
(`speedbench.py` in the session; JSON: frequencies, and S11 and S21 of both runs).

| File | Firmware | Settling waits | 1-130 MHz | 140-1000 | 1000-3000 |
|---|---|---|---|---|---|
| `speed-short-old-waits.json` | image 5 before | `delay_ms(2)`: 1-2 ms | 3.40 s | 2.71 s | 2.66 s |
| `speed-short-counted-loop-and-i2c-400.json` | first attempt | `delay_us(1000)`, about 1.7 ms; I2C 400 kHz | 3.41 | 2.91 | 2.84 |
| `speed-short-settle-1000.json` | SysTick-timed | 1000 us | 3.14 | 2.43 | 2.37 |
| `speed-short-settle-500.json` | SysTick-timed | 500 us | 2.95 | 2.23 | 2.17 |
| `speed-short-settle-250.json` | SysTick-timed | 250 us | 2.84 | 2.13 | 2.06 |

Against the old waits, the mean difference in S11 is the same at every setting (0.0009, 0.0018 and
0.0075 in the three ranges), below or at the old firmware's own sweep-to-sweep spread (0.003, 0.019,
0.069). The largest single differences sit at 1 to 3 MHz at every setting, the long waits included:
drift since the first measurement, not settling. 500 us is the default from here (13 to 19 % faster),
twice the shortest that measured the same.
