#!/usr/bin/env python3
"""Read-only JTAG probe of the Tang Nano 20K through its BL616 FT2232 emulation.

- reads IDCODE after TAP reset (expect 0x0000081b for GW2AR-18)
- selects user instruction 0x42 (ER1) and 0x43 (ER2) and shifts 32 bits of DR,
  to see what the stock bitstream returns (no user logic attached -> constant data)
"""
import sys
from pyftdi.jtag import JtagEngine
from pyftdi.bits import BitSequence

URL = sys.argv[1] if len(sys.argv) > 1 else "ftdi://0x0403:0x6010/1"
IR_LEN = 8

eng = JtagEngine(trst=False, frequency=1e6)
eng.configure(URL)
eng.reset()
idcode = int(eng.read_dr(32))
print(f"IDCODE      : 0x{idcode:08x}")

for ir in (0x11, 0x42, 0x43):
    eng.write_ir(BitSequence(ir, length=IR_LEN))
    dr = eng.shift_register(BitSequence(0xA5A5_5A5A, length=32))
    eng.go_idle()
    print(f"IR 0x{ir:02x} DR32: 0x{int(dr):08x}")

eng.reset()
eng.close()
