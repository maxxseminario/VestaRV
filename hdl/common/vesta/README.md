# hdl/common/vesta: the VestaRV core

VestaRV is a 32-bit, in-order core that works on one instruction at a time. It has no
pipeline: one state machine takes each instruction through as many cycles as it needs,
and instruction fetch and data share one memory bus. The next instruction is fetched
in the last cycle of the current one, so simple instructions take one cycle each.

## Reading order

| File | What it does |
|---|---|
| [`vesta_pkg.vhd`](vesta_pkg.vhd) | State type of the core |
| [`vesta.vhd`](vesta.vhd) | The core: fetch, bus, what `EXECUTE` does, trap decisions; connects everything below |
| [`fsm_unit.vhd`](fsm_unit.vhd) | Next state, and whether the PC moves on |
| [`controller.vhd`](controller.vhd) | Wraps the decoder and the branch decision |
| [`maindec.vhd`](maindec.vhd) | Decodes an instruction into control signals; finds illegal ones |
| [`branch_valid.vhd`](branch_valid.vhd) | Decides whether a branch is taken |
| [`c_dec.vhd`](c_dec.vhd) | Expands a 16-bit instruction into its 32-bit form |
| [`datapath.vhd`](datapath.vhd) | Registers, address adder, ALU and the choice of the value written back |
| [`regfile_sbirq.vhd`](regfile_sbirq.vhd) | The 32 registers, with a side port for the stack pointer |
| [`extend.vhd`](extend.vhd) | Extracts and sign-extends the immediate |
| [`alu.vhd`](alu.vhd) | Base integer operations; joins in the results of the optional units |
| [`alu_units.vhd`](alu_units.vhd) | Optional units: multiply, min/max, conditional zero, bit manipulation |
| [`alu_zkn.vhd`](alu_zkn.vhd) | Optional unit: AES and SHA steps |
| [`div.vhd`](div.vhd) | Divider, one bit per cycle |
| [`loadext.vhd`](loadext.vhd) | Aligns and extends load data |
| [`store_ext.vhd`](store_ext.vhd) | Copies store data to every byte lane |
| [`csr_unit.vhd`](csr_unit.vhd) | Control and status registers, counters, privilege mode |
| [`irq_handler.vhd`](irq_handler.vhd) | Picks the vectored interrupt to serve and tracks nesting |
| [`zcm_unit.vhd`](zcm_unit.vhd) | Steps through the push, pop, move and table-jump instructions |
| [`debug_unit.vhd`](debug_unit.vhd) | Decides when to enter Debug Mode, and why |
| [`pmp_unit.vhd`](pmp_unit.vhd) | Checks fetches and data accesses against the protected regions |
| [`fpu_simple.vhd`](fpu_simple.vhd) | Single-cycle floating point: sign, compare, min/max, classify |
| [`fpu.vhd`](fpu.vhd) | Multi-cycle floating point: add, multiply, fused, divide, square root, convert |
| [`vesta_tracer.vhd`](vesta_tracer.vhd) | Simulation only: writes a trace of retired instructions |

## States

The type is `cpu_state` in `vesta_pkg.vhd`. `exec_dispatch` in `vesta.vhd` decides where
`EXECUTE` goes; `fsm_unit.vhd` decides the rest. Two rules sit on top of the table:

- Outside Debug Mode, in a state marked **D**, a waiting debug halt goes to `DBG_SV` and a
  waiting interrupt to `IRQ_SV` (vectored) or `MTRAP_SV` (standard) instead. `EXECUTE` does so only for an
  instruction that finishes there, `MEMORY_WAIT` for any but `iret`.
- A fault (illegal instruction, refused or misaligned access, `ecall`, `ebreak`) goes to
  `MTRAP_SV` in standard trap mode, to `TRAP_STATE` in legacy mode and to `DBG_JUMP` in
  Debug Mode. An `ebreak` that `dcsr` assigns to the debugger goes to `DBG_SV`.

| State | D | What the core does | Leaves |
|---|---|---|---|
| **Run** | | | |
| `INITIALIZE` | | Nothing: reset puts the core straight into `EXECUTE` | Never entered |
| `EXECUTE` | D | Decodes the fetched instruction; finishes it, or starts it | After one cycle: to itself, or to the first state of a longer instruction |
| `MEMORY_WAIT` | D | Writes load data to `rd`; last cycle of loads, stores and some sequences | To `EXECUTE`; `iret` to `IRQ_REST` |
| **Divide and floating point** | | | |
| `DIV_WAIT` | | Divides | To `DIV_DONE` when the divider is done |
| `DIV_DONE` | D | Writes the result | To `EXECUTE` |
| `FPU_FETCH3` | | Reads the third operand of a fused multiply-add | To `FPU_WAIT` |
| `FPU_WAIT` | | Computes | To `FPU_DONE` when the unit is done |
| `FPU_DONE` | D | Writes the result and the flags | To `EXECUTE` |
| **Sleep and wait** | | | |
| `SLEEPING` | D | Stops the core clock | On an interrupt or halt, or to `EXECUTE` when an interrupt enabled in `mie` ends a `wfi` |
| `FENCE_WAIT` | D | Fetches the next instruction again, after a `fence` or a write to a PMP register or, in standard trap mode, `mstatus` or `mie` | To `EXECUTE` |
| `PAUSE_WAIT` | | Waits out a `pause` | To `EXECUTE` after `PAUSE_WINDOW_CYCLES` |
| `WRS_WAIT` | | Waits on a reservation (`wrs.nto`, `wrs.sto`) | To `EXECUTE` when the reservation is lost, an interrupt is raised, or `wrs.sto` times out |
| **Atomics** | | | |
| `AMO_READ` | | Holds the old value, the address and the operand | To `AMO_WRITEBACK` |
| `AMO_WRITEBACK` | | Writes the old value to `rd` | To `AMO_COMPUTE` |
| `AMO_COMPUTE` | | Computes the new value | To `AMO_WRITE` |
| `AMO_WRITE` | D | Stores the new value | To `AMO_COMPLETE` |
| `LR_READ` | D | Writes the loaded word to `rd` and sets the reservation | To `AMO_COMPLETE` |
| `SC_CHECK` | D | Stores if the reservation holds; writes success or failure to `rd` | To `AMO_COMPLETE` |
| `AMO_COMPLETE` | D | Fetches the next instruction | To `EXECUTE` |
| **Cache-block zero** | | | |
| `CBOZ_WRITE` | | Stores one zero word | To `CBOZ_GAP`, or a fault |
| `CBOZ_GAP` | | Steps to the next word | To `CBOZ_WRITE`; after the last word to `MEMORY_WAIT` |
| **Push, pop, move and table jump** | | | |
| `ZCM_PUSH_ST` | | Stores one register | To `ZCM_PUSH_GAP`, or a fault |
| `ZCM_PUSH_GAP` | | Steps to the next register | To `ZCM_PUSH_ST`; after the last to `ZCM_SP_COMMIT` |
| `ZCM_POP_LD` | | Reads one word from the stack | To `ZCM_POP_WB`, or a fault |
| `ZCM_POP_WB` | | Writes it to its register | To `ZCM_POP_LD`; after the last to `ZCM_SP_COMMIT`, or `ZCM_A0Z` for `cm.popretz` |
| `ZCM_A0Z` | | Clears `a0` | To `ZCM_SP_COMMIT` |
| `ZCM_SP_COMMIT` | | Writes the new stack pointer | To `MEMORY_WAIT`, or `ZCM_RET` if the pop also returns |
| `ZCM_RET` | | Jumps to `ra` | To `EXECUTE` |
| `ZCM_MV1` | | Moves the first register of a pair | To `ZCM_MV2` |
| `ZCM_MV2` | | Moves the second | To `MEMORY_WAIT` |
| `ZCM_JT_LD` | | Reads the jump table entry | To `ZCM_JT_WB`, or a fault |
| `ZCM_JT_WB` | D | Jumps to it; `cm.jalt` also writes `ra` | To `EXECUTE` |
| **Vectored interrupts** | | | |
| `IRQ_SV` | | Pushes the return address on the stack | To `IRQ_JUMP` |
| `IRQ_JUMP` | | Jumps to the vector table entry | To `EXECUTE` |
| `IRQ_REST` | D | Pops the return address and jumps to it | To `EXECUTE`, or back to `SLEEPING` if the outermost handler did not cancel the sleep |
| **Traps** | | | |
| `MTRAP_SV` | | Saves PC, cause and value in the trap CSRs | To `MTRAP_JUMP` |
| `MTRAP_JUMP` | D | Jumps to `mtvec` | To `EXECUTE` |
| `MTRAP_RET` | D | `mret`: jumps to `mepc` and restores the privilege | To `EXECUTE` |
| `TRAP_STATE` | | Stopped, with `trap_flag` high | To `DBG_SV` on a debug halt; otherwise only by reset |
| **Debug Mode** | | | |
| `DBG_SV` | | Saves the PC and cause, jumps to the debug entry address | To `EXECUTE` |
| `DBG_JUMP` | | Jumps there again after an `ebreak` or a fault in Debug Mode; saves nothing | To `EXECUTE` |
| `DBG_RET` | | `dret`: jumps back to the saved PC | To `EXECUTE` |

## Two instructions, cycle by cycle

`add` takes one cycle after its fetch, a load two. The memory answers one cycle after it
sees an address.

| Cycle | State | `add` |
|---|---|---|
| 0 | Last cycle of the instruction before | `data_addr` carries the address of the `add` |
| 1 | `EXECUTE` | `read_data` is the `add`: decode, register read, ALU. `data_addr` already carries the next PC. The closing clock edge writes `rd` and the PC |

| Cycle | State | `lw` |
|---|---|---|
| 0 | Last cycle of the instruction before | `data_addr` carries the address of the `lw` |
| 1 | `EXECUTE` | `read_data` is the `lw`: decode, and `mem_addr` adds base and offset. `data_addr` carries that address, so nothing is fetched and the PC holds |
| 2 | `MEMORY_WAIT` | `read_data` is the data: `loadext` aligns it. `instr_curr` still holds the `lw`, and `data_addr` carries the next PC. The closing clock edge writes `rd` and the PC |

| Instruction | Cycles |
|---|---|
| ALU, multiply, branch, jump | 1 |
| Load, store, `fence` | 2 |
| `lr.w`, `sc.w` | 3 |
| Other atomics | 6 |
| Divide, remainder | 36 |

A 32-bit instruction split across two words costs one more cycle. `ENABLE_IF_AHEAD` avoids
this after a one-cycle instruction, a load or a store, but not after a jump, a taken branch
or a longer instruction. A slower memory holds `mem_ready` low, which stops the core clock and stretches the cycle.

## Config switches

The switches are generics of `vesta.vhd`; the [root README](../../../README.md#isa) says how a
chip sets them. The instructions and CSRs of a switch that is off are illegal, unless another
switch also provides them; `pause` then acts as a `fence`. A unit named in two rows is left
out only when both are off.

| Switch off | Left out |
|---|---|
| `ENABLE_MUL` | `alu_mul` |
| `ENABLE_DIV` | `div` |
| `ENABLE_ATOMICS` | `alu_minmax`, reservation and AMO registers |
| `ENABLE_BITMANIP` | `alu_bitmanip`, `alu_minmax`, `alu_zbb_zbkb`, `alu_clmul` |
| `ENABLE_ZBKB` | `alu_zbkb`, `alu_zbb_zbkb` |
| `ENABLE_ZBKC` | `alu_clmul` |
| `ENABLE_ZBKX`, `ENABLE_ZKN`, `ENABLE_ZICOND` | `alu_zbkx`, `alu_zkn`, `alu_zicond` |
| `ENABLE_COMPRESSED` | `c_dec` |
| `ENABLE_ZCMP`, `ENABLE_ZCMT` | `zcm_unit`, when both are off; the `jvt` CSR with `ENABLE_ZCMT` |
| `ENABLE_ZFINX` | `fpu`, `fpu_simple`, floating-point CSRs |
| `ENABLE_PMP` | `pmp_unit` and its CSRs |
| `ENABLE_DEBUG` | `debug_unit` and the debug CSRs |
| `ENABLE_TRAPCSR`, `ENABLE_UMODE`, `ENABLE_ZIHPM` | No unit; trap CSRs, privilege mode, event counters in `csr_unit` |
| `ENABLE_ZICBOZ`, `ENABLE_ZIHINT`, `ENABLE_ZAWRS` | No unit; one small counter each in `vesta.vhd` |
| `ENABLE_ZCB`, `ENABLE_ZIMOP`, `ENABLE_ZABHA`, `ENABLE_ZACAS`, `ENABLE_IF_AHEAD` | No unit; only decoding, data steering or fetch logic |
| `TRACE_ENABLE` | `vesta_tracer` |

`//tools/python:check_core_readme_test` fails when the state table or the reading order no
longer matches the code.
