# FPGA synthesis

Out-of-context Vivado synthesis of `MCU` in the `fpga_default` configuration. No board or pins needed.

```sh
tools/bin/bazel build //verification/opensource_sim/fpga_default:fpga_default_vivado_files //software/bootrom_mp:rom_rcf
vivado -mode batch -nojournal -nolog -source implementations/fpga/synth/vivado_ooc_synth.tcl \
    -tclargs part=xc7a100tcsg324-1 romimage=bazel-bin/software/bootrom_mp/rom.rcf
```

Reports go to `build/fpga_default_ooc/`. The run ends with a count of clock buffers, of clock pins that a LUT drives,
and of latches; `lut_clocks.rpt` names them. The design needs six global clock buffers: one behind each clock mux and
one in the I2C clock divider. A `ClkGate` needs none, because Vivado folds it into clock enables
(`-gated_clock_conversion on`).

Use the Bazel file list only: a list made by hand can bind the wrong `ClkGate`.

| File | Contents |
|---|---|
| `vivado_ooc_synth.tcl` | The synthesis run |
| `fpga_default_ooc.xdc` | Clock constraints for any board; the pin lines are placeholders |
| `check_gated_clocks.tcl` | After `synth_design`: lists LUT-driven clock pins and latches |
| `guard_fabric_gates.tcl` | After `synth_design` in a board build: makes each `ClkGate` left in fabric glitch-free |
| `mmcm_24mhz.vhd` | Clock source for a board: any oscillator to 24 MHz on HFXT |
| `mmcm_1mhz.vhd` | The same to 1 MHz, through an MMCM cascade |
| `mmcm_1mhz_sim.vhd` | `mmcm_1mhz.vhd` for GHDL: a free-running clock of the same period |
