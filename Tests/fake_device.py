"""A stand-in for the NanoVNA-F V2 shell on a pseudo-terminal, for the driver tests.

It behaves the way the real firmware 0.6.0 was measured to (docs/device-protocol.md):
the echo and prompt, the 11 to 301 point limit, exact zeros above the device's own
calibrated range, `cal off` giving raw readings, and any change of range switching
the correction back on. Raw readings come from a three-term error model, so a
calibration made through the driver can be checked against the true values.

Its own calibration and slots too: `cal reset` empties the list, a step copies the
last scan, `cal done` moves the calibrated range to the current sweep, and seven slots
of which an empty one loads nothing and a word that isn't a number means slot 0.

With `firmware` set to the open firmware from 0.5.3 ("open-0.5.3-i5") it keeps files on its
drive as that firmware does: `files`, `file read` (the bytes alone, framed as `capture`) and
`file delete`.
"""

import cmath
import math
import os
import select
import threading

PROMPT = b"ch> "


def error_terms(f):
    """Smooth, frequency-dependent directivity, source match and reflection tracking."""
    x = f / 3e9
    e00 = cmath.rect(0.05 + 0.03 * x, 2 * math.pi * 1.3 * x)
    e11 = cmath.rect(0.08 + 0.05 * x, 2 * math.pi * 0.7 * x + 1)
    tracking = cmath.rect(0.95 - 0.1 * x, -2 * math.pi * 4 * x)
    return e00, e11, tracking


def transmission_terms(f):
    x = f / 3e9
    return cmath.rect(0.9 - 0.2 * x, -2 * math.pi * 5 * x), cmath.rect(1e-4, 2 * math.pi * x)  # tracking, isolation


class FakeDevice:
    model = "NanoVNA-F_V2"
    cal_range = (700_000_000, 1_000_000_000)
    # What `version` answers: the stock firmware, or the open one as "open-0.5.3-i5".
    firmware = "0.6.0"

    def __init__(self):
        # The files on the drive, for the open firmware from 0.5.3 (`files`, `file read`,
        # `file delete`), and the room it says is left.
        self.files = {}
        self.free = 200_000
        self.master, self.slave = os.openpty()
        self.port = os.ttyname(self.slave)
        self.sweep = (700_000_000, 1_000_000_000, 101)
        self.correction = True
        self.log = []
        self.taken = ["load", "open", "short"]
        self.arrays = {}
        self.last_scan = []
        self.slots = {0: (["load", "open", "short"], (100_000_000, 200_000_000, 101), (100_000_000, 200_000_000))}
        # What is on the ports: functions of frequency giving the true S11 and S21.
        self.s11 = lambda f: 1 + 0j
        self.s21 = lambda f: 0j
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._serve, daemon=True)
        self._thread.start()

    def close(self):
        # Closing a pty that another thread is blocked reading never returns on macOS,
        # so the reader polls and is stopped first.
        self._stop.set()
        self._thread.join()
        for fd in (self.master, self.slave):
            try:
                os.close(fd)
            except OSError:
                pass

    def connect(self, s11=None, s21=None):
        if s11 is not None:
            self.s11 = s11 if callable(s11) else (lambda f, v=s11: v)
        if s21 is not None:
            self.s21 = s21 if callable(s21) else (lambda f, v=s21: v)

    def raw(self, f):
        e00, e11, tracking = error_terms(f)
        et, ex = transmission_terms(f)
        g, t = self.s11(f), self.s21(f)
        return e00 + tracking * g / (1 - e11 * g), ex + et * t / (1 - e11 * g)

    def _serve(self):
        buf = b""
        while not self._stop.is_set():
            if not select.select([self.master], [], [], 0.02)[0]:
                continue
            try:
                data = os.read(self.master, 1024)
            except OSError:
                return
            if not data:
                return
            buf += data
            while b"\r" in buf:
                line, _, buf = buf.partition(b"\r")
                cmd = line.decode("ascii")
                self.log.append(cmd)
                reply = self._reply(cmd)
                try:
                    os.write(self.master, line + b"\r\n" + reply + PROMPT)
                except OSError:
                    return

    def _set_sweep(self, start, stop, points):
        if (start, stop, points) != self.sweep:
            self.sweep = (start, stop, points)
            self.correction = True  # the firmware re-applies its calibration on any change

    def _reply(self, cmd):
        words = cmd.split()
        if not words:
            return b""
        name, args = words[0], words[1:]
        text = ""
        if name == "info":
            text = f"Model:        {self.model}\r\nFrequency:    50k ~ 3GHz\r\nBuild time:   Jun 18 2025 - 13:48:38 CST\r\n"
        elif name == "version":
            text = f"{self.firmware}\r\n"
        elif name in ("files", "file") and self._has_files():
            return self._file_reply(name, args)
        elif name == "SN":
            text = "573638384510488E\r\n"
        elif name == "vbat":
            text = "3730 mV\r\n"
        elif name == "cal":
            if not args:
                text = (" ".join(self.taken) + " cal'ed \r\n") if self.taken else ""
            elif args[0] == "off":
                self.correction = False
            elif args[0] == "on":
                self.correction = True
            elif args[0] == "reset":
                self.taken, self.arrays, self.correction = [], {}, False
            elif args[0] in ("open", "short", "load", "thru"):
                # Nothing is measured: the last scan is copied.
                self.arrays[args[0]] = list(self.last_scan)
                self.taken = sorted(set(self.taken) | {args[0]})
            elif args[0] == "done":
                self.cal_range = (self.sweep[0], self.sweep[1])
                self.correction = True
        elif name in ("save", "recall"):
            try:
                slot = int(args[0]) if args else -1
            except ValueError:
                slot = 0  # a word that isn't a number reads as 0
            if not 0 <= slot <= 6:
                return f"usage: {name} {{id}}\r\n".encode("ascii")
            if name == "save":
                self.slots[slot] = (list(self.taken), self.sweep, self.cal_range)
            elif slot in self.slots:
                self.taken, self.sweep, self.cal_range = list(self.slots[slot][0]), self.slots[slot][1], self.slots[slot][2]
        elif name == "data":
            key = {2: "open", 3: "short", 4: "load", 5: "thru"}.get(int(args[0]) if args else 0)
            rows = self.arrays.get(key, []) if key else self.last_scan
            text = "".join(f"{a.real:.6f} {a.imag:.6f}\r\n" for a, _ in rows)
        elif name == "sweep":
            if not args:
                text = "%d %d %d\r\n" % self.sweep
            else:
                self._set_sweep(int(args[0]), int(args[1]), int(args[2]))
        elif name == "scan":
            start, stop, points = int(args[0]), int(args[1]), int(args[2])
            if not 11 <= points <= 301:
                return b"sweep points exceeds range 11 -201\r\n"
            self._set_sweep(start, stop, points)
            rows = []
            for n in range(points):
                f = start + round(n * (stop - start) / (points - 1))
                if not self.correction:
                    a, b = self.raw(f)
                elif f > self.cal_range[1]:
                    a = b = 0j
                else:
                    a, b = self.s11(f), self.s21(f)
                rows.append(f"{f} {a.real:.6f} {a.imag:.6f} {b.real:.6f} {b.imag:.6f} \r\n")
                self.last_scan = self.last_scan[:n] + [(a, b)]
            text = "".join(rows) if len(args) > 3 and int(args[3]) & 7 else ""
        elif name == "capture":
            return bytes(800 * 480 * 2)
        else:
            text = f"{name}?\r\n"
        return text.encode("ascii")

    def _has_files(self):
        if not self.firmware.startswith("open-") or "-i" not in self.firmware:
            return False
        version, image = self.firmware[len("open-"):].rsplit("-i", 1)
        return int(image) >= 5 and [int(v) for v in version.split(".")] >= [0, 5, 3]

    def _file_reply(self, name, args):
        """As the open firmware's cmd_files and cmd_file: a read is the bytes alone, framed as
        `capture`; the drive's names ignore case."""
        if name == "files":
            return "".join(f"{n} {len(b)}\r\n" for n, b in self.files.items()).encode() + f"free {self.free}\r\n".encode()
        found = next((n for n in self.files if len(args) == 2 and n.upper() == args[1].upper()), None)
        if len(args) == 2 and args[0] == "read":
            return self.files[found] if found else b"file read: no such file\r\n"
        if len(args) == 2 and args[0] == "delete":
            if not found:
                return b"file delete: no such file\r\n"
            if found.upper() == "SYSTEM.CFG":  # a file below the firmware's writable part
                return b"file delete: a file this firmware didn't write: delete it on the Mac\r\n"
            del self.files[found]
            return b""
        return b"usage: file read|delete {NAME} | file save\r\n"


class FakeH(FakeDevice):
    """The NanoVNA-H with hugen79's firmware (v0.2.3-2-g8ac9166), from its source and the replies
    measured from one: `scan` answers nothing and leaves it paused, the readings are read back with
    `frequencies` and `data`, `sweep` ignores a point count, a scan doesn't change its own sweep, and
    with the correction on any new range works the calibration out again from the slot saved or
    recalled last. Five slots, a 320 x 240 screen sent high byte first."""

    board = "NanoVNA-H"

    def __init__(self):
        self.home = (500_000_000, 900_000_000)
        self.freqs = []
        self.paused = False
        self.applied = True
        self.status = {"load", "Es", "Er"}
        self.made = "slot 0"
        self.h_slots = {0: ((500_000_000, 900_000_000), {"load", "Es", "Er"}, "slot 0")}
        self.last_saved = 0
        self.measured = ([], [])
        self.corrected_with = None
        self.cut_short = 0  # scans to cut short, as a touch or the jog switch does
        self.centre_span = False  # `sweep` says the centre and the span made negative
        self.scans = 0
        super().__init__()
        self._frequencies(*self.home, 101)

    def _frequencies(self, start, stop, points):
        self.freqs = [start + (i * (stop - start)) // (points - 1) if i < points else 0 for i in range(101)]

    def _interpolate(self):
        if self.last_saved in self.h_slots:
            _, self.status, self.made = self.h_slots[self.last_saved]
            self.status = set(self.status)

    def _reply(self, cmd):
        words = cmd.split()
        if not words:
            return b""
        name, args = words[0], words[1:]
        text = ""
        if name == "info":
            text = f"Kernel:       4.0.0\r\nBoard:        {self.board}\r\nBuild time:   Oct 18 2019 - 16:10:54\r\n"
        elif name == "version":
            text = "v0.2.3-2-g8ac9166\r\n"
        elif name == "vbat":
            text = "3469 mV\r\n"
        elif name == "sweep":
            if not args and self.centre_span:
                text = "%d %d 101\r\n" % ((self.home[0] + self.home[1]) // 2, self.home[0] - self.home[1])
            elif not args:
                text = "%d %d 101\r\n" % self.home
            else:
                self.centre_span = False
                self.home = (int(args[0]), int(args[1]) if len(args) > 1 else self.home[1])
                self._frequencies(*self.home, 101)
                if self.applied:
                    self._interpolate()
        elif name == "scan":
            if len(args) not in (2, 3):
                return b"usage: sweep {start(Hz)} {stop(Hz)} [points]\r\n"
            points = int(args[2]) if len(args) == 3 else 101
            if not 0 < points <= 101:
                return b"sweep points exceeds range\r\n"
            self.paused = True
            self._frequencies(int(args[0]), int(args[1]), points)
            if self.applied:
                self._interpolate()
            corrected = self.applied and self.made != "none"
            self.corrected_with = self.made if corrected else None
            fs = [f for f in self.freqs if f]
            # A little noise, as real readings have: no two scans read exactly alike.
            self.scans += 1
            noise = 1e-8 * (self.scans % 7 + 1)
            pairs = [(self.s11(f) + noise, self.s21(f) + noise) if corrected else (self.raw(f)[0] + noise, self.raw(f)[1] + noise) for f in fs]
            fresh = ([a for a, _ in pairs], [b for _, b in pairs])
            if self.cut_short:
                # Only the first point measured; the rest as the scan before left them.
                self.cut_short -= 1
                fresh = tuple([new[0]] + [old[i] if i < len(old) else 0j for i in range(1, len(new))]
                              for new, old in zip(fresh, self.measured))
            self.measured = fresh
        elif name == "frequencies":
            text = "".join(f"{f}\r\n" for f in self.freqs if f)
        elif name == "data":
            n = int(args[0]) if args else 0
            if n in (0, 1):
                text = "".join(f"{v.real:.9f} {v.imag:.9f}\r\n" for v in self.measured[n])
            else:
                text = "".join("0.000000000 0.000000000\r\n" for f in self.freqs if f)
        elif name == "resume":
            self._frequencies(*self.home, 101)
            if self.applied:
                self._interpolate()
            self.paused = False
        elif name == "cal":
            if not args:
                order = ["load", "open", "short", "thru", "isoln", "Es", "Er", "Et"]
                text = "".join(w + " " for w in order if w in self.status) + ("cal'ed " if self.applied else "") + "\r\n"
            elif args[0] == "on":
                self.applied = True
            elif args[0] == "off":
                self.applied = False
            elif args[0] == "reset":
                self.status, self.made, self.applied = set(), "none", False
            elif args[0] in ("load", "open", "short", "thru", "isoln"):
                self.status.add(args[0])
                if args[0] in ("open", "short"):
                    self.applied = False
            elif args[0] == "done":
                for raw_name, worked in (("open", "Es"), ("short", "Er"), ("thru", "Et")):
                    if raw_name in self.status:
                        self.status.discard(raw_name)
                        self.status.add(worked)
                self.made, self.applied = "made here", True
            else:
                text = "usage: cal [load|open|short|thru|isoln|done|reset|on|off|in]\r\n"
        elif name in ("save", "recall"):
            n = int(args[0]) if args and args[0].isdigit() else -1
            if not 0 <= n < 5:
                return f"{name} {{id}}\r\n".encode("ascii")
            if name == "save":
                self.h_slots[n] = (self.home, set(self.status), self.made)
                self.last_saved = n
            else:
                if n in self.h_slots:
                    self.home, status, self.made = self.h_slots[n]
                    self.status, self.applied, self.last_saved = set(status), True, n
                    self._frequencies(*self.home, 101)
                self.paused = False
        elif name == "capture":
            return bytes([0xF8, 0x1F]) * (320 * 240)
        else:
            text = f"{name} ?\r\n"
        return text.encode("ascii")


class FakeD(FakeH):
    """DiSlord's firmware on the H (v1.2.46), from its source and not yet measured: `scan start stop
    points mask` prints what the mask asks for, a scan's point count becomes the analyser's own, a
    calibration step measures the standard over the analyser's own sweep, the calibration stays in
    memory whatever the range, and an empty slot answers "Err, default load"."""

    board = "NanoVNA"
    lcd = "320x240"

    def __init__(self):
        self.points = 101
        self.cal_range_d = (500_000_000, 900_000_000, 101)
        self.steps_at = []
        self.edelay = True  # an electrical delay set on the analyser: readings with it are off
        self.commas = False  # Settings › decimal comma
        self.old = False  # before 1.0.38: no bracket on the version line
        super().__init__()
        self.centre_span = True  # its screen shows the range as centre and span

    def _num(self, x):
        text = f"{x:.9f}"
        return text.replace(".", ",") if self.commas else text

    def _reply(self, cmd):
        words = cmd.split()
        if not words:
            return b""
        name, args = words[0], words[1:]
        text = ""
        if name == "info":
            version = "1.0.30 [101p, 12k IF, 192k ADC]" if self.old else f"1.2.46 [p:101, IF:12k, ADC:192k, Lcd:{self.lcd}]"
            text = (f"Board: {self.board}\r\n2019-2024 Copyright @DiSlord (based on @edy555 source)\r\nLicensed under GPL.\r\n"
                    f"  https://github.com/DiSlord/NanoVNA-D\r\nVersion: {version}\r\nBuild Time: Aug 19 2025 - 21:12:40\r\n")
        elif name == "version":
            text = "1.2.46\r\n"
        elif name == "sweep":
            if not args:
                text = "%d %d %d\r\n" % (*self.home, self.points)
            else:
                # Zeros are skipped; a start or a stop switches its screen to start and stop.
                start, stop = self.home
                n = [int(a) for a in args] + [0, 0]
                if n[0]:
                    start, stop, self.centre_span = n[0], max(stop, n[0]), False
                if n[1]:
                    start, stop, self.centre_span = min(start, n[1]), n[1], False
                self.home = (start, stop)
                if n[2]:
                    self.points = min(max(n[2], 21), 101)
        elif name == "scan":
            if not 2 <= len(args) <= 4:
                return b"usage: scan {start(Hz)} {stop(Hz)} [points] [outmask]\r\n"
            start, stop = int(args[0]), int(args[1])
            if not 0 < start <= stop:
                return b"frequency range is invalid\r\n"
            points = int(args[2]) if len(args) > 2 else self.points
            if not 0 < points <= 101:
                return b"sweep points exceeds range 101\r\n"
            mask = int(args[3]) if len(args) > 3 else 0
            self.points, self.paused = points, True
            corrected = self.applied and not mask & 8 and self.made != "none"
            self.corrected_with = self.made if corrected else None
            fs = [start + (i * (stop - start) + (points - 1) // 2) // max(points - 1, 1) for i in range(points)]
            turn = cmath.rect(1, 0.3) if self.edelay and not mask & 16 else 1
            pairs = [(self.s11(f) * turn, self.s21(f)) if corrected else (self.raw(f)[0] * turn, self.raw(f)[1]) for f in fs]
            self.measured = ([a for a, _ in pairs], [b for _, b in pairs])
            if mask & 7:
                text = "".join(f"{f} {self._num(a.real)} {self._num(a.imag)} {self._num(b.real)} {self._num(b.imag)} \r\n"
                               for f, (a, b) in zip(fs, pairs))
        elif name in ("pause", "resume"):
            self.paused = name == "pause"
        elif name == "cal" and args and args[0] in ("load", "open", "short", "thru", "isoln"):
            here = (*self.home, self.points)
            if here != self.cal_range_d:  # a new range or point count empties what was taken
                self.status, self.cal_range_d = set(), here
            if args[0] != "load":
                self.status -= {"Es", "Er"}
            self.status.add(args[0])
            self.applied = False
            self.steps_at.append(here)
        elif name in ("save", "recall"):
            n = int(args[0]) if args and args[0].isdigit() else -1
            if not 0 <= n < 5:
                return f"usage: {name} 0..4\r\n".encode("ascii")
            if name == "save":
                self.h_slots[n] = ((*self.home, self.points), set(self.status), self.made)
            elif n not in self.h_slots:
                return b"Err, default load\r\n"
            else:
                own, status, self.made = self.h_slots[n]
                self.home, self.points = own[:2], own[2] if len(own) > 2 else 101
                self.status, self.applied = set(status), True
        else:
            return super()._reply(cmd)
        return text.encode("ascii")
