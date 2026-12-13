#!/usr/bin/env python3
"""Calibration maths for a one-path vector network analyser (S11 and S21 only).

Standard library only. No device access: everything here works on lists of
complex numbers, so it can be tested without hardware.

    from vnacal import Calibration, IDEAL_KIT

    cal = Calibration("bench", freqs, open=raw_open, short=raw_short, load=raw_load)
    s11, s21 = cal.apply(freqs, raw_s11)

One-port correction uses the three-term error model: directivity (e00), source
match (e11) and reflection tracking (e10e01). With a through measurement, S21
gets an enhanced-response correction: transmission tracking, optional
isolation, and the source-match term. The analyser has no reverse sweep, so the
match of port 2 is not corrected.
"""

import bisect
import cmath
import json
import math
import time

Z0 = 50.0

# Coefficient units follow the usual calibration-kit tables:
#   open   C(f) = c[0]*1e-15 + c[1]*1e-27*f + c[2]*1e-36*f^2 + c[3]*1e-45*f^3   farad
#   short  L(f) = l[0]*1e-12 + l[1]*1e-24*f + l[2]*1e-33*f^2 + l[3]*1e-42*f^3   henry
# delay_ps is the one-way offset delay of the standard.
IDEAL_KIT = {
    "name": "Ideal",
    "open": {"delay_ps": 0.0, "c": [0.0, 0.0, 0.0, 0.0]},
    "short": {"delay_ps": 0.0, "l": [0.0, 0.0, 0.0, 0.0]},
    "load": {"ohms": 50.0},
    "through": {"delay_ps": 0.0},
}

C_SCALE = (1e-15, 1e-27, 1e-36, 1e-45)
L_SCALE = (1e-12, 1e-24, 1e-33, 1e-42)


def _poly(coefficients, scale, f):
    return sum(c * s * f ** n for n, (c, s) in enumerate(zip(coefficients, scale)))


def _offset(delay_ps, f, trips):
    """Phase factor of an offset line travelled `trips` times."""
    return cmath.exp(-2j * math.pi * f * delay_ps * 1e-12 * trips)


def standard_reflection(kind, f, kit=IDEAL_KIT):
    """What an open, short or load of this kit really reflects at f (Hz)."""
    if kind == "open":
        d = kit["open"]
        y = 2j * math.pi * f * _poly(d.get("c", ()), C_SCALE, f) * Z0  # normalised admittance
        return (1 - y) / (1 + y) * _offset(d.get("delay_ps", 0.0), f, 2)
    if kind == "short":
        d = kit["short"]
        z = 2j * math.pi * f * _poly(d.get("l", ()), L_SCALE, f) / Z0  # normalised impedance
        return (z - 1) / (z + 1) * _offset(d.get("delay_ps", 0.0), f, 2)
    if kind == "load":
        r = kit["load"].get("ohms", Z0)
        return complex((r - Z0) / (r + Z0))
    raise ValueError(f"unknown standard {kind!r}")


def through_transmission(f, kit=IDEAL_KIT):
    return _offset(kit.get("through", {}).get("delay_ps", 0.0), f, 1)


def one_port_terms(m_open, m_short, m_load, g_open=1 + 0j, g_short=-1 + 0j, g_load=0j):
    """Error terms (e00, e11, delta) from three measured standards.

    m_* are the raw readings, g_* what the standards really reflect.
    delta = e00*e11 - e10e01. Each standard gives one linear equation
        e00 + g*m*e11 - g*delta = m
    """
    rows = [(1, g * m, -g, m) for g, m in ((g_open, m_open), (g_short, m_short), (g_load, m_load))]

    def det(a, b, c):
        return (a[0] * (b[1] * c[2] - b[2] * c[1])
                - a[1] * (b[0] * c[2] - b[2] * c[0])
                + a[2] * (b[0] * c[1] - b[1] * c[0]))

    cols = list(zip(*rows))  # three coefficient columns and the right-hand side
    d = det(*zip(*cols[:3]))
    if abs(d) < 1e-18:
        raise ValueError("calibration standards are not distinct enough to solve")
    solved = []
    for n in range(3):
        swapped = cols[:3]
        swapped[n] = cols[3]
        solved.append(det(*zip(*swapped)) / d)
    return tuple(solved)


def correct_reflection(m, e00, e11, delta):
    """The reflection behind a raw reading m."""
    return (m - e00) / (m * e11 - delta)


def correct_transmission(m, s11, e11, et, ex=0j):
    """The transmission behind a raw reading m; s11 is the corrected reflection of the same point."""
    return (m - ex) * (1 - e11 * s11) / et


def _interpolate(xs, ys, x):
    """Linear interpolation of complex ys over increasing xs; x must lie inside."""
    i = bisect.bisect_left(xs, x)
    if i < len(xs) and xs[i] == x:
        return ys[i]
    x0, x1 = xs[i - 1], xs[i]
    t = (x - x0) / (x1 - x0)
    return ys[i - 1] + (ys[i] - ys[i - 1]) * t


def _pack(values):
    return None if values is None else [[v.real, v.imag] for v in values]


def _unpack(pairs):
    return None if pairs is None else [complex(re, im) for re, im in pairs]


class Calibration:
    """Raw readings of the standards over a frequency range, and the correction they give."""

    def __init__(self, name, freqs, open, short, load, through=None, isolation=None,
                 kit=IDEAL_KIT, created=None, analyser="NanoVNA-F_V2", firmware=None):
        freqs = list(freqs)
        if len(freqs) < 2 or any(b <= a for a, b in zip(freqs, freqs[1:])):
            raise ValueError("calibration frequencies must be increasing")
        for label, values in (("open", open), ("short", short), ("load", load),
                              ("through", through), ("isolation", isolation)):
            if values is not None and len(values) != len(freqs):
                raise ValueError(f"{label}: {len(values)} readings for {len(freqs)} frequencies")
        self.name = name
        self.freqs = freqs
        self.open, self.short, self.load = list(open), list(short), list(load)
        self.through = None if through is None else list(through)
        self.isolation = None if isolation is None else list(isolation)
        self.kit = kit
        self.created = created or time.strftime("%Y-%m-%dT%H:%M:%S")
        # The analyser it was measured on ("NanoVNA-F_V2" or "NanoVNA-H"): its raw readings are that
        # analyser's alone. Sets from before the NanoVNA-H name none and were made on an F V2.
        self.analyser = analyser
        # On the NanoVNA-H, whose firmware measured it ("hugen79" or "DiSlord"): their raw readings
        # differ. An H set from before this was kept names none, and was hugen79's.
        self.firmware = firmware
        self._terms = None

    @property
    def start(self):
        return self.freqs[0]

    @property
    def stop(self):
        return self.freqs[-1]

    @property
    def has_through(self):
        return self.through is not None

    def covers(self, start, stop):
        return self.start <= start and stop <= self.stop

    def terms(self):
        """Per calibration point: e00, e11, delta, and et, ex (None without a through)."""
        if self._terms is None:
            e00, e11, delta = [], [], []
            for f, mo, ms, ml in zip(self.freqs, self.open, self.short, self.load):
                a, b, c = one_port_terms(mo, ms, ml,
                                         standard_reflection("open", f, self.kit),
                                         standard_reflection("short", f, self.kit),
                                         standard_reflection("load", f, self.kit))
                e00.append(a)
                e11.append(b)
                delta.append(c)
            et = ex = None
            if self.through is not None:
                ex = self.isolation or [0j] * len(self.freqs)
                # The through is assumed matched, so its own reflection term drops out.
                et = [(m - x) / through_transmission(f, self.kit)
                      for f, m, x in zip(self.freqs, self.through, ex)]
            self._terms = {"e00": e00, "e11": e11, "delta": delta, "et": et, "ex": ex}
        return self._terms

    def apply(self, freqs, s11, s21=None):
        """Corrected (s11, s21) for raw readings at freqs. s21 is None without a through.

        Between calibration points the error terms are interpolated. Outside the
        calibrated range there is nothing to interpolate, so that is an error.
        """
        if not freqs:
            return [], ([] if s21 is not None and self.has_through else None)
        if min(freqs) < self.start or max(freqs) > self.stop:
            raise ValueError(f"calibration {self.name!r} covers {self.start:.0f} to {self.stop:.0f} Hz, "
                             f"not {min(freqs):.0f} to {max(freqs):.0f} Hz")
        t = self.terms()
        out11, out21 = [], []
        for n, f in enumerate(freqs):
            e11 = _interpolate(self.freqs, t["e11"], f)
            g = correct_reflection(s11[n], _interpolate(self.freqs, t["e00"], f), e11,
                                   _interpolate(self.freqs, t["delta"], f))
            out11.append(g)
            if s21 is not None and t["et"] is not None:
                out21.append(correct_transmission(s21[n], g, e11,
                                                  _interpolate(self.freqs, t["et"], f),
                                                  _interpolate(self.freqs, t["ex"], f)))
        return out11, (out21 if s21 is not None and t["et"] is not None else None)

    def interpolates(self, freqs):
        """True when any of freqs falls between calibration points."""
        known = set(self.freqs)
        return any(f not in known for f in freqs)

    def to_json(self):
        return json.dumps({
            "format": "vmat-vna-calibration", "version": 1,
            "name": self.name, "created": self.created, "kit": self.kit,
            "freqs": self.freqs,
            "open": _pack(self.open), "short": _pack(self.short), "load": _pack(self.load),
            "through": _pack(self.through), "isolation": _pack(self.isolation),
            # An F V2's set is written as before, so older versions still read it.
            **({} if self.analyser == "NanoVNA-F_V2" else {"analyser": self.analyser}),
            **({} if self.firmware is None else {"firmware": self.firmware}),
        })

    @classmethod
    def from_json(cls, text):
        d = json.loads(text)
        if d.get("format") != "vmat-vna-calibration":
            raise ValueError("not a VMAT VNA calibration file")
        return cls(d["name"], d["freqs"], _unpack(d["open"]), _unpack(d["short"]), _unpack(d["load"]),
                   _unpack(d.get("through")), _unpack(d.get("isolation")),
                   d.get("kit", IDEAL_KIT), d.get("created"), d.get("analyser", "NanoVNA-F_V2"), d.get("firmware"))
