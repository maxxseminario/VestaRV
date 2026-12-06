# tools/pnr -- Castalia chip-cut flow code (tracked)

The Cadence working trees (`genus/`, `innovus/`, `signoff_mp/`, `xcelium/`) are gitignored. This directory holds the
foundry-free parts of the chip flow that are under version control:

- **Mirrored flow code.** The live chip flow in `innovus/common/MCU_castalia_penta_pt_c` runs byte copies of these
  files. `gen/check_flow_mirrors.sh` (run first by `run_chip_c.sh`) refuses a launch when a live copy has drifted. The
  mirrored files are `samenet_cc`, `wq27_antdrop`, `ant25_baseline_gate`, `via1r4_lib`, `sta_gate`, `wq26c_*`,
  `padbus_lib`, `setupsize_lib`, `emir_gate*`, `tile_emir_gate*`, `sigem_gate*`, `pg4via_lib` and `tile_pgvia_gate*`,
  each with its offline suite (`tile_emir_gate*`'s pure pieces live in `emir_gate_lib.tcl` and are covered by
  `emir_gate_test.tcl`; `pg4via_lib`'s by `pg4via_test.tcl`).
- **Mirrored into the tile flow.** `pg4via_lib.tcl` is also run by the tile flow as
  `innovus/common/hart_tile_pt/tcl/pg4via_lib.tcl`; the same mirror gate checks that copy.
- **The per-tile SAR DCO (`TILE_PT_SARDCO=1`, default 0).** `sardco_lib.tcl` is the tile flow's DCO recipe (placement
  in the notch jog band, the two M6 supply straps, the analog keep-out gate, the CDC bounds of the RTL fragment
  `sar_dco_tile.sdc` re-applied as `-ignore_clock_latency`, the converter-output bound, the post-route ClkOut gate),
  run as `innovus/common/hart_tile_pt/tcl/sardco_lib.tcl`; `sardco_dco.lib` is the macro's timing view (pins, no
  arcs, ClkOut max_capacitance, the oscillator current as leakage), run as
  `innovus/common/shared/sardco/sardco_dco.lib`. Both are mirror-gated; the offline suite is `sardco_test.tcl`.
  `sardco_sta.tcl` is the per-clock signoff STA of a SARDCO tile DB copy (120 MHz plus a period sweep). Record:
  `~/work/chip_docs/castalia/sar_dco_pd_20261205.md`.
- **`castalia_netlist_tags.tsv`.** The `PENTA_C_NETLIST_TAG` table, read in place by `run_chip_c.sh`.
- **The cut launcher.** `launch_cut.sh` reads its knobs from `cuts/<tag>.conf`. Its helpers are `sdc_resolve.py`,
  `tile_boundary_followup.tcl` and `cut_trace.*`.

## Vector-based activity for the tile EMIR gate

The tile power-grid gate (`tile_emir_gate.*`) gates DC EM on the vectorless signoff activity (case ON) unless it is
given the switching activity of a real workload. DC EM is a lifetime-average limit, so the measured activity of a
realistic worst-case workload is the right input. The activity comes from a gate-level simulation of the signed-off
netlist with the setup-view SDF.

- **Knobs.** `TEMIR_ACTIVITY_FILE` is the activity of ONE tile instance (SAIF, TCF or VCD, optionally `.gz`).
  `TEMIR_ACTIVITY_SCOPE` is that instance's path inside the file (`hart1` for an xmsim dump of `:uut:dut:hart1`), and
  the gate strips it so the names match the tile DB. `TEMIR_ACTIVITY_SCALE` is passed as `read_activity_file
  -scale_duration`: the harness clocks the chip from the 24 MHz HFXT, so `0.96` brings the toggle rates to the SDC's
  25 MHz. `TEMIR_ACTIVITY_MIN_COV` defaults to 0.99.
- **What changes.** The gate adds case VEC, which runs last with the default activity reset first. DC EM then gates
  on VEC at both RC corners, and ON records its EM. IR, the header path and I/Idsat still gate in every case. The
  file must annotate at least `TEMIR_ACTIVITY_MIN_COV` of the flop outputs and of all nets, or the verdict is ERROR.
  The tool's own "Activity annotation summary" is read back from the log. A wrong scope or another cut's netlist
  falls below the threshold. Every rail line is followed by its worst DC EM resistor and its location, read from
  Voltus's `rj.avg.rpt`. `TEMIR_EM_REPORT_THRESHOLD` (0.3) sets the reporting threshold.
- **Producing the file.** In a copy of the chip gate harness (`xcelium/riscv_test/chip_<cut>`), add a row-tcl that
  dumps back-to-back windows of the tile instance in steady state. Steady state means after boot and after the
  workload's start barrier.
  ```tcl
  run <t0>
  dumpsaif -scope :uut:dut:hart1 -internal -hierarchy -overwrite -output saif/w00.saif ; run 1 ms ; dumpsaif -end
  ...                                   ;# xmsim allows a fresh dumpsaif after -end
  ```
  `saif_merge.py merge OUT W0 W1 ...` sums the windows into one file, which gives the average over the run.
  `saif_merge.py rank W...` gives a toggle-rate proxy per window. The gate's own power per window is the exact
  ranking. `saif_merge.py scale OUT IN K` multiplies every toggle count by K, which makes the gate's negative control.
- **Launcher.** A cut config passes them with `TILE_EMIR_ACTIVITY` (absolute path; empty = no VEC case),
  `TILE_EMIR_ACTIVITY_SCOPE` (default `hart1`), `TILE_EMIR_ACTIVITY_SCALE` (default 0.96) and
  `TILE_EMIR_ACTIVITY_MIN_COV` (empty = the gate's 0.99); stage E hands them to `tile_emir_gate.sh`. The file must come from this cut's
  tile netlist, because the coverage check refuses another netlist's file. Stage E runs before the chip SDF sims of
  stage J, so a new cut's own file means a second gate run after J.
- **Offline suites.** `emir_gate_test.tcl` covers the format, coverage, EM-case and worst-segment parsers.
  `saif_merge_test.py` covers the merge, scale and rank tools.

## Launching a chip cut: `launch_cut.sh`

One command runs a cut from RTL to signed-off GDS. Every knob comes from a checked-in config, and every stage leaves a
ledger.

```sh
cp tools/pnr/cuts/fp23d.conf tools/pnr/cuts/fp23e.conf     # then edit: tags, RTL commit, provenance, knobs
tools/pnr/launch_cut.sh --dry-run fp23e                    # every resolved command, nothing runs
tools/pnr/launch_cut.sh fp23e                              # the whole chain R..J
tools/pnr/launch_cut.sh --resume fp23e                     # after a failure: from the first stage not OK
```

### Stages

| stage | what | exit on failure |
|---|---|---|
| R | RTL freeze `genus/common/in/$FROZEN`: verified against `hdl/` at `RTL_COMMIT`, or built from `git archive` plus `FREEZE_FROM`'s gitignored ARM IP, `penta_wound_pt_hdl/` and `private_common/` | 10 |
| A | tile Genus (`genus/hart_tile_pt`, `out.$GENUS_TAG`) | 11 |
| B | orch Genus, then `rename_orch_modules.sh` | 12 |
| D | hierarchical Genus (needs A and B) | 13 |
| C | tile P&R in `innovus/common/hart_tile_pt_<tag>`; the workspace `tcl/` and `in/` come from the live tile block | 14 |
| E | tile signoff: ingest, blockdrc, ant25, LVS netlist, LVS MATCH, negative control MISMATCH, STA measure | 15 |
| F | staging: tile products, the tile post-route power report, LVS sidecars, tileobs and halo LEF, ring knobs, padlists and wrappers, then the pnr netlist (prep checks A1-A10, I1-I4, P0-P4), the chip SDC, the bgreal SDC and the static SDC resolver, then the tag row | 16 |
| G | `run_chip_c.sh <cut>`: the flow, then its STA gate and EMIR gate | 17 |
| H | chip signoff: collateral, ingest, chipdrc and ant25, LVS and its negative control, the ant25 baseline gate, chipdrc classes (UNCLASSIFIED 0) | 18 |
| I | standalone STA harness on a copy of the final DB, plus the tile-boundary follow-up | 19 |
| J | SDF gate regression: harness `chip_<tag>` cloned from `chip_$HARNESS_FROM`, setup then hold | 20 |

After A, the chains B then D and C then E run concurrently. Exit code 2 means a usage or config error. Exit code 3
means the launcher refused to start: a protected cut, flow knobs exported by the calling shell, free disk under
`DISK_MIN_GB`, or an Innovus job that stayed busy too long.

### Selecting stages

- `--skip-to X` and `--stop-after X` bound the run. `--only F,G` runs just those stages. The same three can come from
  the `SKIP_TO`, `STOP_AFTER` and `ONLY` environment variables.
- `--resume` picks up at the first stage whose last status is not OK.
- `--fplan` turns stage G into an `FPLAN=1` floorplan and PG probe (`<cut>_fplanprobe`). The probe requires the PADBUS,
  APTOP and AP-STRAP `[floorplan-final] PASS` lines.

### What a run leaves

A run writes these files to `RUN_DIR`, which defaults to `innovus/common/cuts/<tag>/`:

- `STAGES.txt`: one line per event.
- `status.tsv`: the OK or FAIL verdict per stage. `--resume` reads it.
- `ledger.tsv`: stage, product, md5, bytes and mtime for every product of every stage, after a header that names the
  launcher md5, the config md5 and the repo HEAD.
- `stage_<X>.out`: all tool output of stage X. Nothing is tee'd into the file being written.
- A timestamped copy of the config.

### The config (`cuts/<tag>.conf`)

The config is bash that only assigns. It covers the identity (`CUT_TAG`, `CUT_NAME`, `CUT_PROTECTED`), the RTL freeze,
the Genus tags and tcl, and the knob arrays: `TILE_KNOBS`, `RING_KNOBS`, `RING_APRIME_KNOBS`, `CHIP_KNOBS`,
`GENUS_HIER_KNOBS` and `SIGNOFF_COLLATERAL_KNOBS`. It also names the signoff workspace and baselines, the STA harness and
the harness template for J.

- **Knob scope.** Each knob array reaches only the one tool invocation it belongs to.
- **No env sprawl.** The launcher refuses to start when the calling shell already exports `PENTA_*`, `PT_C_*`,
  `TILE_PT_*` or `GENUS_*`.
- **Pinned defaults.** `CHIP_PINNED_DEFAULTS` pins knobs that a cut took from a flow default, such as `PENTA_C_EMIR_TJ`
  (105) and `PENTA_C_PADBUS_ONESLAB` (M7). Stage G checks that the default text is still in `run_chip_c.sh`, `tcl/` or
  `gen/`, so the value is fixed without exporting anything.
- **Defaults stay off.** Knobs stay in the config. They are never made default-on in `run_chip_c.sh`.
- **Protected cuts.** `cuts/fp23d.conf` reproduces fp23d and is `CUT_PROTECTED=1`. A real run of it is refused, while
  `--dry-run` works.
- **Derived configs.** A config may `source` another config and override a few values.
- **Reusing another cut's products.** `TILE_SRC_TAG` stages another cut's tile products, for example a chip-only re-cut
  on an existing tile.

### Dry run and the reference diff

`--dry-run` executes only reads and records every command that would change something. The wrapper `lc_run` records
the stage, cwd, knob environment, argv, stdout redirection and stdin md5, and the launcher prints them as TSV. When
`cuts/<tag>.ref.tsv` exists, the dry run diffs against it with `cut_trace.py diff`. It prints two diffs: the exact diff
after the path maps, and a path-insensitive diff in which every path becomes its basename. Exit 0 means the
path-insensitive diff is empty.

- **The fp23d reference.** `cuts/fp23d.ref.tsv` records what the fp23d scratch chain actually ran. `cut_trace.sh`
  traced the scripts without running them. The record was cross-checked against the run's logs: the logged chip-cut
  environment dump, the Genus and Innovus `Options:` lines and the knob echoes.
- **The fp23d result.** `--dry-run fp23d` gives a path-insensitive diff of 0 lines in every stage. The exact diff
  differs only in paths: helpers that moved from scratch into `tools/pnr`, and the STA scratch directory.
- **Setup steps.** `C.setup` and `E.setup` are listed as having no reference record, because fp23d did those steps by
  hand.

`cut_trace.sh <stage> <raw> [NAME=VALUE...] <script> [args]` records any hand-written cut script. It runs a copy of the
script under a DEBUG trap that skips every command, with write-capable programs on `PATH` replaced by shims. Never load
`cut_trace_rc.sh` through `BASH_ENV`: bash disables `extdebug` there, and the trap would then run every command. The rc
file kills its shell if that happens.

### Adding a stage or a gate

- **A gate inside `run_chip_c.sh`** needs no launcher change. Stage G records every `=== <NAME> GATE [(part)] <VERDICT>`
  line and requires `=== <NAME> GATE PASS` for each name in the config's `CHIP_GATES_REQUIRED`, for example
  `STA EMIR SIGEM`. fp23d predates the SIGEM gate, so `cuts/fp23d.conf` lists `STA EMIR`; a new cut adds `SIGEM`.
- **A launcher stage** needs four things:
  - a `stage_<X>()` function;
  - every command that changes anything goes through `lc_run`, so `--dry-run` shows it;
  - verdicts go through `chk` or `die`, and products through `lc_ledger`;
  - `X` added to `LC_ORDER`, `LC_DESC` and `LC_EXIT`.
- **A new phase of an existing stage**, such as a tile EMIR phase in E with its result staged in F, goes into that
  stage's function in the same style.

### Multi-cut PG4 strap-to-grid links (`pg4via_lib.tcl`, `tile_pgvia_gate.*`)

The tile flow (`hart_tile_pt.innovus.tcl`, post-route stage "PG4 v22: STRAP->GRID LINK REPAIR") links every PG4 M2
VDD strap up to the grid stack that crosses it: it lays an M3 pad where the stack's via3 lands on the strap and lets
`editPowerVia M2->M3` via the overlap.

- **The defect (fp23d tile and earlier).** The pad was a fixed 0.2 x 0.08 um rect, so every link was ONE VIA2 cut under
  an 11-cut via3..via6 column: 617 single cuts. The worst one, at tile (109.25, 53.5), reached J/Jmax 0.78 at Tj 105 C
  (vectorless), 0.94 under the GLS FIR load, and about 2.1x at the HDR stress case.
- **The fix (default; tile knob `TILE_PT_PG4_MULTICUT=1`).**
  - *Tall* crossings (M8 rows): the pad is the whole strap/landing overlap. That is 0.3 x 2.0 to 8.0 um, the same M3
    the via3 already draws, so it adds no new M3 area. It takes 8 to 35 cuts.
  - *Thin* crossings (the 2-cut via3 stacks under the M7 VDD stripes, landing 0.3 x 0.10 over the strap): the pad is
    0.3 um wide and 4 to 2 cuts long along the strap. Before placement, `pg4via::reserve` puts an M3 route blockage
    (pad + 0.15 um) on every thin crossing, so routing leaves the pad room. `deleteAllRouteBlks` removes the blockages
    before the link pass.
  - Every pad is checked by the PGCLEAR deck probe. A crossing with no clear pad is declined, never single-cut, and
    the pass is FATAL when a strap loses all of its links.
  - A single-cut VIA2 left by an earlier engine pass is deleted and re-made multi-cut.
  - `TILE_PT_PG4_MULTICUT=0` replays the old pad, for A/B only.
- **Gates.** The flow runs the census (`pg4via::census`) after the link pass and again on the signoff database, and
  is FATAL on any single-cut link. It writes `rpt/hart_tile_pt.pg4via.rpt`.
- **Signoff gate.** `launch_cut.sh` stage E runs `gen/tile_pgvia_gate.sh` on a copy of the final DB (`TILE_PGVIA`,
  default 1). It FAILs on any VIA2 between a strap and its landing, or any landing via3, with one cut.
- **Negative control.** The fp23d tile FAILs the gate with exactly 617 single-cut crossings. `cuts/fp23d.conf` sets
  `TILE_PGVIA=0`, which keeps its dry run identical.

### The 2.0 x 2.0 mm die (fp23f): ring plan, WQ5 column gate, seal ring

- **Ring plan.** The live ring generator (`gen_padring_pt2mm_c.py`, gitignored) takes `PT_C_RING_2MM=1`: core 1690,
  the three pin-mux pads dropped, the in-band 2.5 V supply pads moved to the corner runs, TDO on the north-east run.
  `PT_C_PST_RULE=esd` replaces the run-of-8 supply-break convention with the vendor ESD bus-resistance rule (every
  I/O cell within 1 ohm of ring bus of the closest bonded clamp, 0.025 ohm per 25 um cell); the in-flow RINGSUP gate
  reads the same knob.  `SDC_RING_TAGGED=1` makes stage F count pin-mux pads in the cut's own ring.
- **WQ5 column gate** (`wq5_col_gate.py`, suite `wq5_col_gate_test.py`; chip knob `PENTA_C_WQ5_COLGATE=1`).  The
  boot ROM PG comb's M7 hazards (M7.S.3, wide-metal M7.S.4) are measured on the floorplan_pg DEF within 60 um of
  `mcu0/rom0`, so a core width of any wall phase is scored on what was built.  fp22b..fp23e measure 0.
- **Seal ring** (`sealring/sealring_build.py`, stage H `CHIP_SEALRING=1`).  The TSMC N65 Mz-top sample (a kit
  path; the GDS never enters the repo) is mapped to the 1P8M 6X1Z scheme and stretched to the die: each layer is
  cut at the sample's centre lines, the bars are extruded and the via rows tiled at their 2.7 um period; the four
  corners are checked equal to the sample's.  It is merged after the logo and before the fill; the chip must leave
  the 20 um band and the 74 um CSR corner triangles empty.  `chipdrc_classes.py --sealring` classes results wholly in
  the ring band or the corner triangles as W-SR (the 9-metal deck's SR.R.4 / CSR.R.2 / SR.EN.1 on the 8-metal ring;
  the 1000 um sample shows the same rulechecks).  `CHIP_MAX_METAL=8` drops the fill's M9/VIA8 (apfill.sh
  `APFILL_MAX_METAL`) and `sealring/gds_layer_gate.py` checks the final GDS has none and has SEALRING 162/0.

### Re-using another cut's Genus products (`GENUS_REUSE=1`)

A cut that changes only the physical flow keeps an earlier cut's netlists: `GENUS_TAG` names that cut's
`out.<tag>`, and `GENUS_REUSE=1` makes stages A, B and D verify and ledger those products instead of re-running
Genus into them. Without the flag, a full run would overwrite the other cut's netlists. fp23e uses it with
`GENUS_TAG=fp23d_20261203`.

### Traps the launcher handles

- **Tile signoff workspace.** The workspace copies every helper of the template workspace. fp23d's hand-made copy
  missed `ingest_layout.sh`, which cost a restart. The copy is then compared file by file.
- **Tile power report.** The tile's post-route `report_power` is staged next to its abstract, where the chip EMIR gate
  reads it.
- **Tile EMIR result.** Stage E runs the tile power-grid gate when the cut config sets `TILE_EMIR=1` (default 0) and stage F stages its
  result as `$TILE_OUT/hart_tile_pt.tile_emir.txt`. The chip EMIR gate composes it with the chip drop (nominal and
  worst-RC) and ERRORs (exit 42) when it is missing; `PENTA_C_EMIR_TILE=0` leaves the tiles lumped. fp23d ran its tile
  gate outside the chain; `cuts/fp23e.conf` is the first cut to run it (and the PG4 strap-link via gate) in the chain.
- **Busy Innovus.** `run_chip_c.sh` refuses while any Innovus job of the user runs, so G first waits (`pgrep -x`, never
  `pgrep -f`, which matches its own command line).
- **Logs.** No `tee /dev/stderr` into the log being written: that truncated fp23d's staging log.
- **Stage H baselines.** A real run that includes H refuses to start (exit 3) when a `CHIPDRC_BASELINES` database or the
  `ANT25_BASELINE` report is missing. The 2026-12-04 disk cleanup pruned the fp19 and fp20 `chipdrc.db` files, and
  fp23e's first chain failed only at H's class step, four hours in. The baseline only adds `(was N)` to each rulecheck;
  `UNCLASSIFIED` does not depend on it. `cuts/fp23e.conf` now annotates against fp22b and fp23d.
- **Stage J image set.** The same cleanup removed the worktree that `xcelium/riscv_test/kfm` linked to. A real run with J
  refuses when `J_IMAGES` has no `.nharts`, or is not 6 characters long (`../xyz`: the harness passes a 29-character
  `TEST_FILE`). fp23e runs on `../kfr`, a real-directory rebuild of the same recipe (`kfr/README.kfr`).

