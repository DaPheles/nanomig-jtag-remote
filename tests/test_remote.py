import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
from nanomig_remote import *

class Fake:
    def __init__(s): s.log = []
    def key(s, u, p): s.log.append(("k", u, p))
    def mouse(s, b, dx, dy): s.log.append(("m", b, dx, dy))
    def joystick(s, i, bits): s.log.append(("j", i, bits))

def mk(**kw):
    f = Fake(); return f, Remote(f, **kw)

def test_keys_passthrough():
    f, r = mk()
    r.key_down(0x04); r.key_down(0x04); r.key_up(0x04); r.key_up(0x05)
    assert f.log == [("k", 4, True), ("k", 4, False)]

def test_arrows_are_keys_in_keyboard_mode():
    f, r = mk(); r.key_down(U_UP)
    assert f.log == [("k", U_UP, True)]

def test_joy_mode_port2_swap_on():
    f, r = mk()
    r.key_down(U_SCROLLLOCK); assert MODES[r.mode] == "JOY PORT 2"
    r.key_down(U_UP); r.key_down(U_RCTRL); r.key_up(U_UP); r.key_down(0x04)
    assert f.log == [("j", 1, JOY_UP), ("j", 1, JOY_UP | JOY_FIRE1), ("j", 1, JOY_FIRE1), ("k", 4, True)]

def test_joy_port1_and_no_swap():
    f, r = mk(swap=False)
    r.key_down(U_F11); r.key_down(U_F11)
    assert MODES[r.mode] == "JOY PORT 1"
    r.key_down(U_KP9)
    assert f.log == [("j", 1, JOY_UP | JOY_RIGHT)]

def test_mode_switch_releases_everything():
    f, r = mk()
    r.key_down(U_F11); r.key_down(U_LEFT); r.key_down(0x05); r.button(1, True)
    f.log.clear()
    r.key_down(U_F11)
    assert ("k", 5, False) in f.log and ("j", 1, 0) in f.log and ("m", 0, 0, 0) in f.log
    assert MODES[r.mode] == "JOY PORT 1"

def test_ungrab_chord():
    f, r = mk(); r.key_down(U_RALT); r.key_down(U_RCTRL)
    assert r.ungrab_request
    f2, r2 = mk(); r2.key_down(U_F11); r2.key_down(U_RCTRL); r2.key_down(U_RALT)
    assert r2.ungrab_request

def test_mouse_chunks_and_buttons():
    f, r = mk(); r.motion(300, -5); r.flush_mouse()
    assert f.log == [("m", 0, 127, -5), ("m", 0, 127, 0), ("m", 0, 46, 0)]
    f.log.clear(); r.button(3, True); r.button(3, True); r.button(3, False); r.flush_mouse()
    assert f.log == [("m", 2, 0, 0), ("m", 0, 0, 0)]

def test_pad_ored_with_keyboard_joy():
    f, r = mk()
    r.set_pad(JOY_FIRE1); r.key_down(U_F11); r.key_down(U_DOWN)
    assert f.log == [("j", 1, JOY_FIRE1), ("j", 1, JOY_FIRE1 | JOY_DOWN)]

def test_f12_pause_release_and_shift_f12_quits():
    for k in (U_F12, U_PAUSE):
        f, r = mk(); r.key_down(k)
        assert r.ungrab_request and not r.quit_request and f.log == []
    f, r = mk(); r.key_down(U_LSHIFT); r.key_down(U_F12)
    assert r.quit_request and r.ungrab_request
    f, r = mk(); r.key_down(U_F11); r.key_down(U_RSHIFT); r.key_down(U_F12)   # shift = fire2 in JOY mode
    assert r.quit_request


# ---- --companion mode ----------------------------------------------------------------------
def _udp_pair():
    import socket
    rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx.bind(("127.0.0.1", 0))
    rx.settimeout(1)
    return rx, CompanionHid(rx.getsockname()[1])


def test_companion_keyboard_reports():
    rx, hid = _udp_pair()
    hid.key(0xE1, True)                    # left shift
    assert rx.recv(64) == bytes([ord("K"), 0x02, 0, 0, 0, 0, 0, 0, 0])
    hid.key(0x04, True)                    # a
    hid.key(0x05, True)                    # b
    assert rx.recv(64) == bytes([ord("K"), 0x02, 0, 0x04, 0, 0, 0, 0, 0])
    assert rx.recv(64) == bytes([ord("K"), 0x02, 0, 0x04, 0x05, 0, 0, 0, 0])
    hid.key(0x04, False)
    assert rx.recv(64) == bytes([ord("K"), 0x02, 0, 0x05, 0, 0, 0, 0, 0])
    hid.mouse(1, -3, 200)
    assert rx.recv(64) == bytes([ord("M"), 1, 0xFD, 127, 0])
    hid.joystick(1, 0x11)
    assert rx.recv(64) == bytes([ord("J"), 1, 0x11, 0x80, 0x80, 0])
    hid.close()
    assert rx.recv(64) == b"R"


def test_companion_f12_goes_to_the_amiga_side():
    f, r = mk(companion=True)
    r.key_down(U_F12)
    assert f.log == [("k", U_F12, True)] and not r.ungrab_request
    r.key_down(U_PAUSE)
    assert r.ungrab_request and not r.quit_request
    r.key_down(U_LSHIFT)
    r.key_down(U_PAUSE)
    assert r.quit_request
