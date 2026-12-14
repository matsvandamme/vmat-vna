<div align="center">

<img src="docs/images/icon.png" alt="" height="96" />

# VMAT VNA

**Run a SYSJOINT NanoVNA-F V2 or a NanoVNA-H from your Mac, and give either one an open firmware.**

[![Release](https://img.shields.io/github/v/release/matsvandamme/vmat-vna?style=flat-square)](https://github.com/matsvandamme/vmat-vna/releases/latest)
[![Build](https://img.shields.io/github/actions/workflow/status/matsvandamme/vmat-vna/build.yml?branch=main&style=flat-square&label=build)](https://github.com/matsvandamme/vmat-vna/actions/workflows/build.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white)](#getting-started)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white)](Sources)
[![Python 3](https://img.shields.io/badge/Python-3-3776AB?style=flat-square&logo=python&logoColor=white)](vna.py)
[![App: MIT](https://img.shields.io/badge/app-MIT-blue?style=flat-square)](LICENSE)
[![Firmware: GPL-3.0](https://img.shields.io/badge/firmware-GPL--3.0-green?style=flat-square)](firmware/LICENSE)

[Overview](#overview) • [Features](#features) • [Getting started](#getting-started) • [Open firmware](#the-open-firmware) • [On the H](#the-hs-open-firmware) • [Command line](#command-line-and-python) • [Documentation](#documentation)

<img src="docs/images/app.png" alt="VMAT VNA with an 868 MHz antenna: SWR and return loss read-outs, a Smith chart, and return loss, SWR and S21 charts with two markers" width="820" />

</div>

> [!IMPORTANT]
> For the **SYSJOINT NanoVNA-F V2** (the 4.3-inch, metal-cased model, 50 kHz to 3 GHz) and the **NanoVNA-H** (nanovna.com, 2.8-inch, 50 kHz to 1.5 GHz, with hugen79's, DiSlord's or the open firmware). Each has its own open firmware: the F V2's, and the H's for the H with an STM32F072 (schematic 3.3.1). The NanoRFE "NanoVNA V2" (S-A-A-2), the NanoVNA-H4 and other models are different devices and are refused. Not affiliated with SYSJOINT or nanovna.com.

## Overview

VMAT VNA is three things that work together:

- **A native Mac app** that finds the analyser on USB, sweeps it, and shows return loss, SWR, impedance, S21 and a Smith chart, with markers, calibration, tuning, comparison and logging.
- **A command-line tool, a Python library, an MCP server and a local JSON API**, so scripts and AI assistants can measure too.
- **An open firmware for each analyser**: on the F V2, faster and quieter than the stock one, with a touch-screen interface of its own and updates over USB; on the H, the same screen and menu as the F V2's.

The app and the tools work with the F V2's stock firmware 0.6.0 as well as with the open one, and with the NanoVNA-H on any of its three firmwares: its 101 points a scan are stitched into longer sweeps, and everything but the firmware updates and the analyser's files works the same. With both plugged in, **Analyser › Connect To** chooses.

## Features

- **Charts that answer the question**: return loss, SWR, S21 gain and phase, group delay, resistance and reactance, |Z| and phase, Q, series L and C, conductance and susceptance, mismatch loss and power delivered, beside a Smith chart (with resistance, reactance, admittance, SWR, return-loss and Q circles to switch on) or a polar chart, with the lowest SWR and the bandwidth below SWR 2 and 1.5 worked out for you.
- **Markers** by click or drag, up to eight, with large read-outs; one keystroke marks the lowest SWR or the edges of SWR 2.
- **Calibration** on the Mac (open, short, load and a through, checked as you go) or in the analyser itself, kept in its save slots (seven on the F V2, five on the H).
- **Tune** an antenna: a fast, narrow sweep around your band, again and again, telling you which way the dip moves as you trim.
- **Compare** against kept sweeps or Touchstone files, judge against **limit lines**, and **log** a reading over time to CSV.
- **Read-outs for filters, cables and components**: insertion loss, bandwidths and Q; a cable's length and loss and the reflections along it; a part's impedance, L or C and Q.
- **Demo mode** with a simulated analyser, to try everything without one.
- **Firmware updates** for the F V2 from the app: over USB with the open firmware, through the analyser's drive with any other. The app tells you when a new release is out.

## Getting started

1. Download `VMAT-VNA-*.zip` from the [latest release](https://github.com/matsvandamme/vmat-vna/releases/latest), unzip it and move **VMAT VNA** to Applications. It runs on macOS 14 or later, on Apple silicon and Intel. Or install it with [Homebrew](https://github.com/matsvandamme/homebrew-tap), which also puts the command-line tool on your path as `vna`:
   ```sh
   brew tap matsvandamme/tap
   brew trust --cask matsvandamme/tap/vmat-vna
   brew install --cask vmat-vna
   ```
2. Open it. The app is signed without a paid Apple developer certificate, so the first time macOS asks: right-click it, choose **Open**, then **Open** again.
3. Plug the analyser in, an F V2 or an H. The app finds it, connects and runs a first sweep. **Help › VMAT VNA Help** describes every feature, and a short tour runs on the first launch.

> [!TIP]
> No analyser at hand? **Analyser › Demo Mode** connects a simulated one with an antenna, a filter, a cable or a load on its port.

To build it yourself you need only the Command Line Tools (`xcode-select --install`), no Xcode and no packages:

```sh
./build.sh --no-install   # builds build/VMAT VNA.app
./test.sh                 # every test; none needs the analyser
```

GitHub builds the app and the firmware and runs every test on each push to `main` and each pull request.

## The open firmware

<p align="center">
  <img src="docs/images/analyser-sweep.png" alt="The open firmware's sweep screen: return loss and SWR of an 868 MHz antenna with a marker" width="400" />
  <img src="docs/images/analyser-smith.png" alt="The open firmware's Smith chart with SWR circles and the marker's readings" width="400" />
</p>

A new firmware for the NanoVNA-F V2, written from scratch ([firmware/](firmware/README.md)). On its own screen it shows the sweep as two plots, each any of the quantities the app charts (group delay, |Z|, Q, admittance and the rest), or a Smith chart with the app's layers (admittance grid, return-loss circles, Q arcs), with markers, and a touch menu covers range, points, calibration, save slots and averaging. It saves sweeps as Touchstone files on the analyser's drive, and takes updates over USB without the button.

Measured against the stock 0.6.0 on the same F V2, with the same cables ([details](firmware/bench/2026-12-12-compare/README.md)):

| | 1 – 130 MHz | 140 – 1000 MHz | 1 – 3 GHz |
|---|---|---|---|
| Sweep of 201 points, open / stock | 2.1 / 3.3 s | 2.0 / 3.6 s | 2.0 / 3.7 s |
| S11 noise on a load, open / stock | −65 / −59 dB | −68 / −62 dB | −47 / −46 dB |
| Dynamic range, open / stock | 90 / 89 dB | 88 / 87 dB | 82 / 82 dB |

**Installing it.** Download `open-firmware-*-update.bin` from the [latest release](https://github.com/matsvandamme/vmat-vna/releases/latest), then in the app choose **Analyser › Update Firmware…**. The first time, from the stock firmware, the sheet walks you through the analyser's update drive. Switch the analyser off, hold the middle button, and switch it on until it shows "Bootloader V2.0". The app then copies the file and ejects the drive. After that, updates go over USB in about 15 seconds.

> [!WARNING]
> Leave the analyser on until the app says the drive is ejected. macOS can take a minute to finish writing, and switching off during that can wipe the drive's directory.

> [!NOTE]
> The firmware never writes the analyser's bootloader, so the update drive and the middle button always work, whatever is installed. To go back to the stock firmware, install SYSJOINT's own `update.bin` the same way.

## The H's open firmware

<p align="center">
  <img src="docs/images/h-sweep.png" alt="The H's open firmware: return loss and SWR of an 868 MHz antenna with a marker on the lowest SWR" width="400" />
  <img src="docs/images/h-smith.png" alt="The H's open firmware: the same antenna on the Smith chart, its inductive and capacitive halves tinted" width="400" />
</p>

A firmware for the NanoVNA-H, also written from scratch ([docs/h-firmware.md](docs/h-firmware.md)), with the F V2's screen laid out for the H's 2.8-inch panel:
- two plots, each any of the same seventeen quantities;
- the Smith chart with the same layers;
- four markers;
- the F V2's touch menu for range, points, display, markers, calibration, save slots and averaging.

The jog switch works the menu too. The calibration is measured standard by standard (each can be stopped), kept in five slots, and slot 0's is loaded at power-on. Not on the H: saving sweeps (it has no drive), brightness and sound, and updates over USB.

On the bench, on one H (2026-12-14), calibrated by the analyser over 400 MHz to 1 GHz:

| | open firmware | hugen79's, same H |
|---|---|---|
| Through | ±0.08 dB, ±0.5° | ±0.13 dB |
| Load at 868 MHz | 49.6 to 50.1 Ω | 49.4 to 50.6 Ω |

A sweep of 101 points takes 1.04 s. Readings were checked from 1 MHz to 1.375 GHz; above that, this H's Si5351 gives weak readings.

> [!NOTE]
> Not in a release yet: it is built from the `h-open-firmware` branch.

**Installing it** takes [dfu-util](https://dfu-util.sourceforge.net) (`brew install dfu-util`) and the ARM toolchain that builds the firmware. Put the H in DFU mode from hugen79's or DiSlord's menu (CONFIG › DFU), then:

```sh
make -C firmware h                                                 # build/firmware/h-image5/firmware.bin
python3 firmware/tools/h_bench.py backup my-h                      # the whole flash, read twice and compared
python3 firmware/tools/h_bench.py install build/firmware/h-image5/firmware.bin
```

> [!IMPORTANT]
> Keep the backup: it holds the old firmware with its calibration slots. The H's DFU jumper is inside the case, so the firmware itself gives three ways back to DFU: `reset dfu` from the shell, the jog switch held while switching on, and the fourth failed start in a row. To go back, enter DFU and run `h_bench.py restore build/h-firmware/my-h-read1.bin`.

## Command line and Python

Python 3 with the standard library only, on macOS or Linux. While the app is running, `vna.py` works through it.

```sh
python3 vna.py ports                             # the analysers on USB
python3 vna.py sweep --start 800M --stop 900M --points 201 -o antenna.s1p
python3 vna.py watch --freq 868M                 # live readings until Ctrl-C
python3 vna.py capture screen.png                # the analyser's own screen
python3 vna.py update open-firmware-update.bin   # install firmware over USB (F V2)
```

```python
from vna import open_vna

with open_vna() as vna:
    sweep = vna.sweep(800e6, 900e6, 201)
    print(min(sweep.swr()))
```

**AI assistants** can run sweeps, read them, tune and calibrate through the included MCP server: **Settings › Integrations** adds it to Claude Code, Codex, Claude Desktop, Cursor or VS Code in one click. The app also serves a **local JSON API** on `127.0.0.1:53006`.

## Documentation

- [VMAT VNA in detail](docs/guide.md): every feature, keyboard shortcuts, the command line, the MCP tools and the API endpoints
- [The open firmware](firmware/README.md): what each image does, building it, and the [comparison with the stock firmware](firmware/bench/2026-12-12-compare/README.md)
- [The F V2's board](docs/firmware-hardware.md) (receiver, synthesizers, display, storage and the bench results) and [the study](docs/firmware-study.md) (the recovery path and the pin map)
- [The H's open firmware](docs/h-firmware.md): the board, the receiver, the shell, the screen and the bench session
- [The device protocol](docs/device-protocol.md) of both analysers, as measured
