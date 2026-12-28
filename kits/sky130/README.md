# sky130: open-source RTL-to-GDSII flow

Takes the `vesta` core (RV32IMAC+Zb\*, multicycle) from VHDL to signoff-clean sky130 GDSII
with FOSS tools only: GHDL, Yosys, OpenROAD via LibreLane, magic, KLayout, netgen, cocotb.
Result: magic DRC 0, KLayout DRC 0, LVS 0, antenna 0, setup and hold clean at all 9 corners at
125 ns (8 MHz), worst slack +26.5 ns setup and +0.42 ns hold; 401k instances (273k of them fill),
1.64 mm² die, `sky130_fd_sc_hd`. Max slew, max capacitance and max fanout are [open](#open).

New to the tools: [from zero to a sky130 layout](GUIDE.md).
Rules for the files in this folder: [process kits](../README.md).

## Prerequisites

- GHDL ≥ 5.x (VHDL→Verilog bridge; LibreLane has no VHDL frontend).
- LibreLane 3.0.5 + sky130 PDK at the open_pdks revision pinned by that LibreLane version
  (`8afc8346…`; install with `ciel`). Image tag and PDK revision move together.
- cocotb 2.x + gcc/make for simulation.

## Run

```sh
cd kits/sky130
./synth.sh                                               # VHDL -> src/vesta.v (generated)
python3 -m librelane --pdk-root <PDK_ROOT> config.yaml   # ~2 h on 16 threads -> runs/<tag>/final/
cd sim && make                                           # cocotb smoke: results.xml + vesta_smoke.vcd
```

Verify signoff from `runs/<tag>/final/metrics.json`, not the logs: `magic__drc_error__count`,
`klayout__drc_error__count`, `design__lvs_error__count`, `route__antenna_violation__count`,
`timing__setup_vio__count`, `timing__hold_vio__count` must all be present and zero
(`check_metrics.py` enforces this in CI).

| File | Role |
|---|---|
| `kit.json` | PDK name, licence, source and pinned revision |
| `synth.sh` | Curated VHDL analysis order; swaps the behavioural clock gate for `sky130_fd_sc_hd__dlclkp_4` |
| `config.yaml` | LibreLane config; comments record the timing recipe |
| `pin_order.cfg`, `src/impl.sdc`, `src/signoff.sdc` | Pins and constraints (async `resetn` false-pathed) |
| `LICENSES/` | Licence of the two `.sdc` files, which come from LibreLane |
| `sim/` | cocotb-on-GHDL smoke test: core fetches and executes a 3-instruction program |
| `check_metrics.py` | Signoff gate on `final/metrics.json` |

## Open

`check_metrics.py` prints these counts but does not gate them, so a PASS does not cover them.

| Check | At max_ss_100C_1v60 | At nom_tt_025C_1v80 |
|---|---|---|
| Max slew, library limit 1.5 ns | 7152 pins on 504 nets, worst 6.1 ns | 585 pins on 64 nets |
| Max capacitance, library limit per cell | 497 | 56 |
| Max fanout, limit 10 | 4690 nets, all but 2 only through antenna diodes | the same |

- The design repair uses `clkdlybuf4s25_1`, a weak delay cell, as fanout buffer. It drives 357 of the 504 nets.
  Most of the others are long wires: the repair runs after placement, on estimated wires.
- Slews above 1.5 ns are outside the library tables, so delays on these paths are extrapolated.
- `RUN_POST_GRT_DESIGN_REPAIR: true` lowers the counts to 5517 and 430 only. That trial stopped after timing analysis.
- `EXTRA_EXCLUDED_CELLS: ["sky130_fd_sc_hd__clkdlybuf4s*"]` made global routing overflow at 22 percent
  utilization. Not tried yet: the same with a lower `FP_CORE_UTIL`.

## Chip

`config/sky130_mcu.json` is a whole one-hart chip on the cells of
[`hdl/sky130`](../../hdl/sky130/README.md). It simulates and synthesizes; it has no layout yet.
`synth_chip.sh` maps it to `sky130_fd_sc_hd` and prints cells and area. It needs the Liberty
files of the standard cells and of the OpenRAM macro:

```sh
tools/bin/bazel build //opensource_sim/sky130_mcu:files //software/bootrom_mp:rom_rcf
kits/sky130/synth_chip.sh <sky130_fd_sc_hd .lib> <OpenRAM macro .lib> <output directory>
```

GHDL 6.0 writes an inferred latch to Verilog without its enable. The script repairs this;
a flow that reads the GHDL output directly must do the same.

## Bazel (verification only)

The flow above is not Bazel-managed. Bazel runs the GHDL ISA regression over the same RTL,
with GHDL built from source. From the repo root (Bazel overview: [root README](../../README.md#build-and-verify)):

```sh
sh tools/get_bazel.sh
tools/bin/bazel test //opensource_sim:isa_regression     # run before a harden
```

| Target | Role |
|---|---|
| `//opensource_sim:isa_regression` | All nine ISA suites |
| `//opensource_sim:isa_rv32ui` … `:isa_rv32uzf` | One suite each (`ui um ua uc uzba uzbb uzbc uzbs uzf`) |
| `//opensource_sim/isa:rv32ui` | Per-image tests, e.g. `//opensource_sim/isa:rv32ui-p-add` |
| `//toolchains/ghdl:ghdl` | GHDL built by Bazel; independent of `GHDL_VERSION` in `physical.yml` |
| `//hdl:vhdl_sources` | All tracked VHDL (`synth.sh` uses its own subset and order) |

## CI (`.github/workflows/physical.yml`)

| Job | When |
|---|---|
| `verilog-bridge`, `sim-smoke` | Every PR / push / merge group |
| `harden` (full LibreLane + `check_metrics.py`) | Weekly, `workflow_dispatch`, `run-physical` PR label, release tags |

A tag `vX.Y.Z` runs `release.yml`: it requires a `## [X.Y.Z]` section in `CHANGELOG.md`
(used as release notes), reruns this workflow with the signoff gate, and publishes the GHDL
bridge netlist, the LibreLane signoff bundle (GDSII, netlists, `metrics.json`, reports) and
the TRM. `GHDL_VERSION` and `LIBRELANE_VERSION` in the workflow move together with this file.

## Rules for modifying the flow

- `--latches` is required: the `ClkGate` body and a latched net in `div.vhd` are intentional.
- `--no-formal` is required: GHDL writes VHDL asserts as `$fatal`, which Yosys rejects.
- A new port on `vesta` needs a line in `pin_order.cfg`, or I/O placement stops.
- The ICG swap is mandatory: with the behavioural clock gate, CTS mis-times the gated
  `clk_cpu` branch by half a period (hold WNS −38 ns). `dlclkp_1` is too weak for that branch.
- `ERROR_ON_SYNTH_CHECKS: false` waived ~66 false-positive Yosys logic loops through the
  register-file `sp_in` muxes. The current netlist reports 0.
- Fmax is limited by the core: 98.5 ns from the FSM state to the register file at the slowest corner
  (max_ss_100C_1v60), then the `data_addr` outputs. 40 ns does not close; keep `FP_CORE_UTIL` ≤ 22,
  global routing overflowed at 25.
