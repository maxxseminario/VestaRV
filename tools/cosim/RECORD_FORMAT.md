# Lockstep record format

The trace format in which the RTL (`hdl/common/vesta/vesta_tracer.vhd`) and the reference model are
compared, and the rules of the comparison. The reference is **Spike
`3d8eb089bd289c59dcb506f197a172e02beb7b5b`** (`1.1.1-dev`); every statement about Spike below was
checked by running that build or reading its source, and may not hold for another commit.

The format is frozen. A change is a numbered amendment (A1 to A18, [§12](#12-amendment-index)), and it
never silently changes the meaning of an existing field. `compare.py`, `mk_inject.py` and the trace
header cite the sections and amendments by number, so keep both stable. Tools and commands:
[`README.md`](README.md).

## 0. Wire format

One event per line: ASCII, fields separated by one space, LF, no trailing space. Numbers are lowercase
hex without `0x`, at a fixed width. A line that starts with `#` is a comment; the comparator does not
compare it.

```
R <hart> <cycle> <pc> <insn> <rd> <rdval>
M <hart> <cycle> <L|S> <addr> <size> <data>
C <hart> <cycle> <csr> <val>
T <hart> <cycle> <cause> <epc> <tval> <priv>
X <hart> <cycle> <kind>
```

| Field | Digits |
|---|---|
| `hart`, `rd` | 2 |
| `cycle`, `pc`, `addr`, `epc`, `tval`, `rdval`, `val`, `data`, `cause` | 8 |
| `insn` | 4 for a 16-bit instruction, 8 for a 32-bit one |
| `csr` | 3 |
| `size`, `priv` | 1 |
| `kind` | A lowercase keyword |

- **Order per retire**, on both sides: `R`, every `M L`, every `M S`, every `C`, then `T` or `X`. This
  is Spike's own print order, so the two streams compare as one flat sequence.
- **`cycle` is never compared.** On the RTL side it is the tracer's free-running count, on the Spike side
  the retire number from 0, because Spike's log has no cycles. It helps to find the place in a waveform.
- **An `x` digit** in an RTL record means that at least one of its four bits was not 0 or 1 (A5). A record
  with an `x` is never a match and is never skipped silently: the comparator reports INVESTIGATE. The
  only relaxation is the allowlist of [§10](#10-comparator-rules).
- **A tainted compared field is followed by its bit mask** (A10), on the line below its record:
  `# XBITS <hart> <cycle> <field> <mask> <defined>`. `mask` has a 1 at each undriven bit and `defined` is the
  value with those bits at 0, both as wide as the field. It applies to `pc insn rd rdval addr data csr val`,
  not to `T` and `X`. It adds information and changes no verdict; a clean trace has no such line.

## 1. `R`: retire

One record per **architectural instruction retired**, never one per FSM state.

- `pc` is the address of the instruction and `insn` its encoding at its own width. Zero-extending a
  compressed `a011` would make it look like the 32-bit `0000a011`.
- `rd` and `rdval` are the committed integer register write; `00` and `00000000` when there is none.
  Neither side logs a write to `x0`, so `rd` = `00` always means "no write".
- The tracer samples the write **port** of the register file (`reg_write`, `rf_a3_addr` and `Result` in
  `datapath.vhd`), not the controller's intent, so a phantom write shows up.
- **Second write port.** The register file has a separate path into `x2`. The final stack pointer of a
  Zcmp sequence is committed through it and is recorded as `rd` = `02`. The `sp` update of an interrupt
  entry or an `iret` belongs to `T` or `X`, not to an `R` record.
- **Several registers in one instruction** (`cm.pop*`, `cm.mv*`; A2) give consecutive `R` records with the
  same `pc` and `insn`. The comparator sorts such a run by `rd`, because Spike prints the writes in
  numeric order on one line.

Spike's line is `core%4d: %1d <pc> (<insn>)[ x%-2d <val>]…`. It pads single-digit register numbers with a
second space, so split on runs of whitespace, not on columns.

**Compared:** `pc`, `insn`, `rd`, `rdval`.

## 2. `M`: committed memory transaction

`addr` is a **byte** address, `size` is 1, 2 or 4 bytes, and `data` is right-justified. An instruction
fetch is not an `M` record. An AMO gives two records for one retire, `L` first.

**Spike side.** A load prints ` mem 0x<addr>`: no data and no size. A store prints
` mem 0x<addr> 0x<data>`, where the width of the data field is the size: 2 digits for 1 byte, 4 for 2, 8 for 4.

**RTL side.** The bus has active-low byte-lane enables. For a store:

- `size` is the number of active lanes;
- `addr` is `data_addr` with its low two bits replaced by the lowest active lane;
- `data` is `write_data` under the active lanes.

For a load, `size` comes from `funct3` of the held instruction (A4).

- **Address (A3).** The address is the `data_addr` output in the cycle that issues the transaction, never
  `ALU_result` or `rs1_value`: an AMO with `rd` = `rs1` has overwritten `rs1` before its store. When the FSM
  presents the same read again (`AMO_READ`, `LR_READ`) the tracer drops the repeat only if the address
  equals the logged one, and otherwise writes `# ADDRMISMATCH` and logs it. A state alone never
  suppresses a record.
- **Load data (A6)** is the **raw 32-bit bus word**, before byte selection and sign extension. The bytes of
  a load of `size` at `addr` are `word[8*(addr mod 4) + 8*size - 1 : 8*(addr mod 4)]`. It is not compared,
  because Spike logs no load data, but it is the source for MMIO injection. A `# NODATA` line marks a load
  whose data field was never filled; an injector must refuse such a load, never inject 0.
- **Failed `sc.w` (A16).** The core drives the write enables on its local reservation check, and `resv_unit`
  suppresses the write when the global check fails. Such a store never commits. With `sc_fail_ext` = 1 in
  `SC_CHECK` the tracer writes `# SCGHOST` instead of an `M S` record. If `sc_fail_ext` is `x` it writes
  `# SCGHOSTX` and keeps the store, because a kept ghost is caught later and a dropped real store is not.
  The port defaults to 0, so an unconnected tracer drops nothing.

| Field | `L` | `S` |
|---|---|---|
| `addr` | compared | compared |
| `size` | debug only | compared |
| `data` | debug only | compared |

A load is still checked through `rdval` of its retire. What the reference cannot check is the raw bus data
and the byte lanes of a load.

## 3. `C`: committed CSR write

Spike prints CSR writes as extra fields on the retire line, ` c<decimal address>_<name> 0x<val>`. The parser
turns the decimal number into 3 hex digits and drops the name.

- **Classify each field by its prefix, never by its position.** Spike prints the fields in the numeric
  order of `(number << 4) | type`, so `c1_fflags` comes before `x20`.
- **Trap entry writes are invisible in Spike.** `take_trap()` writes `mepc`, `mcause`, `mtval` and `mstatus`
  into a log that is cleared before the next line is printed. So a `C` record exists only for a write that
  belongs to a retiring instruction: `csrrw`, `csrrs`, `csrrc` and their immediate forms, the `mstatus`
  update of `mret`, and the flags below. Trap writes belong to `T`.
- **The test is "an instruction retires on this edge" (A1)**, never "the FSM is in state X". CSR write
  activity on any other edge is written as `# CSRLEAK`, which is not compared.
- **Floating-point flags (A17).** With Zfinx a retiring floating-point instruction ORs its exception flags
  into `fflags`, and the RTL writes a `C 001` record with the value **after** that update, for single-cycle
  and multi-cycle instructions alike. Spike writes the field only when the instruction raised a flag; the
  `zfinx-fflags` amendment of the comparator reconciles this. A flag update on a non-retire edge is
  `# FPFLAGSLEAK`. An unconnected tracer writes no `C 001` at all, which shows at once as a missing record.

**Compared:** `csr`, `val`.

## 4. `T`: trap entry

Written by the RTL side only. `cause` is the full 32-bit `mcause`, interrupt bit included, and `priv` the
privilege level entered. A trap entry is not a retire.

**Spike's log contains no trap information.** A trapping instruction prints no line, and a run can then end
silently with exit code 0. Therefore:

1. A log that ends early is never proof that the test ended. "Spike ended while the RTL continues" is a
   divergence to investigate.
2. A `T` record inside the window of a plain comparison is reported as a control-flow divergence.

The two delivery paths differ:

| Path | `cause` | Memory traffic |
|---|---|---|
| Standard (`MTRAP_SV`, `MTRAP_JUMP`, `MTRAP_RET`) | `mcause` | None |
| Legacy (`IRQ_SV`, `IRQ_JUMP`) | Always `8000007f`; `tval` is the vector entry | Pushes the return PC at `sp-4` |

- The legacy push is `# IRQPUSH <hart> <cycle> <addr> <size> <data>`, not an `M` record (A7): Spike has no
  counterpart and no retire owns it. The tracer checks that its address equals the new stack pointer and
  otherwise writes `# IRQPUSHBAD`. A comparison that includes interrupts must replay the push into the
  memory of the reference, because the ISR reads it back.
- The interrupt source of a legacy trap is `(tval - 0x8000) / 4`: 83 is CLINT msip, 84 CLINT mtip, 85 meip
  (`IRQB_CLINT_MSIP`, `IRQB_CLINT_MTIP`, `IRQB_EXT_MEIP` in `MemoryMap.vhd`).
- `cause`, `epc` and `tval` become compared (A8) only when the reference runs in a harness that writes its own
  `T` records **and** the chip uses standard delivery (`ENABLE_TRAPCSR`). The legacy form stays uncompared
  and delimits the ISR window of [§9](#9-realigning-the-reference).

## 5. `X`: control events

`kind` is `mret`, `iret`, `wfi_enter` or `wfi_wake`. Written by the RTL side only and not compared: Spike logs
`wfi` and `mret` as ordinary retires, which `R` and `C` already cover.

- The stack pop of `iret` is `# IRETPOP <hart> <cycle> <addr>`, not an `M` record (A7). Its address must equal
  the stack pointer; otherwise the tracer writes `# IRETPOPBAD`. The popped word is not logged: `epc` of the
  `T` record and the next `pc` prove it.
- **`iret`, `ignite` and `extinguish` do not exist in Spike**, which takes an illegal-instruction trap on
  them. A test that uses them needs the realignment of [§9](#9-realigning-the-reference).

## 6. `hart`

The low 8 bits of `hart_id`. Spike prints the hart in decimal; the parser writes it in hex. Each hart is
compared on its own. The order of memory accesses between harts is never compared.

## 7. Spike's address space

Spike reserves two low regions that collide with the VestaRV boot ROM:

| Range | Use | Can it be removed |
|---|---|---|
| `[0x0, 0x1000)` | Debug Module | No |
| `[0x1000, 0x2000)` | Reset vector stub and device tree | With `--disable-dtb` |

With the device tree the log starts with five instructions at `0x1000` to `0x1010`. The standard command uses
`--disable-dtb --pc=<entry>`, so the log starts at the entry PC. A run that includes the boot ROM cannot do
this, so aligning the two streams stays the job of the comparator.

## 8. Compared and debug-only fields

| Record | Compared | Not compared |
|---|---|---|
| `R` | `pc` `insn` `rd` `rdval` | `cycle` |
| `M L` | `addr` | `cycle` `size` `data` |
| `M S` | `addr` `size` `data` | `cycle` |
| `C` | `csr` `val` | `cycle` |
| `T` | None, except under A8 | All |
| `X` | None | All |

`hart` selects the stream.

## 9. Realigning the reference

The reference cannot take a legacy interrupt, sleep on `extinguish`, or see another hart. `mk_inject.py`
derives a script from the RTL trace, and `vesta_ref` applies it. `<index>` counts the retires of the
reference.

| Record | Effect | Amendment |
|---|---|---|
| `B <index> <pc>` | Sets the PC | |
| `S <index> <addr> <size> <data>` | Replays a store made inside a skipped window | |
| `G <index> <rd> <val>` | Sets register `rd` (2 hex digits) | A12 |
| `P <index> <addr> <size> <data>` | Plants a value in RAM before the retire that reads it | A13 |
| `F <index>` | Clears the load reservation, so the next `sc.w` fails | A14 |

### Windows (A11)

A window (bracket) opens on a `T` record or on `X wfi_enter` and closes on the matching `X iret`. It is taken
out of the comparison. A hart that is woken from sleep retires its `extinguish` (`0000100b`) at the wake edge,
so that retire, the push, the ISR and the pop are all inside one window. A hart that sleeps forever ends its
trace with `X wfi_enter` and no retire; `--stop-before-sleep` cuts the stream there.

### Registers (A12)

The boot ROM's loader ISR does not restore registers, so the reference must take over the last value the ISR
wrote to each one. These writes are **asserted, not verified**. No test has been found that depends on them:
five windows compared equal with `--no-reg-replay`. Treat `G` as a precaution, not as proven coverage.
`x2` after `iret` is the `# IRETPOP` address + 4 (A18), because the hardware's own push and pop are not `R`
records.

### Planted loads (A13)

A load from the memory that other harts can write is served by writing the value into the RAM of the
reference just before the retire that consumes it.

- The window is the NPU staging RAM and the shared bulk RAM. It must be derived from the constants in
  `MemoryMap.vhd` (`--plant auto`), never written down a second time.
- It is a write to RAM and not an MMIO callback, because Spike raises an access fault on `lr.w` and `sc.w`
  to a callback region.
- This gives up the origin of a shared value: a lockstep run takes it as true.
- Loads inside a skipped window are dropped from the replay list, because the reference never asks for them.
  Each one is written as `# BRACKET <n> DROPPED L <addr> <size> <data>`, with a census line per window.

### Failed `sc.w` (A14)

An isolated reference never loses its reservation to another hart, so every failure must be forced.
**Whether an `sc.w` succeeded is asserted, not compared**, and so is its `rd`, which decides whether an `F` is
written. What is compared:

1. the address, which the reference computes itself;
2. that a successful `sc.w` has its `M S` record;
3. everything downstream: later loads, the retry loop, the final value.

An `sc.w` that fails and still writes memory would **not** be caught at the `sc.w`, only downstream. The
directed tests `shlrsc` and `shcount` check for it by their end state, so run them as well as lockstep.
Atomicity itself is taken as true by the method; proving it is the task of the `resv_unit` properties in
`verification/formal/`.

### Executing the ISR (A18)

`--isr-exec` makes the reference execute the body of an eligible ISR window and the comparator compare it.
Only the hardware entry and exit stay realigned:

```
entry  S <i> <push addr> 4 <epc>   G <i> 02 <push addr>   B <i> <T.tval>
step   B <k> <pc of the retire after an ignite>
exit   G <j> 02 <pop addr + 4>     B <j> <resume pc>
```

`<index>` then also counts the retires of the body. Loads from unmodelled regions stay in the injection list
as an ordered segment of the window, loads from the planted window become `P` records, and a failed `sc.w`
becomes an `F`.

`compare.isr_exec_reason` is the only definition of an eligible window, and `mk_inject.py` uses it too: the
window is closed, has a `T`, has no nested window and no `x`, has its `# IRQPUSH` and `# IRETPOP`, is followed by
a retire (as is the window before it), starts at the vector, and contains no custom instruction except
`ignite` (`0200100b`). An ineligible window is skipped as before and the reason is printed. The vector, the push,
the pop and every MMIO value, the CLAIM id included, stay asserted.

### A11-A14 application order at one retire index

The order is fixed:

1. `S` and `P`: memory;
2. `G`: registers;
3. `F`: the reservation;
4. `B`: the PC, always last, so that the stored return PC lands before the PC it implies.

Only the position of `B` can be observed. A plant writes RAM directly and cannot break a reservation, so the
order of `P` and `F` is a convention that keeps scripts reproducible, and no test can prove it.

`B`, `S` and `G` are logged one line each. `P` and `F` are only counted, as `plants=<applied>/<total>` and
`scfails=<applied>/<total>`, because one hart of one test can have about 29,000. A plant that was never
consumed is a loud warning: it means that the reference read stale RAM.

## 10. Comparator rules

**Allowlist for undriven reads (A9).** The boot ROM reads two undriven MMIO words, and a run that includes
the boot would stop on them. `compare.py --x-allow` takes a file with one `<pc> <addr>` pair per line. For a
record whose `pc` (`R`) or `addr` (`M`) is listed, an `x` digit matches anything; every defined digit and the
field width must still match. Each use is counted and printed. This is not a switch to skip `x`.

| PC | Address | Source | Observed |
|---|---|---|---|
| `00000070` | `00004000` | GPIO0 `PxIN`, undriven pads | `000000bx` |
| `00000198` | `0000420c` | SPI0 receive buffer before a transfer | `000000xx` |

**Substitution on the injection side.** `mk_inject.py --allow-x` gives the reference a concrete value for such a
read, and must be kept consistent with the list above. The forms are `<n>:<addr>:<val>` for one exact ordinal,
`*:<addr>:<val>` for the first tainted read at an address and `*N:<addr>:<val>` for the first N. There is no unlimited
form on purpose: read N+1 is refused with exit 5. Where the trace has an `XBITS` mask, the value is checked
against it: it may fill undriven bits only, and a value that contradicts a driven bit is refused.

**Failed `sc.w` in old traces (A15).** Traces from before A16 have an `M S` record for a store that never
committed. The comparator drops an `M S` that directly follows an `sc.w` retire with nonzero `rd`. If `rd` is
tainted or `x0`, nothing is dropped and the case is printed as INDETERMINATE. The store of a successful `sc.w`
is always compared, and a missing one is a divergence. Every drop is counted per `(pc, addr)`. On a trace whose
header names A16 the count must be 0; anything else means that `sc_fail_ext` was `x` or is not connected.
`--no-a15` switches the rule off as a negative control.

## 11. Comment lines from the tracer

| Tag | Fields after `<hart> <cycle>` | Meaning |
|---|---|---|
| `# XBITS` | `<field> <mask> <defined>` | Undriven bits of the record above |
| `# NODATA` | Reason | The load has no valid data field |
| `# CSRLEAK` | `<state> <csr> <val>` | CSR write without a retire |
| `# FPFLAGSLEAK` | `<state> <flags>` | Flag update without a retire |
| `# SCGHOST` | `<addr> <size> <data>` | Store of an `sc.w` that failed globally; not committed |
| `# SCGHOSTX` | `<addr> <size> <data> scfe <value>` | The global result was `x`; the store is kept |
| `# SCFAILRD` | `<addr>` | An `sc.w` that failed locally presented a read |
| `# ADDRMISMATCH` | `<state> <logged addr> <addr>` | A repeated read moved to another address |
| `# LANEMISMATCH` | `<addr> <lane>` | The low address bits disagree with the lowest active lane |
| `# IRQPUSH`, `# IRQPUSHBAD` | `<addr> <size> <data>`; the bad form adds the stack pointer | Return PC pushed by the hardware |
| `# IRETPOP`, `# IRETPOPBAD` | `<addr>`; the bad form adds the stack pointer | Return PC popped by `iret` |
| `# IRETPHANTOM` | `<addr>` | Read presented by `iret` in `EXECUTE` |
| `# TRAPSTORE` | `<addr> <size> <data>` | Store while the core is stopped in `TRAP_STATE` |
| `# SLEEPEXIT` | `unarmed` | Left `SLEEPING` without a sleep instruction |
| `# BUFOVF` | `mem` or `rd` | A tracer buffer was full and a record was lost |

The file starts with `# vesta_tracer TRACE_ENABLE=true …` and a line that names the amendments the tracer
implements (`format RECORD_FORMAT.md A1-A7,A10,A16,A17`), so a consumer can tell old traces apart.

## 12. Amendment index

| Amendment | Subject | Section |
|---|---|---|
| A1 | `C` only on a retire; `# CSRLEAK` | 3 |
| A2 | Several `R` records for one instruction | 1 |
| A3 | Address from `data_addr`; suppression bounded by equality; `# SCFAILRD` | 2 |
| A4 | Load `size` from `funct3`; `hart` is 8 bits | 2, 6 |
| A5 | `x` digits are never a match | 0 |
| A6 | Load `data` is the raw bus word; `# NODATA` | 2 |
| A7 | `# IRQPUSH` and `# IRETPOP` leave the compared stream | 4, 5 |
| A8 | `T` compared under standard delivery | 4 |
| A9 | Allowlist for undriven reads | 10 |
| A10 | `# XBITS` | 0, 10 |
| A11 | Windows that open on sleep | 9 |
| A12 | Register replay | 9 |
| A13 | Planted loads; dropped loads of skipped windows | 9 |
| A14 | Forced `sc.w` failure | 9 |
| A15 | Ghost stores in old traces | 10 |
| A16 | `# SCGHOST` at the source | 2 |
| A17 | `C 001` carries the committed flags | 3 |
| A18 | ISR execution; `x2` after `iret` | 9 |

**Open limit.** `rv32ui-p-afsel` cannot run in lockstep. It branches on bit 0 of 514 GPIO reads whose upper
bits are undriven, and no substitution policy covers them.
