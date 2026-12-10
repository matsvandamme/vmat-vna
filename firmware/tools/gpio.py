#!/usr/bin/env python3
"""List HAL_GPIO_Init-style calls: gpio.py FILE.c INITFUNC  (e.g. FUN_08012ddc)"""
import re, sys
src = open(sys.argv[1]).read(); fn = sys.argv[2]
MODE = {0:'IN',1:'OUT_PP',0x11:'OUT_OD',2:'AF_PP',0x12:'AF_OD',3:'ANALOG',0x10110000:'IT_RISING',0x10210000:'IT_FALLING',0x10310000:'IT_BOTH'}
def pins(m):
    return ','.join(str(i) for i in range(16) if m >> i & 1)
for blk in re.split(r'(?m)^//==== ', src)[1:]:
    head = blk.split('\n', 1)[0]
    addr = re.search(r'address: (0x[0-9a-f]+)', head).group(1)
    var = {}; loc = {}
    for line in blk.split('\n'):
        m = re.match(r'\s*(\w+) = \(?\w*\s*\*?\)?_?DAT_[0-9a-f]+/\*=(0x[0-9a-f]+)( \w+)?', line)
        if m: var[m.group(1)] = (m.group(2), (m.group(3) or '').strip())
        m = re.match(r'\s*(local_\w+|uStack_\w+|auStack_\w+ ?\[\d+\]) = ([^;]+);', line)
        if m:
            v = m.group(2)
            mm = re.search(r'/\*=(0x[0-9a-f]+)', v)
            loc[m.group(1)] = mm.group(1) if mm else v
        if fn + '(' in line and 'void ' + fn not in line:
            m = re.search(re.escape(fn) + r'\(([^,]+),', line)
            arg = m.group(1).strip() if m else '?'
            mm = re.search(r'/\*=(0x[0-9a-f]+) (\w+)', arg)
            port = mm.group(2) if mm else var.get(arg, (arg, ''))[1] or arg
            items = sorted(loc.items(), key=lambda kv: -int(re.sub(r'\D', '', kv[0].split('[')[0]) or 0, 16) if re.search(r'_([0-9a-f]+)', kv[0]) else 0)
            vals = []
            for k, v in items:
                try: vals.append(int(v, 0))
                except ValueError: vals.append(v)
            desc = ''
            if vals and isinstance(vals[0], int):
                desc = 'pins[%s]' % pins(vals[0])
                if len(vals) > 1: desc += ' mode=%s' % (MODE.get(vals[1], vals[1]) if isinstance(vals[1], int) else vals[1])
                if len(vals) > 2: desc += ' pull=%s' % vals[2]
                if len(vals) > 3: desc += ' speed=%s' % vals[3]
            print('%s %-6s %s   raw=%s' % (addr, port, desc, dict(items)))
