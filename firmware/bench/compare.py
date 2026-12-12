"""The open firmware against the stock one, measured the same way on both.

    python3 firmware/bench/compare.py measure SETUP OUT.json [--repeats 20] [--avg N]
    python3 firmware/bench/compare.py report A.json B.json ...

`measure` takes raw sweeps (the analyser's own correction off) of 201 points in each of three
bands, the same plan as the settling bench of 2026-12-12: 1-130 MHz (the Si5351), 140-1000 MHz and
1000-3000 MHz (the ADF4350s), `repeats` times each, timed, and keeps every reading. SETUP names what
is on the ports ("terminated": loads on both; "thru": a cable from port 1 to port 2). On the open
firmware it measures at `avg 1` unless --avg says otherwise, and puts the averaging back after.
It sends the stock firmware only what VMAT VNA does (info, version, SN, sweep, cal on/off, scan),
never saveconfig, clearconfig, touchcal, reset, touchtest or save.

`report` prints, for each file and band: seconds a sweep, the trace noise of S11 and S21 (the RMS
over the points of each point's spread across the sweeps, in dB relative to 1), and the mean |S11|
and |S21| in dB: on "terminated" |S21| is the floor, on "thru" the level, and their difference the
dynamic range.
"""
import argparse
import gzip
import json
import math
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
import vna  # noqa: E402

BANDS = [("1-130 MHz", 1_000_000, 130_000_000), ("140-1000 MHz", 140_000_000, 1_000_000_000),
         ("1000-3000 MHz", 1_000_000_000, 3_000_000_000)]
POINTS = 201


def measure(setup, out, repeats, avg, port=None):
    with vna.NanoVNA(port) as v:
        fw = v.identity["firmware"]
        is_open = v.open_firmware_image is not None
        before = None
        if is_open:
            before = int(v.command("avg")[0])
            v.set_point_averaging(avg or 1)
        try:
            result = {"setup": setup, "firmware": fw, "avg": (avg or 1) if is_open else None,
                      "repeats": repeats, "points": POINTS, "bands": []}
            for name, a, b in BANDS:
                band = {"name": name, "freqs": None, "s11": [], "s21": [], "seconds": []}
                v.sweep(a, b, POINTS, raw=True)  # once to settle the range; not kept
                for k in range(repeats):
                    t = time.monotonic()
                    s = v.sweep(a, b, POINTS, raw=True)
                    band["seconds"].append(time.monotonic() - t)
                    band["freqs"] = s.freqs
                    band["s11"].append([[g.real, g.imag] for g in s.s11])
                    band["s21"].append([[g.real, g.imag] for g in s.s21])
                    print(f"\r{fw} {setup} {name}: {k + 1}/{repeats}", end="", flush=True)
                print()
                result["bands"].append(band)
        finally:
            if before is not None:
                v.set_point_averaging(before)
    with open(out, "w") as f:
        json.dump(result, f)
    print(f"wrote {out}")


def db(x):
    return 20 * math.log10(x) if x > 0 else -999


def stats(sweeps):
    """Per point: the mean, and the spread across sweeps (RMS distance from the mean); over the
    points: the RMS of the spreads, and the mean magnitude."""
    values = [[complex(*p) for p in s] for s in sweeps]
    n = len(values)
    means = [sum(col) / n for col in zip(*values)]
    spreads = [math.sqrt(sum(abs(v - m) ** 2 for v in col) / n) for col, m in zip(zip(*values), means)]
    rms_spread = math.sqrt(sum(s * s for s in spreads) / len(spreads))
    mean_mag = sum(abs(m) for m in means) / len(means)
    return rms_spread, mean_mag


def report(files):
    rows = []
    for path in files:
        r = json.load(gzip.open(path, "rt") if path.endswith(".gz") else open(path))
        label = f"{r['firmware']}" + (f" avg {r['avg']}" if r["avg"] else "")
        for band in r["bands"]:
            n11, m11 = stats(band["s11"])
            n21, m21 = stats(band["s21"])
            secs = sum(band["seconds"]) / len(band["seconds"])
            rows.append((r["setup"], band["name"], label, secs, db(n11), db(m11), db(n21), db(m21)))
    print(f"{'setup':<11} {'band':<14} {'firmware':<22} {'s/sweep':>7} {'S11 noise':>9} {'|S11|':>7} {'S21 noise':>9} {'|S21|':>7}")
    order = [name for name, _, _ in BANDS]
    for setup, band, label, secs, n11, m11, n21, m21 in sorted(rows, key=lambda r: (r[0], order.index(r[1]), r[2])):
        print(f"{setup:<11} {band:<14} {label:<22} {secs:7.2f} {n11:9.1f} {m11:7.1f} {n21:9.1f} {m21:7.1f}")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    m = sub.add_parser("measure")
    m.add_argument("setup", choices=["terminated", "thru"])
    m.add_argument("out")
    m.add_argument("--repeats", type=int, default=20)
    m.add_argument("--avg", type=int, default=0, help="the open firmware's averaging per point (1 by default)")
    m.add_argument("--port", help="a serial port other than the analyser's (the tests' simulated one)")
    r = sub.add_parser("report")
    r.add_argument("files", nargs="+")
    args = ap.parse_args()
    if args.cmd == "measure":
        measure(args.setup, args.out, args.repeats, args.avg, args.port)
    else:
        report(args.files)


if __name__ == "__main__":
    main()
