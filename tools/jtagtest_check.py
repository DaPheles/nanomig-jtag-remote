#!/usr/bin/env python3
"""M2 hardware check: talk to rtl/jtagtest* (loaded into SRAM) via user IR 0x42 (ER1).

Capture returns {A5, update_count, last[15:0]}; each written value appears on the LEDs
(low 6 bits, active low) and in the next capture. Prints PASS/FAIL.
"""
import sys, time, os
sys.path.insert(0, os.path.dirname(__file__))
from tangjtag import TangJtag

ER1 = 0x42
j = TangJtag()
print(f"IDCODE 0x{j.idcode():08x} (expect 0x0000081b)")
j.shift_ir(ER1)

first = j.shift_dr(0, 32)
print(f"capture: 0x{first:08x}  (magic {first >> 24:02x}, count {(first >> 16) & 0xff})")
ok = (first >> 24) == 0xA5
prev_cnt = ((first >> 16) + 1) & 0xFF   # the read scan itself is an Update-DR too
for v in (0x0001, 0x0002, 0x0004, 0x0008, 0x0010, 0x0020, 0x003F, 0x1234, 0xBEEF, 0x0000):
    j.shift_dr(v, 32)            # write v (returns the old state)
    r = j.shift_dr(v, 32)        # capture shows v; writes v again
    cnt = (r >> 16) & 0xFF
    good = (r >> 24) == 0xA5 and (r & 0xFFFF) == v and cnt == (prev_cnt + 1) & 0xFF
    print(f"write 0x{v:04x} -> 0x{r:08x} {'ok' if good else 'MISMATCH'}")
    prev_cnt = (cnt + 1) & 0xFF   # the second scan also counted as an update
    ok &= good
    time.sleep(0.3)               # watch the LEDs walk
j.reset(); j.close()
print("PASS - user JTAG channel works" if ok else "FAIL - see docs/PLAN.md, 'M2 decision gate'")
sys.exit(0 if ok else 1)
