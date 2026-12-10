#!/usr/bin/env python3
"""Recover the initial contents of RAM (.data) from a Keil-built Cortex-M image.

The start-up code copies .data from flash through a small decompressor. This finds the
region table, runs the same decompression, and writes the result, so the initial value of
any RAM variable can be read.

usage: keil_data.py IMAGE BASE(hex) OUT.bin          write the initial RAM image
       keil_data.py IMAGE BASE(hex) - ADDR [COUNT]   print COUNT 32-bit words at RAM address ADDR
"""
import struct
import sys


def find_region(img, base):
    """(load address, RAM address, size) of the compressed .data region."""
    end = base + len(img)
    for off in range(0, len(img) - 16, 4):
        load, ram, size, handler = struct.unpack_from("<IIII", img, off)
        if base <= load < end and 0x20000000 <= ram < 0x20020000 and 0 < size < 0x20000 \
                and base <= handler < end and load > base + off:
            return load, ram, size
    raise SystemExit("no region table found")


def decompress(src, size):
    out = bytearray()
    i = 0
    while len(out) < size:
        b = src[i]; i += 1
        literals = b & 7
        if literals == 0:
            literals = src[i]; i += 1
        count = b >> 4
        if count == 0:
            count = src[i]; i += 1
        out += src[i:i + literals - 1]; i += literals - 1
        if b & 8:
            start = len(out) - src[i]; i += 1
            for n in range(count + 2):
                out.append(out[start + n])
        else:
            out += bytes(count)
    return bytes(out[:size])


def main():
    img = open(sys.argv[1], "rb").read()
    base = int(sys.argv[2], 16)
    load, ram, size = find_region(img, base)
    data = decompress(img[load - base:], size)
    if sys.argv[3] != "-":
        open(sys.argv[3], "wb").write(data)
        print(f".data: {size} bytes at 0x{ram:08x}, loaded from 0x{load:08x} -> {sys.argv[3]}")
        return
    addr = int(sys.argv[4], 16)
    count = int(sys.argv[5]) if len(sys.argv) > 5 else 1
    for n in range(count):
        a = addr + 4 * n
        print(f"0x{a:08x}: 0x{struct.unpack_from('<I', data, a - ram)[0]:08x}")


if __name__ == "__main__":
    main()
