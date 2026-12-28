# Chip generator

`python/generate.py` generates a VestaRV chip from one JSON configuration: memory map, pinout, RTL, headers, linker
scripts and the reference manual (TRM). It builds Castalia (5 harts), Argus (18 harts) and the smaller FPGA and ASIC
chips. The register maps come from SystemRDL ([`tools/rdl/`](../../tools/rdl/README.md)). The generator never writes the
tracked RTL in `hdl/common/`; tests compare the two.

## Use

From the repo root:

```sh
sh tools/get_bazel.sh
tools/bin/bazel run   //:generate -- --config platform/common/config/<cfg>.json --out <dir>
tools/bin/bazel run   //:regs                                    # register descriptions first, then the generator
tools/bin/bazel build //platform/common:chip_artifacts_castalia  # in the sandbox
tools/bin/bazel test  //platform/...
```

`--out` defaults to this folder. The configuration can also come from `CONFIG=` (Make) or `CHIP_CONFIG`
(environment); two different files are an error.

With Make, from this folder (`make help` lists everything):

| Command | Action |
|---|---|
| `make generate [CONFIG=config/<cfg>.json]` | Generate in place |
| `make chip` | The same, plus the TRM as PDF |
| `make show` | Print the resolved configuration and the pad ring |
| `make publish`, `make check-publish` | Copy the TRM to `implementations/asic/castalia/docs/`, or check that it is current |
| `make verify [CONFIG=...] [SUITE=full]` | Run the generated RTL under Xcelium: the smoke suite, or the tape-out regression |
| `make verify-lps [LPS_MODE=monitor\|plain\|nolps\|block]` | Power-gate bench with the CPF: gates tiles 1 and 4, checks the clamps, starts them again |
| `make iso-clamp-pertile` | Checks the isolation clamps of the per-tile overlay configurations; needs `private/analog/` |

`verify` and `verify-lps` need Cadence licences and a host `riscv-none-elf-` toolchain. Only `verify` shows that a
configuration boots, and only `verify-lps` tests the power intent.

## Output

| Path | Contents |
|---|---|
| `out/hdl/` | `MCU.vhd`, `MemoryMap.vhd`, `pin_functions.vhd` |
| `out/software/include/` | `MemoryMap.h`, `periph.S` |
| `out/linker-scripts/` | `memory.x`, `periph.x`, ROM and RAM sizes |
| `out/pnr/chip_top_padring.tcl` | Pad ring for Innovus |
| `out/web/` | Chip data for other tools |
| `config/` | `MemoryMap.json`, `ChipConfig.resolved.json`, `PadRing.json` of the default chip |
| `latex/TRM/` | LaTeX project of the TRM |

Each configuration has a `chip_artifacts_<cfg>` target, and `//platform/common:castalia_*` selects single files.
`//platform/common/latex/bazel:trm_pdf_local` builds the PDF with the TeX of the host.

A run with `CONFIG=` leaves `out/` on that chip and writes its resolved files to `out/config/`. Run `make generate` to
return to Castalia.

## Configurations

| File in `config/` | Chip |
|---|---|
| `castalia.json` | The tape-out chip; equal to the built-in defaults |
| `castalia_b.json` | Castalia with every ISA extension on hart 0 |
| `castalia_bench.json` | Castalia plus ports that reach no pin, for benches |
| `argus.json`, `argus_debug.json` | Argus; the second one has the debug module and the LQFP-100 that bonds JTAG |
| `fpga_default.json`, `asic_default.json` | Minimal starting points |
| `fpga_castalia.json` | Castalia plus the `a0` ports for the pass LEDs |
| `sky130_mcu.json` | One hart for the open sky130 process |

The knobs are defined in `_CONFIG_SCHEMA` in `generate.py`. An unknown key or a value out of range is an error.

- A missing key takes the Castalia value, so another chip must set everything that differs. Keys that start with `_`
  are comments.
- `chipName` is documentation only; the top entity is always `MCU`.
- With `numHarts` 1, set `orchestrator` and `isa.minimalTiles` to false.
- `isa.minimalTiles` builds harts 1 and up as rv32iac, plus Zmmul with `isa.tileMul`. Build tile code without divide
  and B, and never move a binary between hart 0 and a tile.
- `peripherals.cqAfeStubs` cannot be combined with `peripherals.qspi` (slot 12) or `peripherals.pinmux` (0x7C00).
- `peripherals.pinmux` is for a package that bonds the pmx pads. No public package model does.
- `debug.enable` needs `package.model` `castalia-lqfp100`, the only one that bonds JTAG.
- `testPorts.rawDmi` adds the `dmi_*` ports of the debug module to `MCU`, for simulation.
- `testPorts.a0` makes `a0` of each hart a port. RTL benches can read the signals by external name; a gate-level bench
  needs the ports.
- `memory.romSize` and `memory.tcmSizePerHart` must match the 8 KiB ROM and SRAM macros, or elaboration fails.

## Gates

In `//platform/common` unless noted:

| Test | Checks |
|---|---|
| `check_*_vhd_test` | The generated VHDL equals the tracked files in `hdl/common/` and `hdl/castalia/` |
| `check_intro_names_test` | Every register and field named in the TRM introductions exists |
| `generation_determinism_test` | Two runs give identical bytes |
| `argus_generation_test`, `argus_debug_generation_test`, `trm_latex_tree_test` | Argus generates; the TRM tree is complete |
| `python:check_config_defaults_test` | Each default in the schema equals the one in the code |
| `latex/bazel:check_publish_test` | The published TRM is current; fails until `make publish` |

## Extending

- **Knob:** add it to `_CONFIG_SCHEMA` and `_CONFIG_META` and read it with `_cfg('<key>', <default>)`, with the same
  default in both.
- **Peripheral:** write its `.rdl` and registry entry ([`tools/rdl/`](../../tools/rdl/README.md)), declare the
  `PeripheralTemplate` followed by `_rdlRegisters('<NAME>', p)`, instantiate it with `CreatePeripheral`, and add
  `latex/PeripheralIntroductions/<NAME>-intro-castalia-<date>.tex`.
- **TRM text:** edit `latex/TRM.template.tex` or the introductions, never `latex/TRM/`. After a change to an SVG, run
  `python3 svg2pdf.py <name>` in `latex/figures/` (needs `soffice` and Ghostscript).
- **Blocks outside the repo:** `VESTA_OVERLAY`, or `"overlay"` in the configuration, names a folder that mirrors the
  repo. The contract is in `python/overlay.py`.
