"""tools/check_sources.py must refuse the flash keys or registers anywhere but src/target/flash.c,
and the option-byte keys anywhere at all: run on copies of src with one line added.

    python3 tests/test_check_sources.py
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "src")
CHECK = os.path.join(HERE, "..", "tools", "check_sources.py")


def run(src):
    return subprocess.run([sys.executable, CHECK, src], capture_output=True, text=True).returncode


def main():
    cases = {
        "the sources as they are": (None, None, 0),
        "flash key 1 in board.c": ("target/board.c", "#define K 0x45670123u\n", 1),
        "flash key 2 in a common file": ("common/sweep.c", "/* 0xCDEF89AB */\n", 1),
        "FLASH_CR named in commands.c": ("common/commands.c", "#define FLASH_CR (*(volatile unsigned *)0x40022010u)\n", 1),
        "the key register's address in main.c": ("target/main.c", "volatile unsigned *k = (void *)0x40022004;\n", 1),
        "an option-byte key in the writer": ("target/flash.c", "#define OPT 0x08192A3Bu\n", 1),
        "a call named flash_unlock": ("target/lcd.c", "void flash_unlock(void);\n", 1),
        "the SPI flash selected in touch.c": ("target/touch.c", "static void f(void) { gpio_clear(GPIOE, GPIO1); }\n", 1),
        "port E's reset register in lcd.c": ("target/lcd.c", "#define X GPIO_BRR(GPIOE)\n", 1),
        "the SPI writer called from main.c": ("target/main.c", "void g(void) { spiflash_write_block(1, 0); }\n", 1),
        "the block writer called from ui.c": ("common/ui.c", "void h(void) { engine_drive_write_block(1, 0); }\n", 1),
    }
    failures = 0
    for name, (rel, line, want) in cases.items():
        with tempfile.TemporaryDirectory() as d:
            copy = os.path.join(d, "src")
            shutil.copytree(SRC, copy)
            if rel:
                with open(os.path.join(copy, rel), "a") as f:
                    f.write(line)
            got = run(copy)
            if got != want:
                failures += 1
                print(f"  FAIL {name}: check_sources returned {got}, want {want}")
    print(f"{'FAIL' if failures else 'ok  '} test_check_sources: {len(cases)} cases" + (f", {failures} failed" if failures else ""))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
