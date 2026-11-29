# See LICENSE for license details.

# VestaRV: legacy interrupts landing on atomics, on every hart
# COVERAGE GAP THIS CLOSES (verification/coverage/coverage.md): no test ever took an interrupt at an atomic's check point. irq_save was 0 in every AMO, LR and SC state on all five harts, and a tile had only ever been interrupted from SLEEPING. The core checks irq_save at AMO_WRITE, AMO_COMPLETE, LR_READ and SC_CHECK (vesta.vhd), never at the EXECUTE cycle that dispatches an atomic, so an interrupt that is pending when an atomic dispatches is taken at that atomic's own check point. Those are the exact transitions this file drives, on hart 0 and on every tile while it RUNS.
# All harts run this image: hart 0 stages it and launches the tiles, then runs the same body. Two phases per hart. PHASE A, eight self-IPI legs, each a store to the hart's own CLINT msip[h] = 0x5000 + 4*h immediately followed by an atomic, or an amoswap.w whose own AMO_WRITE raises msip: the IRQ is pending when the atomic dispatches or completes, so it lands on the atomic's check point, and each leg then asserts the atomic's architectural result survived the interrupt, the old value an AMO returned, the word it wrote, the SC's success or failure. PHASE B, THE HAMMER: a partner hart raises msip[victim] K = 64 times, each time waiting for the victim's ISR to clear it, while the victim runs a tight loop of private and shared AMOs and LR/SC pairs. The arrival of each IPI is uncorrelated with the victim's state, so over 64 arrivals every check point in the loop is hit many times over; nothing here is a calibrated delay (method rule 7), the construction saturates instead. Tile 1 hammers hart 0; hart 0 hammers each tile in turn.
# WHAT A FAILURE MEANS: an undercount or overcount on the AMO counter after the hammer is the M8/irqctx bug class, an atomic that retired twice or not at all around an IRQ_SV; an SC that succeeded after an interrupt landed between its LR and itself would be a reservation that survived IRQ_SV (vesta.vhd:1133 kills it); a wrong old value is a phantom rd commit. The ISR increments s3 only, so a mismatch between s3 and the number of IPIs sent is a lost or duplicated delivery.
# Shared words, all inside the bootrom zero range and below 0x10800 at N=18: START = 0x10670, TURN = 0x10674, per hart a 16-byte slot at 0x10680 + 0x10*h: +0 CTR (shared AMO counter, this hart only), +4 W (shared LR/SC word, this hart only), +8 STATUS (1 READY, 4 VICTIM, 0xD0E00000 + h DONE). Private words live in .data, one copy per TCM.
# PHASE C, between A and B: every hart arms its own CLINT mtimecmp[h] and runs a private lr/sc/amoadd chain whose states are all one cycle long while its mtip ISR disarms, counts and re-arms at mtime + 64 + (count mod 16), 32 times; the 16 phases spread the arrivals over LR_READ, SC_CHECK and AMO_COMPLETE with no shared round trip in the loop, which is the window the hammer reaches only by chance on hart 0.
# ISR contract: slots 83 (msip) and 84 (mtip), each saves what it touches, clears or disarms its own level before iret, bumps s3. Every wait is bounded and fails into a0 = 0xDEADBEEF with the check id in t4; the first READY wait is 100000 iterations because it covers the ROM's 4096-word tile copy.

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

#define CLINT_BASE   0x5000
#define START_W      0x10670
#define TURN_W       0x10674
#define SLOT_BASE    0x10680
#define ST_READY     1
#define ST_VICTIM    4
#define ST_DONE      0xD0E00000
#define K_FIRES      64
#define A_CNT        8
#define C_CNT        32
#define DELTA        64
#define MTIME_OFF    ((4*NHARTS + 15) & ~15)
#define MTIME_LO     (MTIME_OFF)
#define MTIME_HI     (MTIME_OFF + 4)
#define CMP0_LO      (MTIME_OFF + 0x10)
#define WAIT_SHORT   20000
#define WAIT_LAUNCH  100000

RVTEST_RV32U
RVTEST_CODE_BEGIN

    .option push
    .option arch, +zicsr
    csrr s10, mhartid
    .option pop
    bnez s10, tile_entry

    li   t0, CLINT_BASE
    sw   x0, MTIME_HI(t0)       # pin mtime hi = 0 before anyone arms a compare
    MP_STAGE_IMAGE(4096)
    MP_LAUNCH_ALL(tile_entry, 4096)

tile_entry:
    .option push
    .option arch, +zicsr
    csrr s10, mhartid           # the ISR derives its msip address from s10
    .option pop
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
    li   s3, 0                  # ISR count (the ISR owns this register)
    la   s8, priv_ctr           # private AMO word
    la   s7, priv_w             # private LR/SC word

    # =====================================================================
    # PHASE A: eight self-IPI legs. Each leaves s3 one higher.
    # =====================================================================
    # ---- L1: sw msip ; amoadd private. Old value and the word are checked.
    li   t4, 0x11
    lw   t3, 0(s8)
    li   t1, 1
    sw   t1, 0(s0)
    amoadd.w t2, t1, (s8)
    li   t6, WAIT_SHORT
1:  li   t0, 1
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  bne  t2, t3, fail           # rd is the old value
    lw   t0, 0(s8)
    addi t3, t3, 1
    bne  t0, t3, fail           # exactly one increment
    jal  ra, level_clear

    # ---- L2: sw msip ; amoadd shared.
    li   t4, 0x12
    lw   t3, 0(s2)
    li   t1, 1
    sw   t1, 0(s0)
    amoadd.w t2, t1, (s2)
    li   t6, WAIT_SHORT
1:  li   t0, 2
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  bne  t2, t3, fail
    lw   t0, 0(s2)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L3: sw msip ; lr/sc private. An IRQ between them kills the
    # ---- reservation, so a failed sc retries; the word ends old + 1.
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
    j    fail                   # sc never succeeded
2:  li   t6, WAIT_SHORT
1:  li   t0, 3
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
1:  li   t0, 4
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  lw   t0, 4(s2)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L5: sw msip ; sc with NO reservation: must fail and write nothing.
    li   t4, 0x15
    lw   t3, 0(s7)
    li   t1, 1
    sw   t1, 0(s0)
    li   t2, 0x5C0BAD00
    sc.w t0, t2, (s7)
    li   t6, WAIT_SHORT
1:  li   t5, 5
    beq  s3, t5, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  beqz t0, fail               # the sc reported success without a reservation
    lw   t0, 0(s7)
    bne  t0, t3, fail           # and must not have written
    jal  ra, level_clear

    # ---- L6: amoswap.w INTO my own msip: the AMO's write raises the IRQ.
    li   t4, 0x16
    li   t1, 1
    amoswap.w t2, t1, (s0)
    li   t6, WAIT_SHORT
1:  li   t0, 6
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  bnez t2, fail               # the level was clear before the swap
    jal  ra, level_clear

    # ---- L7: lr shared ; sw msip ; sc shared (retry on a killed reservation).
    li   t4, 0x17
    lw   t3, 4(s2)
    lr.w t2, (s6)
    li   t1, 1
    sw   t1, 0(s0)              # raised ONCE, between the lr and the sc
    addi t2, t2, 1
    sc.w t0, t2, (s6)
    beqz t0, 2f
    li   t5, 100                # the IRQ killed the reservation: plain retry
1:  lr.w t2, (s6)
    addi t2, t2, 1
    sc.w t0, t2, (s6)
    beqz t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
    j    fail
2:  li   t6, WAIT_SHORT
1:  li   t0, 7
    beq  s3, t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  lw   t0, 4(s2)
    addi t3, t3, 1
    bne  t0, t3, fail
    jal  ra, level_clear

    # ---- L8: sw msip ; nop ; amoadd private (a one-instruction skew).
    li   t4, 0x18
    lw   t3, 0(s8)
    li   t1, 1
    sw   t1, 0(s0)
    nop
    amoadd.w t2, t1, (s8)
    li   t6, WAIT_SHORT
1:  li   t0, 8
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
    li   t4, 0x19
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
    # PHASE B: the hammer.
    # =====================================================================
    li   t0, ST_READY
    sw   t0, 8(s2)              # READY: phases A and C done, s3 == A_CNT + C_CNT
    beqz s10, hart0_b

    # ---- tiles: tile 1 hammers hart 0 once hart 0 says START ------------
    li   t0, 1
    bne  s10, t0, tile_wait_turn
    li   t4, 0x21
    li   t6, WAIT_LAUNCH
1:  lw   t0, 0(s9)
    bnez t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  mv   a1, s1                 # a1 = &msip[0]
    jal  ra, hammer

tile_wait_turn:
    li   t4, 0x22
    li   t6, WAIT_LAUNCH
1:  lw   t0, 0(s11)
    beq  t0, s10, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  li   t0, ST_VICTIM
    sw   t0, 8(s2)
    jal  ra, victim
    li   t0, ST_DONE
    add  t0, t0, s10
    sw   t0, 8(s2)
    li   a0, 0xCAFEBABE         # inline PASS; keep verifying DONE
1:  lw   t1, 8(s2)
    bne  t1, t0, fail
    j    1b

    # ---- hart 0: be the victim first, then hammer every tile in turn -----
hart0_b:
    li   t0, 1
    sw   t0, 0(s9)              # START: tile 1 may hammer me
    jal  ra, victim

    li   s4, 1                  # h
h0_round:
    li   t4, 0x31
    slli t1, s4, 4
    li   t0, SLOT_BASE
    add  t1, t1, t0             # tile h's slot
    li   t6, WAIT_LAUNCH
1:  lw   t0, 8(t1)
    li   t2, ST_READY
    beq  t0, t2, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  sw   s4, 0(s11)             # TURN = h
    li   t4, 0x32
    li   t6, WAIT_SHORT
1:  lw   t0, 8(t1)
    li   t2, ST_VICTIM
    beq  t0, t2, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  slli a1, s4, 2
    add  a1, a1, s1             # a1 = &msip[h]
    jal  ra, hammer
    li   t4, 0x33
    slli t1, s4, 4
    li   t0, SLOT_BASE
    add  t1, t1, t0
    li   t2, ST_DONE
    add  t2, t2, s4
    li   t6, WAIT_SHORT
1:  lw   t0, 8(t1)
    beq  t0, t2, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  addi s4, s4, 1
    li   t0, NHARTS
    bne  s4, t0, h0_round

    RVTEST_PASS

    # =====================================================================
    # hammer: raise msip at a1 K_FIRES times, each time waiting for the
    # victim's ISR to clear it. Clobbers t0, t1, t6. Uses a2 as the counter.
    # =====================================================================
hammer:
    li   a2, K_FIRES
1:  andi t1, a2, 31             # a varying pause before each fire, 0..63 cycles
2:  addi t1, t1, -1             # in steps of one, so the arrivals are not
    bgez t1, 2b                 # phase-locked to the victim loop through the
    andi t1, a2, 1              # deterministic round trip
    beqz t1, 3f
    nop
3:
    li   t0, 1
    sw   t0, 0(a1)
    li   t6, WAIT_SHORT
2:  lw   t0, 0(a1)
    beqz t0, 3f
    addi t6, t6, -1
    bnez t6, 2b
    li   t4, 0x41
    j    fail                   # the victim never serviced this IPI
3:  addi a2, a2, -1
    bnez a2, 1b
    ret

    # =====================================================================
    # victim: run atomics until s3 == A_CNT + K_FIRES, then check that every
    # atomic retired exactly once. Clobbers t0-t3, t5, a3-a5.
    #   a3 = iterations, a4 = CTR old-value expected, a5 = sc successes
    # =====================================================================
victim:
    li   t4, 0x51
    lw   a4, 0(s8)              # private counter start
    lw   t5, 0(s2)              # shared counter start
    li   a3, 0
    li   a5, 0
    lw   t3, 0(s7)              # private W start
    lw   t2, 4(s2)              # shared W start
    mv   a6, t3
    mv   a7, t2
victim_loop:
    # four private AMOs back to back: 1-cycle states, so an arrival in any
    # phase lands on AMO_WRITE or AMO_COMPLETE
    li   t1, 1
    amoadd.w t0, t1, (s8)
    bne  t0, a4, fail
    addi a4, a4, 1
    amoadd.w t0, t1, (s8)
    bne  t0, a4, fail
    addi a4, a4, 1
    amoxor.w t0, zero, (s8)     # a read-modify-write that changes nothing
    bne  t0, a4, fail
    amoadd.w t0, t1, (s8)
    bne  t0, a4, fail
    addi a4, a4, 1
    # one shared AMO under arbiter contention
    amoadd.w t0, t1, (s2)
    bne  t0, t5, fail
    addi t5, t5, 1
    # private lr/sc pair: an interrupt between them fails the sc, legally
    lr.w t0, (s7)
    bne  t0, a6, fail
    addi t0, t0, 1
    sc.w t2, t0, (s7)
    bnez t2, 1f
    addi a6, a6, 1
    addi a5, a5, 1
1:  # shared lr/sc pair
    lr.w t0, (s6)
    bne  t0, a7, fail
    addi t0, t0, 1
    sc.w t2, t0, (s6)
    bnez t2, 2f
    addi a7, a7, 1
2:  addi a3, a3, 1
    li   t0, A_CNT + C_CNT + K_FIRES
    bltu s3, t0, victim_loop
    bne  s3, t0, fail           # overshot: a duplicated delivery
    # final words equal the running expectations
    li   t4, 0x52
    lw   t0, 0(s8)
    bne  t0, a4, fail
    lw   t0, 0(s2)
    bne  t0, t5, fail
    lw   t0, 0(s7)
    bne  t0, a6, fail
    lw   t0, 4(s2)
    bne  t0, a7, fail
    lw   t0, 0(s0)              # level is down
    bnez t0, fail
    ret

    # level_clear: the ISR must have dropped my msip. Clobbers t0, t6.
level_clear:
    li   t6, WAIT_SHORT
1:  lw   t0, 0(s0)
    beqz t0, 2f
    addi t6, t6, -1
    bnez t6, 1b
    j    fail
2:  ret

fail:
    li   a0, 0xDEADBEEF
1:  j    1b

    # ---- ISR: slot 83 (msip). Clear MY level, count, iret. ---------------
msip_isr:
    addi sp, sp, -8
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    slli t0, s10, 2
    li   t1, CLINT_BASE
    add  t1, t1, t0
    sw   x0, 0(t1)
    addi s3, s3, 1
    lw   t0, 0(sp)
    lw   t1, 4(sp)
    addi sp, sp, 8
    iret

    # ---- ISR: slot 84 (mtip). Disarm MY compare, count, re-arm unless the
    # ---- phase C quota is met. -----------------------------------------------
mtip_isr:
    addi sp, sp, -12
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    sw   t2, 8(sp)
    slli t0, s10, 3
    li   t1, CLINT_BASE + CMP0_LO
    add  t0, t0, t1
    li   t1, -1
    sw   t1, 4(t0)              # disarm: the level drops
    addi s3, s3, 1
    li   t1, A_CNT + C_CNT
    bgeu s3, t1, 1f
    li   t1, CLINT_BASE
    lw   t1, MTIME_LO(t1)
    andi t2, s3, 15
    addi t2, t2, DELTA
    add  t1, t1, t2
    sw   t1, 0(t0)
    sw   x0, 4(t0)              # re-armed
1:  lw   t0, 0(sp)
    lw   t1, 4(sp)
    lw   t2, 8(sp)
    addi sp, sp, 12
    iret

    .section .ivt, "ax"
    .org 0x14C
    jal  zero, msip_isr         # slot 83 = IRQB_CLINT_MSIP
    jal  zero, mtip_isr         # slot 84 = IRQB_CLINT_MTIP
    .previous

    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
    .align 2
priv_ctr: .word 0
priv_w:   .word 0
  TEST_DATA
RVTEST_DATA_END
