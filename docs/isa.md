# Instruction set

The core is RV32I with optional extensions. A chip selects them in its JSON file, for example
`"isa": {"zicond": true}`. An extension that is off is left out of the hardware, and its
instructions trap as illegal. The read-only `misa` register reports I, M, A, B, C and U.

## Always present

- The RV32I base instructions.
- The `cycle` and `instret` counters with their high halves. No configuration has `time` or
  `timeh`; reading them traps.
- Interrupts that nest, with the state saved on the stack.

## Hart classes

With `isa.minimalTiles`, hart 0 has the full ISA of the chip and the other harts are minimal tiles.
The table of the classes in Castalia is in the [README](../README.md#isa). It and the table in the
TRM come from `derived.hartClasses` in `platform/common/config/ChipConfig.resolved.json`.

A minimal tile is `rv32iac`, plus the multiplier (Zmmul) with `isa.tileMul`. It has no divider, no
Zba, Zbb, Zbc or Zbs, no optional Z extension, no user mode and no PMP. A, C, the trap CSRs and
debug stay. The tiles are copies of one macro, so the smaller class needs no second layout.

Code that more than one class runs must be built for the smaller ISA, and a program built for
hart 0 must not move to a tile. `//software/testtools:tile_isa_test` checks this on the linked
programs.

## Keys that are on by default

| Key | Effect |
|---|---|
| `isa.mul`, `isa.div` | M: multiply, divide |
| `isa.atomics` | A: LR/SC and AMO |
| `isa.compressed` | C |
| `isa.bitmanip` | Zba, Zbb, Zbc, Zbs |
| `isa.minimalTiles`, `isa.tileMul` | Harts other than 0 are minimal tiles, with the multiplier; `tileMul` needs `isa.mul` |
| `core.fetchAhead` | Removes most of the extra fetch cycles of C code, for one flip-flop |
| `priv.trapCsr` | Machine-mode trap CSRs and standard trap delivery; firmware selects it with `mtrapctl` |
| `debug.enable` | Debug mode, the Debug Module and the JTAG port; needs `priv.trapCsr` and the package `castalia-lqfp100` |

## Keys that are off by default

| Group | Key | Effect | Needs |
|---|---|---|---|
| Compute | `isa.zfinx` | Single-precision floating point in the integer registers | |
| | `isa.zicond` | Conditional zero | |
| Crypto | `isa.zkn` | AES and SHA (Zknd, Zkne, Zknh) | |
| | `isa.zbkb` | Bit manipulation for crypto | |
| | `isa.zbkc` | Carry-less multiply | |
| | `isa.zbkx` | Crossbar permutation | |
| Code size | `isa.zcb` | More compressed loads, stores and ALU operations | `isa.compressed` |
| | `isa.zcmp` | Compressed push, pop and register moves | `isa.compressed` |
| | `isa.zcmt` | Compressed table jump and the `jvt` CSR | `isa.compressed` |
| Memory | `isa.zicboz` | Clear a 64-byte block | |
| | `isa.zabha` | Byte and halfword AMO | `isa.atomics` |
| | `isa.zacas` | Compare and swap | `isa.atomics` |
| | `isa.zawrs` | Wait on a reservation | `isa.atomics` |
| Counters, hints | `isa.zihpm` | Performance counters 3 and 4 | |
| | `isa.zihint` | `pause` and the non-temporal hints | |
| | `isa.zimop` | May-be operations (Zimop, Zcmop) | |
| Privilege | `priv.umode` | User mode | `priv.trapCsr` |
| | `priv.pmp` | PMP (Smpmp) with 8 or 16 entries, set by `priv.pmpEntries` | `priv.umode` |

Three keys do not change the core. `isa.counters` only adds Zicntr to the ISA string for the
compiler, and `isa.counters64` and `isa.fastMul` are for documentation.

`_CONFIG_SCHEMA` in `platform/common/python/generate.py` defines every key.
