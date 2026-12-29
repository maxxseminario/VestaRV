# Continuous integration

All jobs run on GitHub-hosted runners and use no licensed tool. The workflows are in
`.github/workflows/`.

## Workflows

| Workflow | Job | Runs |
|---|---|---|
| `ci.yml` | Bazel hermetic gates | Lockfile check, analysis of the build graph, every test outside the GHDL packages; the source tree must be unchanged afterwards |
| | Chip generator gates | `make generate`; the generated RTL must equal the tracked RTL |
| | Docs link + generator syntax gates | Relative links, Python syntax, no HTML pages, GitHub-hosted runners only |
| | Bootrom + ISA image builds | Boot ROM and ISA images with `make` |
| | Repo hygiene gates | [`tools/ci/`](../tools/ci/README.md); needs the git history |
| `sim.yml` | GHDL ISA regression (bazel) | The GHDL tests, each named in the file |
| `physical.yml` | Verilog bridge (GHDL synth), Core smoke sim (cocotb on GHDL) | The core for the sky130 flow |
| | Full GDSII hardening + signoff gate (LibreLane) | The [sky130 layout](../kits/sky130/README.md), 3 to 5 hours |
| `release.yml` | | On a tag `vX.Y.Z`: the changelog must have that version, then `physical.yml` with hardening, then the GitHub release |

| Event | `ci.yml` | `sim.yml` | `physical.yml`, first two jobs | Hardening |
|---|---|---|---|---|
| Pull request, push to `main` | always | unless only `docs/` and `*.md` change | if `hdl/`, `kits/sky130/` or the workflow changes | pull request: label `run-physical`; push: `[run-physical]` in the last commit message |
| Merge queue | always | always | always | never |
| Schedule | never | nightly | weekly | weekly |
| Started by hand | yes | yes | yes | yes |

The label and the commit message start hardening only if the path filter of `physical.yml` also
matches; otherwise start it by hand on the branch. A new push to a pull request cancels the older run.

## Run the CI tests locally

```bash
tools/bin/bazel mod deps --lockfile_mode=error
tools/bin/bazel build --nobuild -- //... -//verification/opensource_sim/... -//hdl/common/tb/... -//toolchains/...
tools/bin/bazel test --build_tests_only --test_tag_filters=-known_red \
  -- //... -//verification/opensource_sim/... -//hdl/common/tb/... -//toolchains/... \
     -//hdl/common/synth/... -//verification/cpi/... -//implementations/fpga/...
```

The `--` before the negative patterns is required. `//hdl/common/synth`, `//verification/cpi` and
`//implementations/fpga` run GHDL, so `sim.yml` tests them; `ci.yml` still analyzes them, which
finds a broken `BUILD` file in seconds.

## Add a target

- A test that runs no GHDL needs nothing: `ci.yml` finds it through `//...`.
- A GHDL test in one of the packages excluded above runs in no workflow until `sim.yml` names it
  or names `:all` of its package. `sim.yml` does not use `//verification/opensource_sim/...`.
- Do not rename a job alone. The merge queue matches the names of required checks exactly, so
  change the ruleset at the same time.

## Known red

A test whose failure is understood but not yet decided can carry the tag `known_red`, which CI
filters out. The commit that decides it removes the tag.

`//platform/common/latex/bazel:check_publish_test` is `manual` and fails when the published TRM is
older than its sources. That is its purpose; `make -C platform/common publish` updates the TRM.

## Merge queue

The workflows support GitHub's merge queue. It is off until a ruleset on `main` requires it. The
queue tests each pull request on top of the current `main` and the pull requests ahead of it,
and merges it only if that passes. With the queue on, `main` accepts only pull requests: a
direct push is rejected.

To turn it on, open Settings, Rules, Rulesets, New branch ruleset:

1. Target `main`, enforcement Active.
2. Require a pull request before merging. Zero approvals are enough.
3. Require status checks to pass, with these names:

   ```text
   Chip generator gates
   Docs link + generator syntax gates
   Bootrom + ISA image builds
   Bazel hermetic gates
   Repo hygiene gates
   ```

4. Block force pushes.
5. Require merge queue, with these settings:

| Setting | Value | Reason |
|---|---|---|
| Merge method | Squash | One commit per idea, as in the history; Rebase also works |
| Build concurrency | 5 | The checks use hosted runners only |
| Pull requests to merge | 1 to 5 | Batches only when the queue is busy |
| Wait time | 5 min | Longest wait for a full batch |
| Only merge non-failing pull requests | on | A failing one leaves the queue |

Require only jobs of `ci.yml`. A path filter can skip the other two workflows, a skipped check
never reports, and GitHub then blocks the pull request. To require `Verilog bridge (GHDL synth)`,
`Core smoke sim (cocotb on GHDL)` or `GHDL ISA regression (bazel)` (20 to 35 minutes), first
remove the `pull_request` path filter of its workflow. Never require the hardening job: it does
not run in the queue.

To check the setup, merge a small pull request through the queue. Its timeline shows a second set
of checks for a `merge_group` event on a `gh-readonly-queue/main/...` branch. If no check starts,
a required job lacks the `merge_group` trigger or has a path filter.
