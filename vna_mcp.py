#!/usr/bin/env python3
"""MCP server (stdio) for the SYSJOINT NanoVNA-F V2 and the NanoVNA-H. Standard library only.

Register with Claude Code:

    claude mcp add vmat-vna -- python3 /path/to/vna_mcp.py

Goes through VMAT VNA.app when it's running (the app holds the analyser's serial
port, and shows what is done), otherwise opens the serial port itself for each
call. Logs go to stderr; stdout carries only the JSON-RPC stream.
"""

import base64
import json
import math
import os
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import vna as V  # noqa: E402
from vnacal import Calibration  # noqa: E402

SERVER_INFO = {"name": "vmat-vna", "version": "0.4.0"}
INSTRUCTIONS = (
    "Runs a vector network analyser: a SYSJOINT NanoVNA-F V2 (50 kHz to 3 GHz) or a NanoVNA-H (50 kHz to 1.5 GHz); "
    "S11 on port 1, S21 into port 2. "
    "Call get_status first: it says whether VMAT VNA.app is running, which calibration is in use and over what "
    "range it holds. A reading is only as good as the calibration: a sweep outside the calibration's range is "
    "refused or comes back as zeros. You cannot see the bench, so ask the person what is connected to the ports "
    "before drawing conclusions, and never mark a calibration standard as connected until they have said it is."
)
APP_NOTE = " Needs VMAT VNA.app running."
HZ = {"type": "number", "minimum": V.MIN_HZ, "maximum": V.MAX_HZ, "description": "hertz"}
ROWS = {"type": "integer", "minimum": 0, "maximum": 401, "description": "How many points to return, evenly spread "
        "over the sweep (the lowest SWR is always among them). 0 for the summary alone."}
STANDARDS = ["open", "short", "load", "isolation", "through"]
ASK = {
    "open": "Ask the person to screw the OPEN standard onto port 1",
    "short": "Ask the person to put the SHORT standard on port 1",
    "load": "Ask the person to put the 50 ohm LOAD on port 1",
    "isolation": "Ask the person to leave the LOAD on port 1 and port 2 empty",
    "through": "Ask the person to connect port 1 to port 2 with the through cable",
}

TOOLS = [
    {
        "name": "get_status",
        "description": "The analyser and how it is set: model, firmware, battery, the sweep range and points, the "
                       "calibration in use and the sets that exist, markers and limits. Says whether it speaks through "
                       "VMAT VNA.app or directly, and whether the app is in demo mode (a simulated analyser).",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "sweep",
        "description": "Run one sweep and wait for it. Returns what it says as a whole (lowest SWR and where, the "
                       "band below SWR 2, the S21 peak and its 3 dB width, limits passed or failed) and some of its "
                       "points. Give start_hz and stop_hz to change the range; without them the range stays. Through "
                       "the app the sweep also shows on its charts. calibration: a set's name, or 'device' for the "
                       "analyser's own; without it, whatever is in use. About 20 ms a point.",
        "inputSchema": {"type": "object", "properties": {
            "start_hz": HZ, "stop_hz": HZ,
            "points": {"type": "integer", "minimum": 11, "maximum": 1601},
            "calibration": {"type": "string"},
            "rows": {**ROWS, "default": 21}}},
    },
    {
        "name": "get_sweep",
        "description": "Read the last sweep again without running one: its summary, and points from it. start_hz and "
                       "stop_hz narrow the points to a window; at_hz reads the points nearest given frequencies.",
        "inputSchema": {"type": "object", "properties": {
            "rows": {**ROWS, "default": 51}, "start_hz": HZ, "stop_hz": HZ,
            "at_hz": {"type": "array", "items": HZ, "maxItems": 50}}},
    },
    {
        "name": "analyze",
        "description": "Find the resonance and the bandwidths in the last sweep with your own thresholds: the lowest "
                       "SWR and its frequency, the stretch around it below swr_limit, and for a transmission the S21 "
                       "peak and the stretch within drop_db of it. An edge that is null lies outside the sweep.",
        "inputSchema": {"type": "object", "properties": {
            "swr_limit": {"type": "number", "exclusiveMinimum": 1, "maximum": 50, "default": 2},
            "drop_db": {"type": "number", "exclusiveMinimum": 0, "maximum": 60, "default": 3}}},
    },
    {
        "name": "analyze_filter",
        "description": "Read the last sweep as a filter, from S21 (port 1 to port 2): its kind (band-pass, low-pass, "
                       "high-pass, band-stop, flat), insertion loss, centre, the bands within 3, 6, 20, 40 and 60 dB of the "
                       "peak, Q, shape factor, ripple, passband return loss and group delay; rejection_at_hz gives how far "
                       "below the peak S21 is at those frequencies. Needs a sweep with S21 (a calibration with a through, "
                       "or the analyser's own)." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"rejection_at_hz": {"type": "array", "items": HZ, "maxItems": 20}}},
    },
    {
        "name": "analyze_cable",
        "description": "Read the last sweep as a cable on port 1, open or shorted at its far end: its length from the "
                       "phase for a velocity factor (0.66 solid PE, 0.695 PTFE, 0.85 foam, 1 air), its one-way loss, and "
                       "the reflections along it in the time domain (distance and level; how far the sweep can see), and, "
                       "for a sweep that starts at 50 kHz, the impedance along it in ohms (a step is a piece of another "
                       "impedance, a bump up an inductive spot, a dip a capacitive one). "
                       "known_length_m gives the velocity factor instead. Wide sweeps resolve finely; more points see "
                       "further." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "velocity_factor": {"type": "number", "exclusiveMinimum": 0, "maximum": 1},
            "known_length_m": {"type": "number", "exclusiveMinimum": 0}}},
    },
    {
        "name": "analyze_component",
        "description": "Read a component on port 1 at a frequency of the last sweep (default: the active marker, or the "
                       "lowest SWR): what it looks like, its impedance, series and parallel equivalents (R with L or C), "
                       "Q, and the resonances in the sweep." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"at_hz": HZ}},
    },
    {
        "name": "export_touchstone",
        "description": "Write the last sweep to a file: .s1p (S11), .s2p (S11 and S21; S12 and S22 as zeros) or .csv. "
                       "Refuses to replace a file unless overwrite is true.",
        "inputSchema": {"type": "object", "properties": {
            "path": {"type": "string"}, "overwrite": {"type": "boolean", "default": False}}, "required": ["path"]},
    },
    {
        "name": "screenshot",
        "description": "A picture of the analyser's own screen (800 x 480). Takes about 4 seconds.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "list_calibrations",
        "description": "The calibration sets kept on this computer (name, range, points, with or without a through), "
                       "which one is in use, and a calibration being made, if one is.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "use_calibration",
        "description": "Choose the calibration for the sweeps that follow: a set's name, or 'device' for the "
                       "analyser's own. The analyser's own only holds for the range it was made for on the device.",
        "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]},
    },
    {
        "name": "start_calibration",
        "description": "Start making a calibration set: open, short and load on port 1, and with through=true an "
                       "isolation and a through measurement for S21. Nothing is measured yet: this returns the first "
                       "standard to ask the person for. Then call measure_standard once per standard, and "
                       "save_calibration at the end. A set over the whole band (the default) serves any narrower sweep. "
                       "on_device=true makes the analyser's own calibration instead (no name; at most 301 points, exactly 101 "
                       "on a NanoVNA-H, which also needs a save_slot; "
                       "an isolation step too, except on the F V2's stock firmware): it corrects inside the analyser, on its own screen too, but only over that "
                       "range, and it replaces the analyser's calibration as soon as the first standard is measured. "
                       "save_slot keeps it in one of the analyser's slots 0-6 (0-4 on a NanoVNA-H), overwriting what the slot held: only on "
                       "the person's say-so.",
        "inputSchema": {"type": "object", "properties": {
            "name": {"type": "string"}, "start_hz": HZ, "stop_hz": HZ,
            "points": {"type": "integer", "minimum": 11, "maximum": 4001, "default": 1001},
            "through": {"type": "boolean", "default": False},
            "replace": {"type": "boolean", "default": False, "description": "Replace a set of the same name"},
            "on_device": {"type": "boolean", "default": False},
            "save_slot": {"type": "integer", "minimum": 0, "maximum": 6}}},
    },
    {
        "name": "measure_standard",
        "description": "Measure one calibration standard. You cannot see the bench: first ask the person to connect "
                       "the standard, wait for them to say it is on, and only then call this with connected=true. "
                       "Returns how well the sweeps agreed, a doubt if the reading doesn't look like that standard "
                       "(pass it on to the person), and the next standard. Measuring one again also discards the "
                       "ones after it. 1001 points take about 40 seconds.",
        "inputSchema": {"type": "object", "properties": {
            "standard": {"type": "string", "enum": STANDARDS},
            "connected": {"type": "boolean", "description": "True only after the person confirmed it is connected"}},
            "required": ["standard", "connected"]},
    },
    {
        "name": "save_calibration",
        "description": "Keep the calibration once every standard is measured. It becomes the one in use.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "cancel_calibration",
        "description": "Abandon the calibration being made. Nothing is kept.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "recall_device_slot",
        "description": "Load one of the analyser's save slots 0-6 (0-4 on a NanoVNA-H): its own calibration and the range it holds for, "
                       "which then becomes the sweep and the calibration in use. An empty slot changes nothing; the "
                       "reply says whether anything changed. Slot 0 is the one the analyser starts with.",
        "inputSchema": {"type": "object", "properties": {"slot": {"type": "integer", "minimum": 0, "maximum": 6}},
                        "required": ["slot"]},
    },
    {
        "name": "save_device_slot",
        "description": "Keep the analyser's own calibration in save slot 0-6 (0-4 on a NanoVNA-H), replacing what it held. The analyser "
                       "can't show what a slot holds without loading it, so this can overwrite something the person "
                       "wanted: only on their say-so.",
        "inputSchema": {"type": "object", "properties": {"slot": {"type": "integer", "minimum": 0, "maximum": 6}},
                        "required": ["slot"]},
    },
    {
        "name": "delete_calibration",
        "description": "Delete a calibration set from this computer. It can't be undone: only on the person's say-so.",
        "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]},
    },
    {
        "name": "list_kept_sweeps",
        "description": "The sweeps kept to compare against (Touchstone files in the app's folder).",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "keep_sweep",
        "description": "Keep the last sweep under a name, to compare later sweeps against it. Through the app it is "
                       "then drawn behind the live sweep.",
        "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]},
    },
    {
        "name": "get_kept_sweep",
        "description": "Read a kept sweep: its summary and points from it, as get_sweep gives the last sweep.",
        "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}, "rows": {**ROWS, "default": 51}},
                        "required": ["name"]},
    },
    {
        "name": "delete_kept_sweep",
        "description": "Delete a kept sweep. It can't be undone: only on the person's say-so.",
        "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]},
    },
    {
        "name": "list_analyser_files",
        "description": "The files on the analyser's own drive: the sweeps it saved itself (on the analyser: Menu, More, "
                       "Save sweep; Touchstone files named SWEEP001.S1P, or .S2P with S21), each with its size, and the "
                       "room left for more. Needs the open firmware from 0.5.3; others are refused. Through the app, "
                       "continuous sweeping stops.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "get_analyser_file",
        "description": "Fetch a file from the analyser's drive (list_analyser_files names them): for a saved sweep, "
                       "its summary (lowest SWR, bandwidths, S21 peak) and its Touchstone text. With path the file is "
                       "written there on this computer instead of its text being returned; an existing file is "
                       "replaced only when overwrite is true. About 20 KB a second.",
        "inputSchema": {"type": "object", "properties": {
            "name": {"type": "string"}, "path": {"type": "string"}, "overwrite": {"type": "boolean", "default": False}},
            "required": ["name"]},
    },
    {
        "name": "delete_analyser_file",
        "description": "Delete a file from the analyser's drive. It can't be undone: only on the person's say-so. The "
                       "analyser deletes only files it wrote itself.",
        "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]},
    },
]
ANALYSER_FILE_TOOLS = {"list_analyser_files", "get_analyser_file", "delete_analyser_file"}

APP_TOOLS = [
    {
        "name": "set_sweep",
        "description": "Set the app's sweep without waiting for a result: range, points, continuous sweeping on "
                       "or off, averaging over 1 (off), 2, 4, 8 or 16 sweeps, and the port extension: the one-way delay "
                       "in seconds (and loss in dB at 1 GHz) of a cable after the calibration plane, taken out so the "
                       "readings are of what is at its end (0 switches it off). point_averaging: on the open firmware "
                       "(from image 3), each point measured 1, 2, 4, 8 or 16 times and averaged on the analyser itself; "
                       "less noise per sweep, slower sweeps." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "start_hz": HZ, "stop_hz": HZ, "points": {"type": "integer", "minimum": 11, "maximum": 1601},
            "continuous": {"type": "boolean"}, "averaging": {"type": "integer", "enum": [1, 2, 4, 8, 16]},
            "point_averaging": {"type": "integer", "enum": [1, 2, 4, 8, 16]},
            "port_extension_s": {"type": "number", "minimum": -1e-7, "maximum": 1e-6},
            "port_extension_loss_db": {"type": "number", "minimum": 0, "maximum": 30}}},
    },
    {
        "name": "measure_port_extension",
        "description": "Set the port extension from the last sweep, which must have been taken with an open or a short "
                       "at the end of the cable to be taken out (ask the person to fit one and sweep first). Later "
                       "readings are then of what is at the cable's end." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "set_markers",
        "description": "Replace the markers on the app's charts and read them: up to eight frequencies, or "
                       "lowest_swr=true for one on the best match, or swr_edges=2 for the two edges of the band "
                       "below that SWR. Without arguments, reads the markers there are." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "freqs_hz": {"type": "array", "items": HZ, "maxItems": 8},
            "lowest_swr": {"type": "boolean"},
            "swr_edges": {"type": "number", "exclusiveMinimum": 1}}},
    },
    {
        "name": "show_kept_sweep",
        "description": "Draw a kept sweep behind the live one on the app's charts, or take it off. Four can be "
                       "shown at once." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"name": {"type": "string"}, "show": {"type": "boolean", "default": True}},
                        "required": ["name"]},
    },
    {
        "name": "get_limits",
        "description": "The limits and what the last sweep says about each: pass, fail or not judged, the worst "
                       "reading and its margin." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "set_limits",
        "description": "Replace the limits every sweep is judged on, e.g. SWR below 2 from 863 to 870 MHz: "
                       "{quantity: 'swr', side: 'below', value: 2, start_hz: 863e6, stop_hz: 870e6}. s11_db and "
                       "s21_db are in dB (S11 below -10 means a return loss better than 10 dB). An empty list removes "
                       "them all. A limit passes only when the sweep covers its whole band." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"limits": {"type": "array", "maxItems": 12, "items": {
            "type": "object", "properties": {
                "quantity": {"type": "string", "enum": ["swr", "s11_db", "s21_db"]},
                "side": {"type": "string", "enum": ["below", "above"]},
                "value": {"type": "number"}, "start_hz": HZ, "stop_hz": HZ,
                "enabled": {"type": "boolean", "default": True}},
            "required": ["quantity", "side", "value", "start_hz", "stop_hz"]}}}, "required": ["limits"]},
    },
    {
        "name": "tune",
        "description": "For trimming an antenna to a band. on=true starts a quick, narrow sweep around the band, again "
                       "and again, until on=false (which brings back the sweep there was). start_hz and stop_hz set "
                       "the band. Returns the highest SWR in the band, where the dip is, its offset from the band's "
                       "centre, and how far it has moved since tuning started. Without arguments it just reads. Call "
                       "it again after the person changes the antenna." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"on": {"type": "boolean"}, "start_hz": HZ, "stop_hz": HZ}},
    },
]
APP_TOOLS += [
    {
        "name": "start_logging",
        "description": "Record a reading over time: at freq_hz, or without it at the dip (wherever the lowest SWR is). "
                       "interval_s 0 takes one from every sweep (the app then sweeps continuously); more takes one "
                       "every so often. narrow=true (with freq_hz) narrows the sweep to that frequency for several "
                       "readings a second; the sweep there was comes back when the log stops. Readings go to a CSV "
                       "file as they come. For watching drift, a temperature change, or someone trimming an antenna." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {
            "freq_hz": HZ, "interval_s": {"type": "number", "minimum": 0, "maximum": 86400, "default": 0},
            "narrow": {"type": "boolean", "default": False}}},
    },
    {
        "name": "stop_logging",
        "description": "Stop the log. Its file stays; the reply says where." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "get_log",
        "description": "The log so far: what it follows, how many readings over how long, the lowest, highest, mean, "
                       "first and last of each quantity, and with rows > 0 some of the readings themselves (thinned "
                       "evenly, keeping each stretch's highest and lowest SWR)." + APP_NOTE,
        "inputSchema": {"type": "object", "properties": {"rows": {"type": "integer", "minimum": 0, "maximum": 2000, "default": 0}}},
    },
]
APP_ONLY = {t["name"] for t in APP_TOOLS} | {"analyze_filter", "analyze_cable", "analyze_component"}
TOOLS += APP_TOOLS

# What a server that talks to the analyser itself remembers between calls.
STATE = {"last": None, "calibration": None, "making": None}


def log(*args):
    print(*args, file=sys.stderr, flush=True)


def app():
    """The running app's client, or None when it isn't running."""
    s = V.app_status()
    return (V.AppClient(), s) if s is not None else (None, None)


def direct_limits():
    """The limits of the analyser on the serial port (vna.MODELS): the F V2's or the H's, and
    whether its own calibration has an isolation step."""
    with V.NanoVNA() as vna:
        return dict(vna.limits, device_isolation=vna.has_device_isolation)


def need_connected(status):
    if not status["connected"]:
        raise RuntimeError("VMAT VNA.app is running but not connected to the analyser. Ask the person to plug it in "
                           "and switch it on, or to choose Demo Mode in the app.")


def via(status):
    if status is None:
        return "direct serial (VMAT VNA.app isn't running)"
    return "VMAT VNA.app" + (" in DEMO MODE: a simulated analyser, nothing real is measured" if status.get("demo") else "")


# Sweeps as rows

COLUMNS = ["freq_hz", "swr", "return_loss_db", "r_ohm", "x_ohm"]


def row(sweep, i):
    z = V.impedance(sweep.s11[i])
    out = [sweep.freqs[i], V._round(V.swr(sweep.s11[i]), 3), V._round(V.return_loss_db(sweep.s11[i]), 2),
           V._round(z.real, 2), V._round(z.imag, 2)]
    if sweep.has_s21:
        t = abs(sweep.s21[i])
        out.append(round(20 * math.log10(t), 2) if t > 0 else None)
    return out


def table(sweep, rows, start=None, stop=None, at=None):
    """Some of a sweep's points: evenly spread over a window, with the best match among them."""
    columns = COLUMNS + (["s21_db"] if sweep.has_s21 else [])
    n = len(sweep)
    if at:
        picked = sorted({min(range(n), key=lambda i: abs(sweep.freqs[i] - f)) for f in at})
        return {"columns": columns, "rows": [row(sweep, i) for i in picked]}
    window = [i for i in range(n) if (start is None or sweep.freqs[i] >= start) and (stop is None or sweep.freqs[i] <= stop)]
    if rows <= 0 or not window or sweep.raw or sweep.outside_device_cal:
        return None
    if len(window) > rows:
        step = (len(window) - 1) / max(rows - 1, 1)
        picked = {window[round(k * step)] for k in range(rows)}
        picked.add(min(window, key=lambda i: abs(sweep.s11[i])))
        window = sorted(picked)
    return {"columns": columns, "rows": [row(sweep, i) for i in window],
            "of_points": n, "note": None if len(window) == n else "a selection; ask for more rows or a narrower window"}


def with_points(summary, sweep, rows, **window):
    t = table(sweep, rows, **window)
    if t:
        t = {k: v for k, v in t.items() if v is not None}
        summary["points_shown"] = t
    return summary


# Direct: the analyser's serial port, opened for one call

def direct_sweep(args):
    name = args.get("calibration", STATE["calibration"])
    cal = V.load_calibration(name) if name and name != "device" else None
    with V.NanoVNA() as vna:
        home = vna.sweep_range()
        start = int(args.get("start_hz", home[0]))
        stop = int(args.get("stop_hz", home[1]))
        points = int(args.get("points", home[2] if "start_hz" not in args else 201))
        if cal and not (cal.start <= start and stop <= cal.stop):
            raise ValueError(f"calibration {name!r} covers {V.format_hz(cal.start)} to {V.format_hz(cal.stop)}")
        sweep = vna.sweep(start, stop, points, raw=cal is not None)
    if cal:
        sweep = V.corrected(sweep, cal)
    STATE["last"] = sweep
    STATE["last_calibration"] = name or "device"
    out = V.summary(sweep)
    out["calibration"] = name or "device"
    if sweep.outside_device_cal:
        out["warning"] = ("Every reading is zero: this range is outside the analyser's own calibration. "
                          "Use a calibration set kept on this computer (list_calibrations).")
    return out, sweep


def direct_status():
    with V.NanoVNA() as vna:
        start, stop, points = vna.sweep_range()
        ident = vna.identity
        out = {"connected": True,
               "device": {"model": ident["model"], "firmware": ident["firmware"], "serial": ident["serial"],
                          "battery_volts": round(vna.battery_volts(), 2)},
               "sweep": {"start_hz": start, "stop_hz": stop, "points": points},
               "calibration": {"in_use": "set" if STATE["calibration"] else "device", "device_has": vna.device_calibration()}}
    if STATE["calibration"]:
        out["calibration"]["set"] = STATE["calibration"]
    out["calibration"]["sets"] = calibration_sets()
    return out


def calibration_sets():
    sets = []
    for name in V.list_calibrations():
        try:
            c = V.load_calibration(name)
        except (OSError, ValueError):
            continue
        sets.append({"name": name, "start_hz": c.start, "stop_hz": c.stop, "points": len(c.freqs),
                     "through": c.has_through, "created": c.created})
    return sets


def last_sweep(client):
    """(summary, Sweep) of the last sweep, from the app or from this server's own memory."""
    if client:
        reply = client.call("GET", "/sweep")
        sweep = V.AppClient.to_sweep(reply)
        reply.pop("data", None)
        return reply, sweep
    if STATE["last"] is None:
        raise RuntimeError("no sweep yet: run one with sweep")
    out = V.summary(STATE["last"])
    out["calibration"] = STATE.get("last_calibration", "device")
    return out, STATE["last"]


# Making a calibration without the app: one raw sweep for each standard

def run_steps(run):
    """The standards of a calibration being made: the analyser's own has an isolation step only
    where its firmware has one (not SYSJOINT's stock firmware)."""
    if not run["through"]:
        return STANDARDS[:3]
    return ["open", "short", "load", "through"] if run.get("on_device") and not run.get("device_isolation") else STANDARDS


def making_state(run):
    steps = run_steps(run)
    nxt = next((s for s in steps if s not in run["raw"]), None)
    return {"active": True, "name": run["name"], "start_hz": run["start"], "stop_hz": run["stop"], "points": run["points"],
            "through": run["through"], "next": nxt, "complete": nxt is None, "on_device": bool(run.get("on_device")),
            "standards": [{"standard": s, "measured": s in run["raw"]} for s in steps]}


def next_step(state):
    """What to do now, in words, for a calibration in the state the app or this server reports."""
    if not state.get("active"):
        return "No calibration is being made."
    if state.get("complete"):
        return "Every standard is measured. Call save_calibration to keep it, or measure_standard to redo one."
    nxt = state["next"]
    return f"{ASK[nxt]}, wait until they confirm, then call measure_standard with standard='{nxt}' and connected=true."


def call_tool(name, a):
    client, status = app()

    if name in APP_ONLY:
        if client is None:
            raise RuntimeError(f"{name} needs VMAT VNA.app running. Ask the person to open it.")
        return call_app_tool(client, status, name, a)

    if name == "get_status":
        out = status if client else direct_status()
        out["via"] = via(status)
        return out

    if name == "sweep":
        rows = int(a.get("rows", 21))
        if client:
            need_connected(status)
            if "calibration" in a:
                client.call("POST", "/settings", {"calibration": a["calibration"]})
            body = {k: a[k] for k in ("start_hz", "stop_hz", "points") if k in a}
            body["data"] = True
            reply = client.call("POST", "/sweep", body, timeout=60 + int(a.get("points", 1601)) * 0.08)
            sweep = V.AppClient.to_sweep(reply)
            reply.pop("data", None)
            reply["via"] = via(status)
            return with_points(reply, sweep, rows)
        out, sweep = direct_sweep(a)
        out["via"] = via(None)
        return with_points(out, sweep, rows)

    if name == "get_sweep":
        out, sweep = last_sweep(client)
        return with_points(out, sweep, int(a.get("rows", 51)), start=a.get("start_hz"), stop=a.get("stop_hz"), at=a.get("at_hz"))

    if name == "analyze":
        limit, drop = float(a.get("swr_limit", 2)), float(a.get("drop_db", 3))
        if client:
            return client.call("GET", f"/analysis?swr={limit}&drop_db={drop}")
        _, sweep = last_sweep(None)
        return V.summary(sweep, limit, drop)

    if name == "export_touchstone":
        _, sweep = last_sweep(client)
        path = os.path.abspath(os.path.expanduser(a["path"]))
        if os.path.exists(path) and not a.get("overwrite"):
            raise RuntimeError(f"{path} exists; pass overwrite=true to replace it")
        if path.lower().endswith(".s2p") and not sweep.has_s21:
            raise RuntimeError("this sweep has no S21 (its calibration has no through): write .s1p")
        V.write_sweep(sweep, path)
        return {"wrote": path, "points": len(sweep)}

    if name == "screenshot":
        if client:
            need_connected(status)
            return {"image_png": client.capture()}
        with V.NanoVNA() as vna:
            return {"image_png": vna.capture()}

    if name == "list_calibrations":
        if client:
            return client.call("GET", "/calibration")
        return {"in_use": "set" if STATE["calibration"] else "device", "set": STATE["calibration"], "sets": calibration_sets(),
                "making": making_state(STATE["making"]) if STATE["making"] else {"active": False}}

    if name == "use_calibration":
        if client:
            return client.call("POST", "/settings", {"calibration": a["name"]})["calibration"]
        if a["name"] != "device":
            V.load_calibration(a["name"])  # a clear message when there is none of that name
        STATE["calibration"] = None if a["name"] == "device" else a["name"]
        return {"in_use": "set" if STATE["calibration"] else "device", "set": STATE["calibration"]}

    if name == "start_calibration":
        on_device = bool(a.get("on_device", False))
        if not on_device and not a.get("name"):
            raise ValueError("give the calibration a name (or on_device=true for the analyser's own)")
        if on_device and int(a.get("points", 101)) > V.MAX_POINTS:
            raise ValueError(f"the analyser's own calibration has at most {V.MAX_POINTS} points")
        if client:
            need_connected(status)
            body = {"name": a.get("name", ""), "points": int(a.get("points", 101 if on_device else 1001)),
                    "through": bool(a.get("through", False)), "replace": bool(a.get("replace", False)), "on_device": on_device}
            body.update({k: a[k] for k in ("start_hz", "stop_hz", "save_slot") if k in a})
            state = client.call("POST", "/calibration/start", body)
        elif on_device:
            slot = a.get("save_slot")
            limits = direct_limits()
            if slot is not None and slot not in limits["slots"]:
                raise ValueError(f"the analyser has slots {limits['slots'][0]} to {limits['slots'][-1]}")
            if int(a.get("points", 101)) > limits["max_points"]:
                raise ValueError(f"the analyser's own calibration has at most {limits['max_points']} points")
            if limits["title"] == "NanoVNA-H" and slot is None:
                raise ValueError("the NanoVNA-H's own calibration goes in a save_slot (0 to 4)")
            STATE["making"] = {"name": "the analyser's own", "start": int(a.get("start_hz", V.MIN_HZ)),
                               "stop": int(a.get("stop_hz", limits["max_hz"])), "points": int(a.get("points", 101)),
                               "through": bool(a.get("through", False)), "raw": {}, "on_device": True, "slot": slot,
                               "device_isolation": limits["device_isolation"]}
            state = making_state(STATE["making"])
        else:
            cname = a["name"].strip()
            V.calibration_path(cname)
            if cname in V.list_calibrations() and not a.get("replace"):
                raise RuntimeError(f"there is already a calibration named {cname!r}; pass replace=true to replace it")
            STATE["making"] = {"name": cname, "start": int(a.get("start_hz", V.MIN_HZ)),
                               "stop": int(a.get("stop_hz", direct_limits()["max_hz"])),
                               "points": int(a.get("points", 1001)), "through": bool(a.get("through", False)), "raw": {}}
            state = making_state(STATE["making"])
        state["do_next"] = next_step(state)
        return state

    if name == "measure_standard":
        standard = a["standard"]
        if a.get("connected") is not True:
            raise RuntimeError(f"{ASK[standard]}, and wait for them to say it is connected. "
                               "Then call this again with connected=true.")
        if client:
            state = client.call("POST", "/calibration/measure", {"standard": standard}, timeout=600)
        else:
            run = STATE["making"]
            if run is None:
                raise RuntimeError("no calibration is being made: call start_calibration first")
            steps = run_steps(run)
            if standard not in steps:
                raise RuntimeError(f"this calibration has no {standard} step")
            for later in steps[steps.index(standard):]:
                run["raw"].pop(later, None)
            expected = making_state(run)["next"]
            if standard != expected:
                raise RuntimeError(f"the next standard is {expected}, not {standard}")
            with V.NanoVNA() as vna:
                if run.get("on_device"):
                    run["raw"][standard] = vna.device_calibration_step(standard, run["start"], run["stop"], run["points"],
                                                                       first=not run["raw"])
                else:
                    run["raw"][standard] = vna.sweep(run["start"], run["stop"], run["points"], raw=True)
            state = making_state(run)
        done = next((s for s in state["standards"] if s["standard"] == standard), {})
        state["do_next"] = (f"The reading raises a doubt, pass it on to the person: {done['doubt']} " if done.get("doubt") else "") + next_step(state)
        return state

    if name == "save_calibration":
        if client:
            return client.call("POST", "/calibration/save", {})
        run = STATE["making"]
        if run is None or not making_state(run)["complete"]:
            raise RuntimeError("the calibration isn't complete: " + (next_step(making_state(run)) if run else "start one first"))
        if run.get("on_device"):
            with V.NanoVNA() as vna:
                unsaved = vna.finish_device_calibration(run["start"], run["stop"], run["points"], run["slot"])
            STATE["making"], STATE["calibration"] = None, None
            done = {"saved": "the analyser's own", "slot": None if unsaved else run["slot"], "in_use": "device",
                    "range": {"start_hz": run["start"], "stop_hz": run["stop"], "points": run["points"]}}
            if unsaved:
                done["not_kept"] = unsaved  # the firmware has no storage: made and in use, not in a slot
            return done
        raw = run["raw"]
        extra = {"isolation": raw["isolation"].s21, "through": raw["through"].s21} if run["through"] else {}
        # The analyser the standards were measured on, by the title its sweeps carry.
        made_on = next((k for k, m in V.MODELS.items() if m["title"] == raw["open"].analyser), V.MODEL)
        cal = Calibration(run["name"], raw["open"].freqs, raw["open"].s11, raw["short"].s11, raw["load"].s11,
                          analyser=made_on, firmware=raw["open"].firmware, **extra)
        cal.terms()  # fails here, not at the first sweep, if the standards can't be told apart
        V.save_calibration(cal)
        STATE["making"], STATE["calibration"] = None, run["name"]
        return {"saved": run["name"], "in_use": run["name"]}

    if name == "cancel_calibration":
        if client:
            return client.call("POST", "/calibration/cancel", {})
        STATE["making"] = None
        return {"active": False}

    if name in ("recall_device_slot", "save_device_slot"):
        slot = int(a["slot"])
        if slot not in V.SLOTS:
            raise ValueError("the analyser has slots 0 to 6")
        verb = "recall" if name == "recall_device_slot" else "save"
        if client:
            need_connected(status)
            return client.call("POST", f"/device/{verb}", {"slot": slot})
        with V.NanoVNA() as vna:
            if verb == "save":
                vna.save(slot)
                return {"done": f"The analyser's own calibration is kept in slot {slot}"}
            (start, stop, points), changed = vna.recall(slot)
            STATE["calibration"] = None
        return {"done": f"Recalled slot {slot}" if changed else f"Slot {slot} is empty, or holds what was loaded already",
                "changed": changed, "sweep": {"start_hz": start, "stop_hz": stop, "points": points}, "in_use": "device"}

    if name == "delete_calibration":
        if client:
            return client.call("POST", "/calibration/delete", {"name": a["name"]})
        V.load_calibration(a["name"])
        os.remove(V.calibration_path(a["name"]))
        if STATE["calibration"] == a["name"]:
            STATE["calibration"] = None
        return {"deleted": a["name"], "sets": calibration_sets()}

    if name == "list_kept_sweeps":
        if client:
            return client.call("GET", "/sweeps")
        return {"sweeps": [{"name": n} for n in V.list_kept_sweeps()]}

    if name == "keep_sweep":
        if client:
            return client.call("POST", "/sweeps/keep", {"name": a["name"]})
        _, sweep = last_sweep(None)
        if a["name"].strip() in V.list_kept_sweeps():
            raise RuntimeError(f"a sweep is already kept as {a['name']!r}; choose another name")
        return {"kept": a["name"].strip(), "file": V.keep_sweep(sweep, a["name"].strip())}

    if name == "get_kept_sweep":
        sweep = V.load_kept_sweep(a["name"])
        out = V.summary(sweep)
        out["name"] = a["name"]
        return with_points(out, sweep, int(a.get("rows", 51)))

    if name == "delete_kept_sweep":
        if client:
            return client.call("POST", "/sweeps/delete", {"name": a["name"]})
        os.remove(V.kept_sweep_path(a["name"]))
        return {"deleted": a["name"]}

    if name in ANALYSER_FILE_TOOLS:
        if client:
            need_connected(status)
        return analyser_file_tool(client, name, a)

    raise ValueError(f"unknown tool {name!r}")


def analyser_file_tool(client, name, a):
    """The analyser's files, through the app or on its port: AppClient and NanoVNA have the same three
    methods."""
    path = os.path.abspath(os.path.expanduser(a["path"])) if a.get("path") else None
    if path and os.path.exists(path) and not a.get("overwrite"):
        raise RuntimeError(f"{path} exists; pass overwrite=true to replace it")
    with client or V.NanoVNA() as vna:
        if name == "list_analyser_files":
            files, free = vna.list_files()
            return {"files": [{"name": n, "size": s} for n, s in files], "free_bytes": free}
        if name == "delete_analyser_file":
            vna.delete_file(a["name"])
            files, free = vna.list_files()
            return {"deleted": a["name"], "files": [{"name": n, "size": s} for n, s in files], "free_bytes": free}
        found, size = V.find_file(vna.list_files()[0], a["name"])
        data = vna.read_file(found, size)
    out = {"name": found, "size": len(data)}
    if found.upper().endswith((".S1P", ".S2P")):
        try:
            sweep = V.read_touchstone(data.decode("utf-8"))
            sweep.has_s21 = found.upper().endswith(".S2P")
            out.update(V.summary(sweep))
        except (UnicodeDecodeError, ValueError, IndexError):
            out["note"] = "not a Touchstone file this server can read"
    if path:
        with open(path, "wb") as f:
            f.write(data)
        out["wrote"] = path
    else:
        try:
            out["text"] = data.decode("utf-8")
        except UnicodeDecodeError:
            out["note"] = "not text: pass path to save it as a file"
    return out


def call_app_tool(client, status, name, a):
    if name == "set_sweep":
        need_connected(status)
        keys = ("start_hz", "stop_hz", "points", "continuous", "averaging", "point_averaging", "port_extension_s",
                "port_extension_loss_db")
        return client.call("POST", "/settings", {k: a[k] for k in keys if k in a})
    if name == "measure_port_extension":
        return client.call("POST", "/port_extension/measure", {})
    if name == "set_markers":
        if not any(k in a for k in ("freqs_hz", "lowest_swr", "swr_edges")):
            return client.call("GET", "/markers")
        return client.call("POST", "/markers", {k: a[k] for k in ("freqs_hz", "lowest_swr", "swr_edges") if k in a})
    if name == "show_kept_sweep":
        return client.call("POST", "/sweeps/show", {"name": a["name"], "on": bool(a.get("show", True))})
    if name == "get_limits":
        return client.call("GET", "/limits")
    if name == "set_limits":
        return client.call("POST", "/limits", {"limits": a["limits"]})
    if name == "analyze_filter":
        at = ",".join(f"{float(f):.0f}" for f in a.get("rejection_at_hz", []))
        return client.call("GET", "/filter" + (f"?at={at}" if at else ""))
    if name == "analyze_cable":
        query = [f"vf={float(a['velocity_factor'])}"] if "velocity_factor" in a else []
        if "known_length_m" in a:
            query.append(f"length_m={float(a['known_length_m'])}")
        return client.call("GET", "/cable" + ("?" + "&".join(query) if query else ""))
    if name == "analyze_component":
        return client.call("GET", "/component" + (f"?at={float(a['at_hz']):.0f}" if "at_hz" in a else ""))
    if name == "start_logging":
        need_connected(status)
        body = {"interval_s": float(a.get("interval_s", 0)), "narrow": bool(a.get("narrow", False))}
        if "freq_hz" in a:
            body["freq_hz"] = a["freq_hz"]
        return client.call("POST", "/log/start", body)
    if name == "stop_logging":
        return client.call("POST", "/log/stop", {})
    if name == "get_log":
        out = client.call("GET", "/log")
        rows = int(a.get("rows", 0))
        if rows > 0:
            data = client.call("GET", f"/log/data?rows={max(rows, 4)}")
            out["readings_shown"] = {"columns": data["columns"], "rows": data["rows"][:rows] if rows < 4 else data["rows"]}
        return out
    if name == "tune":
        if not a:
            return client.call("GET", "/tune")
        need_connected(status)
        starting = a.get("on") is True and not client.call("GET", "/tune")["tuning"]
        out = client.call("POST", "/tune", {k: a[k] for k in ("on", "start_hz", "stop_hz") if k in a})
        if starting:
            # The first tuning sweep, so there is something to read.
            time.sleep(min(1.0 + out["points"] * 0.02, 6))
            out = client.call("GET", "/tune")
        return out
    raise ValueError(f"unknown tool {name!r}")


def content(out):
    """A tool's result as MCP content: a picture when it has one, otherwise the JSON as text."""
    if isinstance(out, dict) and "image_png" in out:
        return [{"type": "image", "data": base64.b64encode(out["image_png"]).decode(), "mimeType": "image/png"}]
    text = json.dumps(out, indent=1)
    # Lists and objects of plain values (a row of a sweep, one limit, an impedance) on one line each.
    for opening, closing in (("\\[", "\\]"), ("\\{", "\\}")):
        text = re.sub(opening + r"\s+([^\[\]{}]*?)\s+" + closing,
                      lambda m: m.group(0)[0] + re.sub(r"\s*\n\s*", " ", m.group(1)) + m.group(0)[-1], text)
    return [{"type": "text", "text": text}]


def handle(method, params):
    if method == "initialize":
        return {
            "protocolVersion": params.get("protocolVersion", "2025-06-18"),
            "capabilities": {"tools": {}},
            "serverInfo": SERVER_INFO,
            "instructions": INSTRUCTIONS,
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        try:
            return {"content": content(call_tool(params["name"], params.get("arguments") or {})), "isError": False}
        except Exception as e:  # reported to the model as a tool error, not a protocol error
            log(f"{params.get('name')}: {e}")
            return {"content": [{"type": "text", "text": f"Error: {e}"}], "isError": True}
    raise LookupError(method)


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main():
    log("vmat-vna MCP server ready")
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
            continue
        if "id" not in msg:
            continue  # notification, e.g. notifications/initialized
        try:
            result = handle(msg.get("method"), msg.get("params") or {})
            send({"jsonrpc": "2.0", "id": msg["id"], "result": result})
        except LookupError:
            send({"jsonrpc": "2.0", "id": msg["id"],
                  "error": {"code": -32601, "message": f"Method not found: {msg.get('method')}"}})
        except Exception as e:
            send({"jsonrpc": "2.0", "id": msg["id"], "error": {"code": -32603, "message": str(e)}})


if __name__ == "__main__":
    main()
