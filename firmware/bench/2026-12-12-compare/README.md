# Bench, 2026-12-12: the open firmware against the stock one

The same analyser, the same cables, the same script (`../compare.py`), both firmwares installed in
turn (the stock 0.6.0 over USB through the open firmware's `update`, the open one back through the
drive). Raw sweeps, the analyser's own correction off, so what is compared is the receiver chain
and how each firmware drives it; 201 points in each of three bands, 20 sweeps each (10 at `avg 4`).

- **terminated**: the 50 Ω load on port 1, port 2 open (no second load to hand).
- **thru**: the through cable from port 1 to port 2.

Noise is the RMS over the points of each point's spread across the sweeps, in dB relative to 1;
|S11| and |S21| are the mean magnitudes. The two firmwares scale their raw S21 differently (the open
one reads about 6 dB higher below 1 GHz and 9 dB above), so S21 is compared relative to its own
through level.

```
python3 firmware/bench/compare.py report firmware/bench/2026-12-12-compare/*.json.gz
```

| | 1-130 MHz | 140-1000 MHz | 1000-3000 MHz |
|---|---|---|---|
| Seconds a sweep, open / stock (thru; terminated) | 2.08 / 3.28; 3.01 / 3.75 | 1.96 / 3.59; 2.27 / 3.00 | 2.04 / 3.71; 2.19 / 3.77 |
| S11 noise on the load, open / stock | −65.3 / −58.8 dB | −67.7 / −61.9 dB | −46.9 / −46.4 dB |
| S21 noise through the cable, relative to its level, open / stock | −54.7 / −51.9 dB | −50.5 / −48.6 dB | −38.4 / −39.2 dB |
| Dynamic range (through level − S21 noise with port 2 open), open / stock | 89.7 / 88.5 dB | 87.8 / 86.5 dB | 82.2 / 81.9 dB |
| The same against the mean leakage instead of the noise | 103.2 / 102.3 dB | 87.4 / 87.5 dB | 56.0 / 58.1 dB |

**What it says.** At `avg 1` the open firmware is 1.3 to 1.8 times as fast as the stock one, has
6 dB less S11 noise below 1 GHz (the same above), and the same dynamic range everywhere within about
1 dB. Above 1 GHz both are limited by the same thing (the synthesizers, most likely): S11 noise
−46 dB and leakage from port 1 to port 2 about −56 dB below the through level, which an isolation
calibration takes out. `avg 4` takes another 6 dB off S11 below 1 GHz (as averaging four readings
should) and 3 to 6 dB above, at about 3.5 times the time, so still faster than the stock firmware
in the lower two bands. Through the cable, S21's spread hardly falls with `avg 4` (2 to 4 dB below
1 GHz): it is drift between sweeps, not noise within a point.

**Not compared here:** corrected (calibrated) readings. Both firmwares work the error terms out the
same way from the same standards; the raw chain is where they differ.
