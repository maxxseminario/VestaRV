# Process kits

A kit takes the `vesta` core to a layout on one process.

| Folder | Contents | In git |
|---|---|---|
| [`sky130/`](sky130/README.md) | SkyWater 130 nm, open PDK | yes |
| [`template/`](template/README.md) | Start of a new open kit | yes |
| `private/<kit>/` | Kits for closed processes, on your disk only | never |

Git ignores everything here that `.gitignore` does not name, so a closed kit in the wrong
place is not added by accident. Bazel skips only `private/`; keep closed kits there.

## What an open kit holds

| Part | In `sky130/` | Rule |
|---|---|---|
| Settings | `kit.json` | PDK name, licence, source, pinned revision and cell name prefixes |
| Cell wrappers | `synth.sh` | The clock gate is swapped for a library cell. A larger wrapper is a file of its own in `src/` |
| Constraints | `src/impl.sdc`, `src/signoff.sdc` | Clock, pin timing, asynchronous reset |
| Layout | `config.yaml`, `pin_order.cfg` | LibreLane settings; say why a value is not the default |
| Checks | `check_metrics.py` | DRC, LVS, antenna, setup and hold must be present and zero |
| Simulation | `sim/` | Smoke test of the VHDL. It uses no PDK, so a new kit does not copy it |
| README | `README.md` | Result, versions, commands, known limits |

Leave out a part the kit does not need. Results go to `runs/`, which git ignores.

## Rules

`python3 tools/ci/check_open_kits.py` runs in CI:

- Nothing else in `kits/` is tracked, and no file names a private kit.
- The PDK and every file with a licence tag use a licence from `ALLOWED_LICENCES` in
  that script. A file taken from another project keeps its copyright line and gets an
  `SPDX-License-Identifier`, and the licence text is in `LICENSES/` of the kit. A file
  without a tag is under the repository licence.
- No PDK data: no layout, timing, netlist, technology or rule files, no cell models.
  The flow fetches the PDK at the revision in `kit.json`. An empty `(* blackbox *)`
  declaration of a cell is allowed.
- No file that `.gitignore` bans, no links, no binaries except `.png` and `.jpg`.
- No name of a closed foundry and no absolute local path.

The check cannot see a copied file whose licence text was removed. Review new files.

## Start a new open kit

1. Copy `template/` to `kits/<kit>/` and fill in every `<...>`.
2. Copy `sky130/synth.sh` and put the clock gate cell of the new library in it.
3. Copy `sky130/.gitignore`.
4. Name the kit in `.gitignore` and in `PUBLIC` in `tools/ci/check_open_kits.py`.
5. Add the new `synth.sh` to `//verification/opensource_sim/isa:source_list_sync_test`, which keeps
   the source lists equal.
6. Run the flow, write the result in the README and run the check.

The template itself has not been run on a second process yet.
