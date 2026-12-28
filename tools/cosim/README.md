# Lockstep comparison with Spike

Compares the commit trace of the RTL (`vesta_tracer.vhd`) with a Spike `--log-commits` log, record by record. The trace
format and the comparison rules are in [`RECORD_FORMAT.md`](RECORD_FORMAT.md).

| File | Role |
|---|---|
| `compare.py` | The comparator |
| `records.py`, `spike_log.py` | Parsers for the RTL trace and the Spike log |
| `amend.py`, `oracle_isa.py` | Amendments for optional extensions, and their choice from the resolved configuration |
| `vesta_ref.cc`, `build_vesta_ref.sh` | Reference model on the Spike library |
| `mk_inject.py` | Extracts values that the reference takes from the RTL trace |
| `disasm.py` | Disassembly for the report; never affects a verdict |
| `test_*.py` | Tests of the comparator |
| `gate/`, `check_gate_files.py` | Tracked copies of the simulation runners, and the check that compares them |

Run the scripts with a plain CPython such as `/usr/bin/python3.6`. A `python3` on `PATH` can be the wrapper of another
tool that removes quotes.

## Tests

```sh
sh tools/get_bazel.sh
tools/bin/bazel test //tools/cosim/...
```

| Target in `//tools/cosim` | Checks |
|---|---|
| `:test_compare` | The comparator, with every exit code |
| `:test_isr_bracket` | Interrupt brackets and `--isr-exec` |
| `:test_oracle_isa` | The choice of amendments against the constants in `hdl/common/` |
| `:check_dbg_trampoline_test` | The trampoline in `debug_module.vhd` against `//software/dbg_trampoline` |
| `:check_knob_classes_test` | The classification of knobs against the tests that use them |

Cases that need `xcelium/` files or `vesta_ref` skip themselves. `COSIM_REAL_SPIKE_LOG=<log of rv32ui-p-add at 0x8200>`
adds cases on a real trace. The lockstep runs need Xcelium and stay outside Bazel.

## `compare.py`

```sh
compare.py --rtl <trace> --spike <log> --entry <hexpc> \
    [--context N] [--max-records M] [--hart HH] [--count] [--amend NAME] [--quiet]
```

| Option | Meaning |
|---|---|
| `--entry` | Entry address of the ELF. Both streams start at the first `R` record with this PC; give Spike the same `--pc` |
| `--count` | Print the number of RTL records from the entry and exit with 0, without a comparison |
| `--max-records M` | Stop after M records of the window, compared or dropped by an amendment. 0 runs to the end |
| `--hart HH` | Needed when a stream holds more than one hart |
| `--amend NAME` | An amendment from `amend.py`; `oracle_isa.py` derives them from the configuration. The default chip needs none. One that is never applied is reported as VACUOUS |
| `--context N` | Records shown around a divergence, default 8 |

The verdict goes to stdout and the summary to stderr.

| Exit | Meaning |
|---:|---|
| 0 | Match: both streams ended, or `--max-records` was reached |
| 1 | Divergence, a trap record (`T`) of the RTL, or the entry was never reached |
| 2 | The RTL ended first and every record matched |
| 3 | Spike ended first. Never a success: a trapping instruction ends the Spike log silently |
| 4 | An `x` in a record inside the window |
| 5 | Error in usage or parsing, unknown record, several harts without `--hart`; no verdict |

### The exit-2 question

A healthy test never ends: both sides loop in `RVTEST_PASS`. A comparison without a limit therefore returns 2. Limit it to
the length of the RTL window, and give Spike more `--instructions` than that:

```sh
EP=$(riscv-none-elf-readelf -h "$ELF" | awk '/Entry point/{print $NF}')
N=$(/usr/bin/python3.6 tools/cosim/compare.py --rtl "$T" --spike "$L" --entry "$EP" --count --quiet)
/usr/bin/python3.6 tools/cosim/compare.py --rtl "$T" --spike "$L" --entry "$EP" --max-records "$N"
```

- The runner must check for the trace header `# vesta_tracer TRACE_ENABLE=true`. `compare.py` only warns when it is
  missing, and an old build leaves an old trace.
- `cycle` is never compared. Loads are compared by address only, because Spike logs no load data. Writes to FPRs are
  counted, not compared.
- Records with `x` before the entry are counted. Two are normal; look into any other number.

## Interrupt handlers

`BRACKET_ISR=1` leaves the whole window of a legacy interrupt handler out of the comparison. `ISR_EXEC=1` in addition
makes the reference execute the body and compares it; only the hardware entry and the `iret` stay out. The reference takes
the MMIO loads of the window from the trace. Both are off by default.

```sh
MULTIHART=1 COSIM_BOOT=1 BRACKET_ISR=1 ISR_EXEC=1 TESTS_FILE=cosim_sh_tests.txt ./xrun_cosim.sh
```

## Runners (`gate/`)

The runners and test lists execute in `xcelium/`, which git ignores. `gate/` holds the tracked copies, and `GATE_FILES` in
`check_gate_files.py` maps one to the other.

```sh
/usr/bin/python3.6 tools/cosim/check_gate_files.py            # 0 equal, 1 different, 2 missing file or variable
/usr/bin/python3.6 tools/cosim/check_gate_files.py --restore  # gate/ to xcelium/, for a fresh clone
/usr/bin/python3.6 tools/cosim/check_gate_files.py --update   # xcelium/ to gate/; commit with the change
```

`--restore` overwrites a file that differs only with `--force`. Set `$VESTA_PAD_MODEL` and `$VESTA_STDCELL_MODEL`, the
Verilog models of the process kit, in `cdspaths.sh`.

Negative control, about 2 minutes:

```sh
source cdspaths.sh
bash tools/cosim/gate/negctrl_RERUN.sh
```

GOLD must give `exit=0 plants=9281/9281`. PERTURBED must give `exit=1`, with the divergence at compared record 50154.
