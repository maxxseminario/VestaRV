# verification/formal — status, 2026-11-28 (backlog B8)

Branch `backlog/b8-formal-rebase-2026-11-28` = `wip/formal-verification` (45ec690, one
commit, 21 files) rebased onto `main` bf32098. Clean rebase, no conflicts; `hdl/` is
byte-identical to main. The original branch is untouched. Nothing is pushed.

**No formal engine ran.** Jasper and Conformal are not installed (backlog D11).
Everything below is Xcelium 20.09-s006 simulation with the PSL vunits bound as
assertions (`-assert_vhdl -propfile_vhdl`). "Pass" means zero fires over the bench's
stimulus; "non-vacuous" means Xcelium's `assertion -summary` shows Finish > 0, i.e. the
antecedent was reached and the consequent was checked. A property with Finish = 0 and
Failed = 0 is listed as **vacuous**: the stimulus never reached it and its green means
nothing. (The scripts now print this summary; see "Changes on this branch".)

## Results

### 1. `run_fabric_props.sh` — fabric_props.psl over arb_lat_tb, N_MASTERS=4, N_DELAY 0/1/2

Bench verdict ALL CHECKS PASSED at every depth. 12 properties, 0 fires. Finish counts:

| Property | d0 | d1 | d2 | Status |
|---|---|---|---|---|
| P_ARB_MUTEX | 2076 | 2354 | 2680 | pass |
| P_ARB_SEN_UNDER_GRANT | 618 | 620 | 635 | pass |
| P_ATTRIB_M0..M3 | 146–169 | 149–164 | 141–168 | pass |
| P_NOREGRANT_M0..M3, as committed (`until`) | **0 (vacuous)** | 149–164 | 141–168 | vacuous at d0 |
| P_NOREGRANT_M0..M3, this branch (`until_`) | 146–169 | 149–164 | 141–168 | pass, non-vacuous |
| P_RESV_SUPPRESS_ONLY | 138 | 153 | 139 | pass |
| P_RESV_GATED_IS_QUIET | 420 | 422 | 437 | **tautology** (finishes, checks nothing; see below) |

Witness mode: 13/13 witnesses fire at every depth (4488 / 4548 / 4659 fires).

**Finding, property defect (fixed on this branch).** `P_NOREGRANT_Mi` was
`done -> next (gnt='0' until req='0')`. At N_DELAY=0 the master's req is already
observed low in the first cycle after done, so the weak exclusive `until` releases
before `gnt` is ever evaluated: Finish = 0 at d0, and a ghost re-grant in that very
cycle (the M5a class) would be missed. This is the "P_NOREGRANT mutant silent at d0"
row in `formal_lec.md`, now explained. Changed to the inclusive `until_`. Fail-first
evidence, mutant = `need_release(cur) <= '1'` deleted from `mp_arbiter.vhd` DATA arm
(scratch copy, `hdl/` untouched):

| Mutant run | `until` (old) | `until_` (new) |
|---|---|---|
| d0 | 0 fires, 4 unchecked | **3 fires** (M0 ×2, M1 ×1), bench cs_chk error at 6015 ns |
| d1 | 8 fires | 8 fires |

Clean RTL with the new form: 0 fires at d0/d1/d2, 146–169 finishes per property.

**Open (owner decision, carried from formal_lec.md).** `P_RESV_GATED_IS_QUIET` is
`(s_en and s_we_g="0000") -> (s_we_g /= s_we or s_we = "0000")`, which is true for
every value of `s_we`. Delete it or rewrite it; `P_RESV_FAILED_SC_NO_WRITE` in
fabric_formal_props.psl already states the intent and is mutant-proven. Not changed here.

### 2. `run_pmp_props.sh` — pmp_grant_props.psl over pmp_formal_tb (pmp_unit, 16 and 8 entries)

16 properties, 0 fires, all non-vacuous. Finish: P_OFF_PERMISSIVE_F/D 25 each,
P_NO_META_{F16,D16,F8,D8} 25 each, P_DUT8_UPPER_DEAD_{FETCH,DATA} 5, P_MMODE_NOMATCH_*
3, P_UMODE_NOMATCH_* 3, P_NAPOT_IN_GRANTS 3, P_NAPOT_OUT_DENIES 3, P_TOR_IN_GRANTS 2,
P_TOR_AT_HI_DENIES 1. Witness mode: 16/16 fire (132 fires; W_TOR_AT_HI fires once,
W_TOR_IN twice — the TOR corner is covered by one vector each, thin but reached).

### 3. `run_fabric_formal.sh` — fabric_formal_props.psl over the directed fabric bench

6 properties, 0 fires, all non-vacuous: P_LOCK_ATOMIC 5, P_MTX_CLAIM_RETURNS_OLD 4,
P_MTX_NO_STEAL 2, P_RESV_FOREIGN_WRITE_KILLS 37, P_RESV_SC_AFTER_FOREIGN_FAILS 1,
P_RESV_FAILED_SC_NO_WRITE 1. Witness: 8/8 fire (88 fires). The WIP's N-generic bench
was also run under Xcelium at **N=5 and N=7** (the chip's `mp_arbiter` is N=7, MW=3
in `hdl/common/MCU.vhd`; the 4-hart CastaliaPmp build is N=6): identical counts,
0 fires, 8/8 witnesses at both. The script itself still runs N=4 only.

### 4. `run_core_pmp_props.sh` — core_pmp_props.psl on the whole core, rv32ua-p-pmpfq

Stage: CastaliaPmp = `config/castalia.json` + `priv {trapCsr, umode, pmp}` at
numHarts=4 (scratch config, the K4 row), generated and staged in the worktree today;
image set rcf_k74 (`NHARTS=4 DEFINES=-DCORE_ENABLE_TRAPCSR -DCORE_ENABLE_UMODE
-DCORE_ENABLE_PMP TCM=0x2000`, rv32ua group, built with the xpack 13.2 toolchain).
TEST PASSED in 34 s wall.

| Property (hart0:tile:core) | Finish | Failed | Status |
|---|---|---|---|
| P_D5_DATA_DENY_NO_TXN | 1 | 0 | pass, non-vacuous |
| P_D5_FETCH_DENY_NO_TXN | 1 | 0 | pass, non-vacuous |
| same two on hart1..hart3 | 0 | 0 | vacuous — pmpfq runs on hart 0 only |

Witness mode: W_D5_DATA_DENY, W_D5_FETCH_DENY and W_F55_EXPOSED each fire exactly once
on hart 0 (the three antecedents the test is built to produce; F5.5's four-conjunct
exposure path is entered). Each antecedent holds for a single cycle in the whole run,
so the core-level claim rests on one data denial and one fetch denial.

Fail-first control: `VESTA_SRC` scratch mutant with `d_fault <= mis_d_fault`
(vesta.vhd:1921, PMP data deny no longer gates dispatch): `P_D5_DATA_DENY_NO_TXN` fires
once on hart 0 at the same timestamp its witness fired on clean RTL, the fetch-side
property still finishes 1/0, and the test reports TEST FAILED. The property sees the
defect it exists for; `hdl/` was not edited (scratch copy via the script's hook).

### Summary

| Flow | Props | Fires | Vacuous | Witnesses |
|---|---|---|---|---|
| fabric_props (d0/d1/d2) | 12 | 0 | 0 after the `until_` fix (4 before, at d0) | 13/13 |
| pmp_grant_props | 16 | 0 | 0 | 16/16 |
| fabric_formal_props (N=4,5,7) | 6 | 0 | 0 | 8/8 |
| core_pmp_props (hart 0) | 2 | 0 | 0 (harts 1–3 unreached by design) | 3/3 |

**RTL bugs found: none.** No property fired on clean RTL in any flow. The one defect
is in a property (`P_NOREGRANT_*`, vacuous at d0), plus the known tautology.

## What a real FPV tool (JasperGold) would add

1. **Proofs instead of coverage.** Every row above is bounded by one bench's stimulus.
   `P_ARB_MUTEX`, `P_ARB_SEN_UNDER_GRANT`, `P_ATTRIB_*` and `P_NOREGRANT_*` are
   bounded-safety properties on a small FSM (mp_arbiter at N=7 is a few hundred flops):
   full proofs are expected in seconds, over *every* request interleaving, lock pattern
   and boundary depth, not the three the bench sweeps.
2. **Vacuity and cover natively.** Here vacuity is read off `assertion -summary` and
   every property needs a hand-written `assert never` twin because PSL `cover` prints
   nothing in this flow. Jasper reports vacuous passes, unreachable covers and
   dead-code as a matter of course, and would have flagged `P_RESV_GATED_IS_QUIET`
   as a tautology and `P_NOREGRANT` d0 vacuity immediately.
3. **Environment assumptions as assumptions.** `fv/fabric_fv.vhd` already states the
   one assumption the fabric needs (req held through done); under Jasper it becomes an
   `assume`, and the tool checks it against the tile RTL as an assertion when the
   arbiter is proven inside hart_tile/MCU — the registered-boundary limit noted for
   `P_LOCK_ATOMIC` disappears.
4. **pmp_unit equivalence.** It is a pure combinational grant function; the
   range-based reference in `fv/pmp_fv.vhd` is a one-shot full equivalence proof
   (all addresses × all 16 cfg/addr entries × both modes), replacing 2 × 100k random
   vectors. `P_NO_META_*` stays simulation-only: a two-valued engine has no 'X'.
5. **Core-level D5 on every hart and every shape.** The core property finished once
   per side on hart 0. A proof over `vesta(struct)` with ENABLE_PMP=true covers all
   four EXECUTE shapes, every instruction class and every hart instance, and gives a
   counterexample trace if any shape lacks its fault arm.
6. **Liveness.** Nothing here states "a requesting master is eventually granted" or
   "LOCKED is eventually left" (the release valve). Both are natural Jasper liveness
   or bounded-liveness properties; neither is checkable as a simulation assertion.
7. **LEC** (Conformal) for RTL-to-netlist of the cut of record; `fv/run_lec.sh` is a
   plan only and `write_do_lec` must be regenerated at fp22b. Out of scope here.

Day-one Tcl is in `fv/{fabric_fv,pmp_fv,core_commit}.tcl` — unexecuted, syntax checked
against a 2016 help only.

## Changes on this branch (beyond the rebased WIP commit)

- `fabric_props.psl`: `P_NOREGRANT_M0..M3` use `until_`; comment records the measurement.
- `assert_summary.tcl` (new) + `-input` in `run_fabric_props.sh`, `run_pmp_props.sh`,
  `run_fabric_formal.sh`; same `assertion -summary -all` line in
  `run_core_pmp_props.sh`'s generated go.tcl. Every run now prints per-property
  Finish/Failed, so vacuity is visible without a witness run.
- `run_core_pmp_props.sh`: passes `$VESTA_TSMC65_IP/...` cell-list lines through
  (default `$HOME/lib/TSMC65-IP`, the perf_mp/riscof convention) instead of prefixing
  them with the stage path; needed since the tracked cell list tokenised that path.

## Reproduce (worktree, from `verification/formal/`)

    MODE=props   ./run_fabric_props.sh      # DELAYS="0 1 2"
    MODE=witness ./run_fabric_props.sh
    MODE=props   ./run_pmp_props.sh ; MODE=witness ./run_pmp_props.sh
    MODE=props   ./run_fabric_formal.sh ; MODE=witness ./run_fabric_formal.sh
    # core level: stage first (needs ../xcelium/riscv_test/behavioral_mp restored,
    # python3 tools/cosim/check_gate_files.py --restore, or copied from tools/cosim/gate/,
    # the private/ overlay and hdl/common/sim/ARM_IP_{ROM,RAM}.vhd present, and the
    # generator python from tools/bin/bazel build //tools/rdl:all)
    (cd platform/common && make generate CONFIG=<castalia + priv pmp, numHarts 4> && python3 python/verify_stage.py)
    # build rcf_<link> with the printed DEFINES/IMGSET (verification/isa/build_mp_images.sh 4 <dest> rv32ua),
    # write wrappers/tb_rv32ua_p_pmpfq.vhd as xrun_parallel.sh does, then
    CHIP=verify_castaliapmp TEST=rv32ua-p-pmpfq MODE=props   ./run_core_pmp_props.sh
    CHIP=verify_castaliapmp TEST=rv32ua-p-pmpfq MODE=witness ./run_core_pmp_props.sh

Untracked, regenerable leftovers in the worktree (all gitignored): `xcelium/`,
`private` (symlink to the main checkout's overlay), `hdl/common/sim/ARM_IP_{ROM,RAM}.vhd`
(symlinks), `verification/isa/rcf_k74/`, `platform/common/out/`.

## JasperGold scripts (backlog B9, 2026-11-28)

`jasper/` holds ready-to-run FPV for the three PSL sets, **still unexecuted**: Jasper
is not installed (owner action D11). `tclsh jasper/dryrun.tcl` (or
`jasper/run_jg.sh --dryrun`) runs every script in 7 modes against stub commands and
checks every property's signal names, every generic and every analyzed file against
the VHDL; it is clean, and a planted bad name is caught (negative control).

| Script | DUT / top | Restates | Environment |
|---|---|---|---|
| `fabric_props.tcl` | `fv/fabric_fv` (mp_arbiter+resv_unit+mutex_bank), N=7 | fabric_props.psl, all 12, generalised to N; harness viol bits = fabric_formal_props.psl contracts; liveness | `JG_ENV=free` (no assumption) and `tile` (hart_tile depth-1 boundary: hold, stable, release <= 4 cycles, MCU ties, asm_ok; fairness for liveness) |
| `pmp_props.tcl` | `fv/pmp_fv` (16/8/off pmp_unit + reference) | pmp_grant_props.psl except P_NO_META_* (two-valued engine), NAPOT/TOR generalised to every base/hi/address | none needed (pure function) |
| `core_d5.tcl` | `vesta` with TRAPCSR+UMODE+PMP | core_pmp_props.psl, both properties | free instruction stream; `JG_ABSTRACT_PMP=1` stopats the grants (sound over-approximation); `tile` adds the hart_id/IRQ strap facts |

`run_jg.sh` runs the clean set and four fail-first mutants (arb_norel, resv_widen,
pmp_tor, core_d5), each of which must produce a CEX on its named property.
