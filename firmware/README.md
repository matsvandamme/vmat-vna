# Open firmware for the NanoVNA-F V2

A new firmware for SYSJOINT's NanoVNA-F V2, written from the documented hardware facts in [docs/firmware-study.md](../docs/firmware-study.md) and [docs/firmware-hardware.md](../docs/firmware-hardware.md). No SYSJOINT code is in it. **None of it has run on the analyser yet**: [docs/firmware-bench.md](../docs/firmware-bench.md) is the checklist for the first time, and [docs/firmware-plan.md](../docs/firmware-plan.md) is the plan after that.

It is installed the way SYSJOINT's updates are: copied as `update.bin` onto the drive the analyser shows in update mode. Its bootloader (Bootloader V2.0) stays as it is and is never written, so the stock firmware can always be put back the same way.

## The two images so far

| | What it does | Size |
|---|---|---|
| **Image 1** | The display: a screen of text with the firmware version, the panel's ID bytes, the MCU's ID and unique ID, the clock source, a seconds counter and the USB state. A USB serial port with the stock identity and the stock shell framing, answering `help`, `version`, `info`, `SN`, `LCD_ID`, `resolution`, `pwm`, `sweep` and `cal` (both accepted, nothing measured). A heartbeat on PA8. No measuring. | about 16 KB |
| **Image 2** | Image 1 plus the receiver: both ADF4350s and the Si5351, the four receiver switch states, the gain steps, ADC1 at 300 kS/s into a DMA ring, the 12 kHz Hann-windowed detector. `scan` prints **raw** S11 = A1/A2 − A3/A2 and S21 = A4/A2 in the stock format (frequency, S11, S21, six decimals); `ratios {Hz}` prints every receiver state as a ratio; `gains` measures the four gain steps; `vbat`, `frequencies`, and `ifsign` for the detector's direction. No calibration, and no data arrays (each point is printed as it is measured). | about 31 KB |

Neither image contains code that writes internal flash, the option bytes or the SPI flash; the build refuses one that does (below). Both leave the SPI flash, the touch controller and the SPI2 companion chip deselected and untouched.

`vna.py` works with both: `vna.py id` on image 1, and `status`, `sweep` (raw readings) on image 2.

## Building

```sh
make          # both images: build/firmware/image1/update.bin and image2/update.bin, with .sha256 files
./test.sh     # the host tests, then the images and their checks, then the QEMU smoke test
```

Needs the Arm GNU toolchain (with newlib). The Makefile uses `~/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin` if it is there, else `arm-none-eabi-gcc` from `PATH`. The toolchain on the development Mac is Arm's 16.2.Rel1 tarball for Apple silicon, unpacked there (Homebrew's `arm-none-eabi-gcc` formula has no C library, and the cask is an installer that needs an administrator password). [libopencm3](https://github.com/libopencm3/libopencm3) (LGPL-3.0-or-later) is fetched and built by `tools/fetch-libopencm3.sh` at a pinned commit into `third_party/`, which git ignores.

The images are reproducible: their build date is the last commit's, so the same commit gives the same `update.bin` and the same sha256.

### What the build refuses

`tools/check_image.py` runs on every image, and `make` deletes an image that fails it:

- the initial stack pointer outside 0x20000000–0x2000FFFF;
- a reset vector that isn't Thumb or isn't inside the image as loaded at 0x08010000;
- an image of 229 376 bytes or more (it would reach the stock settings and calibration slots at 0x08048000);
- the flash unlock keys 0x45670123 and 0xCDEF89AB, or the option-byte keys 0x08192A3B and 0x4C5D6E7F, anywhere in it at any alignment; without them the flash can't be unlocked, so the bootloader can't be overwritten;
- the addresses of the flash key registers as words, and any linked symbol that programs, erases or unlocks flash.

`tests/test_check_image.py` makes sure it refuses each of those.

## Tests

`./test.sh`, on the Mac, without the analyser:

| Test | What it checks |
|---|---|
| `test_units` | ADF4350 register words for 868 MHz, its LO, 2.6 GHz, 1.5 GHz, 500 MHz and 140 MHz against values worked out from the stock firmware's facts; over 135 MHz – 3 GHz the VCO stays in range and the LO is exactly 12 kHz above. The detector: DC drops out exactly, a tone's amplitude and phase come out right for both rotation directions, ratios between two tones, a block that wraps round the ring. Number formatting. Sweep frequencies. |
| `si5351` | The Si5351 register writes for 22 frequencies from 10 kHz to 135 MHz against an independent Python reference (AN619), and every plan decoded back: stimulus and LO within 2 Hz, the IF within 2 Hz of 12 kHz, PLLs 600–900 MHz, dividers in their legal ranges. |
| `hann_vs_stock` | The detector window against the stock firmware's table (read only from the git-ignored vendor folder; skipped without it): same length, same two IF cycles, peak within 5 %, shapes within 0.063 of the peak (ours is a plain periodic Hann; the stock one is a little different). |
| `test_shell` | The firmware's own shell code on a pseudo-terminal, with a simulated receiver: echo, CR LF, the `ch> ` prompt, the `scan` line format with its trailing space, the point limits, usage messages; then `vna.py`'s driver against it, for both images. |
| `images`, `test_check_image` | Both images build and pass the checks above; the checks refuse ten kinds of bad image. |
| `qemu_smoke` | Each image boots in QEMU (an STM32F2 board: Cortex-M3, flash at 0x08000000) behind a stand-in for the bootloader's hand-over, reaches `main`, points the vector table at 0x08010000 and gets through the clock and tick set-up without a fault. It says nothing about the display, USB or receiver, whose registers that chip doesn't have. |

## Layout

```
ld/nanovna-f-v2.ld      linked at 0x08010000, 224 KB; RAM 64 KB; stack 8 bytes under the top
src/common/             portable C, also compiled on the Mac for the tests
  out.c shell.c         output without printf; the shell with the stock framing
  commands.c            the commands of each image (IMAGE=1 or 2)
  adf4350.c si5351.c    synthesizer settings (what to write, not how)
  detector.c            the Hann tables and the block correlation
  engine.h              what the commands ask of the hardware
  font8x8.c             public-domain 8 x 8 font (font8x8 by Daniel Hepper)
src/target/             the analyser
  board.c               hand-over, clocks, tick
  lcd.c                 FSMC, NT35510 init, text, backlight
  usb_cdc.c             USB serial port
  receiver.c            image 2: synthesizers, switches, ADC, detector clock
tests/                  host tests and the QEMU smoke test
tools/                  libopencm3 fetch, image checks
```

## The USB identity: a choice to make before publishing

To be found by VMAT VNA and `vna.py` without changes, the images give the stock USB identity: vendor ID 0x0483, product ID 0x5740 (ST's generic serial-port IDs) and the strings `SYSJOINT` / `NanoVnaPro Virtual ComPort` / `00000000001A`. Built as is, this firmware therefore says it is made by SYSJOINT. That is fine on your own bench; for a published firmware it should probably say who did make it. `make USB_VENDOR="VMAT"` builds it with another vendor string, and then the Mac software must also accept that name.

## Licence

GPL-3.0-or-later ([LICENSE](LICENSE)). libopencm3, which is linked in, is LGPL-3.0-or-later. The font is in the public domain.
