# Open-source simulation

Simulates the `vesta` core and the chips under GHDL, without licences. Run from the repo root:

```sh
sh tools/get_bazel.sh
tools/bin/bazel test //verification/opensource_sim:isa_regression
```

| Target | Runs |
|---|---|
| `//verification/opensource_sim:isa_regression` | All ISA suites; the CI gate |
| `//verification/opensource_sim:isa_<suite>` | One suite: `rv32ui`, `rv32um`, `rv32ua`, `rv32uc`, `rv32uzba`, `rv32uzbb`, `rv32uzbc`, `rv32uzbs`, `rv32uzf` |
| `//verification/opensource_sim/isa:rv32ui-p-add` | One test |
| `//verification/opensource_sim/isa:source_list_sync_test` | The source lists of `run_isa.sh` and `kits/sky130/` agree |
| `//verification/opensource_sim/fpga_default:all`, `fpga_castalia:all`, `sky130_mcu:all` | Chips with the FPGA or sky130 cells |

The images come from [`verification/isa/`](../isa/README.md). A test writes `0xCAFEBABE` to `a0` for a pass
and `0xDEADBEEF` for a fail. Tests that a bare core cannot run are listed with a reason in the `SKIP` table of
`isa/run_isa.sh`. A new failure goes there with a reason or is fixed; it is never dropped.

## Without Bazel

```sh
./verification/opensource_sim/setup_env.sh && source verification/opensource_sim/env.sh
./verification/opensource_sim/run_sim.sh                     # or --smoke-only, --isa-only
gtkwave kits/sky130/sim/vesta_smoke.vcd         # waveform of the smoke test
```

The smoke test runs three instructions with cocotb
([`test_vesta_smoke.py`](../../kits/sky130/sim/test_vesta_smoke.py)). `setup_env.sh` installs GHDL, gcc, make, cocotb and
the RISC-V compiler (x86-64 and aarch64; elsewhere put one on `PATH`). It needs GHDL 5 or newer: Debian trixie, Ubuntu
24.04, or a container:

```sh
podman run --rm -it -v "$PWD":/work -w /work debian:trixie-slim bash -c '
  apt-get update && apt-get install -y ghdl gcc make python3-venv python3-pip curl xz-utils git &&
  ./verification/opensource_sim/setup_env.sh && source verification/opensource_sim/env.sh && ./verification/opensource_sim/run_sim.sh'
```

To repeat one test after `run_isa.sh`; exit code 0 is a pass:

```sh
cd verification/opensource_sim/isa
ghdl -r --std=08 -fsynopsys --workdir=work vesta_isa_tb \
    -gTEST_FILE=../../isa/build/rv32ui/xxxxxxrv32ui-p-add.rcf
```

Images built with `make -C verification/isa` need the `CORE_ENABLE_DEFS` of `run_isa.sh` and an empty
`verification/isa/build/`, because make does not notice changed flags.
