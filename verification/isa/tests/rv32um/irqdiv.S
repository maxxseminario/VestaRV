# See LICENSE for license details.

# VestaRV: interrupts landing on the divider, legacy and standard delivery
# COVERAGE GAP THIS CLOSES (verification/coverage/coverage.md): DIV_DONE -> IRQ_SV and DIV_DONE -> MTRAP_SV had never been taken on hart 0; irq_save was 0 in every DIV state. The iterative divider holds the core in DIV_WAIT for about 32 cycles with no interrupt check, so an interrupt arriving anywhere in that window is taken at DIV_DONE, the divide's own rd commit site (vesta.vhd). The bug class is the one divrd and the Nov-04 errata fixed around this site: an rd commit lost or duplicated when the state machine leaves DIV_DONE for the context save.
# MECHANISM, A SELF-RE-ARMING TIMER: the CLINT mtip level is the source. The mainline arms mtimecmp[0] = mtime + DELTA once and then runs a loop of six divides with constant operands and known quotients and remainders, checking every result. Each mtip ISR disarms (mtimecmp hi = all-ones), counts, and re-arms at mtime + 64 + (count mod 16) unless the count has reached K; the loop runs until the count reaches K, bounded by an iteration cap. Each re-arm fires 64 to 79 mclk ticks after the ISR read mtime, which is after the ISR has returned and the loop is dividing again, so every arrival lands in the chain. The spread of 16 and the loop period, about 220 cycles of which about 200 are DIV_WAIT, put the arrivals all over the chain; nothing is tuned to a state (method rule 7), the construction saturates DIV_DONE and the single-cycle check points between divides both. Operands: INT_MIN / 7 (quotient 0xEDB6DB6E, remainder -2), unsigned 0x80000000 / 7 (0x12492492, remainder 2) and 7 / INT_MIN (0, remainder 7).
# TWO HALVES: the legacy half runs on every build through IVT slot 84 (mtip), K = 32 interrupts. The standard half, assembled with -DCORE_ENABLE_TRAPCSR, repeats it through mtvec with mie.MTIE, mcause 0x80000007 and MRET, K more, then returns to legacy delivery. Both halves pin mtime hi = 0 first so the lo arithmetic cannot carry. Hart 0 only; no tile is launched. Every wait is bounded; a0 = 0xDEADBEEF with the check id in t4 on failure.

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"                 /* NHARTS: the CLINT layout is a function of it */

#define CLINT_BASE   0x5000
#define MTIME_OFF    ((4*NHARTS + 15) & ~15)
#define MTIME_LO     (MTIME_OFF)
#define MTIME_HI     (MTIME_OFF + 4)
#define CMP0_LO      (MTIME_OFF + 0x10)
#define CMP0_HI      (MTIME_OFF + 0x14)
#define K_IRQS       32
#define DELTA        64
#define ITER_CAP     200000

#define Q_SIGNED     0xEDB6DB6E
#define R_SIGNED     0xFFFFFFFE
#define Q_UNSIGNED   0x12492492
#define R_UNSIGNED   2

RVTEST_RV32U
RVTEST_CODE_BEGIN

    li   sp, 0xBFF0
    li   s1, CLINT_BASE
    li   s3, 0                  # ISR count (ISR-owned)
    li   s4, 0x80000000
    li   s5, 7
    li   s6, Q_SIGNED
    li   s7, R_SIGNED
    li   s8, Q_UNSIGNED
    li   s9, R_UNSIGNED

    # ---- base sanity: the divider works with no interrupt around -------
    li   t4, 0x01
    div  t0, s4, s5
    bne  t0, s6, fail
    rem  t0, s4, s5
    bne  t0, s7, fail
    divu t0, s4, s5
    bne  t0, s8, fail
    remu t0, s4, s5
    bne  t0, s9, fail

    # =====================================================================
    # LEGACY HALF: slot 84.
    # =====================================================================
    li   t4, 0x02
    sw   x0, MTIME_HI(s1)       # pin mtime hi = 0
    li   t0, -1
    sw   t0, CMP0_HI(s1)        # quiet while lo is written
    lw   t0, MTIME_LO(s1)
    addi t0, t0, DELTA
    sw   t0, CMP0_LO(s1)
    sw   x0, CMP0_HI(s1)        # armed
    li   a3, 0
    li   a2, K_IRQS
    jal  ra, div_chain
    li   t4, 0x03
    lw   t0, CMP0_HI(s1)
    li   t1, -1
    bne  t0, t1, fail           # the last ISR left it disarmed
    beqz a3, fail               # the chain ran at all

#ifdef CORE_ENABLE_TRAPCSR
    # =====================================================================
    # STANDARD HALF: mtvec, mie.MTIE, mcause 0x80000007.
    # =====================================================================
    .option push
    .option arch, +zicsr
    li   t4, 0x04
    la   t0, std_handler
    csrw 0x305, t0
    li   t0, 0x80
    csrw 0x304, t0              # mie.MTIE
    csrw 0x7C0, x0              # standard delivery
    csrr t1, 0x7C0
    bnez t1, fail
    csrsi 0x300, 8              # mstatus.MIE

    li   t4, 0x05
    li   t0, -1
    sw   t0, CMP0_HI(s1)
    lw   t0, MTIME_LO(s1)
    addi t0, t0, DELTA
    sw   t0, CMP0_LO(s1)
    sw   x0, CMP0_HI(s1)        # armed
    li   a3, 0
    li   a2, 2*K_IRQS
    jal  ra, div_chain
    li   t4, 0x06
    lw   t0, CMP0_HI(s1)
    li   t1, -1
    bne  t0, t1, fail
    beqz a3, fail
    li   t6, 2048
1:  csrr t0, 0x344              # mip.MTIP must be down
    andi t0, t0, 0x80
    beqz t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  csrci 0x300, 8              # back to legacy delivery
    csrw 0x304, x0
    li   t0, 1
    csrw 0x7C0, t0
    .option pop
#endif

    RVTEST_PASS

    # =====================================================================
    # div_chain: divide until s3 == a2, counting iterations in a3, capped.
    # Clobbers t0, t1.
    # =====================================================================
div_chain:
    li   t4, 0x10
1:  div  t0, s4, s5
    bne  t0, s6, fail
    rem  t0, s4, s5
    bne  t0, s7, fail
    divu t0, s4, s5
    bne  t0, s8, fail
    remu t0, s4, s5
    bne  t0, s9, fail
    div  t0, s5, s4             # 7 / INT_MIN = 0
    bnez t0, fail
    rem  t0, s5, s4             # 7 rem INT_MIN = 7
    bne  t0, s5, fail
    addi a3, a3, 1
    li   t1, ITER_CAP
    beq  a3, t1, 3f
    bltu s3, a2, 1b
    bne  s3, a2, fail           # overshot: a duplicated delivery
    ret
3:  li   t4, 0x1F
    j    fail                   # the timer never delivered K interrupts

fail:
    li   a0, 0xDEADBEEF
1:  j    1b

    # ---- legacy ISR, slot 84: disarm, count, re-arm unless done -------------
mtip_isr:
    addi sp, sp, -12
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    sw   t2, 8(sp)
    li   t0, CLINT_BASE
    li   t1, -1
    sw   t1, CMP0_HI(t0)        # disarm: the level drops
    addi s3, s3, 1
    li   t1, K_IRQS
    bgeu s3, t1, 1f             # done: stay disarmed
    lw   t1, MTIME_LO(t0)
    andi t2, s3, 15
    addi t2, t2, DELTA
    add  t1, t1, t2
    sw   t1, CMP0_LO(t0)
    sw   x0, CMP0_HI(t0)        # re-armed
1:  lw   t0, 0(sp)
    lw   t1, 4(sp)
    lw   t2, 8(sp)
    addi sp, sp, 12
    iret

#ifdef CORE_ENABLE_TRAPCSR
    .option push
    .option arch, +zicsr
    .align 2
std_handler:
    addi sp, sp, -12
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    sw   t2, 8(sp)
    csrr t0, 0x342
    li   t1, 0x80000007
    bne  t0, t1, fail           # only mtip is legal here
    li   t0, CLINT_BASE
    li   t1, -1
    sw   t1, CMP0_HI(t0)        # disarm
    addi s3, s3, 1
    li   t1, 2*K_IRQS
    bgeu s3, t1, 1f
    lw   t1, MTIME_LO(t0)
    andi t2, s3, 15
    addi t2, t2, DELTA
    add  t1, t1, t2
    sw   t1, CMP0_LO(t0)
    sw   x0, CMP0_HI(t0)
1:  li   t1, 256
2:  csrr t0, 0x344              # wait for mip.MTIP to drop before MRET
    andi t0, t0, 0x80
    beqz t0, 3f
    addi t1, t1, -1
    bnez t1, 2b
    j    fail
3:  lw   t0, 0(sp)
    lw   t1, 4(sp)
    lw   t2, 8(sp)
    addi sp, sp, 12
    mret
    .option pop
#endif

    .section .ivt, "ax"
    .org 0x14C
    jal  zero, 0x0BB00          # slot 83 = msip: parked
    jal  zero, mtip_isr         # slot 84 = IRQB_CLINT_MTIP
    .previous

    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
