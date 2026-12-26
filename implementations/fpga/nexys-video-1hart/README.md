# implementations/fpga/nexys-video-1hart: fpga_default on the Nexys Video

The one-hart `fpga_default` chip on a Digilent Nexys Video, part
`xc7a200tsbg484-1`: the board top, its constraints, a boot bench, and the Vivado
build and programming scripts. The chip is the generated `fpga_top` of
[`../bringup/`](../bringup/README.md), unchanged; this folder adds the clock, the
reset, and the pins. No bitstream is tracked. Run everything from the repo root.

| File | Contents |
|---|---|
| `nexys_video_1hart.vhd` | Board top: `fpga_top`, the 1 MHz clock source of [`../synth/`](../synth/README.md), and the reset synchronizer |
| `nexys_video_1hart.xdc` | Pins and clock constraints |
| `nexys_video_1hart_tb.vhd` | Flash boot bench through the board's pins |
| `build.tcl` | Vivado, non-project: file list to bitstream |
| `program.tcl` | Vivado: load the bitstream over the PROG USB port |

## Board

| Board | Chip pin | Use |
|---|---|---|
| 100 MHz oscillator, R4 | HFXT, through the MMCM cascade | 1 MHz chip clock |
| CPU_RESET | RESETN | Reset, with the MMCM's lock |
| SW0 | P0.7 BOOT | Up: boot from the SPI flash. Down: ROM monitor on UART0 |
| LD0 | P2.0 T0CMP0 | The LED pin of `blinky` and `slowblink`, P3.0 in the firmware headers |
| LD1 | `pass_led` | On while `a0 = 0xCAFEBABE` |
| LD7 | P0.6 TRAP | On after a trap |
| J13 USB-UART | P1.4 TX0, P1.5 RX0 | ROM monitor, 4800 baud 8N1 |
| Pmod JB 1 to 4 | P0.0 CS_FLASH, P0.2 MOSI0, P0.1 MISO0, P0.3 SCK0 | SPI flash |

The chip clock is 125 MHz / `HfxtDiv`, a generic of the board top: 125 gives
1 MHz, the default, and the only rate this build has been through. The boot
ROM's UART divisor is written for 24 MHz, so the baud rate scales with the
clock: 4800 at 1 MHz. LFXT is tied low.

## 1. Build the file list and the images

```sh
sh tools/get_bazel.sh
tools/bin/bazel build //implementations/fpga/nexys-video-1hart:vivado_files \
    //software/bootrom_mp:rom_rcf //implementations/fpga/bringup:flash_payload_bin
```

Outputs under `bazel-bin/`:
- `implementations/fpga/nexys-video-1hart/vivado_files.f`: the ordered VHDL list.
  Use this list only: a hand-built list can bind the wrong `ClkGate`.
- `software/bootrom_mp/rom.rcf`: the boot ROM image, built into the bitstream.
- `implementations/fpga/bringup/flash_payload.bin`: the `rv32ui-p-simple` test for
  the SPI flash. `//implementations/fpga/bringup:slowblink_flash_bin` is the LED
  payload.

## 2. Simulate the boot (optional, about 2 min)

```sh
tools/bin/bazel test //implementations/fpga/nexys-video-1hart:all
```

`:boot` boots `rv32ui-p-simple` from a SPI flash model on Pmod JB with SW0 up, at
1 MHz, and passes when LD1 comes on, 304 ms into the simulation. `:elaborate`
checks that the board top binds the chip.

## 3. Build the bitstream

```sh
vivado -mode batch -nojournal -nolog \
    -source implementations/fpga/nexys-video-1hart/build.tcl
```

Output: `build/nexys-video-1hart/nexys_video_1hart.bit`, with the reports and
checkpoints beside it. The script prints the worst setup and hold slack and says
so when timing is not met.

| Knob | Default | Meaning |
|---|---|---|
| `part` | `xc7a200tsbg484-1` | Device |
| `files` | `bazel-bin/implementations/fpga/nexys-video-1hart/vivado_files.f` | File list |
| `xdc` | `implementations/fpga/nexys-video-1hart/nexys_video_1hart.xdc` | Constraints |
| `outdir` | `build/nexys-video-1hart` | Reports, checkpoints, and the bitstream |
| `romimage` | `bazel-bin/software/bootrom_mp/rom.rcf` | Boot ROM image |
| `hfxtdiv` | `125` | Chip clock is 125 MHz / `hfxtdiv` |
| `threads` | `8` | Vivado threads |

A knob is set with `-tclargs name=value`, as in `-tclargs threads=4 outdir=build/1hart-4`.

Synthesis runs with `-gated_clock_conversion on`, which folds each `ClkGate` into
flop clock enables. The script then sources two scripts of
[`../synth/`](../synth/README.md): `check_gated_clocks.tcl` writes
`lut_clocks.rpt`, and `guard_fabric_gates.tcl` makes the gates that stayed in
fabric glitch-free. A build without the guard can fail to boot from flash.

## 4. Program the board

```sh
vivado -mode batch -nojournal -nolog \
    -source implementations/fpga/nexys-video-1hart/program.tcl
```

The configuration is volatile. `-tclargs bit=FILE` loads another bitstream.

## 5. Boot

ROM monitor: set SW0 down and press CPU_RESET. The monitor answers on J13 at
4800 baud, 8N1; `1 2 + .` prints `3`.

Flash boot: wire a SPI flash to Pmod JB pins 1 to 4, CS, MOSI, MISO, and SCK in
that order, with 3.3 V on pin 6 and ground on pin 5. The boot ROM reads an
AT45DB021E set to 256-byte pages. Write `flash_payload.bin` at flash address 0,
set SW0 up, and press CPU_RESET: LD1 lights when the payload passes, about a
third of a second later. With `slowblink_flash.bin`, LD0 toggles, 24 times
slower than at the 24 MHz the program is written for. LD7 on means a trap.

## Porting to another board

1. Copy this folder to `implementations/fpga/<board>-<variant>/` and rename the
   board top and its files.
2. In the constraints, replace the `PACKAGE_PIN` and `IOSTANDARD` lines. Keep the
   clock sections: they name nets inside the chip and the clock source.
3. Set the clock source's generics in the board top for the board's oscillator:
   `ClkInPeriod` in nanoseconds, and `Mult` and `DivIn` for a VCO of 1000 MHz.
   A part that is not a Xilinx 7-series needs its own `FpgaClkSource1` and its
   own `hdl/fpga/ClockPrimitives_<vendor>.vhd`.
4. Match the reset's polarity: the board top expects an active-low button.
5. Build with `-tclargs part=<part>`, and program with `-tclargs device=<pattern>`.
6. A tool other than Vivado must convert gated clocks to clock enables, or
   every `ClkGate` becomes a fabric-routed clock.
