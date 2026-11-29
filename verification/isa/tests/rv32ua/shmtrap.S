# See LICENSE for license details.

# VestaRV: standard (mtvec) trap delivery on the tiles, and on every atomic check point
# COVERAGE GAP THIS CLOSES (verification/coverage/coverage.md): MTRAP_SV, MTRAP_JUMP and MTRAP_RET had never been entered on a tile, and on hart 0 standard delivery had only ever been taken from EXECUTE and MEMORY_WAIT. Every hart here opts into standard delivery (mtrapctl.LEGACY = 0, mtvec armed, mie.MSIE, mstatus.MIE) and takes an exception, interrupts on every atomic check point, and on the tiles a WFI wake in both of its forms.
# STRUCTURE: shirqamo.S in standard mode. All harts run the image. PHASE A per hart: an ecall (mcause 11) and an illegal instruction (mcause 2, mtval = the encoding), both resumed at mepc + 4 by the handler; then the eight self-IPI atomic legs of shirqamo, a store to this hart's msip[h] immediately followed by an AMO, LR/SC or reservation-less SC, or an amoswap.w whose own write raises msip, so the interrupt is pending when the atomic dispatches and is taken at AMO_WRITE, AMO_COMPLETE, LR_READ or SC_CHECK, vectoring to MTRAP_SV instead of IRQ_SV; each leg asserts the atomic's architectural result. PHASE B: tile 1 hammers hart 0 with 64 IPIs and hart 0 hammers each tile in turn while the victim runs a loop of private and shared AMOs and LR/SC pairs, saturating every check point without a calibrated delay (method rule 7). Before its hammer each tile also sleeps twice on WFI: once takeable (mstatus.MIE = 1, so SLEEPING vectors to MTRAP_SV and the handler counts it) and once not takeable (mstatus.MIE = 0: the pending, enabled msip wakes the WFI and execution resumes after it with no trap, mip.MSIP reading 1), the two exits privwfi.S proves on hart 0.
# PHASE C, between A and B as in shirqamo: every hart arms its own mtimecmp[h] (mie.MTIE is on) and runs a private lr/sc/amoadd chain while the handler disarms, counts and re-arms the mtip 32 times at 16 phases, so LR_READ, SC_CHECK and AMO_COMPLETE -> MTRAP_SV are reached with no shared round trip in the loop.
# THE HANDLER saves what it touches on the M-mode stack, since standard delivery pushes nothing, counts in s3, records an exception's mcause in s4 and mtval in s5, clears the CLINT level AT THE SOURCE for an interrupt and waits, bounded, for mip to drop before MRET, exactly as privirq.S does, or the restored MIE re-enters at once. Any interrupt cause other than 0x80000003 is a failure.
# Shared words, inside the bootrom zero range at N=18: START = 0x10678, TURN = 0x1067C, per hart a 16-byte slot at 0x10680 + 0x10*h: +0 CTR, +4 W, +8 STATUS (1 READY, 2 WFI-takeable requested, 3 WFI-masked requested, 4 VICTIM, 0xD0E00000 + h DONE). The slots coincide with shirqamo's on purpose: the two never run in one simulation.
# ON-ONLY: assembled with -DCORE_ENABLE_TRAPCSR on a trapCsr build; the other arm fails loudly, so it is tagged trapCsr in the catalog. Every wait is bounded and fails into a0 = 0xDEADBEEF with the check id in t4.

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

#define CLINT_BASE   0x5000
#define START_W      0x10678
#define TURN_W       0x1067C
#define SLOT_BASE    0x10680
#define ST_READY     1
#define ST_WFI1      2
#define ST_WFI2      3
#define ST_VICTIM    4
#define ST_DONE      0xD0E00000
#define K_FIRES      64
#define A_CNT        10
#define C_CNT        32
#define DELTA        64
#define MTIME_OFF    ((4*NHARTS + 15) & ~15)
#define MTIME_LO     (MTIME_OFF)
#define MTIME_HI     (MTIME_OFF + 4)
#define CMP0_LO      (MTIME_OFF + 0x10)
#define WAIT_SHORT   20000
#define WAIT_LAUNCH  100000
#define WFI_WORD     0x10500073

RVTEST_RV32U
RVTEST_CODE_BEGIN

#ifdef CORE_ENABLE_TRAPCSR
    .option push
    .option arch, +zicsr

    csrr s10, mhartid
    bnez s10, tile_entry

    li   t0, CLINT_BASE
    sw   x0, MTIME_HI(t0)       # pin mtime hi = 0 before anyone arms a compare
    MP_STAGE_IMAGE(4096)
    MP_LAUNCH_ALL(tile_entry, 4096)

tile_entry:
    csrr s10, mhartid           # the handler derives its msip address from s10
    li   sp, 0xBFF0

    li   s1, CLINT_BASE
    slli s0, s10, 2
    add  s0, s0, s1             # s0 = &msip[me]
    slli s2, s10, 4
    li   t0, SLOT_BASE
    add  s2, s2, t0             # s2 = my slot: CTR +0, W +4, STATUS +8
    addi s6, s2, 4              # s6 = &W (lr/sc take no offset)
    li   s9, START_W
    li   s11, TURN_W
    li   s3, 0                  # trap count (handler-owned)
    li   s4, 0                  # last exception mcause (handler-owned)
    li   s5, 0                  # last exception mtval (handler-owned)
    la   s8, priv_ctr
    la   s7, priv_w

    # ---- opt into standard delivery ----------------------------------------
    li   t4, 0x01
    la   t0, std_handler
    csrw 0x305, t0              # mtvec
    csrr t1, 0x305
    bne  t1, t0, fail
    li   t0, 0x88
    csrw 0x304, t0              # mie.MSIE + mie.MTIE
    csrw 0x7C0, x0              # mtrapctl.LEGACY = 0
    csrr t1, 0x7C0
    bnez t1, fail
    csrsi 0x300, 8              # mstatus.MIE

    # =====================================================================
    # PHASE A: exceptions, then the eight self-IPI atomic legs.
    # =====================================================================
    # ---- S1: ecall. Synchronous: on return s3 is already 1.
    li   t4, 0x02
    ecall
    li   t0, 1
    bne  s3, t0, fail
    li   t0, 11
    bne  s4, t0, fail           # mcause = environment call from M
    bnez s5, fail               # mtval = 0

    # ---- S2: illegal instruction, an opcode no build decodes.
    li   t4, 0x03
    .word 0x0000007F
    li   t0, 2
    bne  s3, t0, fail
    li   t0, 2
    bne  s4, t0, fail           # mcause = illegal instruction
    li   t0, 0x7F
    bne  s5, t0, fail           # mtval = the encoding

    # ---- L1: sw msip ; amoadd private.
    li   t4, 0x11
    lw   t3, 0(s8)
    li   t1, 1
    sw   t1, 0(s0)
    amoadd.w t2, t1, (s8)
    li   t6, WAIT_SHORT
1:  li   t0, 3
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  bne  t2, t3, fail
    lw   t0, 0(s8)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L2: sw msip ; amoadd shared.
    li   t4, 0x12
    lw   t3, 0(s2)
    li   t1, 1
    sw   t1, 0(s0)
    amoadd.w t2, t1, (s2)
    li   t6, WAIT_SHORT
1:  li   t0, 4
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  bne  t2, t3, fail
    lw   t0, 0(s2)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L3: sw msip ; lr/sc private (retry on a killed reservation).
    li   t4, 0x13
    lw   t3, 0(s7)
    li   t1, 1
    sw   t1, 0(s0)
    li   t5, 100
1:  lr.w t2, (s7)
    addi t2, t2, 1
    sc.w t0, t2, (s7)
    beqz t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
    j    fail
2:  li   t6, WAIT_SHORT
1:  li   t0, 5
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  lw   t0, 0(s7)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L4: sw msip ; lr/sc shared.
    li   t4, 0x14
    lw   t3, 4(s2)
    li   t1, 1
    sw   t1, 0(s0)
    li   t5, 100
1:  lr.w t2, (s6)
    addi t2, t2, 1
    sc.w t0, t2, (s6)
    beqz t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
    j    fail
2:  li   t6, WAIT_SHORT
1:  li   t0, 6
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  lw   t0, 4(s2)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L5: sw msip ; sc with NO reservation: fails, writes nothing.
    li   t4, 0x15
    lw   t3, 0(s7)
    li   t1, 1
    sw   t1, 0(s0)
    li   t2, 0x5C0BAD00
    sc.w t0, t2, (s7)
    li   t6, WAIT_SHORT
1:  li   t5, 7
    beq  s3, t5, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  beqz t0, fail
    lw   t0, 0(s7)
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L6: amoswap.w INTO my own msip.
    li   t4, 0x16
    li   t1, 1
    amoswap.w t2, t1, (s0)
    li   t6, WAIT_SHORT
1:  li   t0, 8
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  bnez t2, fail
    jal  ra, level_clear

    # ---- L7: lr shared ; sw msip ; sc shared.
    li   t4, 0x17
    lw   t3, 4(s2)
    lr.w t2, (s6)
    li   t1, 1
    sw   t1, 0(s0)
    addi t2, t2, 1
    sc.w t0, t2, (s6)
    beqz t0, 2f
    li   t5, 100
1:  lr.w t2, (s6)
    addi t2, t2, 1
    sc.w t0, t2, (s6)
    beqz t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
    j    fail
2:  li   t6, WAIT_SHORT
1:  li   t0, 9
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  lw   t0, 4(s2)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L8: sw msip ; nop ; amoadd private.
    li   t4, 0x18
    lw   t3, 0(s8)
    li   t1, 1
    sw   t1, 0(s0)
    nop
    amoadd.w t2, t1, (s8)
    li   t6, WAIT_SHORT
1:  li   t0, 10
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  bne  t2, t3, fail
    lw   t0, 0(s8)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear


    # =====================================================================
    # PHASE C: a self-re-arming mtip over a private lr/sc/amoadd chain.
    # Every hart arms its own mtimecmp[h]; each ISR disarms, counts and
    # re-arms at mtime + 64 + (count mod 16), so C_CNT arrivals land at
    # 16 different phases of a chain whose states are all one cycle long:
    # LR_READ, SC_CHECK and AMO_COMPLETE each catch a share. No shared
    # round trip is in the loop, which is what the hammer cannot offer.
    # =====================================================================
    li   t4, 0x19               # (standard delivery: the handler's mtip arm)
    lw   a4, 0(s8)
    lw   a6, 0(s7)
    slli t0, s10, 3
    li   t1, CLINT_BASE + CMP0_LO
    add  t0, t0, t1             # &mtimecmp[me] lo; hi at +4
    li   t1, -1
    sw   t1, 4(t0)              # quiet while lo is written
    lw   t1, MTIME_LO(s1)
    addi t1, t1, DELTA
    sw   t1, 0(t0)
    sw   x0, 4(t0)              # armed
    li   a5, 200000             # iteration cap
    li   t1, 1
chain_loop:
    lr.w t0, (s7)
    bne  t0, a6, fail
    addi t0, t0, 1
    sc.w t2, t0, (s7)
    bnez t2, 1f
    addi a6, a6, 1
1:  sc.w t2, t0, (s7)           # three reservation-less SCs: each must FAIL
    beqz t2, fail               # and each is another one-cycle SC_CHECK
    sc.w t2, t0, (s7)           # window for the timer to land in
    beqz t2, fail
    sc.w t2, t0, (s7)
    beqz t2, fail
    amoadd.w t0, t1, (s8)
    bne  t0, a4, fail
    addi a4, a4, 1
    addi a5, a5, -1
    beqz a5, fail               # the timer never delivered C_CNT interrupts
    li   t0, A_CNT + C_CNT
    bltu s3, t0, chain_loop
    bne  s3, t0, fail           # overshot: a duplicated delivery
    li   t4, 0x1A
    lw   t0, 0(s7)
    bne  t0, a6, fail
    lw   t0, 0(s8)
    bne  t0, a4, fail
    slli t0, s10, 3
    li   t1, CLINT_BASE + CMP0_LO
    add  t0, t0, t1
    lw   t0, 4(t0)
    li   t1, -1
    bne  t0, t1, fail           # the last ISR left it disarmed

    # =====================================================================
    # PHASE B
    # =====================================================================
    li   t0, ST_READY
    sw   t0, 8(s2)
    beqz s10, hart0_b

    # ---- tiles: tile 1 hammers hart 0 once START is up --------------------
    li   t0, 1
    bne  s10, t0, tile_wait_turn
    li   t4, 0x21
    li   t6, WAIT_LAUNCH
1:  lw   t0, 0(s9)
    bnez t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  mv   a1, s1                 # &msip[0]
    jal  ra, hammer

tile_wait_turn:
    li   t4, 0x22
    li   t6, WAIT_LAUNCH
1:  lw   t0, 0(s11)
    beq  t0, s10, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:
    # ---- WFI, takeable: hart 0 answers the request with one IPI; the sleep
    # ---- ends in MTRAP_SV, the handler counts it and clears the level.
    li   t4, 0x23
    li   t0, ST_WFI1
    sw   t0, 8(s2)
    .word WFI_WORD
    li   t6, WAIT_SHORT
1:  li   t0, A_CNT + C_CNT + 1
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  jal  ra, level_clear

    # ---- WFI, masked: MIE = 0, so the pending enabled msip WAKES the WFI
    # ---- without a trap and execution resumes here; mip must show it.
    li   t4, 0x24
    csrci 0x300, 8
    li   t0, ST_WFI2
    sw   t0, 8(s2)
    .word WFI_WORD
    csrr t0, 0x344
    andi t0, t0, 8
    beqz t0, fail               # mip.MSIP is what woke us
    li   t0, A_CNT + C_CNT + 1
    bne  s3, t0, fail           # and no trap was taken
    sw   x0, 0(s0)              # clear my level myself
    li   t6, WAIT_SHORT
1:  csrr t0, 0x344
    andi t0, t0, 8
    beqz t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  csrsi 0x300, 8              # MIE back on
    li   t0, A_CNT + C_CNT + 1
    bne  s3, t0, fail           # still nothing delivered

    li   t0, ST_VICTIM
    sw   t0, 8(s2)
    li   a3, A_CNT + C_CNT + 1 + K_FIRES
    jal  ra, victim
    li   t0, ST_DONE
    add  t0, t0, s10
    sw   t0, 8(s2)
    li   a0, 0xCAFEBABE
1:  lw   t1, 8(s2)
    bne  t1, t0, fail
    j    1b

    # ---- hart 0: victim first, then drive every tile's round ----------------
hart0_b:
    li   t0, 1
    sw   t0, 0(s9)              # START
    li   a3, A_CNT + C_CNT + K_FIRES
    jal  ra, victim

    li   gp, 1
h0_round:
    li   t4, 0x31
    slli a4, gp, 4
    li   t0, SLOT_BASE
    add  a4, a4, t0             # tile h's slot
    slli a1, gp, 2
    add  a1, a1, s1             # &msip[h]
    li   a5, ST_READY
    jal  ra, wait_status
    sw   gp, 0(s11)             # TURN = h
    li   t4, 0x32
    li   a5, ST_WFI1
    jal  ra, wait_status
    jal  ra, fire_once
    li   t4, 0x33
    li   a5, ST_WFI2
    jal  ra, wait_status
    jal  ra, fire_once
    li   t4, 0x34
    li   a5, ST_VICTIM
    jal  ra, wait_status
    jal  ra, hammer
    li   t4, 0x35
    li   a5, ST_DONE
    add  a5, a5, gp
    jal  ra, wait_status
    addi gp, gp, 1
    li   t0, NHARTS
    bne  gp, t0, h0_round

    # back to legacy delivery before reporting
    csrci 0x300, 8
    csrw 0x304, x0
    li   t0, 1
    csrw 0x7C0, t0
    RVTEST_PASS

    # wait_status: poll 8(a4) == a5, bounded. Clobbers t0, t6.
wait_status:
    li   t6, WAIT_LAUNCH
1:  lw   t0, 8(a4)
    beq  t0, a5, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  ret

    # fire_once: msip at a1 = 1, wait for the victim to clear it. Clobbers t0, t6.
fire_once:
    li   t0, 1
    sw   t0, 0(a1)
    li   t6, WAIT_SHORT
1:  lw   t0, 0(a1)
    beqz t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    li   t4, 0x41
    j    fail
2:  ret

    # hammer: fire_once K_FIRES times. Clobbers t0, t1, t6, a2, and ra is saved in a6.
hammer:
    mv   a6, ra
    li   a2, K_FIRES
1:  andi t1, a2, 31             # a varying pause before each fire, 0..63 cycles
2:  addi t1, t1, -1             # in steps of one, so the arrivals are not
    bgez t1, 2b                 # phase-locked to the victim loop through the
    andi t1, a2, 1              # deterministic round trip
    beqz t1, 3f
    nop
3:
    jal  ra, fire_once
    addi a2, a2, -1
    bnez a2, 1b
    mv   ra, a6
    ret

    # victim: atomics until s3 == a3, then every word equals its expectation.
    # Clobbers t0-t3, t5, a4-a7.
victim:
    li   t4, 0x51
    lw   a4, 0(s8)
    lw   t5, 0(s2)
    lw   a6, 0(s7)
    lw   a7, 4(s2)
victim_loop:
    li   t1, 1
    amoadd.w t0, t1, (s8)
    bne  t0, a4, fail
    addi a4, a4, 1
    amoadd.w t0, t1, (s8)
    bne  t0, a4, fail
    addi a4, a4, 1
    amoxor.w t0, zero, (s8)
    bne  t0, a4, fail
    amoadd.w t0, t1, (s8)
    bne  t0, a4, fail
    addi a4, a4, 1
    amoadd.w t0, t1, (s2)
    bne  t0, t5, fail
    addi t5, t5, 1
    lr.w t0, (s7)
    bne  t0, a6, fail
    addi t0, t0, 1
    sc.w t2, t0, (s7)
    bnez t2, 1f
    addi a6, a6, 1
1:  lr.w t0, (s6)
    bne  t0, a7, fail
    addi t0, t0, 1
    sc.w t2, t0, (s6)
    bnez t2, 2f
    addi a7, a7, 1
2:  bltu s3, a3, victim_loop
    bne  s3, a3, fail           # overshot: a duplicated delivery
    li   t4, 0x52
    lw   t0, 0(s8)
    bne  t0, a4, fail
    lw   t0, 0(s2)
    bne  t0, t5, fail
    lw   t0, 0(s7)
    bne  t0, a6, fail
    lw   t0, 4(s2)
    bne  t0, a7, fail
    lw   t0, 0(s0)
    bnez t0, fail
    ret

    # level_clear: the handler must have dropped my msip. Clobbers t0, t6.
level_clear:
    li   t6, WAIT_SHORT
1:  lw   t0, 0(s0)
    beqz t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  ret

    # =====================================================================
    # The mtvec handler. Exceptions resume at mepc + 4 and record cause and
    # mtval; the legal interrupts are msip and mtip, cleared at the CLINT with a
    # bounded wait for mip to drop before MRET.
    # =====================================================================
    .align 2
std_handler:
    addi sp, sp, -12
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    sw   t2, 8(sp)
    csrr t0, 0x342              # mcause
    bltz t0, 1f
    mv   s4, t0
    csrr s5, 0x343              # mtval
    csrr t1, 0x341
    addi t1, t1, 4
    csrw 0x341, t1              # mepc + 4
    j    9f
1:  li   t1, 0x80000007
    beq  t0, t1, 5f
    li   t1, 0x80000003
    bne  t0, t1, fail
    slli t0, s10, 2
    li   t1, CLINT_BASE
    add  t1, t1, t0
    sw   x0, 0(t1)              # clear msip[me]
    li   t1, 256
2:  csrr t0, 0x344
    andi t0, t0, 8
    beqz t0, 9f
    addi t1, t1, -1
    bnez t1, 2b
    j    fail
5:  slli t0, s10, 3             # mtip: disarm MY compare, re-arm unless the
    li   t1, CLINT_BASE + CMP0_LO   # phase C quota is met
    add  t0, t0, t1
    li   t1, -1
    sw   t1, 4(t0)
    li   t1, A_CNT + C_CNT - 1
    bgeu s3, t1, 6f
    li   t1, CLINT_BASE
    lw   t1, MTIME_LO(t1)
    addi t2, s3, 1
    andi t2, t2, 15
    addi t2, t2, DELTA
    add  t1, t1, t2
    sw   t1, 0(t0)
    sw   x0, 4(t0)
6:  li   t1, 256
7:  csrr t0, 0x344              # wait for mip.MTIP to drop before MRET
    andi t0, t0, 0x80
    beqz t0, 9f
    addi t1, t1, -1
    bnez t1, 7b
    j    fail
9:  addi s3, s3, 1
    lw   t0, 0(sp)
    lw   t1, 4(sp)
    lw   t2, 8(sp)
    addi sp, sp, 12
    mret

    .option pop
#else
    li   a1, 0x5E10BAD0         # OFF build: this file needs standard delivery
    j    fail
#endif

fail:
    li   a0, 0xDEADBEEF
1:  j    1b

    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
    .align 2
priv_ctr: .word 0
priv_w:   .word 0
  TEST_DATA
RVTEST_DATA_END
