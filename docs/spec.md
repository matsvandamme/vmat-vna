# VMAT VNA: specification

Draft 1, 2026-12-10. Mac software and custom firmware for a SYSJOINT NanoVNA-F V2.

## 1. Goal

Run the NanoVNA-F V2 from a Mac Studio with a native app that looks and behaves like the KA3005P app, plus a command-line tool, an MCP server and a local JSON API. Alongside that, find out whether a custom firmware is possible without opening the device, and build it if it is.

## 2. Decisions

| Topic | Decision |
|---|---|
| Device | SYSJOINT NanoVNA-F V2 only, recognised by its USB identity. Other models are refused. |
| Name | VMAT VNA |
| Order of work | Mac software first on stock firmware 0.6.0. Firmware feasibility study alongside. |
| Firmware approach | A new open firmware, chosen after the study ([firmware-study.md](firmware-study.md)). Not patches to the stock binary. |
| Opening the device | No. USB only. |
| Publishing | App and firmware public on GitHub. App MIT. New firmware GPL. SYSJOINT's binary, and patches to it, stay out of the repository. |
| Mac software | Native app, CLI and Python library, MCP server, local JSON API. |
| Chart layout | Smith chart beside stacked frequency charts. |
| Calibration | On the Mac by default, switchable to the device's own. |
| Calibration kit | The open, short and load from the box, treated as ideal with an optional offset delay. Kit definitions are stored in a form that can hold coefficients later. |
| First focus | Antennas. Then filters and amplifiers, cables and TDR, components. |
| Extra modes | Tune mode, saved sweeps to compare, limit lines with pass/fail, logging over time. |
| MCP control | Everything the app can do, including device calibration steps and save slots. |

## 3. What the device allows

Measured facts are in [device-protocol.md](device-protocol.md). The ones that shape the design:

- Text shell over USB serial. One sweep of 11 to 301 points per `scan`, about 15 ms per point.
- Only S11 and S21 are measured. There is no S22 or S12, so two-port correction is the one-path kind.
- `scan` returns calibrated data. Raw data needs `sweep`, then `cal off`, then `scan` on the same range, because a range change switches the correction back on.
- Outside the device's calibrated range every value comes back as zero.
- A repeated single-frequency scan gives about 60 readings a second (11 points in 0.18 s), raw or corrected.
- A screenshot of the device takes 3.7 s.

## 4. Mac software

### 4.1 Conventions, taken from KA3005P

- Swift and SwiftUI, built with plain `swiftc` through `build.sh`. No Xcode, no packages.
- macOS 14 or later. Liquid Glass on controls from macOS 26, with a switch to turn it off.
- Python 3, standard library only, for the CLI and the MCP server. Both ship inside the app bundle.
- While the app runs it owns the serial port, and the CLI and MCP server go through its local API. With the app closed they talk to the device directly.
- A demo mode with a simulated device (a few antennas, a filter, a cable), so the app can be used and tested without hardware.
- Small test programs in `Tests/`, run by `test.sh`.
- Follows the macOS light or dark appearance. Guided tour and built-in help.

### 4.2 Window

```
+-- toolbar: connection | single / continuous | points | Smith on/off | sweep --+
+----------+----------------------------------+-----------+
| Sweep    |  Smith chart     | S11 return    | Markers   |
|  start   |                  | loss (dB)     | Calibrate |
|  stop    |                  +---------------+ Tune      |
|  centre  |                  | SWR           | Compare   |
|  span    |                  +---------------+ Limits    |
|  points  |  50.2 + j3.1 Ω   | S21 gain (dB) | Log       |
| Presets  |  SWR 1.07        |               |           |
| [SWEEP]  |                  |               |           |
+----------+----------------------------------+-----------+
| message line                                            |
+---------------------------------------------------------+
```

- **Left:** start, stop, centre, span, points, band presets (433 MHz, 868 MHz, 2.4 GHz and your own), calibration source, the sweep button.
- **Middle:** the Smith chart with the read-out at the active marker, and three stacked charts. Each stacked chart can show return loss, SWR, phase, group delay, S21 gain, or impedance (R and X). Hover for exact values, drag to zoom a frequency range, right-click for the vertical scale.
- **Right:** one tool at a time, as in KA3005P.

### 4.3 Tools

| Tool | What it does |
|---|---|
| Markers | Up to eight markers. Frequency, return loss, SWR, impedance, and the equivalent series R with L or C. Automatic markers for the lowest SWR and for the edges of the band below a chosen SWR, with the bandwidth. |
| Calibrate | A step-by-step open, short, load (and through) calibration on the Mac, stored as named sets with their range and point count. A switch to use the device's calibration instead, and buttons for the device's own steps and save slots. |
| Tune | A large live read-out of SWR and return loss over one band, the lowest point tracked, and a narrow fast sweep for trimming an antenna. |
| Compare | Named saved sweeps, shown as reference traces on the charts. Opens and saves Touchstone `.s1p` and `.s2p`. |
| Limits | Limit lines such as "SWR below 2 from 863 to 870 MHz", with pass or fail on every sweep. |
| Log | A value at a marker or at one frequency recorded over time, with a timeline chart and CSV export. |

Later tools, in this order: filter measurements (bandwidth, ripple, rejection, group delay), cable and time-domain tools, component read-outs.

### 4.4 Sweeps

- More than 301 points by stitching several scans. Segments are at most 201 points, because one 301-point scan is slower than two shorter ones.
- Single and continuous sweeps. Continuous keeps the last complete sweep on screen while the next one arrives.
- Averaging over sweeps on the Mac.
- An all-zero reply is reported as "outside the device's calibration", never drawn as data.
- When Mac-side calibration is in use the app sends `cal off` after every range change. On quitting, and when switching to device calibration, it sends `cal on`, so the device is left as the user set it.

### 4.5 Calibration on the Mac

- One-port: open, short, load, giving directivity, source match and reflection tracking.
- With a through: transmission tracking, and optional isolation, for S21.
- A set is valid for its own frequency range. Inside the range the app interpolates between calibration points and says so. Outside it the app refuses and offers to recalibrate.
- Sets are kept on disk, so a full-band calibration made once can serve narrower sweeps.
- The maths is written once in Python first, checked against the device's own corrected readings and against known cases, then ported to Swift with the same test vectors.

### 4.6 CLI, API and MCP

- `vna.py`: `status`, `sweep` (range, points, raw or calibrated, Touchstone or CSV output), `watch` at one frequency, `capture` for a screenshot, `cal` steps. Also usable as a library.
- Local API on `127.0.0.1`, own port, JSON, refused from web browsers, like KA3005P.
- MCP tools: status, run a sweep, read the last sweep, set range and points, markers, find resonance and bandwidth, calibration steps on the Mac and on the device, save and recall device slots, saved sweeps, limits with pass or fail, start and stop logging, export Touchstone, device screenshot.
- Calibration steps through MCP ask for the standard to be connected and wait for confirmation, since an assistant cannot see the bench.

## 5. Firmware

### 5.1 What is known

- No source or schematic is published. Stock firmware 0.6.0 is a plain Cortex-M image: load address `0x08010000`, reset handler `0x080101DC`, initial stack `0x2000FF50`, 677 functions found by Ghidra.
- It runs on an STM32F103VET6 or GD32F103 clone (512 KB flash, 64 KB RAM) with two ADF4350 synthesizers, an Si5351 and an AD8342 mixer, according to the vendor's block diagram and one teardown.
- It credits the GPL projects `ttrftech/NanoVNA` and `nanovna/NanoVNA-V2-Firmware`.
- Updates go through a USB drive that appears when the middle button is held at power-on.

### 5.2 Feasibility study

Static analysis of SYSJOINT's published images with REA 7.1.0 and Ghidra 12.2. Nothing is flashed during the study. It has to answer:

1. **Recovery.** Does the bootloader check the button before it starts the app, on every boot, with no way for the app to prevent it? The bootloader code comes from the full-flash `update.all` that SYSJOINT shipped with 0.2.0; whether the unit's bootloader is the same build cannot be read over USB.
2. **Update path.** What does the bootloader check in `update.bin`, and where does it write?
3. **Hardware map.** Pins, clocks, LCD bus and controller, touch, SPI flash, buttons, battery sense, USB.
4. **RF chain.** How the synthesizers, switches and the ADC are sequenced for one measurement point, and where the time goes.
5. **Stored data.** Where calibration, configuration and the serial number live, and whether an app update can disturb them.

It ends in a written report with a recommendation: new open firmware, patches to the stock binary, or stop.

### 5.3 Rules, because the device stays closed

- Nothing ever writes below `0x08010000`.
- Flashing only through the stock USB-drive update.
- No flash before question 1 is answered yes. If it cannot be answered from the code, the firmware work stops there and that is reported.
- Before the first flash, the stock 0.6.0 `update.bin` is confirmed to restore the device through the same path.

### 5.4 What a firmware should improve

Faster sweeps and more points per scan, a raw-data command that does not depend on the calibration state, IF bandwidth and averaging control, a faster screenshot, a better on-device screen, and new features to be chosen after the study.

## 6. Milestones

| | Milestone | Result |
|---|---|---|
| M0 | Project setup | Git repository, licence, skills note, this spec and the protocol notes. |
| M1 | Python driver and CLI | `vna.py` sweeps the device, raw and calibrated, stitches segments, writes Touchstone. Calibration maths with tests. |
| M2 | App: connect and sweep | Window, connection, sweep controls, Smith chart and stacked charts, markers, demo mode. |
| M3 | Calibration | Mac-side calibration sets, the wizard, the switch to device calibration. |
| M4 | Antenna tools | Tune mode, automatic markers and bandwidth, presets, saved sweeps, limit lines. |
| M5 | API and MCP | Local API, MCP server, one-click setup for assistants. |
| M6 | Logging and the other use cases | Logging over time, then filter, cable and component tools. |
| F1 | Firmware study | The report of 5.2, written alongside M1 to M3. |
| F2 | Firmware | Images 1 (display, USB), 2 (receiver, raw readings), 3 (sweeps and calibration in RAM) and 4 (save slots in internal flash), with averaging from 0.4.0; all four ran on the analyser: `firmware/`, [firmware-bench.md](firmware-bench.md), [firmware-plan.md](firmware-plan.md). |

Each milestone is checked on the real device before the next one starts.

Where it stands, 2026-12-11: M0 to M6 are built, plus averaging, port extension, chart scales and zoom, the built-in help and the tour.

On the real analyser: M3 (calibrations made by the owner with the wizard, remade after new SMA connectors were fitted); M4 tuning, limits, kept sweeps and markers, and M5's API and MCP server, through the app; the device's own calibration with real standards, including the through, and its save slots; M6 logging, and the filter, cable and component read-outs on the open port. Only in demo mode so far: a real antenna tuned, a filter or cable measured, a through calibration made on the Mac, and the help and tour. The device's measured behaviour is in docs/device-protocol.md.

Firmware, 2026-12-11: images 1 to 4 ran on the analyser (recovery rehearsed first; docs/firmware-bench.md, steps A to G). Image 3's sweeps and calibration are driven unchanged by the app's device calibration; image 4 keeps seven save slots in the stock slot area, and slot 0 is recalled at power-on; 0.4.0 adds averaging on the analyser (`avg`), which the app sets as "Per point". Image 4 0.4.0 is on the analyser now. Next: image 5, the screen and touch (docs/firmware-plan.md).

## 7. Open points

- Menu bar item: none in the first version.
- GitHub repository name and when to create it.
- In-app updates from GitHub releases, as in KA3005P: after the first public release.
- The ports' maximum input level, for the safety note in the help.
- Asking SYSJOINT for the firmware source, since the firmware credits GPL projects.
