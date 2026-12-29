# FPGA bring-up: boot from SPI flash

The boot ROM loads a program from an external SPI flash and runs it. Run everything from the repo root, after
`sh tools/get_bazel.sh`. Finished board ports: [`nexys-video-1hart/`](../nexys-video-1hart/README.md) and
[`nexys-video-castalia/`](../nexys-video-castalia/README.md).

## Images

| Target | Output in `bazel-bin/` | Contents |
|---|---|---|
| `//software/bootrom_mp:rom_rcf` | `software/bootrom_mp/rom.rcf` | Boot ROM |
| `//implementations/fpga/bringup:flash_payload_bin` | `implementations/fpga/bringup/flash_payload.bin` | `rv32ui-p-simple` ISA test; ends with `a0 = 0xCAFEBABE` |
| `//implementations/fpga/bringup:slowblink_flash_bin` | `implementations/fpga/bringup/slowblink_flash.bin` | Toggles P3.0 at a few hertz |

Write the payload at flash address 0. Do not use `blinky` to look for a sign of life: its timer runs from SMCLK, which
the ROM switches to LFXT after a flash boot, so it toggles only every few minutes.

`tools/bin/bazel test //implementations/fpga/bringup:fpga_flash_boot` simulates the boot in about 2 minutes, with the
timeline in `bazel-testlogs/implementations/fpga/bringup/fpga_flash_boot/test.outputs/run.log`. `:<app>_flash_boot` does
the same for each firmware app, and `:fpga_top_flash_boot` goes through the pins of the board top.

## Board top

`tools/bin/bazel build //implementations/fpga/bringup:fpga_top` generates two files from the chip's `MCU.vhd` and pad
ring:

- `fpga_top.vhd`: `MCU` with one inout port per bonded pin, the clocks, the reset and `pass_led`, which is on while
  `a0 = 0xCAFEBABE`.
- `fpga_pins.xdc`: the clock constraints and one commented line per port. Copy it, fill in `PACKAGE_PIN` and
  `IOSTANDARD`, and uncomment.

| Port | Connect to |
|---|---|
| `p0_0`, `p0_1`, `p0_2`, `p0_3` | Flash CS, MISO, MOSI, SCK |
| `p0_7` | Boot strap: high = boot from flash |
| `clk_hfxt` | 24 MHz, for example from [`mmcm_24mhz.vhd`](../synth/mmcm_24mhz.vhd) |
| `clk_lfxt` | 32.768 kHz, or tie low |
| `resetn` | Active low; hold it until the clock is stable |
| `pass_led` | LED |
| `p2_0` | LED pin of `slowblink` |

Port `pK_B` is pad-ring pin `PK.B`, which the firmware headers call `P(K+1).B`.

`gen_fpga_top.py` works for any chip whose configuration sets `testPorts.a0`. It adds the JTAG ports if the pad ring
bonds them, and `pass_harts(k)`, one bit per tile hart. `--tie PK.B=0|1` gives a pin a fixed input level instead of a
port. A Castalia board without the field-power circuit needs `--tie P5.7=1 --tie P5.6=0`, or the boot gate holds every
hart in reset. `//verification/opensource_sim/fpga_castalia:fpga_top` is generated that way.

## Synthesis and boot

Out of context, without a board: [`../synth/`](../synth/README.md). For a bitstream use the same file list plus
`fpga_top.vhd`, `fpga_top` as top, the completed `fpga_pins.xdc`, and `rom.rcf` in Vivado's working directory.

Set `p0_7` high and release the reset. `pass_led` lights when the payload passes; with `slowblink`, `p2_0` blinks.
