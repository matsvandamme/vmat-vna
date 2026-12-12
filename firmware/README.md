# Open firmware for the NanoVNA-F V2

A new firmware for SYSJOINT's NanoVNA-F V2, written from the documented hardware facts in [docs/firmware-study.md](../docs/firmware-study.md) and [docs/firmware-hardware.md](../docs/firmware-hardware.md). No SYSJOINT code is in it. Images 1 and 2 ran on the analyser on 2026-12-11 ([docs/firmware-bench.md](../docs/firmware-bench.md) is the checklist, with what was found; the measurements are in `bench/`); images 3 and 4 ran on it the same afternoon and evening. [docs/firmware-plan.md](../docs/firmware-plan.md) is the plan.

It is installed the way SYSJOINT's updates are: copied as `update.bin` onto the drive the analyser shows in update mode. Its bootloader (Bootloader V2.0) stays as it is and is never written, so the stock firmware can always be put back the same way.

## The images so far

| | What it does | Size |
|---|---|---|
| **Image 1** | The display: a screen of text with the firmware version, the panel's ID bytes, the MCU's ID and unique ID, the clock source, a seconds counter and the USB state. A USB serial port with the stock identity and the stock shell framing, answering `help`, `version`, `info`, `SN`, `LCD_ID`, `resolution`, `pwm`, `sweep` and `cal` (both accepted, nothing measured), and `lcd` to look at the display bus and panel by hand. A heartbeat on PA8. No measuring. | about 17 KB |
| **Image 2** | Image 1 plus the receiver: both ADF4350s and the Si5351, the four receiver switch states, the gain steps, ADC1 at 300 kS/s into a DMA ring, the 12 kHz Hann-windowed detector. `scan` prints **raw** S11 = A1/A2 − A3/A2 and S21 = A4/A2 in the stock format (frequency, S11, S21, six decimals); `ratios {Hz}` prints every receiver state as a ratio; `gains` measures the four gain steps; `vbat`, `frequencies`, `data 0` and `1` (the last scan), and `ifsign` for the detector's direction. No calibration. | about 35 KB |
| **Image 3** | Image 2 plus the stock shell's sweep and calibration: `scan` with the stock output masks and **bit 16 for raw readings** whatever the calibration; `data 0` to `6` as the stock firmware has them (the last scan; the raw readings of open, short, load, through and isolation, resampled to the current sweep); `cal open|short|load|thru|isoln|done|reset|on|off`, where each step **measures its standard** over the current sweep (the stock firmware copies the last scan) and `cal done` works out the three-term correction for S11 and an enhanced-response correction for S21, or says why it can't (missing standards, or standards that read alike). Corrected readings outside the calibrated range are zeros, and a change of range switches the correction back on, as in the stock firmware, which VMAT VNA and `vna.py` rely on. A Ctrl-C (`0x03`) during `scan` stops it between points (from 0.4.1, in images 2 to 4): the points so far, then `scan: stopped`. From 0.4.2 a calibration step stops the same way (`cal: stopped`, the standard not taken). `avg [1-16]` measures each point that many times and averages the raw readings (as the stock firmware averages its ratios), for `scan` and for the calibration steps; each step multiplies a sweep's time, about 8.5 ms a measurement with S21. The calibration lives in RAM: `save` and `recall` say there is no storage, and it is gone at power-off. Up to 301 points. | about 38 KB |
| **Image 4** | Image 3 plus **seven save slots in internal flash**, at the stock firmware's slot addresses (slot *n* at `0x08048800` + *n* × 30 KB), using only the pages a calibration needs: `save {0-6}` and `recall {0-6}` as in the stock firmware (nothing printed when they work; an empty slot changes nothing), slot 0 loaded at start-up. A slot holds the raw readings of the standards with a CRC-32; it starts with its own magic number, so the stock firmware reads it as empty and this firmware reads a stock slot as empty. A save writes the first page last, so one cut short leaves an empty slot, not half a calibration. `flash test` exercises the last page of flash (outside every slot); `info` adds the chip's IDCODE and flash size. Saving into a slot replaces the stock calibration that was there; slots not saved into keep theirs. | about 40 KB |
| **Image 5** | Image 4 plus **the sweep on the analyser's own screen**: after each whole `scan` (one that was stopped is not shown), |S11| in dB (0 to −40) and the SWR (1 to 5) as two plots, the range and point count, whether the readings are corrected or raw, a marker on the point of lowest SWR and a line with its frequency, SWR and impedance. Each of the two plots can show any of seven formats (Display, Top plot or Bottom plot in the menu, or `traces [top] [bottom]` from the shell): |S11| dB, SWR, S11 phase, R, X, |S21| dB and S21 phase, each in its own colour; |S11| dB, SWR and the phases have fixed scales, R, X and |S21| dB scale themselves in steps of 1, 2 or 5 (at least 20 dB, 20 ohm or 40 ohm top to bottom). The analyser's own sweep measures S21 when a plot shows it. **Markers**: four, each staying at a frequency or following the lowest SWR, the highest or the lowest |S21|; marker 1 follows the lowest SWR to begin with. A tap on a plot or on the Smith chart puts the active marker there (on the chart, at the point drawn nearest the tap); a tap anywhere else opens the menu, whose Markers page switches markers on, chooses the active one, sets it **exactly on a frequency typed on the keypad** (Frequency; between two points it reads between them, interpolated), and under More makes it follow something, step a point either way, or go off. The readout (and the Smith view's panel) describes the active marker, with |S21| when a plot shows it. `marker [1-4] [on|off|swr|peak|dip|{index}|freq {Hz}|value]` from the shell; without words it lists the markers that are on as "n index frequency"; `value` prints the frequency and the reflection at the marker. The stock firmware's `trace` works on the two plots (trace 0 the upper, 1 the lower: logmag and phase on channel 0 or 1, swr, smith; what this firmware doesn't show is answered as such), and `cwfreq {Hz}` sweeps one frequency. While a host is connected, the analyser's own sweep measures S21 too, so `data 1` after it holds S21. **Electrical delay** (Display, Delay: a keypad in ns or ps with a sign; or `edelay {ps}`) turns the screen's S11 and S21 by 2 pi f t to take out a cable, as the stock firmware's edelay; `scan` and `data` keep answering as measured, since VMAT VNA applies its own port extension. **Settings** (Display, Keep settings; or `saveconfig`): the view, both plots' formats, averaging, the receiver's settling time (`settle`, 500 us by default) and the delay are kept with the touch calibration in the settings page, written only when asked, and loaded at power-on; a page written by an earlier image 5 still gives its touch calibration. Or, as the second view, on a Smith chart (resistance and reactance circles) with the point of lowest SWR marked and read out beside it: frequency, SWR, return loss, R, X and the inductance or capacitance that X is at that frequency. The **middle button** steps through the views, as does `view [sweep|smith]`. **On its own**: when no host has sent a byte for 5 s (or none is connected), the analyser sweeps its own range by itself, point by point between commands, S11 only (so `data 1` holds zeros after it), corrected when its calibration is on; it starts again whenever the range, points, averaging or calibration change or the host scans. `pause` and `resume` as in the stock firmware. **Touch**: the XPT2046 on PB3/PB4/PB5, chip select PD6, pen on PB6, driven by hand; the first tap on an uncalibrated screen (or `touch cal`) puts up four crosses to tap, the fourth checking the first three's answer, and the calibration is kept in its own page at `0x0807D000` (after slot 6, inside the flash window, through the one writer). Once calibrated, a tap opens **the menu**, a panel of buttons on the right: Range (start, stop, centre and span, each typed on a keypad with its unit key: GHz, MHz, kHz or Hz), Points (51, 101, 201, 301), View, Average (1 to 16), Calibrate, Pause or Run, Close; the current choice is shown. **Calibrate** takes open, short, load and through (and isolation, under More) one at a time: a page says what to connect and over which range, Measure shows the progress and can be stopped (a stopped standard isn't taken), one point a turn of the main loop so the shell keeps answering; Done works the calibration out or says why not; More also has correction on or off, Reset, and Save and Load, which show the seven slots with what each holds (its range, empty, the stock firmware's, damaged) and ask before replacing one that holds a calibration. A tap beside the panel closes it, as does half a minute untouched. While touched, the status line shows the raw reading. `touch` prints the calibration and the last touch. A status line below it (USB, calibration, averaging, how long the drawing took). Drawn a column at a time, without a frame buffer. `capture` sends the screen as the stock firmware does (read back from the panel: two words a pixel, RGB 888). A sweep the app takes in parts (more than 201 points) is shown whole: a scan that starts one step after the last one ended, with the same step, is taken as its next part (up to 1601 points). | about 46 KB |

Images 1 to 3 contain no code that writes internal flash; image 4 has exactly one function that does, `flash_write_page` in `src/target/flash.c`, which refuses every page outside `0x08048800`–`0x0807FFFF` before it unlocks anything (so the bootloader, the firmware and the stock settings page with the touch calibration can't be reached) and only writes on a chip it knows: one reporting 512 KB of flash, or the 1 MB part (IDCODE `0x70050344`) this unit turned out to have. No image writes the option bytes or the SPI flash; the build refuses one that could (below). All leave the SPI flash, the touch controller and the SPI2 companion chip deselected and untouched.

`vna.py` works with all three: `vna.py id` on image 1, `status` and raw `sweep` on image 2, and on image 3 also the analyser's own calibration (`vna.py cal device`), which VMAT VNA makes from its Calibrate tool ("In the analyser") as with the stock firmware. A slot can't be chosen: image 3 refuses `save`, and the app and `vna.py` say so.

## Building

```sh
make          # the images: build/firmware/image1/update.bin to image4/, with .sha256 files
./test.sh     # the host tests, then the images and their checks, then the QEMU smoke test
```

Needs the Arm GNU toolchain (with newlib). The Makefile uses `~/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin` if it is there, else `arm-none-eabi-gcc` from `PATH`. The toolchain on the development Mac is Arm's 16.2.Rel1 tarball for Apple silicon, unpacked there (Homebrew's `arm-none-eabi-gcc` formula has no C library, and the cask is an installer that needs an administrator password). [libopencm3](https://github.com/libopencm3/libopencm3) (LGPL-3.0-or-later) is fetched and built by `tools/fetch-libopencm3.sh` at a pinned commit into `third_party/`, which git ignores.

The images are reproducible: their build date is the last commit's, so the same commit gives the same `update.bin` and the same sha256.

### What the build refuses

`tools/check_image.py` runs on every image, and `make` deletes an image that fails it:

- the initial stack pointer outside 0x20000000–0x2000FFFF;
- a reset vector that isn't Thumb or isn't inside the image as loaded at 0x08010000;
- an image of 229 376 bytes or more (it would reach the stock settings and calibration slots at 0x08048000);
- the option-byte keys 0x08192A3B and 0x4C5D6E7F, or the address of their register, anywhere in it at any alignment;
- the flash unlock keys 0x45670123 and 0xCDEF89AB, or the address of their register, anywhere outside the function `flash_write_page` (and anywhere at all in an image without it);
- any other linked symbol that programs, erases or unlocks flash.

A compiler may build a constant from another one (it makes the second key from the first) or reach a register as the controller's base plus an offset, which no scan of the image's bytes can see. So `tools/check_sources.py` checks the sources too: only `src/target/flash.c` may contain the flash keys or name the flash controller's key, control, status or address registers, and no file may contain the option-byte keys. `tests/test_check_image.py` and `tests/test_check_sources.py` make sure each refuses what it should.

## Tests

`./test.sh`, on the Mac, without the analyser:

| Test | What it checks |
|---|---|
| `test_units` | ADF4350 register words for 868 MHz, its LO, 2.6 GHz, 1.5 GHz, 500 MHz and 140 MHz against values worked out from the stock firmware's facts; over 135 MHz – 3 GHz the VCO stays in range and the LO is exactly 12 kHz above. The detector: DC drops out exactly, a tone's amplitude and phase come out right for both rotation directions, ratios between two tones, a block that wraps round the ring. Number formatting. Sweep frequencies. |
| `si5351` | The Si5351 register writes for 22 frequencies from 10 kHz to 135 MHz against an independent Python reference (AN619), and every plan decoded back: stimulus and LO within 2 Hz, the IF within 2 Hz of 12 kHz, PLLs 600–900 MHz, dividers in their legal ranges. |
| `hann_vs_stock` | The detector window against the stock firmware's table (read only from the git-ignored vendor folder; skipped without it): same length, same two IF cycles, peak within 5 %, shapes within 0.063 of the peak (ours is a plain periodic Hann; the stock one is a little different). |
| `check_sources`, `test_check_sources` | The flash keys and registers appear only in `src/target/flash.c`; the check refuses them in six other places it is shown. |
| `test_storage` | Image 4's flash window refuses the bootloader, the firmware, the settings page, partial pages, the option bytes and the end of flash; slots saved and recalled in a simulated flash bit for bit, only the slot's own pages written, a stock slot and an empty one read as empty, a damaged one refused with the calibration in use kept, a save cut off half-way leaving an empty slot, and the largest calibration (301 points, five standards) fitting its slot. |
| `cal_vs_vnacal` | The calibration maths (`src/common/calibration.c`) against the project's `vnacal.py` on 2 000 random analysers and devices: the same corrected S11 and S21 to 1e-15, and the same refusal of standards that read alike. |
| `test_shell` | The firmware's own shell code on a pseudo-terminal, with a simulated receiver: echo, CR LF, the `ch> ` prompt, the `scan` line format with its trailing space, the point limits, usage messages; then `vna.py`'s driver against it, for each image. For image 3 the simulated analyser gets known error terms and the open, short, load and through are swapped in by a host-only `dut` command: a calibration made with `vna.py`'s own steps takes the error terms out again (to 1e-4 on the calibration's points, 2e-3 between them), `cal off`/`on`, the raw mask bit, a change of range, zeros outside the range, the data arrays, the refusals, and averaging (each point measured exactly *n* times, the calibration steps too, and with simulated noise sixteen measurements scattering about a quarter as much as one). |
| `app_vs_image3`, `app_vs_image4` | VMAT VNA's own device code (`Sources/Device.swift` and `Serial.swift`, unchanged) against image 3's and image 4's shells: the calibration "in the analyser" made the way the app makes it, then corrected, raw and out-of-range sweeps; `save` refused by image 3, and kept and recalled by image 4. |
| `images`, `test_check_image` | The four images build and pass the checks above; the checks refuse fourteen kinds of bad image and pass image 4's writer. |
| `qemu_smoke` | Each image boots in QEMU (an STM32F2 board: Cortex-M3, flash at 0x08000000) behind a stand-in for the bootloader's hand-over, reaches `main`, points the vector table at 0x08010000 and gets through the clock and tick set-up without a fault. It says nothing about the display, USB or receiver, whose registers that chip doesn't have. |

## Layout

```
ld/nanovna-f-v2.ld      linked at 0x08010000, 224 KB; RAM 64 KB; stack 8 bytes under the top
src/common/             portable C, also compiled on the Mac for the tests
  out.c shell.c         output without printf; the shell with the stock framing
  commands.c            the commands of each image (IMAGE=1, 2 or 3)
  sweep.c               the sweep, the data arrays, the calibration kept in RAM
  calibration.c         the error-term maths (the same as vnacal.py)
  storage.c             image 4: the slot format, save and recall
  flash_window.h        image 4: the only pages that may be written
  adf4350.c si5351.c    synthesizer settings (what to write, not how)
  detector.c            the Hann tables and the block correlation
  engine.h              what the commands ask of the hardware
  font8x8.c             public-domain 8 x 8 font (font8x8 by Daniel Hepper)
src/target/             the analyser
  board.c               hand-over, clocks, tick
  lcd.c                 FSMC, NT35510 init, text, backlight
  usb_cdc.c             USB serial port
  receiver.c            images 2 to 4: synthesizers, switches, ADC, detector clock
  flash.c               image 4: the one function that writes internal flash
tests/                  host tests, the app's device code against image 3, the QEMU smoke test
bench/                  measurements from the analyser, by date
tools/                  libopencm3 fetch, image and source checks
```

## The USB identity: a choice to make before publishing

To be found by VMAT VNA and `vna.py` without changes, the images give the stock USB identity: vendor ID 0x0483, product ID 0x5740 (ST's generic serial-port IDs) and the strings `SYSJOINT` / `NanoVnaPro Virtual ComPort` / `00000000001A`. Built as is, this firmware therefore says it is made by SYSJOINT. That is fine on your own bench; for a published firmware it should probably say who did make it. `make USB_VENDOR="VMAT"` builds it with another vendor string, and then the Mac software must also accept that name.

## Licence

GPL-3.0-or-later ([LICENSE](LICENSE)). libopencm3, which is linked in, is LGPL-3.0-or-later. The font is in the public domain.
