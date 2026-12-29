# Castalia

Five-hart VestaRV MCU in 65 nm, and the default configuration of the [generator](../../../platform/common/README.md).
Hart 0 is the orchestrator. Harts 1 to 4 are four copies of one hardened `hart_tile`, each with its own power gate.
The reference manual is [`docs/TRM.pdf`](docs/TRM.pdf).

![Castalia layout with its blocks marked](../../../assets/figures/castalia_floorplan.png)

| | |
|---|---|
| Hart 0 (`orch_tile`) | `rv32imac_zba_zbb_zbs_zbc`. Runs the boot, owns the console, the CLINT and the SPI0 flash port. Always on |
| Harts 1 to 4 (`hart_tile`) | `rv32iac_zmmul`. Power-gated with isolation clamps, rows 1 to 4 of `pwr_ctrl` |
| Boot ROM | 8 KiB, shared. Every hart starts at 0x0 and branches on `mhartid` |
| Private memory | 8 KiB TCM per hart. Only hart 0 can read the TCM of another hart |
| Shared memory | 48 KiB RAM (0x10000 to 0x1BFFF) and 16 KiB NPU staging RAM, round-robin arbiter |
| Synchronization | CLINT, 16 hardware mutexes, interrupt router per hart |
| Peripherals | 6 GPIO (48 pins), 2 SPI, 2 UART, 2 I²C, 2 timers, NPU, NFC, CRC16, 2 DCO, watchdog, power controller |
| Debug | RISC-V debug module with JTAG |
| Package | LQFP-100, 14 × 14 mm, 0.5 mm pitch (preliminary) |

**Build code for harts 1 to 4 without divide and without B.** A binary built for hart 0 does not run on a tile. The
tiles keep A for the locks on the shared memory, and C because it makes code smaller in an 8 KiB TCM.

Any set of harts 1 to 4 can be switched off by a write to PWRCR. The bit of hart 0 reads 0 and ignores writes.

## Memory map

![Address map of Castalia](../../../assets/figures/memory_map.png)

## Boot

Hart 0 loads the program from flash. It then starts each tile through a mailbox in shared RAM and a software interrupt.

![Boot of hart 0 and of the tiles](../../../assets/figures/boot_flow.png)

## Tile

One tile holds a core, its TCM and one analog channel, a potentiostat with a 10-bit SAR ADC.

![Layout of one tile with its blocks marked](../../../assets/figures/hart_tile_floorplan.png)

![Schematic of the potentiostat channel](../../../assets/figures/potentiostat.png)

## Build

From the repo root:

```sh
sh tools/get_bazel.sh
tools/bin/bazel build //platform/common:chip_artifacts_castalia    # RTL, headers, linker scripts, pad ring, TRM sources
tools/bin/bazel test  //platform/...                               # generator gates
tools/bin/bazel test  //verification/opensource_sim:isa_regression              # ISA suites under GHDL
```

[`castalia.json`](../../../platform/common/config/castalia.json) sets only the name, because Castalia is the built-in
default. All knobs with their values are in
[`ChipConfig.resolved.json`](../../../platform/common/config/ChipConfig.resolved.json). The Cadence flows run outside
Bazel, after `source cdspaths.sh`.

`analog/` holds the analog chapter of the TRM. The RTL, register descriptions and tests of the analog front end are in
`private/analog/`, which is not in git.

Contact: Maxx Seminario (mseminario2@huskers.unl.edu).
