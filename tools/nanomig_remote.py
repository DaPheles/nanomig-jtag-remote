#!/usr/bin/env python3
"""NanoMig remote: use this PC's keyboard and mouse (and optionally a gamepad) as the
Amiga's keyboard, mouse and joystick, via the JTAG bridge in a *_jtaghid or *_jtagmcu core.

With --companion the input goes to the FPGA Companion running on this PC
(companion/linux/nanomig-companion, started by `remote.sh --companion`) instead of straight
to the FPGA. The Companion then also provides the SD card, floppies and the F12 menu.

    Click into the window          capture keyboard + mouse (everything goes to the Amiga)
    F12  or  Pause                 release the capture (also: Right Ctrl + Right Alt)
    Shift + F12                    quit (when not captured: Esc, Q or closing the window)
      with --companion:            F12 / Shift+F12 open the Companion's menus instead,
                                   Pause releases and Shift + Pause quits
    Scroll Lock  or  F11           cycle keyboard mode:  KEYBOARD -> JOY PORT 2 -> JOY PORT 1
    In JOY mode                    arrows / keypad 8 2 4 6 (7 9 1 3 diagonals) = directions
                                   Right Ctrl, Left Alt, keypad 0 = fire 1
                                   Right Shift, keypad .          = fire 2
                                   every other key still types on the Amiga keyboard

Without --companion there is no F12 on-screen menu: it is drawn by the FPGA Companion.
"""
import argparse, os, socket, sys, time

sys.path.insert(0, os.path.dirname(__file__))
from jtaghid import (JtagHid, BridgeError, JOY_RIGHT, JOY_LEFT, JOY_DOWN, JOY_UP,
                     JOY_FIRE1, JOY_FIRE2)

# USB HID usages (= SDL scancodes, which pygame reports as event.scancode)
U_LCTRL, U_LSHIFT, U_LALT, U_LGUI, U_RCTRL, U_RSHIFT, U_RALT, U_RGUI = range(0xE0, 0xE8)
U_F11, U_F12, U_SCROLLLOCK, U_PAUSE = 0x44, 0x45, 0x47, 0x48
U_RIGHT, U_LEFT, U_DOWN, U_UP = 0x4F, 0x50, 0x51, 0x52
U_KP1, U_KP2, U_KP3, U_KP4, U_KP5, U_KP6, U_KP7, U_KP8, U_KP9, U_KP0, U_KPDOT = range(0x59, 0x64)

MODE_KEYS = {U_SCROLLLOCK, U_F11}
JOY_KEYS = {
    U_RIGHT: JOY_RIGHT, U_LEFT: JOY_LEFT, U_DOWN: JOY_DOWN, U_UP: JOY_UP,
    U_KP6: JOY_RIGHT, U_KP4: JOY_LEFT, U_KP2: JOY_DOWN, U_KP8: JOY_UP,
    U_KP7: JOY_UP | JOY_LEFT, U_KP9: JOY_UP | JOY_RIGHT,
    U_KP1: JOY_DOWN | JOY_LEFT, U_KP3: JOY_DOWN | JOY_RIGHT,
    U_RCTRL: JOY_FIRE1, U_LALT: JOY_FIRE1, U_KP0: JOY_FIRE1,
    U_RSHIFT: JOY_FIRE2, U_KPDOT: JOY_FIRE2,
}
MODES = ["KEYBOARD", "JOY PORT 2", "JOY PORT 1"]   # mode index -> Amiga port (None, 2, 1)
MODE_PORT = [None, 2, 1]

# pygame mouse button -> HID button bit (bit0 left, bit1 right, bit2 middle)
MOUSE_BITS = {1: 0x01, 3: 0x02, 2: 0x04}


class Remote:
    """Input logic, independent of pygame and of the hardware. `hid` needs key(),
    mouse() and joystick() like JtagHid."""

    def __init__(self, hid, swap=True, pad_port=2, companion=False):
        self.hid = hid
        # keys that release the capture; with the Companion F12 is its menu key
        self.release_keys = {U_PAUSE} if companion else {U_F12, U_PAUSE}
        self.swap = swap            # NanoMig OSD "Swap Joyst" (default On)
        self.pad_port = pad_port
        self.mode = 0
        self.held = set()           # usages currently pressed on the Amiga keyboard
        self.joy_held = {}          # usage -> bits, keys currently used as joystick
        self.pad_bits = 0
        self.port_bits = {1: 0, 2: 0}
        self.buttons = 0
        self.dx = self.dy = 0
        self.ungrab_request = False
        self.quit_request = False

    def port_index(self, port):
        # hid.v joystick1 reaches Amiga port 2 when "Swap Joyst" is On (NanoMig default)
        return (1 if port == 2 else 0) if self.swap else (0 if port == 2 else 1)

    # ---- keyboard ------------------------------------------------------------------------
    def key_down(self, u):
        if u in self.release_keys:         # unmapped on the Amiga side
            if {U_LSHIFT, U_RSHIFT} & self._pressed():
                self.quit_request = True
            self.ungrab_request = True
            return
        if u in MODE_KEYS:
            self.set_mode((self.mode + 1) % len(MODES))
            return
        if (u == U_RCTRL and U_RALT in self._pressed()) or (u == U_RALT and U_RCTRL in self._pressed()):
            self.ungrab_request = True
            return
        if MODE_PORT[self.mode] and u in JOY_KEYS:
            self.joy_held[u] = JOY_KEYS[u]
            self._update_joy()
        elif u not in self.held:
            self.held.add(u)
            self.hid.key(u, True)

    def key_up(self, u):
        if u in self.joy_held:
            del self.joy_held[u]
            self._update_joy()
        elif u in self.held:
            self.held.discard(u)
            self.hid.key(u, False)

    def _pressed(self):
        return self.held | set(self.joy_held)

    def set_mode(self, mode):
        self.release_all()
        self.mode = mode

    # ---- joystick ------------------------------------------------------------------------
    def set_pad(self, bits):
        if bits != self.pad_bits:
            self.pad_bits = bits
            self._update_joy()

    def _update_joy(self):
        kbits = 0
        for b in self.joy_held.values():
            kbits |= b
        want = {1: 0, 2: 0}
        if MODE_PORT[self.mode]:
            want[MODE_PORT[self.mode]] |= kbits
        if self.pad_port:
            want[self.pad_port] |= self.pad_bits
        for port in (1, 2):
            if want[port] != self.port_bits[port]:
                self.port_bits[port] = want[port]
                self.hid.joystick(self.port_index(port), want[port])

    # ---- mouse ---------------------------------------------------------------------------
    def motion(self, dx, dy):
        self.dx += dx
        self.dy += dy

    def button(self, b, pressed):
        bit = MOUSE_BITS.get(b)
        if not bit:
            return
        nb = (self.buttons | bit) if pressed else (self.buttons & ~bit)
        if nb != self.buttons:
            self.flush_mouse(force=True, buttons=nb)

    def flush_mouse(self, force=False, buttons=None):
        if buttons is not None:
            self.buttons = buttons
        while force or self.dx or self.dy:
            sx = max(-127, min(127, self.dx))
            sy = max(-127, min(127, self.dy))
            self.hid.mouse(self.buttons, sx, sy)
            self.dx -= sx
            self.dy -= sy
            force = False

    # ---- housekeeping --------------------------------------------------------------------
    def release_all(self):
        for u in sorted(self.held):
            self.hid.key(u, False)
        self.held.clear()
        self.joy_held.clear()
        self.dx = self.dy = 0
        if self.buttons:
            self.flush_mouse(force=True, buttons=0)
        self._update_joy()


class CompanionHid:
    """Sends the input to the PC Companion (companion/linux/mcu_hw_linux.c) as UDP packets:
    a USB boot keyboard report per change, mouse and joystick reports. Same interface as
    JtagHid (key, mouse, joystick)."""

    def __init__(self, port=5577, host="127.0.0.1"):
        self.addr = (host, port)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.mods = 0
        self.keys = []          # pressed non-modifier usages, in press order (max 6 reported)
        self.drops = 0

    def _send(self, data):
        try:
            self.sock.sendto(bytes(data), self.addr)
        except ConnectionRefusedError:      # Companion not (yet) running
            self.drops += 1

    def key(self, usage, pressed=True):
        if 0xE0 <= usage <= 0xE7:
            bit = 1 << (usage - 0xE0)
            self.mods = (self.mods | bit) if pressed else (self.mods & ~bit)
        elif pressed and usage not in self.keys:
            self.keys.append(usage)
        elif not pressed and usage in self.keys:
            self.keys.remove(usage)
        keys = (self.keys[:6] + [0] * 6)[:6]
        self._send([ord("K"), self.mods, 0] + keys)

    def mouse(self, buttons=0, dx=0, dy=0, wheel=0):
        def s8(v):
            return max(-127, min(127, int(v))) & 0xFF
        self._send([ord("M"), buttons & 7, s8(dx), s8(dy), s8(wheel or 0)])

    def joystick(self, index, bits):
        self._send([ord("J"), index & 1, bits & 0xFF, 0x80, 0x80, 0x00])

    def close(self):
        self.mods = 0
        self.keys = []
        self._send([ord("R")])
        self.sock.close()


# ---- gamepad (optional) --------------------------------------------------------------------
def pad_bits(js):
    bits = 0
    ax = js.get_axis(0) if js.get_numaxes() > 0 else 0
    ay = js.get_axis(1) if js.get_numaxes() > 1 else 0
    if js.get_numhats() > 0:
        hx, hy = js.get_hat(0)
        ax = ax or hx
        ay = ay or -hy
    if ax > 0.5: bits |= JOY_RIGHT
    if ax < -0.5: bits |= JOY_LEFT
    if ay > 0.5: bits |= JOY_DOWN
    if ay < -0.5: bits |= JOY_UP
    nb = js.get_numbuttons()
    if nb > 0 and js.get_button(0): bits |= JOY_FIRE1
    if nb > 1 and js.get_button(1): bits |= JOY_FIRE2
    return bits


class CountingHid:
    """Wraps JtagHid: counts messages and time spent; dry-run prints instead."""

    def __init__(self, hid=None, verbose=False):
        self.hid, self.verbose = hid, verbose
        self.count, self.busy_s = 0, 0.0

    def _do(self, name, *a):
        t = time.perf_counter()
        if self.hid:
            getattr(self.hid, name)(*a)
        if self.verbose or not self.hid:
            print(name, *[hex(x) if isinstance(x, int) and name != "mouse" else x for x in a])
        self.busy_s += time.perf_counter() - t
        self.count += 1

    def key(self, u, p): self._do("key", u, p)
    def mouse(self, b, dx, dy): self._do("mouse", b, dx, dy)
    def joystick(self, i, bits): self._do("joystick", i, bits)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default=None, help="pyftdi URL (default: the Tang Nano 20K)")
    ap.add_argument("--freq", type=float, default=6e6, help="JTAG clock in Hz (default 6e6)")
    ap.add_argument("--no-swap", action="store_true",
                    help="set if NanoMig's OSD option 'Swap Joyst' is Off")
    ap.add_argument("--pad-port", type=int, choices=[0, 1, 2], default=2,
                    help="Amiga port for a PC gamepad, 0 = ignore gamepads (default 2)")
    ap.add_argument("--mouse-scale", type=float, default=1.0, help="mouse speed factor")
    ap.add_argument("--companion", type=int, nargs="?", const=5577, default=None, metavar="PORT",
                    help="send the input to the PC Companion on UDP port PORT (default 5577) "
                         "instead of to the FPGA")
    ap.add_argument("--dry-run", action="store_true", help="no hardware, print the messages")
    ap.add_argument("-v", "--verbose", action="store_true", help="print every message")
    args = ap.parse_args()

    os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")
    import pygame

    def connect():
        if args.dry_run:
            return CountingHid(None)
        if args.companion:
            return CountingHid(CompanionHid(args.companion), args.verbose)
        return CountingHid(JtagHid(args.url, args.freq), args.verbose)

    try:
        hid = connect()
    except BridgeError as e:
        sys.exit(f"error: {e}")
    except Exception as e:
        sys.exit(f"error: cannot open the board ({e}).\n"
                 "Is it plugged in, and is the udev rule installed (nanomig-jtag-remote/udev)?")

    pygame.init()
    screen = pygame.display.set_mode((720, 360))
    pygame.display.set_caption("NanoMig remote" + (" (Companion)" if args.companion else ""))
    font = pygame.font.SysFont("monospace", 18)
    small = pygame.font.SysFont("monospace", 15)
    clock = pygame.time.Clock()

    remote = Remote(hid, swap=not args.no_swap, pad_port=args.pad_port,
                    companion=bool(args.companion))
    rel_key = "Pause" if args.companion else "F12"
    grabbed = False
    pads = {}
    error = None
    last_try = 0.0
    frac_x = frac_y = 0.0

    def set_grab(on):
        nonlocal grabbed
        if not on and grabbed:
            safe(remote.release_all)
        grabbed = on
        pygame.mouse.set_visible(not on)
        pygame.event.set_grab(on)
        if hasattr(pygame.event, "set_keyboard_grab"):
            pygame.event.set_keyboard_grab(on)
        pygame.mouse.get_rel()       # discard motion accumulated before

    def safe(fn, *a):
        nonlocal error
        if error:
            return
        try:
            fn(*a)
        except Exception as e:      # BridgeError, USB unplugged, ...
            error = f"{type(e).__name__}: {e}"

    def reconnect():
        nonlocal hid, error, last_try
        if time.monotonic() - last_try < 2:
            return
        last_try = time.monotonic()
        try:
            if hid.hid:
                hid.hid.close()
        except Exception:
            pass
        try:
            new = connect()
        except Exception as e:
            error = f"{type(e).__name__}: {e}"
            return
        hid.hid = new.hid
        remote.held.clear(); remote.joy_held.clear()
        remote.port_bits = {1: 0, 2: 0}; remote.buttons = 0
        error = None

    import signal
    running = True

    def stop(*_):
        nonlocal running
        running = False
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)       # Ctrl+C in the terminal
    print(f"NanoMig remote: click the window to capture. {rel_key} = release, Shift+{rel_key} = quit, "
          "Esc/Q = quit when not captured." + ("  F12 = Companion menu." if args.companion else ""),
          flush=True)
    try:
        while running:
            for ev in pygame.event.get():
                if ev.type == pygame.QUIT:
                    running = False
                elif ev.type == pygame.KEYDOWN and not grabbed and ev.key in (pygame.K_ESCAPE, pygame.K_q):
                    running = False
                elif ev.type == pygame.WINDOWFOCUSLOST:
                    set_grab(False)
                elif ev.type == pygame.MOUSEBUTTONDOWN and not grabbed:
                    if ev.button == 1:
                        set_grab(True)
                elif not grabbed:
                    pass
                elif ev.type == pygame.KEYDOWN:
                    safe(remote.key_down, ev.scancode)
                    if remote.quit_request:
                        running = False
                    if remote.ungrab_request:
                        remote.ungrab_request = False
                        set_grab(False)
                elif ev.type == pygame.KEYUP:
                    safe(remote.key_up, ev.scancode)
                elif ev.type == pygame.MOUSEMOTION:
                    frac_x += ev.rel[0] * args.mouse_scale
                    frac_y += ev.rel[1] * args.mouse_scale
                    ix, iy = int(frac_x), int(frac_y)
                    frac_x -= ix; frac_y -= iy
                    remote.motion(ix, iy)
                elif ev.type == pygame.MOUSEBUTTONDOWN:
                    safe(remote.button, ev.button, True)
                elif ev.type == pygame.MOUSEBUTTONUP:
                    safe(remote.button, ev.button, False)
                elif ev.type == pygame.JOYDEVICEADDED:
                    js = pygame.joystick.Joystick(ev.device_index)
                    pads[js.get_instance_id()] = js
                elif ev.type == pygame.JOYDEVICEREMOVED:
                    pads.pop(ev.instance_id, None)

            if grabbed and args.pad_port:
                bits = 0
                for js in pads.values():
                    bits |= pad_bits(js)
                safe(remote.set_pad, bits)
            elif remote.pad_bits:
                safe(remote.set_pad, 0)
            if grabbed:
                safe(remote.flush_mouse)
            if error:
                reconnect()

            # ---- status window ----------------------------------------------------------------
            screen.fill((0, 85, 170) if grabbed else (40, 40, 48))
            y = 14
            def line(text, f=font, color=(255, 255, 255)):
                nonlocal y
                screen.blit(f.render(text, True, color), (16, y))
                y += f.get_linesize() + 4
            line(f"CAPTURED - {rel_key} releases, Shift+{rel_key} quits" if grabbed
                 else "Click here to capture.  Esc / Q = quit", color=(255, 255, 160))
            line(f"Mode: {MODES[remote.mode]}   (Scroll Lock / F11 to change)")
            line(f"Gamepads: {len(pads)} -> " + (f"port {args.pad_port}" if args.pad_port else "ignored"))
            line(f"Joystick bits: port1={remote.port_bits[1]:02x} port2={remote.port_bits[2]:02x}"
                 f"   mouse buttons={remote.buttons}")
            n = hid.count
            avg = (hid.busy_s / n * 1000) if n else 0
            drops = getattr(hid.hid, "drops", 0) if hid.hid else 0
            line(f"Messages: {n}   avg {avg:.2f} ms   " + ("not delivered" if args.companion else "resends")
                 + f": {drops}"
                 + ("   (dry run)" if args.dry_run else ""))
            if error:
                line(f"BRIDGE ERROR - retrying: {error}"[:80], color=(255, 120, 120))
            y += 10
            if remote.mode:
                line("JOY: arrows/keypad = move, R-Ctrl/L-Alt/KP0 = fire 1, R-Shift/KP. = fire 2", small)
            line("Amiga keys: Win = Left Amiga, PageDown = Right Amiga, End = Help", small)
            line("Reset: Ctrl + Win + PageDown (Ctrl + both Amiga keys)", small)
            if args.companion:
                line("F12 = menu (disks, settings), Shift+F12 = system menu", small)
            pygame.display.flip()
            clock.tick(250)

    finally:
        set_grab(False)
        try:
            if hid.hid:
                hid.hid.close()
        except Exception:
            pass
        pygame.quit()


if __name__ == "__main__":
    main()
