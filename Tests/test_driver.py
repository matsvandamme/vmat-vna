import cmath
import contextlib
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import vna
from fake_device import FakeDevice


class Driver(unittest.TestCase):
    def setUp(self):
        self.device = FakeDevice()
        self.addCleanup(self.device.close)

    def open(self):
        v = vna.NanoVNA(self.device.port)
        self.addCleanup(v.close)
        return v

    def test_identifies_the_device(self):
        v = self.open()
        self.assertEqual(v.identity["model"], "NanoVNA-F_V2")
        self.assertEqual(v.identity["firmware"], "0.6.0")
        self.assertEqual(v.identity["serial"], "573638384510488E")
        self.assertEqual(v.sweep_range(), (700_000_000, 1_000_000_000, 101))
        self.assertEqual(v.battery_volts(), 3.73)
        self.assertEqual(v.device_calibration(), ["load", "open", "short"])

    def test_point_averaging_is_refused_on_the_stock_firmware(self):
        v = self.open()
        self.assertIsNone(v.open_firmware_image)
        with self.assertRaises(vna.DeviceRefused):
            v.set_point_averaging(4)

    def test_refuses_another_model(self):
        self.device.model = "NanoVNA-H"
        with self.assertRaises(OSError):
            vna.NanoVNA(self.device.port)

    def test_calibrated_sweep(self):
        self.device.connect(s11=0.2 + 0.1j)
        sweep = self.open().sweep(800e6, 900e6, 51)
        self.assertEqual(len(sweep), 51)
        self.assertEqual(sweep.freqs[0], 800_000_000)
        self.assertEqual(sweep.freqs[-1], 900_000_000)
        self.assertFalse(sweep.raw)
        self.assertFalse(sweep.outside_device_cal)
        self.assertAlmostEqual(abs(sweep.s11[25] - (0.2 + 0.1j)), 0, places=6)

    def test_long_sweeps_are_stitched_without_gaps_or_repeats(self):
        sweep = self.open().sweep(700e6, 1000e6, 1001)
        self.assertEqual(len(sweep), 1001)
        self.assertEqual(sweep.freqs, sorted(set(sweep.freqs)))
        steps = {b - a for a, b in zip(sweep.freqs, sweep.freqs[1:])}
        self.assertEqual(steps, {300_000})
        scans = [c for c in self.device.log if c.startswith("scan")]
        self.assertEqual(len(scans), 5)
        for scan in scans:
            self.assertLessEqual(int(scan.split()[3]), vna.SEGMENT_POINTS)

    def test_zeros_mean_outside_the_device_calibration(self):
        sweep = self.open().sweep(2e9, 3e9, 21)
        self.assertTrue(sweep.outside_device_cal)

    def test_raw_sweep_switches_correction_off_after_setting_the_range(self):
        self.device.connect(s11=0.2 + 0.1j)
        v = self.open()
        sweep = v.sweep(2e9, 3e9, 21, raw=True)
        self.assertTrue(sweep.raw)
        self.assertFalse(sweep.outside_device_cal)
        expected = self.device.raw(2_000_000_000)[0]
        self.assertAlmostEqual(abs(sweep.s11[0] - expected), 0, places=5)
        log = self.device.log
        i = log.index("sweep 2000000000 3000000000 21")
        self.assertEqual(log[i + 1], "cal off")
        self.assertTrue(log[i + 2].startswith("scan 2000000000 3000000000 21"))

    def test_calibrated_sweep_after_a_raw_one_on_the_same_range(self):
        # The range doesn't change, so the device would leave its correction off.
        self.device.connect(s11=0.2 + 0.1j)
        v = self.open()
        v.sweep(800e6, 900e6, 51, raw=True)
        sweep = v.sweep(800e6, 900e6, 51)
        self.assertFalse(sweep.raw)
        self.assertAlmostEqual(abs(sweep.s11[25] - (0.2 + 0.1j)), 0, places=6)

    def test_close_puts_the_device_back(self):
        v = self.open()
        v.sweep(2e9, 3e9, 21, raw=True)
        self.assertFalse(self.device.correction)
        v.close()
        self.assertTrue(self.device.correction)
        self.assertEqual(self.device.sweep, (700_000_000, 1_000_000_000, 101))
        self.assertEqual(self.device.log[-2:], ["sweep 700000000 1000000000 101", "cal on"])

    def test_close_leaves_an_untouched_device_alone(self):
        v = self.open()
        v.battery_volts()
        before = len(self.device.log)
        v.close()
        self.assertEqual(len(self.device.log), before)

    def test_point_limits(self):
        v = self.open()
        with self.assertRaises(ValueError):
            v.sweep(800e6, 900e6, 5)
        with self.assertRaises(ValueError):
            v.scan(800_000_000, 900_000_000, 302)
        with self.assertRaises(ValueError):
            v.sweep(10e3, 900e6, 101)
        with self.assertRaises(ValueError):
            v.sweep(900e6, 800e6, 101)

    def test_calibrating_through_the_driver_recovers_the_true_reflection(self):
        v = self.open()
        standards = iter([1 + 0j, -1 + 0j, 0j])

        def prompt(text):
            self.device.connect(s11=next(standards))

        cal = vna.measure_calibration(v, "bench", 50_000, 3_000_000_000, 301, prompt=prompt)
        self.assertIsNone(cal.firmware, "the F V2's firmwares read alike: none named")
        self.assertNotIn('"firmware"', cal.to_json(), "an F V2's set is written as before")
        self.assertEqual(len(cal.freqs), 301)

        def antenna(f):  # a resonance near 868 MHz
            return 0.6 * cmath.exp(1j * (f - 868e6) / 20e6) * (1 - cmath.exp(-((f - 868e6) / 30e6) ** 2))

        self.device.connect(s11=antenna)
        raw = v.sweep(800e6, 950e6, 151, raw=True)
        fixed = vna.corrected(raw, cal)
        worst = max(abs(g - antenna(f)) for f, g in zip(fixed.freqs, fixed.s11))
        # The fake prints six decimals and the calibration is interpolated between its points.
        self.assertLess(worst, 2e-3)
        uncorrected = max(abs(g - antenna(f)) for f, g in zip(raw.freqs, raw.s11))
        self.assertGreater(uncorrected, 0.1)

    def test_through_calibration_recovers_s21(self):
        v = self.open()
        steps = iter([dict(s11=1 + 0j), dict(s11=-1 + 0j), dict(s11=0j),
                      dict(s11=0j, s21=0j), dict(s11=0j, s21=1 + 0j)])

        def prompt(text):
            self.device.connect(**next(steps))

        cal = vna.measure_calibration(v, "two", 500_000_000, 1_500_000_000, 201, through=True, prompt=prompt)
        self.assertTrue(cal.has_through)
        self.device.connect(s11=0.3 - 0.2j, s21=0.5j)
        fixed = vna.corrected(v.sweep(500e6, 1500e6, 201, raw=True), cal)
        self.assertLess(max(abs(t - 0.5j) for t in fixed.s21), 1e-3)
        self.assertLess(max(abs(g - (0.3 - 0.2j)) for g in fixed.s11), 1e-3)

    def test_screenshot_is_a_png_of_the_screen(self):
        data = self.open().capture()
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
        self.assertEqual(data[16:24], (800).to_bytes(4, "big") + (480).to_bytes(4, "big"))


    def test_device_calibration_steps(self):
        v = self.open()
        self.device.connect(s11=1 + 0j)
        sweep = v.device_calibration_step("open", 400e6, 500e6, 51, first=True)
        self.assertEqual(len(sweep), 51)
        self.assertIn("cal reset", self.device.log)
        self.assertEqual(self.device.log[-1], "cal open", "the step comes after the scan it copies")
        copied = [a for a, _ in self.device.arrays["open"]]
        self.assertLess(max(abs(a - b) for a, b in zip(copied, sweep.s11)), 1e-6, "the scan is what was copied")
        for standard, g in (("short", -1 + 0j), ("load", 0j), ("through", 0j)):
            self.device.connect(s11=g)
            v.device_calibration_step(standard, 400e6, 500e6, 51)
        self.assertEqual(self.device.taken, ["load", "open", "short", "thru"])
        self.assertEqual(self.device.log.count("cal reset"), 1, "only the first step empties the old calibration")
        with self.assertRaises(vna.DeviceRefused):  # the stock firmware has no isolation step
            v.device_calibration_step("isolation", 400e6, 500e6, 51)
        with self.assertRaises(ValueError):
            v.device_calibration_step("open", 400e6, 500e6, 401)
        v.finish_device_calibration(400e6, 500e6, 51, slot=5)
        self.assertEqual(self.device.cal_range, (400_000_000, 500_000_000))
        self.assertTrue(self.device.correction)
        self.assertIn(5, self.device.slots)
        v.close()
        self.assertEqual(self.device.sweep, (400_000_000, 500_000_000, 51), "left on the calibrated range")

    def test_slots(self):
        v = self.open()
        (start, stop, points), changed = v.recall(0)
        self.assertTrue(changed)
        self.assertEqual((start, stop, points), (100_000_000, 200_000_000, 101))
        _, changed = v.recall(4)
        self.assertFalse(changed, "an empty slot changes nothing")
        v.save(4)
        self.assertEqual(self.device.log[-1], "save 4")
        for bad in (-1, 7, "1"):
            with self.assertRaises(ValueError):
                v.recall(bad)
            with self.assertRaises(ValueError):
                v.save(bad)
        self.assertFalse(any(c.startswith(("recall 7", "save 7", "recall -1")) for c in self.device.log))
        v.close()
        self.assertEqual(self.device.sweep, (100_000_000, 200_000_000, 101), "left where the recalled slot put it")

    def with_files(self, connect=True):
        """The open firmware 0.5.3 with two saved sweeps, one whose bytes hold the prompt's, and a
        file it didn't write."""
        self.device.firmware = "open-0.5.3-i5"
        sweep = b"! VMAT VNA\r\n# HZ S RI R 50\r\n868000000 0.1 0.2\r\n"
        self.device.files = {"SWEEP001.S1P": sweep, "SWEEP002.S2P": b"ch> " + bytes(range(256)) + b"ch> \r\nch> ",
                             "SYSTEM.CFG": b"x" * 10}
        return self.open() if connect else None

    def test_files_on_the_analysers_drive(self):
        v = self.with_files()
        self.assertTrue(v.has_files)
        files, free = v.list_files()
        self.assertEqual(files, [(name, len(data)) for name, data in self.device.files.items()])
        self.assertEqual(free, 200_000)
        for name, size in files:
            self.assertEqual(v.read_file(name, size), self.device.files[name], "every byte, the prompt's among them")
        self.assertEqual(v.battery_volts(), 3.73, "the next command finds its prompt")

    def test_deleting_a_file(self):
        v = self.with_files()
        v.delete_file("sweep001.s1p")
        self.assertEqual(self.device.log[-1], "file delete sweep001.s1p")
        self.assertNotIn("SWEEP001.S1P", self.device.files)
        with self.assertRaisesRegex(vna.DeviceRefused, "didn't write"):
            v.delete_file("SYSTEM.CFG")
        with self.assertRaisesRegex(vna.DeviceRefused, "no such file"):
            v.delete_file("SWEEP001.S1P")

    def test_reading_a_file_that_is_gone(self):
        v = self.with_files()
        for size in (400, 5, 0):  # the refusal longer than the file would have been, too
            with self.assertRaisesRegex(vna.DeviceRefused, "no such file"):
                v.read_file("SWEEP009.S1P", size)
            self.assertEqual(v.battery_volts(), 3.73)
        self.device.files["EMPTY.TXT"] = b""
        self.assertEqual(v.read_file("EMPTY.TXT", 0), b"")

    def test_a_name_is_one_word(self):
        v = self.with_files()
        for bad in ("", "SWEEP001.S1P\rrestart", "TWO WORDS", "LONGERTHAN8.S1P"):
            with self.assertRaises(ValueError):
                v.read_file(bad, 10)
            with self.assertRaises(ValueError):
                v.delete_file(bad)
        self.assertFalse(any(c.startswith(("file", "restart")) for c in self.device.log))

    def test_files_are_refused_without_the_firmware_for_them(self):
        for firmware in ("0.6.0", "open-0.5.2-i5", "open-0.5.3-i4"):
            self.device.firmware = firmware
            v = self.open()
            self.assertFalse(v.has_files, firmware)
            for call in (v.list_files, lambda: v.read_file("SWEEP001.S1P", 51), lambda: v.delete_file("SWEEP001.S1P")):
                with self.assertRaisesRegex(vna.DeviceRefused, "0.5.3"):
                    call()
            v.close()
        self.assertFalse(any(c.startswith("file") for c in self.device.log), "nothing is asked of a firmware without files")

    def test_files_from_the_command_line(self):
        self.with_files(connect=False)  # the command line opens the port itself
        os.environ["VNA_PORT"] = self.device.port  # never through an app that may be running
        self.addCleanup(os.environ.pop, "VNA_PORT")
        here = os.getcwd()
        with tempfile.TemporaryDirectory() as d:
            os.chdir(d)
            self.addCleanup(os.chdir, here)
            self.enterContext(contextlib.redirect_stdout(io.StringIO()))
            self.assertEqual(vna.main(["files"]), 0)
            self.assertEqual(vna.main(["get", "sweep002.s2p"]), 0)
            with open("sweep002.s2p", "rb") as f:
                self.assertEqual(f.read(), self.device.files["SWEEP002.S2P"])
            self.assertEqual(vna.main(["get", "SWEEP001.S1P", "-o", "antenna.s1p"]), 0)
            self.assertTrue(os.path.exists("antenna.s1p"))
            self.assertEqual(vna.main(["delete", "SWEEP001.S1P"]), 0)
            self.assertNotIn("SWEEP001.S1P", self.device.files)
            with self.assertRaises(SystemExit):
                vna.main(["get", "SWEEP001.S1P"])


class Helpers(unittest.TestCase):
    def test_parse_hz(self):
        self.assertEqual(vna.parse_hz("868M"), 868_000_000)
        self.assertEqual(vna.parse_hz("2.4G"), 2_400_000_000)
        self.assertEqual(vna.parse_hz("50k"), 50_000)
        self.assertEqual(vna.parse_hz("433920000"), 433_920_000)
        self.assertEqual(vna.parse_hz("0.5m"), 500_000)

    def test_segments(self):
        self.assertEqual(vna.segments(1_000_000, 2_000_000, 101), [(1_000_000, 2_000_000, 101)])
        plan = vna.segments(100_000_000, 200_000_000, 401)
        self.assertEqual(sum(n for _, _, n in plan), 401)
        self.assertEqual(plan[0][0], 100_000_000)
        self.assertEqual(plan[-1][1], 200_000_000)
        for (_, stop, _), (start, _, _) in zip(plan, plan[1:]):
            self.assertEqual(start - stop, 250_000)  # the next segment starts one step on
        for _, _, n in plan:
            self.assertTrue(vna.MIN_POINTS <= n <= vna.SEGMENT_POINTS)

    def test_derived_values(self):
        self.assertAlmostEqual(vna.swr(0.2), 1.5)
        self.assertAlmostEqual(vna.return_loss_db(0.1), 20)
        self.assertAlmostEqual(vna.impedance(0j), 50)
        self.assertAlmostEqual(vna.impedance(1 / 3), 100)

    def test_touchstone_round_trip(self):
        sweep = vna.Sweep([1e6, 2e6], [0.1 + 0.2j, -0.3j], [0.5 + 0j, 0.25j])
        for ports in (1, 2):
            again = vna.read_touchstone(sweep.touchstone(ports))
            self.assertEqual(again.freqs, sweep.freqs)
            self.assertEqual(again.s11, sweep.s11)
            self.assertEqual(again.s21, sweep.s21 if ports == 2 else [0j, 0j])

    def test_reads_other_touchstone_formats(self):
        sweep = vna.read_touchstone("! comment\n# MHz S MA R 50\n868 0.5 90\n")
        self.assertEqual(sweep.freqs, [868e6])
        self.assertAlmostEqual(abs(sweep.s11[0] - 0.5j), 0)
        sweep = vna.read_touchstone("# GHz S DB R 50\n1 -20 180\n")
        self.assertAlmostEqual(abs(sweep.s11[0] + 0.1), 0)

    def test_calibration_files(self):
        with tempfile.TemporaryDirectory() as d:
            os.environ["VNA_DATA_DIR"] = d
            self.addCleanup(os.environ.pop, "VNA_DATA_DIR")
            cal = vna.Calibration("bench", [1e6, 2e6], [1, 1], [-1, -1], [0, 0])
            path = vna.save_calibration(cal)
            self.assertTrue(path.startswith(d))
            self.assertEqual(vna.list_calibrations(), ["bench"])
            self.assertEqual(vna.load_calibration("bench").freqs, [1e6, 2e6])
            with self.assertRaises(ValueError):
                vna.load_calibration("missing")
            with self.assertRaises(ValueError):
                vna.calibration_path("../etc")


if __name__ == "__main__":
    unittest.main()
