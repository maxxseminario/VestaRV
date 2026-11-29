# See LICENSE for license details.

# VestaRV: legacy-delivery interrupt retracted on the cycle it rises (the irq_handler phantom-vector race)
# Every hart sweeps its own mtimecmp so that the mtip level rises at every offset around the cycle a
# software disarm store lands, under five-way CLINT contention through the arbiter. Legacy IVT delivery,
# as the environment leaves it.
# The defect: irq_handler leaves IDLE on the REGISTERED irq_found_reg but latched the LIVE
# highest_priority_irq_comb. When mtip is high for exactly one handler clock (the compare matched and the
# disarm landed the next cycle), the handler commits to a context save with latched_irq = NUM_IRQS, so
# ivt_entry = 0: the hart vectors to 0x00000000 (the ROM reset vector), a tile re-enters tile_boot and parks,
# hart 0 re-boots, and the handler waits in WAIT_EOI forever. Backlog B6 found it in random stream k6l06.
# Per iteration: read mtime, arm mtimecmp[me] = mtime + D (lo first while hi is all-ones, then hi = 0), wait
# R loop turns, disarm (hi = all-ones), settle. D sweeps 0..NDELTA-1 (96: hart 0, under four-way contention, sees an arm-to-disarm gap past 40 mtime ticks) and R sweeps 0..NROUNDS-1, so the level
# is high for every length from the whole arm-to-disarm gap down to one cycle, and zero. A short D always
# delivers (proves arming works); a long D never rises. In between the level drops just after it rose.
# The ISR disarms and counts. A delivery whose level has already dropped is legal: it is the interrupt being
# taken one instruction before the disarm, which every ISR must already tolerate.
# PASS: every hart finishes the sweep and reports DONE, took at least one mtip interrupt and at most one per
# iteration, and hart 0 never re-entered the image (MARK is outside the ROM's zeroed mailbox range, so a
# re-boot through the reset vector finds it set).
# Shared words (bank 1, never zeroed by the ROM; the sim RAM resets to zero): MARK = 0x14F00,
# DONE[h] = 0x14F10 + 4*h (0xD0E00000 + h, or 0xFA170000 | code), CNT[h] = 0x14F40 + 4*h.
# Failure codes (a0 on hart 0 is 0xDEADBEEF; t4 holds the code): 1 hart 0 re-entered the image,
# 2 a tile never reported DONE, 3 a tile reported failure, 4 no mtip interrupt taken, 5 more deliveries than
# iterations, 6 an unexpected msip/meip vector. Tile codes land in the low half of DONE[h].

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

#define CLINT_MTIME   0x5020
#define CLINT_CMP0    0x5030          /* mtimecmp[h] lo = 0x5030 + 8*h, hi = +4 */
#define MARK          0x14F00
#define DONE_BASE     0x14F10
#define CNT_BASE      0x14F40
#define MARK_MAGIC    0x5EED0001
#define NDELTA        96
#define NROUNDS       4

RVTEST_RV32U
RVTEST_CODE_BEGIN

    .option push
    .option arch, +zicsr
    csrr t0, mhartid
    .option pop
    bnez t0, race_entry

    # hart 0: a second pass through here means a vector to the reset address
    li   t4, 1
    li   t0, MARK
    lw   t1, 0(t0)
    bnez t1, race_fail
    li   t1, MARK_MAGIC
    sw   t1, 0(t0)
    li   t0, CLINT_MTIME
    sw   x0, 4(t0)                  # mtime hi = 0 before anyone arms; lo + D cannot carry
    MP_STAGE_IMAGE(4096)
    MP_LAUNCH_ALL(race_entry, 4096)

race_entry:                         # every hart; the tiles arrive here from the loader (sp only)
    .option push
    .option arch, +zicsr
    csrr s10, mhartid
    .option pop
    li   sp, 0xBFF0
    slli t0, s10, 3
    li   s2, CLINT_CMP0
    add  s2, s2, t0                 # s2 = &mtimecmp[me]; the ISR uses it
    li   s3, CLINT_MTIME
    la   s4, isr_cnt                # private counter; the ISR uses it
    sw   x0, 0(s4)
    li   s5, -1                     # the disarm value, kept live so the disarm store issues at once
    li   s7, 0                      # D
    li   s8, 0                      # R
    # stagger the harts so their arbiter phases differ
    slli t3, s10, 3
1:  beqz t3, race_loop
    addi t3, t3, -1
    j    1b

race_loop:
    lw   t1, 0(s3)                  # mtime lo
    add  t1, t1, s7
    sw   t1, 0(s2)                  # mtimecmp lo (hi still all-ones: quiet)
    sw   x0, 4(s2)                  # hi = 0: ARMED
    mv   t3, s8
2:  beqz t3, 3f                     # R loop turns between arm and disarm
    addi t3, t3, -1
    j    2b
3:  sw   s5, 4(s2)                  # DISARM: the level may have risen on this very cycle
    li   t3, 32                     # settle: a delivered ISR finishes before the next arm
4:  addi t3, t3, -1
    bnez t3, 4b
    addi s7, s7, 1
    li   t0, NDELTA
    bne  s7, t0, race_loop
    li   s7, 0
    addi s8, s8, 1
    li   t0, NROUNDS
    bne  s8, t0, race_loop

    # publish my count, then check it
    lw   t1, 0(s4)
    slli t0, s10, 2
    li   t2, CNT_BASE
    add  t2, t2, t0
    sw   t1, 0(t2)
    li   t4, 4
    beqz t1, race_fail
    li   t4, 5
    li   t0, NDELTA*NROUNDS
    bltu t0, t1, race_fail
    beqz s10, race_wait

    # tile: DONE, then spin
    slli t0, s10, 2
    li   t1, DONE_BASE
    add  t0, t0, t1
    li   t1, 0xD0E00000
    add  t1, t1, s10
    sw   t1, 0(t0)
    li   a0, 0xCAFEBABE
5:  j    5b

race_wait:                          # hart 0: every tile must report
    li   s7, 1
6:  slli t0, s7, 2
    li   t1, DONE_BASE
    add  s9, t0, t1
    li   t5, 200000
7:  lw   t3, 0(s9)
    li   t1, 0xD0E00000
    add  t1, t1, s7
    beq  t3, t1, 8f
    li   t4, 3
    srli t1, t3, 16
    li   t2, 0xFA17
    beq  t1, t2, race_fail
    addi t5, t5, -1
    bnez t5, 7b
    li   t4, 2
    j    race_fail
8:  addi s7, s7, 1
    li   t0, NHARTS
    bne  s7, t0, 6b
    RVTEST_PASS

race_fail:                          # t4 = code
    .option push
    .option arch, +zicsr
    csrr t0, mhartid
    .option pop
    beqz t0, 9f
    slli t0, t0, 2
    li   t1, DONE_BASE
    add  t0, t0, t1
    li   t1, 0xFA170000
    or   t1, t1, t4
    sw   t1, 0(t0)
    li   a0, 0xDEADBEEF
1:  j    1b
9:  RVTEST_FAIL

    # ---- legacy IVT handlers: hardware pushes only the return PC at sp-4 -------------
race_mtip_isr:
    addi sp, sp, -8
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    li   t0, -1
    sw   t0, 4(s2)                  # disarm: the level drops before iret
    lw   t1, 0(s4)
    addi t1, t1, 1
    sw   t1, 0(s4)
    lw   t0, 0(sp)
    lw   t1, 4(sp)
    addi sp, sp, 8
    iret

race_unexpected:
    li   t4, 6
    j    race_fail

    .section .ivt, "ax"
    .org 0x14C
    jal  zero, race_unexpected      # 83 msip: never raised after the launch
    jal  zero, race_mtip_isr        # 84 mtip
    jal  zero, race_unexpected      # 85 meip: never routed
    .previous

    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
isr_cnt: .word 0
RVTEST_DATA_END
