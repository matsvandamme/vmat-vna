"""The firmware's shell, compiled for the Mac with a simulated receiver and served on a
pseudo-terminal (tests/host_shell.c): its framing is checked against what the stock firmware does
(docs/device-protocol.md), and vna.py's driver is run against it.

    python3 tests/test_shell.py path/to/host_shell path/to/host_shell_image1
"""
import os
import re
import select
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
        self.assertEqual(self.talk("version\r"), b"version\r\nopen-0.1.0-i2\r\nch> ", "echo, reply, CR LF, prompt")
        self.assertEqual(self.talk("bogus\r"), b"bogus\r\nbogus?\r\nch> ")
        self.assertEqual(self.talk("versx\bion\r"), b"versx\b \bion\r\nopen-0.1.0-i2\r\nch> ", "backspace")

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
        self.assertEqual(self.vna.identity["firmware"], "open-0.1.0-i2")
        self.assertEqual(len(self.vna.identity["serial"]), 24)
        self.assertEqual(self.vna.battery_volts(), 3.91)
        self.assertEqual(self.vna.device_calibration(), [])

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
                self.assertEqual(v.identity["firmware"], "open-0.1.0-i1")
                self.assertEqual(v.sweep_range(), (50000, 900000000, 101))
                self.assertEqual(v.device_calibration(), [])
                self.assertIn("scan?", " ".join(v.command("scan 1000000 2000000 11 7")), "no measuring in image 1")
        finally:
            proc.kill()
            proc.wait()
            proc.stdout.close()


if __name__ == "__main__":
    SERVER = sys.argv.pop(1)
    SERVER_1 = sys.argv.pop(1)
    result = unittest.main(exit=False, verbosity=0).result
    n = result.testsRun
    bad = len(result.failures) + len(result.errors)
    print(f"{'FAIL' if bad else 'ok  '} test_shell: {n} tests" + (f", {bad} failed" if bad else ""))
    sys.exit(1 if bad else 0)
