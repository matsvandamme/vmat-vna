"""The firmware's calibration maths (src/common/calibration.c, through tests/cal_dump.c) against
the project's vnacal.py on random analysers and devices: the same answers, and the same refusal of
standards that read alike.

    python3 tests/cal_vs_vnacal.py path/to/cal_dump
"""
import cmath
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
import vnacal  # noqa: E402


def rnd(mag):
    return cmath.rect(random.uniform(0, mag), random.uniform(-cmath.pi, cmath.pi))


def main(dump):
    random.seed(7)
    cases, lines = [], []
    for _ in range(2000):
        e00, e11, track = rnd(0.3), rnd(0.3), cmath.rect(random.uniform(0.3, 1.2), random.uniform(-3, 3))
        et, ex = cmath.rect(random.uniform(0.1, 2), random.uniform(-3, 3)), rnd(0.01)
        read = lambda g: e00 + track * g / (1 - e11 * g)
        g, t = rnd(1), rnd(1)
        raw = [read(1), read(-1), read(0), ex + et, ex, read(g), ex + et * t / (1 - e11 * g)]
        cases.append(raw)
        lines.append(" ".join(f"{z.real!r} {z.imag!r}" for z in raw))
    # Standards that read alike must be refused, as vnacal refuses them.
    alike = [0.5 + 0.1j, 0.5 + 0.1j + 1e-4, 0.5 + 0.1j - 1e-4, 1, 0, 0.2, 0.1]
    cases.append(alike)
    lines.append(" ".join(f"{complex(z).real!r} {complex(z).imag!r}" for z in alike))
    out = subprocess.run([dump], input="\n".join(lines) + "\n", capture_output=True, text=True, check=True).stdout.split("\n")
    worst = 0
    for raw, line in zip(cases, out):
        mo, ms, ml, mt, mx, m11, m21 = raw
        try:
            e00, e11, delta = vnacal.one_port_terms(mo, ms, ml)
            if abs(mo - ms) < 0.05 or abs(mo - ml) < 0.05 or abs(ms - ml) < 0.05:
                raise ValueError("alike")
        except ValueError:
            if line != "refused":
                print(f"FAIL cal_vs_vnacal: firmware solved standards that read alike: {line}")
                return 1
            continue
        s11 = vnacal.correct_reflection(m11, e00, e11, delta)
        s21 = vnacal.correct_transmission(m21, s11, e11, mt - mx, mx)
        n = [float(x) for x in line.split()]
        worst = max(worst, abs(complex(n[0], n[1]) - s11), abs(complex(n[2], n[3]) - s21))
    ok = worst < 1e-9
    print(f"{'ok  ' if ok else 'FAIL'} cal_vs_vnacal: {len(cases)} cases, largest difference {worst:.1e}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
