# NanoMig JTAG remote: run a Tang Nano 20K Amiga from your PC over one USB‑C cable

[NanoMig](https://github.com/MiSTle-Dev/NanoMig) turns a Sipeed **Tang Nano 20K** into an Amiga.
Normally the board's BL616 USB chip runs the [FPGA Companion](https://github.com/MiSTle-Dev/FPGA-Companion)
firmware. The Companion reads the SD card, feeds floppy images to the core, draws the F12
on‑screen menu and connects USB keyboards and mice. For that you need a powered USB‑C OTG hub.

When the board is plugged into a **PC** instead, the BL616 stays a USB‑JTAG debugger and the
Companion never starts: no SD card, no floppies, no menu, no input.

This project uses that debugger. The PC talks to the FPGA over **JTAG** and takes over the
Companion's job:

```
 PC (Linux)                                             Tang Nano 20K
 ┌────────────────────────────────┐   USB‑C   ┌──────────────┐  JTAG  ┌─────────────────────────┐
 │ remote window (keyboard, mouse,│──────────►│ BL616:       │───────►│ NanoMig "jtagmcu" core: │
 │ gamepad)                       │           │ USB debugger │        │ jtag_mcu bridge ─► the  │
 │   │ UDP                        │           └──────────────┘        │ Companion's SPI port    │
 │   ▼                            │                                   │ (SD card, OSD, HID)     │
 │ FPGA Companion, built for Linux│                                   └─────────────────────────┘
 └────────────────────────────────┘
```

- Your **PC keyboard and mouse** are the Amiga's keyboard and mouse. The keyboard can also
  act as a joystick, and a PC gamepad works too.
- The **original FPGA Companion** code runs on the PC (FreeRTOS POSIX port). SD card,
  `amiga.ini`, floppy and hard disk images and the **F12 menu** work as on a USB charger.
- No hub and no soldering. You only need the USB‑C cable to the PC and HDMI to a screen.

Tested with a Tang Nano 20K (PCB 3921) on Ubuntu 22.04, NanoMig `645a907` and FPGA‑Companion `4e42c61`.

Both upstream projects are used as **forks with small changes**, included as git submodules:

| Submodule | Fork, branch | Change on top of upstream |
|---|---|---|
| `NanoMig/` | [DaPheles/NanoMig](https://github.com/DaPheles/NanoMig), `jtag-bridge` | build options `jtagmcu` / `jtaghid` (JTAG bridge), only needed to build the core |
| `companion/FPGA-Companion/` | [DaPheles/FPGA-Companion](https://github.com/DaPheles/FPGA-Companion), `pc-jtag` | bulk SPI calls `mcu_hw_spi_tx_buf` / `rx_buf` |

## What you need

- Tang Nano 20K, USB‑C **data** cable, HDMI screen, micro SD card (FAT32).
- **Kickstart ROMs in the board's flash.** This project does not change them. If your board
  already runs NanoMig, they are there. Otherwise see [Kickstart ROMs](#kickstart-roms).
- A Linux PC with `git`, `gcc`, `make`, `libusb-1.0-0-dev`, `xz-utils`, `python3-venv`, and either
  `openfpgaloader` or Docker (for flashing):

  ```bash
  sudo apt install git build-essential libusb-1.0-0-dev xz-utils python3-venv openfpgaloader
  ```

## Quick start

```bash
# 1. get the code (submodules are fetched when needed: the Companion in step 4,
#    NanoMig only if you build the core yourself)
git clone https://github.com/DaPheles/nanomig-jtag-remote.git && cd nanomig-jtag-remote

# 2. USB access without root, once. Replug the board afterwards.
sudo cp udev/60-tang-nano20k.rules /etc/udev/rules.d/ && sudo udevadm control --reload

# 3. put the jtagmcu core into the board's flash (replaces the NanoMig core, keeps the ROMs)
scripts/fpga.sh flash prebuilt/nanomig_tang_nano20k_aga_jtagmcu.fs.xz

# 4. run it: fetches and builds the Companion on first use, then opens the remote window
./remote.sh
```

To try the core without flashing it, run `./remote.sh --load`. This loads the core into the
FPGA's SRAM only, and a power cycle brings back the core in flash.

**SD card:** FAT32, with your `.adf` files and an `amiga.ini` that names them. Start from
[examples/amiga.ini](examples/amiga.ini). The Companion only inserts disks listed there as
`drive0=/sd/...`, or the ones you pick in the F12 menu and save.

## Using it

Starting `remote.sh` resets the Amiga, as at power‑up. The Companion loads `amiga.ini`,
mounts the disks, and the Amiga boots (about 0.4 s). **Click into the window** to capture
keyboard and mouse.

| Key | Effect |
|---|---|
| F12 / Shift+F12 | Companion menu (floppies, settings) / system menu |
| Pause, or Right Ctrl + Right Alt | give keyboard and mouse back to the PC |
| Shift+Pause | quit. When not captured: Esc, Q or close the window |
| Scroll Lock or F11 | keyboard mode: keyboard → joystick port 2 → joystick port 1 |
| in joystick mode | arrows or keypad = directions, Right Ctrl / Left Alt / KP0 = fire 1, Right Shift / KP. = fire 2 |
| Left / Right Windows key | Left / Right Amiga (Page Down = Right Amiga, End = Help) |
| Ctrl + Left Win + Right Win (or Page Down) | Amiga reset |

- A PC gamepad is joystick port 2. Use `--pad-port 1` to move it, or `--pad-port 0` to
  ignore gamepads.
- `--mouse-scale 0.5` slows the mouse down.
- `./remote.sh --no-companion` sends only keyboard, mouse and joystick. It doesn't reset the
  Amiga, but there's no SD card or menu.
- `./remote.sh --help` lists all options.
- The Companion's log is written to `companion/linux/companion.log`. Run
  `NANOMIG_VERBOSE=1 companion/linux/nanomig-companion` by hand to watch interrupts.
- The board's user button opens the menu, as with the BL616.

When you stop `remote.sh`, the Amiga keeps running and disks stored in one piece on the card
keep working, but the menu and input are gone.

### The same core with the BL616 Companion

The jtagmcu core keeps the normal SPI port. On a USB charger or a powered OTG hub, with the
BL616 Companion firmware installed, it should behave like the normal NanoMig aga core; this
has not been tested yet. To fit the bridge into the full FPGA it has **no floppy drive sounds
and no AT modem**. To go back to the stock core, flash a NanoMig release bitstream with
`scripts/fpga.sh flash nanomig_tang_nano20k_aga.fs`.

## How it works

Full design notes, protocol and measurements are in [docs/PLAN.md](docs/PLAN.md).

- **FPGA:** the [NanoMig fork](https://github.com/DaPheles/NanoMig/tree/jtag-bridge) adds
  `misc/jtag_mcu.v`. It sits on the Gowin `GW_JTAG` primitive (user instruction
  `0x42`) and replays the Companion's SPI transactions, as 16‑bit symbols, into the same
  targets that `mcu_spi.v` serves (system, HID, OSD, SD card). Replies and the Companion
  interrupt line travel back in the same JTAG scans. Build option: `jtagmcu`. The older
  `jtaghid` option (`misc/jtag_hid.v`) carries keyboard, mouse and joystick only.
- **USB/JTAG link:** [`companion/jtaglink.c`](companion/jtaglink.c) drives the BL616's
  FT2232 emulation with plain libusb (MPSSE). A transaction round trip is about 0.15 ms,
  and a 512‑byte sector takes about 4.5 ms.
- **Companion on Linux:** [`companion/linux/`](companion/linux) builds the
  FPGA‑Companion sources on the FreeRTOS POSIX port with a new hardware layer,
  `mcu_hw_linux.c`:
  - SPI goes over the JTAG link, and the FPGA interrupt is polled every 2 ms.
  - Input arrives as UDP packets on `127.0.0.1:5577` (USB boot keyboard reports, mouse,
    joystick) and goes through the Companion's own HID code.
  - The only change to the Companion itself (in the
    [fork](https://github.com/DaPheles/FPGA-Companion/tree/pc-jtag)) adds bulk SPI calls, so
    sectors and OSD updates take one USB round trip instead of one per byte.
- **Front end:** [`tools/nanomig_remote.py`](tools/nanomig_remote.py) is a pygame window
  that captures input and sends it to the Companion.

## Building the core yourself

```bash
git submodule update --init NanoMig              # the NanoMig fork (build_core.sh also does this)
scripts/install_gowin.sh ~/Downloads/Gowin_V1.9.12.04_linux.tar.gz   # Gowin EDA, free account at gowinsemi.com
scripts/build_core.sh nano20k aga jtagmcu       # runs Gowin headless in Docker (takes a while)
scripts/fpga.sh flash NanoMig/src/impl/pnr/nanomig_tang_nano20k_aga_jtagmcu.fs
```

- `install_gowin.sh` uses Sipeed's public floating license server, as NanoMig's CI does.
- The build reaches about 95 % of the FPGA's logic.
- Simulation of the bridge against the real `mcu_spi.v` needs `docker build -t nanomig-dev docker`
  first. The full `iverilog` command is in [docs/PLAN.md](docs/PLAN.md).

## Kickstart ROMs

NanoMig reads Kickstart from three 512 KiB slots in the SPI flash. Each file must be exactly
512 KiB; double a 256 KiB ROM with `cat k.rom k.rom > k512.rom`.

| Offset | Slot (OSD "Kickstart") |
|---|---|
| `0x400000` | "3.1", used at power‑up |
| `0x700000` | "1.3" |
| `0x780000` | "3.2" |

```bash
openFPGALoader -b tangnano20k --external-flash -o 0x400000 kick31.rom
```

The A1200 Kickstart 3.1 needs the aga core's 68020, which the jtagmcu core has. ROMs are
copyrighted and not included.

## Troubleshooting

| Symptom | Fix |
|---|---|
| "The Companion did not start ... no JTAG Companion bridge" | The FPGA runs another core: flash the jtagmcu core (quick start step 3) or try `./remote.sh --load`. |
| "not found or no permission", or "unable to claim usb device" | Check the cable and the udev rule. Only one program can use the debugger at a time, so close another `remote.sh`, openFPGALoader or the Gowin programmer. |
| Keyboard and mouse do nothing | Click into the window first: it turns blue and shows "CAPTURED". |
| Amiga shows the "insert disk" screen | `amiga.ini` has no `drive0=/sd/...` line, or the path is wrong. Pick a disk with F12 and use "Save settings". |
| Black screen, or a reset every few seconds | No suitable Kickstart in the "3.1" slot (see above). |
| `make` says "FPGA-Companion sources missing" | Run `scripts/setup_companion.sh`. |

## Repository layout

```
remote.sh                  start everything (Companion + remote window)
requirements.txt           Python packages for the remote window (installed into .venv)
prebuilt/                  jtagmcu core bitstream (xz) + SHA256SUMS
examples/amiga.ini         SD card settings template
udev/                      USB permissions for the Tang Nano 20K
NanoMig/                   NanoMig fork with the JTAG bridge (git submodule, for building the core)
companion/                 JTAG link (jtaglink.c), Companion SPI layer (mcu_hw_jtag.c), jl_test
companion/linux/           FPGA Companion for Linux: Makefile, mcu_hw_linux.c, configs
companion/FPGA-Companion/  FPGA Companion fork with the bulk SPI calls (git submodule)
tools/                     remote window, Python JTAG tools (status, OSD test, benchmarks)
tests/                     unit tests of the remote's input logic
sim/                       Icarus Verilog test benches + GW_JTAG model
rtl/                       small GW_JTAG test designs used while bringing this up
scripts/                   setup, flashing (fpga.sh), Gowin install and core build
docker/                    dev image (iverilog, openFPGALoader, pyftdi) and Gowin build image
docs/PLAN.md               design notes, protocol, measurements, history
```

`jl_test` checks the JTAG link without the Companion. Build it with `make -C companion`, then
run `companion/jl_test status`; `bench` and `osd` are further tests.

## Credits

- [NanoMig](https://github.com/MiSTle-Dev/NanoMig) and the
  [FPGA Companion](https://github.com/MiSTle-Dev/FPGA-Companion) by the MiSTle‑Dev project;
  this work only adds a bridge and a port to them.
- [FreeRTOS](https://github.com/FreeRTOS/FreeRTOS-Kernel) (POSIX port) and
  [u8g2](https://github.com/olikraus/u8g2), via the Companion's submodules.
- The idea of using `GW_JTAG` on this board: retroramblings.net, "JTAG on the Tang Nano 20k".

## License

GPL-3.0, see [LICENSE](LICENSE), the same license as NanoMig and the FPGA Companion. The
prebuilt bitstream is built from the `NanoMig` submodule commit
([DaPheles/NanoMig](https://github.com/DaPheles/NanoMig), branch `jtag-bridge`). FreeRTOS (MIT) and u8g2 (BSD-2-Clause) keep their own licenses.
