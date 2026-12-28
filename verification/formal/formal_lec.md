# Formal engines and equivalence checking: status

**No proof and no equivalence check has run.** The scripts below are ready but unexecuted: JasperGold and
Conformal were not available. What simulation covers is in [`formal_status.md`](formal_status.md).

| Claim | Status |
|---|---|
| Any property of `mp_arbiter`, `mutex_bank`, `resv_unit`, `pmp_unit` or the core | Not proven |
| Equivalence of RTL and netlist, for any block | Not proven |
| `P_RESV_GATED_IS_QUIET` is a tautology | Shown by exhausting its 512 input values. It is a fact about the property, not about the RTL |

## Proof harnesses (`fv/`)

`fabric_fv.vhd` and `pmp_fv.vhd` are plain VHDL with monitors as outputs, so any engine can read them. Until one
does, `run_fv.py` drives them with constrained random traffic, which is simulation:

```sh
verification/formal/fv/run_fv.py --work <dir> --ns 5,7 --seeds 1,2
```

| Harness | Checks | Result on 2026-11-04 |
|---|---|---|
| `fabric_fv`, 5 and 7 masters | 11 monitors: lock atomicity, release valve, bounded service, LR/SC atomicity, mutex return value | 2 seeds of 200,000 cycles, no violation, 8 of 8 cover events, 11 of 11 mutants found |
| `pmp_fv` | `pmp_unit` against an independent range-based reference | 2 × 100,000 vectors, no violation, 7 of 7 mutants found |

The fabric harness assumes that a master holds `req` through `done` (`asm_ok`). Without that assumption
`P_NOREGRANT` is false.

## JasperGold (`jasper/`)

```sh
verification/formal/jasper/run_jg.sh --dryrun                        # needs tclsh only
verification/formal/jasper/run_jg.sh fabric|pmp|core|mutants|all     # needs jg
```

The dry run executes each script against stub commands and checks every signal, generic and file name against the
VHDL. It is clean and finds a wrong name that was planted.

| Script | Design | Properties | Environment |
|---|---|---|---|
| `fabric_props.tcl` | `fv/fabric_fv`, 7 masters | All of `fabric_props.psl`, the contracts of `fabric_formal_props.psl`, liveness | `JG_ENV=free` without assumptions, or `tile` with the tile boundary |
| `pmp_props.tcl` | `fv/pmp_fv` | `pmp_grant_props.psl` for every base, limit and address, without `P_NO_META_*` | None |
| `core_d5.tcl` | `vesta` with trap CSRs, U-mode and PMP | Both properties of `core_pmp_props.psl` | Free instruction stream; `JG_ABSTRACT_PMP=1` frees the grants, `JG_ENV=tile` adds the hart ID and interrupt ties |

`run_jg.sh` passes only if every assertion is proven, every cover is reached, and each of four mutants
(`arb_norel`, `resv_widen`, `pmp_tor`, `core_d5`) gives a counterexample on its property.

- The Tcl syntax was checked against the 2016 help only. That release also asks for older licence feature names
  (`jasper_fpv`, `jaspercore`) than current ones (`jasper_papp`).
- Run the covers before the proofs, and force one counterexample first.
- `fv/fabric_fv.tcl`, `fv/pmp_fv.tcl` and `fv/core_commit.tcl` are earlier plans. A whole-core elaboration has never
  been tried.

## Equivalence checking (`fv/run_lec.sh`)

```sh
verification/formal/fv/run_lec.sh check [BLOCK...]     # read-only, no licence
verification/formal/fv/run_lec.sh run BLOCK [TAG]      # needs lec
```

`check` reads the dofiles that Genus wrote (`write_do_lec`) in the local `genus/` tree and reports whether their
inputs still exist and match the ports of the block. `run` has never been executed.

- No set of dofiles is known to match a finished chip. Write them again with `write_do_lec` at the cut to be
  checked, for each tile and for the MCU.
- Zero compared points is not a pass. Calibrate first: a block against itself, then a netlist with one changed
  gate, which must fail.
- Compare the netlist that place and route reads. For `orch_tile` that is the renamed one, which no script covers.

## Open decisions

1. Install JasperGold and Conformal, or allow an open-source prover for the fabric harness.
2. Write the dofiles at the cut of record and use `fv/run_lec.sh` in the local flow.
3. Delete or rewrite `P_RESV_GATED_IS_QUIET`.
