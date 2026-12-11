"""Refuses sources that could unlock or program the flash outside the one writer.

    python3 tools/check_sources.py [src]

tools/check_image.py looks for the flash keys in the built image, but a compiler is free to build a
constant from another (it makes the second key from the first plus 0x88888888) or to reach a register
as the controller's base plus an offset, which a byte scan can't see. So the sources are checked as
well: only src/target/flash.c may contain the flash keys or name the flash controller's key, control,
address or option-byte registers, and nothing may contain the option-byte keys. The flash controller's
access-control register (FLASH_ACR, the wait states, which board.c sets) is the one exception.
"""
import os
import re
import sys

WRITER = os.path.join("target", "flash.c")
FORBIDDEN_EVERYWHERE = [r"0x0?8192A3B", r"0x4C5D6E7F", r"OPTKEYR", r"0x40022008"]
WRITER_ONLY = [r"0x45670123", r"0xCDEF89AB", r"KEYR", r"FLASH_CR\b", r"FLASH_AR\b", r"FLASH_SR\b",
               r"0x4002200[4CF]", r"0x400220(1[0-9A-F]|2[0-3])", r"\bflash_(unlock|lock|program|erase)\w*"]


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
            if rel != WRITER:
                for pattern in WRITER_ONLY:
                    if re.search(pattern, text, re.IGNORECASE):
                        problems.append(f"{rel}: {pattern} belongs in {WRITER} only")
    for p in problems:
        print(f"check_sources: {p}", file=sys.stderr)
    print(f"{'FAIL' if problems else 'ok  '} check_sources: the flash keys and registers only in {WRITER}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
