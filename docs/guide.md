# VMAT VNA in detail

Everything the app, the command-line tool, the MCP server and the local API do. The [README](../README.md) has the overview.

## The app

Native SwiftUI, macOS 14 or later. Plug the analyser in and the app finds it, connects and runs a first sweep. It drives a SYSJOINT NanoVNA-F V2 or a NanoVNA-H, and only ever opens the port of a USB device that names itself one: SYSJOINT for the F V2, ChibiOS's virtual COM port (or NanoVNA, with later firmwares) for the H, confirmed by the board the H names in its `info`. With both plugged in, **Analyser › Connect To** chooses which one, and the choice is remembered.

- **Controls** on the left: SWR, return loss and impedance in large read-outs, the sweep range (start and stop, or centre and span), the number of points, band buttons, the calibration to use, and the Sweep button.
- **Charts** in the middle: a Smith chart beside three stacked charts. Each stacked chart shows return loss, SWR, S21 gain, S11 phase, resistance, reactance, S21 phase or S21 group delay; click its title to choose. Right-click a chart for a fixed vertical scale, to zoom out, or to go back to the range before; ⌥-drag across a chart to sweep that range. Under the Smith chart is a summary of the sweep: the lowest SWR, how wide the stretch below SWR 2 and 1.5 is, and for a transmission the peak and its 3 dB width.
- **Markers**: click or drag on any chart to place the active marker; the large read-outs follow it. Up to eight, listed in the tool panel on the right with their readings. ⌘L puts one on the lowest SWR, ⌘B puts two on the edges of the stretch below SWR 2.
- **Calibration**: the analyser's own, or a set kept on this Mac. **Analyser › New Calibration…** (⇧⌘K) walks through an open, a short and a load on port 1, and optionally a through cable to port 2 for S21, with the isolation before it (in the analyser only where its firmware has that step: the open firmware and the NanoVNA-H, not SYSJOINT's stock firmware). Each standard is swept twice; while the two still disagree, as a connector just fitted can for a minute, it is measured again by itself, up to four times; then the app says how well they agree, and asks when a reading doesn't look like the standard it should be. Sets are named, kept on disk and shared with the command-line tool. A sweep outside the analyser's own calibration comes back as zeros, and the app says so.
  The same sheet can make **the analyser's own calibration** instead ("In the analyser"): it then corrects inside the analyser, on its own screen too, over one range of up to 301 points, and can be kept in one of the analyser's seven save slots. The Calibrate tool recalls and saves slots.
  On the **NanoVNA-H** the analyser's own calibration covers its 101 points and goes in one of its five slots: hugen79's firmware works the calibration out again from the slot whenever the range changes (DiSlord's keeps it in memory, and measures each standard itself). Outside the slot's range the H corrects with the terms at its ends rather than answering zeros, so the app can't warn about a sweep outside it: calibrate over the range you sweep, or use a set kept on this Mac.
  A set kept on this Mac belongs to the analyser it was measured on, since its corrections are that analyser's: one made on the F V2 isn't used on the H, nor the other way round (sets from before the H was supported were made on the F V2). On the H it also belongs to the firmware: hugen79's and DiSlord's scale their raw readings differently, so a set measured with one isn't used with the other (sets from before this was kept were hugen79's). Measure it again after changing the H's firmware.
- **Tune** (⌘T): for trimming an antenna. Give the band it has to work over; the app sweeps quickly and narrowly around it, again and again, and reads out the highest SWR in the band, where the dip is, how far that is from the band's centre and which way it has moved since you started. Stopping brings back the sweep there was before.
- **Compare**: File › Keep Sweep to Compare (⌘S) keeps the sweep on the charts under a name. Kept sweeps are drawn behind the live one, up to four at once, each in its own colour and line pattern, and the read-out at the pointer gives their values too. They are Touchstone files in `~/Library/Application Support/VMAT VNA/sweeps`; File › Open Touchstone… (⌘O) adds files from elsewhere.
- **Limits**: rules such as "SWR below 2 from 863 to 870 MHz" or "S21 above −3 dB from 430 to 438 MHz". Each is drawn on its chart, hatched on the side the trace has to keep out of, and every sweep passes or fails; the verdict is under the large read-outs. A limit passes only when the sweep covers its whole band.
- **Log**: a reading over time, at one frequency or at the dip wherever it moves, from every sweep or one every so often. A timeline chart shows SWR, return loss, resistance, reactance, S21 or the dip's frequency, with the lowest, highest and mean. Every reading goes to a CSV file in `~/Library/Application Support/VMAT VNA/logs` as it comes. With one frequency the sweep can be narrowed around it for several readings a second.
- **Filter**: a filter between port 1 and port 2, read from S21: band-pass, low-pass, high-pass or band-stop, insertion loss, centre, the bands within 3, 6, 20, 40 and 60 dB, Q, shape factor, ripple, passband return loss and group delay. The stacked charts can show S21 phase and group delay.
- **Cable**: a cable on port 1, open or shorted at its far end: its length from the phase (for a velocity factor, or the velocity factor from a known length), its loss, and the reflections along it in the time domain.
- **Component**: a part on port 1, read at the active marker: impedance, series and parallel equivalents with L or C, Q, and the resonances in the sweep.
- **Bands**: 433 MHz, 868 MHz, 2.4 GHz and the full range, plus up to four of your own: the + button keeps the range being swept.
- **The NanoVNA-H**: 50 kHz to 1.5 GHz, 101 points a scan (longer sweeps are stitched from several), five save slots, a 320 × 240 screen. The app pauses the H's own sweeping for its scans and lets it run again after each single sweep, so its screen keeps moving; while the app sweeps continuously or tunes, the H's screen shows the app's scans. Point averaging on the analyser, firmware updates and the analyser's files are the F V2's open firmware's and aren't offered for it. It may run hugen79's firmware or DiSlord's (NanoVNA-D, and hugen79's releases built from it); the app tells them apart by `info`. Both were tried on one H; DiSlord's sweeps faster ([the protocol](device-protocol.md#dislords-firmware-on-the-nanovna-h)). Or it may run this project's open firmware for the H ([h-firmware.md](h-firmware.md)), which the app knows by its version (`open-h-…`): the analyser's own calibration and its five slots work as with the others.
- **Firmware** (the F V2's): Analyser › Update Firmware… installs an update.bin: over USB in about 15 seconds with the open firmware (no button), or through the analyser's drive in update mode with any other, the stock one included. Analyser › Files on the Analyser… fetches and deletes the sweeps the open firmware saved on the analyser.
- **Firmware** (the H's): Analyser › Update Firmware… installs the H's open firmware through the chip's DFU mode with dfu-util (`brew install dfu-util`). The app puts a connected H in DFU mode itself, or finds it there (CONFIG › DFU, or the jog switch held in at power-on); it reads the whole flash back twice first and keeps it in ~/Library/Application Support/VMAT VNA/NanoVNA-H backups, and such a backup chosen in the sheet puts the old firmware back with its slots. Nothing else is written: the open firmware and a backup both keep a way back to DFU. From the menu only, not from the API or the MCP server.
- **More than 301 points**: up to 1601, stitched from several scans.
- **Averaging** over 2 to 16 sweeps, for less noise. It starts over when the settings change, and when a sweep reads very differently from the one before (another thing on the port), so readings after a swap aren't mixed with the last one's.
- **Port extension** (Calibrate tool): with a cable after the calibration plane, its delay and loss are taken out, so the readings are of what is at its end rather than of the cable too. Give its length or delay, or fit an open or short at its end and let the app read them.
- **Export**: File › Export Touchstone… (⌘E) saves the sweep on the charts as `.s1p` or `.s2p`.
- **Demo mode**: no analyser at hand? Analyser › Demo Mode runs a simulated one, connected to an antenna, a filter, a cable, a load or nothing.

When the app quits it gives the analyser back as it found it: its own sweep range, its own correction switched on.

**Help › VMAT VNA Help** (⌘?) describes every feature; a short guided tour runs on the first launch and again from **Help › Take the Tour**.

| Shortcut | Action |
|---|---|
| ⌘R / ⇧⌘R | Sweep once / sweep continuously |
| ⌘. | Stop sweeping, or tuning |
| ⌘T | Tune: start or stop |
| ⇧⌘M / ⌘L / ⌘B | Add a marker / mark the lowest SWR / mark the edges of SWR 2 |
| ⌘S / ⌘O | Keep the sweep to compare / open Touchstone files to compare |
| ⌘E | Export Touchstone |
| ⇧⌘K | New calibration |
| ⌃⌘S / ⌥⌘I | Show or hide the controls / the tool panel |
| ⌥⌘1 … ⌥⌘9 | Show Markers, Calibrate, Tune, Compare, Limits, Log, Filter, Cable, Component |

### Build from source

Needs the Command Line Tools (`xcode-select --install`); no Xcode, no packages.

```sh
./build.sh               # builds build/VMAT VNA.app and installs it in /Applications
./build.sh --no-install  # build only
```

To run a test copy that never touches the serial ports, start the built app with `VMATVNA_DEMO=1`: it starts in demo mode with its own settings. `VMATVNA_DEMO_DUT=filter` chooses the simulated device (`antenna`, `dualband`, `filter`, `cable`, `load`, `open`).

```sh
open -n "build/VMAT VNA.app" --env VMATVNA_DEMO=1
```

## Command line and Python

Python 3, standard library only. macOS or Linux.

```sh
python3 vna.py status
python3 vna.py sweep --start 800M --stop 900M --points 201             # with the device's own calibration
python3 vna.py sweep --start 50k --stop 3G --points 1001 --raw -o full.s2p
python3 vna.py cal measure bench --start 50k --stop 3G --points 401    # open, short, load on port 1
python3 vna.py sweep --start 800M --stop 900M --cal bench -o antenna.s1p
python3 vna.py watch --freq 868M --cal bench                           # live readings until Ctrl-C
python3 vna.py capture screen.png                                      # screenshot of the device
python3 vna.py cal device --start 860M --stop 876M --points 101 --save 2  # the device's own calibration, kept in slot 2
python3 vna.py recall 2                                                # load save slot 2 (0 to 6)
python3 vna.py files                                                   # the sweeps the analyser saved on its drive
python3 vna.py get SWEEP001.S1P                                        # copy one here, as sweep001.s1p (-o to name it)
python3 vna.py delete SWEEP001.S1P
```

- **More than 301 points.** The device takes at most 301 points per scan; longer sweeps are stitched from several scans.
- **Calibration on the computer.** `cal measure` records the raw readings of an open, a short and a load (add `--through` for S21) and keeps them as a named set. `--cal NAME` corrects a sweep with it. Sets live in `~/Library/Application Support/VMAT VNA/calibrations`. The standards are treated as ideal.
- **The device is left as it was.** A sweep changes the device's own sweep range, and raw readings need its correction switched off; both are put back when the tool finishes.
- **All zeros.** Outside the range of its own calibration the device answers zero for every point. The tool says so; use `--raw` or `--cal`.
- **S21 only one way.** The analyser measures S11 and S21. `.s2p` files carry zeros for S12 and S22.
- **Sweeps saved on the analyser.** The open firmware from 0.5.3 saves the sweep on its screen as a Touchstone file on its own drive (Menu › More › Save sweep). `files`, `get` and `delete` reach them over USB; other firmware is refused.

It finds the analyser by its USB identity and opens no other port: a NanoVNA-F V2 first, else a NanoVNA-H. `vna.py ports` lists the ones plugged in; set `VNA_PORT=/dev/…` or pass `--port` to choose one yourself. With a NanoVNA-H the same commands work within its range (to 1.5 GHz; `cal device` needs `--save SLOT`, 0 to 4, and 101 points), except `update` and the files.

**While the app is running** it holds the analyser's serial port, and `vna.py` goes through the app instead: `status`, `sweep`, `capture`, `cal measure`, `files`, `get` and `delete` work the same, the sweep shows on the app's charts, and it uses the calibration the app has in use (`--cal NAME` switches the app to that set). Raw sweeps and `watch` need the analyser to themselves: quit the app first. `--direct` never goes through the app.

As a library:

```python
from vna import open_vna

with open_vna() as vna:
    sweep = vna.sweep(800e6, 900e6, 201)
    print(min(sweep.swr()))
```

## MCP server

Let Claude, Codex or another MCP client run sweeps and read them. The server is included in the app: **Settings › Integrations** adds it to Claude Code, Codex, Claude Desktop, Cursor or VS Code with one click (the configuration file it changes is backed up first), or shows the command to do it yourself:

```sh
claude mcp add --scope user vmat-vna -- python3 "/Applications/VMAT VNA.app/Contents/Resources/vna_mcp.py"
```

From a clone of this repository, point at `vna_mcp.py` in the clone instead. Python 3, standard library only.

With the app open the server works through it, so you see every sweep it runs; with the app closed it opens the analyser's port itself for each call.

| Tool | What it does |
|---|---|
| `get_status` | The analyser, the sweep settings, the calibration in use and the sets there are |
| `sweep` | Run a sweep and wait for it: its summary (lowest SWR, bandwidths, S21 peak, limits) and some of its points |
| `get_sweep`, `analyze` | Read the last sweep again: other points, a window, given frequencies, your own thresholds |
| `export_touchstone` | Write the last sweep as `.s1p`, `.s2p` or `.csv` |
| `screenshot` | A picture of the analyser's own screen |
| `list_calibrations`, `use_calibration`, `delete_calibration` | The calibration sets on this Mac |
| `start_calibration`, `measure_standard`, `save_calibration`, `cancel_calibration` | Make a calibration, one standard at a time: kept on this Mac, or with `on_device` the analyser's own |
| `recall_device_slot`, `save_device_slot` | The analyser's seven save slots |
| `list_kept_sweeps`, `keep_sweep`, `get_kept_sweep`, `delete_kept_sweep` | Sweeps kept to compare against |
| `list_analyser_files`, `get_analyser_file`, `delete_analyser_file` | The sweeps the analyser saved on its own drive (open firmware from 0.5.3): listed, fetched as Touchstone with a summary, deleted |
| `set_sweep`, `set_markers`, `show_kept_sweep`, `get_limits`, `set_limits`, `tune`, `start_logging`, `stop_logging`, `get_log` | The app's sweep, markers, reference traces, limits, tuning and log. These need the app running |
| `analyze_filter`, `analyze_cable`, `analyze_component` | The last sweep read as a filter, a cable or a component. These need the app running |

An assistant can't see your bench. `measure_standard` refuses until it is told the standard is connected, and the server's instructions tell the assistant to ask you first and wait for your answer. Deleting a calibration, a kept sweep or a file on the analyser is described to the assistant as for your say-so only. No tool installs firmware or restarts the analyser.

## Local API

While it runs, the app serves JSON on `http://127.0.0.1:53006`, reachable from this Mac only (`VMATVNA_API_PORT` changes the port; a test copy started with `VMATVNA_DEMO` uses 53996). Requests from web pages are refused, and POST bodies must be `application/json`.

```sh
curl http://127.0.0.1:53006/status
curl -X POST -H 'Content-Type: application/json' -d '{"start_hz": 800e6, "stop_hz": 940e6, "points": 201}' http://127.0.0.1:53006/sweep
```

| Endpoint | |
|---|---|
| `GET /status` | The analyser, sweep settings, calibration, markers, limits |
| `GET /sweep` | The sweep on the charts: its summary and every point (`?data=0` leaves the points out) |
| `POST /sweep` | Run a sweep and wait for it: `start_hz`, `stop_hz`, `points`, all optional |
| `POST /settings` | `start_hz`, `stop_hz`, `points`, `continuous`, `calibration` (a set's name, or `"device"`) |
| `GET /analysis` | The sweep read with your thresholds: `?swr=2&drop_db=3` |
| `GET` / `POST /markers` | Read them, or replace them: `freqs_hz`, or `lowest_swr`, or `swr_edges` |
| `GET` / `POST /limits` | Read them with their verdicts, or replace them: `limits: [{quantity, side, value, start_hz, stop_hz}]` |
| `GET` / `POST /tune` | The band tuned for and what the sweep says about it; `on`, `start_hz`, `stop_hz`, `sweep_width_hz`, `points` |
| `GET /sweeps`, `GET /sweeps/data?name=` | The kept sweeps; one's points |
| `POST /sweeps/keep`, `/sweeps/show`, `/sweeps/delete` | `name` (and `on` for show) |
| `GET /calibration` | The sets, the one in use, the calibration being made |
| `POST /calibration/start` | `name`, and optionally `start_hz`, `stop_hz`, `points`, `through`, `replace`; or `on_device: true` and `save_slot` for the analyser's own |
| `POST /calibration/measure` | `standard`: measures what is on the port now |
| `POST /calibration/save`, `/calibration/cancel`, `/calibration/delete` | `name` for delete |
| `GET /filter`, `/cable`, `/component` | The sweep read as a filter (`?at=f1,f2` for rejection), a cable (`?vf=0.66&length_m=`; with `impedance_profile`, ohms against distance, from a sweep from 50 kHz) or a component (`?at=`) |
| `GET /log`, `GET /log/data` | The log and its statistics; its readings, `?rows=500` at most, thinned evenly |
| `POST /log/start`, `/log/stop` | `freq_hz` (none: the dip), `interval_s` (0: every sweep), `narrow` |
| `POST /device/recall`, `/device/save` | `slot`: 0 to 6 |
| `GET /screenshot` | The analyser's own screen: `png_base64` |
| `GET /device/files` | The files on the analyser's drive, the sweeps it saved (open firmware from 0.5.3): `files: [{name, size}]`, `free_bytes` |
| `GET /device/files/{name}` | One of them: `name`, `size`, `text` (the Touchstone; `null` for a file that isn't text), `base64` |
| `DELETE /device/files/{name}` | Delete one from the analyser's drive: `deleted`, and the files left |

Reaching the analyser's files stops continuous sweeping, as the app's Files on the Analyser sheet does; names are matched regardless of case.

A refusal comes back as `{"error": "…"}` with status 409 (400 for a malformed request). SWR and other readings that have no finite value are `null`.

## Tests

```sh
./test.sh
```

No device needed: the driver tests, in Swift and in Python, talk to stand-ins that behave the way the real firmware was measured to, and the MCP server's tests run it against such a stand-in and against a stub of the app's API.
