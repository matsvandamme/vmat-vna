"""tools/check_image.py must refuse what it is there to refuse: images that carry flash keys
outside the one writer, option-byte keys, a bad stack pointer or reset vector, or that are too
large. Uses image 1 (no flash code) and image 4 (the writer) as the good examples.

    python3 tests/test_check_image.py image1/update.bin image1/firmware.elf nm [image4/update.bin image4/firmware.elf]
"""
import os
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, "..", "tools", "check_image.py")


def run(binary, elf, nm):
    return subprocess.run([sys.executable, CHECK, binary, elf, nm], capture_output=True, text=True).returncode


def main(binary, elf, nm, binary4=None, elf4=None):
    good = open(binary, "rb").read()
    cases = {
        "the built image": (good, 0),
        "flash key 1 at an odd offset": (good + b"\x00" + struct.pack("<I", 0x45670123), 1),
        "flash key 2": (good + struct.pack("<I", 0xCDEF89AB), 1),
        "option-byte key": (good + struct.pack("<I", 0x08192A3B), 1),
        "FLASH_KEYR address": (good + struct.pack("<I", 0x40022004), 1),
        "stack pointer past RAM": (struct.pack("<I", 0x20010000) + good[4:], 1),
        "stack pointer in flash": (struct.pack("<I", 0x08010000) + good[4:], 1),
        "even reset vector": (good[:4] + struct.pack("<I", struct.unpack_from("<I", good, 4)[0] & ~1) + good[8:], 1),
        "reset vector outside the image": (good[:4] + struct.pack("<I", 0x08047FF1) + good[8:], 1),
        "too large": (good + bytes(229376 - len(good)), 1),
    }
    cases = {name: (data, want, elf) for name, (data, want) in cases.items()}
    if binary4:
        four = open(binary4, "rb").read()
        cases.update({
            "image 4, the writer holding the keys": (four, 0, elf4),
            "image 4 with flash key 1 outside the writer": (four + struct.pack("<I", 0x45670123), 1, elf4),
            "image 4 with the FLASH_KEYR address outside the writer": (four + struct.pack("<I", 0x40022004), 1, elf4),
            "image 4 with an option-byte key": (four + struct.pack("<I", 0x4C5D6E7F), 1, elf4),
            "image 1's bytes with image 4's keys but no writer": (good + four[-64:] + struct.pack("<I", 0x45670123), 1, elf),
        })
    failures = 0
    with tempfile.TemporaryDirectory() as d:
        for name, (data, want, which_elf) in cases.items():
            path = os.path.join(d, "update.bin")
            open(path, "wb").write(data)
            got = run(path, which_elf, nm)
            if got != want:
                failures += 1
                print(f"  FAIL {name}: check_image returned {got}, want {want}")
    print(f"{'FAIL' if failures else 'ok  '} test_check_image: {len(cases)} cases" + (f", {failures} failed" if failures else ""))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
