# NanoVNA-F V2 serial protocol, as measured

(The NanoVNA-H's, which differs, is [at the end](#the-nanovna-h-as-measured), with [DiSlord's firmware for it](#dislords-firmware-on-the-nanovna-h) after it.)

Measured on 2026-12-10 on one SYSJOINT NanoVNA-F V2 with stock firmware 0.6.0 (build `Jun 18 2025 - 13:48:38 CST`). Where the vendor's guide and the device disagree, this file records what the device did.

## Link

- USB CDC, full speed. Product `NanoVnaPro Virtual ComPort`, vendor `SYSJOINT`, VID `0x0483`, PID `0x5740`.
- Text shell. Commands end with `\r`. The device echoes the command, sends the reply with `\r\n` line ends, then the prompt `ch> ` with no line end.
- The baud rate is ignored.

## Identity

| Command | Reply |
|---|---|
| `version` | `0.6.0` |
| `info` | `Model: NanoVNA-F_V2`, `Frequency: 50k ~ 3GHz`, `Build time: …` |
| `SN` | 16 hex digits |
| `resolution` | `800,480` |
| `LCD_ID` | `008000` |
| `vbat` | `3730 mV` |

## Sweeps

- `sweep` without arguments replies `start stop points` in Hz, e.g. `700000000 1000000000 101`.
- `frequencies` lists the current sweep, one frequency in Hz per line.
- `scan {start} {stop} [points] [outmask]` runs one sweep and prints one line per point.
  - `outmask` bits: `1` frequency, `2` S11 as `re im`, `4` S21 as `re im`. `7` gives `freq s11re s11im s21re s21im`. Each line ends with a space.
  - Without `outmask`, or with only bit `8`, nothing is printed; read the result with `data`.
  - Bit `8` had no visible effect on the values.
- Points must be 11 to 301. Outside that the reply is `sweep points exceeds range 11 -201` (the message says 201; 301 is accepted).
- `scan` leaves the device's own sweep range and point count changed to what was scanned.
- `start == stop` is accepted and gives repeated readings at one frequency.
- A scan can't be stopped on the stock firmware: it reads nothing until the scan is done. The open firmware from 0.4.1 stops a scan when a Ctrl-C (`0x03`) arrives: it prints the points measured so far, then `scan: stopped` and the prompt. At the prompt, or inside a line, a Ctrl-C is ignored, so one that arrives just after a scan ended does no harm. VMAT VNA sends it when Stop is pressed during a sweep (open firmware 0.4.1 or later only). From 0.4.2 a calibration step (`cal open` and the others) stops the same way, answering `cal: stopped`; that standard is then not taken, and the ones before it stay. VMAT VNA sends it when a measurement is cancelled, and `vna.py` on Ctrl-C, after which it reads up to the prompt.
- Open firmware image 5 sweeps by itself after 5 s without a byte from the host, a point at a time between commands, as the stock firmware sweeps continuously; a command waits at most one point (about 13 ms, 0.14 s at `avg 16`). `pause` stops that.

### Timing

| Sweep | Points | Time |
|---|---|---|
| 700 MHz – 1 GHz | 11 | 0.18 s |
| 700 MHz – 1 GHz | 101 | 1.56 s |
| 700 MHz – 1 GHz | 201 | 3.1 s |
| 700 MHz – 1 GHz | 301 | 7.6 s |
| 50 kHz – 100 MHz | 101 | 1.97 s |
| 100 – 200 MHz | 101 | 1.89 s |
| 2 – 3 GHz | 101 | 1.48 s |
| 868 MHz, single frequency, first scan after a range change | 11 | 0.46 s |
| 868 MHz, single frequency, repeated | 11 | 0.18 s |

About 15 ms per point up to 201 points, slightly slower below 200 MHz. 301 points costs about 25 ms per point, so two 151-point or three 101-point scans are faster than one 301-point scan.

Measured again on 2026-12-11, per point, device-corrected scans:

| Range | 51 | 101 | 151 | 201 |
|---|---|---|---|---|
| 858 – 878 MHz | 19.5 ms | 15.4 | 15.3 | 15.1 |
| 2240 – 2260 MHz | 17.3 | 13.6 | **23.3** | 13.3 |
| 118 – 138 MHz | 22.3 | 18.6 | 18.5 | 18.5 |
| 400 – 500 MHz | 29.7 | 15.8 | **25.2** | **25.0** |
| 1 – 2 GHz | 17.5 | 13.6 | 13.4 | 13.4 |
| 50 kHz – 3 GHz | 27.8 | 14.3 | 14.1 | 14.0 |
| 700 MHz – 1 GHz | 28.8 | 15.4 | 15.2 | 15.4 |

Over 700 MHz – 1 GHz: 202, 205, 220 and 240 points run at 15 ms a point, 210, 230, 250, 275, 290 and 301 at 25 ms. So the slow case is not the point count itself but some combination of range and step that was not worked out; 51-point scans carry about 0.3 s of fixed overhead.

A raw sweep of 1001 points over 50 kHz – 3 GHz, stitched from five scans by `vna.py`, took 19.4 s (19 ms per point including the `sweep` and `cal off` before each scan). The frequency steps were uniform and the readings showed no step at the joins.

## Data arrays

`data [n]` prints `re im` per point for the current sweep. `data 7` and above reply `usage: data [array]`.

| n | Content | Seen |
|---|---|---|
| 0 | S11, as measured and corrected | magnitude near 1 with port 1 open |
| 1 | S21, as measured and corrected | noise, see calibration |
| 2 | raw reading of the open | established, see below |
| 3 | raw reading of the short | established |
| 4 | raw reading of the load | established |
| 5 | all zero | consistent with through, not calibrated on this unit |
| 6 | about 0.0001 | consistent with isolation |

The calibration arrays come back resampled to the current sweep's points.

Arrays 2 to 4 hold the raw readings of the standards, not derived error terms. Check: a raw sweep corrected by `vnacal` with open = `data 2`, short = `data 3`, load = `data 4` (ideal standards) matches the device's own corrected S11 to within 0.012 over 700 MHz – 1 GHz, which is also how much two of the device's corrected sweeps differ from each other. Every other assignment, and reading them as error terms, is off by 0.88 or more.

## Calibration behaviour

- `scan` and `data 0/1` always return data with the device's calibration applied. No raw output was found among `scan`, `data` and `frequencies`.
- The unit under test held an open/short/load calibration for 700 MHz – 1 GHz, unsaved (status line `O S L c*`), no through.
- Below the calibrated range the calibration arrays repeat the first calibrated point.
- Above the calibrated range the calibration arrays are zero and **every S11 and S21 value comes back as exactly `0.000000`**. A sweep that returns only zeros means "outside the device's calibration", not "no signal".
- `cal` without arguments lists what has been measured, e.g. `load open short cal'ed`. It reads the same whether the correction is on or off.
- `cal off` switches the correction off without discarding it. `scan` then returns raw values over the whole band, including 2 – 3 GHz. `cal on` switches it back on and the corrected readings return unchanged.
- **Any change of sweep range or point count switches the correction back on.** To get raw data for a new range: `sweep {start} {stop} {points}`, then `cal off`, then `scan` with the same start, stop and points. Repeating a `scan` with identical arguments stays raw.
- Raw readings with port 1 open: S11 magnitude about 1 at 700 MHz – 1 GHz, rising to about 1.7 near 3 GHz. Raw S21 with nothing connected is about 0.00005 at 700 MHz – 1 GHz and up to about 0.005 near 3 GHz.
- The command list (`help`): `cal [load|open|short|thru|done|reset|on|off]`, `save {id}`, `recall {id}`. There is no isolation step.

### Making the device's own calibration (measured 2026-12-11)

- `cal reset` empties the list: `cal` then prints nothing, and `scan` returns raw readings.
- `cal open`, `cal short`, `cal load` and `cal thru` **measure nothing**. Each returns at once and copies the readings of the last sweep into its array: after a `scan` with the standard on the port, `data 2` (open), `data 3` (short), `data 4` (load) equal that scan's S11 exactly, and `data 5` (through) its S21. `cal` then lists what has been taken, e.g. `open short cal'ed`. So over the shell the order is: put the standard on, `scan` the calibration's range, then the step.
- `data 6` (isolation) held S21 of the open port without a step of its own; which step fills it was not settled.
- `cal done` returns after 0.09 s and keeps the list. It sends the standards to the companion chip, which returns the error terms (firmware study). With three identical "standards" (the same open on the port for all three, as in this test) every corrected scan afterwards was exactly zero. Whether that is the firmware's answer to an unsolvable set or something else was not settled; it needs a real open, short and load.
- The calibration holds for the device's sweep range and point count at the time, at most 301 points.

### Save slots (measured 2026-12-11)

- Seven slots, `0` to `6`. `save {id}` takes 0.53 s. `recall {id}` loads the calibration and its sweep range and point count, in about 0.1 s.
- On this unit slot 0 held 100 – 200 MHz and slot 1 700 MHz – 1 GHz, both open/short/load, 101 points; slots 2 to 6 were empty. Slot 6 now holds a copy of slot 1, written to test `save`. The original slot 1 turned out to have been made about 2 ns (round trip) behind the port, as if through 20 cm of cable: a short on the port read rotated through it. On 2026-12-11 slot 1 was made again at the port (open, short, load and through, 101 points; the through reads 0 ± 0.05 dB through it); slot 6 still holds the old one. The same evening the owner fitted new SMA connectors on the ports, and slot 1 was made a third time for them (the through reads −0.07 to +0.05 dB through it). Slots 0 and 6 predate both and don't fit the port any more. On 2026-12-11, under the open firmware (image 4 0.4.0), slot 0 was overwritten with a copy of image 4's slot 2 (700 MHz – 1 GHz, open, short, load and through, for the new connectors), so image 4 starts calibrated; the calibration then in the analyser's RAM (858 – 878 MHz, open, short, load) was kept in slot 3. Both are in image 4's format: the stock firmware reads slots 0, 2 and 3 as empty, and its slot 1 is untouched.
- **Recalling an empty slot does nothing** and prints nothing: the live calibration and sweep stay as they were.
- `recall 7` and `save 7` print `usage: …` and do nothing. **`recall x` recalls slot 0**: a word that is not a number reads as 0. Software must check the slot number itself.
- There is no command that reads a slot without recalling it, and none that empties one (only `clearconfig`, which erases all settings).

## Screenshot

`capture` replies with the echoed command and a line end, then 800 × 480 pixels as 16-bit RGB565, little-endian, row by row (768 000 bytes), then `ch> `. It took 3.7 s. The pixel data can contain the bytes of the prompt, so read by length. The open firmware has `capture` from image 5, in the same framing; it reads the screen back from the panel (RGB 888, two words a pixel).

## Firmware update over USB (open firmware 0.5.1)

`update {size} {crc32 hex}`, size 1024 to 229 376 bytes, CRC-32 as zlib's. The analyser answers `ready` (or `update: why`), then takes the bytes in pieces of 256 and answers `ok` after each; the host sends the next piece only after that `ok`, because the analyser's receive buffer holds 512 bytes and drops the rest. The first piece is checked for a stack pointer in RAM and a reset vector inside the image before anything is written. After the last piece: `update: written; ...` or `update: why`, then the prompt. No byte for 3 s ends it. `restart` answers `restarting` and resets; the bootloader installs update.bin and deletes it, and the port comes back when the new firmware has started (time to be measured on the bench). A file named update.bin already on the drive is refused (it is installed at the next start).

## Not yet exercised

`reset`, `cwfreq`, `saveconfig`, `clearconfig`, `touchcal`, `touchtest`, `pause`, `resume`, `trace`, `marker`, `edelay`, `pwm`, `beep`, `lcd`. `sweep` with arguments sets the range and point count and prints nothing.

# The NanoVNA-H, as measured

Measured on 2026-12-13 on one NanoVNA-H (nanovna.com) with hugen79's firmware `v0.2.3-2-g8ac9166` (build `Oct 18 2019 - 16:10:54`), and read in that firmware's source ([hugen79/NanoVNA-H](https://github.com/hugen79/NanoVNA-H) at `8ac9166`: `main.c`, `flash.c`). Only commands that change nothing kept were sent to it: no `cal reset`, `cal done`, `save`, `recall`, `saveconfig`, `clearconfig`, `touchcal`, `reset`. What those do is from the source.

## Link and identity

- USB CDC, product `ChibiOS/RT Virtual COM Port`, vendor `STMicroelectronics`, VID `0x0483`, PID `0x5740`: ChibiOS's own name, which other ChibiOS boards share, so `info` confirms it. The same shell framing as the F V2: echo, `\r\n` line ends, `ch> `.
- `version`: `v0.2.3-2-g8ac9166`. `info`: `Kernel`, `Compiler`, `Architecture: ARMv6-M`, `Core Variant: Cortex-M0`, `Platform: STM32F072xB …`, `Board: NanoVNA-H`, `Build time: …` (a `Board` line, no `Model` line). No `SN` command. `vbat`: `3469 mV`.
- `help`: `help exit info threads version reset freq offset time dac saveconfig clearconfig data dump frequencies port stat gain power sample scan sweep test touchcal touchtest pause resume cal save recall trace marker edelay capture vbat transform threshold`.

## Sweeps

- 101 points (`sweep_points`), 50 kHz (`START_MIN`) to 1.5 GHz (`STOP_MAX`); above 300 MHz it measures on the synthesizer's harmonics, which shows as a small step in the readings there.
- `sweep` without arguments: `start stop 101`, or, for a range set by centre and span on the analyser, the centre and the span made negative: `888000000 -200000000 101` is 788 to 988 MHz (seen on 2026-12-13). `sweep {start} [stop]` sets the analyser's own range; a third number is ignored. A start or stop out of range is clamped, or the command does nothing (`sweep 10000 2700000000` left it unchanged).
- `scan {start} {stop} [points]`, 1 to 101 points: **pauses the analyser's own sweeping**, measures one scan and answers nothing. `points` above 101: `sweep points exceeds range`. Four arguments (the F V2's `outmask`): `usage: sweep {start(Hz)} {stop(Hz)} [points]`, and nothing happens. A scan doesn't change the analyser's own range: `sweep` still answers it afterwards. The frequencies are `start + i × (stop − start) / (points − 1)` in whole hertz, rounded down. No limit on the stop frequency is applied: the host has to keep to 1.5 GHz.
- Read back with `frequencies` (one per line), `data 0` (S11) and `data 1` (S21), `%f %f` per line; the arrays' unused tail is left out.
- `resume` sets the frequencies from the analyser's own range again and sweeps; `pause` stops it.
- **A scan can be cut short without a word.** The firmware breaks off a sweep when a touch or the jog switch asks for attention (`operation_requested`, checked after every point), and `scan` still answers as if it were done: only the first point is new, the rest of the arrays are the scan before. Seen on 2026-12-13 while standards were being fitted for a calibration in the analyser, with nobody touching the screen: the short read as the open had, its first point as almost nothing. Real readings never repeat to the ninth decimal, so the app and `vna.py` take a scan whose readings past the first point repeat the scan before again, up to four times, then say that something seems to press the screen or the switch.
- Timing: 0.8 to 0.9 s for a scan of 51 or 101 points; reading the three arrays back adds about 0.1 s. `capture` 0.9 s.

## Calibration

- `cal`: the words for the bits set, from `load open short thru isoln Es Er Et cal'ed`. `cal done` turns the open into `Es`, the short into `Er` and the through into `Et`; `load` stays; `cal'ed` means it is switched on. The one measured: `load Es Er cal'ed` (no through).
- `cal load|open|short|thru|isoln` copies the last measured arrays (all 101 points); `open` and `short` also switch the correction off. `cal reset` empties it, correction off. `cal on`/`off` switch it.
- **It follows a save slot.** With the correction on, every change of range (`sweep`, `scan`, `resume`) works the calibration out again from the slot saved or recalled last (`lastsaveid`, slot 0 at start-up), interpolating between its points and holding its end values beyond them. A calibration that isn't in a slot is replaced at the next change of range. So the app makes the H's own calibration over its 101 points and saves it to a slot before anything resumes.
- Outside the slot's range the end values are held: readings there are corrected with the wrong terms, not answered with zeros as on the F V2.
- Five slots, 0 to 4. `save {id}` writes the live calibration, the range and the frequencies; `recall {id}` pauses, loads, and sweeps again by itself. Out of range: `save {id}` / `recall {id}`.

## Screenshot

`capture`: the echo, then 320 × 240 RGB565 pixels **high byte first** (153 600 bytes), then `ch> `.

# DiSlord's firmware on the NanoVNA-H

Read in [DiSlord/NanoVNA-D](https://github.com/DiSlord/NanoVNA-D) at the v1.2.46 release (`main.c`, `data_storage.c`, `usbcfg.c`, `nanovna.h`), the firmware hugen79's later releases for the H are built from, and the tests' stand-in (`FakeD`) follows it. Then measured on 2026-12-13 on the H that ran hugen79's v0.2.3, after installing DiSlord's `NanoVNA.H.v1.2.46.bin` over DFU: what follows held.

## Link and identity

- USB CDC, manufacturer `nanovna.com`, product `NanoVNA-H` (the H4's build: `NanoVNA-H4`), VID `0x0483`, PID `0x5740`, the chip's unique ID as serial number.
- `version`: `1.2.46`. `info`: `Board: NanoVNA` (the H4's: `NanoVNA-H 4`), DiSlord's copyright and links, `Version: 1.2.46 [p:101, IF:12k, ADC:192k, Lcd:320x240]` (the H4's: `p:401`, `Lcd:480x320`), `Build Time: …`. That bracketed version line is what tells it from hugen79's 2019 firmware, which has none. It appeared in September 2020 (1.0.38), just after the mask bit for a raw scan; an older DiSlord build (its `info` names DiSlord, its version line reads `[101p, …]`) is refused, so it is never driven as hugen79's.
- `vbat`: `%d mV`.

## Sweeps

- 101 points at most on the H (`SWEEP_POINTS_MAX`; 401 on the H4). Frequencies from 600 Hz to 2.7 GHz are accepted; the app keeps to the H's 50 kHz to 1.5 GHz.
- `scan start stop [points] [mask]`: the mask asks for the frequency (1), S11 (2) and S21 (4), and leaves out the correction (8), the electrical delay (16) and the S21 offset (32); `scan_bin` sends the same as binary. With a mask it prints one line a point, `freq re im re im `. The app sends 55 for a corrected scan and 63 for a raw one, so nothing set on the analyser bends the readings, and its correction is never switched off.
- A scan **makes its point count the analyser's own** (`sweep_points`) and pauses it; `resume` restores the analyser's own range but keeps that count. So the app sends `sweep 0 0 points` with the analyser's own count before `resume`: `sweep` skips zeros, and a start or stop sent would also switch its screen from centre and span to start and stop. Only after a calibration step moved its range are the start and stop sent too.
- `%f` prints nine decimals, with a decimal comma when the analyser is set to show one.
- Refusals: `usage: scan …`, `frequency range is invalid`, `sweep points exceeds range 101`.

- The mask bits for the electrical delay (from July 2021) and the S21 offset (from July 2022) are ignored by older builds.

## Calibration

- `cal`: the same words as hugen79's. `cal load|open|short|thru|isoln` **measures the standard itself** over the analyser's own sweep (at 100 Hz bandwidth or more); a step on a different range or point count first empties what was taken. So the app sets the analyser's own sweep to the range it just scanned before each step.
- The calibration stays in memory whatever the range: other ranges are interpolated from it, holding its end values beyond it (no zeros, as on hugen79's). Nothing is worked out again from a slot.
- Five slots, 0 to 4. `save n` keeps the analyser's settings, range and calibration; `recall n` loads them, and answers `Err, default load` for an empty slot, loading nothing.
- `reset dfu` restarts into the chip's own DFU bootloader, for a firmware update.

## Screenshot

`capture`: 320 × 240 RGB565, high byte first, as hugen79's. `capture 1` sends a palette and run-length rows instead.

## Measured on one H (2026-12-13)

- **Installing it:** the H's menu, CONFIG › DFU › RESET AND ENTER DFU (or the jog switch held in while switching on), puts it in the chip's ROM bootloader: `0483:df11`, "Internal Flash /0x08000000/064*0002Kg", 128 KB, so an STM32F072 and an H, not an H4. `dfu-util -a 0 -s 0x08000000:131072 -U` read the old firmware and its slots back (twice, identical); `dfu-util -a 0 -s 0x08000000:leave -D NanoVNA.H.v1.2.46.bin` installed it, and it started by itself. It started uncalibrated, on 50 kHz to 900 MHz.
- **Identity** as read from the source: `Board: NanoVNA`, the bracketed version line, `Platform: STM32F072xB`. `vbat` 4395 mV on USB.
- **Speed:** a 101-point `scan` with its mask in 0.6 s (hugen79's: about 1 s with the read-back); 401 points from 50 kHz to 1.5 GHz in 1.7 s (hugen79's: 4.2 s). The analyser's own sweep was back to its range and 101 points after `sweep 0 0 101` and `resume`.
- **Raw readings differ from hugen79's:** the same load read 0.03 to 0.09 raw from 400 MHz to 1 GHz, against 0.014 to 0.018 on hugen79's. So a calibration set measured with one firmware doesn't fit the other.
- **Its own calibration from the app** (400 MHz to 1 GHz, 101 points, open, short, load and through, each step 2 to 3 s), kept in slot 0: then a load read 50.3 Ω at 868 MHz with a median return loss of 50 dB, and the through 0 ± 0.14 dB and ± 0.7°. After `recall 0` it kept sweeping by itself; let go, it was on the calibration's range with `load Es Er Et cal'ed`.
- `capture` gave the screen in the right colours.

# The open firmware for the NanoVNA-H

This project's own firmware for the H (`firmware/src/h`, [h-firmware.md](h-firmware.md)), from 2026-12-14; written and tested on the Mac against a simulated H, **not yet run on one**. Its shell, as software sees it:

- USB CDC, manufacturer `VMAT`, product `NanoVNA-H VMAT open firmware`, VID `0x0483`, PID `0x5740`, the chip's unique ID as serial number. `SN` answers the same ID.
- `version`: `open-h-0.1.0-i3` (the image last). `info`: `Board: NanoVNA-H`, `Firmware:`, `Version:` with no bracket (so not DiSlord's), build time, licence, `Reset:`, `Last run:` (how the run before ended, after a fault or a stall), `MCU:` and from image 2 `Chips:` (which of the Si5351, the codec and the I2S clock answer). `vbat`: `%d mV`.
- `scan start stop [points] [mask]`: 101 points at most, 50 kHz to 1.5 GHz. With a mask as DiSlord's (1 frequency, 2 S11, 4 S21, 8 raw; 16 and 32 taken and ignored), one line a point at once; without, silent as hugen79's, read back by `frequencies` and `data 0|1`. A Ctrl-C stops it. **A scan doesn't change the analyser's own sweep**, so `resume` changes nothing and nothing has to be put back.
- `sweep [start] [stop] [points]`: zeros leave a value as it is.
- `cal`: the words measured (`load open short thru isoln`) and `cal'ed` when applied, or `none`. `cal load|open|short|thru|isoln` measures the standard itself over the analyser's own sweep; `cal done` works it out; `cal on|off|reset`. It stays in RAM until switched off; outside its range a corrected reading is zero. From image 4, `save n` keeps it (terms, range, on or off) in slot 0 to 4 of the flash and `recall n` brings it back with its range as the analyser's own sweep; `recall: the slot is empty` loads nothing, `recall: the slot is damaged or from another version` leaves the calibration in use. `save` with nothing worked out: `save: no calibration to keep (cal done first)`.
- A refusal starts with the command and a colon, as the F V2's open firmware: `cal done: the calibration needs open, short and load`, `scan: the receiver didn't answer`; a malformed command gives `usage: …`.
- `reset dfu` restarts into the chip's ROM loader, as hugen79's and DiSlord's; so do the jog switch held at power-on and a fourth start in a row that doesn't run for 10 s.
- `capture`: 320 × 240 RGB565, high byte first, as hugen79's.
- vna.py and VMAT VNA take it as a third H firmware, raw family `open`.
