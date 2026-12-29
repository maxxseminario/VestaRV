# FPGA substitution cells

Synthesizable stand-ins for the ASIC macros and cells, under the same entity
names, for the `fpga_default` configuration (one `rv32imac` hart) and for
Castalia (`fpga_castalia`) on an FPGA.

**Exactly one file per entity may be in a file list.** `hdl/common/sim/`,
`hdl/common/commune/` and this directory declare the same entities; with two,
the tool silently binds the last one analyzed. Use
`//verification/opensource_sim/fpga_default:fpga_default_vivado_files` or
`//verification/opensource_sim/fpga_castalia:fpga_castalia_vivado_files`, never a hand-built list.

| Flow | `ClkGate` file | Gate |
|---|---|---|
| ASIC (Genus) | wrapper in `common/commune/`, local only | clock gate cell of the kit |
| Simulation | `common/sim/ClkGate.vhd` | latch + AND |
| FPGA, Vivado | `fpga/ClkGate.vhd` | flop clock enables, with `synth_design -gated_clock_conversion on` |
| FPGA, GHDL | `fpga/ClkGate.vhd` | latch + AND |

`fpga/ClkGate.vhd` is the simulation model's latch and AND with its clock input
marked `GATED_CLOCK`. Vivado folds each gate into the CE pins of the flops it
clocks, so a gate costs no clock buffer. A gate with a load that is not a flop
clock pin keeps its latch and AND in fabric on that branch: source
[`guard_fabric_gates.tcl`](../../implementations/fpga/synth/guard_fabric_gates.tcl)
after synthesis to make those glitch-free, and
[`check_gated_clocks.tcl`](../../implementations/fpga/synth/check_gated_clocks.tcl)
to list them. The clock mux and divider still take one buffer each through
`ClockPrimitives_xilinx.vhd` (Vivado) or `ClockPrimitives_generic.vhd` (GHDL).

Also here: clock mux, clock divider, ROM/RAM (block RAM; the ROM loads `rom.rcf`
from the working directory) and analog stubs.

Differs from the ASIC: switch MCLK/SMCLK sources only at reset; divided clocks
are gated pulses; the DCOs output nothing (selecting one hangs the board);
memory power-down does nothing.

Check: `tools/bin/bazel test //verification/opensource_sim/fpga_default:all //verification/opensource_sim/fpga_castalia:all //implementations/fpga/bringup:all`.
Synthesis: [`implementations/fpga/synth/`](../../implementations/fpga/synth/README.md).
Bring-up: [`implementations/fpga/bringup/`](../../implementations/fpga/bringup/README.md).
Boards: [`nexys-video-1hart/`](../../implementations/fpga/nexys-video-1hart/README.md),
[`nexys-video-castalia/`](../../implementations/fpga/nexys-video-castalia/README.md).
