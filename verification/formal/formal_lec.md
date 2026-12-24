# formal_lec -- report, 2026-11-04

Filed in the worktree. The agent isolation guard refused the brief's path,
`~/work/chip_docs/castalia/next_steps_2026-11/formal_lec.md`. Copy it there.

## Result

**No formal engine ran. Zero claims about this RTL are proven.** Everything below
marked "simulation" is simulation, however exhaustive it sounds.

| Claim | Status |
|---|---|
| Any property of mp_arbiter, mutex_bank, resv_unit, pmp_unit, or the core | **NOT PROVEN by any engine** |
| Any RTL-to-netlist equivalence, any block | **NOT PROVEN.** Conformal absent |
| `P_RESV_GATED_IS_QUIET` is a tautology | Exhaustive: 512/512 assignments of its body hold. A fact about the property text, not the RTL |
| F4b `FPU_DONE` clause reached and able to fire (K7 deferral 1) | Simulation: 4/4 witnesses, mutant fires. Knobs-on bare core |
| S3 PERM assertions (K7 deferral 2) | Simulation: 21/23 rows witnessed and row-deletion killed; 2 INITIALIZE rows unreached (SN-1), since removed with that state |
| 13 non-mutant-proven S4 properties | Simulation: 12 now seen failing; 1 cannot fail (tautology) |
| Fabric contracts at N=5 and N=7 | Simulation: clean, witnesses complete, all mutants killed |
| 11 fabric monitors, 6 PMP checks on random traffic | Simulation: zero violations, 2 seeds. Unvisited states unknown |
| Jasper Tcl, LEC `run` path | **UNEXECUTED.** Never parsed by the tools |

Blockers: JasperGold and Conformal are not installable from this host. The
open-source engine was blocked by the session's permission layer (see Step 3).

Finding the task did not ask for: **the fabric is N=7, not 5.** `hdl/common/MCU.vhd`
instantiates `mp_arbiter` and `resv_unit` with `N => 7, MW => 3` (5 harts plus the
non-hart masters, DMA0 among them). All fabric work ran at both 5 and 7.

## Step 1 -- install media

Searched `/`, `/opt`, `/mnt/poseidon`, `/mnt/aegean`, `/mnt/schmitz`, tarballs over
200 MB. `/mnt/aegean/install_files` is root-only and was not read.

- **Conformal: none anywhere.** Only docs and `CONFRML*` patch metadata inside Genus.
- **Jasper: one tree the July survey missed**, `/mnt/poseidon/cadence/INCISIV152/tools.lnx86/jasper`,
  780 MB, banner `2016.03-internal-20160307`. Run in place, nothing copied. It starts
  and reaches licensing, then fails: it requests `jasper_fpv`, `jaspercore`,
  `jaspergold`, `jasper_fpv_opt`, each error -5. The server has none of those names.
  It retries forever; the run was stopped by timeout, with no proof attempted.
- **IFV 15.20** (same tree) compiles and elaborates, then
  `formalbuild: *F,NSLICN: Unable to check out license for Incisive_Formal_Verifier`.
  Absent from all 291 server features.

Neither was pushed further. Running a prove through another app's licence was not tried.

**jasper_install.md section 1/2 is wrong on one point.** "An older one is fine" is
false: a 2016 build asks for feature names the server does not carry. Proposed text:
"Take a release that checks out `jasper_papp` and siblings. Builds from the 2016 era
request `jasper_fpv`/`jaspercore`, which this server does not issue. The first
release that uses the current names is not known here; confirm with Cadence."

**The owner must download** (Cadence account, not touched here):
- JasperGold Apps, 2025.x, ISR at or below 2025.06, lnx86. Licences: 11 `jasper_*`, 40 seats, to 30-sep-2027.
- Conformal LEC (CONFRML), at or below 25.1, lnx86, and at or above 19.10-p100 (the Genus dofile's `analyze_results` gate). Licences: 6 `Conformal_*` at 25.1, 40 seats, to 30-sep-2027. Which feature `-xl` takes was not determined.
- Each server feature also has an expired 30-sep-2025 row of 30 seats; harmless.

## Step 2 -- what simulation closed

GHDL 6.0 via the repo path, no licences. Every mutant lives in a scratch copy, so
`hdl/` was never edited: `git diff --stat -- hdl/` is empty.

**Clean controls, N=4/5/7, depths 0/1/2:** 0 property fires, bench passes on 18/18.
Witnesses 16/16, 19/19, 25/25; directed bench 8/8; PMP 16/16.

**The 13.**

| Property | Mutant | Result |
|---|---|---|
| P_ARB_SEN_UNDER_GRANT | no `gnt(winner)` in IDLE | fails, N=4/5/7 x d0-2 |
| P_NOREGRANT_M3 (and M4, M6) | mask off for last master | fails at d1, d2; **silent at d0**, all N |
| P_RESV_SUPPRESS_ONLY | dead SC gates to "0001" | fails, 9/9 |
| P_RESV_GATED_IS_QUIET | never-gate, always-zero, inverted | **cannot fail**: silent on all 3 |
| P_OFF_PERMISSIVE_F, _D | false leg returns '0' | fails, 25 each |
| P_MMODE_NOMATCH_FETCH, _DATA | no-match returns '0' | fails, 3 each |
| P_TOR_IN_GRANTS | `a >= lo` to `a > lo` | fails, 1 |
| P_NO_META_F16, D16, F8, D8 | grant driven 'X', per port and size | fails, 25 each |

S4 count moves from 21 of 34 to **33 of 34 seen failing**. The d0 gap for the last
master is closed by the harness below, which kills the same mutant with lone-master
phases. P_NO_META_* can only ever be simulation: a two-valued engine has no 'X'.

**F4b.** W_F4B_ENTERED, _COMMIT, _MULTI, _FMA all fire. Dropping `FPU_DONE` from the
`instr_curr` hold mux in `vesta.vhd` fires F4 assertion (3) on rv32uzf-p-fadd.

**S3 PERM.** 13 images, knobs-on core. 25/27 witnesses, 0 design-assertion fires,
13/13 pass. Each of 21 reached rows, deleted, fires S3 PERM naming that state. Silent:
W_RD_INITIALIZE, W_ST_INITIALIZE (SN-1; the state no longer exists). IRQ_SV and IRQ_REST need the runner's `--irq`
bench, a scratch copy with one interrupt and an `iret` at IVT slot 0; without it
22/27. Rows are parsed from `vesta.vhd`, and the runner refuses a row with no witness.

Scope: one core, so hart-count independent. Rows behind Zfinx, Zcmp, Zcmt and Zicboz
are unreachable on rv32iac silicon; this exercised a knobs-on build, not the tile.

**Predictions** (pinned in this file before the first mutant ran): 1, 3, 4, 5-12, 13,
14, 16 hit. **Two misses.** 2: predicted the last-master mutant would escape; it
escapes only at d0. 15: predicted IRQ rows unreachable; true only as tied off.

## Step 3 -- open targets at 5 masters

**Nothing proven.** The repo's Bazel/GHDL path has no prover: GHDL's PSL is
run-time only. No solver exists on the host (no yosys, z3, sat solvers; python
3.6 has no numpy or z3). The prebuilt OSS CAD Suite was downloaded
(`oss-cad-suite-linux-x64-20261103.tgz`, sha256
`f991f2b5a8204028100cf3ad2d14d97c005ce14b903b50edf71399da99b417ed`) but the
session's permission layer refused unpacking and running it as external code. It
was deleted, and micromamba or pip were not tried, being the same act by another
route. A hand-written checker was rejected: an unqualified engine would blur the
distinction this report exists to keep.

What exists instead: `fv/fabric_fv.vhd` and `fv/pmp_fv.vhd`, proof-ready harnesses in
plain VHDL, run today on constrained-random traffic. **Simulation.**

- Fabric: 11 monitors incl. lock atomicity over arbitrary interleavings, the release
  valve, bounded service, LR/SC atomicity against any writer, mutex return-old.
  N=5 and 7, 2 seeds, 200k cycles: 0 violations, 0 environment breaks, 8/8 coverage
  events (about 5,600 valve events and 310-370 committed SCs per run).
- pmp_unit against an independently written range-based reference: 2 x 100k vectors, 0 violations.
- Mutants: 11 of 11 fabric (each at N=5 and 7) and 7 of 7 PMP killed.

Running it caught two harness defects, which is why it was done. The first
environment contract treated stale-high req as held, over-constraining a proof; 3,987
breaks exposed it. The first clean run was also weak: two mutants escaped, as the
saturated bus hid lone-master shapes and the starvation monitor barely counted. Both
were fixed and the campaign re-run; numbers above are the final run.

The harness also states the assumption these properties need: req held through done.
Without it P_NOREGRANT is false, since a master dropping req in its done cycle reads
as an observed-low release. Real tiles comply, but no check enforces it.

## Step 4 -- day-one preparation (UNEXECUTED)

`fv/fabric_fv.tcl`, `fv/pmp_fv.tcl`, `fv/core_commit.tcl`. The K7 3a entry conditions
are mapped: (a) P_F4B, (b) P_S3_*, (c) viol bits. `analyze`, `elaborate`, `clock` and
`reset` syntax was checked against the 2016 Tcl help only, which corrected one switch
to `-vhdl08`; 2025 may differ. `core_commit.tcl` is a plan in Tcl: whole-core
elaboration has never been tried. Run covers before proofs, and force one
counterexample first.

**F12 LEC review.** `genus/common/fv/run_lec.sh` cannot produce a verdict:

1. Genus's dofile ends `vpxmode` / `exit -f`; F12's epilogue lands after the exit and never runs.
2. The verdict greps `Compare results: EQUIVALENT`, which nothing in the dofile prints. Every run would read NOT PROVEN. It fails safe, but it can never pass.
3. Block list stops at `hart_tile|orch_tile|MCU_PENTA`: no `hart_tile_pt`, `MCU_PENTA_pt`, `MCU_PENTA_pt_b`; black-box line names `hart_tile`, the chip has `hart_tile_pt`.
4. `analyze_results` keeps the untagged log name.

`fv/run_lec.sh` is the proposed replacement. Its `run` path is **unexecuted**; it takes
the verdict from `get_compare_points` before `vpxmode`, and zero compared points is
not a pass. Its `check` mode **was** run, read-only:

| block | preflight | dofile stage, generated |
|---|---|---|
| hart_tile_pt | READY, **but wrong tile** | out.t6dftfix4, Sep 13 |
| orch_tile | **BLOCKED**, 20/24 inputs gone | out.t3_20260913, Sep 13 |
| hart_tile | **BLOCKED**, 18/22 inputs gone | out.t3_20260913, Sep 13 |
| MCU_PENTA_pt | READY | out.cw1_20261028, Oct 28 |
| MCU_PENTA_pt_b | READY | out, Sep 12 |
| MCU_PENTA | READY | out.z5a_20260915, Sep 15 |

The hart_tile_pt fv_map carries `t6_scan_en, t6_test_mode`: 0 occurrences in
`out/hart_tile_pt.genus.v` and in the chip netlist. It is a DFT experiment, not the
tile the chip instantiates. orch_tile's ports agree, so the check works both ways.
An instance-census comparison of fv_map against `out/` was discarded: it matched
nothing, not even its own run, so it was never validated.

**No fv set on disk is shown to match the cut of record.** LEC needs `write_do_lec`
regenerated at that cut, for each tile and the MCU, and Genus was out of scope. Also
unproven by any plan: `orch_tile.renamed.v`, the netlist P&R consumes, is post-rename.

## Not run

Any prover or LEC. Xcelium at N=5/7 (GHDL only). `run_fabric_props.sh` after its fix
(`run_fabric_formal.sh` was: 0 fires, 88 witness fires, 8/8, matching GHDL). Full
`//...` Bazel; run were the 10 new tests and 4 N=4 regressions, 14/14. Multi-hart core
simulation of the PERM rows. S5 carry items D5-at-bus level and core `amo_lock`.
P_LOCK_ATOMIC's registered-boundary limit: harness drives the arbiter directly.

## RTL findings

None. No property, monitor or design assertion fired on clean RTL. No change under `hdl/`.

Property defect: `P_RESV_GATED_IS_QUIET` (`fabric_props.psl`) checks nothing.

Harness rot fixed: `run_fabric_formal.sh` and `run_fabric_props.sh` no longer compiled
(`mutex_bank` without constants, periph_regs, regs package); rc 2 before any edit of mine reached them.

## Reproduce

    bazel build //toolchains/ghdl:ghdl //verification/isa:os_rv32uzf-p-fmadd_rcf ...   # image list: the 13 in Step 2
    bazel test //verification/formal:psl_props_castalia
    verification/formal/run_mutation.py --work W --ns 4,5,7
    verification/formal/run_core_commit.py --work W --images bazel-bin/verification/isa/os --stage all --irq
    verification/formal/fv/run_fv.py --work W --ns 5,7 --seeds 1,2
    verification/formal/fv/run_lec.sh check

The 13 images: rv32uzf fadd fdiv fmadd; rv32ua amoadd_w lrsc extzcmp extzcmt extzicboz
shcmp shcmt; rv32um div; rv32ui lw sw (os_ polarity). Note `run_mutation.py` prints
"KILL" for the three `q_*` rows only because they require nothing; read their fires.

## Files changed in the worktree

Modified, `verification/formal/`: `BUILD.bazel` (N=5/7 targets, `psl_props_castalia`,
not in the default suites), `fabric_formal_tb.vhd` (generic N, default 4),
`fabric_formal_props.psl`, `fabric_formal_witness.psl` (N-generic),
`run_fabric_formal.sh`, `run_fabric_props.sh`.
New: `core_commit_witness.psl`, `gen_core_commit_witness.py`, `gen_fabric_psl.py`,
`run_core_commit.py`, `run_mutation.py`, `formal_lec.md`, `fv/` (harnesses, benches,
`run_fv.py`, three `.tcl`, `run_lec.sh`). Nothing committed.

## Owner decisions

1. Download JasperGold and Conformal (Step 1).
2. Allow the OSS CAD Suite to run? One permission rule; would give real proofs at N=5/7 for the fabric today, after writing an `.sby` for `fabric_fv`.
3. Regenerate `write_do_lec` at the cut of record, and adopt `fv/run_lec.sh` into `genus/common/fv/`.
4. Delete or rewrite `P_RESV_GATED_IS_QUIET`. `P_RESV_FAILED_SC_NO_WRITE` already states the intent, mutant-proven.
5. Correct jasper_install.md (Step 1 text).
