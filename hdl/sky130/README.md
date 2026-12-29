# sky130 substitution cells

The clock gate, clock mux and RAMs of the chip on open sky130 cells, under the same entity
names and ports, for the `sky130_mcu` configuration. Use exactly one file per entity: the
source list is `//verification/opensource_sim/sky130_mcu:files`.

| Entity | File | sky130 content |
|---|---|---|
| `ClkGate` | `ClkGate.vhd` | `sky130_fd_sc_hd__dlclkp_1` |
| `ClockMuxGlitchFree` | `ClockMuxGlitchFree.vhd` | One `ClkGate` and three flops per source |
| `sram1p16k_hvt_pg`, shared RAM | `sram.vhd` | 8 OpenRAM macros `sky130_sram_2kbyte_1rw1r_32x512_8` |
| `sram1p8k_hvt_pg`, TCM | `sram.vhd` | 8 DFFRAM macros `RAM256` (256 x 32) |
| `rom2k_hvt_pg` | `../fpga/ARM_IP_ROM.vhd` | Constant array from `rom.rcf`, built from gates |
| POR, DCO, glitch filter | `../fpga/analog_stubs.vhd` | Pass-through or tied off |

`sim/cells_sim.vhd` has models of the cells and macros, for simulation only.

- The TCM cannot use the OpenRAM macros. They return data after the falling clock edge, and the
  core takes the next address from that data at the same edge.
- A RAM has no initial contents, and the EMA, RETN and PGEN pins do nothing.
- The chip has no internal oscillator, so MCLK comes from the HFXT pin.

Check: `tools/bin/bazel test //verification/opensource_sim/sky130_mcu:all`.
Gate count: [`kits/sky130/synth_chip.sh`](../../kits/sky130/README.md#chip).
