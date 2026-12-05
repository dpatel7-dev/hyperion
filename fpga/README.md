# Hyperion on FPGA

This folder has everything needed to run Hyperion on a real FPGA board. Two boards are set up:

| Board | Price | Tools | Status |
|-------|-------|-------|--------|
| **Sipeed Tang Nano 20K** (recommended) | about $25-42 | free and open source: yosys, nextpnr, openFPGALoader. Run on a Raspberry Pi or Linux | **builds on GitHub on every push**, fits, runs at up to ~200 MHz |
| Arty A7-35T | about $130 | Xilinx Vivado (Windows or Linux on an x86 PC only, no Mac or Raspberry Pi) | constraints written, not built yet |

Both boards run the same Hyperion core (`verilog/hyperion_fpga_top.v`):

    Your computer -> USB -> UART RX -> Hyperion -> UART TX -> USB -> Your computer

1. You send a starting token byte over USB (115200 baud)
2. Hyperion runs its language model in hardware
3. Hyperion sends the generated token back over USB
4. The LEDs show what the chip is doing: ready, thinking, sending, byte received

## Tang Nano 20K

| File | What it does |
|------|--------------|
| tangnano20k/hyperion_tangnano20k.v | Wires the Hyperion core to this board: the 27 MHz clock, the USB serial port, the two buttons and the six LEDs |
| tangnano20k/tangnano20k.cst | Which FPGA pin each wire goes to |
| ../simulation/tangnano20k_test.v | The board in simulation: a byte sent over the serial port at 27 MHz, and Hyperion's answer read back |

LEDs, from the USB end: 0 ready, 1 thinking, 2 sending, 3 byte received, 4 heartbeat (blinks about once a second).
S1 resets Hyperion. Hyperion also resets itself right after power-up.

### Get the bitstream (no tools needed)

GitHub builds it on every push. On GitHub: **Actions** > **Tests** > the newest run > scroll down to
**Artifacts** > **hyperion-tangnano20k-bitstream**. Unzip it to get `hyperion_tangnano20k.fs`.
The Lab's board check makes one too, for your own changes.

### Put it on the board (with a Raspberry Pi 5)

1. Plug the Tang Nano 20K into the Pi with a USB-C **data** cable.
2. Install the loader once: `sudo apt install openfpgaloader`
3. Load it (it's gone when the power goes off): `openFPGALoader -b tangnano20k hyperion_tangnano20k.fs`
   Or keep it on the board's flash, so it starts by itself: `openFPGALoader -b tangnano20k -f hyperion_tangnano20k.fs`
4. Talk to it: `sudo apt install picocom`, then `picocom -b 115200 /dev/ttyUSB1` (try `/dev/ttyUSB0` if
   that isn't it), and type a character. Hyperion sends one back. Ctrl+A then Ctrl+X quits.

### Build it yourself

With the OSS CAD Suite (github.com/YosysHQ/oss-cad-suite-build) installed: `python3 tools/board.py --build-only --dir build`.
The bitstream ends up in `build/hyperion_tangnano20k.fs`.

## Arty A7-35T

| File | What it does |
|------|--------------|
| hyperion_fpga_top.v | The top-level module (a copy of verilog/hyperion_fpga_top.v) |
| uart.v | Serial communication (a copy of verilog/uart.v) |
| hyperion_arty_a7.xdc | Constraints: maps the chip's signals to the board's pins |

You need the Arty A7-35T, Xilinx Vivado (free WebPACK edition) on a Windows or Linux PC, and a micro-USB cable.

1. Create a Vivado project for the part xc7a35ticsg324-1L (Arty A7-35T)
2. Add the three files in this folder, and set hyperion_fpga_top as the top module
3. Run Synthesis -> Implementation -> Generate Bitstream
4. Connect the board, open Hardware Manager -> Program Device
5. Open a serial terminal (115200 baud) and send a byte

## Status

- UART: verified in simulation
- Top-level wrapper: verified in simulation
- Tang Nano 20K: verified in simulation at 27 MHz; placed, routed and turned into a bitstream on every push
- Arty A7-35T: constraints written
- Hardware test: waiting for a board

Built at age 12.
