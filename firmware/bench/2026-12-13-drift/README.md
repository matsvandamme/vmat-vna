# Drift, 2026-12-13

How far the F V2's readings move over time with nothing touched: open firmware 0.5.7 (image 5),
point averaging 4, its own calibration (700 MHz to 1 GHz, with a through) in use, and a through
cable from port 1 to port 2. Every 2 minutes `drift.py` opened the port, took a corrected and a raw
sweep of 768 to 968 MHz at 201 points, and let the port go; in between, the analyser swept its own
range on its screen.

    python3 firmware/bench/2026-12-13-drift/drift.py through.jsonl --port /dev/cu.usbmodem… --every 120 --hours 1
    python3 firmware/bench/2026-12-13-drift/report.py through.jsonl.gz

## Result

15 rounds over 28 minutes (17:10 to 17:38), battery 4.01 V throughout:

| | S21 | S11 |
|---|---|---|
| Corrected, largest change from the first round, any point | 0.061 dB, 0.40° | 0.0010 |
| Raw | 0.062 dB, 0.42° | 0.0014 |

At 868 MHz the corrected through read +0.10 to +0.14 dB and +0.26 to +0.48°, and its S11 −36 dB,
the whole time. Over half an hour a calibration holds to well under 0.1 dB and half a degree.

## The analyser hung

The 16th round, at 17:39:54, got no prompt, nor did any after it. The screen showed a frozen
sweep, the middle button did nothing, and USB stayed enumerated on the Mac; a power cycle brought
it back, its slot 0 calibration intact. The hang began in the 106 s between rounds 15 and 16,
while no command was running and the analyser was sweeping and drawing on its own.

No wait in the main loop lacks a timeout, so it is most likely either a fault (the default fault
handler loops forever, which stops everything while USB stays enumerated) or the USB interrupt
firing without end (libopencm3's USB driver assumes ST's USB block; the Artery chip's may differ
in corner cases). The firmware has no watchdog. To tell the two apart next time, before power
cycling: ask the device for its serial-number string over USB; an answer means the USB interrupt
still runs.

An earlier run that night (`antenna-not-drift`, not kept here) had the 868 MHz antenna on the
port instead of a cable, and logged the antenna's surroundings rather than the analyser.

## Two hours on 0.5.8

The same set-up with open firmware 0.5.8 (watchdog, `info` saying how the last run ended), every
2 minutes from 19:31 to 21:29 (`through-058.jsonl.gz`, `through-058.log`). `drift.py` now also
logs `info`'s `Reset:` and `Last run:` lines; the first rounds still show the `diag stall` tried
on the bench before the run.

50 rounds over 116 minutes, battery 3.97 to 4.20 V (charging from USB):

| | S21 | S11 |
|---|---|---|
| Corrected, largest change from the first round, any point | 0.043 dB, 0.62° | 0.0013 |
| Raw | 0.046 dB, 0.57° | 0.0011 |

At 868 MHz the corrected through read +0.08 to +0.11 dB, and its S11 −34 dB, the whole time.

No hang and no restart the analyser did by itself: `Reset:` stayed what it was. Ten rounds were
skipped. One, at 20:11, found no port: the analyser had lost power (the next round said
`Reset: power-on`, with no record of how the run ended), with nobody near it; its USB hub is
the suspect. The other nine got no prompt to `info` within 3 s, the analyser fine at the next
round. Opening the port 40 times in a row did it 9 times: the reply always stopped after 98
bytes. Its remaining 192 bytes were 3 full 64-byte packets, and the firmware sent no empty
packet after them, so macOS kept them until the next byte came (a carriage return brought them
all). Open firmware 0.5.9 sends that empty packet; on it, 40 openings in a row had no failure, though after its
install `info` answered 323 bytes (with a `Last run:` line), not the 290 that failed. The exact
case, after a power-on with the 290-byte reply, then had 40 openings without a failure too.

## The night on 0.5.9

The analyser plugged straight into the Mac (no hub), same set-up, from 22:53 to 00:49
(`through-059.jsonl.gz`, `through-059.log`). 43 of 59 rounds measured. Thirteen were skipped
from 23:33 to 23:57 because another program had the port; after that gap S11 at 868 MHz read
−37.5 dB instead of −34, a changed set-up rather than drift. The run's 0.119 dB of S21 is made of
steps, not a slope: at 868 MHz the through read +0.11 to +0.12 dB, then +0.07, +0.14 to +0.16 and
+0.04 to +0.06 dB after each of the three restarts below, steady in between; after the gap, with no restart,
50 minutes stayed within 0.050 dB (S11 0.0017). Why a restart shifts the through, with the same
calibration in use, isn't known yet. The other three skipped rounds were the analyser itself: three times the watchdog
restarted it (after 1212 s, 238 s and 718 s), each time stalled in the USB interrupt
(pc 0x0801DDCC, 0x080145CA, 0x0801DDCE, lr 0xFFFFFFF9). A reception the USB driver had read
with its endpoint still marked VALID kept its interrupt flag set, so the interrupt came back
for ever and the main loop never ran. Open firmware 0.5.11 sets such an endpoint to NAK before
reading it, clears the flags if the interrupt comes 20000 times without the main loop, and counts
both in `info`'s `USB:` line.

## The rest of the night on 0.5.11

From 00:52 to 06:21 (`through-0511.jsonl.gz`, `through-0511.log`): 165 rounds over 328 minutes,
none skipped, no restart (`Reset: software` throughout, from its install, and no `Last run:`).
`USB:` went from 0 to 5 receptions left VALID, each put right, and 0 interrupt storms: the case
that stalled 0.5.9 three times came five times and did nothing. Battery 4.09 to 4.17 V.

| | S21 | S11 |
|---|---|---|
| Corrected, largest change from the first round, any point | 0.050 dB, 0.92° | 0.0016 |
| Raw | 0.057 dB, 0.88° | 0.0014 |

At 868 MHz the corrected through read +0.08 to +0.10 dB, and its S11 about −37.5 dB, all night.
