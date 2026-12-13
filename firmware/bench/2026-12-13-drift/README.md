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
