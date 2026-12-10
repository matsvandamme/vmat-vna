"""Refuses an image that could harm the analyser or that its bootloader would not run.

    python3 check_image.py image.bin image.elf [nm]

Fails (exit 1) when:
- the initial stack pointer is outside 0x20000000-0x2000FFFF (64 KB of RAM);
- the reset vector is even (not Thumb) or outside the image as loaded at 0x08010000;
- the image is 229 376 bytes or more: it would reach the stock settings at 0x08048000;
- any of the flash unlock keys (0x45670123, 0xCDEF89AB) or option-byte keys (0x08192A3B,
  0x4C5D6E7F) appears anywhere in it, at any alignment: without them the flash can't be written;
- the addresses of the flash key registers (FLASH_KEYR 0x40022004, FLASH_OPTKEYR 0x40022008)
  appear as words;
- the linked program has a symbol that programs or erases flash (from the ELF's symbol table).
"""
import re
import struct
import subprocess
import sys

BASE = 0x08010000
LIMIT = 0x08048000 - BASE


def main(binary, elf, nm="arm-none-eabi-nm"):
    data = open(binary, "rb").read()
    problems = []
    sp, reset = struct.unpack_from("<II", data, 0)
    if not 0x20000000 <= sp <= 0x2000FFFF:
        problems.append(f"initial stack pointer 0x{sp:08X} is not in RAM (0x20000000-0x2000FFFF)")
    if not reset & 1:
        problems.append(f"reset vector 0x{reset:08X} is not a Thumb address")
    if not BASE <= (reset & ~1) < BASE + len(data):
        problems.append(f"reset vector 0x{reset:08X} is outside the image")
    if len(data) >= LIMIT:
        problems.append(f"image is {len(data)} bytes: it must stay under {LIMIT} (0x08048000 is the stock settings)")
    for word, what in ((0x45670123, "flash key 1"), (0xCDEF89AB, "flash key 2"), (0x08192A3B, "option-byte key 1"),
                       (0x4C5D6E7F, "option-byte key 2"), (0x40022004, "FLASH_KEYR address"),
                       (0x40022008, "FLASH_OPTKEYR address")):
        if struct.pack("<I", word) in data:
            problems.append(f"{what} 0x{word:08X} is in the image")
    symbols = subprocess.run([nm, elf], capture_output=True, text=True, check=True).stdout
    flashing = re.compile(r"\b\w*flash_(unlock|program|erase|lock|set_ws_?)\w*|\bFLASH_KEYR\b", re.IGNORECASE)
    for line in symbols.splitlines():
        name = line.split()[-1]
        if flashing.search(name):
            problems.append(f"symbol {name} would write flash")
    if problems:
        for p in problems:
            print(f"check_image: {binary}: {p}", file=sys.stderr)
        return 1
    print(f"check_image: {binary}: {len(data)} bytes, stack 0x{sp:08X}, reset 0x{reset:08X}, no flash-writing code: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
