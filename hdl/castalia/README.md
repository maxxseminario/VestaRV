# Castalia

The generated RTL of Castalia, the default chip: its top level `MCU.vhd` with
`mcu_types.vhd` and `pin_functions.vhd`, its memory map `MemoryMap.vhd` and the five-hart ISA-regression testbench `tb/riscv_tb.vhd`.
The blocks they use are in [`hdl/common/`](../common/README.md).

`hdl/common/` holds the same files as the example configuration, and those are the
copies the build and simulation flows compile. Compile one set, never both.

Never edit these files by hand. Regenerate with `tools/bin/bazel run //:generate` or,
hermetically, `tools/bin/bazel build //platform/common:chip_artifacts_castalia`, then
update both directories. `check_castalia_mcu_vhd_test`, `check_castalia_memorymap_vhd_test`
and `check_castalia_riscv_tb_vhd_test` in `//platform/common` fail if a copy here differs
from the generator output.
