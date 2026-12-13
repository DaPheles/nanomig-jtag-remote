#!/usr/bin/env python3
"""PC side of the JTAG Companion link (NanoMig/src/misc/jtag_mcu.v, build option jtagmcu).

The PC takes the place of the FPGA Companion's SPI master: every SPI transaction the
Companion would send (target byte + data bytes) is sent as symbols over JTAG ER1, and the
reply bytes come back exactly as the SPI would have returned them.

Library:
    m = JtagMcu()
    r = m.transfer(0, [0, 0, 0, 0, 0, 0])     # sys status -> r[2:4] == [0x5c, 0x42]
    with m.batch() as b:                      # several transactions in one USB round trip
        b.transfer(2, [1, 1])                 # OSD on
        b.transfer(1, [1, 0x04])              # key 'a' down
    m.irq                                     # Companion interrupt line (after any call)

CLI:
    jtagmcu.py status                  # core handshake as the Companion does it at boot
    jtagmcu.py osd "text"              # show a test picture on the OSD (HDMI)
    jtagmcu.py osd off
    jtagmcu.py bench                   # throughput
"""
import os, sys, time
sys.path.insert(0, os.path.dirname(__file__))
from tangjtag import TangJtag

ER1 = 0x42
VERSION = 2
NOP, BEGIN, END, BYTE, CLEAR, ID = 0x0000, 0x5100, 0x5200, 0x5300, 0x5400, 0x5F00
PAD = 3                     # trailing NOPs: replies show up two symbols after their op
MAX_SYM = 512               # symbols per scan (1 KiB each way; ~75 KB/s payload measured)

TARGET_SYS, TARGET_HID, TARGET_OSD, TARGET_SDC = 0, 1, 2, 3


class BridgeError(IOError):
    pass


class JtagMcu:
    def __init__(self, url=None, frequency=6e6):
        self.j = TangJtag(url, frequency) if url else TangJtag(frequency=frequency)
        self.j.reset()
        self.j.shift_ir(ER1)
        self.count = None
        self.irq = False
        self.scans = 0
        r = self.j.shift_dr(0, 64)               # NOPs for this core, ignored by a jtag_hid core
        if r & 0xFF == 0xA5:
            self.close()
            raise BridgeError("the FPGA runs the jtaghid core (keyboard/mouse only), "
                              "not the jtagmcu core")
        if (r >> 14) & 3 != 2:
            self.close()
            raise BridgeError(f"no JTAG Companion bridge in the FPGA (status 0x{r & 0xFFFF:04x})")
        self.count = (r >> 56) & 0xF
        self._run([CLEAR])
        v = self._run([ID])
        if v != [VERSION]:
            self.close()
            raise BridgeError(f"bridge version {v}, expected {VERSION}")

    def close(self):
        try:
            self.j.reset()
        finally:
            self.j.close()

    # ---- symbol level ---------------------------------------------------------------------
    def _scan(self, syms):
        syms = list(syms) + [NOP] * PAD
        n = len(syms)
        v = 0
        for i, s in enumerate(syms):
            v |= s << (16 * i)
        r = self.j.shift_dr(v, 16 * n)
        self.scans += 1
        replies = []
        for i in range(n):
            s = (r >> (16 * i)) & 0xFFFF
            if s >> 14 != 2:
                raise BridgeError(f"bad status symbol 0x{s:04x} at {i}/{n}")
            c = (s >> 8) & 0xF
            if c != self.count:
                if c != (self.count + 1) & 0xF:
                    raise BridgeError(f"lost reply (count {self.count} -> {c}) at {i}/{n}")
                replies.append(s & 0xFF)
                self.count = c
        last = (r >> (16 * (n - 1))) & 0xFFFF
        self.irq = bool(last & 0x1000)
        if last & 0x2000:
            raise BridgeError("overrun: the FPGA missed a symbol (JTAG clock too fast?)")
        return replies

    def _run(self, syms):
        """send symbols (in as many scans as needed), return all replies"""
        want = sum(1 for s in syms if s & 0xFF00 in (BYTE, ID))
        out = []
        for k in range(0, max(len(syms), 1), MAX_SYM):
            out += self._scan(syms[k:k + MAX_SYM])
        if len(out) != want:
            raise BridgeError(f"expected {want} replies, got {len(out)}")
        return out

    # ---- SPI level --------------------------------------------------------------------------
    @staticmethod
    def _syms(target, data):
        return [BEGIN, BYTE | target] + [BYTE | (b & 0xFF) for b in data] + [END]

    def transfer(self, target, data):
        """one SPI transaction; returns the reply byte for each data byte"""
        return self._run(self._syms(target, data))[1:]

    def poll(self):
        """refresh self.irq"""
        self._scan([])
        return self.irq

    def batch(self):
        return _Batch(self)


class _Batch:
    """collects transactions, sends them in one scan; results in .replies (list per transfer)"""

    def __init__(self, m):
        self.m, self.syms, self.lens, self.replies = m, [], [], []

    def transfer(self, target, data):
        self.syms += JtagMcu._syms(target, data)
        self.lens.append(len(data) + 1)

    def __enter__(self):
        return self

    def __exit__(self, et, ev, tb):
        if et is None:
            out = self.m._run(self.syms)
            for n in self.lens:
                self.replies.append(out[1:n])
                out = out[n:]


# ---- tests ---------------------------------------------------------------------------------
def core_status(m):
    r = m.transfer(TARGET_SYS, [0, 0, 0, 0, 0, 0])   # SPI_SYS_STATUS, dummy, b0, b1, core id, coldboot
    return r


def osd_picture(m, text):
    """render text with pygame into the 128x64 OSD (8x8 tiles, vertical bytes, LSB on top)"""
    os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")
    import pygame
    pygame.font.init()
    surf = pygame.Surface((128, 64))
    surf.fill((0, 0, 0))
    pygame.draw.rect(surf, (255, 255, 255), (0, 0, 128, 64), 1)
    font = pygame.font.SysFont("dejavusans", 14, bold=True)
    for i, line in enumerate(text.split("\\n")[:3]):
        img = font.render(line, False, (255, 255, 255))
        surf.blit(img, ((128 - img.get_width()) // 2, 6 + 19 * i))
    with m.batch() as b:
        for row in range(8):
            tiles = []
            for x in range(128):
                byte = 0
                for bit in range(8):
                    if surf.get_at((x, row * 8 + bit))[0] > 127:
                        byte |= 1 << bit
                tiles.append(byte)
            b.transfer(TARGET_OSD, [2, (row << 4) | 0] + tiles)   # SPI_OSD_WRITE, tile address, data
        b.transfer(TARGET_OSD, [1, 1])                             # SPI_OSD_ENABLE, on


def main(argv):
    m = JtagMcu()
    try:
        cmd = argv[1] if len(argv) > 1 else "status"
        if cmd == "status":
            r = core_status(m)
            ok = r[2:4] == [0x5C, 0x42]
            print(f"sys status replies {' '.join(f'{b:02x}' for b in r)} -> "
                  + (f"core OK, core id {r[4]}, coldboot {r[5]}" if ok else "UNEXPECTED")
                  + f", irq={'pending' if m.irq else 'idle'}")
            return 0 if ok else 1
        if cmd == "osd":
            if len(argv) > 2 and argv[2] == "off":
                m.transfer(TARGET_OSD, [1, 0])
            else:
                osd_picture(m, argv[2] if len(argv) > 2 else "JTAG\\nCompanion\\nbridge OK")
            print("done")
            return 0
        if cmd == "bench":
            t = time.perf_counter(); n = 200
            for _ in range(n):
                core_status(m)
            dt = time.perf_counter() - t
            print(f"{n} small transactions: {dt / n * 1000:.2f} ms each")
            t = time.perf_counter()
            r = m.transfer(TARGET_SYS, [0] * 512)
            dt = time.perf_counter() - t
            print(f"512-byte transaction: {dt * 1000:.1f} ms ({512 / dt / 1024:.0f} KiB/s)")
            return 0
        print(__doc__)
        return 2
    finally:
        m.close()


if __name__ == "__main__":
    sys.exit(main(sys.argv))
