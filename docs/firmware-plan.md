# The open firmware: the plan after images 1 and 2

Images 1 and 2 ran on the analyser on 2026-12-11 ([firmware-bench.md](firmware-bench.md), findings in [firmware-hardware.md](firmware-hardware.md), "Bench results"). This is the order for what follows. Each image is a step that can be tried and taken back on its own, through the stock update drive, and each stays under 229 376 bytes so the stock settings and calibration slots survive a return to stock.

## Image 3: the sweep engine and a calibration in RAM (built, not yet on the analyser)

Done, and tested on the Mac (firmware/README.md):

- Data arrays for the sweep in RAM, so `data 0..6` and `scan` with output masks behave as the stock firmware's (docs/device-protocol.md), and the app and `vna.py` work unchanged.
- **A raw mask bit** (16) that prints uncorrected readings whatever the calibration state: the stock firmware has no way to do this.
- **Calibration on the analyser, in RAM**: open, short, load, isolation and through, solved with the same three-term and enhanced-response maths as `vnacal.py` (checked against it). `cal` takes the stock firmware's words, so the app's device calibration keeps working; the steps measure the standard themselves instead of copying the last sweep, and `cal done` refuses a set it can't solve instead of answering zeros. The SPI2 companion chip is not used.
- Nothing is stored: `save` and `recall` say so, and VMAT VNA and `vna.py` report it. The image check stays at "no flash keys at all".

Left for later images, or for after the bench:

- **More than 301 points.** RAM allows about 2 000 points of S11 and S21 as complex floats, and `scan` can stream each point as it is measured. The app caps the analyser's own sweep at 301, so this waits until the app asks for more.
- **Faster points.** Bit-banging the ADF4350s without the 1 µs waits, writing only R0 when the divider doesn't change, and an IF bandwidth setting. Image 2 measured 13 ms a point with S21 over USB; the stock firmware takes about 15.
- ~~**Averaging** over repeated points, on the analyser.~~ Done in 0.4.0 (images 3 and 4): `avg [1-16]`, for scans and calibration steps. Scan-to-scan jitter of 1 – 2 % is the same on the stock firmware (bench, 2026-12-11), so this improves on stock rather than repairing image 3; on the analyser (bench step G) it reduces phase noise about as 1/√n and magnitude noise less, since part of that is slow drift between sweeps.
- **Port 2 overload below about 20 MHz** (bench, 2026-12-11). The Si5351 already runs at its lowest drive (2 mA), as in the stock firmware, so the fix isn't a drive setting; it needs a look at what the stock firmware does there (its low-frequency factors) and a bench test.
- The first start straight after an update keeps the bootloader's screen; a normal start doesn't. The bootloader's hand-over is the same jump either way (read in its code), so the cause is still open.

## Image 4: storage (ran on the analyser on 2026-12-11)

Built and tested on the Mac (firmware/README.md), with the slots in the stock slot area as the owner chose on 2026-12-11. What was planned, and how it came out:

- **Storage of the calibration**, the first image that writes internal flash. The rules for it are fixed before a line is written:
  - one function does all flash writes; it refuses any address below `0x08048000` and any range that isn't whole 2 KB pages inside `0x08048000`–`0x0807FFFF`; a host test proves the refusal, and the image check changes from "no flash keys at all" to "flash keys only in that function, which no other code calls";
  - option bytes are never touched: the option-byte keys stay refused by the image check;
  - it uses the stock calibration-slot area (`0x08048800`–`0x0807CFFF`), slot *n* at the stock slot *n*'s address, with its own format and magic number; only the pages a calibration needs are written, so a stock slot that isn't saved into stays as it was. The stock firmware accepts a slot only with its own magic (`0x434F4E86`) and checksum (read in its code), so it reads ours as empty. The last page (`0x0807F800`, outside every slot) is the self-test's.
  - As built: the window is `0x08048800`–`0x0807FFFF` (the settings page at `0x08048000` is outside it); the writer also refuses a chip it doesn't know (512 KB, or this unit's 1 MB part with IDCODE `0x70050344`, which the first build refused on the bench); the image check allows the keys only inside `flash_write_page`, and since the compiler builds the second key from the first, a source check (`tools/check_sources.py`) allows the keys and flash registers only in `src/target/flash.c`.
- `save` and `recall` then work as in the stock firmware, slots 0 to 6.
- The SPI flash is still not written: a damaged filesystem stops the bootloader from starting any firmware.

## Image 5: the screen and touch

Step 1, built on 2026-12-12: the last whole scan as |S11| in dB and SWR, with the range, raw or corrected, a marker and a readout of the lowest SWR, and `capture` read back from the panel (firmware/README.md). A sweep the app takes in parts is drawn whole (a part starts one step after the last one ended). Step 2, the same day: a Smith chart view, chosen with the middle button (PC8) or `view smith`; worked out in whole numbers, since the core has no floating-point unit. Step 3a: sweeping by itself when no host is talking (5 s), `pause`/`resume`, the touch controller and its calibration (four crosses, kept at `0x0807D000`). Known: after a sweep the app took in parts, the analyser sweeps by itself only the last part's range, as the stock firmware would. Step 3b: the menus (range with a keypad, points, view, averaging, pause or run), buttons of 56 pixels and more as the measured touch accuracy allows. Step 3c: calibrating, saving and loading from the analyser's screen (the calibration steps measured a point at a time: `cal_begin`, `cal_step`, `cal_abandon`; the shell's `cal` uses the same). Known for now: `recall`, which changes the range, leaves the screen as it was until the next scan.

- The traces on the analyser's own screen: log magnitude, SWR, Smith chart, with markers, drawn into the 800 × 480 panel through FSMC.
- Touch (XPT2046 on SPI1, chip select PD6, pen interrupt PB6) and the three buttons, with menus for range, points, calibration and markers. Touch calibration stored with the settings, under the rules of image 4.
- A faster `capture`: the panel's own read-back, sent over USB at full speed (768 KB in about a second instead of 3.7), and an option to send it compressed.

## Image 6: updates without the button

- A shell command that receives a new `update.bin` over USB, checks its size, stack pointer and reset vector the way `tools/check_image.py` does, writes it as a file onto the FAT volume of the SPI flash and resets. The bootloader then flashes it on the way up, exactly as from the drive.
- This is the first code that writes the SPI flash. A filesystem bug here would stop the bootloader from starting any firmware, so: a small, separately tested FAT writer that only ever creates one file in the root directory; the file's contents verified by reading them back before the reset; and update mode with the middle button stays the way out (the drive can be erased from the Mac).
- After it, the Mac app can offer "Update firmware" without anyone holding a button.
- **Done in image 5, 0.5.1** (2026-12-12): `drive`, `update`, `restart` and `vna.py update`, in three steps: reading the drive (and copying it to the Mac, which showed the chip is 2 MB under a 16 MB volume), the fenced writer tested on the host against that copy with every power-loss point, then the command. The data goes only into whole free 4 KB blocks, so a power loss while it is written touches no other file. What it leaves open: a power loss during the FAT's block write erases that block, which then reads as clusters 1792 to 3839 all in use (the volume still mounts; the next `update` says "no room" until the drive is checked in update mode); during the root directory's own block write (about 50 ms) it erases that block, the same window the bootloader opens when it deletes update.bin. Recovery for both is the drive in update mode, or writing the copy in `build/drive` back onto it.

## Not planned

- Writing anything below `0x08010000`, or the option bytes. There is no recovery from that without opening the analyser.
- Using the SPI2 companion chip.
