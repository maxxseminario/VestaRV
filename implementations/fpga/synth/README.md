# FPGA synthesis

Out-of-context Vivado synthesis of `MCU` (`fpga_default` configuration). No
board or pins needed.

```sh
tools/bin/bazel build //opensource_sim/fpga_default:fpga_default_vivado_files //software/bootrom_mp:rom_rcf
vivado -mode batch -nojournal -nolog -source implementations/fpga/synth/vivado_ooc_synth.tcl \
    -tclargs part=xc7a100tcsg324-1 romimage=bazel-bin/software/bootrom_mp/rom.rcf
```

Reports go to `build/fpga_default_ooc/`. The run ends with two census lines,
here as Vivado 2026.1 printed them for the default part on 2026-12-13. The RTL
has changed since, so expect other counts:

```text
vivado_ooc_synth.tcl: BUFG-class primitives = 6, MMCM = 0
check_gated_clocks: LUT-driven clock pins = 396 on 73 net(s), ClkGate latches = 8, async-load emulations = 69, inferred latches = 1, BUFGCE/BUFHCE/BUFR = 0
```

The six buffers are one behind each clock mux and one in the I2C clock divider,
of 32 on an Artix-7. A `ClkGate` takes none: synthesis runs with
`-gated_clock_conversion on` and folds each gate into flop clock enables.
`lut_clocks.rpt` names every clock pin a LUT still drives and every latch left.
Use the Bazel file list only: a hand-built list can bind the wrong `ClkGate`.

| File | Contents |
|---|---|
| `vivado_ooc_synth.tcl` | The synthesis run |
| `fpga_default_ooc.xdc` | Clock constraints (board-independent); pin lines are placeholders |
| `check_gated_clocks.tcl` | Census after `synth_design`: LUT-driven clock pins and latches, into `lut_clocks.rpt` |
| `guard_fabric_gates.tcl` | For a board build, after `synth_design`: makes each `ClkGate` left in fabric glitch-free |
| `mmcm_24mhz.vhd` | Optional board clock source: any oscillator to 24 MHz on HFXT |
| `mmcm_1mhz.vhd` | Optional board clock source: any oscillator to 1 MHz on HFXT, through an MMCM cascade |
| `mmcm_1mhz_sim.vhd` | The same entity for GHDL: a free-running clock of the cascade's output period |
