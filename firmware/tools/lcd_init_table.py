#!/usr/bin/env python3
"""List the register writes of an LCD init routine from Ghidra pseudocode (DumpAll output).

The panel sits on the FSMC bus: a write to 0x60000000 is a command (16-bit, NT35510 style:
high byte = register, low byte = parameter index) and a write to 0x60020000 is its data.

usage: lcd_init_table.py FILE.c FUNCTION_ADDRESS(hex)
Prints one line per register: REG: byte byte ...; delays as "delay N".
"""
import re
import sys

src = open(sys.argv[1]).read()
want = "address: 0x%x " % int(sys.argv[2], 16)
body = next(b for b in re.split(r"(?m)^//==== ", src) if b.startswith("// " + want))

rows, current = [], None
for line in body.splitlines():
    line = line.strip()
    m = re.match(r"DAT_60000000 = (0x[0-9a-f]+|\d+);", line)
    if m:
        cmd = int(m.group(1), 0)
        reg, index = cmd >> 8, cmd & 0xFF
        if current is None or current[0] != reg or index != len(current[1]):
            current = [reg, []]
            rows.append(current)
        current[1].append(None)
        continue
    m = re.match(r"\*\w+(?:/\*[^*]*\*/)? = (0x[0-9a-f]+|\d+);", line)
    if m and current is not None and current[1] and current[1][-1] is None:
        current[1][-1] = int(m.group(1), 0)
        continue
    m = re.match(r"FUN_[0-9a-f]+\((0x[0-9a-f]+|\d+)\);", line)
    if m:
        rows.append(["delay", int(m.group(1), 0)])
        current = None

for reg, values in rows:
    if reg == "delay":
        print(f"delay {values}")
    else:
        print(f"{reg:02X}: " + " ".join("--" if v is None else f"{v:02X}" for v in values))
