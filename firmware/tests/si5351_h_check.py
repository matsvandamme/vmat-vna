"""The NanoVNA-H's Si5351 plans (src/h/si5351_h.c), decoded back into frequencies: the writes of a
sweep are applied to a model of the chip's registers (Silicon Labs AN619), and after each point
the outputs are worked out and checked.

    python3 tests/si5351_h_check.py path/to/si5351_h_dump

Twice: the plan as it is (the 7th harmonic from 1.375 GHz), and 0.1.0's (the 5th to the top,
`diag seventh 0`).

- CLK1 (the stimulus) is f over its harmonic (1, 3, 5 or 7) and CLK0 (the LO) f + 5 kHz over its
  own (1, 5, 7 or 9), each within 4 Hz of what the integer division asks for (a 20-bit fraction of
  the 26 MHz crystal steps by 25 Hz at the PLL, a few hertz at the output);
- the IF, LO harmonic minus stimulus harmonic, is 5 kHz within 30 Hz (64 Hz at the 7th and 9th);
- CLK2, the codec's clock, is 8 MHz within 1 Hz;
- every output is on, from its MultiSynth, and the MultiSynth dividers legal (fractional 8 to
  2048, or the integers 4 and 6).
- every PLL 600 MHz to 1.1 GHz (what the bench H's Si5351 kept up with), up to 1.375 GHz with
  0.1.0's plan and to the top with the 7th harmonic.
PLLs above the datasheet's 900 MHz are counted, not failed (docs/h-firmware.md).
"""
import subprocess
import sys
from fractions import Fraction

XTAL = 26_000_000


def ratio(b):
    """a + b/c from the eight bytes of a PLL or MultiSynth block (AN619 4.1, 3.2)."""
    p3 = (b[0] << 8) | b[1] | ((b[5] >> 4) << 16)
    p1 = ((b[2] & 3) << 16) | (b[3] << 8) | b[4]
    p2 = ((b[5] & 0x0F) << 16) | (b[6] << 8) | b[7]
    if p3 == 0:
        return None  # never written
    return Fraction(p1 + 512, 128) + Fraction(p2, 128 * p3)


def outputs(reg):
    plls = [XTAL * r if r else None for r in (ratio(reg[26:34]), ratio(reg[34:42]))]
    out, problems = [], []
    for ch in range(3):
        ctl = reg[16 + ch]
        if ctl & 0x80 or reg[3] & (1 << ch):
            problems.append(f"CLK{ch} is off")
            out.append(None)
            continue
        if ctl & 0x0C != 0x0C:
            problems.append(f"CLK{ch} isn't from its MultiSynth")
        ms = reg[42 + 8 * ch: 50 + 8 * ch]
        divby4 = (ms[2] & 0x0C) == 0x0C
        div = Fraction(4) if divby4 else ratio(ms)
        if not divby4 and not (div == 6 or 8 <= div <= 2048):
            problems.append(f"CLK{ch} MultiSynth divider {float(div):.4f} isn't legal")
        if (ctl & 0x40) and div.denominator != 1:
            problems.append(f"CLK{ch} in integer mode with a fractional divider")
        r = 1 << ((ms[2] >> 4) & 7)
        pll = plls[1 if ctl & 0x20 else 0]
        if pll is None:
            problems.append(f"CLK{ch} from a PLL never set")
            out.append(None)
            continue
        out.append(pll / div / r)
    return out, plls, problems


def harmonics(f, seventh):
    if seventh and f >= seventh:
        return (7, 9)
    return (5, 7) if f >= 825_000_000 else (3, 5) if f >= 275_000_000 else (1, 1)


def main(dump):
    return max(check(dump, 1_375_000_000), check(dump, 0))


def check(dump, seventh):
    freqs = [50_000, 100_000, 499_999, 500_000, 500_001, 1_000_000, 3_999_999, 4_000_000, 4_000_001, 10_000_000,
             99_999_999, 100_000_000, 100_000_001, 120_000_000, 149_999_999, 150_000_000, 200_000_000,
             274_999_999, 275_000_000, 275_000_001, 299_999_999, 300_000_000, 449_999_999, 450_000_000, 600_000_000, 824_999_999, 825_000_000, 868_000_000,
             899_999_999, 900_000_000, 1_374_999_999, 1_375_000_000, 1_375_000_001, 1_450_000_000, 1_374_999_999,
             1_375_000_000, 1_000_000_000, 1_200_000_000, 1_500_000_000, 100_000_000, 50_000,
             1_500_000_000, 200_000_000, 1_000_000_000]
    # A sweep too, and back down.
    freqs += list(range(50_000, 1_500_000_001, 14_999_500)) + [1_500_000_000, 1_000_000, 899_000_000]
    lines = subprocess.run([dump, f"seventh={seventh}", "init"] + [str(f) for f in freqs], capture_output=True, text=True, check=True).stdout.split("\n")
    reg = [0] * 256
    failures, out_of_spec = [], 0
    worst = [0.0, 0.0]

    def apply(words):
        for w in words:
            r, data = w.split("=")
            for k, v in enumerate(data.split(",")):
                reg[int(r) + k] = int(v, 16)

    init = lines[0].split()
    assert init[0] == "init", lines[0]
    apply(init[2:])
    out, plls, problems = outputs(reg)
    if out[2] is None or abs(out[2] - 8_000_000) > 1:
        failures.append(f"init: CLK2 {out[2]} isn't 8 MHz")
    for line, f in zip(lines[1:], freqs):
        words = line.split()
        if not words or words[0] != str(f) or words[1] == "refused":
            failures.append(f"{f}: no plan ({line!r})")
            continue
        apply(words[2:])
        out, plls, problems = outputs(reg)
        failures += [f"{f}: {p}" for p in problems]
        if None in out:
            continue
        rf_h, lo_h = harmonics(f, seventh)
        if abs(out[1] - f // rf_h) > 4:
            failures.append(f"{f}: CLK1 {float(out[1]):.1f} Hz, not {f // rf_h}")
        if abs(out[0] - (f + 5000) // lo_h) > 4:
            failures.append(f"{f}: CLK0 {float(out[0]):.1f} Hz, not {(f + 5000) // lo_h}")
        if_hz = lo_h * out[0] - rf_h * out[1]
        worst[0] = max(worst[0], abs(float(out[1] - f // rf_h)), abs(float(out[0] - (f + 5000) // lo_h)))
        worst[1] = max(worst[1], abs(float(if_hz - 5000)))
        # Each output is within about 3 Hz, so the IF within 30 Hz up to the LO's 7th; at its 9th
        # (with the stimulus's 7th) within 4 Hz times 16. The detector's two channels share the IF,
        # so their ratio doesn't move with it: 60 Hz off loses 0.6 % of a block's amplitude.
        if abs(if_hz - 5000) > (30 if lo_h <= 7 else 4 * (rf_h + lo_h)):
            failures.append(f"{f}: IF {float(if_hz):.1f} Hz, not 5 kHz")
        if abs(out[2] - 8_000_000) > 1:
            failures.append(f"{f}: CLK2 {float(out[2]):.3f} Hz, not 8 MHz")
        used = {0} if reg[16] & 0x20 == 0 and reg[17] & 0x20 == 0 else {0, 1}
        out_of_spec += any(not 600e6 <= plls[p] <= 900e6 for p in used)
        # The bench H's Si5351 lost its output above a PLL of about 1.13 GHz, and a PLL below
        # 600 MHz (the LO's, with hugen79's dividers) didn't always lock.
        for q in used:
            if plls[q] < 600_000_000 or ((seventh or f <= 1_375_000_000) and plls[q] > 1_100_100_000):
                failures.append(f"{f}: PLL {'AB'[q]} at {plls[q] / 1e6:.0f} MHz, outside 600 MHz to 1.1 GHz")
    plan = "7th from 1.375 GHz" if seventh else "0.1.0's, 5th to the top"
    for problem in failures[:20]:
        print(f"FAIL si5351_h ({plan}):", problem)
    if failures:
        return 1
    print(f"ok   si5351_h ({plan}): {len(freqs)} plans decoded to the right stimulus, LO, IF and 8 MHz clock"
          f" (outputs within {worst[0]:.1f} Hz, IF within {worst[1]:.1f} Hz; every PLL 600 MHz to 1.1 GHz"
          f"{' to the top' if seventh else ' up to 1.375 GHz'}, {out_of_spec} above the datasheet's 900 MHz)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
