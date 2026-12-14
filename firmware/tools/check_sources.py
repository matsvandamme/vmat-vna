"""Refuses sources that could unlock or program the flash outside the one writer.

    python3 tools/check_sources.py [src]

tools/check_image.py looks for the flash keys in the built image, but a compiler is free to build a
constant from another (it makes the second key from the first plus 0x88888888) or to reach a register
as the controller's base plus an offset, which a byte scan can't see. So the sources are checked as
well: only src/target/flash.c (the F V2's writer) and src/h/target/flash_h.c (the H's) may contain the
flash keys or name the flash controller's key, control, address or option-byte registers, and nothing
may contain the option-byte keys. The flash controller's
access-control register (FLASH_ACR, the wait states, which board.c sets) is the one exception.

The SPI flash the same way (image 6): only src/target/spiflash.c selects the chip (PE1 low) and
holds spiflash_write_block, the one function that erases or programs it; only the engine
(src/target/engine_board.c) calls that, and only src/common/drive.c calls the engine's block writer.
"""
import os
import re
import sys

WRITER = os.path.join("target", "flash.c")
WRITERS = {WRITER, os.path.join("h", "target", "flash_h.c")}
FORBIDDEN_EVERYWHERE = [r"0x0?8192A3B", r"0x4C5D6E7F", r"OPTKEYR", r"0x40022008"]
WRITER_ONLY = [r"0x45670123", r"0xCDEF89AB", r"KEYR", r"FLASH_CR\b", r"FLASH_AR\b", r"FLASH_SR\b",
               r"0x4002200[4CF]", r"0x400220(1[0-9A-F]|2[0-3])", r"\bflash_(unlock|lock|program|erase)\w*"]


SPI_WRITER = os.path.join("target", "spiflash.c")
ONLY_IN = [
    (r"gpio_clear\s*\(\s*GPIOE\s*,[^)]*\bGPIO1\b|GPIO_(BRR|BSRR|ODR)\s*\(\s*GPIOE\s*\)", {SPI_WRITER},
     "selecting the SPI flash"),
    (r"\bspiflash_write\w*", {SPI_WRITER, os.path.join("target", "spiflash.h"), os.path.join("target", "engine_board.c")},
     "the SPI flash's writer"),
    (r"\bengine_drive_write_block\b", {os.path.join("common", "drive.c"), os.path.join("common", "engine.h"),
                                        os.path.join("target", "engine_board.c")}, "the drive's block writer"),
]


def main(src="src"):
    problems = []
    for root, _, files in os.walk(src):
        for name in files:
            if not name.endswith((".c", ".h", ".S", ".s")):
                continue
            path = os.path.join(root, name)
            rel = os.path.relpath(path, src)
            text = open(path, encoding="utf-8", errors="replace").read()
            for pattern in FORBIDDEN_EVERYWHERE:
                if re.search(pattern, text, re.IGNORECASE):
                    problems.append(f"{rel}: {pattern} (the option bytes are never written)")
            if rel not in WRITERS:
                for pattern in WRITER_ONLY:
                    if re.search(pattern, text, re.IGNORECASE):
                        problems.append(f"{rel}: {pattern} belongs in {' or '.join(sorted(WRITERS))} only")
            for pattern, allowed, what in ONLY_IN:
                if rel not in allowed and re.search(pattern, text):
                    problems.append(f"{rel}: {what} belongs in {', '.join(sorted(allowed))} only")
    for p in problems:
        print(f"check_sources: {p}", file=sys.stderr)
    print(f"{'FAIL' if problems else 'ok  '} check_sources: the flash keys and registers only in the writers, "
          f"the SPI flash's writer only in {SPI_WRITER}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
