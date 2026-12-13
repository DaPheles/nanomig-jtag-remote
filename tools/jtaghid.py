#!/usr/bin/env python3
"""PC side of the NanoMig JTAG HID bridge (NanoMig/src/misc/jtag_hid.v).

Library:
    hid = JtagHid()
    hid.key(0x04, pressed=True)          # USB HID usage, modifiers E0..E7 allowed
    hid.mouse(buttons=1, dx=5, dy=-3)
    hid.joystick(index=1, bits=JOY_UP | JOY_FIRE1)

CLI (for testing):
    jtaghid.py status
    jtaghid.py type "hello world"        # types into the Amiga (US layout usages)
    jtaghid.py mouse 20 0 [buttons]      # relative move
    jtaghid.py joy 1 0x18 [hold_s]       # index, bits; released after hold_s
    jtaghid.py reset                     # Ctrl + Left Amiga + Right Amiga (keyboard reset)
"""
import os, sys, time
sys.path.insert(0, os.path.dirname(__file__))
from tangjtag import TangJtag

ER1 = 0x42

# joystick bits, as hid.v / the Companion use them
JOY_RIGHT, JOY_LEFT, JOY_DOWN, JOY_UP = 0x01, 0x02, 0x04, 0x08
JOY_FIRE1, JOY_FIRE2 = 0x10, 0x20

HID_KEYBOARD, HID_MOUSE, HID_JOYSTICK = 1, 2, 3


class BridgeError(IOError):
    pass


class JtagHid:
    def __init__(self, url=None, frequency=6e6):
        self.mcu = None
        self.drops = 0
        self.j = TangJtag(url, frequency) if url else TangJtag(frequency=frequency)
        self.j.reset()
        self.j.shift_ir(ER1)
        self.seq = 0
        st = self.status()
        if (st["raw"] >> 14) & 3 == 2:            # jtagmcu core: HID messages are SPI transactions
            self.j.close()
            from jtagmcu import JtagMcu
            self.mcu = JtagMcu(url, frequency)
            self.version = 2
            return
        if st["magic"] != 0xA5:
            self.close()
            raise BridgeError(f"no JTAG HID bridge in the FPGA (status magic 0x{st['magic']:02x}); "
                              "is a jtaghid core loaded?")
        self.version = st["version"]
        self.seq = st["seq"]          # continue after the FPGA's last accepted seq
        self.drops = 0

    def close(self):
        if self.mcu:
            self.mcu.close()
            return
        try:
            self.j.reset()
        finally:
            self.j.close()

    @staticmethod
    def _decode(r):
        return {"magic": r & 0xFF, "busy": (r >> 8) & 1, "dropped": (r >> 9) & 1,
                "seq": (r >> 10) & 0xF, "version": (r >> 14) & 3, "raw": r}

    def status(self):
        if self.mcu:
            self.mcu.poll()
            return {"magic": 0xA5, "busy": 0, "dropped": 0, "seq": self.seq, "version": 2,
                    "irq": self.mcu.irq}
        return self._decode(self.j.shift_dr(0, 64))

    def send(self, payload, timeout=0.2, retries=20):
        """Send one HID message (cmd + up to 5 bytes). Waits while the bridge is busy and
        resends if the FPGA did not accept it (confirmed via the seq field)."""
        assert 1 <= len(payload) <= 6
        if self.mcu:
            self.mcu.transfer(1, payload)          # target 1 = HID, exactly as the Companion
            return None
        data = int.from_bytes(bytes(payload).ljust(6, b"\0"), "little")
        for attempt in range(retries):
            t_end = time.monotonic() + timeout
            while self.status()["busy"]:
                if time.monotonic() > t_end:
                    raise BridgeError("bridge stays busy (Companion SPI traffic?)")
            self.seq = (self.seq + 1) & 0xF
            frame = 0x5A | (self.seq << 8) | (len(payload) << 12) | (data << 16)
            self.j.shift_dr(frame, 64)
            st = self.status()             # next scan confirms acceptance (~0.5 ms)
            if st["seq"] == self.seq:
                return st
            self.drops += 1
        raise BridgeError(f"frame not accepted after {retries} attempts (last status {st})")

    # ---- message helpers -----------------------------------------------------------------
    def key(self, usage, pressed=True):
        if 0xE0 <= usage <= 0xE7:               # modifiers are sent as 0x68+i (like the Companion)
            usage = 0x68 + (usage - 0xE0)
        self.send([HID_KEYBOARD, (usage & 0x7F) | (0 if pressed else 0x80)])

    def mouse(self, buttons=0, dx=0, dy=0, wheel=None):
        def s8(v):
            return max(-127, min(127, int(v))) & 0xFF
        msg = [HID_MOUSE, buttons & 7, s8(dx), s8(dy)]
        if wheel is not None:
            msg.append(s8(wheel))
        self.send(msg)

    def joystick(self, index, bits):
        self.send([HID_JOYSTICK, index & 1, bits & 0xFF, 0x80, 0x80, 0x00])


# ---- text typing (US layout USB usages) ------------------------------------------------------
_US = {**{chr(ord('a') + i): (0x04 + i, False) for i in range(26)},
       **{chr(ord('A') + i): (0x04 + i, True) for i in range(26)},
       **{str(i): (0x1E + i - 1, False) for i in range(1, 10)}, '0': (0x27, False),
       ' ': (0x2C, False), '\n': (0x28, False), '\t': (0x2B, False),
       '-': (0x2D, False), '_': (0x2D, True), '=': (0x2E, False), '+': (0x2E, True),
       '[': (0x2F, False), '{': (0x2F, True), ']': (0x30, False), '}': (0x30, True),
       '\\': (0x31, False), '|': (0x31, True), ';': (0x33, False), ':': (0x33, True),
       "'": (0x34, False), '"': (0x34, True), '`': (0x35, False), '~': (0x35, True),
       ',': (0x36, False), '<': (0x36, True), '.': (0x37, False), '>': (0x37, True),
       '/': (0x38, False), '?': (0x38, True), '!': (0x1E, True), '@': (0x1F, True),
       '#': (0x20, True), '$': (0x21, True), '%': (0x22, True), '^': (0x23, True),
       '&': (0x24, True), '*': (0x25, True), '(': (0x26, True), ')': (0x27, True)}
LSHIFT = 0xE1


def type_text(hid, text, delay=0.03):
    for ch in text:
        if ch not in _US:
            continue
        usage, shift = _US[ch]
        if shift:
            hid.key(LSHIFT, True)
        hid.key(usage, True); time.sleep(delay)
        hid.key(usage, False)
        if shift:
            hid.key(LSHIFT, False)
        time.sleep(delay)


def main(argv):
    if len(argv) < 2:
        print(__doc__); return 1
    hid = JtagHid()
    try:
        cmd = argv[1]
        if cmd == "status":
            print(hid.status(), "version", hid.version)
        elif cmd == "type":
            type_text(hid, " ".join(argv[2:]))
        elif cmd == "mouse":
            dx, dy = int(argv[2]), int(argv[3])
            btn = int(argv[4], 0) if len(argv) > 4 else 0
            hid.mouse(btn, dx, dy)
            if btn:
                time.sleep(0.1); hid.mouse(0, 0, 0)
        elif cmd == "reset":
            combo = (0xE0, 0xE3, 0xE7)       # LCtrl, LGUI (= Left Amiga), RGUI (= Right Amiga)
            for k in combo:
                hid.key(k, True); time.sleep(0.05)
            time.sleep(0.3)
            for k in reversed(combo):
                hid.key(k, False)
        elif cmd == "joy":
            idx, bits = int(argv[2]), int(argv[3], 0)
            hold = float(argv[4]) if len(argv) > 4 else 0.5
            hid.joystick(idx, bits); time.sleep(hold); hid.joystick(idx, 0)
        else:
            print(__doc__); return 1
        if hid.drops:
            print(f"(retried {hid.drops} dropped frames)")
    finally:
        hid.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
