# Image 2 on the analyser, 2026-12-11

Raw readings from the open firmware `open-0.1.1-i2` on this unit (serial `0784951004C2400000581CED` as
the open firmware reads the MCU's unique ID; `573638384510488E` as the stock firmware reports it).
Taken over USB with `vna.py`, port 2 empty unless said otherwise. Nothing here is corrected.

| File | What was on the ports |
|---|---|
| `gains.txt` | nothing; the four gain steps measured at 2.6 GHz |
| `ratios-open-nothing.txt`, `nothing-open.s2p` | port 1 bare |
| `ratios-short.txt`, `short.s2p` | the short on port 1 |
| `ratios-load.txt`, `load.s2p` | the 50 ohm load on port 1 |
| `ratios-open.txt`, `open.s2p` | the open standard on port 1 |
| `ratios-through.txt`, `through.s2p` | the through cable from port 1 to port 2 |

`stock-060/` holds the same load read back on the stock 0.6.0 firmware afterwards, raw, over four ranges (JSON: frequencies and S11 as re, im pairs).

`image3/` holds image 3's corrected sweeps through VMAT VNA's API, 858 – 878 MHz, after its own calibration: `thru1-3.json` with the through connected, `check-load.json` with the load that read wrong (see the hardware doc).

`ratios-*.txt` hold the receiver states at 10 MHz, 100 MHz, 868 MHz and 2.4 GHz; the `.s2p` files a
301-point sweep from 1 MHz to 3 GHz (S12 and S22 written as 0).

What they settled is in [docs/firmware-hardware.md](../../../docs/firmware-hardware.md), "Bench results".
