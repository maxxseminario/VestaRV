# Coverage collection, Castalia multi-hart

Xcelium code and FSM coverage over the behavioral suite at the shipped configuration
(five harts), merged per hart class, plus hand-defined crosses from a monitor.

| File | Job |
|---|---|
| `run_coverage.sh` | compile once, elaborate two snapshots, run a test list, keep per-test results |
| `castalia.ccf` | coverage scope: every `vesta` subtree, the arbiter, the reservation unit, the mutex bank; toggle on `maindec`, `c_dec`, `mp_arbiter` |
| `gen_cov_mon.py` | writes the monitor and the two tops, taking the enum literals from the RTL |
| `ucis_dump.py` | reads one `.ucd` through `libucis.so` with ctypes |
| `merge_cov.py` | merges by summation, reports per class, compares the tool against the monitor |
| `compare_verdicts.py` | instrumented run against the uninstrumented reference |
| `crosses.py` | prints the crosses from a merged JSON |

## Why there is no IMC here

Xcelium 20.09 ships `imc` only with vManager, and an older IMC (IUS 15.2) rejects a 20.09
database with `serialization exception`. 20.09 does install the UCIS read API, so the per-test
databases are read through it and merged by key. All tests share one snapshot, hence one
model, which is the condition that makes a sum equal to an IMC union merge.

## Prerequisites, once per tree

```sh
tools/bin/bazel build //tools/rdl:all          # the wheels make generate needs; in a worktree, link tools/bin/bazel first
make -C platform/common generate
python3 tools/cosim/check_gate_files.py --restore
python3 platform/common/python/verify_stage.py  # run from platform/common
# then verification/isa/build_mp_images.sh with the printed NHARTS, RCF_DEST, GROUPS and
# DEFINES, exactly as platform/common/verify.sh does it
```

## Run

```sh
verification/coverage/run_coverage.sh build
verification/coverage/run_coverage.sh run cov     # coverage + monitor
verification/coverage/run_coverage.sh run base    # uninstrumented reference
verification/coverage/compare_verdicts.py <work>/results/base <work>/results/cov
verification/coverage/run_coverage.sh merge
```

`<work>` is `xcelium/riscv_test/cov_castalia`. A rerun skips tests that have a verdict file;
`FORCE=1` reruns them. A test can be left out of a merge with `merge --exclude name`, which
is the negative control: the state only that test enters must fall to zero.

Random streams go through the same runner with a different image directory and result tag:

```sh
IMG_DIR=verification/isa/rcf_kf8k TESTS_FILE=list RUN_TAG=rand \
    verification/coverage/run_coverage.sh run cov
verification/coverage/run_coverage.sh merge --tag cov,rand --out merged_rand
```

The v1.3.0 streams (`k3*`) run on hart 0 only. The K6 streams (`k6l*` legacy delivery, `k6s*`
mtvec delivery; `tools/randgen/mp.py`) run on every hart under a timer storm with cross-hart
IPIs, shared-window and contended AMO/LR-SC traffic, and check interrupt transparency
themselves. In a worktree, `SIM_MODELS` and `ROM_ABS` point the runner at a ROM model and
`rom.rcf` built in that tree instead of `~/vestarv`'s.

## Current numbers (2026-12-05)

Catalog (194 rows) plus the `dbgcovmp` harness row, `merge --tag cov,dbg`, 195 databases, 0 shape
mismatches. Reachable = 41 minus the config-dead states (orch 18, tile 20). The run still had the state
INITIALIZE, which no core ever entered; it has since been removed, and its one transition is counted below.

| `cpu_state` | hart 0 (orch) | harts 1-4 (tile) |
|---|---|---|
| reachable states reached | 23 / 23 | 21 / 21 |
| transitions reached (of 118), catalog alone -> with the harness row | 46 -> 56 | 41 -> 49 |

Unreached transitions outside the config-dead set (12 per class): INITIALIZE -> EXECUTE and
EXECUTE -> IRQ_REST are dead by construction; a halt landing on an atomic's (or divide's) one-cycle
check point, on IRQ_REST or on SLEEPING (`* -> DBG_SV`), a second interrupt at iret (IRQ_REST -> IRQ_SV),
hart 0 SLEEPING -> MTRAP_SV and tile IRQ_REST -> SLEEPING are reachable but untested; IRQ_REST -> MTRAP_SV
needs an ISR that leaves legacy delivery before iret; the tile SLEEPING hold is never sampled because a
sleeping tile's clk_cpu is gated.

## Harness rows (debug states)

No catalog row can reach the debug states: entering debug mode needs a debugger. `run dbg` runs
rows of the form `<image> <harness.tcl>` against a third snapshot, `cov_dbg`: the same `cov_top`
and coverage model elaborated with `-ACCESS +rwc`, so a `tools/cosim/gate/behavioral_mp/dbg_*.tcl`
harness can force the DMI port, shared-RAM cells and pads. Each harness and the libraries it sources
are copied into the run directory re-rooted under `uut` (`:dut:` becomes `:uut:dut:`), and `exit` is
wrapped so the monitor still dumps. A harness row passes only on `TEST PASSED` plus the harness's own
`ALL CHECKS PASSED` with no `CHECK FAILED`. Coverage keys are hierarchical paths, so the two snapshots
merge by key:

```sh
echo "xrv32ua-p-dbgcovmp.rcf dbg_cov.tcl" > dbg_rows.txt
IMG_DIR=$PWD/verification/isa/rcf_kf8 TESTS_FILE=dbg_rows.txt RUN_TAG=dbg \
    verification/coverage/run_coverage.sh run dbg
verification/coverage/run_coverage.sh merge --tag cov,dbg --out merged_dbg
```

`dbgcovmp` + `dbg_cov.tcl` drives DBG_SV, DBG_JUMP and DBG_RET on hart 0 and tiles 1 and 2, and
TRAP_STATE on hart 0 (see the image header). Its negative controls are `DBGCOV_NC=rsthalt|ebreakm|trap`
(a force in the harness) and `DBGCOV_NC=entry` against a mutant stage whose hart 0 and tile 1 carry the
0xBE00 entry default: `STAGE=<mutant stage> COV_WORK=<scratch>` runs the same script on it.

## Tests the runner cannot pass

`riscv_tb` keys two pin fixtures on the IMAGE NAME (`contains_uart`, `contains_wgpio` on
`ram_file_name`): the UART pin short for `*UART*` and the GPIO4/5 loopback for `*wgpio*`. This
runner presents every image under the one fixed link name the shared snapshot needs, so
`rv32uscar-p-UARTov` times out and `rv32ui-p-wgpio` fails here by construction, not by RTL.
Their verdicts are expected noise in a `run cov`; their partial coverage still merges.

## Reading the numbers

The denominators come from the elaborated model, and one model serves both hart classes: a
tile's FSM and block counts include arms its generics make unreachable. A state the tool
lists and no test reaches therefore needs classifying before it means anything.
