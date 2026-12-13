# NanoMig JTAG Remote: keyboard, mouse and joystick from the PC over USB-C

Goal: operate NanoMig on the Tang Nano 20K with the PC's keyboard and mouse, using only the
USB-C cable (no USB hub). Optionally, the keyboard can act as an Amiga joystick, with a
hotkey to switch modes.

Status (2026-12-13): M0–M3 done; M4 app written (`./remote.sh`), awaiting the user's hands-on test.
The AGA core with the bridge (`./build.sh nano20k aga jtaghid`) runs from SRAM; 72/72 HID messages delivered on hardware.

## 1. Architecture

```
PC (this machine)                               Tang Nano 20K
┌────────────────────────────┐  USB-C  ┌──────────────────────────────────────────────────────┐
│ nanomig_remote.py (pygame) │────────►│ BL616 Partner: FT2232 emulation (USB-JTAG)           │
│  • grabs keyboard + mouse  │ pyftdi  │        │ JTAG TAP                                    │
│  • SDL scancode = USB HID  │ MPSSE   │ GW_JTAG ─ IR 0x42 (ER1) ─► jtag_hid.v                 │
│  • joystick mode (hotkey)  │         │                             │ msg FIFO, CDC          │
│  • batches mouse @100 Hz   │         │ Companion SPI ─► mcu_spi ─► hid_mux.v ─► hid.v ─► Amiga│
└────────────────────────────┘         └──────────────────────────────────────────────────────┘
```

The bridge replays exactly the byte messages the FPGA Companion already sends over SPI.
The existing `hid.v` decoder, Amiga keymap, keyboard FIFO, Ctrl‑Amiga‑Amiga reset combo,
mouse handling and joystick ports are reused unchanged.

### Message format (from FPGA-Companion `src/spi.h` and `src/hid.c`, NanoMig `src/misc/hid.v`)

All messages go to SPI target 1 (HID). The first byte after the target is the command.

| Cmd | Bytes after cmd | Meaning |
|---|---|---|
| 1 `SPI_HID_KEYBOARD` | `code` | bit 7 = release. Bits 6..0 = USB HID usage (page 7); modifiers E0..E7 are sent as `0x68+i`. `amiga_keymap.v` translates. |
| 2 `SPI_HID_MOUSE` | `buttons, dx, dy[, wheel]` | buttons bit 0..2 = L/R/M; dx/dy signed 8 bit |
| 3 `SPI_HID_JOYSTICK` | `index, joy, ax, ay, btn_extra` | `hid.v` uses only index (0/1) and `joy`: bit 0 right, 1 left, 2 down, 3 up, 4 fire1, 5 fire2, 6/7 buttons 3/4 |

Joystick routing in `top.sv`: `hid_joy0` → `physical_port_1`, `hid_joy1` → `physical_port_2`,
and the OSD option "Swap Joyst" (default On) swaps them. The PC app makes the index
selectable. Traced in M4: `nanomig.v` feeds `joystick0` → `_joy1` (port 1, mouse port) and `joystick1` → `_joy2`
(port 2). With "Swap Joyst" On, `joystick1 = physical_port_2 = hid_joy1`, so **HID index 1 = Amiga port 2**
(index 0 = port 1); `--no-swap` in the app inverts this.

### FPGA side (new files, all behind `` `ifdef ENABLE_JTAG_HID ``)

1. **`jtag_hid.v`** (TCK domain → `clk_28m`):
   - `GW_JTAG` instance, using user data register ER1 (IR `0x42`).
   - DR = 64‑bit frame, LSB first: `{payload[47:0], len[3:0], seq[3:0], magic 8'h5A}`, carrying up to 6
     bytes (cmd + 5). Update‑DR with a valid magic and a free buffer latches the frame into **one
     FF frame buffer** (no FIFO; see M1 result: LUTs are scarce).
   - Capture‑DR loads a 16‑bit status into the low bits: `{magic 8'hA5, busy, dropped, seq[3:0], ver[1:0]}`.
     The PC uses it to detect the bridge, to wait while `busy` is set, and to confirm `seq`.
   - Clock domain crossing: toggle handshake; the 28 MHz side clears `busy` after injecting the frame.
2. **`hid_mux.v`** (between `mcu_spi` and `hid`):
   - SPI from the Companion always has priority. A JTAG message is injected only while
     `spi_io_ss` is high and no SPI HID message is in progress.
   - Each injected message produces `start` + cmd, then one data strobe per byte, **16 clocks apart**.
     `hid.v` notes that consecutive mouse events must not be faster than the 7 MHz receiver
     (`kbd_mouse_level` toggles).
   - If SPI starts during an injection, the injection finishes first. It takes under 3 µs,
     and the SPI target and command bytes take longer than that to arrive.
3. **`top.sv`**: wire `hid_mux` in, adding about 10 lines under the ifdef.
4. **`scripts/build.tcl`**: new build option `jtaghid` (`./build.sh nano20k aga jtaghid`) that adds
   the define and the two files. The stock build stays bit‑identical.

### PC side: `nanomig_remote.py` (host venv: `pyftdi`, `pygame`)

- **Window and input capture:**
  - A window shows the mode and status, e.g. `KEYBOARD | grabbed | 1.2 ms/frame`.
  - Clicking the window grabs keyboard and mouse (`pygame.event.set_grab`, relative mouse).
  - **Right Ctrl + Right Alt** releases the grab, like a VM viewer.
- **Keys:**
  - SDL scancodes are the USB HID usage IDs, so they map 1:1 to cmd 1.
  - Modifiers E0..E7 become `0x68+i`, exactly like the Companion does.
  - On focus loss or ungrab, every held key is released, so no keys get stuck.
- **Mouse:**
  - Relative motion is accumulated and sent at ~100 Hz.
  - Each message is clamped to ±127, and larger movements are split.
  - Buttons are sent immediately.
- **Joystick mode** (the "switch" you asked for):
  - **Scroll Lock** cycles `KEYBOARD → JOY (port 2) → JOY (port 1) → KEYBOARD`.
  - In JOY mode:
    - Arrow keys or numpad 8/2/4/6 (diagonals 7/9/1/3) are directions.
    - **Right Ctrl, Space or Left Alt** is fire 1; **Right Shift** is fire 2.
    - All other keys still go to the Amiga as keys.
  - Switching modes releases all directions and buttons first.
  - Optional: a real PC gamepad (pygame joystick) is forwarded as a joystick on the selected port.
- **JTAG link:**
  - pyftdi `JtagEngine` runs at 1–6 MHz and selects IR `0x42` once.
  - Each event is one 64‑bit DR scan that returns the status of the previous one.
  - If the FIFO is full, the app retries. If the status magic is missing, it shows "bridge not found".
  - The FTDI channel is released on exit, so `flash.sh` and openFPGALoader keep working when the app isn't running.
- **USB access on the host:** install the udev rule `udev/60-tang-nano20k.rules`, or run the app with sudo.

## 2. Milestones and decision gates

| # | Milestone | Done when |
|---|---|---|
| **M0** | Environment | ✅ Docker `nanomig-dev` (iverilog, verilator, pyftdi, cocotb), `nanomig-gowin` (headless build env like CI), host venv `.venv` (pyftdi 0.57, pygame 2.6), branch `jtag-hid` in `../NanoMig` |
| **M1** ✅ | Gowin EDA installed, stock core rebuilt | `scripts/build_core.sh nano20k aga` reproduces the release AGA core; timing and utilisation noted (headroom for the bridge) |
| **M2** ✅ | **User JTAG proven on this board** | `scripts/build_core.sh jtagtest` → `tools/load_sram.sh` → `tools/jtagtest_check.py` prints PASS and the LEDs follow the written value |
| M3 ✅ | Bridge RTL | `jtag_hid.v` + `hid_mux.v` with an iverilog test bench (`sim/`) covering keyboard, mouse, joystick and SPI collisions; core built with `jtaghid`; timing met |
| M4 | PC app | Keyboard, mouse and joystick mode work in Workbench and a game, with the core loaded to **SRAM** (volatile) |
| M5 | Release | Core flashed; `flash.sh` gets a "custom core" option; TUTORIAL.md gets a "No USB hub? Use the PC" section |

### M1 result (2026-12-13)

The stock `nano20k aga` build in the container takes about 5 minutes. Exit 0, worst setup slack
**+3.008 ns**, output size identical to the release.

| Resource | Used | Free |
|---|---|---|
| Logic (LUT/ALU/SSRAM) | 20451 / 20736 (**99 %**) | **285** |
| Register | 7152 / 15915 (45 %) | ~8700 |
| BSRAM | 36 / 46 | 10 |

**Consequence for the bridge design: LUTs are the scarce resource, flip‑flops and BSRAM are plentiful.**
- Shift the DR through a plain FF chain. Capture loads only a **16‑bit** status word into the
  low end (`{magic 8'hA5, fifo_free 2, seq 4, ver 2}`); the upper bits shift in zeros. That keeps
  the capture multiplexers to 16 LUTs instead of 64.
- No FIFO in distributed RAM (that would cost LUTs as SSRAM). Use **one frame buffer** in FFs plus a
  busy flag. The PC polls the status word, which is enough for HID rates. If more depth is ever
  needed, use one BSRAM block.
- The injector in `hid_mux` uses a 3‑bit byte index, a 4‑bit spacing counter and a byte multiplexer
  from the 48‑bit FF buffer, about 40 LUTs. The target budget for the whole bridge is **≤ 120 LUTs**.
- If the AGA core still doesn't fit or meet timing, options in order of preference:
  1. Build the bridge into the std core first. Stock `nano20k` (cycle‑exact 68000): logic 16328/20736
     (79 %, **~4400 LUTs free**), slack +3.259 ns, so there is plenty of room.
  2. Drop `HQ_DRIVE_SOUNDS` (→ minimal drive sounds) in the `jtaghid` AGA variant.
  3. Drop the AT modem in that variant.

### M2 result (2026-12-13): PASS

`tools/jtagtest_check.py` on `rtl/jtagtest_pads` (loaded into SRAM): 10/10 values written over IR `0x42` arrive
in user logic, read back exactly, count every Update‑DR, and drive the LEDs. Four findings matter for the bridge:

1. **pyftdi's `JtagEngine` doesn't work with the BL616 Partner.** The FT2232 emulation answers MPSSE
   `0x2C`/`0x2E`/`0x8E` with `0xFA` ("bad command"). It accepts `0x19 0x1B 0x28 0x2A 0x39 0x3B 0x3D 0x3F 0x4B 0x6B 0x6F`.
   → `tools/tangjtag.py`, a small custom driver (0x4B/0x6B/0x39/0x3B only, like openFPGALoader).
   IDCODE reads `0x0000081b` reliably.
2. **`shift_dr_capture_dr_o` is high in Shift‑DR only**, not in Capture‑DR (measured with `rtl/jtagdiag`,
   a per‑TCK‑edge signal logger). So: load the status while idle, hold it from the first shift
   until Update‑DR, and commit on `update_dr_o`.
3. **TDO is registered inside `GW_JTAG`** (negedge). Drive `tdo_erX_i` combinationally from `sr[0]`;
   an extra FF adds a 1‑bit lag.
4. `test_logic_reset_o` reads constantly 1 outside reset (active low?), so it is not used.
   `sim/gw_jtag_model.v` now models findings 2 and 3.

Throughput: about **0.5 ms per 64‑bit scan** (~2000 messages/s), the same at 1 and 6 MHz TCK. USB round trips
dominate. HID needs ≤ ~200 messages/s.

Pad wiring: GW_JTAG `*_pad_*` connected to top‑level ports. Gowin places them on the dedicated
pins TCK 6, TMS 5, TDI 7, TDO 8 automatically (`rtl/jtagtest_pads`). Unconnected pads (`rtl/jtagtest`) produce
"undriven, assigning 0" warnings, so that variant is not used.

### M3 result (2026-12-13)

`NanoMig/src/misc/jtag_hid.v` (branch `jtag-hid`) + `top.sv` mux + `build.tcl` option `jtaghid` +
`tang/nano20k/jtag_hid.sdc`. Simulation `sim/tb_jtag_hid.v` (real hid.v + keymap): 20/20.

| | stock AGA | AGA + jtaghid |
|---|---|---|
| Logic | 20451 (99 %) | 20012 (97 %) |
| Worst setup slack | +3.008 ns | +0.996 ns |
| Features dropped | – | drive sounds, AT modem (both need add‑on hardware); buzzer pin kept, silent |

Hardware (SRAM load): 48‑bit pattern readback 8/8 at 1 and 6 MHz; 72 keyboard/mouse/joystick messages,
0 retries, about 1 ms per message at 6 MHz including the acceptance check.

Two findings that only showed up in the full core (the standalone `rtl/jhidsolo` worked from the start):
1. **Placement**: +71 LUTs at 99 % failed placement (102 LUTs unplaced). Fixed by dropping drive sounds
   and the AT modem in this variant. The `buzzer` port is kept and driven low, because the shared
   `nanomig_hdmi.cst` places it.
2. **TDI sampling**: rising‑edge sampling of `tdi_o` turned 1→0 transitions into 1s (`x | x<<1`) at
   any TCK rate, with both byte and bit MPSSE commands. The BL616 emulation evidently changes TDI together
   with the rising TCK edge, and in the full design the TDI route loses the race. Fix: sample TDI on the
   **falling edge**, shift it in on the next rising edge, and shift once more on the Exit1‑DR edge.
   TCK also runs through a `BUFG` (global clock), constrained at its output.

### M4 result (2026-12-13): app ready, hands-on test pending
- `tools/nanomig_remote.py` (launcher `./remote.sh [--load] [--dry-run]`): pygame window; click to capture,
  Right Ctrl + Right Alt releases; Scroll Lock or F11 cycles KEYBOARD → JOY PORT 2 → JOY PORT 1 (both keys are
  unmapped in `amiga_keymap.v`). JOY mode: arrows / keypad = directions, R‑Ctrl / L‑Alt / KP0 = fire 1,
  R‑Shift / KP. = fire 2; other keys still type. Mode switch, release, and focus loss release all keys, buttons
  and joystick bits. PC gamepads go to `--pad-port` (default 2), ORed with the keyboard joystick.
  Mouse motion is accumulated per frame (250 Hz) and split into ±127 steps; no wheel (hid.v's 3rd byte is
  ambiguous). Bridge errors trigger a reconnect every 2 s.
- Logic tests: `tests/test_remote.py` (8 pass, fake bridge). Hardware: 8 messages through `Remote` → bridge, 0 resends.
- Limitation: the F12 OSD is drawn by the Companion from its own USB keyboard input, so it cannot be opened over JTAG.

### Storage gap and the PC-as-Companion plan (2026-12-13)
With the PC on USB the BL616 Partner firmware stays a USB-JTAG debugger and never starts the
Companion (closed-source binary, mode chosen at plug-in). Keyboard/mouse over JTAG work, but
there is no SD card, OSD or floppy. Plan: the BL616 stays a plain USB-JTAG adapter and the
**PC runs the Companion**.

| Step | What | Status |
|---|---|---|
| C1 | FPGA: `misc/jtag_mcu.v`, the complete Companion SPI byte interface over JTAG (build option `jtagmcu`) | sim PASS; HW PASS (OSD picture confirmed) |
| C2 | PC transport in C (`companion/jtaglink.c`, libusb only) + Companion SPI layer (`companion/mcu_hw_jtag.c`) | HW PASS (see below) |
| C3 | FPGA-Companion sources built for Linux (FreeRTOS POSIX port), input from `nanomig_remote.py --companion` over UDP, launcher `remote.sh --companion` | HW PASS; user confirmed menu + floppy loading |
| C4 | jtagmcu core flashed (2026-12-13), `flash.sh` core choice 3 "jtag", `remote.sh` runs the Companion by default (`--no-companion` = input only), TUTORIAL option E | done; user confirmed: boots from flash after power cycle, `remote.sh` without `--load` works, board user button raises the FPGA IRQ and opens the menu |

**jtag_mcu protocol** (ER1 = 0x42, stream of 16-bit symbols, LSB first, scans are multiples of 16 bits):

| PC → FPGA | FPGA → PC |
|---|---|
| `[7:0]` data, `[11:8]` op, `[15:12]` = 5 (else NOP) | `[7:0]` reply of the last BYTE/ID op |
| op 1 BEGIN (SPI select low), 2 END, 3 BYTE, 4 CLEAR overrun, 15 ID (reply = version 2) | `[11:8]` count of BYTE/ID ops (mod 16), `[12]` Companion IRQ, `[13]` overrun, `[15:14]` = `10` |

BYTE reproduces `mcu_spi.v`: the first byte after BEGIN is the target, then one strobe per byte,
`start` during the first data byte, reply to byte k = target output before byte k. A reply shows
up two symbols after its op; the PC pads every scan with 3 NOPs and matches replies by the count.
`sim/tb_jtag_mcu.v` compares the bridge with the real `mcu_spi.v` driven by an SPI master
model (41 strobes and all replies identical), plus the real `sysctrl.v` handshake (`5C 42`),
a key through `hid.v`, the IRQ flag and 30 transactions in one scan.
C1 hardware (2026-12-13, SRAM load): build `nano20k aga jtagmcu` logic 19740/20736 (95 %), no timing
violations (jtag_tck Fmax 145 MHz). Companion handshake `5C 42`, IRQ line visible. Throughput after two
driver fixes in `tangjtag.py`: **0.26 ms per small transaction, 512 bytes in 5 ms (~100 KiB/s)**.
- The BL616 sends 512-byte USB packets: pyftdi's default 128-byte read chunk fails with
  `UsbError: [Errno 75] Overflow` on replies over ~100 bytes -> read/write chunk size 4096.
- Reads over ~512 bytes waited for the 16 ms latency timer -> `set_latency_timer(1)`.
- pyftdi refuses TCK above 6 MHz for this (non-H) FT2232 identity.

C2 hardware (2026-12-13): `companion/jl_test` (plain libusb-1.0, no libftdi headers needed; same open
sequence as pyftdi, 2 status bytes stripped per 512-byte packet). Companion handshake OK 200/200.
| | time |
|---|---|
| USB round trip (one `mcu_hw_spi_tx_u08` with reply) | ~0.15 ms |
| Companion boot handshake (7 round trips) | 1.0 ms |
| full OSD redraw, per byte as the unmodified `osd_u8g2.c` does it | 129 ms |
| full OSD redraw with `mcu_hw_spi_tx_buf` | 13 ms |
| 512-byte read with `mcu_hw_spi_rx_buf` (sector via `SPI_SDC_MCU_READ`) | 4.5 ms (111 KiB/s) |
The IRQ line reads "pending" continuously without a Companion servicing it (expected).

C3 (2026-12-13): `companion/linux/` builds the unmodified Companion (upstream 4e42c61, cloned with
submodules to `companion/FPGA-Companion`, local branch `pc-jtag`) on the FreeRTOS POSIX port.
- `mcu_hw_linux.c`: the `mcu_hw.h` layer. SPI = `mcu_hw_jtag.c` with a FreeRTOS mutex. The
  FPGA IRQ is polled every 2 ms by a task (disarmed until `mcu_hw_irq_ack`, like the BL616's
  level interrupt). Input arrives as UDP packets on 127.0.0.1:5577 (`K` + USB boot keyboard
  report, `M` mouse, `J` joystick, `R` release all) and goes through the Companion's own
  `kbd_parse` / `mouse_parse` / `hid_joystick_push`, so F12 menu, key mapping and menu
  navigation behave as with a USB keyboard. `mcu_hw_reset` re-executes the program.
  Settings via environment: `NANOMIG_UDP_PORT`, `NANOMIG_VERBOSE=1` (logs IRQs, LEDs).
- libusb is opened before the scheduler with all signals blocked, so libusb's own threads
  never receive the POSIX port's SIGALRM tick.
- One change to the Companion (commit on branch `pc-jtag` of the fork DaPheles/FPGA-Companion, 4 files): new
  `mcu_hw_spi_tx_buf` / `mcu_hw_spi_rx_buf` in `mcu_hw.h` (inline byte loops unless a port
  defines `MCU_HW_SPI_BULK`, so MCU builds are unchanged), used for sector data, ROM upload
  chunks, OSD tiles and the HID key/mouse/joystick messages.
- Bug found in the C2 link: `scan()` treated a first data byte 0xFA as "MPSSE bad command"
  (sector data hits that); removed (also in `tangjtag.py`), plus a resync (drain + NOP scan)
  after any failed scan and a drain when opening.

| C3 on hardware (jtagmcu core in SRAM, SD card with amiga.ini) | result |
|---|---|
| Companion start to "Entering main loop" (core XML, amiga.ini, mount 2 ADFs, reset release) | 1.25 s per-byte, **0.35 s** with bulk |
| F12 via UDP -> OSD on HDMI, cursor keys move, Enter on DF0 lists `/sd/games` | OK |
| `remote.sh --companion` (headless): builds if needed, waits for the Companion, stops it on exit | OK |
| Link errors over the whole session | 0 |
Not yet exercised: an FPGA interrupt during normal running (NanoMig maps contiguous ADFs
directly, so floppies raise none). The board's second button raises one and opens the menu.
Note: starting the Companion runs the core's init action, i.e. the Amiga resets, as at power-up.

PC side: `tools/jtagmcu.py` (`status`, `osd "text"`, `bench`); `tools/jtaghid.py` detects the
core and sends HID messages as target-1 transactions, so `remote.sh` works with both cores.

### M2 decision gate (no longer needed, kept for reference)

The JTAG write‑up (retroramblings.net/?p=2042) shows `GW_JTAG` working on the Tang Nano 20K,
but also suggests custom IR codes may need the JTAG pins configured as GPIO.
**We will not do that.** NanoMig requires `use_jtag_as_gpio 0`, and as GPIO the board
could only be reprogrammed after a flash erase. If M2 fails:

1. Check the `GW_JTAG` port semantics against Gowin's `prim_sim.v`: the capture/shift flag and TDO edge. `tools/probe_jtag.py` shows the raw DR behaviour.
2. Check for a gap in the Partner's FT2232 emulation by trying openFPGALoader's raw mode or a lower TCK.
3. Fallback channel: the second FT2232 interface (`/dev/ttyUSB1`, BL616 UART ↔ FPGA pins 69/70).
   Only possible if the Companion doesn't use those pins while the PC is connected. It currently
   uses 69 as the SPI interrupt, so this needs a separate test.

### Risks

| Risk | Mitigation |
|---|---|
| The AGA core is near the GW2AR‑18 capacity limit | The bridge is about 150 LUTs plus 4×64 bit of FIFO in distributed RAM. M1 records the headroom. If it's too tight, build the bridge on the std core first. |
| Timing: TCK domain and `clk_28m` | Proper CDC (toggle sync) and a TCK clock constraint in the `.sdc`; TCK is ≤ 6 MHz. |
| Companion SPI and JTAG messages colliding | Arbitration in `hid_mux` (above) and a collision test bench. With no hub attached, SPI HID traffic is idle anyway. |
| Gowin EDA licence or version differences | Use 1.9.12.x like CI, with Sipeed's licence server (`gowinlic.sipeed.com:10559`, reachable from here) or an Education edition. |
| A custom core means updating it for each NanoMig release | Keep the change small and in its own files, so `git rebase` onto new releases stays easy. |

## 3. Directory layout

```
nanomig-jtag-remote/
├── docs/PLAN.md                this file
├── docker/Dockerfile           nanomig-dev: iverilog, verilator, gtkwave, pyftdi, cocotb
├── docker/gowin/Dockerfile     nanomig-gowin: Gowin EDA runtime libs + grc (EDA mounted from ~/gowin)
├── scripts/install_gowin.sh    unpack Gowin tarball → ~/gowin/current, set licence server
├── scripts/build_core.sh       build NanoMig (default: nano20k aga) or the jtagtest design
├── rtl/jtagtest/               M2 test design (GW_JTAG ER1 32-bit register → LEDs)
├── sim/gw_jtag_model.v         behavioural GW_JTAG + TAP model for simulation
├── sim/tb_jtagtest.v           test bench (passes: write/read/update count/LEDs)
├── tools/probe_jtag.py         read-only: IDCODE + raw IR 0x42/0x43 DR
├── tools/load_sram.sh          load a bitstream into SRAM only (volatile)
├── tools/jtagtest_check.py     M2 PASS/FAIL on hardware
├── udev/60-tang-nano20k.rules  USB access without root (for the PC app)
├── companion/                  C2/C3: PC as FPGA Companion
│   ├── jtaglink.c, mcu_hw_jtag.c   libusb JTAG link + Companion SPI layer; jl_test.c = link test
│   ├── linux/                      Makefile, mcu_hw_linux.c, FreeRTOSConfig.h, board.h, patch
│   └── FPGA-Companion/             submodule: fork DaPheles/FPGA-Companion, branch pc-jtag
└── .venv/                      host Python: pyftdi, pygame
```

Commands:

```bash
# simulation
docker run --rm -v "$PWD":/work nanomig-dev bash -c \
  "iverilog -g2012 -o /tmp/tb sim/tb_jtagtest.v sim/gw_jtag_model.v rtl/jtagtest/jtagtest.v && vvp -n /tmp/tb"

# hardware M2 (after installing Gowin EDA)
scripts/build_core.sh jtagtest
tools/load_sram.sh rtl/jtagtest/impl/pnr/jtagtest.fs
docker run --rm --privileged -v /dev:/dev -v "$PWD":/work nanomig-dev python3 tools/jtagtest_check.py
# power-cycle the board afterwards -> NanoMig from flash again
```
