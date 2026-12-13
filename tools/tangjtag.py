#!/usr/bin/env python3
"""Minimal JTAG driver for the Tang Nano 20K's BL616 FT2232 emulation.

pyftdi's JtagEngine uses MPSSE opcodes the BL616 firmware rejects (0x2C/0x2E: read on -ve edge,
answered with 0xFA = "bad command"). This driver only uses opcodes verified to work on the board
(tools probe, 2026-12-13), the same set openFPGALoader relies on:

  0x4B  clock TMS out (LSB first, bit 7 = TDI)
  0x6B  clock TMS out + read TDO
  0x39  clock data bytes out (-ve) / in (+ve), LSB first
  0x3B  clock data bits  out (-ve) / in (+ve), LSB first
  0x87  send immediate

All shift helpers start and end in Run-Test/Idle.
"""
from pyftdi.ftdi import Ftdi

URL_DEFAULT = "ftdi://0x0403:0x6010/1"
IR_LEN = 8


class TangJtag:
    def __init__(self, url=URL_DEFAULT, frequency=1e6, byte_mode=True):
        # byte_mode=False: shift data with 0x3B bit commands only (see _shift)
        self.byte_mode = byte_mode
        self.ftdi = Ftdi()
        # ADBUS0 TCK out, 1 TDI out, 2 TDO in, 3 TMS out (initial TMS=1)
        self.ftdi.open_mpsse_from_url(url, direction=0x0B, initial=0x08, frequency=frequency)
        # The BL616 answers in 512-byte USB packets although it poses as a full-speed FT2232:
        # with pyftdi's default 128-byte read chunk, replies over ~100 bytes fail with
        # "UsbError: [Errno 75] Overflow". Large chunks also cut USB round trips.
        self.ftdi.read_data_set_chunksize(4096)
        self.ftdi.write_data_set_chunksize(4096)
        # Without this, reads over ~512 bytes wait for the 16 ms latency timer (measured:
        # 256 symbols 20 ms instead of 3.4 ms).
        self.ftdi.set_latency_timer(1)
        self.ftdi.purge_buffers()

    def close(self):
        self.ftdi.close()

    # ---- low level ---------------------------------------------------------------------
    def _tms(self, bits, n, tdi=0):
        """clock n (1..7) TMS bits, LSB first, without reading"""
        return bytes([0x4B, n - 1, (bits & 0x7F) | (0x80 if tdi else 0)])

    def _xfer(self, cmd, nread):
        self.ftdi.write_data(cmd + bytes([0x87]))
        if not nread:
            return b""
        data = self.ftdi.read_data_bytes(nread, attempt=20)
        if len(data) != nread:
            raise IOError(f"short read {len(data)}/{nread}: {data.hex()}")
        # no check for 0xFA ("bad command") here: shifted data may itself start with 0xFA
        return data

    def reset(self):
        """Test-Logic-Reset, then Run-Test/Idle"""
        self._xfer(self._tms(0b011111, 6), 0)   # 5x TMS=1 -> TLR, 1x TMS=0 -> RTI

    def _shift(self, value, nbits, pre=b"", post=b""):
        """In Shift-xR: shift nbits (LSB first), last bit with TMS=1 (-> Exit1). Returns TDO bits.
        pre/post: TMS commands sent in the same USB write (no reads)."""
        cmd = bytearray(pre)
        nread = 0
        body = nbits - 1
        nbytes, rbits = divmod(body, 8) if self.byte_mode else (0, 0)
        v = value
        if nbytes:
            cmd += bytes([0x39, (nbytes - 1) & 0xFF, (nbytes - 1) >> 8])
            cmd += (v & ((1 << (8 * nbytes)) - 1)).to_bytes(nbytes, "little")
            v >>= 8 * nbytes
            nread += nbytes
        if not self.byte_mode:
            chunks = [8] * (body // 8) + ([body % 8] if body % 8 else [])
            for n in chunks:
                cmd += bytes([0x3B, n - 1, v & ((1 << n) - 1)])
                v >>= n
            nread += len(chunks)
        elif rbits:
            cmd += bytes([0x3B, rbits - 1, v & ((1 << rbits) - 1)])
            v >>= rbits
            nread += 1
        # last bit: TMS=1 with TDI = last data bit, read TDO
        cmd += bytes([0x6B, 0x00, 0x01 | (0x80 if (v & 1) else 0)])
        nread += 1
        cmd += post
        data = self._xfer(bytes(cmd), nread)
        # reassemble TDO
        out, pos, idx = 0, 0, 0
        if not self.byte_mode:
            for n in chunks:
                out |= (data[idx] >> (8 - n)) << pos
                pos += n
                idx += 1
            out |= ((data[idx] >> 7) & 1) << pos
            return out
        if nbytes:
            out |= int.from_bytes(data[:nbytes], "little")
            pos = 8 * nbytes
            idx = nbytes
        if rbits:
            out |= (data[idx] >> (8 - rbits)) << pos   # bits arrive MSB-aligned
            pos += rbits
            idx += 1
        out |= ((data[idx] >> 7) & 1) << pos           # last bit at bit 7
        return out

    def shift_ir(self, value, nbits=IR_LEN):
        """RTI -> Shift-IR -> ... -> Update-IR -> RTI"""
        self._xfer(self._tms(0b0011, 4), 0)              # 1,1,0,0: SelDR, SelIR, Capture-IR, Shift-IR
        r = self._shift(value, nbits)
        self._xfer(self._tms(0b01, 2), 0)                # 1,0: Update-IR, RTI
        return r

    def shift_dr(self, value, nbits):
        """RTI -> Capture-DR -> Shift-DR -> ... -> Update-DR -> RTI; returns captured bits"""
        # one USB write: 1,0,0: SelDR, Capture-DR, Shift-DR ... 1,0: Update-DR, RTI
        return self._shift(value, nbits, pre=self._tms(0b001, 3), post=self._tms(0b01, 2))

    def idcode(self):
        self.reset()
        self.shift_ir(0x11)
        return self.shift_dr(0, 32)


if __name__ == "__main__":
    j = TangJtag()
    print(f"IDCODE 0x{j.idcode():08x} (GW2AR-18: 0x0000081b)")
    j.close()
