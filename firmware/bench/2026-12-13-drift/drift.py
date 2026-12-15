"""Drift: the same sweep, corrected and raw, every few minutes for hours, with nothing touched.

    python3 firmware/bench/2026-12-13-drift/drift.py OUT.jsonl --port /dev/cu.… [--every 300] [--hours 7]
        [--range 768e6 968e6 201]

With a through cable from port 1 to port 2. Each round opens the analyser's port, takes one corrected sweep (through the calibration in use)
and one raw sweep of 768-968 MHz at 201 points (or --range's), reads the battery and the point averaging, writes
one JSON line, and lets the port go again (the analyser is left as found: vna.py puts back its
range and correction). A round that finds the port busy is skipped.
"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))
import vna  # noqa: E402

out = sys.argv[1]
every = float(sys.argv[sys.argv.index("--every") + 1]) if "--every" in sys.argv else 300
hours = float(sys.argv[sys.argv.index("--hours") + 1]) if "--hours" in sys.argv else 7
# The F V2's port, named: with a NanoVNA-H plugged in too, a port found by itself may be the H's.
port = sys.argv[sys.argv.index("--port") + 1]
# The F V2's default; the H's slot 0 calibration (2026-12-15) is 400 MHz to 1 GHz at 101 points.
r = sys.argv.index("--range") + 1 if "--range" in sys.argv else None
start, stop, points = (float(sys.argv[r]), float(sys.argv[r + 1]), int(sys.argv[r + 2])) if r else (768e6, 968e6, 201)
end = time.time() + hours * 3600
while time.time() < end:
    began = time.time()
    try:
        with vna.NanoVNA(port) as v:
            if v.identity["model"] not in (vna.MODEL, vna.MODEL_H):
                raise OSError(f"{port} is a {v.identity['model']}, not an F V2 or an H")
            row = {"t": began, "firmware": v.identity["firmware"], "volts": v.battery_volts(),
                   "avg": v.command("avg")[0] if v.open_firmware_image or v.open_h else None}
            # From 0.5.8: why it last started and how the run before ended (a watchdog restart);
            # from 0.5.11 what the USB interrupt has put right.
            row["info"] = [l for l in v.command("info") if l.startswith(("Reset", "Last run", "USB"))]
            for raw in (False, True):
                s = v.sweep(start, stop, points, raw=raw)
                row["raw" if raw else "corrected"] = {"f": s.freqs, "s11": [[g.real, g.imag] for g in s.s11],
                                                        "s21": [[g.real, g.imag] for g in s.s21]}
        with open(out, "a") as f:
            f.write(json.dumps(row) + "\n")
        print(time.strftime("%H:%M:%S"), "ok", row["volts"], *row["info"], flush=True)
    except Exception as e:  # busy port, or the analyser away for a moment: try again next round
        print(time.strftime("%H:%M:%S"), "skipped:", e, flush=True)
    time.sleep(max(5, every - (time.time() - began)))
