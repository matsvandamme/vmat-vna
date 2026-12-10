"""Compares the firmware's detector window with the table in SYSJOINT's 0.6.0 image (read only,
from the git-ignored vendor folder; skipped when it isn't there). The stock table is a Hann-like
window over two IF cycles; this checks that ours has the same length, cycles and peak, and says
how far the window shapes differ.
"""
import math
import os
import struct
import subprocess
import sys

STOCK = [os.path.join(os.path.dirname(__file__), "..", "vendor", "060", "update.bin"),
         os.path.expanduser("~/Projects/nanovna/firmware/vendor/060/update.bin")]
TABLE = 0x08030970 - 0x08010000


def main(dump):
    ours = [tuple(map(int, line.split())) for line in subprocess.run([dump], capture_output=True, text=True,
                                                                       check=True).stdout.splitlines()]
    path = next((p for p in STOCK if os.path.exists(p)), None)
    if not path:
        print("skip hann_vs_stock: the stock image isn't on this Mac")
        return 0
    raw = open(path, "rb").read()[TABLE:TABLE + 200]
    v = struct.unpack("<100h", raw)
    stock = list(zip(v[0::2], v[1::2]))
    problems = []
    if len(ours) != len(stock):
        problems.append(f"{len(ours)} entries, the stock table has {len(stock)}")
    # Envelopes, each scaled to its own peak.
    env_o = [math.hypot(c, s) for c, s in ours]
    env_s = [math.hypot(a, b) for a, b in stock]
    po, ps = max(env_o), max(env_s)
    deviation = max(abs(x / po - y / ps) for x, y in zip(env_o, env_s))
    # Two IF cycles: the phase turns by 360 / 25 degrees a sample in both.
    def step(table):
        ph = [math.atan2(b, a) for a, b in table if math.hypot(a, b) > 1000]
        d = [(y - x + math.pi) % (2 * math.pi) - math.pi for x, y in zip(ph, ph[1:])]
        return abs(sum(d) / len(d))
    if abs(step(ours) - 2 * math.pi / 25) > 1e-3 or abs(step(stock) - 2 * math.pi / 25) > 1e-3:
        problems.append("not two IF cycles in 50 samples")
    if abs(po - ps) / ps > 0.05:
        problems.append(f"peak {po:.0f}, stock {ps:.0f}")
    if deviation > 0.1:
        problems.append(f"window shapes differ by up to {deviation:.3f} of the peak")
    for p in problems:
        print(f"  FAIL {p}")
    print(f"{'FAIL' if problems else 'ok  '} hann_vs_stock: same length and cycles, peak {po:.0f} vs {ps:.0f}, "
          f"window shapes within {deviation:.3f} of the peak")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
