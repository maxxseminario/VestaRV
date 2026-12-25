# implementations/fpga/nexys-video-castalia: Castalia on the Nexys Video

Castalia with its five harts on a Digilent Nexys Video, part `xc7a200tsbg484-1`:
the board top, its LFXT generator, its constraints, a boot bench, and the Vivado
build and programming scripts. The chip is
[`config/fpga_castalia.json`](../../../platform/common/config/fpga_castalia.json),
the default Castalia plus the `a0` ports that light the pass LEDs, with the `hdl/fpga/` cells, as
[`opensource_sim/fpga_castalia/`](../../../opensource_sim/fpga_castalia/BUILD.bazel)
lists it; this folder adds the clocks, the reset, and the pins. No bitstream is
tracked. Run everything from the repo root.

| File | Contents |
|---|---|
| `nexys_video_castalia.vhd` | Board top: `fpga_top`, the 1 MHz clock source of [`../synth/`](../synth/README.md), the LFXT generator, and the reset synchronizer |
| `lfxt_gen.vhd` | LFXT made from the chip clock at the ratio of the two crystals |
| `nexys_video_castalia.xdc` | Pins and clock constraints |
| `nexys_video_castalia_tb.vhd` | Flash boot bench through the board's pins |
| `build.tcl` | Vivado, non-project: file list to bitstream |
| `program.tcl` | Vivado: load the bitstream over the PROG USB port |

## Board

| Board | Chip pin | Use |
|---|---|---|
| 100 MHz oscillator, R4 | HFXT, through the MMCM cascade | 1 MHz chip clock |
| CPU_RESET | RESETN | Reset, with the MMCM's lock |
| SW0 | P0.7 BOOT | Up: boot from the SPI flash. Down: ROM monitor on UART0 |
| LD0 | P2.0 T0CMP0 | P3.0 in the firmware headers |
| LD1 | `pass_led` | On while hart 0's `a0 = 0xCAFEBABE` |
| LD2 to LD5 | `pass_harts(1)` to `pass_harts(4)` | The same flag for harts 1 to 4 |
| LD6 | P2.4 T1CMP0 | |
| LD7 | P0.6 TRAP | On after a trap |
| J13 USB-UART | P1.4 TX0, P1.5 RX0 | ROM monitor, 4800 baud 8N1 |
| Pmod JA 1 to 4, 7 | TCK, TMS, TDI, TDO, TRSTn | JTAG |
| Pmod JA 8 to 10 | P1.6 TX1, P1.7 RX1, P2.1 T0CMP1 | UART1 and a timer output |
| Pmod JB 1 to 4 | P0.0 CS_FLASH, P0.2 MOSI0, P0.1 MISO0, P0.3 SCK0 | SPI flash |
| Pmod JB 7 to 10 | P1.0 CS1, P1.2 MOSI1, P1.1 MISO1, P1.3 SCK1 | SPI1 |
| Pmod JC 1 to 4 | P3.0 SDA0, P3.1 SCL0, P3.2 SDA1, P3.3 SCL1 | I2C0 and I2C1, pulled up |
| Pmod JC 7 to 10 | P3.4 to P3.7 | DTP0 to DTP3 |
| Pmod JXADC 1 to 4, 7 to 10 | P4.0 to P4.7 | 1.2 V pads: the bank is on the board's VADJ rail |

P2.2, P2.3, P2.5 to P2.7, and P5.0 to P5.5 are not on a connector. The generated
`fpga_top` ties P5.7, PGOOD, high and P5.6 low: the boot ROM waits for PGOOD.

The chip clock is 125 MHz / `HfxtDiv`, a generic of the board top: 125 gives
1 MHz, the default, and the only rate this build has been through. The boot
ROM's UART divisor is written for 24 MHz, so the baud rate scales with the
clock: 4800 at 1 MHz. LFXT is 1365.33 Hz at 1 MHz, the benches' ratio of
32.768 kHz to 24 MHz, so a timeout counted in LFXT periods spans the same number
of chip clock cycles as in simulation.

The TRNG's ring oscillators are replaced by the LFSR of
`hdl/common/periph/TrngRoEnsemble_sim.vhd`, so the TRNG returns a fixed
sequence on the board and is not a source of entropy.

## 1. Build the file list and the images

```sh
sh tools/get_bazel.sh
tools/bin/bazel build //implementations/fpga/nexys-video-castalia:vivado_files \
    //software/bootrom_mp:rom_rcf //implementations/fpga/bringup:flash_payload_bin
```

Outputs under `bazel-bin/`:
- `implementations/fpga/nexys-video-castalia/vivado_files.f`: the ordered VHDL
  list. Use this list only: a hand-built list can bind the wrong `ClkGate`.
- `opensource_sim/fpga_castalia/fpga_top.vhd`: the generated chip top, one port
  per bonded pin of the LQFP-100 pad ring. The list names it.
- `software/bootrom_mp/rom.rcf`: the boot ROM image, built into the bitstream.
- `implementations/fpga/bringup/flash_payload.bin`: the `rv32ui-p-simple` test for
  the SPI flash.

## 2. Simulate the boot (optional, about 4 min)

```sh
tools/bin/bazel test //opensource_sim/fpga_castalia:all \
    //implementations/fpga/nexys-video-castalia:all
```

`:boot` boots `rv32ui-p-simple` from a SPI flash model on Pmod JB with SW0 up, at
1 MHz, and passes when LD1 comes on, 304 ms into the simulation. `:elaborate`
checks that the board top binds the chip, and the two `fpga_castalia` targets
check the chip and `fpga_top` without the board.

## 3. Build the bitstream

```sh
vivado -mode batch -nojournal -nolog \
    -source implementations/fpga/nexys-video-castalia/build.tcl
```

Output: `build/nexys-video-castalia/nexys_video_castalia.bit`, with the reports
and checkpoints beside it. The script prints the worst setup and hold slack and
says so when timing is not met.

| Knob | Default | Meaning |
|---|---|---|
| `part` | `xc7a200tsbg484-1` | Device |
| `files` | `bazel-bin/implementations/fpga/nexys-video-castalia/vivado_files.f` | File list |
| `xdc` | `implementations/fpga/nexys-video-castalia/nexys_video_castalia.xdc` | Constraints |
| `outdir` | `build/nexys-video-castalia` | Reports, checkpoints, and the bitstream |
| `romimage` | `bazel-bin/software/bootrom_mp/rom.rcf` | Boot ROM image |
| `hfxtdiv` | `125` | Chip clock is 125 MHz / `hfxtdiv` |
| `threads` | `8` | Vivado threads |

A knob is set with `-tclargs name=value`, as in `-tclargs threads=4 outdir=build/castalia-4`.

Synthesis runs with `-gated_clock_conversion on`, which folds each `ClkGate` into
flop clock enables. The script then sources two scripts of
[`../synth/`](../synth/README.md): `check_gated_clocks.tcl` writes
`lut_clocks.rpt`, and `guard_fabric_gates.tcl` makes the gates that stayed in
fabric glitch-free. After placement, `phys_opt_design -hold_fix
-aggressive_hold_fix` pads the hold paths into the peripherals' fabric-routed
bit clocks with LUT buffers, so the router does not pad them with wire.

## 4. Program the board

```sh
vivado -mode batch -nojournal -nolog \
    -source implementations/fpga/nexys-video-castalia/program.tcl
```

The configuration is volatile. `-tclargs bit=FILE` loads another bitstream.

## 5. Boot

ROM monitor: set SW0 down and press CPU_RESET. The monitor answers on J13 at
4800 baud, 8N1; `1 2 + .` prints `3`.

Flash boot: wire a SPI flash to Pmod JB pins 1 to 4, CS, MOSI, MISO, and SCK in
that order, with 3.3 V on pin 6 and ground on pin 5. The boot ROM reads an
AT45DB021E set to 256-byte pages. Write `flash_payload.bin` at flash address 0,
set SW0 up, and press CPU_RESET: LD1 lights when hart 0 passes, about a third
of a second later. This payload does not start harts 1 to 4, so LD2 to LD5 stay
off. LD7 on means a trap.

JTAG: a probe drives TCK, TMS, TDI, and TRSTn on Pmod JA pins 1, 2, 3, and 7 and
reads TDO on pin 4, at 3.3 V and 10 MHz at most. TRSTn is pulled down, so the
debug transport stays in reset until the probe drives it high.
