"""Refuses an image that could harm the analyser or that its bootloader would not run.

    python3 check_image.py image.bin image.elf [nm]

Fails (exit 1) when:
- the initial stack pointer is outside 0x20000000-0x2000FFFF (64 KB of RAM);
- the reset vector is even (not Thumb) or outside the image as loaded at 0x08010000;
- the image is 229 376 bytes or more: it would reach the stock settings at 0x08048000;
- the option-byte keys (0x08192A3B, 0x4C5D6E7F) or the address of their register (FLASH_OPTKEYR
  0x40022008) appear anywhere in it, at any alignment: the option bytes are never written;
- the flash unlock keys (0x45670123, 0xCDEF89AB) or the address of their register (FLASH_KEYR
  0x40022004) appear anywhere outside the one writer, the function flash_write_page
  (src/target/flash.c, image 4 on), which refuses every page outside the calibration area before it
  unlocks anything. Images without that function may not carry them at all; without them the
  flash can't be unlocked, so the bootloader can't be overwritten;
- the linked program has another symbol that programs or erases flash (from the ELF's symbol table).
"""
import re
import struct
import subprocess
import sys

BASE = 0x08010000
LIMIT = 0x08048000 - BASE
WRITER = "flash_write_page"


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
    symbols = subprocess.run([nm, "-S", elf], capture_output=True, text=True, check=True).stdout
    # The one writer, if the image has it: where it lies, literal pool included.
    writers = []
    for line in symbols.splitlines():
        parts = line.split()
        if len(parts) == 4 and parts[3] == WRITER and parts[2] in "Tt":
            start = int(parts[0], 16) & ~1
            writers.append((start, start + int(parts[1], 16)))
    if len(writers) > 1:
        problems.append(f"{WRITER} is defined {len(writers)} times")

    def places(word):
        """Every address at which the word's bytes sit in the image, at any alignment."""
        needle, at = struct.pack("<I", word), []
        i = data.find(needle)
        while i >= 0:
            at.append(BASE + i)
            i = data.find(needle, i + 1)
        return at

    for word, what in ((0x08192A3B, "option-byte key 1"), (0x4C5D6E7F, "option-byte key 2"),
                       (0x40022008, "FLASH_OPTKEYR address")):
        if places(word):
            problems.append(f"{what} 0x{word:08X} is in the image")
    keys = 0
    for word, what in ((0x45670123, "flash key 1"), (0xCDEF89AB, "flash key 2"), (0x40022004, "FLASH_KEYR address")):
        for at in places(word):
            keys += 1
            if not any(lo <= at and at + 4 <= hi for lo, hi in writers):
                problems.append(f"{what} 0x{word:08X} is in the image at 0x{at:08X}, outside {WRITER}")
    flashing = re.compile(r"\b\w*flash_(unlock|program|erase|lock|set_ws_?)\w*|\bFLASH_KEYR\b", re.IGNORECASE)
    for line in symbols.splitlines():
        name = line.split()[-1]
        if flashing.search(name):
            problems.append(f"symbol {name} would write flash")
    if problems:
        for p in problems:
            print(f"check_image: {binary}: {p}", file=sys.stderr)
        return 1
    what = f"flash keys only in {WRITER}" if keys else "no flash-writing code"
    print(f"check_image: {binary}: {len(data)} bytes, stack 0x{sp:08X}, reset 0x{reset:08X}, {what}: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
