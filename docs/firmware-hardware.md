# Hardware reference for a new firmware (F1b)

2026-12-10. Second pass of static analysis, after [firmware-study.md](firmware-study.md). Nothing was flashed and nothing was sent to the device for it; the "Bench results" section was added on 2026-12-11, after the open firmware's first run on the unit. Sources: SYSJOINT's 0.6.0 app image (the build on the unit), the bootloader inside the 0.2.0 full-flash image ("Bootloader V2.0"), the chips' public datasheets, and the open ancestors for names.

Status words: **Established** (read in the code, address given), **Inferred** (follows from the code or a datasheet but not traced end to end), **Not determined**. Addresses are in the 0.6.0 app unless they start with `0x0800`, which is the bootloader.

## What is solid, what is open

Solid enough to code against:

- Clocks, and the sample timing of the receiver: 300 kS/s ADC, 12 kHz IF, Hann-windowed correlation over two IF cycles.
- The four receiver states, their pin patterns, and the arithmetic that turns them into S11 and S21.
- Both synthesizer paths: every ADF4350 register value and the frequency arithmetic; the Si5351 driver, which is the published one with a 24 MHz reference.
- The display: bus, timing, ID read and the complete init sequence for the unit's panel.
- Touch, buttons, backlight, beeper, battery sense.
- Storage: a FAT volume on the raw SPI flash from offset 0 with 512-byte sectors; where the stock settings, touch calibration and calibration slots live.
- USB descriptors, and how the bootloader hands over to the app.

Open, in order of how much they matter:

1. ~~What the third port-1 receiver state physically is.~~ Settled on the bench on 2026-12-11: a leakage reading that doesn't depend on the port ("Bench results").
2. ~~What the four positions of the gain select (PC1, PC2) are in dB.~~ Measured on 2026-12-11 ("Bench results").
3. ~~Which of PB8/PB9 is the I2C clock, and the Si5351's start-up register table.~~ Settled on 2026-12-11 (section 2).
4. Why 301 points is slower per point in the stock firmware (measured on the unit on 2026-12-11: it depends on range and step, not on the point count alone; see docs/device-protocol.md).
5. Whether the receiver needs the low-frequency fudge factors the stock firmware applies below 7.5 MHz.

Three corrections to the first study:

- The ADC runs at 300 kS/s, not faster: PCLK2 is 36 MHz and the ADC clock is 6 MHz.
- The revision label on the boot screen is not a hardware detection (section 3).
- Touch calibration is stored in the settings page (section 6), and update mode does expose the raw SPI flash (section 6).

## 0. Clocks and start-up

| Item | Value | Status |
|---|---|---|
| Crystal, PLL | 12 MHz HSE, PLL × 6, SYSCLK 72 MHz | Established (`0x0801B200`) |
| AHB / APB1 / APB2 | 72 / 36 / 36 MHz; timers on both APB buses run at 72 MHz | Established |
| ADC clock | PCLK2 / 6 = 6 MHz | Established |
| USB clock | PLL / 1.5 = 48 MHz | Established |
| RTOS tick | 1 kHz (SysTick reload = core clock / 1000) | Established (`0x0802F390`) |
| Delay wrapper | The app's delay call `0x0802A2E8(n)` waits `max(1, n / 4)` ticks, so "2" means one tick and "400" means 100 ms | Established |
| Watchdog | None, in the bootloader or the app | Established (no IWDG access in either) |

Hand-over from Bootloader V2.0 (`0x0800E074`, end): it checks `(word at 0x08010000 & 0x2FFE0000) == 0x20000000`, **masks interrupts**, loads the stack pointer from `0x08010000` and jumps to the address at `0x08010004`. **Established.** A new firmware therefore starts with interrupts masked, the vector table register still pointing at the bootloader, the PLL already running and the bootloader's peripherals (LCD bus, SPI1, timers) still configured. It must set the vector table to `0x08010000`, bring peripherals to a known state and unmask interrupts itself; the stock app sets the vector table at `0x0801B2E8`.

## 1. One measurement point

### Receiver states

One IF signal reaches ADC1 on PA6. Four switch states are measured one after another (`0x0802C994`, `0x0801A0B4`). The state number is the firmware's own.

| State, in order of measurement | PC3 | PC4 | PB0 | PA5 | Accumulator | Role |
|---|---|---|---|---|---|---|
| 3 | 1 | 0 | 0 | 1 | A3 | Port 1, subtracted from A1 (see below) |
| 2 | 0 | 1 | 0 | 1 | A2 | Reference: every result is divided by it |
| 1 | 0 | 0 | 0 | 1 | A1 | Port 1 reflection |
| 4 | 0 | 0 | 1 | 0 | A4 | Port 2 (through); only when S21 is wanted |

**Established:** the patterns, the order, and the combination (`0x0801F99C`):

- `S11 raw = A1 / A2 − A3 / A2`
- `S21 raw = A4 / A2`, then scaled by the gain step in use (below) and by a fixed factor (0.5 below 1.9 GHz, a slope above; `0x0801E59C`).

**Inferred:** PC3 and PC4 are the two control bits of one SP4T switch (the teardown shows several "8641" SP4T parts) that selects the coupler's outputs, and PB0/PA5 choose between the port-1 side and port 2. **Not determined:** whether state 3 is the second tap of a bridge, so that the difference is the reflected wave, or a leakage reading with the input parked. Either way the arithmetic above is what the stock firmware feeds into calibration, and a new firmware can use the same three ratios.

Below 5 MHz and below 7.5 MHz the stock firmware also applies real-valued polynomial factors to `A1/A2` and `A3/A2` before subtracting (`0x0801F99C`). **Not determined** whether a new firmware needs them: they are fixed functions of frequency, so an open/short/load calibration made afterwards should absorb them, but that is to be verified on hardware.

### Sampling and detection

| Item | Value | Status |
|---|---|---|
| ADC | ADC1, channel 6 (PA6), continuous, software start, 7.5-cycle sample time: 20 ADC clocks per conversion = **300 kS/s** | Established (`0x0801A280`) |
| Buffer | DMA1 channel 1, circular, 300 samples (1 ms). Stopped and restarted before every repetition of a point (`0x08020C24`) | Established |
| IF | 12 kHz: the LO is programmed 12 kHz above the stimulus. 25 samples per IF cycle | Established |
| Detector clock | TIM6, prescaler 1, period 2999: 12 kHz, one interrupt per IF cycle (`0x0801A784`) | Established |
| Per interrupt | Reads the DMA counter, copies the newest 50 samples (two IF cycles; successive blocks overlap by half) and correlates them with a 50-entry table of int16 pairs at `0x08030970` (`0x0801B2F8`, `0x0802B6C0`) | Established |
| Table | A **Hann-windowed** sine and cosine with two cycles in 50 samples, peak about 32 000. Its DC term is zero, so the ADC offset drops out | Established (computed from the table) |
| Arithmetic | Each product is shifted right 4 bits, summed as int32 per block, converted to float and added to the state's accumulator | Established |
| Per state | A counter starts at −4: four interrupts are skipped (0.33 ms settling), then 14 blocks are summed (1.17 ms). **1.5 ms per state** | Established |
| Waiting | The task spins on a flag set by the interrupt | Established |
| Averaging | The whole four-state measurement is repeated for the averaging count and the ratios are averaged | Established |

A second mode (6 kHz IF, 100-sample blocks, TIM7 at 2 kHz, 100-entry plain sine table at `0x080307E0`) is selected only below 17 kHz, so it never runs in the 50 kHz to 3 GHz range. **Established** (`0x08020C24`, `0x08020CC4`).

### Gain select (PC1, PC2)

| Index | PC1 | PC2 | Set as the starting value when |
|---|---|---|---|
| 0 | 0 | 0 | below 135 MHz |
| 1 | 0 | 1 | 135 MHz to 2.5 GHz |
| 2 | 1 | 0 | above 2.5 GHz |
| 3 | 1 | 1 | only reached by the automatic step |

- **Established** (`0x08011DE8`, `0x08011D10`): the table, and that states 1 to 3 always run at the band's starting index.
- **Established** (`0x0801B2F8`): during state 4 only, if any sample equals 4095 or is below 101 the index is stepped down and the state restarts; if the finished state's magnitude is below a threshold (about 1.3 × 10⁸ in accumulator units) the index is stepped up, to at most 3, and the state restarts.
- **Established** (`0x0802A778`): at start-up the firmware tunes both synthesizers to 2.6 GHz, measures the reference state at each of the four indices and stores the four relative gains; S21 is multiplied by `gain[index used] / gain[band's index]` (`0x08024AB8`).
- **Inferred:** this is the baseband amplifier's gain (the teardown names a GS8722 op-amp after the mixer). **Not determined:** the gain of each step in dB, and whether index order is monotonic.

### Sequence and time for one point

1. Program the source (section 2), then wait one tick (0 to 1 ms).
2. For each repetition: restart the ADC transfer, set the band lines and the starting gain, measure states 3, 2, 1 (4.5 ms).
3. If S21 is wanted: switch to port 2, wait one tick, measure state 4 (1.5 ms, more if the gain steps).
4. Combine, apply the device calibration (`0x0801E72C`) and electrical delay (`0x0801E62C`), draw, poll touch and buttons.

The fixed waits come to 6 to 8 ms of the roughly 15 ms measured per point; the rest is spread over synthesizer bit-banging through a pin-write call per edge, software floating point (the MCU has no FPU), drawing and input polling. **Inferred**; not measured.

**Why 301 points is slower: Not determined.** The sweep loop has no branch on the point count. A new firmware is not bound by it.

## 2. Synthesizers

### Which source when

| Frequency | Stimulus | LO | PA7 | PB1 |
|---|---|---|---|---|
| below 135 MHz | Si5351 CLK1 at *f* | Si5351 CLK0 at *f* + 12 kHz | 1 | 0 |
| 135 MHz and above | ADF4350 no. 1 at *f* | ADF4350 no. 2 at *f* + 12 kHz | 0 | 1 |

- **Established:** the changeover is at exactly 135 000 000 Hz (`0x0802B850`, `0x08011D10`), the PA7/PB1 patterns, and that the chips not in use are switched off (below).
- **Established:** no. 1 is the stimulus: the signal-generator routine (`0x08011700`) sets output power and enable on no. 1 only. That no. 2 is the LO follows from it being programmed 12 kHz higher.
- No harmonics are used anywhere in 50 kHz to 3 GHz. **Established:** every range uses a fundamental output.

### ADF4350 (two chips, bit-banged)

Bus: 32 bits, MSB first, data on PE3 (shared), clock rising edge, then a high pulse on the latch. No. 1: clock PE4, latch PE2 (`0x0801D0A8`). No. 2: clock PE5, latch PE6 (`0x0801D110`). **Established.**

Initialisation (`0x08011598`), the whole list written twice to each chip:

| Register | No. 1 | No. 2 | Meaning |
|---|---|---|---|
| R5 | `0x00400005` | same | Digital lock detect on the LD pin |
| R4 | `0x00A5503C` | `0x00A55024` | Fundamental feedback, band-select clock divider 85, RF output on; output power code 3 (+5 dBm) on no. 1 and 0 (−4 dBm) on no. 2 |
| R3 | `0x00000033` | same | Clock divider 6, clock-divider mode off |
| R2 | `0x04005E42` | same | R counter 1, no doubler, no divide-by-2, charge pump code 15, positive phase detector, fractional-N lock detect |
| R1 | `0x08003E81` | same | 8/9 prescaler, **MOD = 2000** |
| R0 | `0x00008000` | same | Placeholder |

Frequency (`0x0801CEDC`), **Established**:

- The target is taken in whole kHz (`f / 1000`); no. 2 gets `f_kHz + 12`. Nothing is written if the value is unchanged.
- Output divider by target: above 2 200 000 kHz ÷1, above 1 100 000 ÷2, above 550 000 ÷4, above 275 000 ÷8, above 134 000 ÷16, above 68 750 ÷32, else ÷64. Divider-select codes 0 to 6.
- `x = (f_kHz × divider) / 12` (integer division), `INT = x / 2000`, `FRAC = x mod 2000`.
- With R = 1 and MOD = 2000 this means a **24 MHz phase-detector frequency** and a 12 kHz step at the VCO, so the output step is 12 kHz above 2.2 GHz, 6 kHz down to 1.1 GHz, 3 kHz down to 550 MHz, and so on. The two chips always differ by exactly `divider` steps, which is exactly 12 kHz at the output.
- Per change, two writes per chip: **R4** = `0x00A55034` (output power code 2, +2 dBm) below 1 200 000 kHz or `0x00A5503C` (+5 dBm) from there up, with bits 22:20 replaced by the divider code; then **R0** = `(INT << 15) | (FRAC << 3)`.
- There is no explicit lock wait: the next thing is the one-tick wait of step 1 above, and each state skips its first 0.33 ms.
- Below 135 MHz both chips get R0 = `0x00000000` and R4 = `0x00000004` (output off) once (`0x0801E314`).

**Inferred:** the 24 MHz reference is the same 24 MHz source that clocks the Si5351 (next section). **Not determined:** whether it is a crystal or a TCXO. The band-select clock (24 MHz / 85 = 282 kHz) is above the ADF4350 datasheet's 125 kHz limit; the stock firmware runs that way regardless.

Signal-generator mode (`0x08011700`): R4 of no. 1 = `0x00855004 | (power level 0..3) << 3 | divider code << 20`, plus `0x20` when the output is enabled.

### Si5351 (MS5351M), bit-banged I2C

- I2C on PB8/PB9, open-drain, write address `0xC0` (7-bit `0x60`). **Established** (2026-12-11): **PB8 is the clock (SCL), PB9 the data (SDA).** The byte writer `0x08014DD0` puts each bit on PB9 (pin mask `0x200`, MSB first), then pulses PB8 (`0x100`) high and low, and releases PB9 after the eighth bit; start `0x08014E38` drops PB9 while PB8 is high, stop `0x08014E7C` raises PB9 while PB8 is high, and the acknowledge read `0x08014EB0` raises PB8 and samples PB9. Pins are written through BSRR (`0x08012FCE`) on GPIOB (`0x40010C00`).
- Bus speed: the delay between edges (`0x08014DC4`) is a two-iteration loop, so the clock runs near 1 MHz, above the Si5351's 400 kHz rating. **Established** that the stock firmware does this; a new firmware may run slower.
- Register writes go through `0x08026D7C` (one register) and `0x08026DC0` (a run of registers): start, address byte, register, data, stop; a missing acknowledge ends the transfer with a stop. **Established.**
- The driver is the published one from `ttrftech/NanoVNA` (`si5351.c`), register for register, with a **24 MHz** reference (`0x0802C07C`, constant 24 000 000). **Established.**
- `0x0802C138(f, 12000, drive)`: CLK0 = *f* + 12 kHz, CLK1 = *f*, drive strength code 0 (2 mA).
  - Up to 100 MHz: PLL fixed at 768 MHz (32 × 24 MHz), fractional output dividers. Output R divider ÷64 up to 500 kHz and ÷8 up to 4 MHz.
  - 100 to 150 MHz: PLL = 6 × output, integer divider 6. (Above 150 MHz, divider 4; never reached, since the changeover is at 135 MHz.)
  - In the upper two bands CLK2 is set to 8 MHz, as in the open driver, where it clocked an audio codec. **Not determined** whether anything uses it on this board.
  - When the band changes: PLL reset (register 177 = `0xAC`), outputs re-enabled, one-tick wait.
- Switching on (`0x0802C030`): register 16 = `0x4C`, register 3 = `0x00`. Switching off for the ADF range (`0x0802C00C`): register 3 = `0xFF`, register 16 = `0x80`.
- Start-up table, written by `0x0802C054` from a length-prefixed list at `0x0803079C`. **Established** (2026-12-11), in order:

  | Registers | Value | Meaning |
  |---|---|---|
  | 3 | `FF` | all outputs disabled |
  | 16–18 | `80 80 80` | CLK0–CLK2 powered down |
  | 183 | `C0` | crystal load 10 pF |
  | 26–33 | `00 01 00 0E 00 00 00 00` | PLL A: P3 = 1, P1 = 3584, P2 = 0, i.e. ×32 = 768 MHz from 24 MHz |
  | 34–41 | the same | PLL B ×32 |
  | 177 | `A0` | reset PLL A and B |
  | 58–65 | `00 01 00 32 00 00 00 00` | MultiSynth 2: P1 = 12800, divider 104 |
  | 18 | `6C` | CLK2 on, integer mode, from PLL B, MultiSynth source, 2 mA |
  | 3 | `00` | outputs enabled |

  This is the table of the published `ttrftech/NanoVNA` driver, register for register; CLK2 comes out at 768 / 104 = 7.38 MHz. **Not determined:** whether anything on this board uses CLK2.

## 3. Hardware revisions

- The boot screen prints `Hardware: <label> (<MCU ID>)`. The label comes from a table of seven strings, `Rev.C` to `Rev.I`, indexed by one byte. **Established** (`0x0802E5C4`; table recovered from the image's compressed data section).
- That byte is set once at start-up by a routine that reads **PC7 three times** and packs the three readings into bits 0 to 2 (`0x08026C4C`). PC7 is a button. With no button held the index is 0 and the label is `Rev.C`. **Established**, and the routine is identical in every published version from 0.1.0 to 0.6.0.
- The index is used nowhere else. **Established:** the 0.6.0 app has no code path that depends on it.
- So the published firmware does not distinguish hardware revisions, and the label says nothing about the board. What it does adapt to: the LCD panel ID (section 5), and it prints an MCU ID read from the core's ID registers (`0x08011F0C`), which suggests more than one MCU make is in the field. **Inferred.**
- What would tell more about a given unit, without flashing: the `Hardware:` line and MCU ID on the boot screen (also visible in a screenshot taken right after power-on, if the shell is up in time), and `LCD_ID`, which this unit answers with `008000`.

## 4. Companion chip on SPI2

| Item | Value | Status |
|---|---|---|
| Bus | SPI2 master, 8-bit, mode 0, software chip select; PB13 clock, PB14 in, PB15 out | Established (`0x0801A618`, `0x08013EB8`) |
| Chip select | PB12, active low | Established |
| Reset | PA9: high, low for 10 ms, high, 10 ms (`0x0801A108`) | Established |
| Ready line | PD12, input. High before a command is sent, low when the answer is ready | Established |

Traffic, all of it:

- **Identity** (`0x08011E64`): reset, wait for ready, send 7 bytes `00 05 00 00 00 00 11`, wait for the ready line to drop, read 33 bytes. Eight of them are printed as the serial number. Used by the `SN` command, the boot screen, and a serial-number screen shown when PC9 is held at power-on (`0x0802BE50`). If the chip does not answer, the boot screen simply leaves the line out.
- **Calibration** (`0x0801F224`, on `cal done`): for every sweep point, a command packet with code 7 carrying 24 bytes (the open, short and load readings as three complex floats; packet builder `0x0801A1E0`), then a read of 24 bytes (`0x0801A154`) preceded by a two-byte status that must be `90 00`. The answer is stored as that point's error terms.

**Inferred:** it is a small security processor that holds part of the calibration algorithm, the usual way such boards are protected against cloning (the `90 00` status word is the smart-card convention). **Not determined:** its type.

For a new firmware: nothing else in the app depends on it. Keep PB12 high and it stays deselected; the error-term maths is public and is already implemented in this project's `vnacal.py`. The only thing lost is the serial number, unless the identity request above is reproduced.

## 5. Display, touch, backlight

### Bus

| Item | Value | Status |
|---|---|---|
| Interface | FSMC bank 1 (NE1), 16-bit data, register select on address line A16: command word at `0x60000000`, data word at `0x60020000` | Established (`0x0801A34C`, `0x0802A028`) |
| Timing | Address setup 2, address hold 2, data setup 5 HCLK cycles, mode A, write enabled | Established |
| Pins | PD0, 1, 4, 5, 7, 8, 9, 10, 11, 14, 15 and PE7 to PE15 as FSMC | Established (first study) |
| Reset | PD13: low 10 ms, high 10 ms | Established |
| Other | The app also sets bit 10 of the AFIO remap register 2 (releases the FSMC NADV pin) | Established |

### Panel identification

Commands are 16-bit, NT35510 style: high byte = register, low byte = parameter index. The app reads registers `0x0400`, `0x0401`, `0x0402` into three ID bytes and picks one of six init routines (`0x0802A028`). **Established.**

| ID bytes | Routine |
|---|---|
| any, `82`, any | `0x08017260` |
| `A0`, `80`, any | `0x080162BC` |
| `00`, `80`, `00` | **this unit.** `0x08019110`, unless a file `lcd.txt` containing `1` exists on the SPI flash, then `0x08014EFC` |
| `00`, `40`, `00` | `0x08015D70` |
| `B0`, `80`, `00` | `0x0801817C` |
| anything else | `0x08019110` |

### Init sequence for this unit's panel (`0x08019110`)

Register, then its parameter bytes. **Established** (extracted with `firmware/tools/lcd_init_table.py`).

```
F0: 55 AA 52 08 01            (manufacturer command set, page 1)
B0: 0D 0D 0D    B1: 0D 0D 0D    B2: 00 00 00
B6: 44 44 44    B7: 34 34 34    B8: 34 34 34
BF: 01          B3: 0F 0F 0F    B9: 34 34 34
B5: 08 08 08    C2: 03          BA: 34 34 34
BC: 00 78 00    BD: 00 78 00    BE: 00 64
D1: 00 33 00 34 00 3A 00 4A 00 5C 00 81 00 A6 00 E5 01 13 01 54 01 82 01 CA 02 00
    02 01 02 34 02 67 02 84 02 A4 02 B7 02 CF 02 DE 02 F2 02 FE 03 10 03 33 03 6D
D2 to D6: the same 52 bytes as D1
F0: 55 AA 52 08 00            (page 0)
B5: 50          B1: CC 00       B6: 05          B7: 77 77
B8: 01 03 03 03                 BC: 02 00 00    BD: 01 84 1C 1C 00
C9: D0 02 50 50 50
36: 60                        (orientation: landscape, 800 x 480)
35: 00                        (tearing-effect line on)
FF: AA 55 25 01               FC: 16 A2 26
3A: 06, then 3A: 55           (16 bits per pixel, RGB565)
11                            (sleep out), wait 50 ms
29                            (display on), wait 50 ms
```

### Drawing

- Window: registers `2A00`..`2A03` = x start high, low, x end high, low; `2B00`..`2B03` the same for y; then `2C00` and the pixel words. **Established** (`0x08029F8C`, `0x0802B7DC`).
- Read-back of a pixel exists (`0x0802A018`); the stock UI works on a 400 × 240 logical grid and doubles coordinates.
- Backlight: PA2, TIM2 channel 3, 500 Hz PWM (first study; medium confidence).

### Touch

- XPT2046-style controller on SPI1 (remapped to PB3 clock, PB4 in, PB5 out), chip select PD6, pen interrupt PB6 (falling edge, pull-up). **Established.**
- Readings: send `0xD0`, read two bytes, value = `4095 − (word >> 3)`; send `0x90`, read two bytes, value = `word >> 3` (`0x0801B834`, `0x0801B88C`). **Established.**
- Calibration is four int16 values: the raw reading at the first calibration point (x, y), and the raw units per 16 logical pixels (x, y), computed from two touches 336 and 176 logical pixels apart (`0x0802D0E0`) and applied as `(raw − origin) × 16 / scale` (`0x0802D77C`). Defaults in the image: 440, 656, 158, 259. **Established.**
- They are stored in the settings page, not separately (section 6).

## 6. Storage

### SPI flash

| Item | Value | Status |
|---|---|---|
| Bus | SPI1 (shared with touch), chip select PE1 | Established |
| Commands seen | `0x90` read ID, `0x03` read, `0x20` erase 4 KB sector; a fourth address byte is sent only if the ID is `0xEF18` | Established (`0x0801CCB4`, `0x0801CC40`, `0x0801CBE0`) |
| Size | **2 MB on this unit**: the chip answers ID `0xEF14` (Winbond W25Q16, 16 Mbit), and a read of all 16 MB (open firmware `drive read`, 2026-12-12) gives the same 2 MB eight times: the chip ignores address bits 21–23. The 16 MB is only what the software says: the boot sector's 32 768 sectors, the app's disk driver (`0x0801CB2C`), the bootloader's USB drive with 32 767 blocks (`0x080085FA`). A write to sector *n* ≥ 4096 lands on sector *n* mod 4096, over the boot sector, the FAT or the root | Established |
| Volume, as formatted | FAT16, 1 sector a cluster, 1 reserved sector, **one** FAT of 135 sectors (sectors 1–135), 512 root entries (sectors 136–167), data from sector 168: cluster *c* is sector 166 + *c*, so only clusters 2–3929 exist. The 4 KB erase block 0 holds the boot sector and FAT sectors 1–7 (clusters 0–1791) | Established (copy in `build/drive/`) |
| After an update | The bootloader deletes `update.bin` and frees its clusters: every cluster in use is reachable from a file or folder | Established |
| Layout | **One FAT volume starting at flash offset 0.** Sector *n* is at byte `n × 512`. Writes go through a 4 KB read-erase-write buffer | Established |
| Update mode | The bootloader's USB drive maps blocks straight onto the flash (`0x08008638`, `0x08008666`) without mounting anything. A damaged filesystem can therefore be reformatted from a computer | Established |

Files the stock firmware uses: `update.bin` and `update.all` (bootloader), `lcd.txt`, `beep_off.txt`, `dark_mode.txt`, `callsign.txt` (flags and text read at start-up), `/file/SJnnnnnn.s1p` and `.s2p`, `/csv/SJnnnnnn.csv`, and screenshots. **Established** from the strings and their users.

### Internal flash, as the stock firmware uses it

| Range | Content | Status |
|---|---|---|
| `0x08048000`, 40 bytes | Settings: magic `0x434F4E86`, a DAC value, colours, the four touch-calibration values at offset `0x14`, flags, checksum at offset `0x20` (`0x08022B38`, `0x08022AFC`) | Established |
| `0x08048800` onward | Seven calibration slots, 30 KB apart, 26 680 bytes each | Established (first study) |

### What a new firmware must leave alone

- **Never write `0x08000000`–`0x0800FFFF` or the option bytes.** This is the bootloader; there is no way back without opening the case.
- **Never copy a file over about 1.9 MB to the drive**: macOS believes the 16 MB and would write past the chip's end, onto its start.
- **Keep the FAT volume on the SPI flash mountable.** The bootloader will not start any app if the mount fails. Reading it is safe. If it is ever damaged, update mode still works and the drive can be reformatted from the computer.
- **To be able to return to stock with saved calibrations intact:** stay below 229 376 bytes of image and do not write `0x08048000`–`0x0807CFFF`. If that does not matter, the stock firmware simply starts with defaults after `clearconfig`-style erasure.

## 7. USB

App, **Established** (descriptors recovered from the data section):

- Device: USB 2.0 full speed, class 2 (CDC), VID `0x0483`, PID `0x5740`, device release 2.00, max packet 64 on endpoint 0, strings `SYSJOINT` / `NanoVnaPro Virtual ComPort` / `00000000001A`.
- Configuration: 67 bytes, two interfaces, self-powered, 100 mA.
  - Interface 0: CDC ACM control, with header, call-management, ACM and union descriptors; interrupt IN endpoint `0x82`, 8 bytes, interval 16.
  - Interface 1: CDC data; bulk OUT `0x01` and bulk IN `0x81`, 64 bytes.
- This is ST's stock CDC example layout. The pull-up on D+ is switched by PC10.

Bootloader: mass storage, VID `0x0483`, PID `0x572A`, bulk IN `0x81` and OUT `0x01`, strings `SYSJOINT` / `STM32 Mass Storage`.

A new firmware that wants to stay compatible with existing software (including this project's `vna.py`, which finds the device by vendor string `SYSJOINT`) should keep the IDs and strings.

## 8. Small items

| Item | Detail | Status |
|---|---|---|
| Battery | PC0, ADC2 channel 10. `millivolts = sum of 100 readings × 2400 / 145 000`, i.e. about 1.655 mV per count: a divider close to 2:1 | Established (`0x080229F4`) |
| Beeper | PA10, TIM1 channel 3: prescaler 71, period 999 (1 kHz), compare 499 | Established (`0x0801A664`) |
| Buttons | PC7, PC8 (middle), PC9: inputs with pull-down, interrupt on rising edge. PC9 held at power-on shows the serial-number screen and stops there | Established |
| PA8 | Output, high during a sweep, blinks on flash errors | Established; what it drives is not determined |
| PD3 | Input, no pull. No use found | Not determined |
| PB11 | Output in the bootloader only | Not determined |
| Debug port | The app keeps SWD enabled and disables JTAG | Established (first study) |

## First bring-up plan (on paper)

Nothing here has been done. It is the smallest sequence that would prove a new image can run and can be removed again, under the project's rules: USB only, never write below `0x08010000`, flash only through `update.bin`.

**Before any new image: rehearse the way back.** Put SYSJOINT's own 0.6.0 `update.bin` on the drive in update mode and let the bootloader flash it. This changes nothing on the unit and proves the whole recovery path, including that the file is consumed and the app restarts.

**Image 1: display and USB only.**

- Linked at `0x08010000`, initial stack pointer inside RAM (the bootloader tests it), well under 229 376 bytes.
- Contains no flash-programming code at all. Check the binary for the flash-unlock keys `0x45670123` and `0xCDEF89AB`, and for the option-byte keys, before it goes anywhere near the device; they must be absent.
- Does not touch the SPI flash, not even to read.
- On start: set the vector table, reset the peripherals the bootloader left on, unmask interrupts, 72 MHz clock from the 12 MHz crystal, backlight on, LCD reset and the init sequence of section 5, a few lines of text including the three ID bytes read from the panel, then a USB CDC device with the stock IDs that echoes what it receives. PA8 toggling as a heartbeat.
- It proves: the toolchain and link address, the hand-over, the clock tree on this MCU, the display path, USB.

| What could go wrong | What you would see | Way back |
|---|---|---|
| Image does not start (wrong vectors, fault before the display) | Bootloader text stays, or a blank screen | Power off, hold the middle button, power on, copy the stock `update.bin` |
| Display init wrong for this panel | Blank or garbled screen, but USB still appears | Same; the USB echo shows the image is alive |
| USB does not enumerate | Text on the display, no serial port | Same |
| File larger than 256 KB | Bootloader ignores it on every boot | Delete it in update mode |
| Filesystem damaged by a later image | Bootloader stops at its boot text | Update mode still works; reformat the drive from the computer, then copy `update.bin` |
| Bootloader overwritten or option bytes changed | Dead unit | **None over USB.** This is why image 1 has no flash code, and why later images that store settings must keep every write address checked against `0x08010000` and above |

**Image 2: receiver.** Add the ADC, DMA and TIM6 detector of section 1 and the Si5351 at a fixed low frequency; print the three port-1 ratios over USB. This settles open point 1 by connecting an open, a short and a load. Then the ADF4350s.

Power: recovery assumes the unit can be switched off with its power switch. The first study could not establish from code whether power is ever held on by the MCU; if an image hangs, that switch is the only control.

## Bench results, 2026-12-11

The open firmware ran on the unit for the first time: images 1 and 2, version 0.1.1, flashed through the update drive. The raw data is in `firmware/bench/2026-12-11/`.

**Recovery.** The stock 0.6.0 `update.bin` put back over itself: the bootloader took it, deleted it and started it, and the calibration slots survived. **Established.**

**Start-up, clocks, USB.** Both images start behind the bootloader, run at 72 MHz from the crystal and enumerate with the stock USB strings. `vna.py` and VMAT VNA find them unchanged; VMAT VNA showed image 2's version and battery voltage (4.0 to 4.2 V). **Established.**

**Display.**

- PD13 is the panel's reset: pulsing it makes the controller report sleep and display off (`0A00` = `08`), its settings go back to their defaults, and the screen turns white. **Established.**
- The init sequence of section 5 brings the panel up (`0A00` = `9C`: booster on, awake, normal mode, display on); register writes read back, and pixels written to the frame memory read back as RGB 888. **Established.**
- The backlight on PA2 follows the PWM duty, brighter for a higher duty. **Established.**
- **The first start straight after an update leaves the bootloader's screen**, with the image's status lines redrawn over it; every later power-on shows the image's own screen. The image runs either way (USB answers). The cause is **not determined**; it doesn't affect a firmware that is switched on normally.

**The third receiver state is a leakage reading.** A3/A2 is the same whatever is on port 1 (at 10 MHz: 0.0994 open, 0.0994 short, 0.0996 load; at 2.4 GHz 0.310 to 0.314). It isn't a second bridge tap. Subtracting it is still what makes the raw readings good: raw |S11| of the load is 0.013 at 10 MHz (38 dB return loss before calibration), 0.033 at 868 MHz and 0.072 at 2.4 GHz.

**The detector's direction is right as built** (`ifsign` 1): the open's raw S11 turns clockwise with frequency (−3° at 10 MHz, −12° at 100 MHz, −89° at 868 MHz), the delay of the analyser's internal line.

**Against the stock firmware.** Image 2's raw open and short agree with the stock firmware's raw readings of the same standards (kept in VMAT VNA's calibration sets) to about 1 % in magnitude and 1° in phase at 121, 131 and 868 MHz, and to 1 to 6 % at 2.25 GHz. The load first seemed to read lower in image 2 (0.033 against the set's 0.126 at 868 MHz). Back on stock 0.6.0 the same day, the same load read 0.0337 at 868 MHz raw, against image 2's 0.0333, and agreed with image 2 within about 0.002 from 300 MHz to 2.4 GHz. So the two firmwares' raw readings are the same; it was the load in those two calibration sets ("868MHz ISM", "Airband") that sat badly when they were made. Only at 1 MHz do they differ (0.029 against 0.014), which is where the stock firmware applies its low-frequency factors (section 1). Data in `firmware/bench/2026-12-11/stock-060/`.

**Gain steps** (reference state at 2.6 GHz, relative to step 1): step 0 −5.6 dB, step 1 0, step 2 +3.9 dB, step 3 +14.4 dB. Monotonic. (`gains` prints |A2| of step 3 as 4000000000: that is the printer's limit, not the reading; the dB figure is computed from the real value.)

**Port 2 overloads at low frequencies.** With the through connected, port 2 clips at 10 MHz even at the lowest gain step (`port 2 0, clipped`), and raw |S21| wobbles by 0.5 to 0.7 dB between 1 and 21 MHz. Above that, no step changes and no jumps. The next image needs a lower drive or a fixed attenuation there.

**Isolation, port 2 empty:** about −80 dB up to 2 GHz, rising to −35 dB at 3 GHz.

**Speed:** a raw 301-point sweep from 1 MHz to 3 GHz with S21 takes about 4 s over USB (13 ms a point).

### Image 3, the same afternoon

Image 3 (`open-0.2.0-i3`) on the analyser, calibrated from VMAT VNA's Calibrate tool "In the analyser" (858 – 878 MHz, 101 points, open, short, load, through, no slot), through the app's own code.

- **Speed:** 101 points with S21 in 1.31 s (13 ms a point), S11 only 0.72 s (7 ms); each calibration step about 3.4 s (two scans by the app, then the firmware's own measurement).
- **The calibration works:** the bare port reads 1.000 at 0° corrected; the through 0 dB ± 0.17 dB and 0° ± 1°, with port 2's own match (not corrected by a one-path calibration) at 0.062 – 0.065.
- **Scan to scan** the readings move by about 2 % of their size (0.2 dB, about 1°): the app's check of the through flagged two scans 0.08 apart (raw S21 3.5). The stock firmware does the same (measured the same evening, through connected, 858 – 878 MHz, corrected by its own calibration): spread between three sweeps median 0.0063 and at most 0.053 (0.45 dB), against image 3's 0.0053 and 0.024; over ten stock sweeps each point varies by 0.017 dB and 0.16° typically, 0.07 dB and 0.9° at worst; raw, two stock sweeps differ by 1 – 2 % (image 3: 2 – 2.6 %). So it belongs to the analyser or to how both firmwares measure, not to image 3; averaging or longer measurements per point would reduce it. Data in `firmware/bench/2026-12-11/stock-060/through-10-sweeps-858-878.json`.
- **The load and the short read wrong after the through** had been on and off: the load 0.73 at −125° raw (0.033 when the calibration was taken), the short first 0.74 at +97° (0.88 before), then the same as an open. In between, the bare port and the through read exactly as before, so the receiver and port 1 were fine; it fits the standards losing contact (worse with each fitting). Back on stock, raw over 10 MHz – 3 GHz against the morning's readings: the short and the open read as in the morning (median difference 0.0055 for the open, a steady 1 – 1.5° offset between the two firmwares for the short), but **the load read like an open on stock too**, twice in a row (1.01 at 101 MHz, 0.78 at 870 MHz, against 0.014 and 0.033 in the morning), and then **correctly again** once it had been refitted (0.0338 at 871 MHz, 0.0141 at 101 MHz; 34 dB return loss through the stock firmware's own calibration). So it is the load's contact, intermittent, on either firmware, not image 3; the short's bad readings on image 3 were the same kind of fault. Worth checking the load reads 50 Ω before each calibration; the "868MHz ISM" set's poor load reading in the morning (0.126) was probably the same thing.
- The stock firmware itself has a jumpy point at 81 MHz (13° between two sweeps), and below 10 MHz it applies its own factors, so it differs from the open firmware there.

### Image 4, the same evening

Image 4 (`open-0.3.0-i4`), step F of the bench checklist:

- **The chip:** `info` showed IDCODE `0x70050344` and 1024 KB of flash: not the STM32F103xE the board was designed for (the ID matches Artery's AT32F403A). The first build's writer refused it, as designed (`flash test: refused: the chip doesn't report 512 KB`); the stock firmware drives this chip's flash with ST's F1 routines at the same slot addresses, so the writer now accepts exactly this chip as well.
- **`flash test`** on the last page (`0x0807F800`): erased, written, read back and erased again, 0.06 s. The writer's first run on hardware.
- **A calibration saved in slot 2** (700 MHz – 1 GHz, 101 points, open, short, load, through) in 0.11 s; after a power cycle `recall 2` brought it back with its range, the stored standards identical digit for digit. An empty slot and a stock slot changed nothing.
- **Back on stock:** the stock slots 0, 1 and 6 load as before; slot 2 is empty to it. This time the stock firmware started without a calibration loaded (earlier the same day it started with slot 1); the settings page it reloads its slot from is outside image 4's window and was not written. Not settled why.
- **Port 1 changed during the day:** the owner fitted new SMA connectors. A short reads about 12° further round at 871 MHz than before (40 ps, or about 1 nH), the same for two shorts and on both firmwares, and the bare port's phase moves with frequency (−2° at 900 MHz, −37° at 3 GHz). Calibrations made before the change (stock slots 0, 1 and 6) no longer fit the port.

### Averaging, the same night

Image 4 0.4.0, the through connected, ten corrected sweeps of 858 – 878 MHz (101 points) at each setting, through slot 2's calibration; per-point standard deviation over the ten sweeps:

| | magnitude, typical / worst | phase, typical / worst | per sweep |
|---|---|---|---|
| stock 0.6.0 | 0.0165 / 0.073 dB | 0.160 / 0.86° | |
| `avg 1` | 0.0124 / 0.074 dB | 0.147 / 0.48° | 1.2 s |
| `avg 4` | 0.0098 / 0.081 dB | 0.085 / 0.27° | 4.0 s |
| `avg 16` | 0.0068 / 0.082 dB | 0.047 / 0.36° | 14.9 s |

Without averaging the open firmware is a little quieter than stock. Phase noise falls about as 1/√n; magnitude less, and the worst points not at all: part of the magnitude variation is slow (between sweeps, seconds apart), which repeating a point within milliseconds can't remove; averaging whole sweeps (the app's own averaging) can. The through read +0.063 dB on average through a calibration made about 1.5 hours before: slow drift, probably temperature. Data in `firmware/bench/2026-12-11/image4-avg-through-10-sweeps-858-878.json`.

### Stopping a scan, and slot 0 at power-on (0.4.1, 2026-12-12)

Image 4 0.4.1 flashed through the update drive (checksum of the copy identical to the built file). At power-on it loaded slot 0 by itself, which now holds a copy of slot 2 (700 MHz – 1 GHz, open, short, load and through): the first start of image 4 that came up calibrated. Through VMAT VNA's API, at `avg 4`: a 1601-point sweep stopped 3 s in left the app free 95 ms later, and a 101-point sweep straight afterwards took 4.7 s, the same as with nothing before it. The analyser had stopped within a point; on 0.4.0 it would have finished the 201-point scan it was in, up to about 9 s at `avg 4`.

### Image 5 on the analyser (2026-12-12)

- **The screen read back** through `capture` (two words a pixel, as measured during bring-up) gives the panel's colours exactly; a screenshot through VMAT VNA takes about 1.2 to 2.3 s. Drawing a sweep takes 250 to 360 ms.
- **The middle button** (PC8) switches the view.
- **Touch** answers on PB3/PB4/PB5 with chip select PD6 and pen on PB6, driven by hand. The owner's four-cross calibration gave x = (-13155 rx - 83 ry + 53115002) / 65536 and y = (-117 rx + 8285 ry - 860808) / 65536: the raw x axis runs right to left, y top to bottom, hardly any cross-talk. A tap on the "S" of "SWR" (about 72, 230) landed at 70, 229; two taps on the lower plot's bottom-right corner (785, 402), 15 pixels from the screen's right edge, landed at 773, 423 and 769, 425. So within a few pixels in the middle, and 20 to 30 near the edge (a resistive panel's edge, or the finger on the label below): buttons of 60 pixels and more are safe.
- **Sweeping by itself:** with the app idle, the screen's readout changed from sweep to sweep (SWR 16.45, then 16.41 on an open port).
- A tap during a `capture` (about 1.2 s of USB transfer) isn't seen: the main loop doesn't read the touch controller during a command.
- **The menus (step 3b)** work with the owner's touch calibration: points, view and averaging set from the screen; the analyser then swept 768 - 968 MHz at 301 points, `avg 8`, by itself and corrected through slot 0's calibration (loaded at power-on), and drew it in 267 ms.
- **Calibrating from the screen (step 3c)**: the owner measured open, short and load from the menu, worked the calibration out and kept it in a slot; the analyser then held load, open and short with the correction on.
- **Items 3 to 8 of the review on the analyser** (2026-12-12): plot formats and markers placed by a tap worked as described; the settling waits measured as in `firmware/bench/2026-12-12/`; after the flash with the version-2 settings page the owner's touch calibration (kept in a version-1 page) was read without recalibrating, and settings kept from the menu (the lower plot as S11 phase) came back after a power cycle.
- **Item 9 on the analyser** (2026-12-12): a tap clicks on the beeper (PA10, TIM1 channel 3), and the status line shows "cal on (slot 0)" and the battery voltage.
- **SWR circles and averaging over sweeps** (2026-12-12): the circles show on the analyser's Smith chart, and Over sweeps steadies the trace.
- **TDR and CW (item 11)** (2026-12-12): the TDR view comes up on the analyser with its readout.
- **Updates over USB (0.5.1)** (2026-12-12), in four steps with a copy of the drive kept first. (1) 0.5.1 by the button. (2) `vna.py update --no-restart`: 92 856 bytes in 6 s; the drive read back over USB passes the test suite's checker and mtools reads the same bytes; only blocks 1 (FAT), 17 (root) and 245–267 (the file, from cluster 1794, a block's start) changed; block 0 untouched. (3) In update mode, macOS sees `UPDATE.BIN` with the build's SHA-256 and `diskutil verifyVolume` passes; at the next normal power-on **the bootloader installs a file that has only an 8.3 entry** and deletes it. (4) `vna.py update` with `restart`: written, restarted by SYSRESETREQ, installed by the bootloader (the file gone again) and back on USB **11 s** after the command, the screen the firmware's own with the user's settings and calibration. **Established.**
- **The app's Update Firmware (2026-12-12)**: over USB from 0.5.1 to 0.5.2, the app reconnecting with its settings (calibration set, range, points, averaging) as before; through the drive in update mode, the app recognising the drive (diskutil's `Size` 16 776 704, msdos, USB), copying, checking and, after a slow first eject (fixed with retries and no polling meanwhile), the analyser back after a power cycle. 0.5.2's "Measuring for the Mac" line and the middle button's stop work on the analyser. **Established.**
- **Sweeps as files (0.5.3, 2026-12-12)**: installed through the app over USB; Save sweep from the analyser's menu wrote SWEEP001.S2P and SWEEP002.S2P (from cluster 1794, block-aligned); the app listed both and kept SWEEP002 to compare against. The whole drive read back over USB: the checker finds no problem and no lost clusters, block 0 unchanged, mtools reads SWEEP002 byte for byte, and it parses as a corrected 101-point Touchstone file. `file delete` over USB and the app's Delete each removed a file on the chip, the drive clean afterwards with its clusters free again. **Established.**
- **Against the stock firmware (2026-12-12)**: raw sweeps on both, same cables and script: the open firmware 1.3 to 1.8 times as fast, 6 dB less S11 noise below 1 GHz and the same above, the same dynamic range within about 1 dB. Numbers in `firmware/bench/2026-12-12-compare/`. **Established.**
- **The side buttons and the drive paths (0.5.7, 2026-12-12)**: the left side button is PC9 and the right PC7 (the first build had them the other way round); each steps the active marker, and held, runs it faster, as the owner checked. The app's hardened drive route found the drive by its size (its name blank after the power loss below), copied, waited out the eject and said so, and the analyser came back with 0.5.7. Saved on the analyser, deleted from the app: the analyser's own listing, a fresh read of the chip, no longer has it and the room grows by its size. A file deleted from the app earlier reappeared after a round trip through the stock firmware; the bootloader's install of the open firmware doesn't do that (tested), so the stock firmware or its install is the likely cause. **Not determined**; it matters only when going to the stock firmware and back.
- **A power loss while macOS writes the drive (2026-12-12)**: during the app's first drive-route test the eject hung and the analyser was switched off meanwhile. The root directory's first 4 KB block (sector 136 on) was left erased with its first entry half written: every entry in it lost (macOS reads the half entry as the volume's label, which shows blank), the FAT and the rest intact, the install not done. macOS's new entries start at entry 128, the next block, and the drive works; the open firmware's writer treats the 0xFF entries as taken. The bootloader rewrites a 4 KB block by erasing it first, so switching off while the Mac still writes is the one way to lose the drive's directory: wait for the eject. **Established.**
- **Drawing between commands**: VMAT VNA's 801-point sweep (four scans of up to 201 points) took 11.4 s at `avg 1` when each scan waited for its drawing, 10.6 s with the drawing done between commands.

## Open questions and what would settle them

| Question | What would settle it |
|---|---|
| Why the first start after an update keeps the bootloader's screen | Comparing the bootloader's two hand-over paths (after an update and on a normal start); harmless meanwhile |
| How to keep port 2 out of clipping below about 20 MHz | Lower drive (Si5351 drive strength) or a gain step below 0 on port 2; try both in image 3 |
| Why 301 points is slower in stock | Timing stock sweeps of 250 to 301 points; of no consequence for a new firmware |
| Whether the sub-7.5 MHz factors are needed | Comparing calibrated results below 7.5 MHz with and without them on hardware |
| Crystal or TCXO for the 24 MHz reference | The board marking, which needs the case open; frequency accuracy can be measured against a known source instead |
| MCU make on this unit | **Settled 2026-12-11 by image 4's `info`:** IDCODE `0x70050344` and 1024 KB of flash, not an STM32F103xE (`0x...414`, 512 KB); the ID matches Artery's AT32F403A. The stock firmware drives its flash with ST's F1 routines at the same slot addresses |

## How this was done

- Ghidra 12.2 headless on the raw images, with the scripts in `firmware/tools/ghidra/`. Added in this pass: `DumpAsm.java` (full disassembly listing), `DisasmRange.java` (disassemble ranges that analysis did not reach, used for the SPI flash driver), `firmware/tools/keil_data.py` (decompresses the image's initial RAM contents, which is where the revision table, the USB descriptors and default settings live) and `firmware/tools/lcd_init_table.py`.
- Register fields named from the ADF4350, Si5351, NT35510 and XPT2046 datasheets; the Si5351 routines compared with `ttrftech/NanoVNA`.
- Chip identities on the board (SP4T switches, baseband op-amp, 16 MB flash) are from the published teardown at kerrywong.com, not from the code.
- Working output is in `firmware/vendor/analysis/`, which git ignores.
