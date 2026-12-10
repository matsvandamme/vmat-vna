# VMAT VNA

Run a **SYSJOINT NanoVNA-F V2** vector network analyser (50 kHz – 3 GHz) from a Mac over USB.

> [!NOTE]
> Work in progress. What exists today is the Mac app (sweeps, charts, markers, calibration, and the antenna tools: tuning, kept sweeps to compare against, limit lines) and the command-line tool with its Python library. Logging, the MCP server and the local API are planned; see [docs/spec.md](docs/spec.md).

## Which analyser

This project is for the **NanoVNA-F V2** made by SYSJOINT: 4.3-inch screen, metal case, 50 kHz to 3 GHz. It is not for the NanoRFE "NanoVNA V2" (S-A-A-2, V2 Plus, V2 Plus4), which is a different device with a different protocol, and other NanoVNA models are refused.

Developed and tested on one unit with stock firmware **0.6.0**.

## The app

Native SwiftUI, macOS 14 or later. Plug the analyser in and the app finds it, connects and runs a first sweep. It only ever opens the port of a USB device that names itself a SYSJOINT NanoVNA.

- **Controls** on the left: SWR, return loss and impedance in large read-outs, the sweep range (start and stop, or centre and span), the number of points, band buttons, the calibration to use, and the Sweep button.
- **Charts** in the middle: a Smith chart beside three stacked charts. Each stacked chart shows return loss, SWR, S21 gain, S11 phase, resistance or reactance; click its title to choose. Under the Smith chart is a summary of the sweep: the lowest SWR, how wide the stretch below SWR 2 and 1.5 is, and for a transmission the peak and its 3 dB width.
- **Markers**: click or drag on any chart to place the active marker; the large read-outs follow it. Up to eight, listed in the tool panel on the right with their readings. ⌘L puts one on the lowest SWR, ⌘B puts two on the edges of the stretch below SWR 2.
- **Calibration**: the analyser's own, or a set kept on this Mac. **Analyser › New Calibration…** (⇧⌘K) walks through an open, a short and a load on port 1, and optionally a through cable to port 2 for S21. Each standard is swept twice; the app says how well the two agree, and asks when a reading doesn't look like the standard it should be. Sets are named, kept on disk and shared with the command-line tool. A sweep outside the analyser's own calibration comes back as zeros, and the app says so.
- **Tune** (⌘T): for trimming an antenna. Give the band it has to work over; the app sweeps quickly and narrowly around it, again and again, and reads out the highest SWR in the band, where the dip is, how far that is from the band's centre and which way it has moved since you started. Stopping brings back the sweep there was before.
- **Compare**: File › Keep Sweep to Compare (⌘S) keeps the sweep on the charts under a name. Kept sweeps are drawn behind the live one, up to four at once, each in its own colour and line pattern, and the read-out at the pointer gives their values too. They are Touchstone files in `~/Library/Application Support/VMAT VNA/sweeps`; File › Open Touchstone… (⌘O) adds files from elsewhere.
- **Limits**: rules such as "SWR below 2 from 863 to 870 MHz" or "S21 above −3 dB from 430 to 438 MHz". Each is drawn on its chart, hatched on the side the trace has to keep out of, and every sweep passes or fails; the verdict is under the large read-outs. A limit passes only when the sweep covers its whole band.
- **Bands**: 433 MHz, 868 MHz, 2.4 GHz and the full range, plus up to four of your own: the + button keeps the range being swept.
- **More than 301 points**: up to 1601, stitched from several scans.
- **Export**: File › Export Touchstone… (⌘E) saves the sweep on the charts as `.s1p` or `.s2p`.
- **Demo mode**: no analyser at hand? Analyser › Demo Mode runs a simulated one, connected to an antenna, a filter, a cable, a load or nothing.

When the app quits it gives the analyser back as it found it: its own sweep range, its own correction switched on.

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
| ⌥⌘1 … ⌥⌘5 | Show Markers, Calibrate, Tune, Compare, Limits |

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
```

- **More than 301 points.** The device takes at most 301 points per scan; longer sweeps are stitched from several scans.
- **Calibration on the computer.** `cal measure` records the raw readings of an open, a short and a load (add `--through` for S21) and keeps them as a named set. `--cal NAME` corrects a sweep with it. Sets live in `~/Library/Application Support/VMAT VNA/calibrations`. The standards are treated as ideal.
- **The device is left as it was.** A sweep changes the device's own sweep range, and raw readings need its correction switched off; both are put back when the tool finishes.
- **All zeros.** Outside the range of its own calibration the device answers zero for every point. The tool says so; use `--raw` or `--cal`.
- **S21 only one way.** The analyser measures S11 and S21. `.s2p` files carry zeros for S12 and S22.

It finds the analyser by its USB identity and opens no other port. Set `VNA_PORT=/dev/…` or pass `--port` to choose one yourself.

As a library:

```python
from vna import open_vna

with open_vna() as vna:
    sweep = vna.sweep(800e6, 900e6, 201)
    print(min(sweep.swr()))
```

## Tests

```sh
./test.sh
```

No device needed: the driver tests, in Swift and in Python, talk to stand-ins that behave the way the real firmware was measured to.

## Firmware

A new open firmware for this board is being studied; nothing is flashed yet. What is known so far: [docs/firmware-study.md](docs/firmware-study.md) (recovery, update path, pin map) and [docs/firmware-hardware.md](docs/firmware-hardware.md) (receiver, synthesizers, display, storage). SYSJOINT's firmware images are not part of this repository.

## Protocol notes

What the device does with each command, as measured: [docs/device-protocol.md](docs/device-protocol.md).

## License

MIT, see [LICENSE](LICENSE). Made by VMAT. Not affiliated with SYSJOINT.
