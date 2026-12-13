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
install `info` answered 323 bytes (with a `Last run:` line), not the 290 that failed: the exact case
wants `info` after a power-on.
