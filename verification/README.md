# Verification

Test images, models, coverage and property checks for VestaRV. Run from the repo root:

```sh
sh tools/get_bazel.sh
tools/bin/bazel test -- //verification/... -//verification/opensource_sim/...
tools/bin/bazel test //verification/opensource_sim:isa_regression     # all ISA suites on the RTL, under GHDL
```

| Directory | Contents |
|---|---|
| [`isa/`](isa/README.md) | Instruction, peripheral and boot tests |
| [`opensource_sim/`](opensource_sim/README.md) | GHDL simulation of the core and the chips |
| [`npu/`](npu/README.md) | Bit-exact Python model of the NPU datapath |
| [`cpi/`](cpi/README.md) | Cycles per instruction, the source of the CPI tables in the TRM |
| [`perf_mp/`](perf_mp/README.md) | Performance measurements on Castalia with all harts running |
| [`coverage/`](coverage/README.md) | Code and state coverage under Xcelium |
| `formal/` | PSL properties of the fabric, the PMP and the core: [status](formal/formal_status.md), [formal engines](formal/formal_lec.md) |
| [`riscof/`](riscof/README.md) | RISC-V architecture tests |
| [`gate_xmon/`](gate_xmon/README.md) | X detector for gate-level simulation |
| [`myshkin_errata/`](myshkin_errata/README.md) | Reproduction of the Myshkin errata |
| `env/` | riscv-tests environment; Bazel targets `//verification:env_headers` and `:env_p_linker_scripts` |
| `benchmarks/`, `mt/` | riscv-tests benchmarks and multi-threaded kernels |

`benchmarks/` and `mt/` build outside Bazel, with a host `riscv-none-elf-gcc`
([`tools/build/`](../tools/build/README.md)): `make -C verification/benchmarks`, `make -C verification/mt`.

## Conventions

- A test ends with `a0 = 0xCAFEBABE` for a pass or `0xDEADBEEF` for a fail (`RVTEST_PASS` and `RVTEST_FAIL` in
  `env/p/riscv_test.h`). A hang is a fail.
- To add an ISA test, put the source in `isa/tests/<suite>/`. For a new suite, also change `isa/BUILD.bazel` and
  `isa/Makefile`. Build it with `tools/bin/bazel build //verification/isa:<suite>_rcfs`.
