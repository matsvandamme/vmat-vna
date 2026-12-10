# Firmware feasibility study (F1)

2026-12-10. Static analysis of SYSJOINT's published NanoVNA-F V2 images. Nothing was flashed and nothing was sent to the device.

Each claim is marked **Established** (read directly in the code, address given), **Inferred** (follows from the code but was not traced end to end) or **Not determined**.

## Verdict

1. **Recovery works by design.** In the bootloader SYSJOINT shipped with 0.2.0 ("Bootloader V2.0"), the middle button is read on every power-on, before the filesystem is touched and before the app is started. Nothing the app controls is consulted first. A bad app at `0x08010000` cannot stop the device from entering update mode.
2. **Two conditions come with that answer.**
   - Whether your unit carries this bootloader build cannot be read over USB. It can be read on the screen: update mode shows a banner starting `Bootloader V2.0`. Looking at that banner writes nothing.
   - The bootloader is not protected against being overwritten. SYSJOINT's own 0.2.0 updater rewrote it from an app. A firmware that writes internal flash below `0x08010000`, or changes the option bytes, could destroy it, and without the programming header that is final.
3. **Recommendation: a new open firmware, not patches to the stock binary.** The stock app has 9.4 KB of flash left and its RAM is full; the 301-point limit is the size of its arrays, so it cannot be patched away. The hardware it drives is recoverable at pin level (table below), and the published source of the original NanoVNA-F bootloader matches this bootloader almost line for line.
4. **Not yet known, and needed before a firmware is written:** the differences between hardware revisions C to I, the meaning of each receiver switch state, and the synthesizer register sequences. These are in the binary; they have not been worked out yet.

Under the project's rules the stop condition for flashing ("question 1 cannot be answered yes") is not met for Bootloader V2.0. It is met for any other bootloader until that one has been analysed.

**Update, 2026-12-10.** The owner held the middle button at power-on and read the first line of the update-mode screen: it says `Bootloader V2.0`. That is the same version text as the bootloader analysed here; as noted in section 1, the same text is strong evidence of the same logic, not proof of the identical build. The owner chose a new open firmware.

## Images analysed

| File | Size | What it is |
|---|---|---|
| `0.2.0/update.all` | 247 860 | Full flash image from `0x08000000`: 64 KB bootloader, then the 0.2.0 app |
| `0.2.0/update.bin` | 52 196 | A small app that rewrites the bootloader from `update.all`, then resets (section 1) |
| `0.2.1` … `0.5.4`, `010` `update.bin` | 161–215 KB | App images, load address `0x08010000` |
| `060/update.bin` | 219 964 | The app on the unit (same build stamp as the device reports), sha256 `1659…8878` |

## 1. Recovery

### What decides between update mode and the app

**Established**, bootloader in `0.2.0/update.all`:

- Reset (`0x08000144`) runs the clock setup and then main (`0x0800D380`). Main sets up clocks, pins, the LCD, SPI1 and timers, waits 100 ms, and calls the decision routine at `0x0800AEFC`. None of this reads a file, a flash flag, a backup register or the option bytes.
- The decision routine reads port C directly:
  - **PC8 high** (the middle button; buttons are active high with pull-downs), still high after 20 ms: update mode (`0x0800DEBC`). It enables the USB pull-up, starts a USB mass-storage device, prints the banner and instructions, and stays there. It does not mount the filesystem and does not touch internal flash.
  - **PC7 or PC9 high**: a parked screen that tells you to use the middle button (`0x08006F1C`). It releases the SPI2 lines and stays there.
  - Otherwise: the update-and-run routine (`0x0800E074`, section 2).
- The only jump to the app is at the end of the update-and-run routine. The button check always comes first.

**Corroboration.** The published source of the original NanoVNA-F bootloader ([flyoob/NanoVNA-F_Boot](https://github.com/flyoob/NanoVNA-F_Boot), `Src/main.c`, commit `56c8259`) has the same structure, messages, page size, stack-pointer test and jump. The V2.0 binary adds `update.all` handling and a larger size limit.

### Can a bad app prevent update mode?

- **Not by crashing, hanging or misconfiguring hardware.** The bootloader runs first after every power-on and sets up what it needs itself. **Established.**
- **Yes, by damaging the bootloader.** It occupies `0x08000000`–`0x0800FFFF`, and nothing in the bootloader write-protects that range (no option-byte code found in it). **Established** that the 0.2.0 updater (`0x0801AE38`) erases and reprograms exactly that range from an app and then resets.
- **Yes, by changing option bytes** (read-out or write protection). **Inferred**; no image does this.
- **Power.** Recovery assumes you can power-cycle the unit with its switch. **Not determined** from code whether power is ever latched by the MCU; PC10, the only candidate seen, is the USB pull-up.

### Do later firmware versions touch the bootloader?

**Established** for all ten app versions (0.1.0 to 0.6.0): each contains exactly one flash-unlock routine, called from three places only, and all three write the settings area far above the app:

| Version | Settings page | Erase-all range |
|---|---|---|
| 0.1.0 – 0.4.0 | `0x08050000` | `0x08050000`–`0x08080000` |
| 0.5.0 – 0.6.0 | `0x08048000` | `0x08048000`–`0x08080000` |

No pointer to these routines exists elsewhere in the 0.6.0 image, so they are not reached indirectly. Only the 0.2.0 updater writes below `0x08010000`.

### Is this the bootloader on your unit?

**Not determined, and not determinable over USB.** The stock shell has 28 commands plus `help` (table at `0x08030584`); none reads memory.

What would settle it without flashing: hold the middle button while switching on. The first line on the screen is `******** Bootloader V2.0   LCD:xxxxxx ********`. The same version text is strong evidence of the same logic, not proof of the identical build.

## 2. Update path

**Established**, routine `0x0800E074`, on every boot without a button held:

1. Mount the FAT filesystem on the SPI flash. **If the mount fails, the routine returns and the device stays at the boot text: the app is not started.**
2. If `update.bin` exists, open it. Otherwise try `update.all` and skip its first `0x10000` bytes, so the bootloader never rewrites itself.
3. Take the size. **If it is larger than `0x40000` (256 KB), skip the update** and go to step 7. The file is left in place.
4. Unlock flash. For each 2 KB chunk: read it, erase the page at `0x08010000 + offset`, program it word by word and compare each word. A mismatch or a flash error ends in an endless blink on PA8.
5. A short read prints an error, locks flash and goes to step 7 with a partly written app. The file is left in place, so the next boot tries again.
6. After a complete write: lock flash, delete the file.
7. If the word at `0x08010000` looks like a stack pointer (`value & 0x2FFE0000 == 0x20000000`), load it and jump to the address at `0x08010004`. Otherwise print `APP Not Programmed !` and stop.

What follows from that:

| Property | Status |
|---|---|
| No signature, checksum or magic number: any image is accepted | Established |
| Only the pages covered by the file are erased | Established |
| A truncated file is flashed as it is, then deleted; the app then probably crashes; recover with the middle button | Established |
| A file over 256 KB is ignored on every boot until removed | Established |
| A file over 229 376 bytes (`0x38000`) overwrites the stock settings and calibration area that starts at `0x08048000` | Established |
| The filesystem on the SPI flash must stay mountable, or the stock bootloader will not start any app | Established |
| A broken filesystem can be repaired from the computer in update mode, because update mode does not mount it | Inferred; the mass-storage read and write routines were not traced to the SPI flash |
| An image for this bootloader must be linked at `0x08010000` with its initial stack pointer in `0x20000000`–`0x2001FFFF` | Established |

## 3. Hardware map

From the 0.6.0 app, cross-checked with the bootloader where both use a pin.

### Clocks and core

| Item | Value | Status |
|---|---|---|
| Crystal | 12 MHz (`HSE_VALUE` constant `0xB71B00`) | Established |
| System clock | 72 MHz: PLL × 6, USB clock = PLL / 1.5 (`0x0801B200`) | Established |
| ADC clock | PCLK2 / 6 | Established |
| RTOS | FreeRTOS, 1 kHz tick from SysTick; tasks `Task001`, `TaskCmd`, timer service | Established |
| HAL time base | TIM4 | Inferred |
| RAM | 64 KB assumed; initial stack `0x2000FF50`; highest static address seen `0x2000F024` | Established |
| Debug port | The app leaves SWD enabled and disables JTAG (`0x08013088`) | Established |
| MCU variants | The boot screen prints an "MCU ID" read from the core's ROM-table ID registers (`0x08011F0C`), so more than one MCU make is expected | Established that it is read; which values occur is not determined |

### Pins

| Pin | Function | Evidence | Confidence |
|---|---|---|---|
| PA2 | LCD backlight PWM (TIM2 channel 3, 500 Hz, duty from settings) | `0x0801A710`, `0x0801E34C` | Medium |
| PA5, PB0, PC3, PC4 | Receiver path switches, four lines, a different pattern per measurement state | `0x0802C994`, `0x0801A0B4` | High that they are the switches; which state is which is not determined |
| PA6 | IF input, ADC1 channel 6, free-running with DMA1 channel 1 | `0x0801A280`, `0x08012304` | High |
| PA7, PB1 | Source select: PA7 = 1, PB1 = 0 below 135 MHz (Si5351); reversed above (ADF4350) | `0x08011D10` | High |
| PA8 | Indicator: high during a sweep, blinks on flash errors | `0x0802C994`, `0x08025E28` | Medium (LED or similar) |
| PA9 | Reset line of the SPI2 companion chip | `0x0801A108` | High |
| PA10 | Beeper, TIM1 channel 3, 1 kHz | `0x0801A664`, `0x0801E34C` | Medium |
| PA11, PA12 | USB | Standard for this MCU | Inferred |
| PB3, PB4, PB5 | SPI1 remapped (clock, in, out): SPI flash and touch controller | `0x08013EB8` | High |
| PB6 | Interrupt input, falling edge, pull-up: touch pen | `0x0801A3D0` | Medium |
| PB8, PB9 | Bit-banged I2C (open-drain) to the Si5351 | `0x08014DD0`–`0x08014EB0` | High |
| PB12 | Chip select of the SPI2 companion chip | `0x08011E64` | High |
| PB13, PB14, PB15 | SPI2 clock, in, out | `0x08013EB8` | High |
| PC0 | Battery voltage, ADC2 channel 10 | `0x0801A2DC`, `0x080229F4` | High |
| PC1, PC2 | Two-bit band and gain select, also stepped by the automatic gain logic | `0x08011DE8` | High that it is a 4-state select; what it switches is not determined |
| PC7, PC8, PC9 | Buttons, active high; PC8 is the middle one | `0x0801A3D0`, bootloader `0x0800AEFC` | High |
| PC10 | USB pull-up enable | bootloader `0x080076E8`, app `0x08027B64` | High |
| PD3 | Input, purpose unknown | `0x0801A3D0` | Not determined |
| PD6 | Touch controller chip select (XPT2046-style commands `0xD0`, `0x90`) | `0x0801B834`, `0x0801B88C` | High |
| PD12 | Ready line of the SPI2 companion chip | `0x08011E64` | High |
| PD13 | LCD reset | `0x0802A028` | High |
| PD0, 1, 4, 5, 7–11, 14, 15 and PE7–15 | LCD on the FSMC bus, bank 1, 16 data lines; command at `0x60000000`, data at `0x60020000` | `0x080147A0`, `0x0801A34C` | High |
| PE1 | SPI flash chip select | `0x0801CCB4` | High |
| PE2, PE3, PE4 | First ADF4350: latch, data, clock, bit-banged | `0x0801D0A8` | High |
| PE3, PE5, PE6 | Second ADF4350: data (shared), clock, latch | `0x0801D110` | High |
| PB11 | Output, bootloader only | bootloader `0x08007380` | Not determined |

### Other hardware facts

- **LCD.** The controller answers ID `00 80 00`, matching your `LCD_ID` reply and the NT35510 driver in the open ancestor. The code also handles two other panel IDs, and a file `lcd.txt` on the SPI flash can force a variant (`0x0802A028`). **Established.**
- **Companion chip on SPI2.** A device with its own reset and ready lines answers framed packets. **Established:** the `SN` command prints eight bytes read from it (`0x08021814`), and `cal done` sends it the open, short and load readings of every point and stores the 24 bytes it returns as the error terms (`0x0801F224`). **Inferred:** it is a copy-protection co-processor. A new firmware does not need it, because the calibration maths is public.
- **Hardware revisions.** The boot screen prints `Rev.C` to `Rev.I`, chosen by an index read from port C pins at start-up (`0x08026C4C`). **Not determined:** which pins, and what differs between revisions.
- **Interrupts in use (0.6.0).** DMA1 channels 1, 2, 3, 4 and 6, USB low priority, EXTI 5–9 (buttons and touch), TIM4, TIM6, TIM7, plus the system exceptions. **Established** from the vector table.

## 4. RF chain and timing

**Established** unless marked.

- **Sources.** Below 135 MHz the Si5351 is used, programmed with the frequency and the IF offset (`0x0802B850`). From 135 MHz up, the two ADF4350s are programmed over their bit-banged buses to *f* and *f* + 12 kHz. A further band boundary sits at 2.5 GHz (`0x08011D10`).
- **Sampling.** One IF signal on PA6 is digitised by ADC1 running continuously into a 300-sample circular buffer. TIM6 fires at 12 kHz; its handler (`0x0801B2F8`) copies the newest 50-sample block and correlates it with a sine and cosine table (`0x0802B6C0`).
- **A second mode** uses a 6 kHz IF, 100-sample blocks and TIM7 at 2 kHz (`0x08020C24`). The frequency threshold for it reads as about 17 kHz, below the 50 kHz minimum. **Not determined** when it applies.
- **One point** (`0x0802C994`):
  1. Program the source and wait one RTOS tick (up to 1 ms).
  2. Restart the ADC transfer and set the band switches.
  3. Three receiver states in turn. Each discards 4 blocks and sums 14, which is 1.5 ms, with the CPU waiting in a loop.
  4. If S21 is needed: switch over, wait one tick, then a fourth state of the same length. This state watches for clipping or a weak signal, steps the gain on PC1/PC2 and starts over when it does.
  5. Combine the sums, apply the calibration, update the screen for that point, poll touch and buttons.
  6. Repeat steps 2 to 5 for the averaging count, then go to the next point.
- **Where the 15 ms goes.** The fixed waits add up to about 8 to 9 ms. The remainder is synthesizer programming through individual pin writes, the ADC restart, drawing and input polling. **Inferred** from the code; the split was not measured.
- **Why 301 points is slower per point.** **Not determined.** No branch on the point count was found in the sweep loop.

## 5. Stored data

| Data | Where | Status |
|---|---|---|
| Settings | Internal flash page at `0x08048000`, 40 bytes with a magic number and checksum (`0x08022B38`) | Established |
| Calibration slots 0–6 | Internal flash from `0x08048800`, 30 KB apart, 26 680 bytes each (`0x0801FD40`, table at `0x08030A38`) | Established |
| Serial number | Not stored: read from the SPI2 companion chip each time | Established |
| Screenshots, Touchstone and CSV files, `beep_off.txt`, `lcd.txt`, `update.bin` | FAT filesystem on the SPI flash | Established |
| Touch calibration | Not located | Not determined |

- **An app update does not disturb settings or calibration** as long as the image stays under 229 376 bytes. 0.6.0 is 219 964 bytes.
- The settings layout moved between 0.4.0 and 0.5.0, so calibrations saved by one are not readable by the other. **Inferred** from the changed addresses.
- `clearconfig 1234` erases `0x08048000`–`0x08080000` (`0x08021214`, `0x08020DFC`). **Established.**

Internal flash as the stock firmware uses it, assuming a 512 KB part:

| Range | Use |
|---|---|
| `0x08000000`–`0x0800FFFF` | Bootloader, 64 KB, almost full |
| `0x08010000`–`0x08045B3B` | App 0.6.0 |
| `0x08045B3C`–`0x08047FFF` | Free, 9.4 KB |
| `0x08048000`–`0x080487FF` | Settings |
| `0x08048800`–`0x0807CFFF` | Seven calibration slots |
| `0x0807D000`–`0x0807FFFF` | Unused, 12 KB |

## New firmware or patches

**Patching the stock binary**

- Room: 9.4 KB of flash before the settings page; RAM is committed up to the stack.
- 301-point limit: the check is in the `scan` handler (`0x080220BC`, points − 11 must not exceed 290). The measurement arrays at `0x200070BC` are laid out for exactly 301 points, and so are the calibration slots. Raising the limit means relocating arrays that do not fit. **Not feasible as a patch.**
- Raw scan output: feasible in principle. The handler prints from the arrays after the sweep has applied the calibration, so a new mask bit would have to suppress the correction for that sweep. The exact flag was not located.
- Faster screenshot: the handler is at `0x08020EB0`; it was not analysed.
- A patched SYSJOINT binary cannot be published.

**A new open firmware**

- Buses and pins are known to the level of the table above.
- Still to recover from the binary: synthesizer register sequences (`0x0801CEDC`, `0x0802C138`), the receiver state table, the gain logic, the LCD init tables for the three panel variants, and the revision differences.
- It can use the whole 224 KB app region and its own storage layout. If it grows past 229 376 bytes it overwrites the stock settings area, which matters only when going back to stock.
- It must keep the FAT filesystem mountable and must contain no code path that writes internal flash below `0x08010000` or the option bytes.
- How much of the stock code matches the open ancestors was not measured. Same toolchain layout, same shell command set and same settings scheme are visible; the RF side follows the NanoVNA V2 design.

## Open questions

| Question | What would settle it |
|---|---|
| Does the unit run Bootloader V2.0? | Reading the banner in update mode on the device screen |
| What differs between revisions C to I, and which is this unit? | The boot screen's `Hardware:` line, then tracing the revision index through the app |
| Which receiver state is reference, reflection, through? | Tracing how the four accumulators are combined (`0x08024AB8`, `0x0801F99C`) |
| Synthesizer register values and lock waits | Decompiling `0x0801CEDC`, `0x08011598`, `0x0802C138` in detail |
| Why 301 points is slower | Timing sweeps of 250 to 301 points on the device and comparing with the code |
| Does update mode expose the raw SPI flash so a broken filesystem can be reformatted? | Tracing the bootloader's mass-storage read and write routines |
| What is the SPI2 companion chip? | Reading its marking, which needs the case open; not needed for a new firmware |
| Is flash write protection or read-out protection set on the unit? | Not readable over USB |

## How this was done

- REA 7.1.0 (`inspect-firmware-vector-table`, `inspect-firmware-mmio`, `decompile-all`) on the raw images with Ghidra 12.2.
- REA's raw-image session starts from the reset vector only and found 677 functions in the 0.6.0 app. A direct Ghidra headless run with a seeding script (interrupt vectors, and pointer-table targets that begin with a push) found 827. All ten app versions, the bootloader and the updater were analysed this way.
- Constants behind the decompiler's data labels were resolved with a script and named against the STM32F103 register map.
- The open ancestors `flyoob/NanoVNA-F` and `flyoob/NanoVNA-F_Boot` were used for comparison only.
- Not done: no emulation, no device access, no check of the mass-storage backend, no analysis of the F V3 image.
