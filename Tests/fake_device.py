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
