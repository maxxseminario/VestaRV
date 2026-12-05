# tools/pnr -- Castalia chip-cut flow code (tracked)

The Cadence working trees (`genus/`, `innovus/`, `signoff_mp/`, `xcelium/`) are gitignored. This directory holds the
foundry-free parts of the chip flow that are under version control:

- **Mirrored flow code.** The live chip flow in `innovus/common/MCU_castalia_penta_pt_c` runs byte copies of these
  files. `gen/check_flow_mirrors.sh` (run first by `run_chip_c.sh`) refuses a launch when a live copy has drifted. The
  mirrored files are `samenet_cc`, `wq27_antdrop`, `ant25_baseline_gate`, `via1r4_lib`, `sta_gate`, `wq26c_*`,
  `padbus_lib`, `setupsize_lib`, `emir_gate*`, `tile_emir_gate*` and `sigem_gate*`, each with its offline suite
  (`tile_emir_gate*`'s pure pieces live in `emir_gate_lib.tcl` and are covered by `emir_gate_test.tcl`).
- **`castalia_netlist_tags.tsv`.** The `PENTA_C_NETLIST_TAG` table, read in place by `run_chip_c.sh`.
- **The cut launcher.** `launch_cut.sh` reads its knobs from `cuts/<tag>.conf`. Its helpers are `sdc_resolve.py`,
  `tile_boundary_followup.tcl` and `cut_trace.*`.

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

### Traps the launcher handles

- **Tile signoff workspace.** The workspace copies every helper of the template workspace. fp23d's hand-made copy
  missed `ingest_layout.sh`, which cost a restart. The copy is then compared file by file.
- **Tile power report.** The tile's post-route `report_power` is staged next to its abstract, where the chip EMIR gate
  reads it.
- **Tile EMIR result.** Stage E runs the tile power-grid gate when the cut config sets `TILE_EMIR=1` (default 0) and stage F stages its
  result as `$TILE_OUT/hart_tile_pt.tile_emir.txt`. The chip EMIR gate composes it with the chip drop (nominal and
  worst-RC) and ERRORs (exit 42) when it is missing; `PENTA_C_EMIR_TILE=0` leaves the tiles lumped. fp23d ran its tile
  gate outside the chain; `cuts/fp23d.conf` carries a commented fp23e template.
- **Busy Innovus.** `run_chip_c.sh` refuses while any Innovus job of the user runs, so G first waits (`pgrep -x`, never
  `pgrep -f`, which matches its own command line).
- **Logs.** No `tee /dev/stderr` into the log being written: that truncated fp23d's staging log.
