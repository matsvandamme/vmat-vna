import cmath
import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import vnacal
from vnacal import Calibration, correct_reflection, one_port_terms, standard_reflection


def distort(g, e00, e11, tracking):
    """What an analyser with these error terms reads for a true reflection g."""
    return e00 + tracking * g / (1 - e11 * g)


TERMS = (0.05 - 0.02j, 0.1 + 0.07j, 0.9 * cmath.exp(-1.1j))
DUTS = [0.3 + 0.2j, -0.6j, 0.95 * cmath.exp(2j), 0.01 + 0j, -0.4 + 0.5j]


class OnePort(unittest.TestCase):
    def test_recovers_the_error_terms(self):
        e00, e11, tracking = TERMS
        got00, got11, delta = one_port_terms(distort(1, *TERMS), distort(-1, *TERMS), distort(0, *TERMS))
        self.assertAlmostEqual(abs(got00 - e00), 0, places=12)
        self.assertAlmostEqual(abs(got11 - e11), 0, places=12)
        self.assertAlmostEqual(abs(delta - (e00 * e11 - tracking)), 0, places=12)

    def test_corrects_any_load(self):
        terms = one_port_terms(distort(1, *TERMS), distort(-1, *TERMS), distort(0, *TERMS))
        for g in DUTS:
            self.assertAlmostEqual(abs(correct_reflection(distort(g, *TERMS), *terms) - g), 0, places=12)

    def test_no_error_is_left_alone(self):
        terms = one_port_terms(1, -1, 0)
        for g in DUTS:
            self.assertAlmostEqual(abs(correct_reflection(g, *terms) - g), 0, places=12)

    def test_identical_standards_are_refused(self):
        with self.assertRaises(ValueError):
            one_port_terms(0.5, 0.5, 0.5)

    def test_non_ideal_standards(self):
        # Standards that are not exactly 1, -1 and 0, as a real kit's are.
        g_open, g_short, g_load = cmath.exp(-0.3j), -cmath.exp(-0.2j), 0.02 + 0.01j
        terms = one_port_terms(distort(g_open, *TERMS), distort(g_short, *TERMS), distort(g_load, *TERMS),
                               g_open, g_short, g_load)
        for g in DUTS:
            self.assertAlmostEqual(abs(correct_reflection(distort(g, *TERMS), *terms) - g), 0, places=12)


class Kit(unittest.TestCase):
    def test_ideal_standards(self):
        for f in (1e6, 1e9, 3e9):
            self.assertEqual(standard_reflection("open", f), 1)
            self.assertEqual(standard_reflection("short", f), -1)
            self.assertEqual(standard_reflection("load", f), 0)

    def test_offset_delay_rotates_twice_the_one_way_delay(self):
        kit = dict(vnacal.IDEAL_KIT, open={"delay_ps": 50.0, "c": [0, 0, 0, 0]})
        f = 1e9
        expected = cmath.exp(-2j * math.pi * f * 50e-12 * 2)  # there and back
        self.assertAlmostEqual(abs(standard_reflection("open", f, kit) - expected), 0, places=12)

    def test_open_capacitance(self):
        # 50 fF at 1 GHz: a small negative phase, full magnitude.
        kit = dict(vnacal.IDEAL_KIT, open={"delay_ps": 0.0, "c": [50.0, 0, 0, 0]})
        g = standard_reflection("open", 1e9, kit)
        self.assertAlmostEqual(abs(g), 1, places=12)
        self.assertAlmostEqual(cmath.phase(g), -2 * math.atan(2 * math.pi * 1e9 * 50e-15 * 50), places=12)

    def test_short_inductance(self):
        kit = dict(vnacal.IDEAL_KIT, short={"delay_ps": 0.0, "l": [100.0, 0, 0, 0]})
        g = standard_reflection("short", 1e9, kit)
        z = 2j * math.pi * 1e9 * 100e-12
        self.assertAlmostEqual(abs(g - (z - 50) / (z + 50)), 0, places=12)

    def test_load_resistance(self):
        kit = dict(vnacal.IDEAL_KIT, load={"ohms": 75.0})
        self.assertAlmostEqual(standard_reflection("load", 1e9, kit), 0.2)


def terms_at(f):
    x = f / 1e9
    return (0.05 * cmath.exp(1j * x), 0.1 * cmath.exp(-2j * x), (0.9 - 0.1 * x) * cmath.exp(-3j * x))


def measured(g, freqs):
    return [distort(g, *terms_at(f)) for f in freqs]


class CalibrationSet(unittest.TestCase):
    def setUp(self):
        self.freqs = [1e8 + n * 1e7 for n in range(91)]  # 100 MHz to 1 GHz
        self.cal = Calibration("test", self.freqs, measured(1, self.freqs), measured(-1, self.freqs),
                               measured(0, self.freqs))

    def test_corrects_at_the_calibration_points(self):
        for g in DUTS:
            s11, s21 = self.cal.apply(self.freqs, measured(g, self.freqs))
            self.assertIsNone(s21)
            self.assertLess(max(abs(v - g) for v in s11), 1e-12)

    def test_interpolates_between_points(self):
        between = [1.05e8 + n * 1e7 for n in range(90)]
        self.assertTrue(self.cal.interpolates(between))
        self.assertFalse(self.cal.interpolates(self.freqs[10:20]))
        g = 0.3 + 0.2j
        s11, _ = self.cal.apply(between, measured(g, between))
        # Linear interpolation of smooth terms: small, not zero.
        self.assertLess(max(abs(v - g) for v in s11), 2e-3)

    def test_refuses_outside_its_range(self):
        with self.assertRaises(ValueError):
            self.cal.apply([5e7], [0j])
        with self.assertRaises(ValueError):
            self.cal.apply([1.1e9], [0j])
        self.assertTrue(self.cal.covers(2e8, 9e8))
        self.assertFalse(self.cal.covers(2e8, 1.1e9))

    def test_through_corrects_s21(self):
        def et(f):
            return 0.8 * cmath.exp(-4j * f / 1e9)

        def read21(t, g, f):  # one-path model: source match acts on the transmission too
            e00, e11, tracking = terms_at(f)
            return 1e-4 + et(f) * t / (1 - e11 * g)

        isolation = [read21(0, 0, f) for f in self.freqs]
        through = [read21(1, 0, f) for f in self.freqs]
        cal = Calibration("two", self.freqs, measured(1, self.freqs), measured(-1, self.freqs),
                          measured(0, self.freqs), through=through, isolation=isolation)
        g, t = 0.4 - 0.3j, 0.5 * cmath.exp(1j)
        s11, s21 = cal.apply(self.freqs, measured(g, self.freqs), [read21(t, g, f) for f in self.freqs])
        self.assertLess(max(abs(v - g) for v in s11), 1e-12)
        self.assertLess(max(abs(v - t) for v in s21), 1e-12)

    def test_saves_and_loads(self):
        again = Calibration.from_json(self.cal.to_json())
        self.assertEqual(again.name, "test")
        self.assertEqual(again.freqs, self.freqs)
        self.assertEqual(again.open, self.cal.open)
        self.assertIsNone(again.through)
        self.assertEqual(again.created, self.cal.created)

    def test_rejects_bad_input(self):
        with self.assertRaises(ValueError):
            Calibration("x", [2e8, 1e8], [1, 1], [1, 1], [1, 1])
        with self.assertRaises(ValueError):
            Calibration("x", [1e8, 2e8], [1], [1, 1], [1, 1])
        with self.assertRaises(ValueError):
            Calibration.from_json('{"format": "something else"}')


if __name__ == "__main__":
    unittest.main()
