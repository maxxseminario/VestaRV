# Castalia chip generator

Generator for the VestaRV multi-core chips: Castalia (5 harts: soft orchestrator on hart 0,
four rv32iac_zmmul tiles) and Argus (18 harts). `python/generate.py` is the single source of truth
for the memory map, pinout, generated RTL, headers, linker scripts and TRM. Register maps
come from SystemRDL ([`tools/rdl/README.md`](../../tools/rdl/README.md)). Outputs land in
`out/`, `config/` and `latex/TRM/`; the tracked RTL in `hdl/common/` is never written, and
gates prove the generated VHDL is a drop-in for it. Bazel overview: [root README](../../README.md#build-and-verify).

## Running the generator

From the repo root:

```sh
sh tools/get_bazel.sh                                            # fetch bazelisk once
tools/bin/bazel build //platform/common:chip_artifacts_castalia  # hermetic, sandboxed
tools/bin/bazel test  //platform/...                             # generator gates
```

`//:generate` runs the same generator directly, writing to a directory of your choice:

```sh
tools/bin/bazel run //:generate -- --config platform/common/config/<cfg>.json --out <dir>
tools/bin/bazel run //:regs        # .rdl -> VHDL packages -> C headers -> generator, in order
```

`--config` may also be given as `CONFIG=` (Make) or `CHIP_CONFIG` (environment); setting
two different files is an error. `--out` defaults to this directory, which is the layout
the byte-compare gates grade. Inputs (`hdl_templates/`, `latex/`, `config/rdl.json`) always
come from this directory.

Make, from `platform/common/` (`make help` lists everything):

| Command | Action |
|---|---|
| `make generate [CONFIG=config/<cfg>.json]` | Generate in place |
| `make chip` | `generate` plus TRM PDF |
| `make show` | Print the resolved configuration and pad ring |
| `make publish` / `make check-publish` | Copy TRM.pdf to `implementations/asic/castalia/docs/` / verify it is current |
| `make verify [CONFIG=…] [SUITE=full]` | Stage generated RTL into Xcelium and run the ISA smoke suite; `SUITE=full` is the tape-out regression |
| `make verify-lps [LPS_MODE=monitor\|plain\|nolps\|block]` | CPF-aware power-gate bench: gates tiles 1 and 4, checks clamps, relaunches |
| `make iso-clamp-pertile` | Isolation-clamp audit on every per-tile (`afeTopology: per_tile`) overlay configuration, with negative controls; needs `private/analog/`. The Bazel row `//hdl/common/power:iso_clamp_pertile_test` runs the same check and reports SKIPPED without the overlay |

`make verify` and `verify-lps` need licensed Cadence tools and a host `riscv-none-elf-`
toolchain. `make verify` is the only check that a configuration boots; only `verify-lps`
exercises power intent. `xcelium/riscv_test/behavioral_mp/` is a smoke run, not the
regression.

## Targets and artifacts

| Target / output | Content |
|---|---|
| `//platform/common:chip_artifacts_castalia` | Full tree for the default chip, `config/castalia.json` |
| `//platform/common:chip_artifacts_{argus,argus_debug,castalia_b,castalia_bench,asic_default,fpga_default,fpga_castalia,sky130_mcu}` | Same for the other configurations |
| `//platform/common:castalia_*` | Single-file filegroups: `_mcu_vhd`, `_memorymap_vhd`, `_memorymap_h`, `_periph_s`, `_linker_scripts`, `_padring_tcl`, `_chip_data_js`, `_resolved_config`, … |
| `//platform/common:trm_latex_tree` | Generated TRM LaTeX tree |
| `//platform/common/latex/bazel:trm_pdf_local` | TRM PDF (host TeX, tagged `manual`) |
| `out/hdl/MCU.vhd`, `pin_functions.vhd`, `MemoryMap.vhd` | Generated RTL, drop-in for `hdl/common/`; Argus has its pins and types in `MCU.vhd` |
| `out/software/include/MemoryMap.h`, `periph.S` | C and assembly register definitions |
| `out/linker-scripts/` | `memory.x`, `periph.x`, ROM/RAM size files |
| `out/pnr/chip_top_padring.tcl` | Pad ring for the Innovus chip-top flow |
| `out/web/chip_data.js`, `MemoryMap.json` | Machine-readable chip data (schema, defaults, memory map) |
| `config/MemoryMap.json`, `ChipConfig.resolved.json`, `PadRing.json` | Memory map, resolved knobs, pad ring derived from the package model |
| `latex/TRM/` | TRM LaTeX project |

## Gates

| Test (`//platform/common:` unless noted) | Proves |
|---|---|
| `check_mcu_vhd_test`, `check_memorymap_vhd_test` | Generated `MCU.vhd` / `MemoryMap.vhd` equal the tracked `hdl/common/` files |
| `check_{common,castalia}_pin_functions_vhd_test` | The same for `pin_functions.vhd` |
| `check_castalia_mcu_vhd_test`, `check_castalia_memorymap_vhd_test` | The same for the copies in `hdl/castalia/` |
| `check_riscv_tb_vhd_test`, `check_castalia_riscv_tb_vhd_test` | Generated `riscv_tb.vhd` equals the tracked copies in `hdl/common/tb/` and `hdl/castalia/tb/` |
| `check_memorymap_h_test` | `MemoryMap.h` compiles with the hermetic riscv-gcc |
| `check_intro_names_test` | Every register/field named in the intro chapters exists |
| `generation_determinism_test` | Two generations are byte-identical |
| `argus_generation_test`, `argus_debug_generation_test`, `trm_latex_tree_test` | Both Argus configurations generate; TRM tree is complete |
| `//platform/common/python:check_config_defaults_test` | Each knob's schema default equals its `_cfg()` fallback |
| `//platform/common/latex/bazel:check_publish_test` | Published TRM is current (red until `make publish`) |

## Configurations

A configuration is a JSON file in `config/`, written by hand. Knobs: `_CONFIG_SCHEMA`
in `python/generate.py`; unknown keys and out-of-range values are hard errors.

| Config | Chip |
|---|---|
| `castalia.json` | Tape-out chip; equal to the built-in defaults |
| `castalia_b.json` | Castalia with hart 0's ISA fully enabled |
| `argus.json` | 18-hart Argus |
| `argus_debug.json` | Argus plus the Debug Module, on the LQFP-100 that bonds JTAG |
| `castalia_bench.json` | Castalia plus the ports that reach no pin, for benches that drive them |
| `fpga_castalia.json` | Castalia plus the a0 ports, for the pass LEDs of an FPGA board |
| `asic_default.json`, `fpga_default.json` | Minimal ASIC / FPGA starting points |
| `sky130_mcu.json` | One-hart chip for the open sky130 process |

Rules that change results:

- A missing key takes the Castalia default; any other chip must pin what differs.
- Keys starting with `_` are comments.
- `chipName` is documentation only; the top entity is always `MCU`.
- At `numHarts` 1, set `orchestrator` and `isa.minimalTiles` false.
- `isa.minimalTiles` builds harts 1..N-1 as rv32iac, plus Zmmul when `isa.tileMul` is on:
  tile code must be built without divide or B
  and no binary may migrate between hart 0 and a tile.
- `peripherals.cqAfeStubs` and `peripherals.qspi` share slot 12; set at most one.
- `peripherals.cqAfeStubs` and `peripherals.pinmux` both claim 0x7C00; set at most one.
- `peripherals.pinmux` (off by default) is for a package that bonds the pmx pads. No public model does;
  a model that does must set it.
- `debug.enable` requires `package.model` `castalia-lqfp100`, the only model bonding JTAG.
- `testPorts.rawDmi` (off by default) adds the Debug Module's own `dmi_*` ports to `MCU`, for simulation.
- `testPorts.a0` (off by default) makes each hart's `a0` a port of `MCU`. Without it the RTL benches read the
  signals `a0` and `a0_<h>` inside `MCU` by external name; a gate-level bench needs the ports.
- `memory.romSize` and `memory.tcmSizePerHart` must match the 8 KiB ROM and SRAM macros;
  RTL asserts fail at elaboration otherwise.
- A `CONFIG=` run leaves `out/` on that chip and writes its resolved config and pad ring to
  `out/config/`; the tracked `config/*.json` follow only the default chip. Rerun
  `make generate` to restore Castalia.

## Extending

- **Knob:** add it to `_CONFIG_SCHEMA` (validator) and `_CONFIG_META` (type, default,
  bounds), read it with `_cfg('<key>', <default>)`, and keep both defaults equal
  (`check_config_defaults_test`).
- **Peripheral:** write its `.rdl` and registry entry ([`tools/rdl`](../../tools/rdl/README.md)),
  declare the `PeripheralTemplate` in `generate.py` followed by `_rdlRegisters('<NAME>', p)`,
  instantiate it with `CreatePeripheral`, and add
  `latex/PeripheralIntroductions/<NAME>-intro-castalia-<date>.tex`.
- **TRM prose:** edit `latex/TRM.template.tex` or the intro files, never `latex/TRM/`.
  Figures are pre-converted PDFs: after editing an SVG run `python3 svg2pdf.py <name>` in
  `latex/figures/` (needs `soffice` and ghostscript).
- **Out-of-tree blocks:** `VESTA_OVERLAY` (or `"overlay"` in the config JSON) names a
  directory mirroring the repo; contract in `python/overlay.py`. With no overlay the
  generation is unchanged.
