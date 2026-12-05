# See LICENSE for license details.

# VestaRV: B26-F2 detector -- halt request landing on a hart that executes FROM THE SHARED WINDOW with fetch-ahead stalls.
# NEEDS A HARNESS AND CANNOT RUN WITHOUT ONE: ./xrun_dbg_verify.sh verify_castalia ../kf8/xrv32ua-p-dbgshfmp.rcf dbg_shfetch.tcl. The harness is the
# debugger: it raises dbg_haltreq on the tiles with a swept arrival time, and once directly in the vulnerable cycle, reads dbg_halted, and
# finally halts hart 0 so that the planted stub runs this image's own audit (see final_audit). Under a plain batch run no halt is ever
# requested, hart 0 spins in its monitor forever and the tb watchdog ends the sim without an a0 verdict; that is the no-harness shape.
#
# THE DEFECT THIS DETECTS (root-caused 2026-11-28, backlog B26-F2). Tiles 1..NHARTS-1 run a compressed loop that LIVES IN SHARED RAM, so
# every instruction fetch is an arbiter transaction, and the loop is built so that every iteration issues four FETCH-AHEAD requests (a
# compressed instruction at a word-aligned PC followed by a straddling 32-bit one, and a straddling 32-bit one followed by another). While
# such a request is outstanding the core is frozen on mem_ready, but dbg_halt_take (and irq_save / std_irq_take) run on the free clock.
# Before the fix, a halt landing in the cycle the arbiter's done was being captured changed next_state, dropped if_ahead_req and swung
# data_addr from the ahead word back to pc_next UNDER the outstanding request: the tile recorded the completed (ahead) word, the frozen
# core already named another, the address-qualified ack never matched, mem_ready stayed low, sh_req never dropped, and the arbiter's
# wait-for-release masked the hart for good. With the Debug Module holding haltreq until it sees halted, that is a permanent hang.
# The fix pins the fetch address to the decode-only shape (vesta.vhd if_ahead_shape); the trajectory only steers the latch.
#
# WHAT THE IMAGE ASSERTS. Hart 0 monitors every tile's loop counter CNT[h] in shared RAM: a legitimate halt (stub + dret) stalls a
# counter for a few rounds, a deadlocked hart stalls it forever, so a counter that fails to move for STALL_LIMIT rounds is the finding
# (a1 = 0x0F2h0010, h = the dead tile). When the harness is done it halts hart 0; the stub sees mhartid 0 and jumps to final_audit,
# which checks for every tile: the stub ran at least once (ENT[h] >= 1, a1 = 0x0F2h0001), dcsr.cause == 3 haltreq (0x0F2h0002),
# dcsr.prv == 3 (0x0F2h0003), dcsr.xdebugver == 4 (0x0F2h0004), and the loop ran (CNT[h] != 0, 0x0F2h0005). a0 = 0xCAFEBABE is PASS.
# Setup failures: 0x0F200008 a cleared shared word did not read back, 0x0F200009 the payload copy did not read back.
#
# THE STUB IS COPIED, NOT LINKED, to DEBUG_ENTRY_ADDR = 0x10780 in the shared window (the dbghaltmp.S pattern): position independent,
# no la/auipc, both branches internal, clobbers t0, t1, a3, a4, a5 only, 23 words inside the 64-word entry page. The payload is copied to
# SH_CODE = 0x14000 (shared bank 1, used by nothing else in this image: the loader rows are at 0x10500, the staged image at 0x18000).
# It uses s2..s7 and t3 only, so a stub visit between two of its instructions leaves it intact. Shared words, all in bank 1:
# CNT[h] 0x14800 + 4h, ENT[h] 0x14820 + 4h, DCSR[h] 0x14840 + 4h, DPC[h] 0x14860 + 4h, HAMMER 0x14900, FINAL 0x14904 (address of
# final_audit, read by the stub on hart 0), ALIVE 0x14908 (hart 0 heartbeat, for the harness).
# N-agnostic: the launch, the monitor and the audit all loop 1..NHARTS-1.

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

#define SH_CODE      0x14000
#define SH_CNT_BASE  0x14800        /* CNT[h]  = base + 4h */
#define SH_ENT_BASE  0x14820        /* ENT[h]  = base + 4h */
#define SH_DCSR_BASE 0x14840        /* DCSR[h] = base + 4h */
#define SH_DPC_BASE  0x14860        /* DPC[h]  = base + 4h */
#define SH_HAMMER    0x14900
#define SH_FINAL     0x14904
#define SH_ALIVE     0x14908
#define SH_CLR_WORDS 0x43           /* 0x14800 .. 0x14908 inclusive */

#define DBG_ENTRY    0x10780
#define TILE_WORDS   1024
#define PAYLOAD_WORDS 7
#define STALL_LIMIT  4000           /* monitor rounds (~4 us each under contention): a halt costs a few, a deadlock never ends */
#define DRET_INSN    0x7B200073
#define CSRR_T0_7B1  0x7B1022F3     /* csrrs t0, dpc,  x0  -- debug mode only */
#define CSRR_T1_7B0  0x7B002373     /* csrrs t1, dcsr, x0  -- debug mode only */
#define CSRR_A4_F14  0xF1402773     /* csrrs a4, mhartid, x0 */
#define MTRAPCTL     0x7C0          /* mtrapctl: 0 = standard delivery (DBGSHF_IRQ only) */
#define MIE_MEIE     0x800          /* mie bit 11 */
#define MSTATUS_MIE  0x008          /* mstatus bit 3 */

.option norvc
.option norelax

RVTEST_RV32U
RVTEST_CODE_BEGIN

    .option push
    .option arch, +zicsr
    csrr s10, mhartid
    .option pop
    bnez s10, tile_entry

    # ==================================================================
    # hart 0: clear the claimed words and prove they read back
    # ==================================================================
    li   a1, 0x0F200008
    li   t0, SH_CNT_BASE
    li   t1, SH_CLR_WORDS
sf_clr:
    sw   x0, 0(t0)
    lw   t2, 0(t0)
    bnez t2, sf_fail
    addi t0, t0, 4
    addi t1, t1, -1
    bnez t1, sf_clr

    # publish the audit address for the stub's hart-0 arm
    la   t0, final_audit
    li   t1, SH_FINAL
    sw   t0, 0(t1)

    jal  ra, sf_plant               # debug entry page, once, before any victim exists

    # copy the payload into shared bank 1, read-back verified
    li   a1, 0x0F200009
    la   t0, pl_src
    li   t2, SH_CODE
    li   t3, PAYLOAD_WORDS
sf_copy:
    lw   t4, 0(t0)
    sw   t4, 0(t2)
    lw   t5, 0(t2)
    bne  t5, t4, sf_fail
    addi t0, t0, 4
    addi t2, t2, 4
    addi t3, t3, -1
    bnez t3, sf_copy

    MP_STAGE_IMAGE(TILE_WORDS)
    MP_LAUNCH_ALL(tile_entry, TILE_WORDS)

    # ==================================================================
    # hart 0 monitor: every tile's CNT must keep moving. s2 = CNT base,
    # s3 = HAMMER, s4 = ALIVE, s5 = h, s6 = last[h] base (TCM scratch),
    # s7 = stall[h] base (TCM scratch). t0/t1/a3/a4/a5 are the stub's;
    # they are free here because the stub, on hart 0, never returns.
    # ==================================================================
    li   s2, SH_CNT_BASE
    li   s3, SH_HAMMER
    li   s4, SH_ALIVE
    la   s6, mon_last
    la   s7, mon_stall
    # Zero last[] and stall[] (contiguous, 2*NHARTS words) at run time. Their .fill 0 is a run of
    # 8+ zero words, which flash_prepend.sh treats as an inter-section gap and never loads: an RTL
    # TCM resets to zero and hides that, a gate or silicon TCM powers up X / garbage, and the first
    # `beq t4, t6` on last[h] branched on X (fp23d gate sim, 2026-12-04: global clock X-collapse).
    mv   t3, s6
    li   t2, 2*NHARTS
sf_mon_zero:
    sw   x0, 0(t3)
    addi t3, t3, 4
    addi t2, t2, -1
    bnez t2, sf_mon_zero
    li   s8, 0                      # heartbeat
sf_mon:
    addi s8, s8, 1
    sw   s8, 0(s4)                  # ALIVE: shared store (contention + harness visibility)
    lw   t3, 0(s3)                  # HAMMER: shared load (contention)
    li   s5, 1
sf_mon_h:
    slli t2, s5, 2
    add  t3, s2, t2
    lw   t4, 0(t3)                  # CNT[h]
    add  t5, s6, t2
    lw   t6, 0(t5)                  # last[h]
    add  a2, s7, t2
    lw   a6, 0(a2)                  # stall[h]
    beq  t4, t6, sf_mon_stalled
    sw   t4, 0(t5)                  # moved: remember, clear the stall count
    sw   x0, 0(a2)
    j    sf_mon_next
sf_mon_stalled:
    addi a6, a6, 1
    sw   a6, 0(a2)
    li   a7, STALL_LIMIT
    blt  a6, a7, sf_mon_next
    # a tile stopped for good: the finding. Re-aim the stub's hart-0 arm at a
    # fail hold first, so the harness's closing halt cannot run the audit over it.
    slli a1, s5, 16
    li   t2, 0x0F200010
    add  a1, a1, t2
    la   t0, sf_fail
    li   t1, SH_FINAL
    sw   t0, 0(t1)
    j    sf_fail
sf_mon_next:
    addi s5, s5, 1
    li   t2, NHARTS
    blt  s5, t2, sf_mon_h
    j    sf_mon

sf_fail:
    RVTEST_FAIL                     # a0 = 0xDEADBEEF (also the stub's hart-0 target once the monitor has failed)

    # ==================================================================
    # final_audit -- entered by the stub on hart 0 (debug mode) when the
    # harness halts hart 0 at the end. Never returns.
    # ==================================================================
final_audit:
    li   s5, 1
fa_loop:
    slli s6, s5, 2                  # 4h

    li   t0, SH_ENT_BASE
    add  t0, t0, s6
    lw   a2, 0(t0)                  # ENT[h]
    slli a1, s5, 16
    li   t2, 0x0F200001
    add  a1, a1, t2
    beqz a2, sf_fail                # the stub never ran on this tile

    li   t0, SH_DCSR_BASE
    add  t0, t0, s6
    lw   a2, 0(t0)                  # DCSR[h]
    srli t3, a2, 6                  # dcsr.cause = bits 8:6
    andi t3, t3, 7
    li   t4, 3                      # 3 = haltreq
    slli a1, s5, 16
    li   t2, 0x0F200002
    add  a1, a1, t2
    bne  t3, t4, sf_fail
    andi t3, a2, 3                  # dcsr.prv = bits 1:0
    li   t4, 3                      # M
    slli a1, s5, 16
    li   t2, 0x0F200003
    add  a1, a1, t2
    bne  t3, t4, sf_fail
    srli t3, a2, 28                 # dcsr.xdebugver = bits 31:28
    li   t4, 4
    slli a1, s5, 16
    li   t2, 0x0F200004
    add  a1, a1, t2
    bne  t3, t4, sf_fail

    li   t0, SH_CNT_BASE
    add  t0, t0, s6
    lw   a2, 0(t0)                  # CNT[h]
    slli a1, s5, 16
    li   t2, 0x0F200005
    add  a1, a1, t2
    beqz a2, sf_fail                # the loop never ran

    addi s5, s5, 1
    li   t2, NHARTS
    blt  s5, t2, fa_loop

    RVTEST_PASS                     # a0 = 0xCAFEBABE

    # =====================================================================
    # sf_plant -- copy the debug stub to DEBUG_ENTRY_ADDR. Clobbers t0-t3.
    # =====================================================================
sf_plant:
    la   t0, sf_stub_start
    la   t1, sf_stub_end
    li   t2, DBG_ENTRY
1:  lw   t3, 0(t0)
    sw   t3, 0(t2)
    addi t0, t0, 4
    addi t2, t2, 4
    blt  t0, t1, 1b
    ret

    # ---- THE DEBUG STUB. Copied verbatim to DEBUG_ENTRY_ADDR. ----------
    # No la, no auipc, no branch leaving the block; every instruction 4 bytes
    # (norvc). Clobbers t0, t1, a3, a4, a5 only.
sf_stub_start:
    .word CSRR_A4_F14               # a4 = mhartid
    slli a3, a4, 2                  # a3 = 4h
    li   a5, SH_ENT_BASE
    add  a5, a5, a3
    lw   t0, 0(a5)
    addi t0, t0, 1
    sw   t0, 0(a5)                  # ENT[h]++
    .word CSRR_T1_7B0               # t1 = dcsr
    li   a5, SH_DCSR_BASE
    add  a5, a5, a3
    sw   t1, 0(a5)                  # DCSR[h]
    .word CSRR_T0_7B1               # t0 = dpc
    li   a5, SH_DPC_BASE
    add  a5, a5, a3
    sw   t0, 0(a5)                  # DPC[h]
    bnez a4, 1f
    li   a5, SH_FINAL               # hart 0: run the audit, never return
    lw   t0, 0(a5)
    jalr x0, t0, 0
1:  .word DRET_INSN
sf_stub_end:

    # ---- THE PAYLOAD. Copied to SH_CODE and executed there by every tile. ----
    # Position independent (one PC-relative c.j). Four fetch-ahead requests per
    # iteration, as annotated: A = compressed at a word-aligned PC followed by a
    # straddling 32-bit instruction, B = straddling 32-bit followed by another.
    # Registers: s2 = CNT[h], s3 = HAMMER, s4 = counter, s5-s7 = churn, t3 = sink.
    .align 2
    .option push
    .option rvc
pl_src:
    c.addi  s4, 1                   # +0  2B  -> A
    addi    s5, s5, 0x111           # +2  4B straddles -> B
    addi    s6, s6, 0x222           # +6  4B straddles -> next is compressed: none
    c.addi  s4, 1                   # +10 2B  -> next at +12 is word-aligned: ordinary fetch
    lw      t3, 0(s3)               # +12 4B  shared load (contention)
    c.addi  s4, 1                   # +16 2B  -> A
    sw      s4, 0(s2)               # +18 4B straddles, publishes CNT -> B
    addi    s7, s7, 0x333           # +22 4B straddles -> next is compressed: none
    c.j     pl_src                  # +26 2B  (28 bytes = PAYLOAD_WORDS words)
    .option pop
    .align 2

    # ---- tile harts enter here (loader ABI: only sp is defined) ----------
tile_entry:
    li   sp, 0xBFF0
    .option push
    .option arch, +zicsr
    csrr s10, mhartid
    .option pop
    slli s2, s10, 2
    li   t3, SH_CNT_BASE
    add  s2, s2, t3                 # s2 = CNT[h]
    li   s3, SH_HAMMER
    li   s4, 0
    li   s5, 0
    li   s6, 0
    li   s7, 0
#ifdef DBGSHF_IRQ
    # INTERRUPT VARIANT (-DDBGSHF_IRQ, built as rv32ua-p-dbgshfirq): the same loop
    # with STANDARD interrupt delivery armed, mtvec -> sf_irq_h, mie.MEIE and
    # mstatus.MIE set, so the harness can land an meip pulse in the fetch-ahead
    # stall instead of a halt request. std_irq_take sits in the same recognition
    # chain as dbg_halt_take and swung the fetch address the same way.
    li   s8, 0                      # taken-interrupt count, read by the harness
    .option push
    .option arch, +zicsr
    csrw MTRAPCTL, x0               # leave legacy delivery
    la   t3, sf_irq_h
    csrw mtvec, t3
    li   t3, MIE_MEIE
    csrs mie, t3
    li   t3, MSTATUS_MIE
    csrs mstatus, t3
    .option pop
#endif
    li   t3, SH_CODE
    jalr x0, t3, 0                  # EXECUTE FROM SHARED, forever

#ifdef DBGSHF_IRQ
    # The meip handler: count and return. Touches nothing the payload uses.
    .align 2
sf_irq_h:
    addi s8, s8, 1
    mret
#endif

    # NOTE: RVTEST_CODE_END is `unimp` in this env (it traps) -- never fall
    # through; every path above ends in a spin or an unconditional jump.
    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
    .align 2
mon_last:
    .fill NHARTS, 4, 0
mon_stall:
    .fill NHARTS, 4, 0
RVTEST_DATA_END
