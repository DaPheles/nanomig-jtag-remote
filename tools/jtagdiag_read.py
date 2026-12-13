#!/usr/bin/env python3
"""Read the GW_JTAG timing log of rtl/jtagdiag (loaded to SRAM)."""
import sys, os
sys.path.insert(0, os.path.dirname(__file__))
from tangjtag import TangJtag
j = TangJtag()
j.reset()
j.shift_ir(0x42)                    # logging starts once ER1 is active
j.shift_dr(0b10110010, 8)           # one DR scan, TDI pattern LSB first: 0,1,0,0,1,1,0,1
j.shift_ir(0x43)                    # stop logging (en1 drops at Update-IR), select readout
log = j.shift_dr(0, 384) >> int(os.environ.get("SKEW", "0"))
j.reset(); j.close()
entries = [(log >> (6 * k)) & 0x3F for k in range(64)]   # k=0 newest
print(" #  tdi tlr rti1 pause upd shcap")
for n, e in enumerate(reversed(entries)):
    if n < 20: continue
    print(f"{n:2d}   {e>>5&1}   {e>>4&1}   {e>>3&1}    {e>>2&1}    {e>>1&1}    {e&1}")
