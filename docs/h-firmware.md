# The NanoVNA-H open firmware

Started 2026-12-13/14, overnight, on the branch `h-open-firmware`. Source in `firmware/src/h/`, built by `make h` (and `make`) into `build/firmware/h-image1/firmware.bin` to `h-image5/`: 1 USB and the ways back to DFU, 2 raw scans, 3 calibration, 4 slots, 5 the sweep on its own screen. All five run on the owner's H since 2026-12-14 (section 9). Everything below marked *tested* without "on the bench" was tested on the Mac: against a simulated H, by decoding what the firmware would write, or in QEMU.

Sources for the hardware: hugen79's NanoVNA-H firmware at commit `8ac9166` (GPL-3.0, the firmware the user's H shipped with, v0.2.3) and its schematic `doc/Schematic_nanovna_3.3.1.png`, both read for facts: pins, register values, timings. The code here is written from scratch, as the F V2's was; where a value comes from hugen79's source it says so. Our firmware is GPL-3.0-or-later too, so nothing stands in the way of reading it.

Status words as in [firmware-hardware.md](firmware-hardware.md): **Established** (read in the source or the schematic), **Inferred**, **Not determined**.

## 1. The board

| What | Where | Status |
|---|---|---|
| MCU | STM32F072CBT6: Cortex-M0, 48 MHz, 128 KB flash, 16 KB RAM (the DFU loader reported 64 pages of 2 KB on the user's H) | Established |
| Core clock | the internal 8 MHz HSI / 2 x 12 = 48 MHz: hugen79's `mcuconf.h` has HSE off. The board's 8 MHz on PF0 comes from the Si5351's CLK2 and changes with the bands, so the core can't run from it | Established |
| USB clock | HSI48, trimmed by the CRS from the host's start-of-frame packets (`STM32_USBSW_HSI48`) | Established |
| USB | PA11/PA12, the USB block's own D+ pull-up | Established |
| I2C1 | PB8 SCL, PB9 SDA, AF1; its clock HSI 8 MHz; TIMINGR `0x00300506` (hugen79: 400 kHz) | Established |
| Si5351 | I2C 0x60, 26 MHz crystal; CLK0 the LO, CLK1 the stimulus, CLK2 the codec's MCLK (and PF0) | Established |
| TLV320AIC3204 | I2C 0x18; I2S out to SPI2 as I2S: PB12 WCLK, PB13 BCLK, PB15 data, AF0; the codec is the clock master | Established |
| Jog switch | PA1 (down), PA2 (push), PA3 (up): inputs with pull-downs, high while held (hugen79's `ui.c` reads bit 2 as the push) | Established |
| LED | PC13, high = on | Established |
| Display | ILI9341 on SPI1 (PB3 SCK, PB4 MISO, PB5 MOSI) at 24 MHz, mode 0, CS PB6, D/C PB7, reset PA15, landscape; hugen79's start-up sequence | Established; driven (section 5) |
| Touch | PA6/PA7/PB0/PB1 (ADC) | Established; not driven yet |
| Battery | through diode D2 to the VBAT pin; read by the ADC's VBAT channel (half the voltage) against VREFINT | Established; the diode's drop isn't taken off (**Not determined**: how much it is) |

The firmware sets these up in `firmware/src/h/target/board_h.c` and `engine_h.c`. The USB driver is the F V2's (`firmware/src/target/usb_cdc.c`, now built for both boards behind `NANOVNA_H_BOARD`; the F V2's images are byte-identical to before). Its USB names: vendor "VMAT", product "NanoVNA-H VMAT open firmware", serial the chip's 96-bit ID; vna.py and the app find an H by "NanoVNA" in the product name.

## 2. Flash, RAM, and the ways back to DFU

The H has no bootloader of its own: the image starts the flash at `0x08000000`, written there by ST's DFU loader in ROM (`0x1FFFC800`) with `dfu-util`. The image stays under 96 KB (`ld/nanovna-h.ld`); the top 32 KB (`0x08018000` on) are for calibration slots. Images 1 to 3 have **no flash-writing code at all**. Image 4 has one writer, `flash_write_page` (`src/h/target/flash_h.c`), the only code with the unlock keys (`tools/check_sources.py` and `check_image.py --board h` refuse them anywhere else, and the option-byte keys anywhere at all): it erases and programs one 2 KB page, refuses before unlocking anything every page outside `0x08018000`-`0x08020000` and any chip that isn't a 128 KB STM32F07x, and reads each half-word back. Five slots of three pages from the window's start (`src/h/slots_h.c`): a header (range, points, standards, on or off) and the five terms as floats, a CRC over both, the pages written last to first so a save cut off leaves the slot refused, never wrong. On the user's H this area holds DiSlord's settings and slots now: they are in the whole-flash backup of section 8, step 2.

RAM: 16 KB. Variables and stack below `0x20003F00`; `0x20003F00` to `0x20004000` is kept across a restart (the start-up never clears it): the count of failed starts, how the last run ended, and at `0x20003FF0` the DFU word, at the address hugen79's and DiSlord's firmwares use.

**Why this matters**: on this H (schematic 3.3.1) the hardware way into DFU is a BOOT0 jumper inside the case, and the case is never opened. So the firmware itself must always be able to get there, even when the rest of it is broken. `reset_handler` (our own, replacing libopencm3's) does this first thing, before RAM is even set up:

1. **The DFU word**: `0xDEADBEEF` at `0x20003FF0` → cleared, interrupts on, MSP `0x20002250`, jump to the loader's reset vector at `0x1FFFC804`: exactly hugen79's `__early_init` (its board.c), always from a fresh reset so the clocks are as the loader expects.
2. **The jog switch held at power-on** (any of its three ways, for 30 ms) → the DFU word set, a restart, and step 1. A wrong guess about which pin is the push can't lock it out.
3. **Failed starts**: a start that doesn't run for 10 s (a fault, the watchdog, a restart) is counted; the fourth in a row goes to DFU instead. The ROM loader stays until the analyser is switched off and on, which then starts the firmware with a clean count.
4. **`reset dfu`** from the shell, as hugen79's `reset dfu`.

`tools/check_image.py --board h` refuses an image whose reset vector isn't this `reset_handler` or that lacks `jump_to_dfu` and `jog_held_at_start`.

*Tested* in QEMU (`firmware/tests/qemu_h_boot.sh`, on netduino2's Cortex-M3, which runs the M0's instructions; the debugger stands in for the switch): a normal start reaches main; the DFU word gives the jump with MSP `0x20002250` and the vector read from `0x1FFFC804`; the switch held gives a restart and then the jump; a fourth failed start jumps, a third runs; a fault in main is recorded and counted. *Not tested*: the ROM loader itself answering after our jump (it does after hugen79's and DiSlord's, with the same sequence), and the switch's real pins.

Watchdog and faults as on the F V2's 0.5.8, trimmed for the M0 (no fault status registers): the 1 ms tick restarts the analyser when the main loop hasn't fed it for 8 s; a hard fault restarts it; `info` says `Reset:` and `Last run:` (stage, pc, lr, uptime). `diag fault|stall` tries them.

## 3. The receiver

**Si5351** (`firmware/src/h/si5351_h.c`, from hugen79's `si5351.c`): CLK1 the stimulus at f, CLK0 the LO at f + 5 kHz, CLK2 8 MHz for the codec. From 275 MHz the mixers work on harmonics: the stimulus's 3rd against the LO's 5th, from 825 MHz the 5th against the 7th, and from 1.375 GHz (0.1.1) the 7th against the 9th, so the outputs run at f/3 and (f + 5 kHz)/5, f/5 and (f + 5 kHz)/7, or f/7 and (f + 5 kHz)/9. Output bands as hugen79's: to 100 MHz both outputs divide PLL A at 832 MHz (with the R divider by 8 below 4 MHz and by 64 below 500 kHz); to 150 MHz the stimulus has a PLL with a divider of 6; above, 4. The LO has a PLL of its own with the smallest even divider from 4 that keeps it at 600 MHz or more. CLK2 follows PLL A, or PLL B in the upper bands. A change of band, of the LO's divider or of harmonic turns the outputs off, sets both PLLs to 832 MHz and resets them (`0xAC` to register 177), and adds a 1 ms block of waiting; the lowest band one more. Drive 2 mA below 275 MHz, 8 mA above.

Two differences from hugen79's, both deliberate:
- A fraction too fine for the chip's 20-bit denominator is rounded to the nearest b/1048575; hugen79's halves numerator and denominator until it fits, which leaves the IF up to 48 Hz off at the 7th harmonic. Now: outputs within 3.1 Hz, the IF within 22 Hz (*tested*: 138 plans decoded back to frequencies, `tests/si5351_h_check.py`).
- The crystal-load register is written `0x92` (8 pF and the reserved bits as AN619 asks), where hugen79's writes `0x80`.

**The PLLs' range**: the datasheet gives 600 to 900 MHz. This H's Si5351 lost its output above a PLL of about 1.13 GHz, and a PLL below 600 MHz didn't always lock (section 9), so every PLL stays at 600 MHz to 1.1 GHz: the 3rd harmonic from 275 MHz, not hugen79's 300, and the LO's own divider. Up to 1.375 GHz the 5th harmonic's stimulus PLL is at most 4 × 275 MHz = 1.1 GHz; above, 0.1.0 let it climb to 1.2 GHz at 1.5 GHz and the readings got weak. From 0.1.1 the 7th harmonic takes over there, its stimulus at f/7 (196 to 214 MHz, PLL 786 to 857 MHz) and the LO at f/9 (its PLL 611 to 667 MHz), both inside the datasheet's range. A 7th harmonic is weaker than a 5th (about 3 dB for a square wave, and the LO's 9th about 2 dB more), but on the bench H (2026-12-15, `firmware/bench/2026-12-15-h`) the 5th failed from about 1.42 GHz (25 to 28 dB less signal at 1.45 and 1.5 GHz, raw S21 spread 6 dB and 70°) where the 7th read within about 0.12 dB and 0.6° to 1.5 GHz. `diag seventh 0` puts 0.1.0's plan back until a restart, `diag seventh {Hz}` moves the start (825 MHz to 1.5 GHz). `tests/si5351_h_check.py` decodes both plans' writes back to frequencies: outputs within 3.1 Hz, the IF within 31 Hz at the 9th (the detector's two channels share it, so their ratio doesn't move).

**Codec** (`hw_h.c`, register by register from hugen79's `tlv320aic3204.c`): its PLL from the 8 MHz to 86.016 MHz; ADCs at 48 kHz (OSR 128), I2S 16 bits, the codec driving BCLK and WCLK (BCLK = 43.008 MHz / 28 = 1.536 MHz: 32 bit clocks a frame, 16 a channel, which is what the STM32's 16-bit I2S frame expects); the left ADC on IN2 (the reference mixer), the right on IN3 (reflection, port 1) or IN1 (transmission, port 2), switched per reading; PGA gains by stretch of 300 MHz: (5, 5), (42, 40), (52, 50), (80, 78), (90, 88), (95, 93) half-dB steps, left and right; a change of gain waits 10 blocks more.

**Detector** (`dsp_h.c`): I2S2 as the codec's slave, receiving into a DMA ring of two halves of 48 stereo frames (1 ms each); reception starts on a right-channel word (`CHSIDE`) so each frame is left then right, with interrupts off from reading that word to the DMA taking over (a word lasts 10 µs). It starts again that way after every change of band, since the Si5351's outputs, the codec's master clock among them, are off for it and a word cut short could swap the channels for good; and before a reading after an overrun or a frame error. The Si5351, the codec and the capture are brought up for up to about 100 ms at the start, and again from a reading while one of them isn't up; the I2C writes themselves say whether a chip answers. A reading waits `settle` blocks (2 by default, plus the extras above), then correlates the last block with a sine and cosine of 5 cycles per 48 samples (the table is hugen79's numbers, which are 32768 sin/cos of 2π·5(i+½)/48) and divides the measured channel's phasor by the reference's. Transmission waits one block more. Raw readings are on hugen79's scale (a load about 0.015), *Inferred*; the simulated H is built to give such readings.

A point takes about 7 ms (two readings of 3 blocks and the I2C writes): a 101-point scan about 0.7 s, *Inferred*.

## 4. The shell

Framing as every NanoVNA: echo, CR LF, the prompt `ch> `. A command it refuses answers with the command and a colon (`cal done: ...`), as the F V2's open firmware does.

| Command | Image | What |
|---|---|---|
| `version` | 1 | `open-h-0.1.0-i3`: "open-h-" so no software takes it for the F V2's open firmware, hugen79's or DiSlord's |
| `info` | 1 | `Board: NanoVNA-H` (how software knows an H), `Firmware:`, `Version:` (no `[p:`, which marks DiSlord's), build time, licence, `Reset:`, `Last run:`, `MCU:`, and from image 2 `Chips:` (which I2C chips answer, whether I2S has a clock) |
| `SN`, `vbat`, `help` | 1 | the chip's ID; battery mV; the commands |
| `reset [dfu]`, `diag fault\|stall` | 1 | section 2 |
| `diag levels {Hz}\|codec\|cal\|seventh [Hz]` | 2 | the detector's sums and the I2S counts at one frequency; the codec's registers; the calibration's last 16 changes (image 3); where the 7th harmonic starts (section 3) |
| `capture` | 1 | the screen read back from the display (as hugen79's: a dummy byte, then three bytes a pixel), sent as hugen79's and DiSlord's send it: 320 x 240 RGB565, high byte first; so `vna.py capture` and the app's screenshot work |
| `scan start stop [points] [mask]` | 2 | up to 101 points; with a mask, as DiSlord's: 1 frequency, 2 S11, 4 S21, 8 raw (no correction); 16 and 32 taken and ignored. Without, silent, as hugen79's, read back by `frequencies` and `data 0\|1`. Ctrl-C stops it |
| `sweep [start] [stop] [points]` | 2 | the analyser's own sweep (what calibration measures over); a zero leaves a value as it is |
| `pause`, `resume` | 2 | accepted; there is no sweep of its own to pause yet |
| `settle [blocks]` | 2 | the wait before a reading |
| `avg [1-16]` | 2 | each reading averaged over that many blocks of 48 samples (1 ms each), as the F V2's open firmware's `avg`; vna.py's `set_point_averaging` and the app's averaging on the analyser use it |
| `cal [load\|open\|short\|thru\|isoln\|done\|reset\|on\|off]` | 3 | each standard measured by the analyser over its own sweep; `done` works out the terms (the F V2's maths, `src/common/calibration.c`); in RAM until power-off. `cal` alone lists what is measured and `cal'ed` when applied. Outside its range a corrected reading is zero |
| `data 2..6` | 3 | the calibration's arrays (e00, e11, delta, et, ex after `done`) |
| `save n`, `recall n` | 4 | five slots in flash (section 2); `recall` makes the slot's range the analyser's own sweep |

**vna.py** drives it as a third H firmware (`open_h`, raw family `"open"`, so calibration sets from hugen79's or DiSlord's aren't used on it): mask scans, the device calibration measured by the analyser, slots from image 4 (an empty one loads nothing, as on the others), no firmware update over USB. *Tested*: 17 tests against the firmware's own command code with a simulated H (`firmware/tests/test_h_shell.py`), including a whole calibration through vna.py. **VMAT VNA** (Sources/NanoVNAH.swift, Device.swift) knows it too: a third H firmware (`.open`), DiSlord's masked scans and calibration steps, raw family "open", slots from image 4 ("No slot" in the wizard before it), none of the F V2's open-firmware abilities. *Tested*: the app's own H code against images 3 and 4 (`firmware/tests/AppAgainstH.swift`, 21 and 25 checks: identity, raw and corrected scans, a whole calibration in the analyser, slots refused by 3, kept, recalled after a power-off and empty by 4).

## 5. The screen

Image 5 has the **F V2's screen**, laid out for 320 x 240 with the 8 x 8 font (`src/h/plot_h.c`, `menu_h.c`, `touch_h.c`, `settings_h.c`; the F V2's is `src/common/plot.c` and `ui.c`), so the two analysers look and work the same:

- **Sweep view**: the range and points, CORRECTED, RAW or OUTSIDE CAL; two plots, each any of the seventeen formats VMAT VNA's charts have (`traces`, or Display), with the F V2's titles, colours and scales (fixed, or four steps of 1, 2 or 5); the frequency axis; four markers (`marker`: fixed, or following the lowest SWR, the highest or lowest |S21|), the active one read out ("M1 868.000 MHz SWR 1.36 40.3-j9.7 ohm"); the status line (USB, the calibration and its slot, averaging, battery).
- **Smith view** (`view smith`): the F V2's eight layers (`smith`: the halves, the impedance and admittance grids, SWR, return-loss and Q circles), the legend, the active marker read out beside it (SWR, return loss, R, X, the L or C it is).
- **Touch**, as the F V2's: four crosses to calibrate (`touch cal`, or the first tap), then a tap on a plot or the chart puts the active marker there, anywhere else opens the menu. The panel is read through the ADC as hugen79's firmware reads it (X+ PA6, Y+ PA7, X- PB0, Y- PB1).
- **Menu**, the F V2's panels: Range (start, stop, centre, span, CW on a keypad), Points (11, 51, 101), Display (view, the plots' formats in four groups, Smith layers, Delay, Keep settings), Markers (and their searches), Calibrate (each standard measured on its own page, Done, isolation, slots, correction, reset), Average (per point, over sweeps), More (pause, and for the H: presets, touch calibration). The jog switch works it too: up and down move a yellow outline, a push chooses, held it opens or closes the menu; outside the menu, up and down step the active marker and a push switches the view, as the F V2's buttons.
- **Settings** (`saveconfig`, Keep settings; the touch calibration when it is made): the last page of the flash window, through the one writer.
- `edelay`, `avgsweeps`, `cwfreq` and the stock `trace` as the F V2's. Not on the H: saving sweeps (no drive), brightness and sound.

It shows the last whole sweep, a host's scan or the analyser's **own sweep**: while no host has sent a byte for 5 s (or none is there) and it isn't paused, the main loop measures one point of the analyser's own sweep (`sweep`) a turn, corrected when the calibration is on, so the shell keeps answering. Drawn a column at a time, no frame buffer: the sweep view in about 0.3 s, the Smith chart in 0.5 s (1.1 s with all eight layers). *Tested* against the simulated display and on the bench H (2026-12-14: the touch calibrated, taps placed the marker and worked the menu).

Images 1 to 4 have no sweep screen: a status screen (`firmware/src/h/screen_h.c`, `target/lcd_h.c`), in the 8 x 8 font, drawn at the start and again when something on it changes (checked every half second): the firmware and its image, whether a host has the USB port, the battery, why it started, which chips answer (image 2 on), the scans so far and the last one's range, the calibration (image 3), and how to get to DFU. `reset dfu` puts up a DFU message before the restart, which stays on the display while the loader runs. The jog switch's way to DFU and the failed-start count act before the display is set up, so they show nothing new. *Tested* against the simulated display (`dut screen`, `build/firmware/host/h_screen.png`); not on the panel.

## 6. Reviewed

An independent review of the H code against the hardware (2026-12-14, an agent reading the sources, hugen79's, libopencm3 and the disassembled image 3) found nothing that would keep the analyser from DFU or hang its start, and confirmed against hugen79's: the vector table and the jump (MSP `0x20002250`, the vector at `0x1FFFC804`), the check order in `reset_handler`, no variable used before RAM is set up, the noinit region, the jog switch's pulls and sense, DMA1 channel 4 for SPI2 RX, the I2S framing and channel order, pins and alternate functions, I2C timing and bits, the 40 codec writes, the Si5351 start-up and band plan, the detector, the ADC, the ILI9341 sequence. Its five robustness points are fixed: the watchdog armed before the start-up rather than after; the USB buffers word-aligned (the M0 faults on an unaligned word); the bring-up retried; the I2S capture realigned after a change of band and an overrun, interrupts off for the hand-over; the DMA flags cleared only as read. Also: SPI's data register accessed at 16 bits, and the bit clock's comment corrected. A third review (averaging, `capture`, the Smith chart, the menu) found no bug in the averaging or `capture`, and three points, now fixed: the DMA interrupt cleared every flag of its channel by the global clear; a short push could be lost during a long drawing (the jog switch is now read by the 1 ms tick, its presses and releases kept for the main loop, and the drawings feed the watchdog a column at a time, the Smith chart in single precision); and a push held at the start opened the menu. `settle` now takes 2 and up. `info` (image 5) says how long the last drawing of each screen took, to be read on the bench. A second review (images 4 and 5) found the flash writer, the slot layout and the stack sound (worst case about 1.6 KB of the 3.4 KB left), and two bugs, now fixed: the own sweep's place wasn't started again when `sweep` or `recall` changed the range part-way (a frozen or wrong sweep screen), and the sweep screen's readout could overrun its buffer for an extreme reading; also a sweep now starts again when the correction is switched part-way, and a save writes only the pages it needs (two for 101 points). The simulated H is built with AddressSanitizer, so an overrun in the shared code fails the tests. The debug unit's clock is now enabled at the start, so the chip's ID register (`DBGMCU_IDCODE`, which `info` shows and the writer checks) reads without a debugger; if it still read 0, every `save` would be refused, which is safe. Left as hugen79 has it: the ROM loader runs with our flash at address 0 (the M0 has no VTOR; hugen79's works so). Unverified until the bench: the address-only I2C probe used by `Chips:`.

## 7. Decisions made overnight (without the owner)

- Scope: images 1 to 5. Images 4 (slots) and 5 (the sweep screen, the own sweep) were added after the review; image 4's writer follows the F V2's, which has run on that analyser. The 16 KB of RAM and 96 KB of flash leave room for a screen later; the sweep screen of the F V2's image 5 is 90 KB on an M3 and won't fit as it is.
- The DFU ways of section 2, all four, and the failed-start count at 3.
- hugen79's Si5351 plan and codec set-up kept as they are (proven on this H), except the rounding and the crystal-load bits (section 3).
- The protocol: DiSlord's masked `scan` (one reply) and hugen79's silent one, both; refusals as the F V2's open firmware.
- USB vendor "VMAT", not ST's or hugen79's names.
- Nothing was sent to the H.

## 8. First install, with the owner

Done on 2026-12-14 (section 9). Before it the H ran DiSlord's 1.2.46, with calibrations in its slots 0 and 1. Restore images: `build/h-firmware/h-flash-hugen79-v0.2.3-read1.bin` (hugen79's whole flash) and `build/h-firmware/dislord-1.2.46/`.

`firmware/tools/h_bench.py` does each step on its own (`devices`, `backup`, `install`, `check`, `restore`), checking first what it can: an image it installs must pass `check_image --board h`; a backup is read twice and compared; a restore takes only a whole-flash backup.

1. Put the H in DFU mode (DiSlord's menu: CONFIG › DFU). `h_bench.py devices` shows the loader.
2. **Back up DiSlord's whole flash, with its slots**: `h_bench.py backup h-flash-dislord-1.2.46` (that is `dfu-util -a 0 -s 0x08000000:131072 -U`, twice, compared).
3. Install **image 1** only: `h_bench.py install build/firmware/h-image1/firmware.bin` (`dfu-util -a 0 -s 0x08000000:leave -D`). Expected: the LED flashes every 2 s; the display shows "VMAT open firmware" and the status; the Mac sees "NanoVNA-H VMAT open firmware"; `info` and `version` answer.
4. **Try every way back before anything else**: `reset dfu` (the Mac sees 0483:df11), off and on (the firmware again); the jog switch held while switching on (DFU), off and on; `diag fault` (it restarts, `info` says where), `diag stall` (back in about 10 s).
5. Then image 2: `info`'s `Chips:` line, a scan with a load and with the through cable (`vna.py sweep`); then image 3 and a calibration with the standards, against hugen79's figures (load 49.4 to 50.6 Ω, through ±0.13 dB); then image 4: `save 0`, off and on, `recall 0`, and the load again; then image 5: the sweep on its own screen, the jog push.
6. To go back: DFU, then `h_bench.py restore build/h-firmware/h-flash-dislord-1.2.46-read1.bin` (with its slots). `h_bench.py check` says who answers after each step.

## 9. On the bench, 2026-12-14

With the owner, the H on USB straight to the Mac (behind a chain of three hubs it once reset by itself, `Reset: power-on`). DiSlord's 1.2.46 backed up first, read twice and the same: `build/h-firmware/h-flash-dislord-1.2.46-read1.bin` (sha256 9840bac4…). Then images 1 to 5 in turn, each through `reset dfu` and `h_bench.py install`.

- **Image 1**: started, answered, and reached DFU every way tried: `reset dfu`, the jog switch held at power-on (the screen stays blank: the check comes before the display is set up), `diag fault` (`Last run: fault at pc 0x08000EA4 … after 6 s`) and `diag stall` (the watchdog, after 11 s). The failed-start count is tested only in QEMU. `info`'s `MCU:` line: IDCODE 0x20016448, **flash 64 KB** (the chip's flash-size register; ST's loader maps 128 KB, and DiSlord's firmware ran up to about 110 KB).
- **Image 2**: `Chips: si5351 ok, tlv320aic3204 ok, i2s ok`. The raw scans then needed five fixes, each found with `diag levels {Hz}` (the detector's sums, the I2S counts, raw words) and `diag codec` (the codec's registers read back):
  1. The I2S slave enabled at any moment slipped by 8 bits (each word half one sample, half the other): it is now enabled just after WS rises, and no longer restarted at each change of band.
  2. Above a PLL of about 1.13 GHz this Si5351 gave no output (850-900 MHz with the harmonics from 300 MHz): they now start at 275 MHz, the PLL at 1.1 GHz at most up to 1.375 GHz. Above 1.375 GHz the 5th harmonic needs more, and readings get weak there.
  3. The LO's PLL, on the stimulus's divider as in hugen79's plan, fell to 360 MHz in the harmonic bands and didn't always lock: the LO has its own even divider, its PLL from 600 MHz. From one upper band to another both PLLs go to 832 MHz and reset first (straight from 810 to 940 MHz there was no IF at all).
  4. `settle` 3 blocks, not 2: the spread of a load's |S11| over 10 sweeps fell from 0.009 to 0.0003 above 825 MHz.
  5. After a standard was swapped on port 1, the harmonic bands read a reflection about 30 dB low until one reading below 275 MHz had been made (seen four times, a PLL reset or not; the cause isn't known). Each scan, standard and own sweep now starts with one reading at 200 MHz thrown away.

  Afterwards a load's raw |S11| repeated within 0.00006 (median of 101 points, 10 sweeps) from 1 MHz to 1.375 GHz, at 1.04 s for 101 points.
- **Image 3**: the solver's minimum spread is the H's own (0.002, not the F V2's 0.05: the H's raw open, short and load are 0.06, 0.033 and 0.018 at 868 MHz); the simulated H's bridge is now that size. Its own calibration over 400 MHz to 1 GHz: a through 0 ± 0.08 dB and ± 0.5°; a load 49.6 to 50.1 Ω at 868 MHz (48.6 to 50.8 Ω over the range, return loss 36 dB at worst); a short |Γ| 0.992 to 1.005. hugen79's on this H: load 49.4 to 50.6 Ω, through ± 0.13 dB.
- **Image 4**: the writer accepts this chip (it says 64 KB) at the owner's word. The calibration in slot 0 came back after a power-off with the same through.
- **Image 5**: the sweep screen (drawn in 309 ms), the Smith chart (516 ms) by a short push, the menu by a long one; choosing 868 MHz ISM swept 818 to 918 MHz with slot 0's calibration on.

Seen once and not since: port 2 read −65 dB through the cable until a power-off (a codec soft reset and a reinstall didn't help). The first capture after a start can show the right channel's DC at about +2150 for a moment.

## 10. Next

- A calibration above 1.375 GHz on 0.1.1 with real standards (the 7th harmonic's raw readings held to 1.5 GHz, section 3).
- More points: a scan holds 101 (16 KB of RAM), and the app and `vna.py` join scans for up to 1601, the calibration applied to each point (301 points through a through cable, 2026-12-15: S21 within −0.15 to +0.10 dB).
