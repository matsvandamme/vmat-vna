#!/usr/bin/env python3
"""Control a SYSJOINT NanoVNA-F V2 vector network analyser over its USB serial port.

Standard library only (termios), so no pyserial needed. macOS/Linux.

    python3 vna.py status
    python3 vna.py sweep --start 800M --stop 900M --points 201
    python3 vna.py sweep --start 50k --stop 3G --points 1001 --raw -o full.s2p
    python3 vna.py sweep --start 800M --stop 900M --cal bench -o antenna.s1p
    python3 vna.py watch --freq 868M
    python3 vna.py cal measure bench --start 50k --stop 3G --points 401
    python3 vna.py capture screen.png

As a library:

    from vna import open_vna
    with open_vna() as vna:
        sweep = vna.sweep(800e6, 900e6, 201)
        print(min(sweep.swr()))

Frequencies take k, M and G suffixes. See docs/device-protocol.md for what the
device does with each command.
"""

import argparse
import cmath
import fcntl
import glob
import math
import os
import select
import struct
import subprocess
import sys
import termios
import time
import tty
import zlib

from vnacal import IDEAL_KIT, Z0, Calibration

MODEL = "NanoVNA-F_V2"
USB_VENDOR_ID, USB_PRODUCT_ID = 0x0483, 0x5740  # ST's generic virtual COM port IDs: not enough alone
USB_VENDOR = "SYSJOINT"
PROMPT = b"ch> "
MIN_HZ, MAX_HZ = 50_000, 3_000_000_000
MIN_POINTS, MAX_POINTS = 11, 301
# One 301-point scan takes longer than two shorter ones, so longer sweeps are stitched from these.
SEGMENT_POINTS = 201
SCREEN = (800, 480)


def find_port():
    """$VNA_PORT, else the serial port of the USB device that names itself SYSJOINT."""
    if os.environ.get("VNA_PORT"):
        return os.environ["VNA_PORT"]
    if sys.platform == "darwin":
        return _find_port_macos()
    ports = sorted(glob.glob("/dev/serial/by-id/*SYSJOINT*"))
    return ports[0] if ports else None


def _find_port_macos():
    # Other boards on the same Mac must be left alone, so the port is picked by its
    # USB identity and never by opening candidates to see what answers.
    try:
        out = subprocess.run(["ioreg", "-r", "-c", "IOUSBHostDevice", "-l", "-w", "0"],
                             capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return None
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
                    if "USB Vendor Name" in props:
                        if (props.get("idVendor") == str(USB_VENDOR_ID)
                                and props.get("idProduct") == str(USB_PRODUCT_ID)
                                and props.get("USB Vendor Name") == USB_VENDOR):
                            return value.strip().strip('"')
                        break
    return None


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

    def __init__(self, freqs, s11, s21, raw=False, outside_device_cal=False):
        self.freqs, self.s11, self.s21 = list(freqs), list(s11), list(s21)
        self.raw = raw  # True: no correction applied yet
        # The device answers exact zeros outside its own calibrated range.
        self.outside_device_cal = outside_device_cal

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
        lines = ["! VMAT VNA, NanoVNA-F V2" + (", raw (uncorrected)" if self.raw else "")]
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


def segments(start, stop, points):
    """Split a sweep into (start, stop, points) scans the device accepts, joining without overlap."""
    if not MIN_HZ <= start <= stop <= MAX_HZ:
        raise ValueError(f"frequencies must be {format_hz(MIN_HZ)} to {format_hz(MAX_HZ)}, start before stop")
    if points < MIN_POINTS:
        raise ValueError(f"at least {MIN_POINTS} points")
    freqs = [start + round(n * (stop - start) / (points - 1)) for n in range(points)]
    count = -(-points // SEGMENT_POINTS)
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
    """Direct serial connection."""

    def __init__(self, port=None, timeout=3.0):
        port = port or find_port()
        if not port:
            raise OSError("no NanoVNA-F V2 found; plug it in, or pass --port / set VNA_PORT")
        self.port = port
        self.timeout = timeout
        self.fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        try:
            # Exclusive access, so the app and this script can't both talk at once.
            fcntl.ioctl(self.fd, termios.TIOCEXCL)
            tty.setraw(self.fd)
            self._correction_off = False
            self._moved = False
            os.write(self.fd, b"\r")  # a fresh prompt, whatever was typed before
            self._read_reply(1.0, required=False)
            self.identity = self._identify()
            # The device's own sweep, put back on close: scans leave it changed.
            self.home = self.sweep_range()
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
        reply = self._read_reply(timeout or self.timeout)[:-len(PROMPT)]
        lines = reply.decode("ascii", "replace").replace("\r", "").split("\n")
        if lines and lines[0].strip() == cmd:
            lines = lines[1:]
        return [line.rstrip() for line in lines if line.strip()]

    def _identify(self):
        info = {}
        for line in self.command("info"):
            key, _, value = line.partition(":")
            info[key.strip().lower()] = value.strip()
        if info.get("model") != MODEL:
            raise OSError(f"{self.port} is not a NanoVNA-F V2 (it says {info.get('model') or 'nothing'})")
        return {
            "model": info["model"],
            "firmware": " ".join(self.command("version")),
            "build": info.get("build time", ""),
            "serial": " ".join(self.command("SN")),
        }

    # Device state

    def battery_volts(self):
        return float(self.command("vbat")[0].split()[0]) / 1000

    def sweep_range(self):
        """(start, stop, points) of the device's own sweep."""
        start, stop, points = self.command("sweep")[0].split()
        return int(start), int(stop), int(points)

    def device_calibration(self):
        """What the device has measured for its own calibration, e.g. ['load', 'open', 'short']."""
        words = " ".join(self.command("cal")).split()
        return [w for w in words if w in ("load", "open", "short", "thru", "isoln")]

    def restore(self):
        """Leave the device as it was found: its own sweep range, correction on."""
        if self._moved:
            self.command("sweep %d %d %d" % self.home)
            self._moved = False
        if self._correction_off:
            self.command("cal on")
            self._correction_off = False

    # Measuring

    def scan(self, start, stop, points):
        """One scan of 11 to 301 points: frequencies, S11 and S21 as the device gives them."""
        if not MIN_POINTS <= points <= MAX_POINTS:
            raise ValueError(f"a scan takes {MIN_POINTS} to {MAX_POINTS} points")
        self._moved = True
        lines = self.command(f"scan {start:d} {stop:d} {points:d} 7", timeout=self.timeout + points * 0.05)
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
        for a, b, n in segments(int(start), int(stop), int(points)):
            if raw:
                # A change of range switches the device's correction back on, so the
                # range goes first, then the correction is switched off, then the scan.
                self._moved = True
                self.command(f"sweep {a:d} {b:d} {n:d}")
                self.command("cal off")
                self._correction_off = True
            f, r, t = self.scan(a, b, n)
            freqs += f
            s11 += r
            s21 += t
        zeros = not raw and not any(s11) and not any(s21)
        return Sweep(freqs, s11, s21, raw=raw, outside_device_cal=zeros)

    def watch(self, freq, raw=False):
        """One averaged reading at a single frequency: (s11, s21)."""
        sweep = self.sweep(freq, freq, MIN_POINTS, raw=raw)
        return sum(sweep.s11) / len(sweep), sum(sweep.s21) / len(sweep)

    def capture(self):
        """A screenshot of the device as PNG bytes."""
        width, height = SCREEN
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
        for (v,) in struct.iter_unpack("<H", pixels):  # RGB565, little-endian
            rgb += bytes(((v >> 11) * 255 // 31, ((v >> 5) & 63) * 255 // 63, (v & 31) * 255 // 31))
        return png(width, height, bytes(rgb))


def open_vna(port=None):
    return NanoVNA(port)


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
    return Calibration(name, freqs, raw["open"].s11, raw["short"].s11, raw["load"].s11, kit=kit, **extra)


def corrected(sweep, cal):
    """A raw sweep with a calibration applied."""
    s11, s21 = cal.apply(sweep.freqs, sweep.s11, sweep.s21)
    return Sweep(sweep.freqs, s11, s21 if s21 is not None else [0j] * len(sweep))


# Command line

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


def main(argv=None):
    ap = argparse.ArgumentParser(description="NanoVNA-F V2 control")
    ap.add_argument("--port", help="serial device (env VNA_PORT)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("id", help="print the device's identity")
    sub.add_parser("status", help="identity, battery, sweep range and device calibration")

    p = sub.add_parser("sweep", help="run a sweep")
    p.add_argument("--start", type=parse_hz, required=True)
    p.add_argument("--stop", type=parse_hz, required=True)
    p.add_argument("--points", type=int, default=101)
    how = p.add_mutually_exclusive_group()
    how.add_argument("--raw", action="store_true", help="uncorrected readings")
    how.add_argument("--cal", metavar="NAME", help="correct with a calibration made by 'cal measure'")
    p.add_argument("--output", "-o", metavar="FILE", help="write .s1p, .s2p or .csv")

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
    m.add_argument("--stop", type=parse_hz, default=MAX_HZ)
    m.add_argument("--points", type=int, default=401)
    m.add_argument("--through", action="store_true", help="also calibrate S21")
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

        cal_set = load_calibration(args.cal) if getattr(args, "cal", None) else None
        with open_vna(args.port) as vna:
            if args.cmd == "id":
                ident = vna.identity
                print(f"{ident['model']} {ident['firmware']} {ident['serial']}")
            elif args.cmd == "status":
                print_status(vna)
            elif args.cmd == "sweep":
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
            elif args.cmd == "cal":
                c = measure_calibration(vna, args.name, args.start, args.stop, args.points, args.through)
                print(f"Saved {save_calibration(c)}")
    except (OSError, ValueError, TimeoutError) as e:
        sys.exit(f"vna: {e}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
