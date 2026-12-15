# The H on the bench, 2026-12-15

One NanoVNA-H (2.8-inch, STM32F072), a through cable from port 1 to port 2, slot 0's
calibration (400 MHz to 1 GHz, 101 points, with the through) loaded, point averaging 1.

## Hang and drift on 0.1.0

`open-h-0.1.0-i5`, the 0.4.0 release's image. Every 2 minutes `drift.py` opened the port, read
`info`, took a corrected and a raw sweep of 400 MHz to 1 GHz at 101 points and let the port go;
in between, the H swept on its own screen. Stopped by hand after 42 minutes to install 0.1.1.

    python3 firmware/bench/2026-12-13-drift/drift.py hang-010.jsonl --port /dev/cu.usbmodem… --every 120 --hours 4 --range 400e6 1000e6 101
    python3 firmware/bench/2026-12-13-drift/report.py hang-010.jsonl.gz

22 rounds of 22 answered, `Reset: power-on` throughout (no watchdog, no fault, no restart), battery
3.995 to 4.041 V.

| Over 42 minutes | S21 | S11 |
|---|---|---|
| Corrected, largest change from the first round, any point | 0.072 dB, 0.66° | 0.018 |
| Raw | 0.062 dB, 0.52° | 0.0007 |

The corrected S11 moves 25 times the raw one: on the H's scale a reflection reads about 0.07 raw
for a full one, so the correction multiplies small raw changes accordingly.

## The 7th harmonic against 0.1.0's 5th, above 1.375 GHz

`open-h-0.1.1-i5`, installed after a whole-flash backup through the app's DFU code
(`Sources/HFirmware.swift`); slot 0's calibration survived. With `diag seventh 1375000000` (0.1.1)
and `diag seventh 0` (0.1.0's plan) in turn: `diag levels` at 1.3, 1.4, 1.45 and 1.5 GHz, then 10
raw sweeps of 1.2 to 1.5 GHz at 61 points (`seventh-vs-fifth.txt`, the sweeps in
`seventh-vs-fifth.json.gz`).

The reference channel's level (`diag levels`, the magnitude of its sums):

| | 1.3 GHz | 1.4 GHz | 1.45 GHz | 1.5 GHz |
|---|---|---|---|---|
| 7th from 1.375 GHz | 717 M | 167 M | 96 M | 73 M |
| 0.1.0's 5th | 717 M | 343 M | 5.7 M | 3.0 M |

The 5th harmonic's stimulus PLL is 4 × f/5: 1.12 GHz at 1.4 GHz, 1.16 GHz at 1.45 GHz. Between the
two this Si5351 stops: 25 to 28 dB less signal, as found on 2026-12-14 at about 1.13 GHz.

The spread of raw S21 over 10 sweeps (median over the points; worst point):

| | 1.2-1.375 GHz | 1.375-1.425 GHz | 1.425-1.5 GHz |
|---|---|---|---|
| 7th from 1.375 GHz | 0.017 dB, 0.12° (0.14 dB, 0.84°) | 0.047 dB, 0.36° (0.067 dB, 0.59°) | 0.116 dB, 0.64° (0.16 dB, 1.0°) |
| 0.1.0's 5th | 0.020 dB, 0.13° (0.15 dB, 0.97°) | 0.035 dB, 0.25° (1.5 dB, 8.9°) | 6.1 dB, 71° (10 dB, 118°) |

Below 1.375 GHz the two plans are the same, and read the same. Just above it the 5th is half as
noisy where it still works, but already fails at 1.425 GHz, 1.12 GHz into its PLL; the 7th holds to
1.5 GHz at about a tenth of a dB. A raw reading differs between the plans (at 1.38 GHz −4.1 dB with
the 7th, −5.3 dB with the 5th), so a calibration is made and used with one plan.
