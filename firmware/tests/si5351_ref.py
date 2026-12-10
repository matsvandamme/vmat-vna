"""An independent reference for the Si5351 plans (Silicon Labs AN619), and a check of what the
firmware writes: run with the firmware's dump program; exits non-zero on a difference.

Besides matching the reference byte for byte, every plan is decoded back into frequencies and
checked: stimulus and LO within 2 Hz of the target and the IF within 2 Hz of 12 kHz (a 20-bit
fractional divider steps by up to about 3 Hz here), PLLs between 600 and 900 MHz, MultiSynth
dividers fractional from 8 to 2048 or the integers 4, 6, 8.
"""
import subprocess
import sys
from fractions import Fraction

XTAL = 24_000_000
FIXED = 32 * XTAL
FIXED_MAX = 95_000_000
OFFSET = 12_000
C_MAX = 1_048_575


def params(a, b, c):
    f = (128 * b) // c
    return 128 * a + f - 512, 128 * b - c * f, c


def block(reg, a, b, c, r=0):
    p1, p2, p3 = params(a, b, c)
    return (reg, [p3 >> 8 & 0xFF, p3 & 0xFF, (r << 4) | (p1 >> 16 & 3), p1 >> 8 & 0xFF, p1 & 0xFF,
                  ((p3 >> 12) & 0xF0) | (p2 >> 16 & 0x0F), p2 >> 8 & 0xFF, p2 & 0xFF])


def split(num, den):
    """num/den as a + b/c, c = C_MAX, b rounded to nearest."""
    a, rem = divmod(num, den)
    if rem == 0:
        return a, 0, 1
    b = (rem * C_MAX + den // 2) // den
    if b >= C_MAX:
        return a + 1, 0, 1
    return a, b, C_MAX


def r_code(f):
    return 6 if f < 500_000 else 3 if f < 4_000_000 else 0


def plan(f, band):
    lo = f + OFFSET
    w = []
    if lo <= FIXED_MAX:
        r = r_code(f)
        if band != 1:
            w.append(block(26, 32, 0, 1))
        w.append(block(42, *split(FIXED, lo << r), r))
        w.append(block(50, *split(FIXED, f << r), r))
        if band != 1:
            w += [(16, [0x0C, 0x0C]), (177, [0xA0]), (3, [0xFC])]
        return w, 1
    d = 8 if lo * 8 <= 900_000_000 else 6
    w.append(block(26, *split(lo * d, XTAL)))
    w.append(block(34, *split(f * d, XTAL)))
    w.append(block(42, d, 0, 1))
    w.append(block(50, d, 0, 1))
    if band != 2:
        w += [(16, [0x4C, 0x6C]), (177, [0xA0]), (3, [0xFC])]
    return w, 2


def fmt(label, writes):
    return label + "".join(f" {reg}=" + ",".join(f"{b:02X}" for b in data) for reg, data in writes)


def decode(data):
    """a + b/c of a register block, exactly."""
    p3 = data[0] << 8 | data[1] | (data[5] & 0xF0) << 12
    p1 = (data[2] & 3) << 16 | data[3] << 8 | data[4]
    p2 = (data[5] & 0x0F) << 16 | data[6] << 8 | data[7]
    return Fraction(p1 + 512, 128) + Fraction(p2, 128 * p3), 1 << (data[2] >> 4 & 7)


def main(dump):
    freqs = [10_000, 50_000, 123_457, 499_999, 500_000, 1_000_000, 3_999_999, 4_000_000, 7_100_000, 14_200_000,
             50_000_001, 94_987_999, 94_988_001, 95_000_000, 100_000_000, 112_487_999, 112_488_001, 120_000_000,
             134_999_999, 135_000_000, 60_000_000, 2_000_000]
    args = ["init"] + [str(f) for f in freqs] + ["off", "868000", "135000001"]
    got = subprocess.run([dump] + args, capture_output=True, text=True, check=True).stdout.splitlines()
    want = [fmt("init", [(3, [0xFF]), (16, [0x80] * 3), (183, [0xC0]), block(26, 32, 0, 1), block(34, 32, 0, 1),
                         (177, [0xA0])])]
    band = 0
    regs = {}
    failures = 0
    for f in freqs:
        writes, band = plan(f, band)
        want.append(fmt(str(f), writes))
        # Decode what this plan leaves in the chip.
        for reg, data in writes:
            regs[reg] = data
        pll = {26: decode(regs[26])[0] * XTAL, 34: decode(regs.get(34, block(34, 32, 0, 1)[1]))[0] * XTAL}
        src0 = 34 if regs[16][0] & 0x20 else 26
        src1 = 34 if regs[16][1] & 0x20 else 26
        (d0, r0), (d1, r1) = decode(regs[42]), decode(regs[50])
        lo, rf = pll[src0] / d0 / r0, pll[src1] / d1 / r1
        ok = abs(rf - f) <= 2 and abs(lo - (f + OFFSET)) <= 2 and abs(lo - rf - OFFSET) <= 2
        for p in (pll[src0], pll[src1]):
            ok &= 600e6 <= p <= 900e6
        for d, integer in ((d0, regs[16][0] & 0x40), (d1, regs[16][1] & 0x40)):
            ok &= (d in (4, 6, 8)) if integer else (8 <= d <= 2048)
        if not ok:
            failures += 1
            print(f"  FAIL {f} Hz: stimulus {float(rf):.3f}, LO {float(lo):.3f}, PLLs {float(pll[26]):.0f} {float(pll[34]):.0f},"
                  f" dividers {float(d0):.4f} {float(d1):.4f}")
    want.append(fmt("off", [(3, [0xFF]), (16, [0x80] * 3)]))
    want.append(fmt("868000", plan(868_000, 0)[0]))   # after "off" the band starts afresh
    want.append("135000001")                          # above the Si5351's range: nothing written
    checks = len(freqs)
    for g, w in zip(got, want):
        checks += 1
        if g != w:
            failures += 1
            print(f"  FAIL plan differs:\n    got  {g}\n    want {w}")
    if len(got) != len(want):
        failures += 1
        print(f"  FAIL {len(got)} plans, want {len(want)}")
    print(f"{'FAIL' if failures else 'ok  '} si5351: {checks} checks" + (f", {failures} failed" if failures else ""))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
