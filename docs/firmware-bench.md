# Firmware on the bench: the checklist

For the first time the open firmware goes on the analyser. It follows the project's rules (spec section 5.3): USB only, nothing ever written below `0x08010000`, flashing only through the stock update drive, and the way back proven before anything new goes on.

Each step needs you at the analyser: update mode only starts with the middle button held while switching on. Take about 30 minutes for steps A to C, and as long again for D.

**Done on 2026-12-11:** A passed; B passed (see the first-start note in step B); image 2 went on straight after image 1, since recovery works from any image; D passed, with the data in `firmware/bench/2026-12-11/` and the findings in [firmware-hardware.md](firmware-hardware.md), "Bench results"; then C put stock 0.6.0 back. Later the same day E ran (image 3) and C again: the calibration worked; the load and short then read wrong, and back on stock the load did the same until it was refitted: the load's contact is intermittent, not the firmware (firmware-hardware.md, "Image 3, the same afternoon"). The analyser is on stock 0.6.0.

## Before you start

- Quit VMAT VNA (it holds the analyser's serial port). Commands below are run in Terminal from the project folder, `~/Projects/nanovna`.
- Charge the analyser, or keep it on USB power: an update must not lose power half-way.
- The files:

| File | Size | sha256 |
|---|---|---|
| Stock 0.6.0: `firmware/vendor/060/update.bin` | 219 964 bytes | `165984498934f287d5dcf2478b4814e4a67af05947a77ffa81db579f69d48878` |
| Image 1: `build/firmware/image1/update.bin` | see its `.sha256` file | built by `make -C firmware` |
| Image 2: `build/firmware/image2/update.bin` | see its `.sha256` file | |

  Check a file before copying it: `shasum -a 256 <file>` must print the value above, or the one in the `.sha256` file next to it.

## How an update works (every step uses this)

1. Switch the analyser off.
2. Hold the **middle button** and switch it on. Keep holding until the screen shows the update screen; its first line starts `Bootloader V2.0`. A drive appears on the Mac.
3. Copy the file onto the drive **in Terminal** (`cp`, not a Finder drag: the Finder adds hidden files and may finish writing later than it shows):

   ```sh
   ls /Volumes                     # the analyser's drive: on this unit "NO NAME", 16.8 MB, FAT16
   cp -X <the update.bin> "/Volumes/NO NAME/update.bin"
   ```

   Keep the quotes (the name has a space). macOS still adds a small `._update.bin` side file, even with `-X`; the bootloader ignores it.

4. **Eject it properly** before touching the power switch, and wait for the command to finish:

   ```sh
   diskutil eject "/Volumes/NO NAME"
   ```

   A drive switched off while macOS is still writing is left "dirty". The bootloader then can't read it, and it starts **no** firmware at all, stopping at its boot text. That is recoverable (see "If something goes wrong"), but alarming.
5. Switch the analyser off, then on **without** a button. The bootloader finds `update.bin`, writes it from `0x08010000` up, deletes the file and starts it. This takes a few seconds.

## Step A: rehearse the way back

Put the stock 0.6.0 back over itself. Nothing changes on the analyser, but the whole way back is proven, including that the file is taken and deleted and that your saved calibrations and settings survive.

1. Update with the **stock 0.6.0** file, as above.
2. The analyser starts as before. Check:

   ```sh
   python3 vna.py id               # NanoVNA-F_V2 0.6.0 573638384510488E
   ```

3. On the analyser, recall slot 1: it still holds 700 MHz – 1 GHz.
4. Reconnect in update mode once more and check the drive: `update.bin` is gone.

If any of this doesn't happen, stop here: the way back isn't the one the study describes.

## Step B: image 1, the display and USB

1. Update with **image 1**.
2. On the screen, white and blue text on black:
   - `NanoVNA-F V2 open firmware`, `Version: open-0.1.1-i1`, `Image: 1, display and USB only`
   - `Panel ID:` six hex digits (the stock firmware's reading on this unit is `008000`)
   - `MCU ID:`, `Unique ID:`, `Clock: 72 MHz from the 12 MHz crystal`
   - `Running:` counting seconds, `USB: connected` once the Mac has found it.

   Take a photo of the screen.
3. Over USB:

   ```sh
   python3 vna.py id                       # NanoVNA-F_V2 open-0.1.1-i1 <24 hex digits>
   python3 -c "import vna; v=vna.NanoVNA(); [print(l) for c in ('info','LCD_ID','SN') for l in v.command(c)]"
   ```

   Or by hand: `screen /dev/cu.usbmodem00000000001A1`, then type `help` and Return; quit with Ctrl-A, K, Y.
4. If the screen is dim or very bright: `pwm 0.2` and `pwm 0.8` over the serial port; tell me which looks right (the backlight's polarity isn't known for certain, so it starts at half).
5. Note what you saw, then go to step C.

| What you see | What it means | Then |
|---|---|---|
| Bootloader text stays, but `vna.py id` answers with the open version | The image runs. The first start straight after an update keeps the bootloader's screen (seen on 2026-12-11); switch off and on again and the image's own screen appears | Switch off and on |
| Bootloader text stays, `APP Not Programmed` | The file didn't arrive whole, or the image didn't start | Step C |
| Blank or garbled screen, but `vna.py id` answers | The display's set-up is wrong for this panel; USB and the image work | Note it, step C |
| Text on screen, no serial port on the Mac | USB doesn't enumerate | Note the `Clock:` line, step C |
| `NO CRYSTAL` on the screen | The 12 MHz crystal didn't start; no USB without it | Step C |
| Nothing at all, backlight dark | The image hangs before the display | Step C |

## Step C: the way back

Update with the **stock 0.6.0** file, exactly as in step A, and check with `python3 vna.py id`. This works whatever state image 1 or 2 left the analyser in: the bootloader checks the middle button before anything else runs.

## Step D: image 2, the receiver

Only after B and C went well.

1. Update with **image 2**. The screen is image 1's, with `Image: 2, receiver diagnostics`, a `Si5351:` line (it should say `answers on I2C`) and `Last point:`.
2. Gather these, with port 2 left empty unless said otherwise. Each line saves its output to a file in `~/Desktop/image2`:

   ```sh
   mkdir -p ~/Desktop/image2 && cd ~/Projects/nanovna
   python3 -c "import vna; v=vna.NanoVNA(); [print(l) for l in v.command('gains', timeout=10)]" > ~/Desktop/image2/gains.txt
   # Then with each standard on port 1 in turn: open, short, load.
   for s in open short load; do
       read -p "Put the $s on port 1, then press Return " _
       python3 -c "import vna; v=vna.NanoVNA(); [print(l) for f in (10e6, 100e6, 868e6, 2.4e9) for l in v.command(f'ratios {int(f)}', timeout=10)]" > ~/Desktop/image2/ratios-$s.txt
       python3 vna.py sweep --start 1M --stop 3G --points 301 --raw -o ~/Desktop/image2/$s.s2p
   done
   # And the through cable from port 1 to port 2:
   read -p "Connect port 1 to port 2, then press Return " _
   python3 vna.py sweep --start 1M --stop 3G --points 301 --raw -o ~/Desktop/image2/through.s2p
   ```

3. What that settles:
   - **The receiver's third state.** With the open, short and load, A1/A2 and A3/A2 show whether state 3 is the second tap of a bridge (it then changes with the standard) or a leakage reading (it then stays the same). Raw S11 = A1/A2 − A3/A2 should then sit near three distinct points for the three standards.
   - **The detector's direction** (`ifsign`). The open's raw S11 has to turn clockwise on the Smith chart as the frequency rises, because the analyser's own cable adds delay. If it turns anticlockwise, the sign is the other way round, `ifsign -1` corrects it, and the next build changes the default.
   - **The gain steps** in dB, from `gains.txt`.
   - **Against the stock firmware.** The calibration sets you made with VMAT VNA hold the stock firmware's raw open, short and load. Image 2's raw readings of the same standards should agree with them closely if this firmware's receiver arithmetic is the stock one.
4. Image 2 is already usable with VMAT VNA: open the app, make a **new** calibration in it (the old sets were made from the stock firmware's readings and don't fit), and measure with it. The app's "the analyser's own calibration" means nothing with image 2: there is none.
5. Go back with step C when done, or leave image 2 on: the stock firmware can be put back at any time the same way.

## Step E: image 3, sweeps and a calibration in RAM

First run 2026-12-11 (results in firmware-hardware.md). When repeating it: check the load reads 50 Ω before calibrating (its contact was intermittent on 2026-12-11), and after the through check the load and the short still read as during the calibration (raw `vna.py sweep --raw`). About 20 minutes, with the open, short, load and through cable at hand.

1. Update with **image 3** (`build/firmware/image3/update.bin`). After the first start (which may keep the bootloader's screen, as in step B), switch off and on once more: the screen shows `Image: 3, sweeps and calibration (kept in RAM)` and a `Calibration: none` line.
2. Over USB, without the app:

   ```sh
   python3 vna.py id                       # NanoVNA-F_V2 open-0.2.0-i3 <24 hex digits>
   python3 vna.py sweep --start 800M --stop 940M --points 141 --raw -o ~/Desktop/image3-raw.s2p
   ```

3. In VMAT VNA: the Calibrate tool, **In the analyser**, 858 – 878 MHz, 101 points, with the through, **no slot** (a slot is refused, and the app says so). Each standard takes longer than with the stock firmware: the app scans it twice as before, and image 3 then measures it a third time itself (the stock firmware's step only copies the last scan), so about 4 s a standard at 101 points. The analyser's screen shows `Calibration: open short load thru - on (RAM)` at the end.
4. Check the calibration with the standards themselves: with the load on, SWR near 1.0 and return loss above 35 dB; with the open and the short, |S11| near 1 on opposite sides of the Smith chart; with the through, S21 near 0 dB and 0°.
5. Then the antenna, against the same antenna measured with your stock-firmware calibration (redo "868MHz ISM" first, see the bench results): the two sweeps should agree within the noise.
6. What image 3 doesn't do yet: it has no storage (a slot is refused, and the calibration is gone at power-off), and port 2 still overloads below about 20 MHz.

Go back with step C when done.

## Step F: image 4, saved slots (the first image that writes internal flash)

**Done 2026-12-11 evening:** every stage passed (the chip check after the writer was taught this unit's 1 MB chip); results in firmware-hardware.md, "Image 4, the same evening". The analyser is back on stock 0.6.0.

Built and tested on the Mac only. Each stage must pass before the next; stop at the first that doesn't, and go back with step C. Saving into a slot replaces the stock calibration in that slot (the stock firmware then sees it as empty); slots not saved into keep theirs.

1. Update with **image 4** (`build/firmware/image4/update.bin`), then switch off and on once more.
2. **The chip:** `python3 -c "import vna; v=vna.NanoVNA(); print(v.command('info'))"`. The `MCU:` line must say `flash 512 KB`, or `flash 1024 KB` with `IDCODE 0x70050344` (this unit, found on 2026-12-11: a 1 MB chip whose ID matches Artery's AT32F403A). With anything else the writer refuses everything, by design: the first build of image 4 refused this unit's chip until it was added.
3. **The flash itself, outside every slot:** `python3 -c "import vna; v=vna.NanoVNA(); print(v.command('flash test', timeout=10))"` must answer `flash test: ok, ...`. If it says "refused by the chip: write-protected", the chip protects that area: stop there (that is the design working, not a fault).
4. **A save:** make a calibration in the app ("In the analyser", e.g. 858 – 878 MHz, 101 points), choosing **slot 2** (which held nothing on the stock firmware). It must report it kept in slot 2.
5. **Across a power cycle:** switch off and on. Slot 0 is empty, so nothing is calibrated at start. In the app, recall slot 2: the calibration and its range come back; the through or a standard reads as it did.
6. Back to stock with step C: the stock slots 0, 1 and 6 still hold their calibrations; slot 2 reads as empty.

## Step G: averaging (image 4, version 0.4.0)

**Done 2026-12-11 night** (results in firmware-hardware.md, "Averaging, the same night"). With image 4 0.4.0 on and the through connected:

1. Ten corrected sweeps of 858 – 878 MHz, 101 points, at `avg 1`, then at `avg 4` and `avg 16`, through the analyser's own calibration (make one first, slot 2). Compare the spread between sweeps with the stock firmware's (`firmware/bench/2026-12-11/stock-060/through-10-sweeps-858-878.json`: per point 0.017 dB and 0.16° typically). Averaging *n* should divide it by about √*n*: 0.0085 dB at 4, 0.004 dB at 16.
2. The time per sweep at each setting (about 1.3 s, 3.6 s and 14 s at 101 points with S21).
3. A calibration made at `avg 4` and then used at `avg 1`: it should read as well as before, only noisier.

## If something goes wrong

- **The analyser shows only the bootloader's text.** Either the drive was left dirty, or the new image doesn't start. Hold the middle button and switch on: update mode starts whatever the image does. If the drive appears and macOS can read it, run First Aid on it in Disk Utility, then copy the stock `update.bin` onto it again.
- **The drive appears but macOS can't read it.** Stop there and don't erase anything yet. The drive is the analyser's raw storage and can be formatted again, but it has to be in the layout the bootloader expects (one FAT volume from the very start, no partition table), and the command that does that erases whichever disk it is pointed at. Do it together with me, with `diskutil list` checked first so it is certainly the analyser's 16 MB drive.
- **The copy fails ("Bad file descriptor") and the drive disappears.** Seen once, on 2026-12-12, with the copy made a few seconds after the drive appeared. Nothing is flashed from it: the drive held only an empty `._update.bin` afterwards. Start update mode again, wait a few seconds after the drive appears, copy again, and check the copy's checksum against the built file before ejecting.
- **Update mode doesn't start.** Switch off, wait ten seconds, hold the middle button firmly before switching on. The bootloader reads the button before anything else; no image can prevent that.
- **The only thing that can't be undone over USB** is damage to the bootloader itself or the option bytes. Neither image contains code that could do it: the build refuses any image with the flash keys in it.
