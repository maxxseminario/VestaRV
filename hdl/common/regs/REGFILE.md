# `periph_regs`: the shared register file

`hdl/common/periph_regs.vhd` implements the memory-mapped register protocol of the peripherals: address
decode, byte-lane writes, the registered read mux, the write-1 actions and the access strobes. A peripheral
instantiates it with the tables of its generated `<block>_regs_pkg` and keeps only its datapath. The tables
come from `hdl/common/regs/rdl/<block>.rdl`. The bench is `hdl/common/tb/periph_regs_tb.vhd`.

## The bus

| Signal | Active | Meaning |
|---|---|---|
| `ClkMem` | rising | Clocks writes, strobes and the read register |
| `resetn` | low | Asynchronous; loads the reset values |
| `EnMemPeriph` | low | Selects the peripheral |
| `WEn(3:0)` | low | Byte-lane write enables; `"1111"` is a read |
| `MABPart(7:2)` | | Word in the 256-byte window |
| `wdata`, `rdata_out` | | 32-bit data; the read is registered |

An access takes one cycle. `MCU.vhd` connects `ClkMem` to the ungated `mclk`, so it runs all the time.

```
                 ___     ___     ___
 ClkMem      ___|   |___|   |___|   |___
 EnMemPeriph ____                    ____
                 |__________________|
 MABPart     ----<      slot       >-----
 WEn         ----<  lanes / 1111   >-----
                          ^         ^
                          |         `- held strobes retire on deselect
                          `- T: storage written, strobes set, rdata_out registered
 rdata_out   ========< word read at T >====
```

**T, the one rising `ClkMem` edge inside the select window, is the whole timing of the protocol.**

- Never clock a flop from `EnMemPeriph` or from anything derived from it.
- `rdata_out` holds the selected word as it was at T, captured by one flop from one row. It is never a
  mixture of two instants.
- While the peripheral is deselected, the read mux points at `WORD_BASE`, so `rdata_out` shows word 0.

## Volatile words

A value that another clock domain owns must reach `ClkMem` before it drives `hw_rd`. `periph_regs` contains
no crossing; the peripheral chooses one by the shape of the word:

| Shape of the word | Crossing |
|---|---|
| Already in the `ClkMem` domain | Read it directly |
| Independent flag bits | `work.sync`, `DEPTH = 2`, one bit per flag |
| A data word that an event publishes (receive buffers, captures) | The source flips a toggle when it writes the word. The toggle crosses on `work.sync`, and a `ClkMem` flop copies the whole word on its edge |
| A counter that changes every cycle (`TIMxVAL`) | Gray code on `work.sync`, then one decode register |
| A binary word that must not cross bit by bit (`NFCSTATE`) | A four-phase handshake: the source holds the word until the destination has copied it (`nfc_state_sync.vhd`) |

A read is therefore about two `ClkMem` edges old, but always consistent. Two cases need more:

- **A launch that firmware polls.** `BUSY` must read 1 on the access right after the write that starts a
  transfer. OR a launch-pending flag in the `ClkMem` domain into the read until the launch has come back
  through the synchronizer. `I3C.vhd` and `OneWire.vhd` have examples.
- **A write-1-to-clear flag that firmware reads back.** Keep the flag in the `ClkMem` domain with
  `hdl/common/w1c_flags.vhd`, which brings the events over, clears in the access cycle and lets an event that
  meets a clear win. A flag that stays in its own domain must be masked in the read until the clear has
  travelled there and back (`SPITEIF` in `SPI.vhd`).

### A held strobe is only as wide as the fabric's select

With `STROBE_HOLD = true` a strobe ends when `EnMemPeriph` goes high, so its width is set by the fabric and not
by this module. The arbiter ends its own strobe on the same `mclk` edge at which the slave captures. A block
with the raw select therefore gets a held strobe that can be too short to act.

- **Do not rely on a held strobe to reach an asynchronous pin or another clock domain.** Arm a `ClkMem` flop
  from `acc_hit` or `wr_hit`, which are valid at T, and use its level for two `ClkMem` cycles, or flip a
  toggle that crosses on `work.sync`. `DMA.vhd` arms toggles; `SYSTEM.vhd` uses two-cycle levels.
- **A level on an asynchronous set or clear uses registered stages only.** The combinational hit follows every
  glitch of the bus, and an asynchronous pin acts on a glitch.
- The registered `w1c_hit` rises after T and can end on deselect, so with `STROBE_HOLD` no `ClkMem` edge is
  certain to sample it high.
- `CAPTURE_CLOCK` in `platform/common/python/mcu_vhd.py` lists the blocks whose select is registered again on
  the falling `mclk` edge. That moves the select away from the capture edge. Do not empty the list without a
  gate-level simulation at zero delay.

## Generics

| Generic | Per | Meaning |
|---|---|---|
| `NWORDS`, `WORD_BASE` | block | Words in the window, and the first one. `WORD_BASE + NWORDS <= 64` is asserted |
| `RSTVAL IMPL W1C WOSET WOT PULSE RCLR HWOWN` | bit | The eight generated tables, one row per word |
| `RSTVAL_OR` | bit | ORed onto `RSTVAL`, for a reset value that is a generic of the instance (GPIO, I2C). A bit outside `IMPL` fails elaboration |
| `HWALIAS` | bit | Bits that an alias word of the same block may drive, besides `HWOWN` |
| `RDTHRU` | word | The read comes from `hw_rd` and not from storage (`TIMxVAL`) |
| `WIDEWR` | word | Any enabled lane writes all 32 bits; other words merge by lane |
| `FULLWR` | word | Only a write with all four lanes counts; a partial write is dropped whole (`WDTPASS`) |
| `STROBE_HOLD` | block | How strobes end, see [Strobes](#strobes) |
| `REGISTERED_READ` | block | `false` makes `rdata_out` combinational |

The options below the tables belong to the RTL, because SystemRDL cannot express them. `word_array` comes from
`work.constants`. Do not declare a second array type: the tables would no longer fit the ports.

`REGISTERED_READ = false` is for I2C and NPU only. `MCU.vhd` registers their read data in a bridge
(`combinationalRead` in the generator), and a second register would deliver the data one cycle late.

## From property to mask

| `.rdl` property | Mask | Effect |
|---|---|---|
| `sw=rw`, `hw=r` or `na` | `IMPL` | Stored here; a lane write replaces it and a read returns it |
| `sw=r`, `hw=w` | none | Not stored; the read comes from `hw_rd` |
| `sw=w` | none | A command. Not stored at any width, reads 0; the peripheral takes it from `wr_pulse` or from `wr_hit` and `wdata` |
| `hw=w` or `rw` | `HWOWN` | `hw_we`, `hw_set` and `hw_clr` may change the bit |
| `hw=na` | none | Software only; a hook on the bit is reported |
| `onwrite=woclr` | `W1C` | `w1c_hit` for each bit written with 1 |
| `onwrite=woset` | `WOSET` | `woset_hit`, the same way |
| `onwrite=wot` | `WOT` | `wot_hit`, the same way |
| `singlepulse` | `PULSE` | `wr_pulse` for each bit written with 1; not stored. One-bit fields only |
| `onread=rclr` | `RCLR` | `rd_clr` on a read of the word |
| Reset value | `RSTVAL` | Asynchronous reset of the stored bits |

A write-only field never reaches `IMPL`, whatever its width. A wide command is not put in `PULSE` either: the
union of the action masks sizes a shared register, so a 32-bit row there would add flops.

## Ownership

`periph_regs` holds exactly the `IMPL` bits. The peripheral keeps everything else:

- flags that hardware sets, with their crossing and their rule for a set that meets a clear;
- the datapath, the state machines and every clock domain except `ClkMem`;
- read side effects other than `rclr`, such as a FIFO pop or a claim.

When a software write and hooks meet on one stored bit, the order is: lane write, `hw_we`, `hw_set`, `hw_clr`.
Hardware beats software, and clear beats set.

A hook on a bit outside `IMPL and (HWOWN or HWALIAS)` reaches no logic. An assertion that exists only in
simulation reports it: the `.rdl` and the RTL disagree about the owner of the bit, and one of them must change.

**`wr_inhibit(i)`** refuses a write to word `i`. Storage, `wr_hit`, `wr_strobe` and every write-1 action are
suppressed together; `acc_hit` still rises and reads are not affected. It is a port because the condition is
live state: `WDTCR` accepts a write only while the watchdog is unlocked. A fixed condition belongs in the tables.

## Which hook

| Hook | Valid | Condition | Use it for |
|---|---|---|---|
| `acc_hit(i)` | During the access | Selected and addressed | A side effect of reads and writes alike, or a test on one lane or on a `wdata` bit |
| `rd_hit(i)`, `wr_hit(i)` | During the access | A read; a write that passes `FULLWR` and `wr_inhibit` | A side effect that must land on the access edge |
| `rd_strobe(i)`, `wr_strobe(i)` | After the access edge | As above, one flop later | A consumer behind the access edge |

- If `ClkMem` is gated by the select, use a combinational hook. The access has only one edge, so a registered
  strobe would act one bus access late.
- `wr_hit` is true for **any** lane. A block that tests one lane keeps `acc_hit(i) and not WEn(0)`; with
  `wr_hit` it would also accept a write to lane 3 alone.
- A refused or partial write raises `acc_hit` but not `wr_hit`.

## Strobes

`rd_strobe`, `wr_strobe`, `wr_pulse`, `w1c_hit`, `woset_hit`, `wot_hit` and `rd_clr` are flops set at T.

| `STROBE_HOLD` | Ends | Width | For a consumer that is |
|---|---|---|---|
| `false` | At the next `ClkMem` edge | One cycle | Clocked by `ClkMem` |
| `true` | When `EnMemPeriph` goes high | Until deselect | Level-sensitive in another clock domain, within the limit [above](#a-held-strobe-is-only-as-wide-as-the-fabrics-select) |

The two are not interchangeable. A held strobe may end before the consumer's next `ClkMem` edge, and the event is
lost; a one-cycle pulse on an asynchronous clear is wider than a held strobe.

## Special layouts

**Gaps.** Tables have one row per word, not per register. A block with gaps (SYSTEM, EVFAB) gets an all-zero row
named `_reserved_<word>` for each missing word. It stores nothing, reads 0 and costs only its two strobe
flops. `WORD_BASE` moves the whole window and is not for gaps.

**Alias words.** A set, clear or toggle alias is a word without storage whose action the peripheral connects to
the hooks of the storage word. If the storage word is `hw=r` in the `.rdl`, as in EVFAB, name its bits in `HWALIAS`.
Use `HWALIAS` for nothing else: a hook that really belongs to hardware goes in the `.rdl`. The registered actions
reach the storage word one `ClkMem` edge after the access. If `ClkMem` is gated by the select, use a
combinational hook instead.

**Register sets that depend on a generic.** For CLINT, MUTEX, PWRCTRL and PINMUX the package declares the word
count and the eight tables as **functions** of the generics of the block:

```vhdl
constant NW : natural := NWORDS(NHARTS, MTIME_W, CMP_W);
...
generic map (NWORDS => NW, RSTVAL => RSTVAL(NHARTS, MTIME_W, CMP_W), IMPL => IMPL(NHARTS, MTIME_W, CMP_W), ...)
```

The calls fold at elaboration and cost no hardware, and each block keeps one tracked package. The layout recipe
is in `_REGFILE_FN` of `platform/common/python/rdl_vhdl.py`. `_checkRegfileFn` compares it with the `.rdl` at
every listed configuration, and a mismatch stops the generation.

**Blocks that cannot use the module.** IRQROUTER has registers up to word 523, and the window is 64 words. The
Debug Module is on the DMI, not on this bus. The same limit caps CLINT at 20 harts, which `clint.vhd` asserts.

## Moving a block to `periph_regs`

1. For each word, write down which bits software stores, which bits hardware drives, which reads are
   asynchronous, and what an access does besides storing.
2. Add the block to `_REGFILE` in `rdl_vhdl.py`, or to `_REGFILE_FN` if its register set depends on a generic, and
   run `tools/bin/bazel run //platform/common/python:rdl_vhdl_pkgs`.
3. If the bench does not cover a register, add the case before the change. The bench is the oracle.
4. Replace the decode, the read mux and the strobes by one instance. Bring every volatile word into `ClkMem` as in
   [Volatile words](#volatile-words).
5. Read fields as `regs(W_x)(FIELD_MSB downto FIELD_LSB)`, without bit literals.
6. Compare `ghdl --synth` cell and latch counts before and after. There must be no latch.
7. In `platform/common/python/rdl_vs_vhdl_test.py`, set `regfile=<package>` for the block and update its
   `require` list.

Do not change `periph_regs.vhd`, `constants.vhd`, `rdl_model.py`, another block's package or
`rdl_legacy_constants.json` as part of moving a block. The last one is the frozen reference that does not depend
on the `.rdl`. A need that the module cannot meet is a change of its own.
