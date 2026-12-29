# A new chip and a new peripheral

Two recipes. The first configures a chip and proves that it generates, elaborates and boots. The
second adds a peripheral: register description, RTL, bench and TRM chapter. Each step names the
test that catches a mistake in it.

Run every command from the repository root, after `sh tools/get_bazel.sh`
([building.md](building.md)).

---

## A chip of your own

### 1. Copy a configuration

```bash
cp platform/common/config/asic_default.json platform/common/config/mychip.json
```

`asic_default.json` is one hart, no orchestrator, and the smallest configuration
that goes through synthesis, place-and-route and LVS. For an FPGA, start from
`fpga_default.json`, which has nothing without an FPGA counterpart. Every key is
optional; a missing key takes the Castalia value. An unknown key or an
out-of-range value is an error.

### 2. The knobs that matter

The full list is `_CONFIG_SCHEMA` in `platform/common/python/generate.py`; the ISA
keys are in [isa.md](isa.md), the peripheral keys in [peripherals.md](peripherals.md).

| Knob | What it does | What to know |
|---|---|---|
| `numHarts` | Hart and tile count | 1, 4 and 5 are the verified counts. Any other value gives unproven RTL, and the generator says so. 18 (Argus) generates but no longer elaborates: `hdl/common/hart_tile.vhd` asserts `RamSize = 8192`, and the Argus configurations set a 16 KiB TCM |
| `orchestrator` | Hart 0's shape | `true` = hart 0 is the always-on soft `orch_tile` and harts 1..N-1 are gateable channel tiles, on memory map v2. `false` = every hart a hardened `hart_tile` |
| `isa.*` | The instruction set | `isa.minimalTiles` gives harts 1..N-1 a smaller ISA than hart 0; see [hart classes](isa.md#hart-classes) for what that means for software |
| `memory.*` | `romSize`, `tcmSizePerHart`, `sharedBulkRamSize`, `npuStagingRamSize`, in bytes | The schema checks range and step only. `tcmSizePerHart: 4096` passes it and then fails in `ChipGenerator.py` with `PROGADDR_IRQ must be located in RAM, not in the interrupt vector table`; 8192 is the only value that generates and elaborates |
| `peripherals.*` | Which blocks exist | A dropped instance's window reads zero, its interrupt vectors become reserved gaps because the numbering is frozen, and its pins revert to plain GPIO |

`package.model` sets the pad ring, which cannot be configured pin by pin. Only
`castalia-lqfp100` bonds the JTAG port.

### 3. Generate

```bash
make -C platform/common generate CONFIG=config/mychip.json
```

This validates the configuration, compiles the new `MemoryMap.h` and checks the names in the TRM
chapters against the register map. A failure stops the run.

The output is in `platform/common/out/`. The tracked `ChipConfig.resolved.json` and `PadRing.json`
in `platform/common/config/` describe the default chip and do not change; the ones for your chip are
in `out/config/`. Run `make -C platform/common generate` to put `out/` back to Castalia.

### 4. Prove it

A new configuration first needs two Bazel rules:

- a `chip_artifacts` target in `platform/common/BUILD.bazel` that names `config/mychip.json` (copy
  `chip_artifacts_asic_default`, and `asic_default_generation_test` with it);
- a package in `verification/opensource_sim/` (copy `verification/opensource_sim/asic_default`; its `defs.bzl` puts the
  generated files into the shared analysis order).

`asic_default` has them already:

```bash
tools/bin/bazel build //platform/common:chip_artifacts_asic_default
tools/bin/bazel test //platform/common:asic_default_generation_test
tools/bin/bazel test //verification/opensource_sim/asic_default:asic_default_elaborate
tools/bin/bazel test //verification/opensource_sim/asic_default:asic_default_boot
```

| Target | Proves |
|---|---|
| `chip_artifacts_*` | The configuration generates from a clean tree |
| `*_generation_test` | Every output is there and parses |
| `*_elaborate` | The hierarchy binds, and the size assertions in `MCU.vhd` and `hart_tile.vhd` hold |
| `*_boot` | The chip starts from the real boot ROM and prints the banner of the ROM monitor on UART0, so the arbiter, the TCM and a pad work |

### 5. Where the outputs are

`platform/common/out/` is gitignored. The Bazel build puts the same tree under
`bazel-bin/platform/common/chip_artifacts_<name>/`.

| Path | What |
|---|---|
| `out/hdl/MCU.vhd`, `MemoryMap.vhd`, `riscv_tb.vhd` | The generated RTL and its bench |
| `out/software/include/MemoryMap.h`, `periph.S`, `core_features.h` | Firmware headers |
| `out/linker-scripts/memory.x`, `periph.x`, `*.txt` | Linker regions and symbols |
| `out/pnr/chip_top_padring.tcl` | The pad ring as ordered per-side lists |
| `out/web/chip_data.js`, `MemoryMap.json` | Machine-readable chip data |
| `config/MemoryMap.json` | The machine-readable memory map |
| `out/config/ChipConfig.resolved.json`, `PadRing.json` | The resolved knobs and the pad ring |
| `platform/common/latex/TRM/` | The TRM LaTeX project for exactly this configuration |

---

## Add a peripheral

Start from the skeleton in `hdl/common/regs/templates/`: `skel.rdl` (a control
register with a strobe field, a status register with a hardware-set write-1-to-clear
flag, and a data register), `SKEL.vhd` (an entity on `periph_regs` using exactly
those hooks) and `SKEL_tb.vhd` (a bench on the shared BFM covering byte lanes,
the strobe and the W1C). Copy the three, rename `SKEL`/`skel`/`SKELx`
throughout, and put each file where the step below says.

```bash
tools/bin/bazel test //hdl/common/regs/templates:skel_smoke
```

This test generates the package of the skeleton, compiles `SKEL.vhd` against it and runs
`SKEL_tb`. The skeleton is in no registry, so it cannot get into a chip by accident.

### 1. Write the `.rdl`

Add `hdl/common/regs/rdl/<block>.rdl` beside the others. The VHDL package, the C header, the memory
map and the TRM table all [come from it](peripherals.md#register-flow). Leave reserved bits out.
Write `vesta_access` on every field; it must match the standard properties.

**The gate.** `rdl_model.py` re-derives `vesta_access` from the
`(sw, hw, onwrite, singlepulse)` tuple and refuses to compile a file where the two
disagree, naming the field; a SystemRDL warning is promoted to an error;
`//tools/rdl:peakrdl_export_test` proves the description is valid SystemRDL that
stock PeakRDL exporters consume.

### 2. Register it

Five rows, all of them in lists that already exist.

- `platform/common/config/rdl.json`: one entry under `peripherals`, with
  `rdl: true`, `source`, `top`, `registerPrefix`, `bitFieldPrefix` and
  `registerSource: "rdl"`. This is the only registry; there is no second list in
  Python.
- `hdl/common/regs/rdl/castalia.rdl`, the chip addrmap: an
  `` `include `` and one instance line at the base address the generator
  computes, with its `->vesta_vector`. The firmware header emitter reads the chip
  addrmap, so without that line `software/include/regs/<block>_regs.h` and the
  `<INST>_BASE_ADDR` / `<INST>_REGS` / `<INST>_IRQ_VECTOR` triple in
  `castalia_regs.h` are never emitted.
- `rdl_vhdl.RTL_PACKAGES` in `platform/common/python/rdl_vhdl.py`: `package`,
  `file`, `source`, `top`, `rtl`, `periph`, and `migrated: True` because a new
  entity `use`s its package from the first commit. Add `replacesMemoryMap: True`
  only if the entity reads its slot constants from `work.MemoryMap` today.
- `rdl_vhdl._DECODE`: the spelling the entity's decode uses, so adopting the
  package moves no assignment. A new block takes the house style,
  `{'style': 'strip', 'strip': '<PREFIX>x', 'prefix': 'SLOT_'}`, which emits
  `SLOT_CR`, `SLOT_SR` and so on.
- `rdl_vhdl._REGFILE`: add the addrmap name. Without it the package carries the
  scalar constants and no `NWORDS`, `reg_arr_t` or table section, and the
  entity cannot instantiate `periph_regs`.

**The gates.** `//platform/common:rdl_vhdl_pkg_test` fails when a tracked package
differs from a fresh emission by one byte, when a package flagged `migrated` is
not `use`d by its entity or one not flagged is, and when an adopted entity kept
the `work.MemoryMap` clause the package re-declares (two directly visible
declarations of one name are homographs and VHDL LRM 12.4 makes neither visible).
`//platform/common:rdl_vs_generator_test` asserts every peripheral flagged `"rdl"`
is loaded by a `_rdlRegisters()` call in `generate.py` and every such call names a
flagged peripheral. A new block needs no row in
`platform/common/python/rdl_legacy_constants.json`: that snapshot is the frozen
independent copy of a decode that existed before its migration, and a block
written description-first has none.

### 3. Regenerate the package and the header

```bash
tools/bin/bazel run //platform/common/python:rdl_vhdl_pkgs      # hdl/common/regs/vhdl/
tools/bin/bazel run //platform/common/python:rdl_regs_headers   # software/include/regs/
```

`tools/bin/bazel run //:regs` runs both and then the generator, in dependency
order. Review with `git status`: both emitters are idempotent, so a second run on
an unchanged tree produces no diff. Nothing under `hdl/common/regs/vhdl/` or
`software/include/regs/` is ever hand-edited.

**The gates.** `//platform/common:rdl_vhdl_pkg_test`,
`:regs_headers_identity_test` (byte-identical, and no stale header left behind),
`:regs_headers_vs_memorymap_test` (every base and offset equals `MemoryMap.h`'s)
and `:regs_headers_compile_test` (a translation unit using every object-like
macro compiles freestanding at `-Wall -Wextra -Werror`).

### 4. Write the entity on `periph_regs`

`hdl/common/periph/<BLOCK>.vhd`. The context clause is
`use work.<block>_regs_pkg.all;`, which REPLACES `use work.MemoryMap.all` rather
than joining it. The entity instantiates `periph_regs` with the package's
tables and keeps only its datapath: the FSMs, every clock domain but `ClkMem`, the
flags set by hardware, and the synchronizers that bring values from other clocks to
`hw_rd`.

The hooks, from `hdl/common/regs/REGFILE.md`:

| `.rdl` property | Mask | Hook |
|---|---|---|
| `sw=rw`, `hw=r`/`na` | `IMPL` | `regs(i)` holds the flop |
| `sw=r`, `hw=w` | none | the read comes from `hw_rd(i)` |
| `sw=w` | none | holds nothing and reads 0; consume it on `wr_pulse` (one bit, `singlepulse`) or on `wr_hit` plus the raw `wdata` |
| `hw=w` / `hw=rw` | `HWOWN` | `hw_we` / `hw_set` / `hw_clr` may touch the bit |
| `onwrite=woclr` / `woset` / `wot` | `W1C` / `WOSET` / `WOT` | `w1c_hit` / `woset_hit` / `wot_hit`; the flag's flop stays with the hardware that sets it |
| `singlepulse` | `PULSE` | `wr_pulse` |
| `onread=rclr` | `RCLR` | `rd_clr` |

SystemRDL cannot express four options, so they are generics of the instance:

| Generic | Meaning |
|---|---|
| `RDTHRU` | The read does not come from storage |
| `WIDEWR` | Any enabled lane writes all 32 bits |
| `FULLWR` | Only a write of all four lanes counts |
| `STROBE_HOLD` | `false`: the strobe ends at the next `ClkMem` edge, for a consumer on `ClkMem`. `true`: it ends at deselect, for a level-sensitive consumer in another clock domain. The wrong choice loses the event or widens the pulse |

`acc_hit`, `rd_hit` and `wr_hit` are combinational and valid during the access. Use them where
`ClkMem` is gated by `EnMemPeriph`: such an access has one rising edge, and a registered strobe
comes one access late. With a free-running `ClkMem`, `rd_strobe` and `wr_strobe` give the same
condition one flop later.

**The gates.** `//platform/common:rdl_vs_vhdl_<block>_test` re-derives the decode
out of the VHDL and compares it against the description; add the block to the
`for periph in [...]` list in `platform/common/BUILD.bazel` and to
`GENERIC_BLOCKS` and `_RDL_FOR` in
`platform/common/python/rdl_vs_vhdl_test.py`, with `regfile=<block>_regs_pkg` and
a `require` list of the instance's required lines. A hook wired to a bit
outside `IMPL and (HWOWN or HWALIAS)` reaches no logic, and a concurrent
assertion inside `periph_regs`, fenced with `-- pragma translate_off`, reports
that instead of dropping it silently.

### 5. Write the bench

`hdl/common/tb/<BLOCK>_tb.vhd`, on `work.periph_tb_pkg`: the `periph_bus_t`
record and `PERIPH_BUS_IDLE`, the `bus_write` / `bus_write_lanes` / `bus_read` /
`bus_write_hold` BFM, the `scoreboard` and `random_gen` protected types, and
`clock_gen`, `reset_pulse` and `time_limit`. Declare the DUT as a `component` so the
bench compiles standalone. End with exactly one planted error and
`sb.finish("<BLOCK>_TB", expected_errors => 1)`, which prints the only verdict, so a
passing run reports exactly one failure and proves the scoreboard can fail at all.
`PWM_tb.vhd` is the example to follow.

The lanes of `bus_write_lanes` are active low, like `wen`. An
undefined bit in the value under test fails `check_bit` and `check_slv` even when the
expected value holds the same undefined bit.

**The gate.** The bench is the oracle, and for a new block it is the only
independent check that the description and the RTL say the same thing. If it does
not cover a register, it does not prove that register.

### 6. Wire the source set, the bench and the synth target

- `hdl/common/tb/BUILD.bazel`: a `vhdl_source_set` naming the closure in ANALYSIS
  ORDER (`constants.vhd`, `periph_regs.vhd`, `regs/vhdl/<block>_regs_pkg.vhd`,
  then `periph/<BLOCK>.vhd`), and a `ghdl_test` with `entity`, `pass_pattern` and
  `tags = ["ghdl"]`.
- `hdl/common/synth/BUILD.bazel`: a `ghdl_synth_test` on the same source set, and
  the target added to `SYNTH_TARGETS`. Zero latches is a requirement, not an
  observation.
- The other lists that read the RTL tree, each of which wants the package
  immediately before its entity: `REGS_PACKAGES` in
  `platform/common/python/verify_stage.py`, `verification/opensource_sim/mcu/defs.bzl`,
  `verification/opensource_sim/fpga_default/defs.bzl`, and the `read_hdl` pair in the Genus
  scripts. `genus/` is gitignored, so no gate can see that last one: the rule is
  one `read_hdl` line for the package and one for the entity, in that order.

```bash
tools/bin/bazel test //hdl/common/tb:<BLOCK>_tb //hdl/common/synth:<BLOCK>
```

### 7. The TRM intro chapter

`platform/common/latex/PeripheralIntroductions/<NAME>-intro-<chip>-<date>.tex`,
named by the `latexIntroFileName` argument of the peripheral's
`PeripheralTemplate`. Sections, in this order: `Overview`, optionally
`Block diagram`, `Functional description`, `Interrupts and events`,
`Programming`, `Usage notes`. `Instances and signals` and `Registers` are
generated by `LatexUserGuide.py` and must not appear in the intro. No subsection
above the first section, and no `\caption` inside a `tabular`.

**The gate.** `check_intro_names`, which runs inside `make generate`, matches every
`\register{}` and `\bitfield{}` token against the generated memory map (with `x`,
`y`, `n` and `h` as instance, sub-unit, channel and hart placeholders), enforces
the section skeleton and rejects second-person and changelog voice.

### 8. The generator hook that places it in the memory map

In `platform/common/python/generate.py`:

- a `_CONFIG_SCHEMA` entry, `peripherals.<name>`, with its validator and a
  one-line meaning;
- a `PeripheralTemplate(...)` carrying `nameTemplate`, `description`,
  `registerPrefix`, `bitFieldPrefix`, `latexIntroFileName` and
  `latexFeatureSummary`, followed by `m.AddPeripheralTemplate(p)` and one
  `_rdlRegisters('<NAMEx>', p)` call, which is the whole register table;
- an `m.CreatePeripheral(...)` guarded by the knob, giving `nameIndex`,
  `interruptPriority`, the base address or peripheral slot, `sharedBus`,
  `clockDomain` and a `strobeNote`;
- an interrupt-vector row and, if the block is on the event fabric, its producer
  and consumer taps.

In `platform/common/hdl_templates/MCU.template.vhd` and
`platform/common/python/mcu_vhd.py`: a `--@GEN:<name>-decls@` marker and a
`--@GEN:<name>-instance@` marker, with the emitter methods that fill them. An
out-of-tree block uses the `overlay-decls` and `overlay-instance` markers and the
`mcuRegion` overlay stage instead, and touches no public file.

**The gates.** `check_mcu_vhd_test`, `check_memorymap_vhd_test`,
`check_memorymap_h_test`, `check_riscv_tb_vhd_test` and `generation_determinism_test`
hold the generated tree byte-identical to the
tracked one, so a hook that changes anything it should not fails immediately.

### The whole set, once

```bash
tools/bin/bazel run  //:regs
tools/bin/bazel test //platform/common:rdl_vhdl_pkg_test \
                     //platform/common:rdl_pkg_vs_legacy_test \
                     //platform/common:rdl_vs_generator_test \
                     //platform/common:rdl_vs_vhdl_<block>_test \
                     //platform/common:regs_headers_identity_test \
                     //platform/common:regs_headers_compile_test \
                     //hdl/common/tb:<BLOCK>_tb \
                     //hdl/common/synth:<BLOCK> \
                     //hdl/common/regs/templates:skel_smoke
tools/bin/bazel test //...
```

## Further reading

- [`hdl/common/regs/README.md`](../hdl/common/regs/README.md): the register sources and packages.
- [`hdl/common/regs/REGFILE.md`](../hdl/common/regs/REGFILE.md): the design of `periph_regs` and how
  to move an existing block to it.
- [`tools/rdl/README.md`](../tools/rdl/README.md): the SystemRDL tools, the registry and all gates.
