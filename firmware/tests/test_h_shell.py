"""The NanoVNA-H open firmware's shell, compiled for the Mac with a simulated H and served on a
pseudo-terminal (tests/h_host_shell.c): its replies are checked, and vna.py's driver is run
against it as it would run against the analyser.

    python3 tests/test_h_shell.py path/to/h_host_shell_1 ... path/to/h_host_shell_5 [screen.png]
"""
import os
import select
import subprocess
import sys
import time
import tty
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, ROOT)
import vna  # noqa: E402

SERVERS = {}
PROMPT = b"ch> "


class Served(unittest.TestCase):
    IMAGE = 3

    @classmethod
    def setUpClass(cls):
        cls.proc = subprocess.Popen([SERVERS[cls.IMAGE]], stdout=subprocess.PIPE, text=True)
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
        self.talk("\r")
        self.talk("dut load\r")
        self.talk("dut errors on\r")
        self.talk("dut fail off\r")

    def talk(self, text, timeout=10):
        os.write(self.fd, text.encode())
        buf = b""
        end = time.monotonic() + timeout
        while not buf.endswith(PROMPT):
            left = end - time.monotonic()
            self.assertGreater(left, 0, f"no prompt after {text!r}: {buf!r}")
            if select.select([self.fd], [], [], left)[0]:
                buf += os.read(self.fd, 65536)
        return buf

    def lines(self, cmd):
        """The reply lines of one command, without the echo and the prompt."""
        out = self.talk(cmd + "\r").decode().split("\r\n")
        self.assertEqual(out[0], cmd, "the command echoed")
        self.assertEqual(out[-1], "ch> ")
        return out[1:-1]


class Image3(Served):
    IMAGE = 3

    def test_identity(self):
        self.assertEqual(self.lines("version"), ["open-h-0.1.1-i3"])
        info = dict(line.split(":", 1) for line in self.lines("info"))
        info = {k.strip(): v.strip() for k, v in info.items()}
        self.assertEqual(info["Board"], "NanoVNA-H", "the word software knows an H by")
        self.assertNotIn("[p:", info["Version"], "nothing that reads as DiSlord's firmware")
        self.assertTrue(info["Firmware"].startswith("VMAT open firmware for the NanoVNA-H, image 3"))
        self.assertEqual(info["License"], "GPL-3.0-or-later")
        self.assertIn("Chips", info)

    def test_scan_mask(self):
        out = self.lines("scan 100000000 900000000 11 7")
        self.assertEqual(len(out), 11)
        freqs = [int(line.split()[0]) for line in out]
        self.assertEqual(freqs, [100000000 + 80000000 * i for i in range(11)])
        self.assertTrue(all(len(line.split()) == 5 for line in out))
        self.assertTrue(all(len(line.split()) == 3 for line in self.lines("scan 100000000 900000000 11 3")))
        self.assertTrue(all(len(line.split()) == 2 for line in self.lines("scan 100000000 900000000 11 4")))
        self.assertTrue(all(len(line.split()) == 1 for line in self.lines("scan 100000000 900000000 11 1")))
        # 16 and 32 (DiSlord's electrical delay and S21 offset) are taken and change nothing.
        self.assertEqual(len(self.lines("scan 100000000 900000000 11 55")), 11)

    def test_silent_scan_then_read_back(self):
        """As hugen79's firmware: `scan` without a mask answers nothing; `frequencies` and `data`
        give the scan."""
        self.assertEqual(self.lines("scan 50000 1500000000 101"), [])
        freqs = [int(x) for x in self.lines("frequencies")]
        self.assertEqual((len(freqs), freqs[0], freqs[-1]), (101, 50000, 1500000000))
        self.assertEqual(len(self.lines("data 0")), 101)
        self.assertEqual(len(self.lines("data 1")), 101)
        self.assertEqual(self.lines("data 9"), ["usage: data [array]"])

    def test_refused(self):
        usage = ["usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]"]
        for cmd in ("scan 1", "scan 10000 900000000", "scan 900000000 100000000", "scan 100000000 1600000000",
                    "scan 100000000 900000000 102", "scan 100000000 900000000 0", "scan 100000000 900000000 11 64",
                    "scan a b", "scan 100000000 900000000 -5"):
            self.assertEqual(self.lines(cmd), usage, cmd)
        self.talk("dut fail on\r")
        self.assertEqual(self.lines("scan 100000000 900000000 11 7"), ["scan: the receiver didn't answer"])

    def test_sweep(self):
        self.assertEqual(self.lines("sweep 200000000 400000000 51"), [])
        self.assertEqual(self.lines("sweep"), ["200000000 400000000 51"])
        # Zeros leave a value as it is: DiSlord's `sweep 0 0 101`.
        self.lines("sweep 0 0 101")
        self.assertEqual(self.lines("sweep"), ["200000000 400000000 101"])
        self.lines("sweep 300000000")
        self.assertEqual(self.lines("sweep"), ["300000000 400000000 101"])
        self.assertEqual(self.lines("sweep 500000000 400000000"), ["usage: sweep {start(Hz)} [stop(Hz)] [points]"])
        self.assertEqual(self.lines("sweep"), ["300000000 400000000 101"])
        # A scan doesn't move it.
        self.lines("scan 100000000 900000000 11 1")
        self.assertEqual(self.lines("sweep"), ["300000000 400000000 101"])

    def test_ctrl_c_stops_a_scan(self):
        os.write(self.fd, b"scan 50000 1500000000 101 7\r\x03")
        buf = b""
        end = time.monotonic() + 10
        while not buf.endswith(PROMPT) and time.monotonic() < end:
            if select.select([self.fd], [], [], 1)[0]:
                buf += os.read(self.fd, 65536)
        points = [line for line in buf.decode().split("\r\n")[1:-1]]
        self.assertLess(len(points), 101, "stopped before the end")
        self.assertEqual(self.lines("version"), [f"open-h-0.1.1-i{self.IMAGE}"], "and the shell in step afterwards")

    def calibrate(self, start=100000000, stop=900000000, points=101, isoln=True):
        self.lines(f"sweep {start} {stop} {points}")
        self.lines("cal reset")
        for dut, step in (("open", "open"), ("short", "short"), ("load", "load"), ("thru", "thru")) + ((("none", "isoln"),) if isoln else ()):
            self.talk(f"dut {dut}\r")
            self.assertEqual(self.lines(f"cal {step}"), [], step)
        self.assertEqual(self.lines("cal done"), [])

    def readings(self, cmd):
        return [[complex(float(a), float(b)) for a, b in zip(line.split()[1::2], line.split()[2::2])] for line in self.lines(cmd)]

    def test_calibration(self):
        self.calibrate()
        self.assertEqual(self.lines("cal"), ["load open short thru isoln cal'ed"])
        for dut, s11, s21 in (("load", 0, 0), ("open", 1, 0), ("short", -1, 0)):
            self.talk(f"dut {dut}\r")
            for r, t in self.readings("scan 100000000 900000000 21 7"):
                self.assertAlmostEqual(abs(r - s11), 0, places=4, msg=dut)
                self.assertAlmostEqual(abs(t - s21), 0, places=4, msg=dut)
        # The through it was calibrated with reads 1: its cable is part of the calibration.
        self.talk("dut thru\r")
        for r, t in self.readings("scan 100000000 900000000 21 7"):
            self.assertAlmostEqual(abs(t - 1), 0, places=4)
        # Between the calibration's points: interpolated, close.
        self.talk("dut antenna\r")
        raw = self.readings("scan 100000001 899999999 7 15")
        corrected = self.readings("scan 100000001 899999999 7 7")
        self.assertTrue(all(abs(c[0]) < 1.01 for c in corrected))
        self.assertNotEqual(raw, corrected, "mask 8: raw")
        # Outside it: zeros, so a corrected scan can't pass for a measurement.
        self.assertEqual(self.readings("scan 950000000 1000000000 3 3"), [[0j]] * 3)
        # Off and on.
        self.lines("cal off")
        self.assertEqual(self.lines("cal"), ["load open short thru isoln"])
        self.assertEqual(self.readings("scan 100000001 899999999 7 3"), [[r[0]] for r in raw])
        self.lines("cal on")
        self.assertEqual(self.lines("cal"), ["load open short thru isoln cal'ed"])

    def test_calibration_refusals(self):
        self.lines("cal reset")
        self.assertEqual(self.lines("cal"), ["none"])
        self.assertEqual(self.lines("cal on"), ["cal on: no calibration to switch on"])
        self.lines("sweep 100000000 900000000 51")
        self.talk("dut open\r")
        self.lines("cal open")
        self.assertEqual(self.lines("cal done"), ["cal done: the calibration needs open, short and load"])
        self.lines("sweep 100000000 800000000 51")
        self.assertEqual(self.lines("cal short"), ["cal short: the sweep changed since the last standard: cal reset first"])
        self.lines("sweep 100000000 900000000 51")
        self.talk("dut open\r")  # an "open" as the short and the load too: nothing to solve
        self.lines("cal short")
        self.lines("cal load")
        self.assertEqual(self.lines("cal done"), ["cal done: open, short and load read too much alike"])
        self.assertEqual(self.lines("cal bogus"), ["usage: cal [load|open|short|thru|isoln|done|reset|on|off]"])

    def test_calibration_data_arrays(self):
        self.calibrate(points=11)
        self.assertEqual(len(self.lines("data 2")), 11, "e00")
        self.assertEqual(len(self.lines("data 6")), 11, "ex")

    def test_reset(self):
        self.assertEqual(self.lines("dut restarts"), ["0 0"])
        self.assertEqual(self.lines("reset dfu"), ["Performing reset to DFU mode"])
        self.lines("reset")
        self.assertEqual(self.lines("dut restarts"), ["2 1"])
        self.assertEqual(self.lines("reset now"), ["usage: reset [dfu]"])

    def test_avg(self):
        self.assertEqual(self.lines("avg"), ["1"])
        self.assertEqual(self.lines("avg 8"), [])
        self.assertEqual(self.lines("avg"), ["8"])
        for bad in ("avg 0", "avg 17", "avg x"):
            self.assertEqual(self.lines(bad), ["usage: avg [1-16]"], bad)
        self.lines("avg 1")

    def test_vbat_and_serial(self):
        self.assertEqual(self.lines("vbat"), ["4012 mV"])
        self.assertEqual(len(self.lines("SN")[0]), 24)


class Screen(Served):
    """The status screen (src/h/screen_h.c), drawn into the simulated display."""
    IMAGE = 3
    YELLOW, GREEN = (255, 214, 10), (110, 220, 110)

    def setUp(self):
        super().setUp()
        self.talk("dut boot\r")

    def screen(self):
        path = os.path.join(os.path.dirname(SERVERS[3]), "h_screen.ppm")
        self.talk(f"dut screen {path}\r")
        data = open(path, "rb").read()
        px = data[data.index(b"255\n") + 4:]
        self.assertEqual(len(px), 320 * 240 * 3)
        return lambda x, y: tuple(px[3 * (y * 320 + x):3 * (y * 320 + x) + 3])

    def colours(self, px, x0, y0, x1, y1):
        return {px(x, y) for x in range(x0, x1) for y in range(y0, y1)}

    @staticmethod
    def near(c, want):
        return all(abs(a - b) <= 8 for a, b in zip(c, want))

    def has(self, px, box, want):
        return any(self.near(c, want) for c in self.colours(px, *box))

    def test_status(self):
        px = self.screen()
        self.assertTrue(self.has(px, (8, 8, 160, 24), self.YELLOW), "the title")
        self.assertTrue(self.has(px, (88, 64, 300, 76), self.GREEN), "USB: a host has the port")
        before = self.colours(px, 8, 120, 312, 146)
        self.lines("scan 100000000 900000000 51 1")
        px = self.screen()
        self.assertNotEqual(self.colours(px, 8, 120, 312, 146), before, "the scan line drawn again")
        if SERVERS.get("png"):
            subprocess.run(["sips", "-s", "format", "png", os.path.join(os.path.dirname(SERVERS[3]), "h_screen.ppm"),
                            "--out", SERVERS["png"]], capture_output=True)

    def test_capture_through_vna_py(self):
        """`capture` as hugen79's sends it: vna.py reads it, by its length, into a picture."""
        v = vna.NanoVNA(self.port)
        try:
            data = v.capture()
        finally:
            v.close()
        self.assertTrue(data.startswith(b"\x89PNG"), "a PNG")
        self.assertGreater(len(data), 1000)

    def test_dfu_message(self):
        self.assertEqual(self.lines("reset dfu"), ["Performing reset to DFU mode"])
        px = self.screen()
        self.assertTrue(self.has(px, (8, 8, 60, 24), self.YELLOW), "DFU, in the title's place")
        self.assertFalse(self.has(px, (88, 64, 300, 76), self.GREEN), "the status gone")


class VnaPy4(Served):
    """vna.py's driver against image 4: the slots."""
    IMAGE = 4

    def setUp(self):
        super().setUp()
        self.talk("cal reset\r")
        self.vna = vna.NanoVNA(self.port)
        self.addCleanup(self.vna.close)

    def test_slots(self):
        v = self.vna
        self.assertEqual(v.open_h_image, 4)
        steps = (("open", "open"), ("short", "short"), ("load", "load"), ("thru", "through"))
        for i, (dut, standard) in enumerate(steps):
            self.talk(f"dut {dut}\r")
            v.device_calibration_step(standard, 200e6, 800e6, 101, first=i == 0)
        self.assertIsNone(v.finish_device_calibration(200e6, 800e6, 101, slot=1), "kept in slot 1")
        self.talk("dut poweroff\r")
        self.assertEqual(v.device_calibration(), [])
        rng, changed = v.recall(1)
        self.assertEqual((rng, changed), ((200000000, 800000000, 101), True))
        self.talk("dut load\r")
        self.assertTrue(all(abs(g) < 1e-4 for g in v.sweep(200e6, 800e6, 101).s11))
        # An empty slot loads nothing, as on the other firmwares.
        self.assertEqual(v.recall(4)[1], False)
        self.assertEqual(sorted(v.device_calibration()), ["load", "open", "short", "thru"])
        v.save(0)
        self.assertEqual(v.recall(0)[1], False, "the same calibration again")


class Image4(Image3):
    """Image 4: everything image 3 does, and five slots in flash."""
    IMAGE = 4

    def test_identity(self):
        self.assertEqual(self.lines("version"), ["open-h-0.1.1-i4"])

    def test_slots(self):
        self.lines("cal reset")
        self.assertEqual(self.lines("save 0"), ["save: no calibration to keep (cal done first)"])
        self.assertEqual(self.lines("recall 4"), ["recall: the slot is empty"])
        for bad in ("save 5", "save", "recall x", "recall -1"):
            self.assertTrue(self.lines(bad)[0].startswith("usage:"), bad)
        self.calibrate(start=200000000, stop=800000000, points=51)
        writes = int(self.lines("dut flash writes")[0])
        self.assertEqual(self.lines("save 2"), [])
        self.assertEqual(int(self.lines("dut flash writes")[0]), writes + 2, "the two pages 51 points take")
        # A power-off forgets the calibration in RAM; the slot brings it back, with its range.
        self.lines("sweep 100000000 900000000 101")
        self.talk("dut poweroff\r")
        self.assertEqual(self.lines("cal"), ["none"])
        self.assertEqual(self.lines("recall 2"), [])
        self.assertEqual(self.lines("cal"), ["load open short thru isoln cal'ed"])
        self.assertEqual(self.lines("sweep"), ["200000000 800000000 51"])
        self.talk("dut load\r")
        self.assertTrue(all(abs(r[0]) < 1e-4 for r in self.readings("scan 200000000 800000000 11 3")), "corrected again")
        # Off when kept off.
        self.lines("cal off")
        self.lines("save 3")
        self.lines("cal on")
        self.lines("recall 3")
        self.assertEqual(self.lines("cal"), ["load open short thru isoln"])
        # A save cut off by a power loss (its last page, written first, left erased): refused, and
        # the calibration in use stays.
        self.lines("cal on")
        self.lines("dut flash fail 0")
        self.assertEqual(self.lines("save 2"), ["save: programming failed"])
        self.lines("dut flash fail -1")
        self.assertEqual(self.lines("recall 2"), ["recall: the slot is damaged or from another version"])
        self.assertEqual(self.lines("cal"), ["load open short thru isoln cal'ed"])
        self.assertEqual(self.lines("recall 3"), [], "the other slots untouched")


class SweepScreen(Screen):
    """Image 5: the analyser's own sweep, and the sweep screen."""
    IMAGE = 5
    S11, SWR = (255, 214, 10), (64, 200, 255)

    def screen(self):
        path = os.path.join(os.path.dirname(SERVERS[5]), "h_screen5.ppm")
        self.talk(f"dut screen {path}\r")
        data = open(path, "rb").read()
        px = data[data.index(b"255\n") + 4:]
        return lambda x, y: tuple(px[3 * (y * 320 + x):3 * (y * 320 + x) + 3])

    def test_status(self):
        pass  # Screen's, for image 3

    def test_dfu_message(self):
        pass

    def test_own_sweep(self):
        self.lines("resume")
        self.lines("sweep 800000000 940000000 101")
        self.talk("dut antenna\r")
        self.talk("dut errors off\r")
        count = int(self.lines("dut count")[0])
        self.talk("dut idle 101\r")
        self.assertEqual(int(self.lines("dut count")[0]), count + 101, "a point a turn")
        px = self.screen()
        self.assertTrue(self.has(px, (36, 18, 317, 119), self.S11), "|S11| in its plot")
        self.assertTrue(self.has(px, (36, 130, 317, 219), self.SWR), "SWR in its plot")
        self.assertTrue(self.has(px, (0, 210, 320, 224), (240, 240, 240)), "the marker's readout")
        if SERVERS.get("png"):
            ppm = os.path.join(os.path.dirname(SERVERS[5]), "h_screen5.ppm")
            subprocess.run(["sips", "-s", "format", "png", ppm, "--out", SERVERS["png"].replace(".png", "5.png")], capture_output=True)
        # Paused, it measures nothing by itself.
        self.lines("pause")
        count = int(self.lines("dut count")[0])
        self.talk("dut idle 50\r")
        self.assertEqual(int(self.lines("dut count")[0]), count)
        self.lines("resume")
        # The jog switch's push, as the F V2's middle button: the Smith chart, then the sweep again.
        self.talk("dut jog\r")
        px = self.screen()
        self.assertTrue(self.near(px(110 + 100, 120), (130, 130, 130)), "the chart's edge on the right")
        self.assertTrue(self.near(px(110, 120 - 100), (130, 130, 130)), "and at its top")
        self.assertTrue(self.has(px, (10, 20, 211, 221), self.S11), "the trace on the chart")
        self.assertTrue(self.has(px, (220, 24, 320, 120), (240, 240, 240)), "the active marker read out beside it")
        self.assertTrue(self.has(px, (0, 228, 320, 240), (150, 150, 150)), "the status line")
        if SERVERS.get("png"):
            ppm = os.path.join(os.path.dirname(SERVERS[5]), "h_screen5.ppm")
            subprocess.run(["sips", "-s", "format", "png", ppm, "--out", SERVERS["png"].replace(".png", "5-smith.png")], capture_output=True)
        self.talk("dut jog\r")
        self.assertTrue(self.has(self.screen(), (40, 22, 311, 103), self.S11), "the sweep again")
        # The F V2's screen commands.
        self.assertEqual(self.lines("traces"), ["s11db swr"])
        self.lines("traces s21db delay")
        self.assertEqual(self.lines("traces"), ["s21db delay"])
        self.assertTrue(self.lines("traces nonsense")[0].startswith("usage: traces [s11db|swr|"))
        self.lines("traces s11db swr")
        self.assertEqual(self.lines("view"), ["sweep"])
        self.lines("view smith")
        self.assertEqual(self.lines("view"), ["smith"])
        self.lines("view sweep")
        self.assertEqual(self.lines("smith"), ["r x swr"])
        self.lines("smith q on rl on halves on")
        self.lines("smith swr off")
        self.assertEqual(self.lines("smith"), ["halves r x rl q"])
        self.assertEqual(self.lines("smith q maybe"), ["usage: smith [halves|r|x|g|b|swr|rl|q on|off] ..."])
        self.lines("view smith")
        self.assertTrue(self.has(self.screen(), (10, 20, 211, 221), (190, 130, 50)), "the Q arcs")
        self.lines("smith q off rl off halves off swr on")
        self.lines("view sweep")
        first = self.lines("marker")
        self.assertEqual(len(first), 1)
        self.assertTrue(first[0].startswith("1 "), "marker 1 on, following the lowest SWR")
        self.lines("marker 2 10")
        self.assertEqual(self.lines("marker")[1].split()[:2], ["2", "10"])
        self.assertEqual(len(self.lines("marker 2 value")[0].split()), 3)
        self.lines("marker 2 off")
        self.assertEqual(len(self.lines("marker")), 1)
        # The F V2's other screen commands.
        self.assertEqual(self.lines("edelay"), ["0"])
        points = int(self.lines("sweep")[0].split()[2])
        was_on = "cal'ed" in self.lines("cal")[0]
        self.lines("cal off")
        self.talk("dut open\r")
        self.talk(f"dut idle {points}\r")
        self.lines("marker 1 5")
        before = [float(v) for v in self.lines("marker 1 value")[0].split()[1:]]
        self.lines("edelay 250")
        self.assertEqual(self.lines("edelay"), ["250"])
        after = [float(v) for v in self.lines("marker 1 value")[0].split()[1:]]
        self.assertGreater(abs(before[0] - after[0]) + abs(before[1] - after[1]), 1e-3, "the screen's S11 turned")
        self.assertAlmostEqual(before[0] ** 2 + before[1] ** 2, after[0] ** 2 + after[1] ** 2, 3, "by a turn only")
        self.lines("edelay 0")
        self.lines("marker 1 swr")
        if was_on:
            self.lines("cal on")
        self.talk("dut load\r")
        self.talk(f"dut idle {points}\r")
        self.assertEqual(self.lines("avgsweeps"), ["1"])
        self.lines("avgsweeps 4")
        self.assertEqual(self.lines("avgsweeps"), ["4"])
        self.assertEqual(self.lines("avgsweeps 3"), ["usage: avgsweeps [1|2|4|8|16]"])
        self.lines("avgsweeps 1")
        self.assertEqual(self.lines("trace"), ["0 logmag 0", "1 swr 0"])
        self.lines("trace 1 phase 1")
        self.assertEqual(self.lines("traces"), ["s11db s21phase"])
        self.lines("traces s11db swr")
        sweep = self.lines("sweep")[0].split()
        self.lines("cwfreq 868000000")
        self.assertEqual(self.lines("sweep")[0].split()[:2], ["868000000", "868000000"])
        self.lines("sweep " + " ".join(sweep))

    def test_touch(self):
        """The touch panel, as the F V2's: four crosses, then a tap moves the marker or opens the menu."""
        self.lines("resume")
        self.talk("dut idle 120\r")
        self.assertTrue(self.lines("touch")[0].startswith("not calibrated"))
        self.talk("dut tap 160 120\r")  # the first tap on an uncalibrated panel: the crosses
        px = self.screen()
        self.assertTrue(self.near(px(32, 32), (255, 150, 60)), "the first cross's centre")
        writes = int(self.lines("dut flash writes")[0])
        for x, y in ((32, 32), (288, 32), (32, 208), (288, 208)):
            self.talk(f"dut tap {x} {y}\r")
        self.assertTrue(self.has(self.screen(), (0, 100, 320, 115), (240, 240, 240)), "Touch calibrated")
        self.assertEqual(int(self.lines("dut flash writes")[0]), writes + 1, "kept in the settings page")
        cal = self.lines("touch")
        self.assertTrue(cal[0].startswith("calibrated "), cal)
        time.sleep(1.6)  # the message's time
        # A tap on the upper plot, a fifth of the way across: the active marker goes there.
        points = int(self.lines("sweep")[0].split()[2])
        self.talk("dut tap 94 60\r")
        marker = self.lines("marker")[0].split()
        self.assertEqual(marker[0], "1")
        self.assertTrue(abs(int(marker[1]) - (points - 1) / 5) <= 1, (marker, points))
        self.assertTrue(cal[1].startswith("last touch: raw "), cal)
        # A tap on the status line: the menu's panel; taps on More, Presets, 868 MHz ISM choose them.
        self.talk("dut tap 100 234\r")
        self.assertTrue(self.has(self.screen(), (212, 0, 320, 228), (24, 28, 24)), "the panel")
        self.talk("dut tap 260 200\r")  # More, the seventh button
        self.talk("dut tap 260 45\r")   # Presets, the second
        self.talk("dut tap 260 15\r")   # 868 MHz ISM, the first
        self.assertEqual(self.lines("sweep")[0].split()[:2], ["818000000", "918000000"])

    def test_range_changed_mid_sweep(self):
        """A new range or point count part-way through the own sweep: it starts again on it."""
        self.lines("resume")
        self.lines("sweep 100000000 200000000 101")
        count = int(self.lines("dut count")[0])
        self.talk("dut idle 60\r")
        self.lines("sweep 0 0 11")
        self.talk("dut idle 11\r")
        self.assertEqual(int(self.lines("dut count")[0]), count + 71, "every turn measured a point")
        self.assertTrue(self.has(self.screen(), (36, 18, 317, 119), self.S11))
        # An open read against an open calibration: the readout's R and X any size.
        Image3.calibrate(self, start=100000000, stop=200000000, points=11)
        self.talk("dut open\r")
        self.talk("dut idle 22\r")
        self.assertTrue(self.has(self.screen(), (0, 210, 320, 224), (240, 240, 240)), "the readout, whole")

    def test_menu(self):
        """The F V2's menu by the jog switch: a preset, the points, a calibration from the screen, close."""
        FACE, CHOSEN = (24, 28, 24), (40, 68, 128)
        self.lines("sweep 100000000 900000000 101")
        self.talk("dut menu\r")
        self.assertTrue(self.has(self.screen(), (212, 0, 320, 228), FACE), "the panel's buttons")

        def keys(*seq):
            for k in seq:
                self.talk(f"dut key {k}\r")

        keys(*["down"] * 6, "push")  # More
        keys("down", "push")         # Presets
        keys("down", "push")         # 433 MHz ISM: chosen, the menu closed
        self.assertEqual(self.lines("sweep"), ["383000000 483000000 101"])
        self.talk("dut menu\r")
        keys("down", "push")         # Points
        keys("down", "push")         # 51
        self.assertEqual(self.lines("sweep"), ["383000000 483000000 51"])
        keys("down", "down", "push")  # Back
        # Calibrate: each standard measured from the screen, as the F V2's Calibrate menu.
        keys(*["down"] * 4, "push")
        self.assertEqual(self.lines("cal"), ["none"])
        # Stop part-way: the standard isn't taken, the Calibrate panel back.
        self.talk("dut open\r")
        keys("push")  # Open
        self.talk("dut stopafter 10\r")
        keys("push")  # Measure, stopped after 10 points
        self.assertEqual(self.lines("cal"), ["none"])
        log = [line.split(" ", 1)[1] for line in self.lines("diag cal")]
        self.assertEqual(log[-2][:10], "measure 1:", "the log: open begun")
        self.assertRegex(log[-1], r"^stopped [0-9]+: 0 0 0$", "then stopped part-way, nothing taken")
        self.assertLess(int(log[-1].split()[1][:-1]), 100)
        self.assertTrue(self.has(self.screen(), (212, 0, 320, 228), FACE), "the Calibrate panel again")
        for dut, downs in (("open", 0), ("short", 1), ("load", 2), ("thru", 3)):
            self.talk(f"dut {dut}\r")
            keys(*["down"] * downs, "push")  # from Open, where the panel comes back focused
            self.assertTrue(self.has(self.screen(), (0, 0, 320, 40), (240, 240, 240)), f"the {dut} page")
            keys("push")  # Measure
        self.assertEqual(self.lines("cal"), ["load open short thru"])
        keys(*["down"] * 4, "push")  # Done
        self.assertEqual(self.lines("cal"), ["load open short thru cal'ed"])
        self.talk("dut menu\r")  # held again: closed
        self.talk("dut idle 51\r")
        self.assertTrue(self.has(self.screen(), (40, 22, 311, 103), self.S11), "the sweep screen again")

    def test_host_scan_shown(self):
        self.talk("dut load\r")
        self.lines("scan 100000000 900000000 51 7")
        px = self.screen()
        self.assertTrue(self.has(px, (36, 18, 317, 119), self.S11), "the scan on the screen")


class Image1(Served):
    IMAGE = 1

    def test_no_measurement(self):
        self.assertEqual(self.lines("version"), ["open-h-0.1.1-i1"])
        self.assertEqual(self.lines("scan 100000000 900000000 11 7"), ["scan?"])
        info = self.lines("info")
        self.assertFalse(any(line.startswith("Chips") for line in info))
        v = vna.NanoVNA(self.port)  # it connects, though image 1 has no sweep to keep
        try:
            self.assertEqual(v.open_h_image, 1)
            self.assertIsNone(v.home)
        finally:
            v.close()
        self.assertEqual(self.lines("reset dfu"), ["Performing reset to DFU mode"])


class Image2(Served):
    IMAGE = 2

    def test_raw_only(self):
        self.assertEqual(self.lines("version"), ["open-h-0.1.1-i2"])
        self.assertEqual(len(self.lines("scan 100000000 900000000 11 7")), 11)
        self.assertEqual(self.lines("cal"), ["cal?"])

    def test_seventh(self):
        # Where the 7th harmonic takes over: 1.375 GHz, 0 for 0.1.0's plan, nothing below the 5th's band.
        self.assertEqual(self.lines("diag seventh"), ["seventh: 1375000000"])
        self.assertEqual(self.lines("diag seventh 0"), ["seventh: 0"])
        self.assertEqual(self.lines("diag seventh 600000000"), ["diag seventh: 0, or 825000000 to 1500000000 Hz"])
        self.assertEqual(self.lines("diag seventh 1400000000"), ["seventh: 1400000000"])


class VnaPy(Served):
    """vna.py's driver against image 3, as against the analyser."""
    IMAGE = 3

    def setUp(self):
        super().setUp()
        self.talk("cal reset\r")
        self.vna = vna.NanoVNA(self.port)
        self.addCleanup(self.vna.close)

    def test_identity(self):
        v = self.vna
        self.assertEqual(v.identity["model"], vna.MODEL_H)
        self.assertEqual(v.identity["firmware"], "open-h-0.1.1-i3")
        self.assertTrue(v.is_h and v.open_h and not v.dislord)
        self.assertEqual(v.raw_family, "open")
        self.assertIsNone(v.open_firmware_image, "none of the F V2's open-firmware commands")
        self.assertTrue(v.has_device_isolation)
        self.assertAlmostEqual(v.battery_volts(), 4.012)
        v.set_point_averaging(4)
        self.assertEqual(v.command("avg"), ["4"])
        v.set_point_averaging(1)

    def test_sweeps(self):
        s = self.vna.sweep(100e6, 900e6, 201, raw=True)
        self.assertEqual(len(s.freqs), 201)
        self.assertEqual((s.freqs[0], s.freqs[-1]), (100000000, 900000000))
        self.assertEqual(len(set(s.freqs)), 201, "segments meet without a repeated point")
        self.assertTrue(all(0.005 < abs(g) < 0.05 for g in s.s11), "a load's raw readings, as an H's")
        self.assertEqual(s.firmware, "open")

    def test_device_calibration(self):
        v = self.vna
        steps = (("open", "open"), ("short", "short"), ("load", "load"), ("thru", "through"), ("none", "isolation"))
        for i, (dut, standard) in enumerate(steps):
            self.talk(f"dut {dut}\r")
            v.device_calibration_step(standard, 200e6, 800e6, 101, first=i == 0)
        self.assertEqual(v.finish_device_calibration(200e6, 800e6, 101), None)
        self.assertEqual(sorted(v.device_calibration()), ["isoln", "load", "open", "short", "thru"])
        self.talk("dut load\r")
        s = v.sweep(200e6, 800e6, 101)
        self.assertTrue(all(abs(g) < 1e-4 for g in s.s11), "a load reads 0 after the analyser's calibration")
        raw = v.sweep(200e6, 800e6, 101, raw=True)
        self.assertTrue(all(abs(g) > 0.005 for g in raw.s11), "raw=True leaves it out")
        self.assertEqual(v.finish_device_calibration(200e6, 800e6, 101, slot=0),
                         "this firmware keeps its calibration until power-off; its slots come with image 4")
        with self.assertRaises(vna.DeviceRefused):
            v.save(1)
        with self.assertRaises(vna.DeviceRefused):
            v.recall(1)
        with self.assertRaises(vna.DeviceRefused):
            v.update(b"\0" * 2048)

    def test_left_as_found(self):
        self.talk("sweep 300000000 600000000 51\r")
        v = vna.NanoVNA(self.port)
        v.sweep(100e6, 900e6, 101, raw=True)
        v.sweep(100e6, 900e6, 101)
        v.close()
        self.assertEqual(self.lines("sweep"), ["300000000 600000000 51"])


if __name__ == "__main__":
    for i, path in enumerate(sys.argv[1:6], 1):
        SERVERS[i] = path
    if len(sys.argv) > 6 and sys.argv[6].endswith(".png"):
        SERVERS["png"] = sys.argv.pop(6)
    sys.argv[1:] = sys.argv[6:]
    unittest.main(verbosity=1)
