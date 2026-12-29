# ISA test images

Instruction tests derived from riscv-tests, plus peripheral, boot and SPI-flash suites, built into images for the VHDL
testbenches. Each test checks itself and writes `a0`: `0xCAFEBABE` for a pass, `0xDEADBEEF` for a fail.

## Bazel

```sh
sh tools/get_bazel.sh                                 # from the repo root
tools/bin/bazel build //verification/isa:all_images
```

| Target in `//verification/isa` | Contents |
|---|---|
| `:all_images` | Every image, with and without flash headers |
| `:ci_images`, `:ci_rcfs` | The set that `./build_mp_images.sh 4 rcf_ci` stages |
| `:<suite>_rcfs`, `:<suite>_flashed` | One suite for 4 harts without the optional extensions: `rv32ui`, `rv32um`, `rv32ua`, `rv32uc`, `rv32uzba`, `rv32uzbb`, `rv32uzbc`, `rv32uzbs`, `rv32uzf` |
| `:os_<suite>_rcfs`, `:os_<suite>_flashed` | The same suites with the `CORE_ENABLE_*` flags of the open-source simulation |
| `:n5_crosscheck` | The tests that depend on the hart count, for 5 harts |
| `:image_contract_test` | Test: image size, flash header, execute word and name length |
| `:scalar_macros`, `:npu_data` | Files for [`../npu/`](../npu/README.md) |

The simulation targets are in [`verification/opensource_sim/`](../opensource_sim/README.md).

## Make

Needs a host `riscv-none-elf-gcc` ([`tools/build/`](../../tools/build/README.md)). Run from this folder.

| Command | Effect |
|---|---|
| `make <suite>` | Builds into `build/<suite>/` and copies the `.rcf` files to `rcf/` |
| `make list-suites`, `make list-tests-<suite>` | Lists suites or tests |
| `make collect-all-rcf` | Copies every built `.rcf` to `rcf/` again |
| `make clean-<suite>` | Removes `build/<suite>/` |
| `make clean-all` | Removes `build/` and `rcf/` |

**Make rebuilds an image only when its `.S` file changes.** After a change of a `-DCORE_ENABLE_*` flag or a shared
header, run `rm -rf build/` first. Bazel does not need this.

An `.rcf` file holds one 32-bit binary word per line. The names have a fixed length, filled on the left with `x`, so
that VHDL can iterate over them.

## Layout

| Path | Contents |
|---|---|
| `tests/<suite>/` | Assembly sources |
| `macros/` | Test macros |
| `rcf/` | Collected images |
| `../env/p/` | Environment and linker scripts |

`tests/rv32si`, `rv32uf`, `rv32ud`, `hypervisor` and `rv64*`, and `pmp` and `vec-*` in `../benchmarks/`, are unchanged
copies from [riscv-tests](https://github.com/riscv-software-src/riscv-tests). No VestaRV regression runs them; do not
add them to a test list.
