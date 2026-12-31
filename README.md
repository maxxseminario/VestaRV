<img src="assets/vesta_logo_light.png#gh-light-mode-only" alt="VestaRV logo" height="80" /><img src="assets/vesta_logo_dark.png#gh-dark-mode-only" alt="VestaRV logo" height="80" />

# VestaRV

[![CI](https://github.com/maxxseminario/VestaRV/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/maxxseminario/VestaRV/actions/workflows/ci.yml)
[![Simulation](https://github.com/maxxseminario/VestaRV/actions/workflows/sim.yml/badge.svg?branch=main)](https://github.com/maxxseminario/VestaRV/actions/workflows/sim.yml)
[![Physical](https://github.com/maxxseminario/VestaRV/actions/workflows/physical.yml/badge.svg?branch=main)](https://github.com/maxxseminario/VestaRV/actions/workflows/physical.yml)

VestaRV is a 32-bit RISC-V core in VHDL-2008 and a chip generator around it. The
core is written from the instruction-set specification and derives from no existing
implementation. The generator reads one configuration file, which sets the harts, the ISA, the
memories and the peripherals, and writes that chip's RTL, C headers, linker scripts, pad ring
and Technical Reference Manual (TRM). The name is that of the Roman goddess of the hearth.

![Castalia block diagram](assets/castalia_block_diagram.png)

The default chip, Castalia: bus masters at the top, the shared-bus arbiter, the peripherals
below it, and the package boundary in red.

## Status

- **Silicon:** Myshkin, version 1.0.0, a single-core chip in 65 nm (November 2025). It came
  back and was validated in March 2026.
- **Current version:** 2.11.0, the multi-core line. No 2.x chip has been fabricated.
- **Open process:** the core has a sky130 layout, clean in DRC, LVS, setup and hold; its slew,
  capacitance and fanout violations are [still open](kits/sky130/README.md#open).

| Myshkin, fabricated | Castalia, layout |
|---|---|
| ![Photo of the bonded Myshkin die](assets/figures/myshkin_die.jpg) | ![Castalia layout with its blocks marked](assets/figures/castalia_floorplan.png) |

The [changelog](CHANGELOG.md) has the history and the meaning of the version numbers.

## Build and verify

On x86-64 Linux, with git and curl:

```bash
git clone https://github.com/maxxseminario/VestaRV.git && cd VestaRV
sh tools/get_bazel.sh            # puts Bazel in tools/bin/bazel
tools/bin/bazel test //...       # all tests, including the core in simulation
tools/bin/bazel run //:generate  # writes the default chip to platform/common/out/
```

Bazel downloads the RISC-V compiler and builds the GHDL simulator from source, so there is
nothing else to install and no licensed tool is needed. The first run takes 10 to 30 minutes; later runs
use the cache. Other targets and the rules for changes are in
[docs/building.md](docs/building.md).

## Configuration

A chip is a JSON file in [`platform/common/config/`](platform/common/config). A missing key
takes the Castalia value; an unknown key is an error.

| Area | Keys | Choice |
|---|---|---|
| Harts | `numHarts`, `orchestrator`, `numMutexes` | 1, 4 and 5 harts are verified |
| Instruction set | `isa.*`, `core.*` | [Extensions](docs/isa.md), each left out of the hardware when off |
| Privilege, debug | `priv.*`, `debug.enable` | Trap CSRs, user mode, PMP, debug over JTAG |
| Memory | `memory.*` | Boot ROM, memory per hart, shared RAM, NPU RAM |
| Peripherals | `peripherals.*` | [Which blocks exist](docs/peripherals.md) |
| Package | `package.model` | QFN-44, QFN-64 or LQFP-100 pad ring |

To make your own chip or add a peripheral, follow [docs/new_chip.md](docs/new_chip.md).

### ISA

The base is RV32I. M, A, C, Zba, Zbb, Zbc and Zbs are on by default; the other extensions are off.
Castalia has two classes of hart:

| Hart class | Harts | ISA string | Privilege |
|---|---|---|---|
| Orchestrator, soft core | 0 | `rv32imac_zba_zbb_zbs_zbc` | M-mode, trap CSRs, debug |
| Tile, hardened `hart_tile` macro | 1-4 | `rv32iac_zmmul` | M-mode, trap CSRs, debug |

[docs/isa.md](docs/isa.md) lists every key.

## Example chips and boards

| Name | Harts | State |
|---|---|---|
| [Myshkin](implementations/asic/myshkin-2025-11/README.md) | 1 | 65 nm, fabricated; own frozen generator |
| [Castalia](implementations/asic/castalia/README.md) | 5 | 65 nm design, not fabricated; the default configuration |
| [Argus](implementations/asic/argus/README.md) | 18 | 65 nm teaching design, frozen, not fabricated; generates but [no longer elaborates](docs/new_chip.md#2-the-knobs-that-matter) |
| `asic_default` | 1 | Smallest start for an ASIC |
| [`sky130_mcu`](kits/sky130/README.md#chip) | 1 | Open sky130 cells; simulates and synthesizes, no layout yet |
| [`fpga_default`](implementations/fpga/nexys-video-1hart/README.md) | 1 | Start for an FPGA; board files for the Digilent Nexys Video |
| [`fpga_castalia`](implementations/fpga/nexys-video-castalia/README.md) | 5 | Castalia on the Nexys Video |

## Layout

| Path | Contents |
|---|---|
| [`hdl/`](hdl/README.md) | VHDL: shared tree in `common/`, frozen chips, FPGA and sky130 cells |
| [`platform/`](platform/common/README.md) | Chip generators: `common/`, and the frozen [`myshkin/`](platform/myshkin/README.md) |
| [`implementations/`](implementations/README.md) | Chips and FPGA boards |
| [`software/`](software/README.md) | Boot ROM, firmware, headers |
| [`verification/`](verification/README.md) | ISA tests, models, performance, coverage |
| [`verification/opensource_sim/`](verification/opensource_sim/README.md) | GHDL simulation |
| [`kits/`](kits/README.md) | Process kits: [sky130](kits/sky130/README.md), with a [guide from zero to a layout](kits/sky130/GUIDE.md) |
| `tools/` | [Build](tools/build/README.md), [CI](tools/ci/README.md), [lockstep](tools/cosim/README.md), [SystemRDL](tools/rdl/README.md) and [bench](tools/debug/README.md) tools; random test programs in `randgen/` |
| `toolchains/` | Bazel rules for GHDL and the RISC-V compiler |
| [`docs/`](docs/building.md) | [Building](docs/building.md), [CI](docs/ci.md), [ISA](docs/isa.md), [peripherals](docs/peripherals.md), [firmware rules](docs/firmware_rules.md), [new chip](docs/new_chip.md) |
| `assets/` | Logos and figures |

## Manuals

- [Castalia TRM](implementations/asic/castalia/docs/TRM.pdf) and
  [Argus TRM](implementations/asic/argus/docs/TRM.pdf)
- [Myshkin TRM](implementations/asic/myshkin-2025-11/docs/TRM.pdf) and its
  [ISCAS 2026 paper](implementations/asic/myshkin-2025-11/docs/ISCAS2026_paper.pdf), Best Student Paper Award

## Author

Maxx Seminario, PhD student in integrated circuit design, University of Nebraska-Lincoln.
For access, support or questions, write to mseminario2@huskers.unl.edu. The repository is
published for reference and does not accept external contributions at this time.

## License

[MIT](LICENSE)
