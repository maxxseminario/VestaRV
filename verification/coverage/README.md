# Coverage

Code and state coverage of Castalia under Xcelium, for the behavioral suite on all five harts. Results are merged for
hart 0 and for the tiles separately. A monitor adds crosses of its own.

| File | Role |
|---|---|
| `run_coverage.sh` | Builds the snapshots, runs a test list and keeps the result of each test |
| `castalia.ccf` | Scope: every `vesta`, the arbiter, the reservation unit and the mutex bank; toggle coverage of the decoders and the arbiter |
| `gen_cov_mon.py` | Writes the monitor and the two top levels |
| `ucis_dump.py`, `merge_cov.py` | Read the databases, merge them and compare the tool with the monitor |
| `compare_verdicts.py` | Compares the run with coverage against the run without |
| `crosses.py` | Prints the crosses |

Xcelium 20.09 comes without `imc`, and an older one cannot read its databases. The scripts read them through the UCIS
library instead and add them up. This equals a union merge because all tests share one snapshot.

## Run

Once per tree, from the repo root:

```sh
tools/bin/bazel build //tools/rdl:all
make -C platform/common generate
python3 tools/cosim/check_gate_files.py --restore
(cd platform/common && python3 python/verify_stage.py)
```

Then run `verification/isa/build_mp_images.sh` with the `NHARTS`, `RCF_DEST`, `GROUPS` and `DEFINES` that the last
command prints, as `platform/common/verify.sh` does.

```sh
verification/coverage/run_coverage.sh build
verification/coverage/run_coverage.sh run cov      # with coverage and monitor
verification/coverage/run_coverage.sh run base     # without, as the reference
verification/coverage/compare_verdicts.py <work>/results/base <work>/results/cov
verification/coverage/run_coverage.sh merge
```

`<work>` is `xcelium/riscv_test/cov_castalia`. Tests that have a verdict are skipped; `FORCE=1` runs them again.
`merge --exclude <name>` leaves a test out. As a negative control, the count of a state that only this test enters must
fall to zero.

`IMG_DIR`, `TESTS_FILE` and `RUN_TAG` run another image set, such as random streams, and `merge --tag cov,<tag>` adds it:

```sh
IMG_DIR=verification/isa/rcf_kf8k TESTS_FILE=list RUN_TAG=rand verification/coverage/run_coverage.sh run cov
verification/coverage/run_coverage.sh merge --tag cov,rand --out merged_rand
```

`SIM_MODELS` and `ROM_ABS` select the ROM model and `rom.rcf`.

## Debug states

A test alone cannot enter debug mode. `run dbg` runs rows of the form `<image> <harness.tcl>` with a debug harness from
`tools/cosim/gate/behavioral_mp/`. A row passes only if the image passes and the harness prints `ALL CHECKS PASSED`
and no `CHECK FAILED`.

```sh
echo "xrv32ua-p-dbgcovmp.rcf dbg_cov.tcl" > dbg_rows.txt
IMG_DIR=$PWD/verification/isa/rcf_kf8 TESTS_FILE=dbg_rows.txt RUN_TAG=dbg \
    verification/coverage/run_coverage.sh run dbg
verification/coverage/run_coverage.sh merge --tag cov,dbg --out merged_dbg
```

Negative controls: `DBGCOV_NC=rsthalt|ebreakm|trap`, and `DBGCOV_NC=entry` on a stage with a wrong debug entry address
(`STAGE=<stage> COV_WORK=<dir>`).

## Results

Measured 2026-12-05 on 194 tests and one debug row:

| `cpu_state` | Hart 0 | Harts 1 to 4 |
|---|---|---|
| Reachable states | 23 of 23 | 21 of 21 |
| Transitions, of 118 | 56 | 49 |

One model serves both hart classes, so the totals include arms that the generics of a tile make unreachable. Classify a
state or transition that no test reached before you call it a gap. These transitions can happen and are untested:

- a halt at the check point of an atomic or a divide, in `IRQ_REST` or in `SLEEPING` (to `DBG_SV`);
- a second interrupt at `iret` (`IRQ_REST` to `IRQ_SV`);
- `SLEEPING` to `MTRAP_SV` on hart 0, and `IRQ_REST` to `SLEEPING` on a tile;
- `IRQ_REST` to `MTRAP_SV`, which needs a handler that leaves legacy delivery before `iret`.

The hold in `SLEEPING` on a tile is never sampled, because the clock of a sleeping tile is gated.

**Two tests always fail here.** `riscv_tb` selects two pin loopbacks by image name, and this runner gives every image the
same name. `rv32uscar-p-UARTov` times out and `rv32ui-p-wgpio` fails; their coverage still counts.
