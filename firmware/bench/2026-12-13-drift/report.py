"""What the drift run shows: each round against the first, with a through cable on the ports.

    python3 firmware/bench/2026-12-13-drift/report.py through.jsonl[.gz]

Per round: the minutes since the first, the battery, and at 868 MHz the corrected S21 (dB and
degrees) and S11 (dB). Then, over every point and round, the largest change from the first round:
S21 in dB and degrees, S11 as a distance in the complex plane, corrected and raw.
"""
import cmath
import gzip
import json
import math
import sys

opener = gzip.open if sys.argv[1].endswith(".gz") else open
with opener(sys.argv[1], "rt") as f:
    rows = [json.loads(line) for line in f if line.strip()]
if not rows:
    sys.exit("no rounds yet")


def points(row, kind, par):
    return [complex(*p) for p in row[kind][par]]


freqs = rows[0]["corrected"]["f"]
at = min(range(len(freqs)), key=lambda i: abs(freqs[i] - 868e6))
print(" min   volts   S21 dB   S21 deg   S11 dB   (at %.3f MHz, corrected)" % (freqs[at] / 1e6))
for r in rows:
    t, g = points(r, "corrected", "s21")[at], points(r, "corrected", "s11")[at]
    print("%5.1f  %.3f  %+.3f  %+7.2f  %7.1f" % ((r["t"] - rows[0]["t"]) / 60, r["volts"], 20 * math.log10(abs(t)),
                                                  math.degrees(cmath.phase(t)), 20 * math.log10(abs(g))))
for kind in ("corrected", "raw"):
    s21_0, s11_0 = points(rows[0], kind, "s21"), points(rows[0], kind, "s11")
    db = deg = d11 = 0.0
    for r in rows[1:]:
        for a, a0 in zip(points(r, kind, "s21"), s21_0):
            db = max(db, abs(20 * math.log10(abs(a) / abs(a0))))
            deg = max(deg, abs(math.degrees(cmath.phase(a / a0))))
        d11 = max(d11, max(abs(a - a0) for a, a0 in zip(points(r, kind, "s11"), s11_0)))
    print("%-9s over %.0f min: S21 within %.3f dB and %.2f deg, S11 within %.4f" %
          (kind, (rows[-1]["t"] - rows[0]["t"]) / 60, db, deg, d11))
