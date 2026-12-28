# Shared RTL

The RTL of every chip that [`platform/common/`](../../platform/common/README.md) generates.

## Rules

- Never edit `MCU.vhd`, `MemoryMap.vhd` or `pin_functions.vhd` by hand. `tools/bin/bazel run //:generate` writes new
  ones to `platform/common/out/hdl/`, and tests compare them with the tracked files.
- The packages in `regs/vhdl/` are generated too: [`regs/`](regs/README.md).
- Every clock-domain crossing uses `entity work.sync`, with an instance named `u_sync_<signal>`:
  [`cdc/`](cdc/README.md).
- Gate a clock with `ClkGate`, never with combinational logic.

## Layout

| Path | Contents |
|---|---|
| `MCU.vhd`, `MemoryMap.vhd`, `pin_functions.vhd` | Generated top level, addresses, and pins with their alternate functions |
| [`vesta/`](vesta/README.md) | The core |
| `orch_tile.vhd`, `hart_tile.vhd` | Hart 0 with the full ISA; the hardened tile, used for every hart when `orchestrator` is false |
| `mp_arbiter.vhd`, `resv_unit.vhd` | Round-robin arbiter of the shared memory; LR/SC reservations |
| `clint.vhd`, `mutex_bank.vhd`, `irq_router.vhd` | Timer and software interrupts, hardware mutexes, interrupt routing |
| `pwr_ctrl.vhd`, `tile_isolation.vhd` | Power gating of the tiles; clamps that hold the outputs of an unpowered tile at 0 |
| `debug_module.vhd`, `jtag_dtm.vhd` | Debug module and JTAG transport |
| `periph/` | Peripherals |
| `periph_regs.vhd`, `regs/` | [Shared register file](regs/REGFILE.md) and its tables |
| `sync.vhd`, `w1c_flags.vhd` | Synchronizer; write-1-to-clear flags set from another clock |
| `adddec.vhd`, `constants.vhd`, `afe_stub.vhd` | Address decoder, common types, stub of the analog front end |
| `commune/`, `macros/` | Clock cells, CRC16, NPU arithmetic, memory wrappers |
| `sim/` | Behavioral models of memories, clock cells, oscillators and reset |
| `tb/`, `synth/`, `cdc/`, `power/` | Unit benches, synthesis check, crossing check, isolation clamp check |

GHDL runs through Bazel. Genus and Xcelium read this folder directly, after `source cdspaths.sh`. FPGA builds replace the
ASIC cells with [`hdl/fpga/`](../fpga/README.md). The tests are listed in [`hdl/`](../README.md).
