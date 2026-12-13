"""The firmware's shell, compiled for the Mac with a simulated receiver and served on a
pseudo-terminal (tests/host_shell.c): its framing is checked against what the stock firmware does
(docs/device-protocol.md), and vna.py's driver is run against it.

    python3 tests/test_shell.py path/to/host_shell path/to/host_shell_image1 path/to/host_shell_image3 path/to/host_shell_image4
"""
import os
import re
import select
import signal
import threading
import subprocess
import sys
import termios
import time
import tty
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, ROOT)
import vna  # noqa: E402

SERVER = None
SERVER_1 = None
SERVER_3 = None
SERVER_4 = None
SERVER_5 = None
SCREENSHOT = None  # where Image5 leaves its picture of the sweep screen
PROMPT = b"ch> "


class Shell(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.proc = subprocess.Popen([SERVER], stdout=subprocess.PIPE, text=True)
        cls.port = cls.proc.stdout.readline().strip()

    @classmethod
    def tearDownClass(cls):
        cls.proc.kill()
        cls.proc.wait()
        cls.proc.stdout.close()

    def setUp(self):
        self.fd = os.open(self.port, os.O_RDWR | os.O_NOCTTY)
        tty.setraw(self.fd)
        self.addCleanup(os.close, self.fd)

    def talk(self, text, timeout=5):
        os.write(self.fd, text.encode())
        buf = b""
        end = time.monotonic() + timeout
        while not buf.endswith(PROMPT):
            left = end - time.monotonic()
            self.assertGreater(left, 0, f"no prompt after {text!r}: {buf!r}")
            if select.select([self.fd], [], [], left)[0]:
                buf += os.read(self.fd, 65536)
        return buf

    def test_framing(self):
        self.assertEqual(self.talk("\r"), b"\r\nch> ", "an empty line: a new prompt")
        self.assertEqual(self.talk("version\r"), b"version\r\nopen-0.5.10-i2\r\nch> ", "echo, reply, CR LF, prompt")
        self.assertEqual(self.talk("bogus\r"), b"bogus\r\nbogus?\r\nch> ")
        self.assertEqual(self.talk("versx\bion\r"), b"versx\b \bion\r\nopen-0.5.10-i2\r\nch> ", "backspace")

    def test_a_ctrl_c_stops_a_scan(self):
        # Each point takes 20 ms: 301 points would take six seconds.
        self.talk("dut slow 20000\r")
        self.addCleanup(self.talk, "dut slow 0\r")
        os.write(self.fd, b"scan 800000000 900000000 301 7\r")
        # The stop once some points are out (counted, not timed: a slow machine makes fewer in a
        # given time).
        first, end = b"", time.monotonic() + 10
        while first.count(b"\r\n") < 8 and time.monotonic() < end:
            if select.select([self.fd], [], [], 1)[0]:
                first += os.read(self.fd, 65536)
        began = time.monotonic()
        reply = first + self.talk("\x03", timeout=4)
        # Well under the six seconds of the whole scan; a slow shared machine (GitHub's) needs the margin.
        self.assertLess(time.monotonic() - began, 2, "stopped within a few points")
        lines = reply.decode().split("\r\n")
        self.assertEqual(lines[-2:], ["scan: stopped", "ch> "])
        points = [l for l in lines if len(l.split()) == 5 and not l.startswith("scan")]
        self.assertTrue(5 < len(points) < 301, f"{len(points)} points before the stop")
        # A Ctrl-C at the prompt, or inside a line, changes nothing.
        self.talk("dut slow 0\r")
        self.assertTrue(self.talk("\x03ver\x03sion\r").endswith(b"version\r\nopen-0.5.10-i2\r\nch> "))
        reply = self.talk("scan 800000000 900000000 11 7\r")
        self.assertEqual(len([l for l in reply.decode().split("\r\n") if len(l.split()) == 5 and not l.startswith("scan")]), 11,
                         "the next scan is whole")

    def test_info_keeps_the_stock_layout(self):
        lines = self.talk("info\r").decode().split("\r\n")
        self.assertEqual(lines[1], "Model:        NanoVNA-F_V2")
        self.assertTrue(lines[2].startswith("Frequency:"))
        self.assertTrue(any(l.startswith("Firmware:     VMAT open firmware, image 2") for l in lines))

    def test_scan_lines(self):
        reply = self.talk("scan 800000000 900000000 11 7\r").decode()
        lines = reply.split("\r\n")[1:-1]
        self.assertEqual(len(lines), 11)
        pattern = re.compile(r"^\d+ (-?\d+\.\d{6} ){4}$")
        for line in lines:
            self.assertRegex(line, pattern, "frequency, S11 and S21 with six decimals, and a trailing space")
        self.assertEqual(lines[0].split()[0], "800000000")
        self.assertEqual(lines[-1].split()[0], "900000000")
        only_s11 = self.talk("scan 800000000 900000000 11 2\r").decode().split("\r\n")[1:-1]
        self.assertRegex(only_s11[0], r"^-?\d+\.\d{6} -?\d+\.\d{6} $")
        self.assertEqual(self.talk("scan 800000000 900000000 11\r"), b"scan 800000000 900000000 11\r\nch> ",
                         "without an output mask nothing is printed")

    def test_limits_and_usage(self):
        self.assertIn(b"sweep points exceeds range", self.talk("scan 800000000 900000000 5 7\r"))
        self.assertIn(b"sweep points exceeds range", self.talk("scan 800000000 900000000 302 7\r"))
        self.assertIn(b"usage: scan", self.talk("scan 10 20 11 7\r"), "below 50 kHz")
        self.assertIn(b"usage: scan", self.talk("scan 800M 900M\r"), "numbers only")
        self.assertEqual(self.talk("cal off\r"), b"cal off\r\nch> ", "cal is taken, and does nothing")
        self.assertEqual(self.talk("cal\r"), b"cal\r\nch> ", "nothing calibrated")
        self.assertIn(b"usage: cal", self.talk("cal bogus\r"))

    def test_sweep_setting(self):
        self.talk("sweep 100000000 200000000 51\r")
        self.assertIn(b"100000000 200000000 51\r\n", self.talk("sweep\r"))
        freqs = self.talk("frequencies\r").decode().split("\r\n")[1:-1]
        self.assertEqual(len(freqs), 51)
        self.assertEqual(freqs[1], "102000000")

    def test_ratios(self):
        reply = self.talk("ratios 868000000\r").decode()
        self.assertIn("A1/A2", reply)
        s11 = re.search(r"S11\s+(-?[\d.]+) (-?[\d.]+)", reply)
        self.assertAlmostEqual(float(s11.group(1)), -4 / 96, places=5, msg="46 ohm at resonance")
        self.assertAlmostEqual(float(s11.group(2)), 0, places=5)


class Driver(unittest.TestCase):
    """vna.py's NanoVNA class against the firmware's shell."""

    def setUp(self):
        self.proc = subprocess.Popen([SERVER], stdout=subprocess.PIPE, text=True)
        port = self.proc.stdout.readline().strip()
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.proc.wait)
        self.addCleanup(self.proc.kill)
        self.vna = vna.NanoVNA(port)
        self.addCleanup(self.vna.close)

    def test_identity(self):
        self.assertEqual(self.vna.identity["model"], "NanoVNA-F_V2")
        self.assertEqual(self.vna.identity["firmware"], "open-0.5.10-i2")
        self.assertEqual(len(self.vna.identity["serial"]), 24)
        self.assertEqual(self.vna.battery_volts(), 3.91)
        self.assertEqual(self.vna.device_calibration(), [])

    def test_ctrl_c_stops_the_analyser_too(self):
        # A Ctrl-C (SIGINT) during a slow scan: vna.py stops the analyser and reads to its prompt,
        # so the next command finds the shell ready.
        self.vna.command("dut slow 20000")
        threading.Timer(0.3, lambda: os.kill(os.getpid(), signal.SIGINT)).start()
        began = time.monotonic()
        with self.assertRaises(KeyboardInterrupt):
            self.vna.command("scan 800000000 900000000 301 7", timeout=20)
        self.assertLess(time.monotonic() - began, 3, "the scan stopped, rather than running six seconds")
        self.vna.command("dut slow 0")
        self.assertEqual(self.vna.command("version"), ["open-0.5.10-i2"], "the shell is in step afterwards")
        self.assertTrue(self.vna.can_stop_scan)

    def test_sweep(self):
        sweep = self.vna.sweep(800e6, 940e6, 141)
        self.assertEqual(len(sweep), 141)
        self.assertEqual(sweep.freqs[0], 800_000_000)
        self.assertEqual(sweep.freqs[-1], 940_000_000)
        best = min(range(len(sweep)), key=lambda i: abs(sweep.s11[i]))
        self.assertEqual(sweep.freqs[best], 868_000_000)
        self.assertAlmostEqual(sweep.swr()[best], 50 / 46, places=3)
        self.assertAlmostEqual(abs(sweep.s21[best]), 0.5, places=5)
        # A long sweep, stitched from several scans.
        long = self.vna.sweep(800e6, 940e6, 401)
        self.assertEqual(len(long), 401)
        self.assertEqual(len(set(long.freqs)), 401)
        raw = self.vna.sweep(800e6, 940e6, 51, raw=True)
        self.assertEqual(len(raw), 51)


class Image1(unittest.TestCase):
    """Image 1 measures nothing, but answers enough for `vna.py id` to work."""

    def test_identity_through_the_driver(self):
        proc = subprocess.Popen([SERVER_1], stdout=subprocess.PIPE, text=True)
        port = proc.stdout.readline().strip()
        try:
            with vna.NanoVNA(port) as v:
                self.assertEqual(v.identity["model"], "NanoVNA-F_V2")
                self.assertEqual(v.identity["firmware"], "open-0.5.10-i1")
                self.assertEqual(v.sweep_range(), (50000, 900000000, 101))
                self.assertEqual(v.device_calibration(), [])
                self.assertIn("scan?", " ".join(v.command("scan 1000000 2000000 11 7")), "no measuring in image 1")
                self.assertEqual(v.open_firmware_image, 1)
                with self.assertRaises(vna.DeviceRefused):
                    v.set_point_averaging(4)
        finally:
            proc.kill()
            proc.wait()
            proc.stdout.close()


class Image3(unittest.TestCase):
    """Image 3: sweeps with data arrays and a calibration in RAM, driven the way vna.py and
    VMAT VNA drive the stock firmware's own calibration (Device.swift, vna.py)."""

    START, STOP, POINTS = 800_000_000, 940_000_000, 141
    IMAGE = 3

    def setUp(self):
        self.proc = subprocess.Popen([{3: SERVER_3, 4: SERVER_4, 5: SERVER_5}[self.IMAGE]], stdout=subprocess.PIPE, text=True)
        port = self.proc.stdout.readline().strip()
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.proc.wait)
        self.addCleanup(self.proc.kill)
        self.vna = vna.NanoVNA(port)
        self.addCleanup(self.vna.close)
        # The simulated analyser has known error terms: raw readings are not the device's own.
        self.vna.command("dut errors on")

    def calibrate(self, through=True, isolation=True, start=START, stop=STOP, points=POINTS):
        steps = ["open", "short", "load"] + (["through"] if through else [])
        for n, standard in enumerate(steps):
            self.vna.command("dut " + ("thru" if standard == "through" else standard))
            self.vna.device_calibration_step(standard, start, stop, points, first=n == 0)
        if through and isolation:
            # Not a step the stock firmware has (so not one the app sends): image 3 takes it.
            self.vna.command("dut load")
            self.vna.command("cal isoln")
        self.vna.finish_device_calibration(start, stop, points)
        self.vna.command("dut antenna")

    @staticmethod
    def truth(f):
        f0 = 868e6
        z = complex(46, 46 * 14 * (f / f0 - f0 / f))
        return (z - 50) / (z + 50), 0.5

    def assertNear(self, sweep, tolerance, what):
        for f, s11, s21 in zip(sweep.freqs, sweep.s11, sweep.s21):
            g, t = self.truth(f)
            self.assertLess(abs(s11 - g), tolerance, f"{what}: S11 at {f}")
            self.assertLess(abs(s21 - t), tolerance, f"{what}: S21 at {f}")

    def test_identity(self):
        self.assertEqual(self.vna.identity["firmware"], f"open-0.5.10-i{self.IMAGE}")
        self.assertEqual(self.vna.device_calibration(), [])

    def test_calibration_takes_out_the_error_terms(self):
        raw = self.vna.sweep(self.START, self.STOP, self.POINTS, raw=True)
        g, _ = self.truth(868e6)
        i = raw.freqs.index(868_000_000)
        self.assertGreater(abs(raw.s11[i] - g), 0.1, "raw readings carry the error terms")
        self.calibrate()
        self.assertEqual(sorted(self.vna.device_calibration()), ["isoln", "load", "open", "short", "thru"])
        self.assertIn("cal'ed", " ".join(self.vna.command("cal")))
        # On the calibration's own points.
        self.assertNear(self.vna.sweep(self.START, self.STOP, self.POINTS), 1e-4, "calibrated points")
        # Between them: the error terms are interpolated.
        self.assertNear(self.vna.sweep(self.START, self.STOP, 51), 2e-3, "interpolated points")
        self.assertNear(self.vna.sweep(830e6, 900e6, 101), 2e-3, "a narrower range inside")

    def test_the_apps_steps_without_isolation(self):
        # Exactly what VMAT VNA and vna.py send: no isolation, so port 2's leak (0.002) stays in S21.
        self.calibrate(isolation=False)
        self.assertEqual(sorted(self.vna.device_calibration()), ["load", "open", "short", "thru"])
        self.assertNear(self.vna.sweep(self.START, self.STOP, self.POINTS), 5e-3, "without isolation")

    def test_raw_mask_and_correction_switching(self):
        self.calibrate()
        corrected = self.vna.command(f"scan 868000000 868000000 11 7")[0].split()
        raw = self.vna.command(f"scan 868000000 868000000 11 23")[0].split()
        g, _ = self.truth(868e6)
        self.assertAlmostEqual(complex(float(corrected[1]), float(corrected[2])), g, places=3)
        self.assertGreater(abs(complex(float(raw[1]), float(raw[2])) - g), 0.1, "mask bit 16: raw")
        self.vna.command("cal off")
        off = self.vna.command(f"scan 868000000 868000000 11 7")[0].split()
        self.assertEqual(off, raw, "cal off: raw, the same scan stays raw")
        # A change of range or points switches the correction back on, as in the stock firmware.
        self.vna.command("sweep 850000000 890000000 41")
        back = self.vna.command(f"scan 868000000 868000000 11 7")[0].split()
        self.assertEqual(back, corrected)

    def test_outside_the_calibration_is_zero(self):
        self.calibrate(through=False)
        sweep = self.vna.sweep(700e6, 750e6, 11)
        self.assertTrue(all(v == 0 for v in sweep.s11 + sweep.s21), "zeros outside the calibrated range")
        self.assertTrue(sweep.outside_device_cal, "vna.py reads that as outside the device's calibration")
        # Without a through, S21 is the raw reading less nothing: not corrected.
        inside = self.vna.sweep(self.START, self.STOP, self.POINTS)
        self.assertNotAlmostEqual(abs(inside.s21[70]), 0.5, places=2)

    def test_data_arrays(self):
        self.calibrate()
        self.vna.command("dut open")
        self.vna.command("cal off")
        lines = self.vna.command("scan 800000000 940000000 141 3")
        open_raw = [complex(*map(float, l.split()[1:3])) for l in lines]
        self.vna.command("cal on")
        data2 = [complex(*map(float, l.split())) for l in self.vna.command("data 2")]
        self.assertEqual(len(data2), 141)
        self.assertLess(max(abs(a - b) for a, b in zip(open_raw, data2)), 1e-5, "data 2 holds the open's raw readings")
        self.vna.command("sweep 800000000 940000000 51")
        self.assertEqual(len(self.vna.command("data 4")), 51, "resampled to the current sweep")
        self.vna.command("dut antenna")
        self.vna.command("scan 800000000 940000000 51")
        data0 = self.vna.command("data 0")
        self.assertEqual(len(data0), 51, "a scan without output mask fills data 0")
        self.assertIn("usage: data", " ".join(self.vna.command("data 7")))

    def test_refusals(self):
        # Three identical "standards" can't be solved: the stock firmware answered with zeros.
        self.vna.command("dut open")
        for n, standard in enumerate(["open", "short", "load"]):
            self.vna.device_calibration_step(standard, self.START, self.STOP, 51, first=n == 0)
        reply = " ".join(self.vna.command("cal done"))
        self.assertIn("cal done: open, short and load read alike", reply)
        self.assertNotIn("cal'ed", " ".join(self.vna.command("cal")))
        self.assertIn("needs open, short and load", " ".join(self.vna.command("cal reset") + self.vna.command("cal done")))
        self.assertTrue(" ".join(self.vna.command("save 1")).startswith("save: "))
        self.assertTrue(" ".join(self.vna.command("recall 1")).startswith("recall: "))
        # vna.py raises them, in the firmware's words.
        with self.assertRaisesRegex(vna.DeviceRefused, "^save: "):
            self.vna.save(1)
        with self.assertRaisesRegex(vna.DeviceRefused, "^recall: "):
            self.vna.recall(1)
        with self.assertRaisesRegex(vna.DeviceRefused, "^cal done: "):
            self.vna.finish_device_calibration(self.START, self.STOP, 51)
        self.assertIn("usage: cal", " ".join(self.vna.command("cal bogus")))

    def test_a_slot_refused_after_the_calibration_is_made(self):
        # vna.py cal device --save 1 on image 3: the calibration is made and in use, the slot is
        # refused, and that comes back as a warning rather than an error that hides the calibration.
        for standard in ("open", "short", "load"):
            self.vna.command("dut " + standard)
            self.vna.device_calibration_step(standard, self.START, self.STOP, 51, first=standard == "open")
        unsaved = self.vna.finish_device_calibration(self.START, self.STOP, 51, slot=1)
        self.assertTrue(unsaved.startswith("save: "), unsaved)
        self.assertIn("cal'ed", " ".join(self.vna.command("cal")))

    def test_a_ctrl_c_stops_a_calibration_step(self):
        self.vna.command("sweep 800000000 900000000 301")
        self.vna.command("dut open")
        self.vna.command("cal open")
        self.vna.command("dut slow 20000")
        self.addCleanup(self.vna.command, "dut slow 0")
        os.write(self.vna.fd, b"cal short\r")
        time.sleep(0.3)
        os.write(self.vna.fd, b"\x03")
        reply = self.vna._read_reply(2).decode()
        self.assertIn("cal: stopped", reply)
        self.vna.command("dut slow 0")
        self.assertEqual(self.vna.device_calibration(), ["open"], "the stopped standard isn't taken; the one before stays")

    def test_settle(self):
        self.assertEqual(self.vna.command("settle"), ["500"])
        self.vna.command("settle 1000")
        self.assertEqual(self.vna.command("settle"), ["1000"])
        for bad in ("50", "6000", "x"):
            self.assertIn("usage: settle", " ".join(self.vna.command("settle " + bad)))

    def test_averaging(self):
        count = lambda: int(self.vna.command("dut count")[0])
        self.assertEqual(self.vna.command("avg"), ["1"], "one measurement a point by default")
        for bad in ("0", "17", "x", "2 3"):
            self.assertIn("usage: avg", " ".join(self.vna.command("avg " + bad)))
        self.vna.command("avg 4")
        self.assertEqual(self.vna.command("avg"), ["4"])
        before = count()
        self.vna.command("scan 800000000 900000000 11 7")
        self.assertEqual(count() - before, 44, "each of 11 points measured four times")
        before = count()
        self.vna.command("sweep 800000000 900000000 21")
        self.vna.command("dut open")
        self.vna.command("cal open")
        self.assertEqual(count() - before, 84, "the calibration steps average too")
        # Noise: sixteen measurements a point scatter about a quarter as much as one.
        self.vna.command("dut antenna")
        self.vna.command("dut noise 0.01")

        def scatter():
            a, b = (self.vna.sweep(800e6, 900e6, 101, raw=True) for _ in range(2))
            return sum(abs(x - y) for x, y in zip(a.s11, b.s11)) / len(a.s11)

        self.vna.command("avg 1")
        one = scatter()
        self.vna.command("avg 16")
        sixteen = scatter()
        self.assertLess(sixteen, one / 3, f"avg 16 scatters {sixteen:.5f}, avg 1 {one:.5f}")
        self.assertGreater(sixteen, one / 6, "about a quarter, as averaging 16 should give")

    def test_point_averaging_through_the_driver(self):
        self.assertEqual(self.vna.open_firmware_image, self.IMAGE)
        self.vna.set_point_averaging(8)
        self.assertEqual(self.vna.command("avg"), ["8"])
        with self.assertRaises(ValueError):
            self.vna.set_point_averaging(32)

    def test_a_new_range_starts_a_new_set(self):
        self.vna.command("dut open")
        self.vna.device_calibration_step("open", self.START, self.STOP, 51, first=True)
        self.vna.command("dut short")
        self.vna.device_calibration_step("short", 100_000_000, 200_000_000, 51)
        self.assertEqual(self.vna.device_calibration(), ["short"], "the open was over another range")


class Image4(Image3):
    """Image 4: everything image 3 does, and seven slots in (simulated) internal flash."""

    IMAGE = 4

    def test_no_update_over_usb(self):
        if self.IMAGE >= 5:
            self.skipTest("image 5 takes updates")
        self.assertFalse(self.vna.can_update)
        image = open(os.path.join(os.path.dirname(SERVER_5), "..", "image5", "update.bin"), "rb").read()
        self.assertRaisesRegex(vna.DeviceRefused, "middle button", self.vna.update, image)

    def test_refusals(self):
        # What image 4 still refuses: a set it can't solve, a slot that isn't 0 to 6, nothing to save.
        self.vna.command("dut open")
        for n, standard in enumerate(["open", "short", "load"]):
            self.vna.device_calibration_step(standard, self.START, self.STOP, 51, first=n == 0)
        self.assertIn("cal done: open, short and load read alike", " ".join(self.vna.command("cal done")))
        self.assertIn("save: no calibration to keep", " ".join(self.vna.command("save 1")))
        self.assertIn("usage: save", " ".join(self.vna.command("save 7")))
        self.assertIn("usage: recall", " ".join(self.vna.command("recall x")), "not slot 0, as the stock firmware does")
        with self.assertRaisesRegex(vna.DeviceRefused, "^save: "):
            self.vna.save(3)

    def test_a_slot_refused_after_the_calibration_is_made(self):
        # On image 4 the slot is kept: no warning.
        for standard in ("open", "short", "load"):
            self.vna.command("dut " + standard)
            self.vna.device_calibration_step(standard, self.START, self.STOP, 51, first=standard == "open")
        self.assertIsNone(self.vna.finish_device_calibration(self.START, self.STOP, 51, slot=1))

    def test_slots(self):
        self.calibrate()
        self.vna.save(2)
        self.vna.command("cal reset")
        self.vna.command("sweep 100000000 200000000 51")
        self.assertEqual(self.vna.device_calibration(), [])
        # Empty, and the stock firmware's (slot 1 of the simulated flash has its magic): nothing changes.
        self.assertEqual(self.vna.recall(5), ((100_000_000, 200_000_000, 51), False))
        self.assertEqual(self.vna.command("recall 1"), [])
        self.assertEqual(self.vna.device_calibration(), [])
        # The saved one: its calibration and its range, switched on.
        rng, changed = self.vna.recall(2)
        self.assertTrue(changed)
        self.assertEqual(rng, (self.START, self.STOP, self.POINTS))
        self.assertNear(self.vna.sweep(self.START, self.STOP, self.POINTS), 1e-4, "through the recalled calibration")

    def test_info_and_flash_test(self):
        lines = self.vna.command("info")
        self.assertEqual(lines[0], "Model:        NanoVNA-F_V2", "the stock layout first")
        self.assertTrue(any(l.startswith("MCU:          IDCODE 0x") and l.endswith("flash 512 KB") for l in lines))
        self.assertIn("Reset:        power-on", lines, "why it last started")
        self.assertFalse(any(l.startswith("Last run:") for l in lines), "nothing known after a power-on")
        self.assertEqual(self.vna.command("diag"), ["usage: diag fault|stall"])
        self.assertEqual(self.vna.command("flash test"), ["flash test: ok, page 0x0807F800 erased, written, read back and erased again"])
        self.assertIn("usage: flash", " ".join(self.vna.command("flash")))


class Image5(Image4):
    """Image 5: everything image 4 does, and the last whole scan drawn on the screen, which
    `capture` sends as the stock firmware does."""

    IMAGE = 5
    WIDTH, HEIGHT = 800, 480
    # plot.h
    LEFT, WIDTH_PLOT, S11_TOP, S11_H, SWR_TOP, SWR_H = 64, 721, 48, 169, 242, 161

    @staticmethod
    def rgb565(r, g, b):
        return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3)

    def screen(self):
        """The screen through `capture`, read by length as the app reads it: 800 x 480 words."""
        os.write(self.vna.fd, b"capture\r")
        want = len(b"capture\r\n") + self.WIDTH * self.HEIGHT * 2 + len(PROMPT)
        buf = b""
        end = time.monotonic() + 10
        while len(buf) < want:
            self.assertGreater(end - time.monotonic(), 0, f"capture stopped at {len(buf)} of {want} bytes")
            if select.select([self.vna.fd], [], [], 1)[0]:
                buf += os.read(self.vna.fd, 1 << 20)
        self.assertEqual(len(buf), want, "nothing after the prompt")
        self.assertTrue(buf.startswith(b"capture\r\n") and buf.endswith(PROMPT), "framed as the stock firmware frames it")
        words = memoryview(buf[len(b"capture\r\n"):-len(PROMPT)]).cast("H")
        return lambda x, y: words[y * self.WIDTH + x]

    def colours(self, px, x0, y0, x1, y1):
        return {px(x, y) for x in range(x0, x1) for y in range(y0, y1)}

    def test_capture_before_any_scan(self):
        px = self.screen()
        self.assertEqual(self.colours(px, 0, 0, 800, 480), {0}, "a blank screen in the host shell")

    def test_a_scan_draws_the_sweep_screen(self):
        self.calibrate()
        sweep = self.vna.sweep(self.START, self.STOP, self.POINTS)  # corrected, through the analyser's calibration
        px = self.screen()
        grid, s11, swr = self.rgb565(60, 60, 60), self.rgb565(255, 214, 10), self.rgb565(64, 200, 255)
        marker, corrected = self.rgb565(240, 240, 240), self.rgb565(124, 155, 255)
        # The grid: plot corners and a division line; the background between.
        self.assertEqual(px(self.LEFT, self.S11_TOP), grid)
        self.assertEqual(px(self.LEFT + 72, self.S11_TOP + 100), grid, "a vertical division")
        self.assertEqual(px(self.LEFT + 30, self.S11_TOP + 21), grid, "a horizontal division")
        self.assertEqual(px(self.LEFT + 30, self.S11_TOP + 11), 0, "background inside a division")
        # The traces in their own plots, and the marker on the point of lowest SWR (868 MHz, point 68 of 141).
        self.assertIn(s11, self.colours(px, self.LEFT, self.S11_TOP, self.LEFT + self.WIDTH_PLOT, self.S11_TOP + self.S11_H))
        self.assertNotIn(s11, self.colours(px, self.LEFT, self.SWR_TOP, self.LEFT + self.WIDTH_PLOT, self.SWR_TOP + self.SWR_H))
        self.assertIn(swr, self.colours(px, self.LEFT, self.SWR_TOP, self.LEFT + self.WIDTH_PLOT, self.SWR_TOP + self.SWR_H))
        best = min(range(len(sweep.s11)), key=lambda i: abs(sweep.s11[i]))
        column = self.LEFT + round(best * 720 / (self.POINTS - 1))
        self.assertIn(marker, self.colours(px, column, self.SWR_TOP, column + 1, self.SWR_TOP + self.SWR_H))
        # At the dip the SWR trace sits near the bottom of its plot (SWR 1.09 is 0.09 of 4 above it).
        rows = [y for y in range(self.SWR_TOP, self.SWR_TOP + self.SWR_H) if px(column, y) == swr]
        self.assertTrue(rows and self.SWR_TOP + self.SWR_H - 1 - max(rows) < 8, f"SWR trace rows at the dip: {rows[:3]}...")
        # The header says the readings are corrected.
        self.assertIn(corrected, self.colours(px, 600, 0, 800, 24))
        if SCREENSHOT:
            rgb = bytearray()
            for y in range(self.HEIGHT):
                for x in range(self.WIDTH):
                    v = px(x, y)
                    rgb += bytes(((v >> 11) * 255 // 31, ((v >> 5) & 63) * 255 // 63, (v & 31) * 255 // 31))
            with open(SCREENSHOT, "wb") as f:
                f.write(vna.png(self.WIDTH, self.HEIGHT, bytes(rgb)))

    def test_a_sweep_in_parts_is_drawn_as_one(self):
        # As the app takes a sweep of more than 201 points: parts that join without gap or overlap.
        # The screen is pixel for pixel the one the whole sweep in one scan draws.
        self.vna.command("dut errors off")
        self.vna.command("scan 800000000 940000000 141 7")
        whole = self.screen()
        self.vna.command("scan 700000000 750000000 51 7")  # something else in between
        self.vna.command("scan 800000000 870000000 71 7")
        self.vna.command("scan 871000000 940000000 70 7")
        parts = self.screen()
        self.assertTrue(all(whole(x, y) == parts(x, y) for y in range(460) for x in range(800)), "the same screen above the status line")
        # A scan that doesn't continue the last one starts afresh.
        self.vna.command("scan 800000000 940000000 141 7")
        again = self.screen()
        self.assertTrue(all(whole(x, y) == again(x, y) for y in range(0, 480, 3) for x in range(0, 800, 3)))

    def save(self, px, path):
        rgb = bytearray()
        for y in range(self.HEIGHT):
            for x in range(self.WIDTH):
                v = px(x, y)
                rgb += bytes(((v >> 11) * 255 // 31, ((v >> 5) & 63) * 255 // 63, (v & 31) * 255 // 31))
        with open(path, "wb") as f:
            f.write(vna.png(self.WIDTH, self.HEIGHT, bytes(rgb)))

    def test_the_smith_view(self):
        self.assertEqual(self.vna.command("view"), ["sweep"], "the sweep view to begin with")
        self.assertIn("usage: view", " ".join(self.vna.command("view polar")))
        self.calibrate()
        sweep = self.vna.sweep(self.START, self.STOP, self.POINTS)
        self.assertEqual(self.vna.command("view smith"), [])
        self.assertEqual(self.vna.command("view"), ["smith"])
        px = self.screen()
        cx, cy, r = 232, 244, 208  # plot.h
        edge, grid, trace, marker = self.rgb565(130, 130, 130), self.rgb565(60, 60, 60), self.rgb565(255, 214, 10), self.rgb565(240, 240, 240)
        self.assertEqual(px(cx + r, cy), edge, "where every circle meets, the outer one drawn last")
        self.assertEqual(px(cx - r, cy), edge, "the outer circle's left")
        self.assertEqual(px(cx, cy - r), edge, "its top")
        self.assertEqual(px(cx + r // 2 + 1, cy), grid, "the real axis")
        swr = self.rgb565(40, 120, 140)
        for s in (1.5, 2, 3):  # the SWR circles, radius (s - 1) / (s + 1), drawn over the grid
            rr = round(r * (s - 1) / (s + 1))
            self.assertEqual(px(cx - rr, cy), swr, f"SWR {s} circle where it crosses the axis on the left")
        self.assertEqual(px(cx - r - 3, cy - 100), 0, "outside the chart")
        # The trace, and the marker square round the point of lowest SWR.
        self.assertIn(trace, self.colours(px, cx - r, cy - r, cx + r + 1, cy + r + 1))
        best = min(sweep.s11, key=abs)
        mx, my = round(cx + best.real * r), round(cy - best.imag * r)
        self.assertEqual(px(mx - 5, my), marker, "the marker's left side")
        self.assertEqual(px(mx + 5, my - 5), marker, "a corner")
        # The readout beside it, and the view kept for the next scan.
        self.assertIn(self.rgb565(240, 240, 240), self.colours(px, 464, 100, 800, 260))
        if SCREENSHOT:
            self.save(px, SCREENSHOT.replace(".png", "-smith.png"))
        self.vna.command("dut open")
        self.vna.sweep(self.START, self.STOP, self.POINTS)
        px = self.screen()
        self.assertEqual(px(cx - r, cy), edge, "still the Smith view")
        self.assertIn(trace, self.colours(px, cx + r - 30, cy - 120, cx + r + 1, cy + 120), "an open sits on the right edge")
        self.vna.command("view sweep")
        px = self.screen()
        self.assertEqual(px(self.LEFT + 72, self.S11_TOP + 100), grid, "back to the plots (the open runs along their top)")

    # A touch controller with its axes swapped and one of them flipped against the screen.
    @staticmethod
    def raw(x, y):
        return round(3900 - 4.6 * y), round(250 + 4.4 * x)

    def press(self, x, y, polls=3):
        rx, ry = self.raw(x, y)
        self.vna.command(f"dut touch {rx} {ry}")
        self.vna.command(f"dut idle {polls}")
        self.vna.command("dut touch up")
        self.vna.command(f"dut idle {polls}")

    CROSSES = [(80, 80), (720, 80), (80, 400), (720, 400)]  # ui.c

    def test_touch_calibration(self):
        self.assertEqual(self.vna.command("touch")[0], "not calibrated")
        white = self.rgb565(240, 240, 240)
        # Uncalibrated, any tap starts the calibration; the press that started it isn't the first cross.
        self.press(400, 240)
        px = self.screen()
        self.assertEqual(px(80 - 15, 80), white, "the first cross")
        self.assertEqual(px(720, 80), 0, "only the first")
        for n, (x, y) in enumerate(self.CROSSES):
            self.press(x, y)
            if n < 3:
                cx, cy = self.CROSSES[n + 1]
                self.assertEqual(self.screen()(cx, cy - 15), white, f"then cross {n + 2}")
        lines = self.vna.command("touch")
        self.assertTrue(lines[0].startswith("calibrated "), lines)
        # A tap lands where it was made, and is marked there.
        rx, ry = self.raw(500, 300)
        self.vna.command(f"dut touch {rx} {ry}")
        self.vna.command("dut idle 3")
        x, y = map(int, self.vna.command("touch")[1].split(" at ")[1].split())
        self.assertLessEqual(abs(x - 500) + abs(y - 300), 2, f"mapped to {x},{y}")
        self.vna.command("dut touch up")
        self.vna.command("dut idle 70")  # the message goes, the screen comes back
        self.assertEqual(self.vna.command("view"), ["sweep"])
        self.press(*self.MENU_TAP)
        self.assertEqual(self.screen()(600, 10), self.rgb565(100, 100, 100), "a tap off the plots opens the menu")

    def calibrate_touch(self):
        self.vna.command("touch cal")
        for x, y in self.CROSSES:
            self.press(x, y)
        self.vna.command("dut idle 70")

    # ui.c: the panel's buttons and the keypad's keys.
    @staticmethod
    def button(i):
        return 700, 8 + i * 62 + 28

    @staticmethod
    def key(row, col):
        return 100 + col * 150 + 70, 120 + row * 68 + 29

    def test_the_menus(self):
        self.calibrate_touch()
        self.vna.command("sweep 800000000 940000000 101")
        self.vna.command("dut idle 110")  # a sweep by itself, on the screen
        # Open and closed again, the screen is as it was: only the panel's place cleared and drawn back.
        before = self.screen()
        self.press(*self.MENU_TAP)
        self.press(*self.MENU_TAP)
        after = self.screen()
        self.assertTrue(all(before(x, y) == after(x, y) for y in range(480) for x in range(800)), "nothing left of the panel")
        self.press(*self.MENU_TAP)  # opens the menu
        px = self.screen()
        self.assertEqual(px(600, 10), self.rgb565(100, 100, 100), "the first button's edge")
        if SCREENSHOT:
            self.save(px, SCREENSHOT.replace(".png", "-menu.png"))
        # Points: 201.
        self.press(*self.button(1))
        self.press(*self.button(2))
        self.assertEqual(self.vna.command("sweep"), ["800000000 940000000 201"])
        self.assertEqual(self.screen()(620, self.button(2)[1]), self.rgb565(40, 70, 130), "201 chosen")
        self.press(*self.button(4))  # back
        # Average: per point 4 (each tap doubles it). View: Smith.
        self.press(*self.button(5))
        self.press(*self.button(0))
        self.press(*self.button(0))
        self.assertEqual(self.vna.command("avg"), ["4"])
        self.press(*self.button(1))  # over sweeps: 2
        self.assertEqual(self.vna.command("avgsweeps"), ["2"])
        self.press(*self.button(2))  # back
        self.press(*self.button(2))  # Display
        self.press(*self.button(0))  # View: sweep -> Smith chart
        self.assertEqual(self.vna.command("view"), ["smith"])
        self.press(*self.button(6))  # back
        # Range: start 850 MHz, then a span of 20 MHz round the centre.
        self.press(*self.button(0))
        self.press(*self.button(0))
        if SCREENSHOT:
            self.save(self.screen(), SCREENSHOT.replace(".png", "-keypad.png"))
        for k in [(3, 0), (2, 0)]:  # "0" then "1": a typo, rubbed out below
            self.press(*self.key(*k))
        self.press(*self.key(3, 2))
        self.press(*self.key(3, 2))
        for k in [(0, 1), (1, 1), (3, 0)]:  # 8 5 0
            self.press(*self.key(*k))
        self.press(*self.key(1, 3))  # MHz
        self.assertEqual(self.vna.command("sweep"), ["850000000 940000000 201"])
        self.press(*self.button(3))  # span
        for k in [(2, 1), (3, 0)]:  # 2 0
            self.press(*self.key(*k))
        self.press(*self.key(1, 3))
        self.assertEqual(self.vna.command("sweep"), ["885000000 905000000 201"])
        # A start above the stop is refused and stays on the keypad.
        self.press(*self.button(0))
        for k in [(0, 2), (0, 2), (3, 0)]:  # 990
            self.press(*self.key(*k))
        self.press(*self.key(1, 3))
        self.assertEqual(self.vna.command("sweep"), ["885000000 905000000 201"])
        self.assertIn(self.rgb565(255, 120, 90), self.colours(self.screen(), 100, 90, 700, 106), "the reason, in red")
        self.press(*self.key(4, 0))  # cancel
        # Pause from the menu (More, then its first button); a tap beside the panel closes it.
        self.press(*self.button(4))
        self.press(*self.button(6))  # More
        self.press(*self.button(0))  # Pause
        self.press(*self.MENU_TAP)
        self.vna.command("dut idle 30")
        before = self.screen()
        self.vna.command("dut idle 250")
        after = self.screen()
        self.assertTrue(all(before(x, y) == after(x, y) for y in range(0, 480, 5) for x in range(0, 800, 5)), "paused from the menu")
        # Untouched for 30 s, a menu closes by itself.
        self.press(*self.MENU_TAP)
        self.vna.command("dut idle 1250")
        self.assertNotEqual(self.screen()(600, 10), self.rgb565(100, 100, 100), "closed")

    MEASURE, OK, STOP_BUTTON = (270, 335), (400, 335), (400, 335)  # ui.c: the whole-screen pages' buttons
    MENU_TAP = (400, 444)  # the readout line: off the plots, so a tap there opens the menu

    @staticmethod
    def slot(n):
        return 40 + (n % 4) * 185 + 85, 110 + (n // 4) * 110 + 45

    def test_calibrating_from_the_screen(self):
        self.calibrate_touch()
        self.vna.command(f"sweep {self.START} {self.STOP} {self.POINTS}")
        self.press(*self.MENU_TAP)  # the menu
        self.press(*self.button(4))  # Calibrate
        # Stopped part-way, a standard isn't taken.
        self.vna.command("dut open")
        self.press(*self.button(0))
        self.press(*self.MEASURE)
        self.vna.command("dut idle 30")
        self.press(*self.STOP_BUTTON)
        self.assertEqual(self.vna.device_calibration(), [], "the open stopped: not taken")
        # Open, short, load and through, each measured from the screen.
        for n, dut in enumerate(["open", "short", "load", "thru"]):
            self.vna.command(f"dut {dut}")
            self.press(*self.button(n))
            if n == 0 and SCREENSHOT:
                self.save(self.screen(), SCREENSHOT.replace(".png", "-measure.png"))
            self.press(*self.MEASURE)
            self.vna.command(f"dut idle {self.POINTS + 5}")
            self.assertEqual(self.screen()(780, self.button(n)[1]), self.rgb565(40, 70, 130), f"{dut} taken")
        self.press(*self.button(4))  # Done
        self.press(*self.OK)
        self.assertIn("cal'ed", " ".join(self.vna.command("cal")))
        self.vna.command("dut antenna")
        self.assertNear(self.vna.sweep(self.START, self.STOP, self.POINTS), 5e-3, "corrected through the calibration made on the screen")
        self.vna.command(f"sweep {self.START} {self.STOP} {self.POINTS}")
        # Kept in slot 2, then again (replacing it takes a second tap), reset, and loaded back.
        # (After Done the Calibrate menu is still up.)
        self.press(*self.button(5))  # More
        self.press(*self.button(1))  # Save in a slot
        if SCREENSHOT:
            self.save(self.screen(), SCREENSHOT.replace(".png", "-slots.png"))
        self.press(*self.slot(2))
        self.press(*self.OK)
        self.press(*self.button(1))
        self.press(*self.slot(2))
        self.assertEqual(self.screen()(self.slot(2)[0], self.slot(2)[1] + 40), self.rgb565(40, 70, 130), "replace? asked")
        self.press(*self.slot(2))
        self.press(*self.OK)
        self.press(*self.button(4))  # Reset
        self.assertEqual(self.vna.device_calibration(), [])
        self.press(*self.button(2))  # Load a slot
        self.press(*self.slot(2))
        self.press(*self.OK)
        self.assertIn("cal'ed", " ".join(self.vna.command("cal")))
        self.assertEqual(self.vna.command("sweep"), [f"{self.START} {self.STOP} {self.POINTS}"])
        # An empty slot says so.
        self.press(*self.MENU_TAP)
        self.press(*self.button(4))
        self.press(*self.button(5))
        self.press(*self.button(2))
        self.press(*self.slot(5))
        self.assertIn(self.rgb565(240, 240, 240), self.colours(self.screen(), 200, 115, 600, 140), "a note")

    def test_plot_formats(self):
        self.assertEqual(self.vna.command("traces"), ["s11db swr"])
        self.assertIn("usage: traces", " ".join(self.vna.command("traces polar")))
        self.vna.command("dut errors off")
        self.vna.command("dut thru")  # S21 = 1, S11 = 0
        self.vna.command("traces s21db s11phase")
        self.assertEqual(self.vna.command("traces"), ["s21db s11phase"])
        self.vna.command("scan 800000000 940000000 101 7")
        px = self.screen()
        s21, phase = self.rgb565(170, 150, 255), self.rgb565(230, 120, 230)
        self.assertIn(s21, self.colours(px, 64, 28, 200, 44), "the top plot's title in |S21|'s colour")
        self.assertIn(phase, self.colours(px, 64, 222, 300, 238), "the lower one's in the phase's")
        self.assertIn(s21, self.colours(px, self.LEFT, self.S11_TOP, self.LEFT + 721, self.S11_TOP + self.S11_H), "the S21 trace")
        if SCREENSHOT:
            self.save(px, SCREENSHOT.replace(".png", "-formats.png"))
        # Through the menu: Display, Top plot, Impedance, R; the analyser's own sweep then draws R.
        self.calibrate_touch()
        self.press(*self.MENU_TAP)
        self.press(*self.button(2))  # Display
        self.press(*self.button(1))  # Top plot
        self.press(*self.button(1))  # Impedance
        self.press(*self.button(0))  # R
        self.assertEqual(self.vna.command("traces"), ["r s11phase"])
        self.press(*self.MENU_TAP)  # close
        self.vna.command("traces r s21db")
        self.vna.command("sweep 800000000 940000000 101")
        self.vna.command("dut idle 110")  # its own sweep, with S21 since a plot shows it
        px = self.screen()
        self.assertIn(s21, self.colours(px, self.LEFT, self.SWR_TOP, self.LEFT + 721, self.SWR_TOP + self.SWR_H), "S21 measured by itself")

    def test_more_formats(self):
        """The ten quantities from 0.5.10, as VMAT VNA's charts have them: each draws a trace in its
        plot, under its title; the menu has them in the app's four groups."""
        self.vna.command("dut errors off")
        self.vna.command("dut antenna")
        self.vna.command("scan 800000000 940000000 101 7")
        names = ["delay", "z", "zphase", "q", "l", "c", "g", "b", "mismatch", "power"]
        usage = " ".join(self.vna.command("traces polar"))
        for name in names:
            self.assertIn(name, usage)
        for top, bottom in zip(names[1::2], names[2::2] + ["s11db"]):
            self.vna.command(f"traces {top} {bottom}")
            self.assertEqual(self.vna.command("traces"), [f"{top} {bottom}"])
            px = self.screen()
            for y0, h in ((self.S11_TOP, self.S11_H), (self.SWR_TOP, self.SWR_H)):
                plotted = self.colours(px, self.LEFT + 1, y0 + 1, self.LEFT + 720, y0 + h - 1)
                self.assertGreater(len(plotted - {0, self.rgb565(60, 60, 60)}), 0, f"{top} {bottom}: a trace")
            if SCREENSHOT and top == "z":
                self.save(px, SCREENSHOT.replace(".png", "-z.png"))
        # The group delay needs S21: through the menu, Display, Top plot, S21, Group delay.
        self.vna.command("dut thru")
        self.vna.command("traces s11db swr")
        self.calibrate_touch()
        self.press(*self.MENU_TAP)
        self.press(*self.button(2))  # Display
        self.press(*self.button(1))  # Top plot
        self.press(*self.button(3))  # S21, port 2
        self.press(*self.button(2))  # Group delay
        self.assertEqual(self.vna.command("traces"), ["delay swr"])
        self.press(*self.MENU_TAP)  # close
        self.vna.command("scan 800000000 940000000 101 7")
        px = self.screen()
        self.assertIn(self.rgb565(120, 200, 255), self.colours(px, self.LEFT, self.S11_TOP, self.LEFT + 721, self.S11_TOP + self.S11_H),
                      "the group delay's trace")

    def test_smith_layers(self):
        """The Smith chart's layers, as VMAT VNA's: from the shell and the menu, kept with the settings."""
        self.assertEqual(self.vna.command("smith"), ["r x swr"], "the grid and the SWR circles, as before 0.5.10")
        self.assertIn("usage: smith", " ".join(self.vna.command("smith polar on")))
        self.assertIn("usage: smith", " ".join(self.vna.command("smith q")))
        self.vna.command("dut errors off")
        self.vna.command("dut antenna")
        self.vna.command("view smith")
        self.vna.command("scan 800000000 940000000 101 7")
        cx, cy, r = 232, 244, 208
        inductive, capacitive = self.rgb565(32, 20, 12), self.rgb565(10, 20, 34)
        rl, admittance, q, swr = self.rgb565(120, 120, 120), self.rgb565(120, 80, 170), self.rgb565(190, 130, 50), self.rgb565(40, 120, 140)
        chart = lambda px: self.colours(px, cx - r, cy - r, cx + r + 1, cy + r + 1)
        px = self.screen()
        self.assertFalse({inductive, capacitive, rl, admittance, q} & chart(px), "none of the new layers yet")
        self.assertIn(swr, chart(px))
        self.vna.command("smith halves on g on b on")
        self.vna.command("smith rl on q on")
        self.assertEqual(self.vna.command("smith"), ["halves r x g b swr rl q"])
        px = self.screen()
        for colour, what in ((inductive, "the inductive half"), (capacitive, "the capacitive half"), (rl, "return loss"),
                             (admittance, "the admittance grid"), (q, "Q arcs"), (swr, "SWR")):
            self.assertIn(colour, chart(px), what)
        self.assertEqual(px(cx - 100, cy - 10), inductive, "above the line, inductive")
        self.assertEqual(px(cx - 100, cy + 10), capacitive, "below it, capacitive")
        self.assertEqual(px(cx - r - 3, cy - 100), 0, "outside the chart, nothing")
        self.assertIn(q, self.colours(px, 464, 290, 800, 360), "the legend names the Q arcs")
        if SCREENSHOT:
            self.save(px, SCREENSHOT.replace(".png", "-smith-layers.png"))
        self.vna.command("smith swr off r off x off")
        self.assertEqual(self.vna.command("smith"), ["halves g b rl q"])
        self.assertNotIn(swr, chart(self.screen()))
        # The menu: Display, Smith layers (in the Smith view), Q arcs off, Impedance on.
        self.calibrate_touch()
        self.press(*self.MENU_TAP)
        self.press(*self.button(2))  # Display
        self.press(*self.button(1))  # Smith layers
        self.press(*self.button(5))  # Q arcs
        self.press(*self.button(1))  # Impedance
        self.assertEqual(self.vna.command("smith"), ["halves r x g b rl"])
        # Kept with the settings, and a power-on brings them back.
        self.press(*self.button(6))  # Back
        self.press(*self.button(5))  # Keep settings: where it is in the sweep view too
        self.press(*self.OK)
        self.vna.command("smith halves off g off b off rl off swr on")
        self.vna.command("dut boot")
        self.assertEqual(self.vna.command("smith"), ["halves r x g b rl"])
        self.vna.command("smith halves off g off b off rl off swr on")

    def markers(self):
        return {int(n): (int(i), int(f)) for n, i, f in (line.split() for line in self.vna.command("marker"))}

    def test_markers(self):
        self.vna.command("dut errors off")
        self.vna.command(f"scan {self.START} {self.STOP} {self.POINTS} 7")  # the antenna: lowest SWR at 868 MHz, point 68
        self.assertEqual(self.markers(), {1: (68, 868000000)}, "marker 1 follows the lowest SWR")
        # From the shell: marker 2 on point 10; it is grey, marker 1 (active) white.
        self.vna.command("marker 2 10")
        self.assertEqual(self.markers()[2], (10, 810000000))
        px = self.screen()
        col = lambda i: self.LEFT + round(i * 720 / (self.POINTS - 1))
        white, grey = self.rgb565(240, 240, 240), self.rgb565(130, 130, 130)
        self.assertIn(white, self.colours(px, col(68), self.SWR_TOP, col(68) + 1, self.SWR_TOP + 40))
        self.assertIn(grey, self.colours(px, col(10), self.SWR_TOP, col(10) + 1, self.SWR_TOP + 40))
        self.assertIn("usage: marker", " ".join(self.vna.command("marker 5")))
        # A tap on a plot puts the active marker (1) there, on a fixed frequency.
        self.calibrate_touch()
        self.press(col(100), self.S11_TOP + 100)
        self.assertEqual(self.markers()[1], (100, 900000000))
        # The menu: marker 3 on (in the middle), then made to follow the lowest SWR, then a point on.
        self.press(*self.MENU_TAP)
        self.press(*self.button(3))  # Markers
        self.press(*self.button(2))  # marker 3
        self.assertEqual(self.markers()[3], (70, 870000000))
        self.press(*self.button(5))  # More
        self.press(*self.button(0))  # lowest SWR
        self.assertEqual(self.markers()[3], (68, 868000000))
        self.press(*self.button(4))  # a point ->
        self.assertEqual(self.markers()[3], (69, 869000000))
        self.press(*self.button(6))  # back
        # Frequency: marker 3 exactly on 868.250 MHz, between points 68 and 69.
        self.press(*self.button(4))
        for k in [(0, 1), (1, 2), (0, 1), (3, 1), (2, 1), (1, 1), (3, 0)]:  # 8 6 8 . 2 5 0
            self.press(*self.key(*k))
        self.press(*self.key(1, 3))  # MHz
        self.assertEqual(self.markers()[3], (68, 868250000))
        # It reads between the points: nearer the antenna's own S11 there than either point.
        f, re, im = self.vna.command("marker 3 value")[0].split()
        self.assertEqual(int(f), 868250000)
        g, truth = complex(float(re), float(im)), self.truth(868.25e6)[0]
        s11 = self.vna.sweep(self.START, self.STOP, self.POINTS).s11
        self.assertLess(abs(g - truth), min(abs(s11[68] - truth), abs(s11[69] - truth)), "interpolated")
        # (After the keypad the Markers menu is still up.)
        self.press(*self.button(5))  # More
        self.press(*self.button(5))  # Off
        self.assertNotIn(3, self.markers())
        self.press(*self.MENU_TAP)  # closes
        self.vna.command("marker 2 freq 900123456")
        self.assertEqual(self.markers()[2], (100, 900123456))
        self.assertIn("usage: marker", " ".join(self.vna.command("marker 2 freq 10")))
        # On the Smith chart a tap takes the point drawn nearest it.
        self.vna.command("view smith")
        self.vna.command(f"scan {self.START} {self.STOP} {self.POINTS} 7")
        g = self.vna.sweep(self.START, self.STOP, self.POINTS).s11[30]
        self.press(round(232 + g.real * 208), round(244 - g.imag * 208))
        self.assertEqual(self.markers()[1][0], 30)
        if SCREENSHOT:
            self.save(self.screen(), SCREENSHOT.replace(".png", "-markers.png"))

    def test_stock_trace_and_cwfreq(self):
        self.assertEqual(self.vna.command("trace"), ["0 logmag 0", "1 swr 0"])
        self.vna.command("trace 0 logmag 1")
        self.vna.command("trace 1 phase")
        self.assertEqual(self.vna.command("traces"), ["s21db s11phase"])
        self.vna.command("trace 1 channel 1")
        self.assertEqual(self.vna.command("traces"), ["s21db s21phase"])
        self.vna.command("trace 0 smith")
        self.assertEqual(self.vna.command("view"), ["smith"])
        self.vna.command("trace 0 swr")
        self.assertEqual(self.vna.command("view"), ["sweep"])
        self.assertIn("two traces", " ".join(self.vna.command("trace 2 logmag")))
        self.vna.command("trace 0 delay")  # the stock firmware's delay: S21's group delay
        self.assertEqual(self.vna.command("traces"), ["delay s21phase"])
        self.assertEqual(self.vna.command("trace")[0], "0 delay 1")
        self.assertIn("isn't shown", " ".join(self.vna.command("trace 0 linear")))
        self.assertIn("usage: trace", " ".join(self.vna.command("trace x")))
        self.vna.command("cwfreq 868000000")
        self.assertEqual(self.vna.command("sweep")[0].split()[:2], ["868000000", "868000000"])
        self.assertIn("usage: cwfreq", " ".join(self.vna.command("cwfreq 10")))

    def test_its_own_sweep_keeps_s21_for_a_host(self):
        self.vna.command("dut errors off")
        self.vna.command("dut thru")
        self.vna.command("traces s11db swr")  # no plot shows S21: a connected host still gets it
        self.vna.command("sweep 800000000 940000000 51")
        self.vna.command("dut idle 60")
        s21 = [complex(*map(float, line.split())) for line in self.vna.command("data 1")]
        self.assertEqual(len(s21), 51)
        self.assertTrue(all(abs(v - 1) < 1e-3 for v in s21), s21[:3])

    def test_electrical_delay_and_kept_settings(self):
        self.vna.command("dut errors off")
        self.vna.command("dut short")
        self.assertEqual(self.vna.command("edelay"), ["0"])
        for bad in ("x", "200000", "1 2"):
            self.assertIn("usage: edelay", " ".join(self.vna.command("edelay " + bad)))
        # A delay of 500 ps turns S11 by 2 pi f t: at 900 MHz, 162 degrees. The short (-1, 180 degrees)
        # then shows at -18 degrees; `scan` and `data` keep answering as measured.
        self.vna.command("traces s11phase swr")
        self.vna.command("edelay 500")
        self.vna.command("scan 899000000 901000000 11 7")
        self.assertEqual(self.vna.command("data 0")[5].split()[0][:4], "-1.0", "data unchanged")
        px = self.screen()
        phase = self.rgb565(230, 120, 230)
        row = 180 - 18  # the plot's rows run +180 at the top to -180 at the bottom
        rows = [y for y in range(self.S11_TOP, self.S11_TOP + self.S11_H) if px(self.LEFT + 360, y) == phase]
        expect = self.S11_TOP + (180 - (-18)) / 360 * (self.S11_H - 1)
        self.assertTrue(rows and abs(min(rows) - expect) < 3, f"phase trace at rows {rows}, expected about {expect:.0f}")
        # The keypad: Display, Delay, -1.5 ns.
        self.calibrate_touch()
        self.press(*self.MENU_TAP)
        self.press(*self.button(2))  # Display
        self.press(*self.button(3))  # Delay
        for k in [(2, 0), (3, 1), (1, 1)]:  # 1 . 5
            self.press(*self.key(*k))
        self.press(*self.key(2, 3))  # +/-
        self.press(*self.key(0, 3))  # ns
        self.assertEqual(self.vna.command("edelay"), ["-1500"])
        # Keep settings, and a power-on brings them back.
        self.vna.command("traces x s21db")
        self.vna.command("avg 4")
        self.vna.command("settle 750")
        self.vna.command("view smith")
        self.press(*self.button(5))  # Keep settings (the keypad went back to Display)
        self.press(*self.OK)
        self.vna.command("traces s11db swr")
        self.vna.command("avg 1")
        self.vna.command("settle 1000")
        self.vna.command("view sweep")
        self.vna.command("edelay 0")
        self.vna.command("dut boot")
        self.assertEqual(self.vna.command("traces"), ["x s21db"])
        self.assertEqual(self.vna.command("avg"), ["4"])
        self.assertEqual(self.vna.command("settle"), ["750"])
        self.assertEqual(self.vna.command("view"), ["smith"])
        self.assertEqual(self.vna.command("edelay"), ["-1500"])
        self.assertTrue(self.vna.command("touch")[0].startswith("calibrated"), "the touch calibration kept with them")
        self.assertEqual(self.vna.command("saveconfig"), [])

    def test_screen_and_sound(self):
        self.assertEqual(self.vna.command("beep"), ["on"])
        self.calibrate_touch()
        before = int(self.vna.command("dut beeps")[0])
        self.press(*self.MENU_TAP)
        self.assertEqual(int(self.vna.command("dut beeps")[0]), before + 1, "a click on the press")
        self.press(*self.button(2))  # Display
        self.press(*self.button(4))  # Screen, sound
        self.press(*self.button(1))  # 40 %
        self.assertEqual(self.vna.command("dut backlight"), ["40"])
        self.press(*self.button(5))  # beep: off
        self.assertEqual(self.vna.command("beep"), ["off"])
        clicks = int(self.vna.command("dut beeps")[0])
        self.press(*self.button(6))  # back, without a click now
        self.assertEqual(int(self.vna.command("dut beeps")[0]), clicks)
        self.press(*self.button(5))  # Keep settings
        self.press(*self.OK)
        self.vna.command("beep on")
        self.vna.command("pwm 0.9")
        self.vna.command("dut boot")
        self.assertEqual(self.vna.command("beep"), ["off"])
        self.assertEqual(self.vna.command("dut backlight"), ["40"])
        self.assertIn("usage: beep", " ".join(self.vna.command("beep loud")))

    def test_outside_the_calibration_says_so(self):
        self.calibrate()  # over 800-940 MHz
        self.vna.command("scan 700000000 900000000 101 7")  # corrected: zeros below 800 MHz
        px = self.screen()
        self.assertIn(self.rgb565(255, 120, 90), self.colours(px, 600, 0, 800, 24), "OUTSIDE CAL in the header")
        n, i, f = self.vna.command("marker")[0].split()
        self.assertGreaterEqual(int(f), 800000000, "the lowest SWR isn't taken from the zeros outside")

    def test_averaging_over_sweeps(self):
        self.vna.command("dut errors off")
        self.vna.command("dut noise 0.02")
        self.assertEqual(self.vna.command("avgsweeps"), ["1"])
        self.assertIn("usage: avgsweeps", " ".join(self.vna.command("avgsweeps 3")))
        self.vna.command("marker 1 freq 868000000")

        def spread(sweeps):
            # The same sweep over and over: how much the screen's reading at the marker wanders.
            self.vna.command(f"avgsweeps {sweeps}")
            self.vna.command("scan 700000000 900000000 51 7")  # another range first: a fresh start
            values = []
            for k in range(24):
                self.vna.command(f"scan {self.START} {self.STOP} {self.POINTS} 7")
                if k >= 8:
                    _, re, im = self.vna.command("marker 1 value")[0].split()
                    values.append(complex(float(re), float(im)))
            mean = sum(values) / len(values)
            return (sum(abs(v - mean) ** 2 for v in values) / len(values)) ** 0.5

        one, eight = spread(1), spread(8)
        self.assertLess(eight, one / 2, f"averaging 8 sweeps: {eight:.4f}, none: {one:.4f}")
        # `data` keeps answering as measured.
        self.vna.command("dut noise 0")
        self.vna.command(f"scan {self.START} {self.STOP} {self.POINTS} 7")
        g = complex(*map(float, self.vna.command("data 0")[68].split()))
        self.assertLess(abs(g - self.truth(868e6)[0]), 1e-4, "data unaveraged")

    def test_middle_button_stops_a_scan_for_the_host(self):
        # While it measures for the host it reads nothing but the middle button, and says so.
        self.vna.command("dut middle 12")
        lines = self.vna.command("scan 800000000 900000000 51 7", timeout=20)
        self.assertEqual(lines[-1], "scan: stopped")
        self.assertTrue(5 < len(lines) - 1 < 51, f"{len(lines) - 1} points before the stop")
        px = self.screen()
        self.assertIn(self.rgb565(255, 214, 10), self.colours(px, 0, 462, 800, 478), "the busy line in the status line")
        # Still held from before: the next scan runs whole.
        self.assertEqual(len(self.vna.command("scan 800000000 900000000 21 7", timeout=20)), 21)
        self.vna.command("dut middle -1")

    def test_cw_and_no_tdr(self):
        # The TDR view is gone (the owner doesn't use it): two views, and its commands unknown.
        self.assertIn("usage: view", " ".join(self.vna.command("view tdr")))
        self.assertEqual(self.vna.command("tdr"), ["tdr?"])
        self.assertEqual(self.vna.command("vf"), ["vf?"])
        # CW from the menu: Range, CW, 868 MHz.
        self.calibrate_touch()
        self.press(*self.MENU_TAP)
        self.assertEqual(self.screen()(600, 10), self.rgb565(100, 100, 100), "the menu")
        self.press(*self.button(0))  # Range
        self.press(*self.button(4))  # CW
        for k in [(0, 1), (1, 2), (0, 1)]:  # 8 6 8
            self.press(*self.key(*k))
        self.press(*self.key(1, 3))  # MHz
        self.assertEqual(self.vna.command("sweep")[0].split()[:2], ["868000000", "868000000"])

    @staticmethod
    def fat16_image(path):
        """A small FAT16 volume as the analyser's drive is: 512-byte sectors from sector 0, four
        sectors a cluster, two FATs, 512 root entries; a file, a folder, a deleted entry and a long name."""
        import struct
        sectors, per, reserved, fat_sectors, root = 32767, 4, 1, 32, 512
        img = bytearray(b"\xff" * sectors * 512)
        bs = bytearray(512)
        bs[0:3] = b"\xeb\x3c\x90"
        bs[3:11] = b"MSDOS5.0"
        struct.pack_into("<HBHBHHBHHHII", bs, 11, 512, per, reserved, 2, root, sectors, 0xF8, fat_sectors, 63, 255, 0, 0)
        bs[54:62] = b"FAT16   "
        bs[510:512] = b"\x55\xaa"
        img[0:512] = bs
        data = reserved + 2 * fat_sectors + root // 16
        for f in range(2):  # the FATs: media, end, then the file's two clusters (2 -> 3 -> end), the folder (4)
            fat = bytearray(fat_sectors * 512)
            struct.pack_into("<HHHHH", fat, 0, 0xFFF8, 0xFFFF, 3, 0xFFFF, 0xFFFF)
            img[(reserved + f * fat_sectors) * 512:(reserved + (f + 1) * fat_sectors) * 512] = fat
        rootdir = bytearray(root * 32)
        def entry(i, name, attr, cluster, size):
            struct.pack_into("<11sB10xHHHI", rootdir, i * 32, name, attr, 0, 0, cluster, size)
        entry(0, b"NO NAME    ", 0x08, 0, 0)
        entry(1, b"\xe5LD     TXT", 0x20, 0, 5)
        rootdir[64:96] = b"\x41" + b"x" * 10 + b"\x0f" + b"\x00" * 20  # a long-name piece
        entry(3, b"UPDATE  BIN", 0x20, 2, 4000)
        entry(4, b"FILE       ", 0x10, 4, 0)
        img[(reserved + 2 * fat_sectors) * 512:data * 512] = rootdir
        img[data * 512:(data + 8) * 512] = bytes(range(256)) * 16
        with open(path, "wb") as f:
            f.write(img)
        return img

    def test_reading_the_drive(self):
        self.assertIn("drive: the flash didn't answer", self.vna.command("drive"))
        path = os.path.join(os.path.dirname(SERVER_5), "drive-test.img")
        img = self.fat16_image(path)
        self.vna.command(f"dut drive load {path}")
        lines = self.vna.command("drive")
        self.assertEqual(lines[0], "id EF14")
        self.assertEqual(lines[1], "fat16, 32767 sectors, 4 a cluster, 8167 clusters, 2 FATs of 32, root at 65 (512 entries), data at 97")
        self.assertEqual(lines[2:], ["UPDATE.BIN 4000", "FILE folder"], "the file and the folder only")
        # Raw sectors, framed as capture: the echo, the bytes, the prompt.
        os.write(self.vna.fd, b"drive read 97 2\r")
        want = len(b"drive read 97 2\r\n") + 1024 + len(PROMPT)
        buf, end = b"", time.monotonic() + 5
        while len(buf) < want and time.monotonic() < end:
            if select.select([self.vna.fd], [], [], 1)[0]:
                buf += os.read(self.vna.fd, 65536)
        self.assertEqual(buf[len(b"drive read 97 2\r\n"):-len(PROMPT)], bytes(img[97 * 512:99 * 512]))
        self.assertIn("usage: drive", " ".join(self.vna.command("drive write 1")))
        os.remove(path)

    @staticmethod
    def analyser_layout_image():
        """2 MB as on the analyser (docs/firmware-hardware.md, section 6): FAT16 that says 32768
        sectors, 1 sector a cluster, one FAT of 135 sectors, 512 root entries, data from sector 168;
        folders and files where macOS left them, long names, a deleted entry, a file at cluster 192."""
        import struct
        img = bytearray(b"\xff" * (2 << 20))
        bs = bytearray(512)
        bs[0:3] = b"\xeb\x3c\x90"
        bs[3:11] = b"MSDOS5.0"
        struct.pack_into("<HBHBHHBHHHII", bs, 11, 512, 1, 1, 1, 512, 32768, 0xF8, 135, 63, 255, 0, 0)
        bs[54:62] = b"FAT     "
        bs[510:512] = b"\x55\xaa"
        img[0:512] = bs
        fat = bytearray(135 * 512)
        def chain(first, n):
            for c in range(first, first + n):
                struct.pack_into("<H", fat, c * 2, c + 1 if c < first + n - 1 else 0xFFFF)
        struct.pack_into("<HH", fat, 0, 0xFFF8, 0xFFFF)
        for first, n in [(2, 1), (3, 1), (4, 1), (5, 1), (6, 1), (7, 8), (192, 1), (1795, 1)]:
            chain(first, n)
        img[512:136 * 512] = fat
        def ent(name, attr, cluster, size):
            return struct.pack("<11sB10xHHHI", name, attr, 0x21, 0, cluster, size)
        lfn = b"\x41" + b"x\x00" * 5 + b"\x0f\x00\x00" + b"x\x00" * 6 + b"\x00\x00" + b"x\x00" * 2
        root = lfn + ent(b"SYSTEM~1   ", 0x16, 2, 0) + lfn + ent(b"FSEVEN~3   ", 0x12, 5, 0) + b"\xe5" + bytes(31) \
            + lfn + ent(b"_UPDAT~6BIN", 0x22, 7, 4096) + ent(b"NEAR    DAT", 0x20, 1795, 100)
        img[136 * 512:168 * 512] = bytes(32 * 512)  # formatted: zeros, so the first zero entry ends it
        img[136 * 512:136 * 512 + len(root)] = root
        img[168 * 512:4096 * 512] = bytes(3928 * 512)
        def sec(c): return 166 + c
        img[sec(2) * 512:sec(2) * 512 + 128] = ent(b".          ", 0x10, 2, 0) + ent(b"..         ", 0x10, 0, 0) \
            + ent(b"WPSETT~1DAT", 0x20, 3, 12) + ent(b"INDEXE~1   ", 0x20, 4, 76)
        img[sec(5) * 512:sec(5) * 512 + 128] = ent(b".          ", 0x10, 5, 0) + ent(b"..         ", 0x10, 0, 0) \
            + ent(b"FSEVEN~2   ", 0x20, 6, 36) + ent(b"FAR     DAT", 0x20, 192, 300)
        for c, text in [(3, b"x" * 12), (4, b"i" * 76), (6, b"f" * 36), (192, b"far" * 100), (1795, b"n" * 100)]:
            img[sec(c) * 512:sec(c) * 512 + len(text)] = text
        img[sec(7) * 512:sec(15) * 512] = bytes(range(256)) * 16
        return img

    @staticmethod
    def fsck(img):
        """Checks a FAT16 volume as a disk checker would: every chain valid and claimed once, each
        file's chain as long as its size needs. Returns (problems, lost clusters, {path: bytes})."""
        import struct
        spc, reserved, fats, root_entries = img[13], struct.unpack_from("<H", img, 14)[0], img[16], struct.unpack_from("<H", img, 17)[0]
        fat_sectors = struct.unpack_from("<H", img, 22)[0]
        root = reserved + fats * fat_sectors
        data = root + root_entries // 16
        chip = len(img) // 512
        ncl = min((chip - data) // spc + 2, fat_sectors * 256)
        fat = struct.unpack_from(f"<{fat_sectors * 256}H", img, reserved * 512)
        for f in range(1, fats):
            if img[(reserved + f * fat_sectors) * 512:(reserved + (f + 1) * fat_sectors) * 512] != img[reserved * 512:(reserved + fat_sectors) * 512]:
                return [f"FAT copy {f} differs"], set(), {}
        problems, owner, files = [], {}, {}
        def walk_chain(c, who):
            out = []
            while True:
                if not 2 <= c < ncl:
                    problems.append(f"{who}: cluster {c} outside the volume"); return out
                if c in owner:
                    problems.append(f"{who}: cluster {c} also in {owner[c]}"); return out
                owner[c] = who
                out.append(c)
                n = fat[c]
                if n >= 0xFFF8: return out
                if n in (0, 1) or n == 0xFFF7:
                    problems.append(f"{who}: cluster {c} -> {n:#x}"); return out
                c = n
        def entries(raw, path):
            for e in range(len(raw) // 32):
                p = raw[e * 32:e * 32 + 32]
                if p[0] == 0: return
                if p[0] == 0xE5 or p[11] == 0x0F or p[11] & 0x08 or p[0] == 0x2E: continue
                name = p[:8].rstrip(b" ").decode("latin-1") + ("." + p[8:11].rstrip(b" ").decode("latin-1") if p[8] != 0x20 else "")
                first, size = struct.unpack_from("<H", p, 26)[0], struct.unpack_from("<I", p, 28)[0]
                who = path + "/" + name
                if p[11] & 0x10:
                    cl = walk_chain(first, who)
                    entries(b"".join(img[(data + (c - 2) * spc) * 512:(data + (c - 1) * spc) * 512] for c in cl), who)
                else:
                    cl = walk_chain(first, who) if size else []
                    if len(cl) != -(-size // (512 * spc)):
                        problems.append(f"{who}: {len(cl)} clusters for {size} bytes")
                    files[who] = b"".join(img[(data + (c - 2) * spc) * 512:(data + (c - 1) * spc) * 512] for c in cl)[:size]
        entries(img[root * 512:data * 512], "")
        lost = {c for c in range(2, ncl) if fat[c] and c not in owner}
        return problems, lost, files

    def drive_writes(self):
        words = " ".join(self.vna.command("dut drive writes")).split()
        return {int(words[i]): int(words[i + 1]) for i in range(0, len(words), 2)}

    def mtools_read(self, img, name):
        """The file as mtools reads it, from the 16 MB the volume says it has (2 MB eight times)."""
        d = os.path.dirname(SERVER_5)
        sixteen = os.path.join(d, "drive-16.img")
        with open(sixteen, "wb") as f:
            f.write(bytes(img) * 8)
        env = dict(os.environ, MTOOLS_SKIP_CHECK="1")
        listing = subprocess.run(["mdir", "-i", sixteen, "-b", "::"], capture_output=True, text=True, env=env).stdout
        got = subprocess.run(["mtype", "-i", sixteen, "::" + name], capture_output=True, env=env).stdout
        os.remove(sixteen)
        return listing, got

    def test_writing_the_drive(self):
        import random
        d = os.path.dirname(SERVER_5)
        img_path, out_path, check_path, file_path = (os.path.join(d, n) for n in ("drive-w.img", "drive-w-out.img", "drive-w-check.img", "drive-w.bin"))
        payload = bytes(random.Random(5).randrange(256) for _ in range(90001))
        with open(file_path, "wb") as f:
            f.write(payload)
        sources = [("the analyser's layout", self.analyser_layout_image())]
        real = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "drive", "drive-2026-12-12.img")
        if os.path.exists(real):
            sources.append(("the copy of the analyser's drive", bytearray(open(real, "rb").read())))
        for label, img in sources:
            with self.subTest(label):
                before_problems, before_lost, before_files = self.fsck(img)
                self.assertEqual((before_problems, before_lost), ([], set()), "the starting volume is clean")
                with open(img_path, "wb") as f:
                    f.write(img)
                self.vna.command(f"dut drive load {img_path}")
                self.assertEqual(self.vna.command(f"dut drive create update.bin {file_path}"), ["ok"])
                self.vna.command(f"dut drive save {out_path}")
                after = open(out_path, "rb").read()
                problems, lost, files = self.fsck(after)
                self.assertEqual((problems, lost), ([], set()))
                self.assertEqual(files.pop("/UPDATE.BIN"), payload)
                self.assertEqual(files, before_files, "every other file as it was")
                writes = self.drive_writes()
                self.assertNotIn(0, writes, "block 0 (the boot sector) never written")
                import struct
                root = after[136 * 512:168 * 512]
                entry = next(root[i:i + 32] for i in range(0, len(root), 32) if root[i:i + 11] == b"UPDATE  BIN")
                first = struct.unpack_from("<H", entry, 26)[0]
                self.assertEqual((166 + first) % 8, 0, "the file starts on a block")
                if label == "the analyser's layout":
                    self.assertEqual(first, 1802, "past the block NEAR.DAT is in")
                self.assertTrue(all(b < 512 and n == 1 for b, n in writes.items()), writes)
                listing, got = self.mtools_read(after, "UPDATE.BIN")
                self.assertIn("UPDATE.BIN", listing.upper())
                self.assertEqual(got, payload, "mtools reads the same bytes")
                self.assertIn("UPDATE.BIN 90001", self.vna.command("drive"))
                # Refused, with nothing written: the same name again; too big; a wrong CRC; a bad name.
                for args, why in [(f"update.bin {file_path}", "already there"),
                                  (f"update2.bin {file_path} 12345678", "didn't arrive whole"),
                                  (f"toolongname.bin {file_path}", "not an 8.3 name")]:
                    self.vna.command(f"dut drive load {out_path}")
                    self.assertIn(why, self.vna.command(f"dut drive create {args}")[0])
                    self.vna.command(f"dut drive save {check_path}")
                    _, lost2, files2 = self.fsck(open(check_path, "rb").read())
                    self.assertEqual((lost2, files2.get("/UPDATE.BIN")), (set(), payload))
                    self.assertEqual({b for b in self.drive_writes()} - set(range(200, 512)), set(), "only free data blocks written")
                big = os.path.join(d, "drive-big.bin")
                with open(big, "wb") as f:
                    f.write(bytes(1100 * 1024))  # more than the 1 MB above block 0's FAT entries
                self.vna.command(f"dut drive load {out_path}")
                self.assertIn("no room", self.vna.command(f"dut drive create big.bin {big}")[0])
                self.assertEqual(self.drive_writes(), {})
                os.remove(big)
                # A power loss at each block write: before the FAT, the volume as it was; during the
                # FAT, clusters marked used and no file (lost, harmless); during the directory, that
                # one block of the root gone, and nothing outside it touched.
                n_writes = len(writes)
                for cut in range(n_writes):
                    self.vna.command(f"dut drive load {img_path}")
                    self.vna.command(f"dut drive fail {cut}")
                    self.assertNotEqual(self.vna.command(f"dut drive create update.bin {file_path}"), ["ok"])
                    self.vna.command(f"dut drive save {out_path}")
                    cutimg = open(out_path, "rb").read()
                    if cut < n_writes - 2:
                        self.assertEqual(self.fsck(cutimg), ([], set(), before_files), f"cut {cut}: during the data")
                    elif cut == n_writes - 2:
                        problems, lost, files = self.fsck(cutimg)
                        self.assertEqual((problems, files), ([], before_files), f"cut {cut}: during the FAT")
                    else:
                        written = self.drive_writes()
                        self.assertIn(17, written, "the root directory's first block, written last")
                        self.assertEqual(cutimg[17 * 4096:18 * 4096], b"\xff" * 4096)
                        for b in range(512):
                            if b not in written:
                                self.assertEqual(cutimg[b * 4096:(b + 1) * 4096], bytes(img[b * 4096:(b + 1) * 4096]), f"block {b}")
        for p in (img_path, out_path, check_path, file_path):
            os.remove(p)

    def read_until(self, ends, timeout=10):
        """Up to and with the first `ends`; what came after it stays for the next read."""
        buf, end = getattr(self, "_rx", b""), time.monotonic() + timeout
        while ends not in buf:
            self.assertTrue(time.monotonic() < end and select.select([self.vna.fd], [], [], end - time.monotonic())[0],
                            f"waiting for {ends!r}, got {buf[-200:]!r}")
            buf += os.read(self.vna.fd, 65536)
        k = buf.index(ends) + len(ends)
        self._rx = buf[k:]
        return buf[:k]

    def send_update(self, data, crc=None, stop_after=None):
        """`update` as the Mac sends it; the reply lines after "ready" (or the refusal)."""
        import zlib
        crc = zlib.crc32(data) if crc is None else crc
        os.write(self.vna.fd, f"update {len(data)} {crc:08x}\r".encode())
        first = self.read_until(b"\r\n", 5)  # the echo
        line = self.read_until(b"\r\n", 5).decode().strip()
        if line != "ready":
            self.read_until(PROMPT)
            return [line]
        for k in range(0, len(data), 256):
            if stop_after is not None and k >= stop_after:
                break
            os.write(self.vna.fd, data[k:k + 256])
            reply = self.read_until(b"\r\n", 10).decode().strip()
            if reply != "ok":
                self.read_until(PROMPT)
                return [reply]
        tail = self.read_until(PROMPT, 15).decode()[:-len(PROMPT)]
        return [l.strip() for l in tail.split("\r\n") if l.strip()]

    def test_sweeps_as_files(self):
        d = os.path.dirname(SERVER_5)
        img_path, out_path = os.path.join(d, "drive-f.img"), os.path.join(d, "drive-f-out.img")
        img = self.analyser_layout_image()
        with open(img_path, "wb") as f:
            f.write(img)
        _, _, before_files = self.fsck(img)
        self.vna.command(f"dut drive load {img_path}")
        self.assertIn("no sweep on the screen", " ".join(self.vna.command("file save")))
        self.assertEqual(self.drive_writes(), {}, "nothing written for it")
        # A corrected 801-point sweep in parts as the app takes it, with a delay on the screen.
        self.vna.command("dut errors off")
        self.vna.command("dut antenna")
        self.vna.command("edelay 1500")
        measured = []
        for k in range(4):
            start = 768000000 + k * 50000000
            measured += self.vna.command(f"scan {start} {start + 49750000} 200 7", timeout=30)
        self.assertEqual(self.vna.command("file save"), ["SWEEP001.S2P"])
        files = self.vna.command("files")
        self.assertIn("NEAR.DAT 100", files, "the other plain files listed")
        self.assertNotIn("SYSTEM~1", " ".join(files), "not folders")
        size = int(next(l for l in files if l.startswith("SWEEP001.S2P")).split()[1])
        free = int(files[-1].split()[1])
        # Read back over USB as the app does: exactly size bytes, framed as capture.
        os.write(self.vna.fd, b"file read SWEEP001.S2P\r")
        echo = b"file read SWEEP001.S2P\r\n"
        got = self.read_until(PROMPT, 10)
        text = got[len(echo):-len(PROMPT)]
        self.assertEqual(len(text), size)
        self.vna.command(f"dut drive save {out_path}")
        after = open(out_path, "rb").read()
        problems, lost, on_drive = self.fsck(after)
        self.assertEqual((problems, lost), ([], set()))
        self.assertEqual(on_drive.pop("/SWEEP001.S2P"), text, "the same bytes on the drive")
        self.assertEqual(on_drive, before_files, "every other file as it was")
        # As measured, the delay taken out: within the screen's resolution of what scan printed.
        sweep = vna.read_touchstone(text.decode())
        self.assertEqual(len(sweep), 800)
        worst = 0
        for line, f, s11, s21 in zip(measured, sweep.freqs, sweep.s11, sweep.s21):
            n = line.split()
            self.assertEqual(int(n[0]), round(f))
            worst = max(worst, abs(complex(float(n[1]), float(n[2])) - s11))
        self.assertLess(worst, 3e-4, f"S11 within the screen's 1/8192: {worst}")
        self.assertTrue(text.startswith(b"! VMAT VNA open firmware open-0.5.10-i5"), text[:60])
        self.vna.command("edelay 0")
        # Numbered on; then deleted, its clusters free again; another program's file refused.
        self.assertEqual(self.vna.command("file save"), ["SWEEP002.S2P"])
        free2 = int(self.vna.command("files")[-1].split()[1])
        self.assertLess(free2, free)
        self.assertEqual(self.vna.command("file delete SWEEP001.S2P"), [])
        self.assertIn("file delete: no such file", " ".join(self.vna.command("file delete SWEEP001.S2P")))
        # Files whose FAT entries are in block 0 (macOS's, the stock firmware's) and folders aren't.
        written = self.drive_writes()
        for name, why in (("_UPDAT~6.BIN", "delete it on the Mac"), ("SYSTEM~1", "no such file")):
            self.assertIn(why, " ".join(self.vna.command(f"file delete {name}")), name)
        self.assertEqual(self.drive_writes(), written, "nothing written for them")
        self.vna.command(f"dut drive save {out_path}")
        problems, lost, on_drive = self.fsck(open(out_path, "rb").read())
        self.assertEqual((problems, lost), ([], set()))
        self.assertEqual(set(on_drive) - set(before_files), {"/SWEEP002.S2P"})
        self.assertEqual(self.vna.command("file save"), ["SWEEP003.S2P"], "numbered past the highest")
        # Saved until refused: what is left still takes an update.bin.
        names = []
        for _ in range(40):
            reply = self.vna.command("file save")
            if reply[0].startswith("file save:"):
                self.assertIn("kept free for firmware updates", reply[0])
                break
            names.append(reply[0])
        else:
            self.fail("never refused")
        self.vna.command(f"dut drive save {out_path}")
        full = open(out_path, "rb").read()
        image = open(os.path.join(d, "..", "image5", "update.bin"), "rb").read()
        self.assertEqual(self.send_update(image)[-1], "update: written; `restart` installs it")
        # While it waits, the FAT isn't rewritten for anything else; it may go itself.
        written = self.drive_writes()
        self.assertIn("update is waiting", " ".join(self.vna.command("file save")))
        self.assertIn("update is waiting", " ".join(self.vna.command(f"file delete {names[0]}")))
        self.assertEqual(self.drive_writes(), written, "nothing written meanwhile")
        self.assertEqual(self.vna.command("file delete update.bin"), [])
        self.vna.command(f"dut drive save {img_path}")
        problems, lost, on_drive = self.fsck(open(img_path, "rb").read())
        self.assertEqual((problems, lost, "/UPDATE.BIN" in on_drive), ([], set(), False))
        # A power loss in a delete harms only the block being written: the root's first block (the
        # entry goes first), or then the FAT's (block 1, where every chain this firmware writes is).
        for cut, damaged in ((0, {17}), (1, {1, 17})):
            self.vna.command(f"dut drive load {out_path}")
            self.vna.command(f"dut drive fail {cut}")
            self.assertIn("file delete:", " ".join(self.vna.command(f"file delete {names[0]}")))
            self.vna.command(f"dut drive save {img_path}")
            cutimg = open(img_path, "rb").read()
            changed = {b for b in range(512) if cutimg[b * 4096:(b + 1) * 4096] != full[b * 4096:(b + 1) * 4096]}
            self.assertEqual(changed, damaged, f"cut at write {cut}")
        for p in (img_path, out_path):
            os.remove(p)

    def test_update_over_usb(self):
        d = os.path.dirname(SERVER_5)
        img_path, out_path = os.path.join(d, "drive-u.img"), os.path.join(d, "drive-u-out.img")
        image = open(os.path.join(d, "..", "image5", "update.bin"), "rb").read()
        with open(img_path, "wb") as f:
            f.write(self.analyser_layout_image())
        self.assertIn("the flash didn't answer", self.send_update(image)[0])
        self.vna.command(f"dut drive load {img_path}")
        self.assertIn("usage: update", " ".join(self.vna.command("update 100 0")))
        self.assertIn("usage: update", " ".join(self.vna.command(f"update {300 * 1024} 0")))
        self.assertIn("usage: update", " ".join(self.vna.command("update 2000 xyz")))
        # Not firmware: refused at the first piece, nothing referred to.
        self.assertIn("stack isn't in RAM", self.send_update(bytes(4096))[0])
        bad_start = bytearray(image)
        bad_start[4:8] = (0x08000101).to_bytes(4, "little")
        self.assertIn("start isn't inside it", self.send_update(bytes(bad_start))[0])
        # A wrong CRC, and a host that stops: no file.
        self.assertIn("didn't arrive whole", self.send_update(image, crc=0x12345678)[-1])
        self.assertIn("stopped coming", self.send_update(image, stop_after=4096)[-1])
        self.vna.command(f"dut drive save {out_path}")
        problems, lost, files = self.fsck(open(out_path, "rb").read())
        self.assertEqual((problems, lost, "/UPDATE.BIN" in files), ([], set(), False))
        # The real thing.
        t0 = time.monotonic()
        self.assertEqual(self.send_update(image)[-1], "update: written; `restart` installs it")
        self.vna.command(f"dut drive save {out_path}")
        problems, lost, files = self.fsck(open(out_path, "rb").read())
        self.assertEqual((problems, lost), ([], set()))
        self.assertEqual(files["/UPDATE.BIN"], image)
        self.assertIn(f"UPDATE.BIN {len(image)}", self.vna.command("drive"))
        if SCREENSHOT:
            self.save(self.screen(), SCREENSHOT.replace(".png", "-updated.png"))
        self.assertIn("already there", self.send_update(image)[0])
        self.assertEqual(self._rx, b"")
        self.assertEqual(self.vna.command("restart"), ["restarting"])
        self.assertEqual(self.vna.command("dut drive restarts"), ["1"])
        # vna.py's own driver: its checks, then the same again from a clean drive.
        self.assertTrue(self.vna.can_update)
        for bad in (bytes(512), bytes(4096), bytes(bad_start)):
            self.assertRaises(ValueError, self.vna.check_firmware, bad)
        self.vna.command(f"dut drive load {img_path}")
        seen = []
        self.vna.update(image, progress=lambda done, total: seen.append(done))
        self.assertEqual(seen[-1], len(image))
        self.assertIn(f"UPDATE.BIN {len(image)}", self.vna.command("drive"))
        self.assertRaisesRegex(vna.DeviceRefused, "already there", self.vna.update, image)
        self.vna.restart()
        self.assertIsNone(self.vna.fd)
        print(f"  update of {len(image)} bytes on the host: {time.monotonic() - t0:.1f} s", file=sys.stderr)
        for p in (img_path, out_path):
            os.remove(p)

    def test_a_calibration_that_doesnt_fit_is_done_again(self):
        self.vna.command("touch cal")
        for x, y in self.CROSSES[:3]:
            self.press(x, y)
        self.press(400, 240)  # the fourth tap far from its cross
        self.assertEqual(self.vna.command("touch")[0], "not calibrated")
        self.vna.command("dut idle 70")
        self.assertEqual(self.screen()(80 - 15, 80), self.rgb565(240, 240, 240), "the first cross again")

    def test_a_scan_doesnt_draw_over_the_calibration(self):
        self.vna.command("touch cal")
        self.vna.command("scan 800000000 940000000 101 7")
        px = self.screen()
        self.assertEqual(px(80 - 15, 80), self.rgb565(240, 240, 240))
        self.assertNotIn(self.rgb565(60, 60, 60), self.colours(px, self.LEFT, self.S11_TOP, self.LEFT + 300, self.S11_TOP + 100), "no grid")

    def test_it_sweeps_by_itself(self):
        self.vna.command("dut errors off")
        self.vna.command("scan 800000000 940000000 101 7")  # the antenna
        antenna = self.screen()
        self.vna.command("dut open")
        self.vna.command("pause")
        self.vna.command("dut idle 250")
        paused = self.screen()
        self.assertTrue(all(antenna(x, y) == paused(x, y) for y in range(0, 480, 4) for x in range(0, 800, 4)), "paused: nothing drawn")
        self.vna.command("resume")
        self.vna.command("dut idle 60")  # part of a sweep of 101 points
        part = self.screen()
        self.assertTrue(all(antenna(x, y) == part(x, y) for y in range(0, 480, 4) for x in range(0, 800, 4)), "not yet")
        self.vna.command("dut idle 45")
        px = self.screen()
        # Its own sweep of the same range, with the open on now: |S11| along the top of its plot.
        s11 = self.rgb565(255, 214, 10)
        self.assertEqual({px(self.LEFT + 300, y) for y in range(self.S11_TOP, self.S11_TOP + 3)} & {s11}, {s11}, "the open at 0 dB")
        # A scan by the host starts its own sweep again from the beginning.
        self.vna.command("dut antenna")
        self.vna.command("dut idle 60")
        self.vna.command("scan 800000000 940000000 101 7")
        self.vna.command("dut open")
        self.vna.command("dut idle 60")
        mid = self.screen()
        self.assertNotIn(s11, {mid(self.LEFT + 300, y) for y in range(self.S11_TOP, self.S11_TOP + 3)}, "the host's scan still shown")

    def test_a_raw_scan_says_so(self):
        self.vna.command("scan 800000000 940000000 101 23")  # bit 16: raw
        px = self.screen()
        self.assertIn(self.rgb565(255, 120, 90), self.colours(px, 700, 0, 800, 24), "RAW in the header")

    def test_a_stopped_scan_leaves_the_screen(self):
        self.vna.command("scan 800000000 940000000 101 7")
        before = self.screen()
        self.vna.command("dut slow 20000")
        os.write(self.vna.fd, b"scan 700000000 900000000 301 7\r")
        time.sleep(0.3)
        os.write(self.vna.fd, b"\x03")
        self.assertIn(b"scan: stopped", self.vna._read_reply(3))
        self.vna.command("dut slow 0")
        after = self.screen()
        # Above the status line, which the analyser's main loop redraws (here it says what the scan did).
        self.assertTrue(all(before(x, y) == after(x, y) for y in range(0, 460, 7) for x in range(0, 800, 7)))


if __name__ == "__main__":
    SERVER = sys.argv.pop(1)
    SERVER_1 = sys.argv.pop(1)
    SERVER_3 = sys.argv.pop(1)
    SERVER_4 = sys.argv.pop(1)
    SERVER_5 = sys.argv.pop(1)
    if len(sys.argv) > 1 and sys.argv[1].endswith(".png"):
        SCREENSHOT = sys.argv.pop(1)
    result = unittest.main(exit=False, verbosity=0).result
    n = result.testsRun
    bad = len(result.failures) + len(result.errors)
    print(f"{'FAIL' if bad else 'ok  '} test_shell: {n} tests" + (f", {bad} failed" if bad else ""))
    sys.exit(1 if bad else 0)
