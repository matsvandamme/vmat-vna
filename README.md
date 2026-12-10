# VMAT VNA

Run a **SYSJOINT NanoVNA-F V2** vector network analyser (50 kHz – 3 GHz) from a Mac over USB.

> [!NOTE]
> Work in progress. What exists today is the command-line tool and Python library. The Mac app, the MCP server and the local API are planned; see [docs/spec.md](docs/spec.md).

## Which analyser

This project is for the **NanoVNA-F V2** made by SYSJOINT: 4.3-inch screen, metal case, 50 kHz to 3 GHz. It is not for the NanoRFE "NanoVNA V2" (S-A-A-2, V2 Plus, V2 Plus4), which is a different device with a different protocol, and other NanoVNA models are refused.

Developed and tested on one unit with stock firmware **0.6.0**.

## Command line and Python

Python 3, standard library only. macOS or Linux.

```sh
python3 vna.py status
python3 vna.py sweep --start 800M --stop 900M --points 201             # with the device's own calibration
python3 vna.py sweep --start 50k --stop 3G --points 1001 --raw -o full.s2p
python3 vna.py cal measure bench --start 50k --stop 3G --points 401    # open, short, load on port 1
python3 vna.py sweep --start 800M --stop 900M --cal bench -o antenna.s1p
python3 vna.py watch --freq 868M --cal bench                           # live readings until Ctrl-C
python3 vna.py capture screen.png                                      # screenshot of the device
```

- **More than 301 points.** The device takes at most 301 points per scan; longer sweeps are stitched from several scans.
- **Calibration on the computer.** `cal measure` records the raw readings of an open, a short and a load (add `--through` for S21) and keeps them as a named set. `--cal NAME` corrects a sweep with it. Sets live in `~/Library/Application Support/VMAT VNA/calibrations`. The standards are treated as ideal.
- **The device is left as it was.** A sweep changes the device's own sweep range, and raw readings need its correction switched off; both are put back when the tool finishes.
- **All zeros.** Outside the range of its own calibration the device answers zero for every point. The tool says so; use `--raw` or `--cal`.
- **S21 only one way.** The analyser measures S11 and S21. `.s2p` files carry zeros for S12 and S22.

It finds the analyser by its USB identity and opens no other port. Set `VNA_PORT=/dev/…` or pass `--port` to choose one yourself.

As a library:

```python
from vna import open_vna

with open_vna() as vna:
    sweep = vna.sweep(800e6, 900e6, 201)
    print(min(sweep.swr()))
```

## Tests

```sh
./test.sh
```

No device needed: the driver tests talk to a stand-in that behaves the way the real firmware was measured to.

## Protocol notes

What the device does with each command, as measured: [docs/device-protocol.md](docs/device-protocol.md).

## License

MIT, see [LICENSE](LICENSE). Made by VMAT. Not affiliated with SYSJOINT.
