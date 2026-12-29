# Building and testing

Bazel builds and tests everything that needs no licensed tool. Run every command from the
repository root. For the continuous integration jobs, see [ci.md](ci.md).

## Setup

`sh tools/get_bazel.sh` puts bazelisk in `tools/bin/bazel`, which runs the version in
`.bazelversion`. Add `tools/bin` to `PATH` to type `bazel` alone. Bazel provides Python, a C/C++
toolchain, GHDL built from source and the exact RISC-V compiler that the mask ROM is pinned to.

The first run downloads about 1 GB and builds GHDL, 10 to 30 minutes in all. Later builds use
the disk cache set in `.bazelrc`, which survives `bazel clean --expunge`.

Hosts with an old glibc are handled without a switch: the linker of the RISC-V compiler is
wrapped when `~/local-glibc` exists, and GHDL links with `-B/usr/bin`. Neither has an effect on a
current system.

## Targets

| Purpose | Command (`tools/bin/bazel ...`) |
|---|---|
| All tests | `test //...` |
| Generate a chip in the sandbox | `build //platform/common:chip_artifacts_castalia`, or another [configuration](../platform/common/README.md#configurations) |
| Generated RTL equals the tracked RTL | `test //platform/...` |
| Boot ROM image | `build //software/bootrom_mp:rom_rcf` |
| Firmware, and its golden tests | `build //software/...`, `test //software/...` |
| All ISA test programs, plain and flashed | `build //verification/isa:all_images` |
| ISA regression in GHDL | `test //verification/opensource_sim:isa_regression` |
| PMP and whole-chip benches | `test //verification/opensource_sim/pmp:pmp //verification/opensource_sim/mcu:mcu_elaborate` |
| Core and peripheral benches | `test //hdl/common/tb:all` |
| Every block synthesizes | `test //hdl/common/synth:synth //toolchains/ghdl:synth_coverage_test` |
| Cycles per instruction against recorded counts | `test //verification/cpi:cpi_default` |
| Python tools and documentation | `test //tools/... //docs/...` |
| `asic_default` elaborates and boots | `test //verification/opensource_sim/asic_default:all` |
| `fpga_default` elaborates on the FPGA cells | `test //verification/opensource_sim/fpga_default:fpga_default_elaborate` |
| Ordered VHDL file list for Vivado | `build //verification/opensource_sim/fpga_default:fpga_default_vivado_files` |
| Castalia and its FPGA top on the same cells | `test //verification/opensource_sim/fpga_castalia:all` |
| TRM as PDF, with the TeX of the host | `build //platform/common/latex/bazel:trm_pdf_local` |

FPGA recipes are in `implementations/fpga/`: `synth/` (Vivado without a board, constraints),
`bringup/` (boot from flash) and one folder per board.

## Commands that write the source tree

`bazel build` and `bazel test` run in a sandbox and never write the source tree. These do, on
purpose:

| Command | Writes |
|---|---|
| `run //:regs` | Everything derived from the register descriptions: the next three rows in order |
| `run //platform/common/python:rdl_vhdl_pkgs` | `hdl/common/regs/vhdl/` |
| `run //platform/common/python:rdl_regs_headers` | `software/include/regs/` |
| `run //:generate` | A chip, below `--out` (default `platform/common/`) |

To update a tracked product such as `hdl/common/MCU.vhd`, use these commands or
`make -C platform/common chip`, never an editor; `test //platform/...` checks the result.

With the default `--out`, `//:generate` writes:

| Path in `platform/common/` | Contents |
|---|---|
| `out/hdl/` | RTL |
| `out/software/include/` | C and assembly headers |
| `out/linker-scripts/` | Linker scripts |
| `out/pnr/` | Pad ring |
| `latex/TRM/` | TRM sources |

## Outside Bazel

- **Licensed flows.** Xcelium, Genus, Innovus, Pegasus, `make verify` and the PSL runs. Copy
  `cdspaths.example.sh` to `cdspaths.sh`, edit it and source it first. These flows are not in
  `//...`; a target that wraps one must have the tags `manual`, `local` and `no-sandbox`.
- **cocotb smoke test.** `./verification/opensource_sim/run_sim.sh --smoke-only`; see
  [opensource_sim](../verification/opensource_sim/README.md).
- **sky130 layout.** See [kits/sky130](../kits/sky130/README.md).
- **TRM as PDF.** It uses the TeX of the host because `bazel_latex` supports only LuaLaTeX and
  lacks packages that the TRM needs.
- **Bench tools** (`tools/debug/`, flash and chip programmers). They talk to boards, and their pip
  dependencies are not pinned.
- **Myshkin generator** (`platform/myshkin/`). It overwrites tracked files in place.
- **Spike for lockstep** (`tools/cosim/build_vesta_ref.sh`). It uses a pinned Spike outside the
  repository.

## Rules for changes

- **Firmware.** Images are locked by `testdata/*_golden.txt`, because git ignores `*.rcf`. Change
  the golden in the same commit as the firmware.
- **Line endings.** Many VHDL files need CRLF. Do not let a tool rewrite them. The
  [hygiene checks](../tools/ci/README.md) cover line endings, VHDL style, `.bazelignore` and
  tracked outputs.
- **New `BUILD.bazel` in `hdl/`.** It hides its files from `//hdl:vhdl_sources`. Export them
  through a filegroup, as `//hdl/common/tb:tb_vhdl_sources` does.
- **Untracked files.** A local `test //...` sees them, CI does not. Before you push a change to a
  `BUILD` file, build in a clean worktree, or run
  `git stash -u && tools/bin/bazel build //... ; git stash pop`.
- **Ignored trees.** `genus/`, `innovus/`, `xcelium/`, `signoff_mp/`, `cpf/`, `std_cells/`,
  `kits/private/` and `private/` are working folders of the licensed flows and are not in git.
  They are large, so never remove an entry from `.bazelignore`. The `BUILD` files in `private/`
  name artifacts that the public tree does not define.
