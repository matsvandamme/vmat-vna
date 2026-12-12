import base64
import contextlib
import http.server
import io
import json
import os
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import vna
import vna_mcp
from fake_device import FakeDevice


def antenna(f):
    """A resonance at 868 MHz: the reflection of a series circuit with 46 ohm."""
    z = complex(46, 46 * 14 * (f / 868e6 - 868e6 / f))
    return (z - 50) / (z + 50)


def call(tool, /, **args):
    """A tool call as the server answers it: (the parsed result or the error text, is it an error)."""
    reply = vna_mcp.handle("tools/call", {"name": tool, "arguments": args})
    item = reply["content"][0]
    if item["type"] == "image":
        return base64.b64decode(item["data"]), reply["isError"]
    return (item["text"] if reply["isError"] else json.loads(item["text"])), reply["isError"]


class Protocol(unittest.TestCase):
    def test_handshake_and_tool_list(self):
        init = vna_mcp.handle("initialize", {"protocolVersion": "2025-06-18"})
        self.assertEqual(init["serverInfo"]["name"], "vmat-vna")
        self.assertIn("calibration", init["instructions"])
        tools = vna_mcp.handle("tools/list", {})["tools"]
        names = [t["name"] for t in tools]
        self.assertEqual(len(names), len(set(names)))
        for wanted in ("get_status", "sweep", "get_sweep", "analyze", "measure_standard", "set_limits", "tune", "screenshot",
                       "list_analyser_files", "get_analyser_file", "delete_analyser_file"):
            self.assertIn(wanted, names)
        for t in tools:
            self.assertEqual(t["inputSchema"]["type"], "object")
            self.assertTrue(t["description"])
        with self.assertRaises(LookupError):
            vna_mcp.handle("resources/list", {})

    def test_one_line_for_a_row(self):
        text = vna_mcp.content({"rows": [[1, 2.5, None], [3, 4, 5]], "band": {"lower_hz": 1, "upper_hz": None}})[0]["text"]
        self.assertIn("[1, 2.5, null]", text)
        self.assertIn('{"lower_hz": 1, "upper_hz": null}', text)
        self.assertEqual(json.loads(text)["rows"][1], [3, 4, 5])


class Direct(unittest.TestCase):
    """Without the app: the server opens the analyser's port itself, here a stand-in's."""

    def setUp(self):
        self.device = FakeDevice()
        self.addCleanup(self.device.close)
        self.device.connect(s11=antenna)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = folder.name
        saved = (vna.API_URL, dict(os.environ), dict(vna_mcp.STATE))
        vna.API_URL = "http://127.0.0.1:9"  # nothing answers there: the app isn't running
        os.environ["VNA_PORT"] = self.device.port
        os.environ["VNA_DATA_DIR"] = self.folder
        vna_mcp.STATE.update(last=None, calibration=None, making=None)

        def restore():
            vna.API_URL = saved[0]
            os.environ.clear()
            os.environ.update(saved[1])
            vna_mcp.STATE.clear()
            vna_mcp.STATE.update(saved[2])
        self.addCleanup(restore)

    def test_status(self):
        s, err = call("get_status")
        self.assertFalse(err)
        self.assertIn("direct serial", s["via"])
        self.assertEqual(s["device"]["model"], "NanoVNA-F_V2")
        self.assertEqual(s["sweep"], {"start_hz": 700_000_000, "stop_hz": 1_000_000_000, "points": 101})
        self.assertEqual(s["calibration"]["in_use"], "device")

    def test_sweep_and_read_it_again(self):
        s, err = call("sweep", start_hz=800e6, stop_hz=940e6, points=141, rows=5)
        self.assertFalse(err, s)
        self.assertEqual(s["points"], 141)
        self.assertEqual(s["lowest_swr"]["freq_hz"], 868_000_000)
        self.assertAlmostEqual(s["lowest_swr"]["swr"], 50 / 46, places=3)
        band = s["swr_below_2"]
        self.assertTrue(840e6 < band["lower_hz"] < 850e6 and 885e6 < band["upper_hz"] < 895e6, band)
        self.assertAlmostEqual(band["width_hz"], band["upper_hz"] - band["lower_hz"], delta=1)
        rows = s["points_shown"]["rows"]
        self.assertEqual(s["points_shown"]["columns"][:2], ["freq_hz", "swr"])
        self.assertIn(868_000_000, [r[0] for r in rows], "the best match is among the points shown")
        self.assertLessEqual(len(rows), 6)
        # The device is left as it was found.
        self.assertEqual(self.device.sweep, (700_000_000, 1_000_000_000, 101))

        again, err = call("get_sweep", rows=0, at_hz=[863e6, 870e6])
        self.assertFalse(err, again)
        self.assertEqual([r[0] for r in again["points_shown"]["rows"]], [863_000_000, 870_000_000])
        window, _ = call("get_sweep", rows=401, start_hz=860e6, stop_hz=870e6)
        self.assertEqual([r[0] for r in window["points_shown"]["rows"]], [860e6 + k * 1e6 for k in range(11)])

        tight, err = call("analyze", swr_limit=1.5)
        self.assertFalse(err, tight)
        self.assertLess(tight["swr_below_1.5"]["width_hz"], band["width_hz"])

    def test_no_sweep_yet(self):
        text, err = call("get_sweep")
        self.assertTrue(err)
        self.assertIn("no sweep yet", text)

    def test_outside_the_device_calibration(self):
        s, err = call("sweep", start_hz=2.0e9, stop_hz=2.5e9, points=51)
        self.assertFalse(err, s)
        self.assertTrue(s["outside_device_calibration"])
        self.assertIn("zero", s["warning"])
        self.assertNotIn("lowest_swr", s)
        self.assertNotIn("points_shown", s)

    def test_tools_that_need_the_app(self):
        for name in ("set_limits", "tune", "set_markers", "show_kept_sweep", "set_sweep", "start_logging", "get_log"):
            text, err = call(name)
            self.assertTrue(err)
            self.assertIn("needs VMAT VNA.app", text)

    def test_calibration_step_by_step(self):
        start, err = call("start_calibration", name="jig", start_hz=800e6, stop_hz=940e6, points=71)
        self.assertFalse(err, start)
        self.assertEqual(start["next"], "open")
        self.assertIn("OPEN", start["do_next"])

        # Not without the person's word that the standard is on.
        text, err = call("measure_standard", standard="open", connected=False)
        self.assertTrue(err)
        self.assertIn("Ask the person", text)
        self.assertNotIn("scan", " ".join(self.device.log))

        # Not out of order.
        text, err = call("measure_standard", standard="load", connected=True)
        self.assertTrue(err)
        self.assertIn("next standard is open", text)

        for standard, g in (("open", 1), ("short", -1), ("load", 0)):
            self.device.connect(s11=complex(g))
            state, err = call("measure_standard", standard=standard, connected=True)
            self.assertFalse(err, state)
        self.assertTrue(state["complete"])
        self.assertIn("save_calibration", state["do_next"])

        saved, err = call("save_calibration")
        self.assertFalse(err, saved)
        self.assertEqual(saved["in_use"], "jig")
        sets, _ = call("list_calibrations")
        self.assertEqual([s["name"] for s in sets["sets"]], ["jig"])
        self.assertEqual(sets["sets"][0]["points"], 71)

        # Sweeps now go through it: raw readings, corrected here, and the antenna reads true.
        self.device.connect(s11=antenna)
        s, err = call("sweep", start_hz=820e6, stop_hz=920e6, points=101)
        self.assertFalse(err, s)
        self.assertEqual(s["calibration"], "jig")
        self.assertAlmostEqual(s["lowest_swr"]["swr"], 50 / 46, places=2)
        self.assertFalse(s["has_s21"])
        # Outside the set's range is refused, not extrapolated.
        text, err = call("sweep", start_hz=700e6, stop_hz=920e6)
        self.assertTrue(err)
        self.assertIn("covers", text)
        # A set of the same name isn't replaced by accident.
        text, err = call("start_calibration", name="jig")
        self.assertTrue(err)
        self.assertIn("replace", text)
        # Back to the device's own, and the set deleted.
        _, err = call("use_calibration", name="device")
        self.assertFalse(err)
        gone, err = call("delete_calibration", name="jig")
        self.assertFalse(err, gone)
        self.assertEqual(gone["sets"], [])

    def test_redoing_a_standard_discards_the_ones_after_it(self):
        call("start_calibration", name="redo", start_hz=800e6, stop_hz=900e6, points=21)
        call("measure_standard", standard="open", connected=True)
        call("measure_standard", standard="short", connected=True)
        state, err = call("measure_standard", standard="open", connected=True)
        self.assertFalse(err, state)
        self.assertEqual(state["next"], "short")
        text, err = call("save_calibration")
        self.assertTrue(err)
        cancelled, _ = call("cancel_calibration")
        self.assertEqual(cancelled, {"active": False})

    def test_the_analysers_own_calibration(self):
        state, err = call("start_calibration", on_device=True, start_hz=400e6, stop_hz=500e6, points=51, through=True, save_slot=6)
        self.assertFalse(err, state)
        self.assertTrue(state["on_device"])
        self.assertEqual([s["standard"] for s in state["standards"]], ["open", "short", "load", "through"], "no isolation step")
        text, err = call("start_calibration", on_device=True, points=401)
        self.assertTrue(err)
        self.assertIn("301", text)
        for standard, g in (("open", 1), ("short", -1), ("load", 0), ("through", 0)):
            self.device.connect(s11=complex(g))
            state, err = call("measure_standard", standard=standard, connected=True)
            self.assertFalse(err, state)
        self.assertEqual(self.device.log.count("cal reset"), 1)
        self.assertEqual(self.device.taken, ["load", "open", "short", "thru"])
        saved, err = call("save_calibration")
        self.assertFalse(err, saved)
        self.assertEqual(saved["slot"], 6)
        self.assertIn(6, self.device.slots)
        self.assertEqual(self.device.cal_range, (400_000_000, 500_000_000))

        back, err = call("recall_device_slot", slot=0)
        self.assertFalse(err, back)
        self.assertTrue(back["changed"])
        self.assertEqual(back["sweep"]["start_hz"], 100_000_000)
        empty, _ = call("recall_device_slot", slot=3)
        self.assertFalse(empty["changed"])
        done, err = call("save_device_slot", slot=2)
        self.assertFalse(err, done)
        self.assertIn("save 2", self.device.log)
        self.assertIn(2, self.device.slots)
        text, err = call("recall_device_slot", slot=9)
        self.assertTrue(err)

    def test_keeping_and_exporting(self):
        call("sweep", start_hz=800e6, stop_hz=940e6, points=71)
        kept, err = call("keep_sweep", name="before")
        self.assertFalse(err, kept)
        self.assertTrue(os.path.exists(os.path.join(self.folder, "sweeps", "before.s2p")))
        listed, _ = call("list_kept_sweeps")
        self.assertEqual(listed["sweeps"], [{"name": "before"}])
        text, err = call("keep_sweep", name="before")
        self.assertTrue(err, "a name is kept once")
        back, err = call("get_kept_sweep", name="before", rows=3)
        self.assertFalse(err, back)
        self.assertEqual(back["lowest_swr"]["freq_hz"], 868_000_000)
        _, err = call("delete_kept_sweep", name="before")
        self.assertFalse(err)
        self.assertEqual(call("list_kept_sweeps")[0]["sweeps"], [])

        path = os.path.join(self.folder, "out.s1p")
        wrote, err = call("export_touchstone", path=path)
        self.assertFalse(err, wrote)
        with open(path) as f:
            self.assertEqual(len(vna.read_touchstone(f.read())), 71)
        text, err = call("export_touchstone", path=path)
        self.assertTrue(err)
        self.assertIn("overwrite", text)
        _, err = call("export_touchstone", path=path, overwrite=True)
        self.assertFalse(err)
        text, err = call("export_touchstone", path=os.path.join(self.folder, "out.txt"))
        self.assertTrue(err)

    def test_screenshot(self):
        png, err = call("screenshot")
        self.assertFalse(err)
        self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")

    def test_the_analysers_files(self):
        freqs = [800e6 + k * 1e6 for k in range(141)]
        saved = vna.Sweep(freqs, [antenna(f) for f in freqs], [0j] * len(freqs)).touchstone(1).encode()
        self.device.firmware = "open-0.5.3-i5"
        self.device.files = {"SWEEP001.S1P": saved, "SYSTEM.CFG": b"ch> \xff"}
        listed, err = call("list_analyser_files")
        self.assertFalse(err, listed)
        self.assertEqual(listed["files"], [{"name": "SWEEP001.S1P", "size": len(saved)}, {"name": "SYSTEM.CFG", "size": 5}])
        self.assertEqual(listed["free_bytes"], 200_000)

        got, err = call("get_analyser_file", name="sweep001.s1p")
        self.assertFalse(err, got)
        self.assertEqual(got["name"], "SWEEP001.S1P")
        self.assertEqual(got["text"], saved.decode())
        self.assertEqual(got["lowest_swr"]["freq_hz"], 868_000_000)
        self.assertFalse(got["has_s21"], "an .S1P has no S21")
        self.assertNotIn("s21_peak", got)

        path = os.path.join(self.folder, "system.cfg")
        wrote, err = call("get_analyser_file", name="SYSTEM.CFG", path=path)
        self.assertFalse(err, wrote)
        self.assertNotIn("text", wrote)
        with open(path, "rb") as f:
            self.assertEqual(f.read(), b"ch> \xff")
        text, err = call("get_analyser_file", name="SYSTEM.CFG", path=path)
        self.assertTrue(err)
        self.assertIn("overwrite", text)
        text, err = call("get_analyser_file", name="SWEEP009.S1P")
        self.assertTrue(err)
        self.assertIn("no file named", text)

        text, err = call("delete_analyser_file", name="SYSTEM.CFG")
        self.assertTrue(err)
        self.assertIn("didn't write", text)
        gone, err = call("delete_analyser_file", name="SWEEP001.S1P")
        self.assertFalse(err, gone)
        self.assertEqual(gone["files"], [{"name": "SYSTEM.CFG", "size": 5}])
        self.assertNotIn("SWEEP001.S1P", self.device.files)

    def test_no_files_on_the_stock_firmware(self):
        for tool, args in (("list_analyser_files", {}), ("get_analyser_file", {"name": "SWEEP001.S1P"}),
                           ("delete_analyser_file", {"name": "SWEEP001.S1P"})):
            text, err = call(tool, **args)
            self.assertTrue(err)
            self.assertIn("0.5.3", text)
        self.assertFalse(any(c.startswith("file") for c in self.device.log))


class StubApp(http.server.BaseHTTPRequestHandler):
    """Answers as VMAT VNA.app's local API does, with canned replies, and notes what was asked."""
    asked = []
    replies = {}

    def log_message(self, *args):
        pass

    def _answer(self, body=None):
        StubApp.asked.append((self.command, self.path, body))
        status, reply = StubApp.replies.get((self.command, self.path.split("?")[0]), (404, {"error": "Unknown endpoint"}))
        data = json.dumps(reply).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self._answer()

    def do_POST(self):
        self._answer(json.loads(self.rfile.read(int(self.headers["Content-Length"])) or b"{}"))

    def do_DELETE(self):
        self._answer()


class ThroughTheApp(unittest.TestCase):
    """With the app running, every tool goes to its API, and none opens a serial port."""

    STATUS = {"app": "VMAT VNA", "connected": True, "demo": False, "device": {"model": "NanoVNA-F_V2", "firmware": "0.6.0", "serial": "X"},
              "sweep": {"start_hz": 8e8, "stop_hz": 9.4e8, "points": 3, "continuous": False, "sweeping": False},
              "calibration": {"in_use": "set", "set": "mats", "device_has": [], "sets": []}}
    SWEEP = {"start_hz": 8e8, "stop_hz": 9.4e8, "points": 3, "has_s21": False, "outside_device_calibration": False,
             "calibration": "mats", "lowest_swr": {"freq_hz": 8.7e8, "swr": 1.2},
             "data": {"columns": ["freq_hz", "s11_re", "s11_im", "s21_re", "s21_im"],
                      "rows": [[8e8, 0.5, 0, 0, 0], [8.7e8, 0.0909, 0, 0, 0], [9.4e8, 0.5, None, 0, 0]]}}

    def setUp(self):
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), StubApp)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        saved = (vna.API_URL, os.environ.pop("VNA_PORT", None), vna.find_port)
        vna.API_URL = f"http://127.0.0.1:{server.server_address[1]}"

        def no_port():
            raise OSError("these tests never look for a real analyser")
        vna.find_port = no_port
        StubApp.asked = []
        StubApp.replies = {("GET", "/status"): (200, self.STATUS), ("POST", "/sweep"): (200, self.SWEEP),
                           ("GET", "/sweep"): (200, self.SWEEP), ("POST", "/settings"): (200, self.STATUS)}

        def restore():
            vna.API_URL, vna.find_port = saved[0], saved[2]
            if saved[1] is not None:
                os.environ["VNA_PORT"] = saved[1]
        self.addCleanup(restore)

    def asked(self, method, path):
        return [body for m, p, body in StubApp.asked if (m, p.split("?")[0]) == (method, path)]

    def test_status_says_it_is_the_app(self):
        s, err = call("get_status")
        self.assertFalse(err, s)
        self.assertEqual(s["via"], "VMAT VNA.app")
        self.assertEqual(s["calibration"]["set"], "mats")

    def test_demo_mode_is_said_out_loud(self):
        StubApp.replies[("GET", "/status")] = (200, dict(self.STATUS, demo=True))
        s, _ = call("get_status")
        self.assertIn("DEMO MODE", s["via"])

    def test_sweep_goes_to_the_app(self):
        s, err = call("sweep", start_hz=8e8, stop_hz=9.4e8, points=3, calibration="mats")
        self.assertFalse(err, s)
        self.assertEqual(self.asked("POST", "/settings"), [{"calibration": "mats"}])
        self.assertEqual(self.asked("POST", "/sweep"), [{"start_hz": 8e8, "stop_hz": 9.4e8, "points": 3, "data": True}])
        self.assertNotIn("data", s, "the summary, and a selection of points, not every point")
        self.assertEqual(s["points_shown"]["columns"], ["freq_hz", "swr", "return_loss_db", "r_ohm", "x_ohm"])
        self.assertEqual(s["points_shown"]["rows"][1][:2], [8.7e8, 1.2])

    def test_app_not_connected(self):
        StubApp.replies[("GET", "/status")] = (200, dict(self.STATUS, connected=False))
        text, err = call("sweep")
        self.assertTrue(err)
        self.assertIn("not connected", text)
        self.assertEqual(self.asked("POST", "/sweep"), [])

    def test_the_apps_refusal_is_the_tools_error(self):
        StubApp.replies[("POST", "/sweep")] = (409, {"error": "Calibration “mats” covers 50 kHz to 3 GHz."})
        text, err = call("sweep", start_hz=1e3, stop_hz=2e3)
        self.assertTrue(err)
        self.assertIn("covers", text)

    def test_calibration_steps_go_to_the_app(self):
        making = {"active": True, "name": "jig", "next": "open", "complete": False,
                  "standards": [{"standard": "open", "measured": False, "doubt": None}]}
        StubApp.replies[("POST", "/calibration/start")] = (200, making)
        state, err = call("start_calibration", name="jig", through=True)
        self.assertFalse(err, state)
        self.assertEqual(self.asked("POST", "/calibration/start"), [{"name": "jig", "points": 1001, "through": True, "replace": False, "on_device": False}])
        self.assertIn("standard='open'", state["do_next"])

        text, err = call("measure_standard", standard="open", connected=False)
        self.assertTrue(err)
        self.assertEqual(self.asked("POST", "/calibration/measure"), [], "nothing is measured before the person confirms")

        after = dict(making, next="short", standards=[{"standard": "open", "measured": True, "doubt": "Is the OPEN on port 1?"}])
        StubApp.replies[("POST", "/calibration/measure")] = (200, after)
        state, err = call("measure_standard", standard="open", connected=True)
        self.assertFalse(err, state)
        self.assertEqual(self.asked("POST", "/calibration/measure"), [{"standard": "open"}])
        self.assertIn("Is the OPEN on port 1?", state["do_next"])
        self.assertIn("SHORT", state["do_next"])

    def test_logging_goes_to_the_app(self):
        StubApp.replies.update({("POST", "/log/start"): (200, {"logging": True}), ("POST", "/log/stop"): (200, {"logging": False}),
                                ("GET", "/log"): (200, {"logging": True, "readings": 3}),
                                ("GET", "/log/data"): (200, {"columns": ["time"], "rows": [["a"], ["b"], ["c"]]})})
        out, err = call("start_logging", freq_hz=868e6, narrow=True)
        self.assertFalse(err, out)
        self.assertEqual(self.asked("POST", "/log/start"), [{"interval_s": 0.0, "narrow": True, "freq_hz": 868e6}])
        log, _ = call("get_log", rows=10)
        self.assertEqual(log["readings_shown"]["rows"], [["a"], ["b"], ["c"]])
        self.assertNotIn("readings_shown", call("get_log")[0])
        self.assertEqual(call("stop_logging")[0], {"logging": False})

    def test_limits_markers_and_tuning(self):
        StubApp.replies.update({("POST", "/limits"): (200, {"verdict": "pass", "limits": []}),
                                ("GET", "/markers"): (200, {"markers": []}), ("POST", "/markers"): (200, {"markers": [1]}),
                                ("GET", "/tune"): (200, {"tuning": True, "points": 101})})
        limit = {"quantity": "swr", "side": "below", "value": 2, "start_hz": 863e6, "stop_hz": 870e6}
        out, err = call("set_limits", limits=[limit])
        self.assertFalse(err, out)
        self.assertEqual(self.asked("POST", "/limits"), [{"limits": [limit]}])
        self.assertEqual(call("set_markers")[0], {"markers": []})
        self.assertEqual(call("set_markers", lowest_swr=True)[0], {"markers": [1]})
        self.assertEqual(self.asked("POST", "/markers"), [{"lowest_swr": True}])
        self.assertEqual(call("tune")[0]["tuning"], True)
        self.assertEqual(self.asked("POST", "/tune"), [], "reading doesn't start or stop anything")

    def test_the_analysers_files_through_the_app(self):
        data = b"! VMAT VNA\n# HZ S RI R 50\n860000000 0.5 0\n868000000 0.0909 0\n876000000 0.5 0\n"
        listing = {"files": [{"name": "SWEEP001.S1P", "size": len(data)}], "free_bytes": 200_000}
        StubApp.replies.update({
            ("GET", "/device/files"): (200, listing),
            ("GET", "/device/files/SWEEP001.S1P"): (200, {"name": "SWEEP001.S1P", "size": len(data), "text": data.decode(),
                                                         "base64": base64.b64encode(data).decode()}),
            ("DELETE", "/device/files/SWEEP001.S1P"): (200, {"deleted": "SWEEP001.S1P", "files": [], "free_bytes": 250_000})})
        listed, err = call("list_analyser_files")
        self.assertFalse(err, listed)
        self.assertEqual(listed, listing)
        got, err = call("get_analyser_file", name="sweep001.s1p")
        self.assertFalse(err, got)
        self.assertEqual(got["text"], data.decode())
        self.assertEqual(got["lowest_swr"]["freq_hz"], 868_000_000)
        self.assertEqual(len(self.asked("GET", "/device/files/SWEEP001.S1P")), 1, "asked by the name the analyser lists")
        StubApp.replies[("GET", "/device/files")] = (200, {"files": [], "free_bytes": 250_000})
        gone, err = call("delete_analyser_file", name="SWEEP001.S1P")
        self.assertFalse(err, gone)
        self.assertEqual(len(self.asked("DELETE", "/device/files/SWEEP001.S1P")), 1)
        self.assertEqual(gone["files"], [])

        StubApp.replies[("GET", "/device/files")] = (409, {"error": "The analyser's firmware keeps no files the app can reach"})
        text, err = call("list_analyser_files")
        self.assertTrue(err)
        self.assertIn("keeps no files", text)

    def test_command_line_goes_through_the_app(self):
        with vna.open_vna() as v:
            self.assertIsInstance(v, vna.AppClient)
            sweep = v.sweep(8e8, 9.4e8, 3)
            self.assertEqual(len(sweep), 3)
            self.assertFalse(sweep.has_s21)
            self.assertEqual(sweep.calibration, "mats")
            with self.assertRaises(vna.AppError):
                v.sweep(8e8, 9.4e8, 3, raw=True)
        # --direct never asks the app: it looks for the analyser's own port.
        with self.assertRaisesRegex(OSError, "never look for a real analyser"):
            vna.open_vna(direct=True)

    def test_files_from_the_command_line_go_through_the_app(self):
        data = b"! VMAT VNA\n# HZ S RI R 50\n868000000 0.1 0.2\n"
        StubApp.replies.update({
            ("GET", "/device/files"): (200, {"files": [{"name": "SWEEP001.S1P", "size": len(data)}], "free_bytes": 200_000}),
            ("GET", "/device/files/SWEEP001.S1P"): (200, {"name": "SWEEP001.S1P", "size": len(data), "text": data.decode(),
                                                         "base64": base64.b64encode(data).decode()}),
            ("DELETE", "/device/files/SWEEP001.S1P"): (200, {"deleted": "SWEEP001.S1P", "files": [], "free_bytes": 250_000})})
        here = os.getcwd()
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(io.StringIO()) as out:
            os.chdir(d)
            self.addCleanup(os.chdir, here)
            self.assertEqual(vna.main(["files"]), 0)
            self.assertIn("SWEEP001.S1P", out.getvalue())
            self.assertEqual(vna.main(["get", "sweep001.s1p"]), 0)
            with open("sweep001.s1p", "rb") as f:
                self.assertEqual(f.read(), data)
            self.assertEqual(vna.main(["delete", "SWEEP001.S1P"]), 0)
        self.assertEqual(len(self.asked("DELETE", "/device/files/SWEEP001.S1P")), 1)
        StubApp.replies[("GET", "/device/files")] = (409, {"error": "The analyser's firmware keeps no files the app can reach"})
        with self.assertRaisesRegex(SystemExit, "keeps no files"):
            vna.main(["files"])


if __name__ == "__main__":
    unittest.main()
