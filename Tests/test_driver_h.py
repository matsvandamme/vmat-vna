"""vna.py with a NanoVNA-H (hugen79's firmware), against the stand-in in fake_device.FakeH."""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import vna
from fake_device import FakeD, FakeH


class DriverH(unittest.TestCase):
    def setUp(self):
        self.device = FakeH()
        self.addCleanup(self.device.close)

    def open(self):
        v = vna.NanoVNA(self.device.port)
        self.addCleanup(v.close)
        return v

    def test_identifies_the_h(self):
        v = self.open()
        self.assertEqual(v.identity, {"model": "NanoVNA-H", "firmware": "v0.2.3-2-g8ac9166",
                                      "build": "Oct 18 2019 - 16:10:54", "serial": ""})
        self.assertTrue(v.is_h)
        self.assertNotIn("SN", self.device.log, "it has no serial number command")
        self.assertEqual(v.sweep_range(), (500_000_000, 900_000_000, 101))
        self.assertEqual(v.battery_volts(), 3.469)
        self.assertEqual(v.device_calibration(), ["load", "open", "short"], "Es and Er are the open and short, worked out")
        self.assertEqual(v.limits["max_hz"], 1_500_000_000)

    def test_refuses_the_h4(self):
        self.device.board = "NanoVNA-H 4"
        with self.assertRaises(OSError):
            vna.NanoVNA(self.device.port)

    def test_corrected_sweep_is_scanned_then_read_back(self):
        self.device.connect(s11=0.2 + 0.1j, s21=0.5j)
        v = self.open()
        self.device.log.clear()
        sweep = v.sweep(800e6, 900e6, 101)
        self.assertEqual(self.device.log, ["scan 800000000 900000000 101", "frequencies", "data 0", "data 1"])
        self.assertEqual((len(sweep), sweep.freqs[0], sweep.freqs[1], sweep.freqs[-1]), (101, 800_000_000, 801_000_000, 900_000_000))
        self.assertLess(max(abs(g - (0.2 + 0.1j)) for g in sweep.s11), 1e-6)
        self.assertLess(max(abs(t - 0.5j) for t in sweep.s21), 1e-6)
        self.assertEqual(self.device.corrected_with, "slot 0")
        self.assertTrue(self.device.paused)
        self.assertTrue(sweep.touchstone().startswith("! VMAT VNA, NanoVNA-H\n"))

    def test_long_sweeps_are_stitched_from_101_point_scans(self):
        v = self.open()
        sweep = v.sweep(50e3, 1.5e9, 401)
        self.assertEqual(len(sweep), 401)
        scans = [c for c in self.device.log if c.startswith("scan ")]
        self.assertEqual(len(scans), 4)
        self.assertTrue(all(int(c.split()[3]) <= 101 for c in scans))
        steps = {b - a for a, b in zip(sweep.freqs, sweep.freqs[1:])}
        self.assertLessEqual(max(steps) - min(steps), 1, "no gaps, no repeats")
        self.assertEqual(sweep.freqs[-1], 1_500_000_000)

    def test_limits(self):
        v = self.open()
        with self.assertRaises(ValueError):
            v.sweep(1e9, 2e9, 101)
        with self.assertRaises(ValueError):
            v.scan(800_000_000, 900_000_000, 102)
        with self.assertRaises(ValueError):
            v.sweep(10e3, 900e6, 101)
        self.assertFalse(any(c.startswith("scan") for c in self.device.log), "nothing sent")

    def test_one_frequency(self):
        self.device.connect(s11=0.3 + 0j)
        g, _ = self.open().watch(868e6)
        self.assertLess(abs(g - 0.3), 1e-6)

    def test_raw_sweep_and_close(self):
        self.device.connect(s11=0.2 + 0.1j)
        v = self.open()
        raw = v.sweep(800e6, 1000e6, 201, raw=True)
        self.assertEqual(self.device.log.count("cal off"), 1, "off once for the whole sweep")
        self.assertTrue(raw.raw)
        self.assertGreater(max(abs(g - (0.2 + 0.1j)) for g in raw.s11), 0.05)
        self.assertNotIn("sweep 800000000 1000000000", " ".join(self.device.log), "its own sweep isn't touched")
        v.close()
        self.assertEqual(self.device.log[-2:], ["cal on", "resume"])
        self.assertTrue(self.device.applied)
        self.assertFalse(self.device.paused)
        self.assertEqual(self.device.home, (500_000_000, 900_000_000))

    def test_a_scan_cut_short_is_taken_again(self):
        self.device.connect(s11=0.5 + 0j)
        v = self.open()
        v.sweep(800e6, 900e6, 51)
        self.device.connect(s11=-0.5 + 0j)
        self.device.cut_short = 1
        self.device.log.clear()
        sweep = v.sweep(800e6, 900e6, 51)
        self.assertEqual(sum(c.startswith("scan ") for c in self.device.log), 2, "scanned again")
        self.assertLess(max(abs(g + 0.5) for g in sweep.s11), 1e-6, "the new readings, not the old")
        self.device.cut_short = 10
        with self.assertRaisesRegex(OSError, "jog switch"):
            v.sweep(800e6, 900e6, 51)

    def test_its_own_sweep_by_centre_and_span(self):
        self.device.home, self.device.centre_span = (788_000_000, 988_000_000), True
        v = self.open()
        self.assertEqual(v.sweep_range(), (788_000_000, 988_000_000, 101))
        self.assertTrue(self.device.centre_span, "only read, not changed")

    def test_close_leaves_an_untouched_h_alone(self):
        v = self.open()
        v.battery_volts()
        before = len(self.device.log)
        v.close()
        self.assertEqual(len(self.device.log), before)

    def test_a_raw_sweep_leaves_a_correction_that_was_off_off(self):
        self.device.applied = False
        self.device.status, self.device.made = set(), "none"
        v = self.open()
        v.sweep(800e6, 900e6, 51, raw=True)
        v.sweep(800e6, 900e6, 51)
        v.close()
        self.assertFalse(any(c in ("cal on", "cal off") for c in self.device.log))
        self.assertFalse(self.device.applied)

    def test_screenshot_is_320_by_240_high_byte_first(self):
        data = self.open().capture()
        self.assertEqual(data[16:24], (320).to_bytes(4, "big") + (240).to_bytes(4, "big"))
        # Magenta (0xF81F) in every pixel: its first row's first pixel after the filter byte.
        import zlib
        raw = zlib.decompress(data[data.index(b"IDAT") + 4:data.index(b"IEND") - 8])
        self.assertEqual(raw[1:4], bytes([255, 0, 255]))

    def test_no_update_over_usb(self):
        with self.assertRaises(vna.DeviceRefused):
            self.open().update(b"\x00" * 2048)
        self.assertFalse(any(c.startswith("update") for c in self.device.log))

    def test_own_calibration_goes_in_a_slot_before_anything_resumes(self):
        v = self.open()
        for k, (standard, g) in enumerate((("open", 1 + 0j), ("short", -1 + 0j), ("load", 0j), ("through", 0j))):
            self.device.connect(s11=g)
            sweep = v.device_calibration_step(standard, 100e6, 200e6, 101, first=k == 0)
            self.assertIsNone(self.device.corrected_with, "standards are scanned raw")
            self.assertEqual(len(sweep), 101)
        with self.assertRaises(ValueError):
            v.device_calibration_step("open", 100e6, 200e6, 51)
        with self.assertRaises(ValueError):
            v.finish_device_calibration(100e6, 200e6, 101)  # no slot
        with self.assertRaises(ValueError):
            v.finish_device_calibration(100e6, 200e6, 101, slot=5)
        self.device.log.clear()
        v.finish_device_calibration(100e6, 200e6, 101, slot=2)
        self.assertEqual(self.device.log[:3], ["sweep 100000000 200000000", "cal done", "sweep"])
        self.assertEqual(self.device.log[3:5], ["save 2", "resume"], "saved before it resumes")
        self.assertEqual(self.device.h_slots[2][2], "made here")
        self.assertEqual(self.device.h_slots[2][0], (100_000_000, 200_000_000))
        self.assertEqual(v.device_calibration(), ["load", "open", "short", "thru"])
        self.device.connect(s11=0.1j)
        v.sweep(120e6, 180e6, 51)
        self.assertEqual(self.device.corrected_with, "made here")

    def test_slots(self):
        v = self.open()
        v.sweep(800e6, 900e6, 11)
        self.device.log.clear()
        v.save(3)
        self.assertEqual(self.device.log, ["resume", "save 3"], "its own sweep first")
        (start, stop, points), changed = v.recall(0)
        self.assertEqual((start, stop, points), (500_000_000, 900_000_000, 101))
        self.assertFalse(self.device.paused)
        _, changed = v.recall(4)
        self.assertFalse(changed, "an empty slot changes nothing")
        for bad in (-1, 5):
            with self.assertRaises(ValueError):
                v.recall(bad)
            with self.assertRaises(ValueError):
                v.save(bad)


    def test_a_calibration_belongs_to_its_analyser(self):
        v = self.open()
        standards = iter([1 + 0j, -1 + 0j, 0j])

        def prompt(text):
            self.device.connect(s11=next(standards))

        cal = vna.measure_calibration(v, "h-bench", 50_000, 1_500_000_000, 201, prompt=prompt)
        self.assertEqual(cal.analyser, "NanoVNA-H")
        back = vna.Calibration.from_json(cal.to_json())
        self.assertEqual(back.analyser, "NanoVNA-H")
        self.device.connect(s11=0.25 - 0.1j)
        fixed = vna.corrected(v.sweep(800e6, 900e6, 51, raw=True), back)
        self.assertLess(max(abs(g - (0.25 - 0.1j)) for g in fixed.s11), 2e-3)
        # A set from the F V2 (older files name no analyser) doesn't correct the H's readings.
        import json
        old = json.loads(cal.to_json())
        del old["analyser"]
        f2 = vna.Calibration.from_json(json.dumps(old))
        self.assertEqual(f2.analyser, "NanoVNA-F_V2")
        with self.assertRaises(ValueError):
            vna.corrected(v.sweep(800e6, 900e6, 51, raw=True), f2)
        self.assertNotIn("analyser", json.loads(f2.to_json()), "an F V2's set is written as before")
        self.assertEqual(cal.firmware, "hugen79", "the H's firmware named")


class DriverDiSlord(unittest.TestCase):
    """The H with DiSlord's firmware, against fake_device.FakeD."""

    def setUp(self):
        self.device = FakeD()
        self.addCleanup(self.device.close)

    def open(self):
        v = vna.NanoVNA(self.device.port)
        self.addCleanup(v.close)
        return v

    def test_identifies_it(self):
        v = self.open()
        self.assertTrue(v.is_h and v.dislord)
        self.assertEqual(v.identity, {"model": "NanoVNA-H", "firmware": "1.2.46", "build": "Aug 19 2025 - 21:12:40", "serial": ""})
        self.assertEqual(v.sweep_range(), (500_000_000, 900_000_000, 101))

    def test_refuses_its_h4_build(self):
        self.device.board, self.device.lcd = "NanoVNA-H 4", "480x320"
        with self.assertRaises(OSError):
            vna.NanoVNA(self.device.port)

    def test_refuses_one_from_before_the_raw_scan(self):
        self.device.old = True
        with self.assertRaisesRegex(vna.DeviceRefused, "1.0.38"):
            vna.NanoVNA(self.device.port)

    def test_a_scan_is_one_command_without_its_delay(self):
        self.device.connect(s11=0.2 + 0.1j, s21=0.5j)
        v = self.open()
        self.device.log.clear()
        sweep = v.sweep(800e6, 900e6, 101)
        self.assertEqual(self.device.log, ["scan 800000000 900000000 101 55"])
        self.assertLess(max(abs(g - (0.2 + 0.1j)) for g in sweep.s11), 1e-6)
        self.assertLess(max(abs(t - 0.5j) for t in sweep.s21), 1e-6)
        self.assertEqual(self.device.corrected_with, "slot 0")

    def test_raw_leaves_its_correction_on(self):
        self.device.connect(s11=0.2 + 0.1j)
        v = self.open()
        self.device.log.clear()
        raw = v.sweep(800e6, 1000e6, 201, raw=True)
        self.assertTrue(all(c.endswith(" 63") for c in self.device.log if c.startswith("scan ")))
        self.assertFalse(any(c.startswith("cal") for c in self.device.log))
        self.assertLess(abs(raw.s11[0] - self.device.raw(800e6)[0]), 1e-6)

    def test_decimal_comma(self):
        self.device.commas = True
        self.device.connect(s11=0.25 - 0.1j)
        self.assertLess(abs(self.open().sweep(800e6, 900e6, 11).s11[5] - (0.25 - 0.1j)), 1e-6)

    def test_close_puts_its_point_count_back(self):
        v = self.open()
        v.sweep(800e6, 900e6, 51)
        self.assertEqual(self.device.points, 51)
        self.device.log.clear()
        v.close()
        self.assertEqual(self.device.log, ["sweep 0 0 101", "resume"])
        self.assertEqual((self.device.home, self.device.points, self.device.paused), ((500_000_000, 900_000_000), 101, False))
        self.assertTrue(self.device.centre_span, "its screen still shows centre and span")

    def test_close_after_a_step_puts_its_range_back(self):
        v = self.open()
        v.device_calibration_step("open", 100e6, 200e6, 101, first=True)
        self.device.log.clear()
        v.close()
        self.assertEqual(self.device.log, ["sweep 500000000 900000000 101", "resume"])

    def test_own_calibration_measured_over_the_range(self):
        v = self.open()
        for k, standard in enumerate(("open", "short", "load", "isolation", "through")):
            v.device_calibration_step(standard, 100e6, 200e6, 101, first=k == 0)
        self.assertEqual(self.device.steps_at, [(100_000_000, 200_000_000, 101)] * 5)
        self.assertIn("cal isoln", self.device.log)
        self.device.log.clear()
        self.device.log.clear()
        v.finish_device_calibration(100e6, 200e6, 101, slot=2)
        self.assertEqual(self.device.log[:2], ["sweep 100000000 200000000 101", "cal done"])
        self.assertIn("save 2", self.device.log)
        self.assertEqual(self.device.h_slots[2][0], (100_000_000, 200_000_000, 101))
        self.assertEqual(self.device.h_slots[2][2], "made here")
        self.assertEqual(v.device_calibration(), ["load", "open", "short", "thru", "isoln"])
        v.sweep(120e6, 180e6, 51)
        self.assertEqual(self.device.corrected_with, "made here")

    def test_a_calibration_belongs_to_its_firmware(self):
        v = self.open()
        standards = iter([1 + 0j, -1 + 0j, 0j])
        cal = vna.measure_calibration(v, "d-bench", 400e6, 1e9, 101, prompt=lambda text: self.device.connect(s11=next(standards)))
        self.assertEqual((cal.analyser, cal.firmware), ("NanoVNA-H", "DiSlord"))
        back = vna.Calibration.from_json(cal.to_json())
        self.assertEqual(back.firmware, "DiSlord")
        vna.corrected(v.sweep(500e6, 900e6, 51, raw=True), back)  # taken
        import json
        old = json.loads(cal.to_json())
        del old["firmware"]  # an H set from before the firmware was kept: hugen79's
        with self.assertRaisesRegex(ValueError, "hugen79's firmware"):
            vna.corrected(v.sweep(500e6, 900e6, 51, raw=True), vna.Calibration.from_json(json.dumps(old)))

    def test_an_empty_slot_changes_nothing(self):
        v = self.open()
        _, changed = v.recall(4)
        self.assertFalse(changed)
        (start, stop, points), changed = v.recall(0)
        self.assertEqual((start, stop, points), (500_000_000, 900_000_000, 101))


class UsbNames(unittest.TestCase):
    def test_usb_model(self):
        ids = {"idVendor": str(0x0483), "idProduct": str(0x5740)}
        self.assertEqual(vna.usb_model({**ids, "USB Vendor Name": "SYSJOINT", "USB Product Name": "NanoVnaPro Virtual ComPort"}), vna.MODEL)
        self.assertEqual(vna.usb_model({**ids, "USB Vendor Name": "STMicroelectronics",
                                        "USB Product Name": "ChibiOS/RT Virtual COM Port"}), vna.MODEL_H)
        self.assertEqual(vna.usb_model({**ids, "USB Product Name": "NanoVNA-H"}), vna.MODEL_H)
        self.assertIsNone(vna.usb_model({**ids, "USB Vendor Name": "STMicroelectronics", "USB Product Name": "STM32 Virtual ComPort"}))
        self.assertIsNone(vna.usb_model({"idVendor": "4617", "idProduct": "1", "USB Product Name": "ChibiOS/RT Virtual COM Port"}))

    def test_segments_for_the_h(self):
        plan = vna.segments(50_000, 1_500_000_000, 401, 1_500_000_000, 101)
        self.assertEqual(sum(n for _, _, n in plan), 401)
        self.assertTrue(all(n <= 101 for _, _, n in plan))
        with self.assertRaises(ValueError):
            vna.segments(50_000, 2_000_000_000, 101, 1_500_000_000, 101)


if __name__ == "__main__":
    unittest.main()
