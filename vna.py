#!/usr/bin/env python3
"""Control a SYSJOINT NanoVNA-F V2 or a NanoVNA-H vector network analyser over its USB serial port.

Standard library only (termios), so no pyserial needed. macOS/Linux.

    python3 vna.py status
    python3 vna.py sweep --start 800M --stop 900M --points 201
    python3 vna.py sweep --start 50k --stop 3G --points 1001 --raw -o full.s2p
    python3 vna.py sweep --start 800M --stop 900M --cal bench -o antenna.s1p
    python3 vna.py watch --freq 868M
    python3 vna.py cal measure bench --start 50k --stop 3G --points 401
    python3 vna.py capture screen.png
    python3 vna.py update build/firmware/image5/update.bin
    python3 vna.py files
    python3 vna.py get SWEEP001.S1P

As a library:

    from vna import open_vna
    with open_vna() as vna:
        sweep = vna.sweep(800e6, 900e6, 201)
        print(min(sweep.swr()))

Frequencies take k, M and G suffixes. See docs/device-protocol.md for what the
device does with each command.

While VMAT VNA.app is running it holds the analyser's serial port, and this tool
goes through the app's local API instead: the sweep shows in the app, with the
calibration the app has in use.
"""

import argparse
import base64
import cmath
import fcntl
import glob
import json
import math
import os
import select
import struct
import subprocess
import sys
import termios
import time
import tty
import urllib.error
import urllib.parse
import urllib.request
import zlib

from vnacal import IDEAL_KIT, Z0, Calibration

MODEL = "NanoVNA-F_V2"
MODEL_H = "NanoVNA-H"
USB_VENDOR_ID, USB_PRODUCT_ID = 0x0483, 0x5740  # ST's generic virtual COM port IDs: not enough alone
USB_VENDOR = "SYSJOINT"
# The NanoVNA-H's USB name with hugen79's firmware (ChibiOS's own); later firmwares say NanoVNA.
USB_PRODUCT_H = "ChibiOS/RT Virtual COM Port"
PROMPT = b"ch> "
MIN_HZ, MAX_HZ = 50_000, 3_000_000_000
MIN_POINTS, MAX_POINTS = 11, 301
# One 301-point scan takes longer than two shorter ones, so longer sweeps are stitched from these.
SEGMENT_POINTS = 201
SCREEN = (800, 480)
UPDATE_MAX = 229376  # the largest update.bin the bootloader takes
UPDATE_PIECE = 256  # bytes the analyser acknowledges at a time (its receive buffer holds 512)
# The device's own calibration: seven save slots, and the word its `cal` command takes per standard.
SLOTS = range(7)
DEVICE_STEPS = {"open": "open", "short": "short", "load": "load", "isolation": "isoln", "through": "thru"}
# What each analyser can do: the F V2's figures above, the NanoVNA-H's 50 kHz to 1.5 GHz in scans
# of up to 101 points, five slots and a 320 x 240 screen sent high byte first.
MODELS = {
    MODEL: {"title": "NanoVNA-F V2", "max_hz": MAX_HZ, "max_points": MAX_POINTS, "segment_points": SEGMENT_POINTS,
            "slots": SLOTS, "screen": SCREEN, "pixel_order": "<"},
    MODEL_H: {"title": "NanoVNA-H", "max_hz": 1_500_000_000, "max_points": 101, "segment_points": 101,
              "slots": range(5), "screen": (320, 240), "pixel_order": ">"},
}
# Where VMAT VNA.app answers while it is running.
API_URL = os.environ.get("VNA_API_URL", "http://127.0.0.1:53006")


def find_port():
    """$VNA_PORT, else the serial port of an analyser on USB: a NanoVNA-F V2 before a NanoVNA-H."""
    if os.environ.get("VNA_PORT"):
        return os.environ["VNA_PORT"]
    found = find_ports()
    return found[0][0] if found else None


def find_ports():
    """The analysers on USB by their USB names, as (port, model): F V2s first, then Hs."""
    if sys.platform == "darwin":
        found = _find_ports_macos()
    else:
        found = [(p, MODEL) for p in sorted(glob.glob("/dev/serial/by-id/*SYSJOINT*"))]
        found += [(p, MODEL_H) for p in sorted(set(glob.glob("/dev/serial/by-id/*ChibiOS*")) | set(glob.glob("/dev/serial/by-id/*NanoVNA*")))
                  if "SYSJOINT" not in p]
    return sorted(found, key=lambda pm: pm[1] != MODEL)


def usb_model(props):
    """The analyser a USB device's properties (ioreg's names) say it is, or None."""
    if props.get("idVendor") != str(USB_VENDOR_ID) or props.get("idProduct") != str(USB_PRODUCT_ID):
        return None
    if props.get("USB Vendor Name") == USB_VENDOR:
        return MODEL
    product = props.get("USB Product Name", "")
    if USB_PRODUCT_H in product or "nanovna" in product.lower():
        return MODEL_H
    return None


def _find_ports_macos():
    # Other boards on the same Mac must be left alone, so the port is picked by its
    # USB identity and never by opening candidates to see what answers.
    try:
        out = subprocess.run(["ioreg", "-r", "-c", "IOUSBHostDevice", "-l", "-w", "0"],
                             capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    found = []
    stack = []  # (depth, properties) of the node being read and its ancestors
    for line in out.splitlines():
        depth = line.find("+-o ")
        if depth >= 0:
            while stack and stack[-1][0] >= depth:
                stack.pop()
            stack.append((depth, {}))
        elif stack and '" = ' in line:
            key, _, value = line.partition('" = ')
            key = key.rpartition('"')[2]
            stack[-1][1][key] = value.strip().strip('"')
            if key == "IOCalloutDevice":
                for _, props in reversed(stack):
                    # The nearest node above the serial port that names its vendor is the USB
                    # device, or one of its interfaces, which repeat the device's identity.
                    if "USB Vendor Name" in props or "USB Product Name" in props:
                        model = usb_model(props)
                        if model:
                            found.append((value.strip().strip('"'), model))
                        break
    return found


def parse_hz(text):
    """'868M', '2.4G', '50k' or plain hertz."""
    text = str(text).strip()
    scale = {"k": 1e3, "m": 1e6, "g": 1e9}.get(text[-1:].lower())
    value = float(text[:-1]) * scale if scale else float(text)
    return int(round(value))


def format_hz(hz):
    for scale, unit in ((1e9, "GHz"), (1e6, "MHz"), (1e3, "kHz")):
        if abs(hz) >= scale:
            return f"{hz / scale:.6g} {unit}"
    return f"{hz:.0f} Hz"


class Sweep:
    """One sweep: frequencies in Hz with complex S11 and S21 per point."""

    def __init__(self, freqs, s11, s21, raw=False, outside_device_cal=False, has_s21=True, analyser="NanoVNA-F V2",
                 firmware=None):
        self.freqs, self.s11, self.s21 = list(freqs), list(s11), list(s21)
        self.analyser = analyser  # named in Touchstone files
        self.firmware = firmware  # NanoVNA.raw_family: whose raw readings, where that differs
        self.raw = raw  # True: no correction applied yet
        # The device answers exact zeros outside its own calibrated range.
        self.outside_device_cal = outside_device_cal
        # False when S21 means nothing: corrected with a calibration that has no through.
        self.has_s21 = has_s21

    def __len__(self):
        return len(self.freqs)

    def swr(self):
        return [swr(g) for g in self.s11]

    def return_loss_db(self):
        return [return_loss_db(g) for g in self.s11]

    def impedance(self):
        return [impedance(g) for g in self.s11]

    def gain_db(self):
        return [20 * math.log10(abs(t)) if t else -math.inf for t in self.s21]

    def touchstone(self, ports=1):
        """Touchstone text, real/imaginary, 50 ohm. ports=2 writes zeros for S12 and S22."""
        lines = [f"! VMAT VNA, {self.analyser}" + (", raw (uncorrected)" if self.raw else "")]
        if ports == 2:
            lines.append("! S12 and S22 are not measured by this analyser and are written as 0")
        lines.append(f"# HZ S RI R {Z0:g}")
        for f, a, b in zip(self.freqs, self.s11, self.s21):
            row = f"{f:.0f} {a.real:.9g} {a.imag:.9g}"
            if ports == 2:
                row += f" {b.real:.9g} {b.imag:.9g} 0 0 0 0"
            lines.append(row)
        return "\n".join(lines) + "\n"

    def csv(self):
        lines = ["frequency_hz,s11_re,s11_im,s21_re,s21_im,swr,return_loss_db,r_ohm,x_ohm"]
        for f, a, b in zip(self.freqs, self.s11, self.s21):
            z = impedance(a)
            lines.append(f"{f:.0f},{a.real:.9g},{a.imag:.9g},{b.real:.9g},{b.imag:.9g},"
                         f"{swr(a):.6g},{return_loss_db(a):.6g},{z.real:.6g},{z.imag:.6g}")
        return "\n".join(lines) + "\n"


def swr(g):
    m = abs(g)
    return (1 + m) / (1 - m) if m < 1 else math.inf


def return_loss_db(g):
    """Positive for a reflection weaker than the incident wave."""
    return -20 * math.log10(abs(g)) if g else math.inf


def impedance(g):
    return Z0 * (1 + g) / (1 - g) if g != 1 else complex(math.inf, 0)


def crossing(freqs, values, a, b, threshold):
    """Where the value crosses the threshold between point a (inside) and its neighbour b."""
    va, vb = values[a], values[b]
    if not (math.isfinite(va) and math.isfinite(vb)) or va == vb:
        return (freqs[a] + freqs[b]) / 2
    return freqs[a] + (threshold - va) / (vb - va) * (freqs[b] - freqs[a])


def stretch(freqs, values, around, threshold, inside):
    """The stretch around point `around` where inside(value) holds, as (lower, upper) in Hz.

    An edge is None when the stretch runs on past that end of the sweep. None altogether
    when the point itself is outside.
    """
    if not inside(values[around]):
        return None
    lo = hi = around
    while lo > 0 and inside(values[lo - 1]):
        lo -= 1
    while hi < len(values) - 1 and inside(values[hi + 1]):
        hi += 1
    return (crossing(freqs, values, lo, lo - 1, threshold) if lo > 0 else None,
            crossing(freqs, values, hi, hi + 1, threshold) if hi < len(values) - 1 else None)


def summary(sweep, swr_limit=2.0, drop_db=3.0):
    """What a sweep says as a whole, in the words the app's local API uses."""
    def band(edges):
        if edges is None:
            return None
        lower, upper = edges
        return {"lower_hz": lower and round(lower), "upper_hz": upper and round(upper),
                "width_hz": round(upper - lower) if lower and upper else None}

    out = {"start_hz": sweep.freqs[0], "stop_hz": sweep.freqs[-1], "points": len(sweep),
           "has_s21": sweep.has_s21, "outside_device_calibration": sweep.outside_device_cal}
    if sweep.raw:
        out["raw"] = True
    if sweep.raw or sweep.outside_device_cal:
        return out
    swrs = sweep.swr()
    best = min(range(len(sweep)), key=lambda i: abs(sweep.s11[i]))
    z = impedance(sweep.s11[best])
    out["lowest_swr"] = {"freq_hz": sweep.freqs[best], "swr": _round(swrs[best], 4),
                         "return_loss_db": _round(return_loss_db(sweep.s11[best]), 3),
                         "impedance_ohm": {"r": _round(z.real, 3), "x": _round(z.imag, 3)}}
    out[f"swr_below_{swr_limit:g}"] = band(stretch(sweep.freqs, swrs, best, swr_limit, lambda v: v < swr_limit))
    if sweep.has_s21:
        gains = sweep.gain_db()
        top = max(range(len(sweep)), key=gains.__getitem__)
        if gains[top] > -60:
            out["s21_peak"] = {"freq_hz": sweep.freqs[top], "db": _round(gains[top], 3)}
            floor = gains[top] - drop_db
            out[f"s21_within_{drop_db:g}_db_of_peak"] = band(stretch(sweep.freqs, gains, top, floor, lambda v: v > floor))
    return out


def _round(v, digits):
    """A number JSON can carry: None for infinity and not-a-number."""
    return round(v, digits) if math.isfinite(v) else None


def read_touchstone(text):
    """A Sweep from .s1p or .s2p text (RI, MA or DB; any frequency unit)."""
    unit, fmt = 1e9, "MA"  # the Touchstone defaults
    freqs, s11, s21 = [], [], []

    def value(a, b):
        if fmt == "RI":
            return complex(a, b)
        return cmath.rect(10 ** (a / 20) if fmt == "DB" else a, math.radians(b))

    for line in text.splitlines():
        line = line.split("!")[0].strip()
        if not line:
            continue
        if line.startswith("#"):
            for word in line[1:].upper().split():
                if word in ("HZ", "KHZ", "MHZ", "GHZ"):
                    unit = {"HZ": 1, "KHZ": 1e3, "MHZ": 1e6, "GHZ": 1e9}[word]
                elif word in ("RI", "MA", "DB"):
                    fmt = word
            continue
        n = [float(x) for x in line.split()]
        freqs.append(n[0] * unit)
        s11.append(value(n[1], n[2]))
        s21.append(value(n[3], n[4]) if len(n) >= 5 else 0j)
    return Sweep(freqs, s11, s21)


def segments(start, stop, points, max_hz=MAX_HZ, segment_points=SEGMENT_POINTS):
    """Split a sweep into (start, stop, points) scans the device accepts, joining without overlap.
    The F V2's limits unless others are given (the H: 1.5 GHz, 101)."""
    if not MIN_HZ <= start <= stop <= max_hz:
        raise ValueError(f"frequencies must be {format_hz(MIN_HZ)} to {format_hz(max_hz)}, start before stop")
    if points < MIN_POINTS:
        raise ValueError(f"at least {MIN_POINTS} points")
    freqs = [start + round(n * (stop - start) / (points - 1)) for n in range(points)]
    count = -(-points // segment_points)
    plan, first = [], 0
    for k in range(count):
        size = points // count + (1 if k < points % count else 0)
        plan.append((freqs[first], freqs[first + size - 1], size))
        first += size
    return plan


def png(width, height, rgb):
    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    rows = b"".join(b"\x00" + rgb[y * width * 3:(y + 1) * width * 3] for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b""))


class NanoVNA:
    """Direct serial connection to a NanoVNA-F V2 or a NanoVNA-H.

    The H's shell (hugen79's firmware) is the F V2's ancestor: its `scan` answers nothing and leaves
    it paused, so a scan is read back with `frequencies`, `data 0` and `data 1`, and `resume` puts
    it back. A scan doesn't change its own sweep. Its calibration follows a save slot: whenever the
    range changes, the firmware works it out again from the slot saved or recalled last.

    DiSlord's firmware on the H (NanoVNA-D, and hugen79's later releases), read from its source at
    v1.2.46 and then tried on one: `scan start stop points mask` answers the readings, a mask bit
    leaves its correction out, a scan's point count becomes its own (put back before `resume`), a
    calibration step measures the standard over its own sweep, and the calibration stays in memory
    whatever the range."""

    def __init__(self, port=None, timeout=3.0):
        port = port or find_port()
        if not port:
            raise OSError("no NanoVNA-F V2 or NanoVNA-H found; plug it in, or pass --port / set VNA_PORT")
        self.port = port
        self.timeout = timeout
        self.fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        try:
            # Exclusive access, so the app and this script can't both talk at once.
            fcntl.ioctl(self.fd, termios.TIOCEXCL)
            tty.setraw(self.fd)
            self._correction_off = False
            self._moved = False
            self._paused = False  # the H after a scan
            self._unsaved = False  # the H: a calibration worked out here, not yet in a slot
            os.write(self.fd, b"\r")  # a fresh prompt, whatever was typed before
            self._read_reply(1.0, required=False)
            self.identity = self._identify()
            # The device's own sweep, put back on close: scans leave it changed. The H's open
            # firmware image 1 measures nothing and has no sweep.
            self.home = None if self.open_h_image == 1 else self.sweep_range()
            # The H's correction is switched off for a raw sweep only if it was on: with nothing
            # measured, switching it on would correct with whatever its arrays hold.
            self._correction_was_on = "cal'ed" in " ".join(self.command("cal"))
        except BaseException:
            os.close(self.fd)
            raise

    def close(self):
        if self.fd is None:
            return
        try:
            self.restore()
        finally:
            os.close(self.fd)
            self.fd = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    # Low-level I/O. The shell echoes the command, then replies, then prints the prompt.

    def _read_reply(self, timeout, required=True):
        buf = b""
        deadline = time.monotonic() + timeout
        while not buf.endswith(PROMPT):
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.fd], [], [], remaining)[0]:
                if required:
                    raise TimeoutError(f"no prompt from the device within {timeout:.0f} s")
                break
            buf += os.read(self.fd, 65536)
        return buf

    def command(self, cmd, timeout=None):
        """Send one shell command; return its reply lines."""
        os.write(self.fd, cmd.encode("ascii") + b"\r")
        try:
            reply = self._read_reply(timeout or self.timeout)[:-len(PROMPT)]
        except KeyboardInterrupt:
            self._stop_command(timeout or self.timeout)
            raise
        lines = reply.decode("ascii", "replace").replace("\r", "").split("\n")
        if lines and lines[0].strip() == cmd:
            lines = lines[1:]
        return [line.rstrip() for line in lines if line.strip()]

    def _stop_command(self, timeout):
        """Ctrl-C while the analyser is busy. The open firmware from 0.4.1 stops a scan (from
        0.4.2 a calibration step too) at a Ctrl-C of its own; anything else runs to its end. Either
        way it is read up to its prompt, so the next command, or the restore on close, finds one."""
        if self.can_stop_scan:
            os.write(self.fd, b"\x03")
        self._read_reply(timeout, required=False)

    @property
    def can_stop_scan(self):
        """The open firmware from 0.4.1: a Ctrl-C stops a scan part-way."""
        fw = self.identity.get("firmware", "") if hasattr(self, "identity") else ""
        if not fw.startswith("open-") or "-i" not in fw:
            return False
        version = fw[len("open-"):].rsplit("-i", 1)[0].split(".")
        return all(v.isdigit() for v in version) and [int(v) for v in version] >= [0, 4, 1]

    def checked(self, cmd, timeout=None):
        """A command the stock firmware answers with nothing. The open firmware answers one it
        can't carry out with a line starting with the command and a colon (`save: ...`,
        `cal done: ...`); that is raised as DeviceRefused."""
        lines = self.command(cmd, timeout)
        words = cmd.split()
        heads = (words[0] + ":", " ".join(words[:2]) + ":")
        for line in lines:
            if line.startswith(heads):
                raise DeviceRefused(line)
        return lines

    def _identify(self):
        info = {}
        lines = self.command("info")
        for line in lines:
            key, _, value = line.partition(":")
            info[key.strip().lower()] = value.strip()
        # The F V2 says "Model: NanoVNA-F_V2"; the H "Board: NanoVNA-H" (the H4's "NanoVNA-H 4" isn't driven).
        # DiSlord's firmware says "Board: NanoVNA" and "Version: 1.2.46 [p:101, IF:12k, ADC:192k,
        # Lcd:320x240]"; hugen79's of 2019 has no such line. Its H4 build's screen is 480x320.
        version = info.get("version", "")
        self.dislord = "[p:" in version
        # DiSlord's before 1.0.38 (September 2020) has no bracket, nor the mask bit for a raw scan.
        if not self.dislord and any("DiSlord" in line for line in lines):
            raise DeviceRefused("this NanoVNA-H runs a DiSlord firmware from before 1.0.38: update it to drive it from here")
        board = info.get("board")
        if info.get("model") == MODEL:
            model = MODEL
        elif (board == MODEL_H or (self.dislord and board == "NanoVNA")) and (not self.dislord or "Lcd:320x240" in version):
            model = MODEL_H
        else:
            model = None
        if model is None:
            raise OSError(f"{self.port} is not a NanoVNA-F V2 or NanoVNA-H "
                          f"(it says {info.get('model') or info.get('board') or 'nothing'})")
        firmware = " ".join(self.command("version"))
        # The open firmware for the H (firmware/src/h, "open-h-0.1.0-i3"): mask scans as DiSlord's,
        # its calibration measured by itself and, in image 3, kept in RAM only.
        self.open_h = model == MODEL_H and firmware.startswith("open-h-")
        return {
            "model": model,
            "firmware": firmware,
            "build": info.get("build time", ""),
            # The H has no serial number command.
            "serial": " ".join(self.command("SN")) if model == MODEL else "",
        }

    @property
    def raw_family(self):
        """Whose firmware, where that changes the raw readings a calibration set is made of: on the
        H, "hugen79", "DiSlord" or "open"; None on the F V2, whose firmwares read the same raw values."""
        if not self.is_h:
            return None
        return "open" if self.open_h else "DiSlord" if self.dislord else "hugen79"

    @property
    def has_device_isolation(self):
        """The device's own calibration has an isolation step (`cal isoln`): both of the H's
        firmwares and the open firmware from image 3; SYSJOINT's stock firmware has none."""
        return self.is_h or (self.open_firmware_image or 0) >= 3

    @property
    def open_h_image(self):
        """The H's open firmware's image number (4 for "open-h-0.1.0-i4"), or None."""
        fw = self.identity.get("firmware", "")
        tail = fw.rsplit("-i", 1)[1] if self.open_h and "-i" in fw else ""
        return int(tail) if tail.isdigit() else None

    @property
    def is_h(self):
        return self.identity["model"] == MODEL_H

    @property
    def limits(self):
        """What this analyser can do (MODELS): max_hz, max_points, segment_points, slots, screen."""
        return MODELS[self.identity["model"]]

    # Device state

    def battery_volts(self):
        return float(self.command("vbat")[0].split()[0]) / 1000

    def sweep_range(self):
        """(start, stop, points) of the device's own sweep."""
        start, stop, points = (int(w) for w in self.command("sweep")[0].split())
        if stop < 0:
            # hugen79's firmware on the H keeps a sweep set by centre and span as the centre and
            # the span made negative: "888000000 -200000000 101".
            start, stop = start + stop // 2, start - stop // 2
        return start, stop, points

    @property
    def open_firmware_image(self):
        """The open firmware's image number (3 for "open-0.4.0-i3"), or None for the stock firmware."""
        fw = self.identity.get("firmware", "")
        if fw.startswith("open-h-"):
            return None  # the H's open firmware: none of the F V2's open-firmware commands
        if fw.startswith("open-") and "-i" in fw:
            tail = fw.rsplit("-i", 1)[1]
            return int(tail) if tail.isdigit() else None
        return None

    def set_point_averaging(self, n):
        """Measure each point n times (1 to 16) and average it on the analyser: the open firmware
        from image 3. The analyser forgets it at power-off."""
        image = self.open_firmware_image
        if self.open_h and (self.open_h_image or 0) >= 2:
            pass  # the H's open firmware: each reading over n blocks of its detector
        elif image is None or image < 3:
            raise DeviceRefused("this firmware doesn't average points on the analyser (the open firmware does, from image 3)")
        if not 1 <= int(n) <= 16:
            raise ValueError("point averaging takes 1 to 16")
        reply = self.checked(f"avg {int(n):d}")
        if any(line.startswith("usage") for line in reply):
            raise DeviceRefused(" ".join(reply))

    def device_calibration(self):
        """What the device has measured for its own calibration, e.g. ['load', 'open', 'short'].
        Once worked out, the H reports the open as Es, the short as Er and the through as Et."""
        words = set(" ".join(self.command("cal")).split())
        found = {"load": {"load"}, "open": {"open", "Es"}, "short": {"short", "Er"}, "thru": {"thru", "Et"}, "isoln": {"isoln"}}
        return [name for name, said in found.items() if words & said]

    def restore(self):
        """Leave the device as it was found: its own sweep range, correction on."""
        if self.is_h:
            if self._correction_off:
                self.command("cal on")
                self._correction_off = False
            if self._paused:
                if self.dislord:
                    # A scan left its point count as its own. A start or stop sent would also switch
                    # its screen from centre and span to start and stop, so only the count goes back
                    # (`sweep` skips zeros), unless a calibration step moved its range.
                    start, stop = self.home[:2] if self._moved else (0, 0)
                    self.command(f"sweep {start:d} {stop:d} {self.home[2]:d}")
                    self._moved = False
                self.command("resume")  # its own sweep again (hugen79's: its calibration from its slot)
                self._paused = False
            return
        if self._moved:
            self.command("sweep %d %d %d" % self.home)
            self._moved = False
        if self._correction_off:
            self.command("cal on")
            self._correction_off = False

    # Measuring

    def scan(self, start, stop, points, raw=False):
        """One scan of 11 to 301 points (101 on the H): frequencies, S11 and S21 as the device gives them.

        raw: DiSlord's firmware leaves its correction out of this scan; elsewhere sweep() switches it off."""
        most = self.limits["max_points"]
        if not MIN_POINTS <= points <= most:
            raise ValueError(f"a scan takes {MIN_POINTS} to {most} points")
        if self.is_h:
            return self._scan_h(start, stop, points, raw)
        self._moved = True
        # Up to about 140 ms a point on the open firmware with `avg 16` (the stock one: 25 ms at most).
        lines = self.command(f"scan {start:d} {stop:d} {points:d} 7", timeout=self.timeout + points * 0.25)
        freqs, s11, s21 = [], [], []
        for line in lines:
            n = line.split()
            if len(n) != 5:
                raise OSError(f"unexpected reply to scan: {line!r}")
            freqs.append(int(n[0]))
            s11.append(complex(float(n[1]), float(n[2])))
            s21.append(complex(float(n[3]), float(n[4])))
        if len(freqs) != points:
            raise OSError(f"scan returned {len(freqs)} of {points} points")
        return freqs, s11, s21

    def _scan_h(self, start, stop, points, raw):
        if not MIN_HZ <= start <= stop <= self.limits["max_hz"]:
            raise ValueError(f"the NanoVNA-H covers {format_hz(MIN_HZ)} to {format_hz(self.limits['max_hz'])}")
        self._paused = True
        if self.dislord or self.open_h:
            return self._scan_dislord(start, stop, points, raw)
        # hugen79's firmware cuts a scan short at a touch or the jog switch, or what it takes for
        # one, and says nothing: past the first point its arrays still hold the scan before. Real
        # readings never repeat exactly, so a scan that does is taken again.
        for _ in range(4):
            freqs, s11, s21 = self._scan_hugen79(start, stop, points)
            last, self._last_readings = getattr(self, "_last_readings", ([], [])), (s11, s21)
            n = min(len(s11), len(last[0]), len(last[1]))
            if n < 3 or s11[1:n] != last[0][1:n] or s21[1:n] != last[1][1:n]:
                return freqs, s11, s21
        raise OSError("the NanoVNA-H keeps cutting its scans short: is something pressing its screen or its jog switch?")

    def _scan_hugen79(self, start, stop, points):
        # About 0.85 s for 101 points; it answers when the scan is done.
        reply = self.command(f"scan {start:d} {stop:d} {points:d}", timeout=self.timeout + points * 0.1)
        if reply:
            raise DeviceRefused(f"the analyser refused the scan: {reply[0]}")
        freqs = [int(line) for line in self.command("frequencies")]

        def values(n):
            out = []
            for line in self.command(f"data {n}"):
                re, im = line.split()
                out.append(complex(float(re), float(im)))
            return out

        s11, s21 = values(0), values(1)
        if not len(freqs) == len(s11) == len(s21) == points:
            raise OSError(f"scan returned {len(freqs)} of {points} points")
        if (freqs[0], freqs[-1]) != (start, stop):
            raise OSError("the analyser's points don't match the scan asked for")
        return freqs, s11, s21

    def _scan_dislord(self, start, stop, points, raw):
        # Frequency, S11 and S21 (1, 2, 4), without its electrical delay or S21 offset (16, 32),
        # and raw without its correction (8). Its bandwidth sets the time: up to about 0.3 s a point.
        mask = 0b110111 | (0b1000 if raw else 0)
        lines = self.command(f"scan {start:d} {stop:d} {points:d} {mask:d}", timeout=self.timeout + points * 0.3)
        freqs, s11, s21 = [], [], []
        for line in lines:
            # Its numbers take a comma when the analyser is set to show one.
            n = line.replace(",", ".").split()
            try:
                if len(n) != 5:
                    raise ValueError(line)
                f, (a, b, c, d) = int(n[0]), map(float, n[1:])
            except ValueError:
                if not freqs:
                    raise DeviceRefused(f"the analyser refused the scan: {line}")
                raise OSError(f"unexpected reply to scan: {line!r}")
            freqs.append(f)
            s11.append(complex(a, b))
            s21.append(complex(c, d))
        if len(freqs) != points:
            raise OSError(f"scan returned {len(freqs)} of {points} points")
        if (freqs[0], freqs[-1]) != (start, stop):
            raise OSError("the analyser's points don't match the scan asked for")
        return freqs, s11, s21

    def sweep(self, start, stop, points=101, raw=False):
        """A sweep of any length, stitched from scans.

        raw=False: readings with the device's own calibration applied.
        raw=True: uncorrected readings, for calibrating on the computer.
        """
        freqs, s11, s21 = [], [], []
        if not raw and self._correction_off:
            # Left off by an earlier raw sweep; a scan of the same range would not bring it back.
            self.command("cal on")
            self._correction_off = False
        if raw and self.is_h and not (self.dislord or self.open_h) and self._correction_was_on and not self._correction_off:
            # The H's scans don't touch its correction: off once, for the whole sweep.
            self.command("cal off")
            self._correction_off = True
        plan = segments(int(start), int(stop), int(points), self.limits["max_hz"], self.limits["segment_points"])
        for a, b, n in plan:
            if raw and not self.is_h:
                # A change of range switches the device's correction back on, so the
                # range goes first, then the correction is switched off, then the scan.
                self._moved = True
                self.command(f"sweep {a:d} {b:d} {n:d}")
                self.command("cal off")
                self._correction_off = True
            f, r, t = self.scan(a, b, n, raw=raw)
            freqs += f
            s11 += r
            s21 += t
        zeros = not raw and not any(s11) and not any(s21)
        return Sweep(freqs, s11, s21, raw=raw, outside_device_cal=zeros, analyser=self.limits["title"], firmware=self.raw_family)

    # The device's own calibration and its save slots (docs/device-protocol.md)

    def _range_now(self):
        start, stop, points = self.sweep_range()
        return start, stop, points

    def recall(self, slot):
        """Load save slot 0-6: its calibration and its sweep. Returns ((start, stop, points), changed).

        An empty slot loads nothing, and neither does one holding what is loaded already; the
        two can't be told apart, so `changed` is False for both.
        """
        self._check_slot(slot)  # the F V2's firmware reads a word that isn't a number as slot 0
        if self.open_h and self.open_h_image < 4:
            raise DeviceRefused("the H's open firmware has save slots from image 4")
        if self.is_h:
            self.restore()
        before = (self._range_now(), self.device_calibration(), self.command("data 2"))
        try:
            self.checked(f"recall {slot:d}")
        except DeviceRefused as e:
            # The H's open firmware says so for an empty slot, and loads nothing, as the others do.
            if not (self.open_h and "empty" in str(e)):
                raise
        after = (self._range_now(), self.device_calibration(), self.command("data 2"))
        self.home, self._moved = after[0], False  # the device keeps this range now
        if self.is_h:
            # It paused, loaded the slot and sweeps again by itself.
            self._paused = self._unsaved = self._correction_off = False
            self._correction_was_on = "cal'ed" in " ".join(self.command("cal"))
        return after[0], after != before

    def _check_slot(self, slot):
        slots = self.limits["slots"]
        if slot not in slots:
            raise ValueError(f"the device has slots {slots[0]} to {slots[-1]}")

    def save(self, slot):
        """Keep the device's own calibration and sweep in save slot 0-6 (0-4 on the H), replacing what it held."""
        self._check_slot(slot)
        if self.open_h:
            if self.open_h_image < 4:
                raise DeviceRefused("the H's open firmware has save slots from image 4")
            # It keeps the calibration in use, its correction on or off as it is: on, as the
            # app leaves it.
            self.restore()
            self.checked(f"save {slot:d}", timeout=10)
            return
        if self.is_h:
            if self._unsaved:
                # As it is: resuming first would work the calibration out again from the slot saved
                # last. Its correction on, so the slot keeps it switched on.
                if self._correction_off:
                    self.command("cal on")
                    self._correction_off = False
            else:
                self.restore()  # its own sweep and the calibration for it, not the last scan's points
            self.command(f"save {slot:d}", timeout=10)
            self._unsaved = False
            self.restore()
            return
        self.checked(f"save {slot:d}", timeout=10)

    def device_calibration_step(self, standard, start, stop, points, first=False):
        """Take one standard into the device's own calibration; returns the scan it copied.

        The device measures nothing for a step: it copies its last scan. So: the range, the
        correction off (first=True empties the old calibration instead), one scan, the step.
        """
        if standard not in DEVICE_STEPS:
            raise ValueError("the device's own calibration takes open, short, load, isolation and through")
        if standard == "isolation" and not self.has_device_isolation:
            raise DeviceRefused("this firmware's own calibration has no isolation step (SYSJOINT's stock firmware)")
        if self.is_h:
            # The H copies its whole 101-point arrays: the calibration covers its 101 points. After
            # the reset its correction is off, so the scan is raw.
            if int(points) != self.limits["max_points"]:
                raise ValueError(f"the NanoVNA-H's own calibration takes {self.limits['max_points']} points")
            if first:
                self.command("cal reset")
                self._correction_was_on = self._correction_off = False
            freqs, s11, s21 = self.scan(int(start), int(stop), int(points), raw=True)
            if self.open_h:
                # It measures the standard itself, over its own sweep, as DiSlord's does.
                self.command(f"sweep {int(start):d} {int(stop):d} {int(points):d}")
                self.checked(f"cal {DEVICE_STEPS[standard]}", timeout=60)
            elif self.dislord:
                # It measures the standard itself, over its own sweep: that becomes this range. At
                # least 100 Hz of bandwidth, so a few seconds.
                self.command(f"sweep {int(start):d} {int(stop):d} {int(points):d}")
                self._moved = True
                self.command(f"cal {DEVICE_STEPS[standard]}", timeout=60)
            else:
                self.command(f"cal {DEVICE_STEPS[standard]}")
            return Sweep(freqs, s11, s21, raw=True)
        if not MIN_POINTS <= points <= MAX_POINTS:
            raise ValueError(f"the device's own calibration has {MIN_POINTS} to {MAX_POINTS} points")
        self._moved = True
        self.command(f"sweep {int(start):d} {int(stop):d} {int(points):d}")
        self.command("cal reset" if first else "cal off")
        self._correction_off = not first
        freqs, s11, s21 = self.scan(int(start), int(stop), int(points))
        # The open firmware measures the standard itself, averaged: up to about 45 s.
        self.checked(f"cal {DEVICE_STEPS[standard]}", timeout=90)
        # Between steps (and after them) the device stays on the calibration's range: closing
        # the port must not move it back.
        self.home = (int(start), int(stop), int(points))
        return Sweep(freqs, s11, s21, raw=True)

    def finish_device_calibration(self, start, stop, points, slot=None):
        """Work out the device's own calibration, switch it on and keep it in `slot` if given.

        The device is left on this range afterwards: its calibration holds only there. Returns
        None, or why the slot was refused (the open firmware's image 3 has no storage): the
        calibration is made and in use all the same.
        """
        if slot is not None:
            self._check_slot(slot)
        if self.open_h:
            # Image 3 of the H's open firmware keeps its calibration in RAM, on its own sweep.
            self.command(f"sweep {int(start):d} {int(stop):d} {int(points):d}")
            self.checked("cal done", timeout=10)
            self.home = self.sweep_range()
            self._moved = self._correction_off = False
            self._correction_was_on = True
            if slot is None:
                return None
            if self.open_h_image < 4:
                return "this firmware keeps its calibration until power-off; its slots come with image 4"
            self.save(slot)
            return None
        if self.is_h:
            # It follows a slot: whenever the range changes, the firmware works the calibration out
            # again from the slot saved or recalled last. So it goes in one, before anything resumes.
            if slot is None:
                raise ValueError("the NanoVNA-H's own calibration goes in a slot (0 to 4)")
            # Its own sweep becomes the calibration's range (DiSlord's takes the point count too).
            self.command(f"sweep {int(start):d} {int(stop):d}" + (f" {int(points):d}" if self.dislord else ""))
            self.command("cal done", timeout=10)
            self.home = self.sweep_range()
            self._moved = False
            self._paused = self._correction_was_on = True
            # DiSlord's keeps a calibration in memory whatever the range; hugen79's only in a slot.
            self._unsaved = not self.dislord
            self._correction_off = False
            self.save(slot)
            return None
        # The device works the calibration out for its current sweep: make sure that is the one.
        self.home = (int(start), int(stop), int(points))
        self.command("sweep %d %d %d" % self.home)
        self.checked("cal done", timeout=10)
        self.command("cal on")
        self._correction_off = False
        self._moved = False
        if slot is not None:
            try:
                self.save(slot)
            except DeviceRefused as e:
                return str(e)
        return None

    def watch(self, freq, raw=False):
        """One averaged reading at a single frequency: (s11, s21)."""
        sweep = self.sweep(freq, freq, MIN_POINTS, raw=raw)
        return sum(sweep.s11) / len(sweep), sum(sweep.s21) / len(sweep)

    # Firmware updates (the open firmware from 0.5.1: `update` and `restart`)

    @property
    def can_update(self):
        """The open firmware with `update`: a new firmware goes over USB, no button needed."""
        return self.open_firmware_image is not None and any(line.split(":")[0] == "update" for line in self.command("help"))

    @staticmethod
    def check_firmware(data):
        """What the analyser checks too, before anything is sent: the size the bootloader takes,
        the stack pointer in RAM, the start inside the image. Raises ValueError."""
        if not 1024 <= len(data) <= UPDATE_MAX:
            raise ValueError(f"{len(data)} bytes: a firmware is 1 KB to {UPDATE_MAX} bytes")
        sp, pc = struct.unpack_from("<II", data)
        if not 0x20000400 <= sp <= 0x20010000:
            raise ValueError(f"not a firmware for this analyser: its stack pointer {sp:#010x} isn't in RAM")
        if not (pc & 1) or not 0x08010000 <= pc < 0x08010000 + len(data):
            raise ValueError(f"not a firmware for this analyser: its start {pc:#010x} isn't inside it")

    def update(self, data, progress=None):
        """Writes data as update.bin on the analyser's drive, in pieces it acknowledges; the
        bootloader installs it at the next start (restart()). Raises DeviceRefused."""
        if self.is_h:
            raise DeviceRefused("the NanoVNA-H's firmware isn't installed from here: these firmwares are the F V2's")
        self.check_firmware(data)
        if not self.can_update:
            raise DeviceRefused("this firmware can't take an update over USB (the open firmware can, from 0.5.1): "
                                "use the middle button and the drive")
        self.restore()  # before the update: afterwards the analyser restarts
        os.write(self.fd, f"update {len(data)} {zlib.crc32(data):08x}\r".encode())
        rx = b""

        def line(timeout):
            nonlocal rx
            deadline = time.monotonic() + timeout
            while b"\r\n" not in rx:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not select.select([self.fd], [], [], remaining)[0]:
                    raise TimeoutError(f"no answer from the analyser within {timeout:.0f} s")
                rx += os.read(self.fd, 4096)
            text, rx = rx.split(b"\r\n", 1)
            return text.decode("ascii", "replace").strip()

        line(3)  # the echo
        reply = line(5)
        if reply != "ready":
            self._read_reply(3, required=False)
            raise DeviceRefused(reply)
        for k in range(0, len(data), UPDATE_PIECE):
            os.write(self.fd, data[k:k + UPDATE_PIECE])
            reply = line(10)  # a piece can wait for a 4 KB block's erase and write
            if reply != "ok":
                self._read_reply(3, required=False)
                raise DeviceRefused(reply)
            if progress:
                progress(min(k + UPDATE_PIECE, len(data)), len(data))
        reply = line(20)
        self._read_reply(3, required=False)
        if not reply.startswith("update: written"):
            raise DeviceRefused(reply)

    def restart(self):
        """The analyser starts again through its bootloader, which installs update.bin. The port
        goes away: this connection is closed."""
        self.restore()
        os.write(self.fd, b"restart\r")
        time.sleep(0.5)
        os.close(self.fd)
        self.fd = None

    # Sweeps the analyser saved as files on its own drive (the open firmware from 0.5.3: `files`,
    # `file read`, `file delete`)

    @property
    def has_files(self):
        """The open firmware from 0.5.3: files on the analyser's drive, listed, read and deleted over USB."""
        image = self.open_firmware_image
        if image is None or image < 5:
            return False
        version = self.identity["firmware"][len("open-"):].rsplit("-i", 1)[0].split(".")
        return all(v.isdigit() for v in version) and [int(v) for v in version] >= [0, 5, 3]

    def _need_files(self):
        if not self.has_files:
            raise DeviceRefused("this firmware keeps no files on the analyser's drive (the open firmware does, from 0.5.3)")

    def list_files(self):
        """The plain files in the root of the analyser's drive as (name, size) pairs, and the bytes
        saved sweeps can still take there."""
        self._need_files()
        files, free = [], 0
        for line in self.checked("files", timeout=5):
            words = line.split()
            if len(words) != 2 or not words[1].isdigit():
                raise OSError(f"unexpected reply to files: {line!r}")
            if words[0] == "free":
                free = int(words[1])
            else:
                files.append((words[0], int(words[1])))
        return files, free

    def read_file(self, name, size):
        """A file's bytes, exactly `size` of them: the size `list_files` gives."""
        self._need_files()
        check_file_name(name)
        echo = f"file read {name}\r\n".encode("ascii")
        os.write(self.fd, echo[:-1])
        # Framed as `capture`; about 20 KB a second.
        return self._read_framed(echo, int(size), 5 + size / 10_000, "file read")

    def delete_file(self, name):
        """Deletes a file from the analyser's drive. The firmware refuses one it didn't write."""
        self._need_files()
        check_file_name(name)
        self.checked(f"file delete {name}", timeout=10)

    def _read_framed(self, echo, size, timeout, what):
        """The echoed command line, exactly `size` bytes, then the prompt: read by length, because the
        bytes can contain the prompt's. A refusal ("what: why") instead is raised as DeviceRefused."""
        want = len(echo) + size + len(PROMPT)
        buf = b""
        deadline = time.monotonic() + timeout
        refusal = echo + what.encode("ascii") + b": "
        while True:
            # The bytes are whole when the prompt follows exactly `size` of them. A refusal can be
            # longer than a small file would have been: it is told by its start and its end.
            if len(buf) >= want and buf[want - len(PROMPT):want] == PROMPT and not (buf.startswith(refusal) and len(buf) > want):
                return buf[len(echo):len(echo) + size]
            if buf.startswith(refusal) and buf.endswith(b"\r\n" + PROMPT):
                raise DeviceRefused(buf[len(echo):-len(PROMPT)].decode("ascii", "replace").strip())
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.fd], [], [], remaining)[0]:
                # Whatever is left of the reply goes, so the next command finds a prompt.
                self._read_reply(1, required=False)
                raise TimeoutError(f"{what} stopped at {len(buf)} of {want} bytes")
            buf += os.read(self.fd, 65536)

    def capture(self):
        """A screenshot of the device as PNG bytes."""
        width, height = self.limits["screen"]
        os.write(self.fd, b"capture\r")
        want = len(b"capture\r\n") + width * height * 2 + len(PROMPT)
        buf = b""
        deadline = time.monotonic() + 30
        # Read by length: the pixels can contain the bytes of the prompt.
        while len(buf) < want:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.fd], [], [], remaining)[0]:
                raise TimeoutError(f"screenshot stopped at {len(buf)} of {want} bytes")
            buf += os.read(self.fd, 65536)
        pixels = buf[len(b"capture\r\n"):-len(PROMPT)]
        rgb = bytearray()
        for (v,) in struct.iter_unpack(self.limits["pixel_order"] + "H", pixels):  # RGB565: the F V2 low byte first, the H high
            rgb += bytes(((v >> 11) * 255 // 31, ((v >> 5) & 63) * 255 // 63, (v & 31) * 255 // 31))
        return png(width, height, bytes(rgb))


def check_file_name(name):
    """A name for the analyser's shell: one word of printable characters, as an 8.3 name is. Anything
    else would be read as more words, or as a second command after a line end."""
    if not name or len(name) > 12 or any(not "!" <= c <= "~" for c in name):
        raise ValueError(f"{name!r} isn't a file name on the analyser's drive (8.3, like SWEEP001.S1P)")


def find_file(files, name):
    """(name, size) of the file of that name in a listing, matched regardless of case as the
    analyser's drive does; ValueError when there is none."""
    for listed in files:
        if listed[0].upper() == name.upper():
            return listed
    raise ValueError(f"no file named {name!r} on the analyser; see 'vna.py files'")


class DeviceRefused(OSError):
    """The analyser said it can't do what was asked (the open firmware's `save: ...` and the like)."""


class AppError(OSError):
    """VMAT VNA.app refused, or couldn't do, what was asked."""


class AppClient:
    """The analyser through the running VMAT VNA.app's local API."""

    def __init__(self, url=None, timeout=10):
        self.url = url or API_URL
        self.timeout = timeout

    def close(self):
        pass

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def call(self, method, path, body=None, timeout=None):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(self.url + path, data=data, method=method,
                                     headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout or self.timeout) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            with e:
                try:
                    msg = json.load(e).get("error", str(e))
                except ValueError:
                    msg = str(e)
            raise AppError(msg) from None
        except urllib.error.URLError as e:
            raise AppError(f"VMAT VNA.app isn't answering at {self.url}: {e.reason}") from None

    def status(self):
        return self.call("GET", "/status")

    @property
    def identity(self):
        device = self.status().get("device")
        if not device:
            raise AppError("VMAT VNA.app is running but not connected to the analyser")
        return {"model": device["model"], "firmware": device["firmware"], "build": "", "serial": device["serial"]}

    @staticmethod
    def to_sweep(reply):
        """The Sweep in a reply of /sweep or /sweeps/data."""
        rows = reply["data"]["rows"]
        return Sweep([r[0] for r in rows], [complex(r[1] or 0, r[2] or 0) for r in rows],
                     [complex(r[3] or 0, r[4] or 0) for r in rows],
                     outside_device_cal=reply.get("outside_device_calibration", False), has_s21=reply.get("has_s21", True))

    def sweep(self, start=None, stop=None, points=None, raw=False):
        """Runs a sweep in the app, with the calibration the app has in use, and returns it."""
        if raw:
            raise AppError("raw readings need the analyser to itself: quit VMAT VNA.app first")
        body = {k: v for k, v in (("start_hz", start), ("stop_hz", stop), ("points", points)) if v is not None}
        # The app answers when the sweep is done; a long one takes a while.
        reply = self.call("POST", "/sweep", body, timeout=60 + (points or 1601) * 0.08)
        sweep = self.to_sweep(reply)
        sweep.calibration = reply.get("calibration", "device")
        return sweep

    def last_sweep(self):
        return self.to_sweep(self.call("GET", "/sweep"))

    def capture(self):
        """A screenshot of the device as PNG bytes."""
        return base64.b64decode(self.call("GET", "/screenshot", timeout=70)["png_base64"])

    # The analyser's files, as NanoVNA has them; the app refuses when its firmware keeps none.

    def list_files(self):
        reply = self.call("GET", "/device/files", timeout=30)
        return [(f["name"], f["size"]) for f in reply["files"]], reply["free_bytes"]

    def read_file(self, name, size=None):
        """A file's bytes; the app finds its size itself."""
        check_file_name(name)
        return base64.b64decode(self.call("GET", "/device/files/" + urllib.parse.quote(name, safe=""), timeout=100)["base64"])

    def delete_file(self, name):
        check_file_name(name)
        self.call("DELETE", "/device/files/" + urllib.parse.quote(name, safe=""), timeout=30)


def app_status(url=None):
    """The app's /status, or None if VMAT VNA.app isn't running."""
    try:
        with urllib.request.urlopen((url or API_URL) + "/status", timeout=0.5) as r:
            return json.load(r)
    except (OSError, ValueError):
        return None


def open_vna(port=None, direct=False):
    """The analyser: through VMAT VNA.app if it's running (it holds the serial port), else directly.

    direct=True, or a port given, never goes through the app.
    """
    if not direct and port is None and not os.environ.get("VNA_PORT"):
        s = app_status()
        if s is not None:
            if not s["connected"]:
                raise AppError("VMAT VNA.app is running but not connected to the analyser; "
                               "connect it in the app, or quit the app")
            return AppClient()
    return NanoVNA(port)


# Kept sweeps on disk: Touchstone files the app shows to compare against

def kept_sweep_path(name, ports=None):
    if not name or "/" in name or ":" in name or name.startswith("."):
        raise ValueError("a sweep's name can't be empty, start with a dot or contain a slash or a colon")
    folder = os.path.join(data_dir(), "sweeps")
    if ports:
        return os.path.join(folder, f"{name}.s{ports}p")
    for ext in (".s2p", ".s1p"):
        if os.path.exists(os.path.join(folder, name + ext)):
            return os.path.join(folder, name + ext)
    raise ValueError(f"no kept sweep named {name!r}")


def list_kept_sweeps():
    files = glob.glob(os.path.join(data_dir(), "sweeps", "*.[sS][12][pP]"))
    return sorted({os.path.basename(p)[:-4] for p in files})


def load_kept_sweep(name):
    path = kept_sweep_path(name)
    with open(path) as f:
        sweep = read_touchstone(f.read())
    sweep.has_s21 = path.lower().endswith(".s2p")
    return sweep


def keep_sweep(sweep, name):
    """Keeps a sweep under a name, where the app's Compare tool finds it."""
    path = kept_sweep_path(name, 2 if sweep.has_s21 else 1)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    for other in (kept_sweep_path(name, 1), kept_sweep_path(name, 2)):
        if os.path.exists(other):
            os.remove(other)
    with open(path, "w") as f:
        f.write(sweep.touchstone(2 if sweep.has_s21 else 1))
    return path


# Calibration sets on disk

def data_dir():
    if os.environ.get("VNA_DATA_DIR"):
        return os.environ["VNA_DATA_DIR"]
    if sys.platform == "darwin":
        return os.path.expanduser("~/Library/Application Support/VMAT VNA")
    return os.path.join(os.environ.get("XDG_DATA_HOME", os.path.expanduser("~/.local/share")), "vmat-vna")


def calibration_path(name):
    if not name or "/" in name or name.startswith("."):
        raise ValueError("a calibration name can't be empty, start with a dot or contain a slash")
    return os.path.join(data_dir(), "calibrations", name + ".json")


def list_calibrations():
    return sorted(os.path.basename(p)[:-5] for p in glob.glob(os.path.join(data_dir(), "calibrations", "*.json")))


def load_calibration(name):
    try:
        with open(calibration_path(name)) as f:
            return Calibration.from_json(f.read())
    except FileNotFoundError:
        raise ValueError(f"no calibration named {name!r}; see 'vna.py cal list'") from None


def save_calibration(cal):
    path = calibration_path(cal.name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(cal.to_json())
    return path


def measure_calibration(vna, name, start, stop, points, through=False, prompt=input, kit=IDEAL_KIT):
    """Walk through the standards on port 1 (and a through to port 2) and return a Calibration."""
    raw = {}
    for key, text in (("open", "the OPEN on port 1"), ("short", "the SHORT on port 1"),
                      ("load", "the LOAD on port 1")):
        prompt(f"Connect {text}, then press Return. ")
        raw[key] = vna.sweep(start, stop, points, raw=True)
    freqs = raw["open"].freqs
    extra = {}
    if through:
        prompt("Leave the LOAD on port 1 and port 2 open (isolation), then press Return. ")
        extra["isolation"] = vna.sweep(start, stop, points, raw=True).s21
        prompt("Connect port 1 to port 2 with the through cable, then press Return. ")
        extra["through"] = vna.sweep(start, stop, points, raw=True).s21
    return Calibration(name, freqs, raw["open"].s11, raw["short"].s11, raw["load"].s11, kit=kit,
                       analyser=vna.identity["model"], firmware=vna.raw_family, **extra)


def corrected(sweep, cal):
    """A raw sweep with a calibration applied. Refused (ValueError) for a sweep from another analyser
    than the one the calibration was measured on."""
    made_on = MODELS.get(cal.analyser, {}).get("title", cal.analyser)
    if made_on != sweep.analyser:
        raise ValueError(f"calibration {cal.name!r} was made on a {made_on}: its corrections don't fit this {sweep.analyser}")
    made_with = cal.firmware or ("hugen79" if cal.analyser == MODEL_H else None)
    if made_with and sweep.firmware and made_with != sweep.firmware:
        raise ValueError(f"calibration {cal.name!r} was measured with {made_with}'s firmware, and this {sweep.analyser} "
                         f"runs {sweep.firmware}'s, whose raw readings differ: measure it again")
    s11, s21 = cal.apply(sweep.freqs, sweep.s11, sweep.s21)
    return Sweep(sweep.freqs, s11, s21 if s21 is not None else [0j] * len(sweep), has_s21=s21 is not None,
                 analyser=sweep.analyser, firmware=sweep.firmware)


# Command line

def print_app_status(s):
    """The status of the analyser as VMAT VNA.app reports it."""
    device, sweep, cal = s["device"], s["sweep"], s["calibration"]
    print(f"Model       : {device['model']}, firmware {device['firmware']}")
    print(f"Serial      : {device['serial']}")
    if "battery_volts" in device:
        print(f"Battery     : {device['battery_volts']:.2f} V")
    print(f"Sweep       : {format_hz(sweep['start_hz'])} to {format_hz(sweep['stop_hz'])}, {sweep['points']} points"
          + (", continuous" if sweep["continuous"] else ""))
    print(f"Calibration : {cal['set'] + ' (kept on this Mac)' if cal['in_use'] == 'set' else 'the device' + chr(39) + 's own'}")
    print(f"Device cal  : {', '.join(cal['device_has']) or 'none'}")
    print("Through     : VMAT VNA.app" + (" in DEMO MODE: a simulated analyser" if s.get("demo") else ""))


def measure_calibration_in_app(app, name, start, stop, points, through=False, prompt=input):
    """The same walk through the standards, with the app measuring: its sheet shows each step."""
    state = app.call("POST", "/calibration/start", {"name": name, "start_hz": start, "stop_hz": stop,
                                                    "points": points, "through": through})
    words = {"open": "Connect the OPEN on port 1", "short": "Connect the SHORT on port 1",
             "load": "Connect the LOAD on port 1", "isolation": "Leave the LOAD on port 1 and port 2 open (isolation)",
             "through": "Connect port 1 to port 2 with the through cable"}
    try:
        while state["next"]:
            standard = state["next"]
            prompt(f"{words[standard]}, then press Return. ")
            state = app.call("POST", "/calibration/measure", {"standard": standard}, timeout=4 * (120 + points * 0.15) + 20)
            done = next(s for s in state["standards"] if s["standard"] == standard)
            if done["doubt"]:
                print(f"  Note: {done['doubt']}", file=sys.stderr)
        return app.call("POST", "/calibration/save", {})["saved"]
    except BaseException:
        app.call("POST", "/calibration/cancel", {})
        raise


def print_status(vna):
    start, stop, points = vna.sweep_range()
    ident = vna.identity
    print(f"Model       : {ident['model']}, firmware {ident['firmware']} ({ident['build']})")
    print(f"Serial      : {ident['serial']}")
    print(f"Battery     : {vna.battery_volts():.2f} V")
    print(f"Sweep       : {format_hz(start)} to {format_hz(stop)}, {points} points")
    print(f"Device cal  : {', '.join(vna.device_calibration()) or 'none'}")


def print_sweep(sweep, with_s21):
    swrs = sweep.swr()
    best = min(range(len(sweep)), key=swrs.__getitem__)
    z = impedance(sweep.s11[best])
    print(f"{len(sweep)} points, {format_hz(sweep.freqs[0])} to {format_hz(sweep.freqs[-1])}")
    if sweep.raw:
        print("Raw readings, not corrected: save them with -o, or correct them with --cal.")
        return
    if sweep.outside_device_cal:
        return
    print(f"Lowest SWR  : {swrs[best]:.3f} at {format_hz(sweep.freqs[best])} "
          f"(return loss {return_loss_db(sweep.s11[best]):.1f} dB, {z.real:.1f} {z.imag:+.1f}j ohm)")
    if with_s21:
        gains = sweep.gain_db()
        top = max(range(len(sweep)), key=gains.__getitem__)
        print(f"Highest S21 : {gains[top]:.2f} dB at {format_hz(sweep.freqs[top])}")


def write_sweep(sweep, path):
    ext = os.path.splitext(path)[1].lower()
    if ext not in (".s1p", ".s2p", ".csv"):
        raise ValueError("output file must end in .s1p, .s2p or .csv")
    text = sweep.csv() if ext == ".csv" else sweep.touchstone(2 if ext == ".s2p" else 1)
    with open(path, "w") as f:
        f.write(text)


def measure_device_calibration(vna, start, stop, points, through=False, slot=None, prompt=input):
    """Walk through the standards on port 1 (and a through) for the device's own calibration."""
    steps = ["open", "short", "load"] + ((["isolation"] if vna.has_device_isolation else []) + ["through"] if through else [])
    words = {"open": "the OPEN on port 1", "short": "the SHORT on port 1", "load": "the LOAD on port 1",
             "isolation": "the LOAD on port 1 and nothing on port 2", "through": "port 1 to port 2 with the through cable"}
    for k, standard in enumerate(steps):
        prompt(f"Connect {words[standard]}, then press Return. ")
        vna.device_calibration_step(standard, start, stop, points, first=k == 0)
    return vna.finish_device_calibration(start, stop, points, slot)


def wait_for_analyser(port, seconds):
    """After a restart: the firmware it answers with, once it is back; None if it isn't in time."""
    deadline = time.monotonic() + seconds
    time.sleep(3)  # the old port has to go first
    while time.monotonic() < deadline:
        time.sleep(1)
        print(".", end="", flush=True)
        try:
            with NanoVNA(port) as vna:
                return vna.identity["firmware"]
        except (OSError, TimeoutError):
            continue
    return None


def files_command(vna, args):
    """`files`, `get` and `delete`: the same on the analyser's port and through the app."""
    if args.cmd == "files":
        files, free = vna.list_files()
        for name, size in files:
            print(f"{name:12}  {size:7d} bytes")
        print(f"{len(files)} file{'' if len(files) == 1 else 's'}; room for {free // 1024} KB more")
    elif args.cmd == "get":
        name, size = find_file(vna.list_files()[0], args.name)
        data = vna.read_file(name, size)
        path = args.output or name.lower()
        with open(path, "wb") as f:
            f.write(data)
        print(f"Wrote {path} ({len(data)} bytes)")
    elif args.cmd == "delete":
        vna.delete_file(args.name)
        print(f"Deleted {args.name} from the analyser's drive")


def main_through_app(app, args):
    """The commands while VMAT VNA.app is running and holds the analyser."""
    if args.cmd == "update":
        raise AppError("an update needs the analyser to itself: quit VMAT VNA.app first")
    if args.cmd in ("files", "get", "delete"):
        files_command(app, args)
        return 0
    if args.cmd in ("recall", "save"):
        print(app.call("POST", f"/device/{args.cmd}", {"slot": args.slot})["done"])
        return 0
    if args.cmd == "cal" and args.action == "device":
        state = app.call("POST", "/calibration/start", {"on_device": True, "start_hz": args.start, "stop_hz": args.stop,
                                                        "points": args.points, "through": args.through, "save_slot": args.save})
        words = {"open": "the OPEN on port 1", "short": "the SHORT on port 1", "load": "the LOAD on port 1",
                 "isolation": "the LOAD on port 1 and nothing on port 2", "through": "port 1 to port 2 with the through cable"}
        try:
            while state["next"]:
                input(f"Connect {words[state['next']]}, then press Return. ")
                state = app.call("POST", "/calibration/measure", {"standard": state["next"]}, timeout=4 * 120 + 20)
            app.call("POST", "/calibration/save", {}, timeout=60)
        except BaseException:
            app.call("POST", "/calibration/cancel", {})
            raise
        print("The device's own calibration is made" + (f" and kept in slot {args.save}" if args.save is not None else "")
              + "; VMAT VNA.app now uses it")
        return 0
    if args.cmd == "id":
        ident = app.identity
        print(f"{ident['model']} {ident['firmware']} {ident['serial']}")
    elif args.cmd == "status":
        print_app_status(app.status())
    elif args.cmd == "sweep":
        if args.cal:
            app.call("POST", "/settings", {"calibration": args.cal})
        if args.avg:
            app.call("POST", "/settings", {"point_averaging": args.avg})
        sweep = app.sweep(args.start, args.stop, args.points, raw=args.raw)
        print(f"Through VMAT VNA.app, with {'the device' + chr(39) + 's own calibration' if sweep.calibration == 'device' else 'its calibration ' + repr(sweep.calibration)}")
        if sweep.outside_device_cal:
            print("Warning: every reading is zero. The range is outside the device's own "
                  "calibration; choose a calibration with --cal.", file=sys.stderr)
        print_sweep(sweep, with_s21=sweep.has_s21)
        if args.output:
            write_sweep(sweep, args.output)
            print(f"Wrote {args.output}")
    elif args.cmd == "watch":
        raise AppError("watch needs the analyser to itself: quit VMAT VNA.app first, or use the app's Tune tool")
    elif args.cmd == "capture":
        with open(args.file, "wb") as f:
            f.write(app.capture())
        print(f"Wrote {args.file}")
    elif args.cmd == "cal":
        saved = measure_calibration_in_app(app, args.name, args.start, args.stop, args.points, args.through)
        print(f"Saved {saved}; VMAT VNA.app now uses it")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="NanoVNA-F V2 and NanoVNA-H control")
    ap.add_argument("--port", help="serial device (env VNA_PORT)")
    ap.add_argument("--direct", action="store_true", help="open the serial port even if VMAT VNA.app seems to be running")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("id", help="print the device's identity")
    sub.add_parser("ports", help="the analysers on USB, by port")
    sub.add_parser("status", help="identity, battery, sweep range and device calibration")

    p = sub.add_parser("sweep", help="run a sweep")
    p.add_argument("--start", type=parse_hz, required=True)
    p.add_argument("--stop", type=parse_hz, required=True)
    p.add_argument("--points", type=int, default=101)
    how = p.add_mutually_exclusive_group()
    how.add_argument("--raw", action="store_true", help="uncorrected readings")
    how.add_argument("--cal", metavar="NAME", help="correct with a calibration made by 'cal measure'")
    p.add_argument("--output", "-o", metavar="FILE", help="write .s1p, .s2p or .csv")
    p.add_argument("--avg", type=int, choices=(1, 2, 4, 8, 16), metavar="N",
                   help="measure each point N times and average it on the analyser (open firmware, image 3 on)")

    p = sub.add_parser("watch", help="print readings at one frequency until Ctrl-C")
    p.add_argument("--freq", type=parse_hz, required=True)
    p.add_argument("--cal", metavar="NAME")

    p = sub.add_parser("capture", help="save a screenshot of the device")
    p.add_argument("file", help="PNG file to write")

    p = sub.add_parser("cal", help="calibrations kept on this computer")
    cal = p.add_subparsers(dest="action", required=True)
    cal.add_parser("list")
    for name in ("show", "delete"):
        cal.add_parser(name).add_argument("name")
    m = cal.add_parser("measure", help="measure open, short and load (and a through)")
    m.add_argument("name")
    m.add_argument("--start", type=parse_hz, default=MIN_HZ)
    m.add_argument("--stop", type=parse_hz, help="default: the top of the analyser's range")
    m.add_argument("--points", type=int, default=401)
    m.add_argument("--through", action="store_true", help="also calibrate S21")
    d = cal.add_parser("device", help="make the device's own calibration (open, short, load, and a through)")
    d.add_argument("--start", type=parse_hz, default=MIN_HZ)
    d.add_argument("--stop", type=parse_hz, help="default: the top of the analyser's range")
    d.add_argument("--points", type=int, default=101, help=f"{MIN_POINTS} to {MAX_POINTS} (the NanoVNA-H: 101)")
    d.add_argument("--through", action="store_true", help="also calibrate S21")
    d.add_argument("--save", type=int, choices=SLOTS, metavar="SLOT",
                   help="keep it in save slot 0-6 (0-4 on a NanoVNA-H, where a slot is needed)")

    p = sub.add_parser("update", help="install a firmware over USB (the open firmware from 0.5.1; no button needed)")
    p.add_argument("file", help="the update.bin to install")
    p.add_argument("--no-restart", action="store_true", help="write it to the drive only; it installs at the next power-on")

    for name, what in (("recall", "load one of the device's save slots"), ("save", "keep the device's own calibration in a save slot")):
        sub.add_parser(name, help=what).add_argument("slot", type=int, choices=SLOTS, help="0 to 6 (0 to 4 on a NanoVNA-H)")

    sub.add_parser("files", help="the files on the analyser's drive: sweeps it saved (the open firmware from 0.5.3)")
    p = sub.add_parser("get", help="copy a file from the analyser's drive")
    p.add_argument("name", help="as 'files' lists it, e.g. SWEEP001.S1P")
    p.add_argument("--output", "-o", metavar="FILE", help="where to write it (default: the name in lower case, here)")
    sub.add_parser("delete", help="delete a file from the analyser's drive").add_argument("name")
    args = ap.parse_args(argv)

    try:
        if args.cmd == "cal" and args.action == "list":
            for name in list_calibrations():
                c = load_calibration(name)
                print(f"{name}: {format_hz(c.start)} to {format_hz(c.stop)}, {len(c.freqs)} points, "
                      f"{'with' if c.has_through else 'no'} through, {c.created}")
            return 0
        if args.cmd == "cal" and args.action == "show":
            c = load_calibration(args.name)
            print(f"{c.name}: {format_hz(c.start)} to {format_hz(c.stop)}, {len(c.freqs)} points")
            print(f"Standards: open, short, load{', through' if c.has_through else ''}; kit {c.kit['name']}")
            print(f"Made: {c.created}")
            return 0
        if args.cmd == "cal" and args.action == "delete":
            load_calibration(args.name)  # a clear message when the name is wrong
            os.remove(calibration_path(args.name))
            print(f"Deleted {args.name}")
            return 0

        if args.cmd == "ports":
            found = find_ports()
            for port, model in found:
                print(f"{port}  {MODELS[model]['title']}")
            if not found:
                print("No analyser on USB")
            return 0

        cal_set = load_calibration(args.cal) if getattr(args, "cal", None) else None
        with open_vna(args.port, direct=args.direct) as vna:
            if getattr(args, "stop", "") is None:
                # The top of this analyser's range: the F V2's or the H's.
                args.stop = MODELS.get(vna.identity["model"], MODELS[MODEL])["max_hz"]
            if isinstance(vna, AppClient):
                return main_through_app(vna, args)
            if args.cmd == "id":
                ident = vna.identity
                print(f"{ident['model']} {ident['firmware']} {ident['serial']}")
            elif args.cmd == "status":
                print_status(vna)
            elif args.cmd == "sweep":
                if args.avg:
                    vna.set_point_averaging(args.avg)
                sweep = vna.sweep(args.start, args.stop, args.points, raw=args.raw or cal_set is not None)
                if cal_set:
                    sweep = corrected(sweep, cal_set)
                    if cal_set.interpolates(sweep.freqs):
                        print("Note: calibration interpolated between its points", file=sys.stderr)
                if sweep.outside_device_cal:
                    print("Warning: every reading is zero. The range is outside the device's own "
                          "calibration; use --raw or --cal.", file=sys.stderr)
                print_sweep(sweep, with_s21=cal_set is None or cal_set.has_through)
                if args.output:
                    write_sweep(sweep, args.output)
                    print(f"Wrote {args.output}")
            elif args.cmd == "watch":
                try:
                    while True:
                        g, _ = vna.watch(args.freq, raw=cal_set is not None)
                        if cal_set:
                            g = cal_set.apply([args.freq], [g])[0][0]
                        z = impedance(g)
                        print(f"{time.strftime('%H:%M:%S')}  SWR {swr(g):7.3f}  RL {return_loss_db(g):6.1f} dB  "
                              f"{z.real:7.1f} {z.imag:+7.1f}j ohm", flush=True)
                except KeyboardInterrupt:
                    pass
            elif args.cmd == "capture":
                with open(args.file, "wb") as f:
                    f.write(vna.capture())
                print(f"Wrote {args.file}")
            elif args.cmd == "update":
                data = open(args.file, "rb").read()
                before = vna.identity["firmware"]
                shown = [-1]

                def progress(done, total):
                    if done * 100 // total != shown[0]:
                        shown[0] = done * 100 // total
                        print(f"\r{shown[0]:3d}% sent", end="", flush=True)

                vna.update(data, progress=progress)
                print(f"\rWrote {len(data)} bytes as update.bin on the analyser's drive")
                if args.no_restart:
                    print("It installs at the next power-on")
                    return 0
                vna.restart()
                print("Restarting: the bootloader installs it, then the analyser starts", end="", flush=True)
                after = wait_for_analyser(args.port, 60)
                print(f"\nWas {before}, now {after}" if after else "\nThe analyser hasn't come back within a minute: "
                      "switch it off and on; if it stays on the bootloader's screen, hold the middle button and use the drive")
            elif args.cmd == "recall":
                (start, stop, points), changed = vna.recall(args.slot)
                print(f"Recalled slot {args.slot}: {format_hz(start)} to {format_hz(stop)}, {points} points" if changed else
                      f"Slot {args.slot} is empty, or holds what was loaded already: nothing changed")
            elif args.cmd == "save":
                vna.save(args.slot)
                print(f"Saved the device's own calibration in slot {args.slot}")
            elif args.cmd in ("files", "get", "delete"):
                files_command(vna, args)
            elif args.cmd == "cal" and args.action == "device":
                unsaved = measure_device_calibration(vna, args.start, args.stop, args.points, args.through, args.save)
                if unsaved:
                    print(f"The device's own calibration is made and switched on, but not kept in slot {args.save}: {unsaved}")
                else:
                    print("The device's own calibration is made and switched on"
                          + (f"; kept in slot {args.save}" if args.save is not None else "; not kept in a slot, so it is lost at power-off"))
            elif args.cmd == "cal":
                c = measure_calibration(vna, args.name, args.start, args.stop, args.points, args.through)
                print(f"Saved {save_calibration(c)}")
    except (OSError, ValueError, TimeoutError) as e:
        sys.exit(f"vna: {e}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
