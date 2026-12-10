# The open firmware: the plan after images 1 and 2

Images 1 and 2 are built and tested on the Mac but have not run on the analyser ([firmware-bench.md](firmware-bench.md) is the checklist). This is the order for what follows. Each image is a step that can be tried and taken back on its own, through the stock update drive, and each stays under 229 376 bytes so the stock settings and calibration slots survive a return to stock.

## Image 3: the sweep engine, compatible with the stock shell

- Data arrays for the sweep in RAM, so `data 0..6` and `scan` with output masks behave as the stock firmware's (docs/device-protocol.md), and the app and `vna.py` work unchanged.
- **More than 301 points.** RAM allows about 2 000 points of S11 and S21 as complex floats (16 bytes each, 32 KB), and `scan` streams each point as it is measured, so a `scan` needs no array at all. The app's stitching becomes unnecessary.
- **A raw mask bit** (for example 16) that prints uncorrected readings whatever the calibration state: the stock firmware has no way to do this.
- **Faster points.** Image 2 should take about 7 ms a point for S11 and 10 ms with S21 (states of 1.5 ms each, 2 ms settling after a frequency change and before port 2, synthesizer programming): worked out, not measured. The stock firmware takes 15. Next: bit-banging the ADF4350s without the 1 µs waits, writing only R0 when the divider doesn't change, and an IF bandwidth setting (fewer blocks per state, for speed, or more, for less noise).
- **Averaging** over repeated points, on the analyser.
- The gain step correction of S21 and the stock firmware's fixed S21 scale, checked against image 2's measurements.

## Image 4: calibration on the analyser, with the public maths

- Open, short, load, isolation and through, solved with the same three-term and enhanced-response maths as `vnacal.py` (open-source, tested against the stock firmware's results). The SPI2 companion chip is not used at all.
- `cal` takes the stock firmware's words, so the app's device calibration keeps working; the steps measure the standard themselves instead of copying the last sweep.
- **Storage.** This is the first image that writes internal flash, and the rules for it are fixed before a line is written:
  - one function does all flash writes; it refuses any address below `0x08048000` and any range that isn't whole 2 KB pages inside `0x08048000`–`0x0807FFFF`; a host test proves the refusal, and the image check changes from "no flash keys at all" to "flash keys only in that function, which no other code calls";
  - option bytes are never touched: the option-byte keys stay refused by the image check;
  - it uses the stock calibration-slot area (`0x08048800`–`0x0807CFFF`) with its own format and a magic number. Going back to stock then means the stock firmware finds no valid slots and starts with defaults; that is said in the release notes. If the stock slots must survive, the 12 KB at `0x0807D000`–`0x0807FFFF` holds one set of 301 points instead.
- The SPI flash is still not written: a damaged filesystem stops the bootloader from starting any firmware.

## Image 5: the screen and touch

- The traces on the analyser's own screen: log magnitude, SWR, Smith chart, with markers, drawn into the 800 × 480 panel through FSMC.
- Touch (XPT2046 on SPI1, chip select PD6, pen interrupt PB6) and the three buttons, with menus for range, points, calibration and markers. Touch calibration stored with the settings, under the rules of image 4.
- A faster `capture`: the panel's own read-back, sent over USB at full speed (768 KB in about a second instead of 3.7), and an option to send it compressed.

## Image 6: updates without the button

- A shell command that receives a new `update.bin` over USB, checks its size, stack pointer and reset vector the way `tools/check_image.py` does, writes it as a file onto the FAT volume of the SPI flash and resets. The bootloader then flashes it on the way up, exactly as from the drive.
- This is the first code that writes the SPI flash. A filesystem bug here would stop the bootloader from starting any firmware, so: a small, separately tested FAT writer that only ever creates one file in the root directory; the file's contents verified by reading them back before the reset; and update mode with the middle button stays the way out (the drive can be erased from the Mac).
- After it, the Mac app can offer "Update firmware" without anyone holding a button.

## Not planned

- Writing anything below `0x08010000`, or the option bytes. There is no recovery from that without opening the analyser.
- Using the SPI2 companion chip.
