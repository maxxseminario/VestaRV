# PSL properties: status

**Nothing here is proven.** No formal engine has run on this RTL. The PSL properties are checked as assertions in
simulation, so a pass means that no property fired on the stimulus of its bench. Engines, proof scripts and
equivalence checking: [`formal_lec.md`](formal_lec.md).

The Xcelium numbers are from 2026-11-28 and the GHDL mutation numbers from 2026-11-04. They describe the RTL of
those dates. No property fired on unmodified RTL and no RTL defect was found.

## Property sets

| Set | Bench | Properties | Witnesses reached |
|---|---|---|---|
| `fabric_props.psl` | `hdl/common/tb/arb_lat_tb.vhd`, 4 masters, boundary delay 0, 1 and 2 | 12 | 13 of 13 |
| `fabric_formal_props.psl` | `fabric_formal_tb.vhd`, directed, 4, 5 and 7 masters | 6 | 8 of 8 |
| `pmp_grant_props.psl` | `pmp_formal_tb.vhd`, `pmp_unit` with 16 and 8 entries | 16 | 16 of 16 |
| `core_pmp_props.psl` | Whole chip running `rv32ua-p-pmpfq`, 4 harts with PMP | 2 | 3 of 3, on hart 0 |
| `core_commit_witness.psl` | Bare core with the optional extensions on, 13 images | | 21 of 21 permission rows |

The chip has 7 masters on the fabric: five harts and two others (`NUM_MASTERS` in `MCU.vhd`).

**Vacuity.** A property whose trigger never occurs also passes. The Xcelium runs print `assertion -summary`
through `assert_summary.tcl`; a property with 0 finishes and 0 failures was never checked. In addition, each set
has a witness file of `assert never` triggers, all of which must fire.

## Mutants

Each mutant is an edit in a scratch copy, never in `hdl/`.

- 33 of the 34 fabric and PMP properties have been seen to fail on a mutant. The other one is the tautology
  listed under [Open points](#open-points).
- With `mis_d_fault` alone driving `d_fault` in `vesta.vhd`, `P_D5_DATA_DENY_NO_TXN` fires and the test fails.
- Each of the 21 permission rows in `vesta.vhd` was deleted in turn, and the assertion named the right state each
  time. Dropping `FPU_DONE` from the hold of `instr_curr` was caught too.
- `P_NOREGRANT_M*` uses the inclusive `until_`. With `until` it was vacuous at delay 0 and missed a second grant in
  the cycle after `done`.

## Open points

- **`P_RESV_GATED_IS_QUIET` checks nothing**: its body is true for every input. Delete or rewrite it;
  `P_RESV_FAILED_SC_NO_WRITE` already states the intent and has been seen to fail on a mutant.
- The core-level PMP claim rests on one denied data access and one denied fetch, both on hart 0. The test does not
  run on harts 1 to 3, so the properties are vacuous there.
- The TOR corner of the PMP is covered by one or two vectors.
- `P_NOREGRANT_*` needs `req` to be held until `done`. The tiles do this, but no check enforces it.
- `P_LOCK_ATOMIC` is checked on the arbiter alone, without the registered tile boundary.
- `P_NO_META_*` can only be checked in simulation: a two-valued engine has no `X`.
- No property states that a requesting master is granted in the end, or that a lock is released.
- The permission rows were simulated on one core only.

## Run

Under GHDL, without licences:

```sh
tools/bin/bazel test //verification/formal:psl_props //verification/formal:psl_witness
tools/bin/bazel test //verification/formal:psl_props_castalia      # 5 and 7 masters
tools/bin/bazel build //toolchains/ghdl:ghdl //verification/isa:os_rv32{ui,um,ua,uzf}_rcfs     # for the two scripts below
verification/formal/run_mutation.py --work <dir> --ns 4,5,7
verification/formal/run_core_commit.py --work <dir> --images bazel-bin/verification/isa/os --stage all --irq
```

- `run_mutation.py` prints `KILL` for the three `q_*` rows because they require nothing. Read their fire counts.
- The images of `run_core_commit.py` are the `os_` builds of rv32uzf `fadd fdiv fmadd`, rv32ua `amoadd_w lrsc
  extzcmp extzcmt extzicboz shcmp shcmt`, rv32um `div` and rv32ui `lw sw`. `--irq` is needed to reach the two
  interrupt states.

Under Xcelium, from this folder; `MODE=witness` runs the witnesses:

```sh
MODE=props ./run_fabric_props.sh          # DELAYS="0 1 2"
MODE=props ./run_pmp_props.sh
MODE=props ./run_fabric_formal.sh         # 4 masters
CHIP=verify_castaliapmp TEST=rv32ua-p-pmpfq MODE=props ./run_core_pmp_props.sh
```

The last one needs a staged configuration first: Castalia with `numHarts` 4 and `trapCsr`, `umode` and `pmp` on.

1. Restore the runners with `python3 tools/cosim/check_gate_files.py --restore`.
2. In `platform/common`, run `make generate CONFIG=<file>` and `python3 python/verify_stage.py`.
3. Build the images with the printed settings (`verification/isa/build_mp_images.sh 4 <dir> rv32ua`).
4. Write `wrappers/tb_rv32ua_p_pmpfq.vhd` in the stage as `xrun_parallel.sh` does.
