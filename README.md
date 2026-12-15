<div align="center">

<img src="docs/images/icon.png" alt="" height="96" />

# VMAT VNA

**A Mac app and open firmwares for the SYSJOINT NanoVNA-F V2 and the NanoVNA-H.**

[![Release](https://img.shields.io/github/v/release/matsvandamme/vmat-vna?style=flat-square)](https://github.com/matsvandamme/vmat-vna/releases/latest)
[![Build](https://img.shields.io/github/actions/workflow/status/matsvandamme/vmat-vna/build.yml?branch=main&style=flat-square&label=build)](https://github.com/matsvandamme/vmat-vna/actions/workflows/build.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white)](#getting-started)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white)](Sources)
[![Python 3](https://img.shields.io/badge/Python-3-3776AB?style=flat-square&logo=python&logoColor=white)](vna.py)
[![App: MIT](https://img.shields.io/badge/app-MIT-blue?style=flat-square)](LICENSE)
[![Firmware: GPL-3.0](https://img.shields.io/badge/firmware-GPL--3.0-green?style=flat-square)](firmware/LICENSE)

[Overview](#overview) • [The app](#the-app) • [Getting started](#getting-started) • [F V2 firmware](#open-firmware-for-the-f-v2) • [H firmware](#open-firmware-for-the-h) • [Scripts and AI](#scripts-and-ai-assistants) • [Documentation](#documentation)

<img src="docs/images/app.png" alt="VMAT VNA with an 868 MHz antenna: SWR and return loss read-outs, a Smith chart, and return loss, SWR and S21 charts with two markers" width="820" />

</div>

> [!IMPORTANT]
> Two analysers are supported:
> - the **SYSJOINT NanoVNA-F V2**: 4.3-inch screen, metal case, 50 kHz to 3 GHz;
> - the **NanoVNA-H** (nanovna.com): 2.8-inch screen, 50 kHz to 1.5 GHz, STM32F072, with hugen79's, DiSlord's or the open firmware.
>
> Other models are refused, among them the NanoRFE "NanoVNA V2" (S-A-A-2) and the NanoVNA-H4. Not affiliated with SYSJOINT or nanovna.com.

## Overview

VMAT VNA is four things that work together:

| | What it is |
|---|---|
| **The app** | A native Mac app that finds the analyser on USB, sweeps it and charts what it measures, with calibration, markers, tuning, comparison and logging. |
| **The tools** | A command-line tool, a Python library, an MCP server for AI assistants and a local JSON API, so scripts can measure too. |
| **F V2 firmware** | An open firmware for the NanoVNA-F V2: faster and quieter than the stock one, with the app's charts on its own screen and updates over USB. |
| **H firmware** | An open firmware for the NanoVNA-H, with the F V2 firmware's screen and menu on the H's smaller display. |

The app and the tools work with the stock firmwares as well as the open ones. With both analysers plugged in, **Analyser › Connect To** chooses one.

## The app

- **Charts**: a Smith chart (or a polar chart) beside three stacked charts. Each stacked chart can show:
  - return loss, SWR or mismatch loss;
  - S21 gain, S11 or S21 phase, or group delay;
  - resistance, reactance, |Z|, Q, series L or C;
  - conductance or susceptance.

  The Smith chart can add resistance, reactance, admittance, SWR, return-loss and Q circles. Under it are the lowest SWR and how wide the bands below SWR 2 and 1.5 are.
- **Markers**: up to eight, placed by click or drag, with large read-outs. One keystroke marks the lowest SWR, another the edges of SWR 2.
- **Calibration**: open, short and load on port 1, and a through cable for S21. Each standard is checked as it is measured. The set is kept on the Mac, or as the analyser's own in one of its save slots (seven on the F V2, five on the H).
- **Tune**: a fast, narrow sweep around your band, repeated, to show which way the dip moves as you trim an antenna.
- **Compare and judge**:
  - **Compare**: kept sweeps or Touchstone files drawn behind the live one.
  - **Limits**: lines such as "SWR below 2 from 863 to 870 MHz", passed or failed on every sweep.
  - **Log**: a reading over time, written to CSV.
- **Filters, cables and components**:
  - a filter's insertion loss, bandwidths, Q and shape factor;
  - a cable's length, loss and the reflections along it;
  - a part's impedance, its L or C, and its Q.
- **Sweeps beyond the analyser's limit**: up to 1601 points, stitched from several scans. Optional averaging over 2 to 16 sweeps.
- **Port extension**: the delay and loss of a cable after the calibration plane are taken out.
- **Export**: the sweep as Touchstone (`.s1p`, `.s2p`).
- **Firmware updates** for the F V2: over USB with the open firmware, through the analyser's update drive with any other. The app tells you when a new release is out.
- **Demo mode**: a simulated analyser with an antenna, a filter, a cable or a load on its port.

When it quits, the app leaves the analyser as it found it: its own sweep range, its correction on. **Help › VMAT VNA Help** describes every feature, and a short tour runs on the first launch.

## Getting started

1. Download `VMAT-VNA-*.zip` from the [latest release](https://github.com/matsvandamme/vmat-vna/releases/latest), unzip it and move **VMAT VNA** to Applications. It runs on macOS 14 or later, on Apple silicon and Intel. Or install it with [Homebrew](https://github.com/matsvandamme/homebrew-tap), which also puts the command-line tool on your path as `vna`:
   ```sh
   brew tap matsvandamme/tap
   brew trust --cask matsvandamme/tap/vmat-vna
   brew install --cask vmat-vna
   ```
2. Open it. The app is signed without a paid Apple developer certificate, so the first time macOS asks: right-click it, choose **Open**, then **Open** again.
3. Plug in the analyser. The app finds it, connects and runs a first sweep.

> [!TIP]
> No analyser at hand? **Analyser › Demo Mode** connects a simulated one.

To build it yourself you need only the Command Line Tools (`xcode-select --install`), no Xcode and no packages:

```sh
./build.sh --no-install   # builds build/VMAT VNA.app
./test.sh                 # every test; none needs an analyser
```

GitHub builds the app and both firmwares, and runs every test, on each push to `main`.

## Open firmware for the F V2

<p align="center">
  <img src="docs/images/analyser-sweep.png" alt="The F V2's open firmware: return loss and SWR of an 868 MHz antenna with a marker" width="400" />
  <img src="docs/images/analyser-smith.png" alt="The F V2's open firmware: a Smith chart with SWR circles and the marker's readings" width="400" />
</p>

A firmware for the NanoVNA-F V2, written from scratch ([firmware/](firmware/README.md)). It contains no SYSJOINT code. On its own screen it has:

- **Plots**: two of them, each any of seventeen quantities (the app's charts), or a Smith chart with the app's layers (impedance and admittance grids, SWR, return-loss and Q circles, the inductive and capacitive halves).
- **Markers**: four. Each stays on a frequency or follows the lowest SWR, the highest |S21| or the lowest |S21|.
- **A touch menu**:
  - range and CW, points (51 to 301);
  - calibration, standard by standard, kept in seven save slots;
  - averaging per point and over sweeps;
  - electrical delay, brightness and sound.
- **Sweeps as files**: saved as Touchstone files on the analyser's drive, which the app and `vna.py` can fetch.
- **Updates over USB**, with no button to hold.
- **A watchdog**: it restarts the analyser if it hangs, and `info` then reports why.

Measured against the stock 0.6.0 on the same F V2, with the same cables ([details](firmware/bench/2026-12-12-compare/README.md)):

| | 1 – 130 MHz | 140 – 1000 MHz | 1 – 3 GHz |
|---|---|---|---|
| Sweep of 201 points, open / stock | 2.1 / 3.3 s | 2.0 / 3.6 s | 2.0 / 3.7 s |
| S11 noise on a load, open / stock | −65 / −59 dB | −68 / −62 dB | −47 / −46 dB |
| Dynamic range, open / stock | 90 / 89 dB | 88 / 87 dB | 82 / 82 dB |

**Installing it.** Download `open-firmware-*-update.bin` from the [latest release](https://github.com/matsvandamme/vmat-vna/releases/latest), then in the app choose **Analyser › Update Firmware…**. The first time, from the stock firmware, the app walks you through the analyser's update drive:
1. Switch the analyser off.
2. Hold the middle button and switch it on, until it shows "Bootloader V2.0".
3. The app copies the file and ejects the drive.

After that, updates go over USB in about 15 seconds.

> [!WARNING]
> Leave the analyser on until the app says the drive is ejected. macOS can take a minute to finish writing, and switching off during that can wipe the drive's directory.

> [!NOTE]
> The firmware never writes the analyser's bootloader or its option bytes, so the update drive and the middle button always work, whatever is installed. To go back to the stock firmware, install SYSJOINT's own `update.bin` the same way.

## Open firmware for the H

<p align="center">
  <img src="docs/images/h-sweep.png" alt="The H's open firmware: return loss and SWR of an 868 MHz antenna with a marker on the lowest SWR" width="400" />
  <img src="docs/images/h-smith.png" alt="The H's open firmware: the same antenna on the Smith chart, its inductive and capacitive halves tinted" width="400" />
</p>

A firmware for the NanoVNA-H, also written from scratch ([docs/h-firmware.md](docs/h-firmware.md)), with the F V2 firmware's screen laid out for the H's 320 × 240 panel:

- **Plots**: the same seventeen quantities, and the Smith chart with the same eight layers.
- **Markers**: four, with the same readout.
- **The F V2's menu**, by touch (a four-cross touch calibration first) or by the jog switch:
  - range, CW and presets;
  - points (11, 51 or 101);
  - display, markers and averaging;
  - calibration, standard by standard, each measurement stoppable.
- **Calibration slots**: five. Slot 0's calibration is loaded at power-on.
- **Settings**: the view, the plots, the Smith layers, the averaging and the delay, kept until changed.
- **Shell commands**: the stock ones (`scan`, `data`, `cal`, `save`, `recall`, `capture`, `trace`, `edelay`, `cwfreq`), plus `diag` for the receiver and the watchdog.

Not on the H: saving sweeps (it has no drive), brightness and sound.

On the bench with one H (2026-12-14), calibrated by the analyser itself over 400 MHz to 1 GHz:

| | Open firmware | hugen79's, same H |
|---|---|---|
| Through | ±0.08 dB, ±0.5° | ±0.13 dB |
| Load at 868 MHz | 49.6 to 50.1 Ω | 49.4 to 50.6 Ω |

A sweep of 101 points takes 1.04 s. Calibrated readings were checked from 1 MHz to 1.375 GHz, raw ones to 1.5 GHz. Above 1.375 GHz the firmware uses the Si5351's 7th harmonic (from 0.1.1), which keeps the chip's PLLs in their rated range: through a through cable, raw S21 then varies by about 0.12 dB and 0.6° from sweep to sweep up to 1.5 GHz, where 0.1.0's 5th harmonic varied by 6 dB.

**Installing it** takes [dfu-util](https://dfu-util.sourceforge.net) (`brew install dfu-util`). Download `open-h-firmware-*.bin` from the [latest release](https://github.com/matsvandamme/vmat-vna/releases/latest) (or let **VMAT VNA › Check for Updates…** fetch it), connect the H and choose **Analyser › Update Firmware…** in the app. The app:
1. puts the H in DFU mode (an H already there, from CONFIG › DFU on its menu, is found as it is);
2. reads the whole flash twice, compares the reads, and keeps the backup in `~/Library/Application Support/VMAT VNA/NanoVNA-H backups`;
3. writes the file. The calibration slots stay as they are.

The app writes only the H's open firmware or such a backup, and only to a single H in DFU mode; choosing a backup in the same sheet puts the old firmware back, slots and all.

By hand, with the H in DFU mode:

```sh
dfu-util -a 0 -s 0x08000000:131072 -U h-backup.bin            # the whole flash: firmware and slots
dfu-util -a 0 -s 0x08000000:leave -D open-h-firmware-0.1.1.bin
```

From a clone of this repository, `firmware/tools/h_bench.py` does the same with checks: it reads the backup twice and compares the two, and checks an image built from source before installing it.

> [!IMPORTANT]
> Keep the backup. It holds the old firmware with its calibration slots; the app puts it back, or `dfu-util -a 0 -s 0x08000000:leave -D h-backup.bin`. The H's DFU jumper is inside the case, so the open firmware itself gives three ways back to DFU:
> - `reset dfu` from the shell;
> - the jog switch held while switching on;
> - the fourth failed start in a row.

## Scripts and AI assistants

`vna.py` is a command-line tool and a Python library, with Python 3's standard library only. While the app runs, it works through the app.

```sh
python3 vna.py ports                                    # the analysers on USB
python3 vna.py sweep --start 800M --stop 900M --points 201 -o antenna.s1p
python3 vna.py cal measure bench --start 50k --stop 3G  # a calibration set kept on this Mac
python3 vna.py watch --freq 868M                        # live readings until Ctrl-C
python3 vna.py capture screen.png                       # the analyser's own screen
python3 vna.py update open-firmware-update.bin          # the F V2's open firmware, over USB
```

```python
from vna import open_vna

with open_vna() as vna:
    sweep = vna.sweep(800e6, 900e6, 201)
    print(min(sweep.swr()))
```

- **MCP server**: lets Claude Code, Codex, Claude Desktop, Cursor or VS Code sweep, calibrate, tune and read results. **Settings › Integrations** adds it in one click. It asks you before measuring a standard, and installs no firmware.
- **Local JSON API**: the app serves it on `127.0.0.1:53006`, reachable from this Mac only.

## Documentation

- [VMAT VNA in detail](docs/guide.md): every feature, the keyboard shortcuts, the command line, the MCP tools and the API endpoints
- [The F V2's open firmware](firmware/README.md): its images, building it, its tests, and the [comparison with the stock firmware](firmware/bench/2026-12-12-compare/README.md)
- [The H's open firmware](docs/h-firmware.md): the board, the receiver, the shell, the screen and the bench session
- [The F V2's board](docs/firmware-hardware.md) (receiver, synthesizers, display, storage) and [the study](docs/firmware-study.md) (the recovery path and the pin map)
- [The device protocol](docs/device-protocol.md) of both analysers, as measured
