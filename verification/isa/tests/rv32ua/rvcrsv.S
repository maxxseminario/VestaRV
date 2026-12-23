# See LICENSE for license details.

# VestaRV: reserved compressed encodings take the illegal-instruction trap
# ON-ONLY, needing a trapCsr build with zcmp and zimop. Each reserved encoding runs at a word-aligned pc and at an odd halfword, and must trap with cause 2 and its own address in mepc, leaving s0 alone; the hints and legal encodings beside them must not trap.
# The encodings are raw .half words because gas refuses them, and a0 is the testbench's pass/fail monitor. Verdict codes in a1: 0x0C01xxxx encoding xxxx did not trap correctly; 0x0C02xxxx it trapped but must run; 0x0C030001 the trap CSRs do not hold what was written; 0x0C030002 cm.mva01s s0, s0 trapped or moved the wrong value; 0x5E10BAD0 built on the wrong polarity.

#include "riscv_test.h"
#include "test_macros.h"

.option norvc
.option norelax

    # One encoding that must trap, at both alignments
    .macro MUST_TRAP enc
    li   a1, 0x0C010000 + \enc
    li   s7, 0
    la   s9, 1f
    .align 2
1:  .half \enc
    .half 0x0001
    jal  s1, rs_check
    li   s7, 0
    la   s9, 2f
    .align 2
    .half 0x0001
2:  .half \enc
    jal  s1, rs_check
    .endm

    # One encoding that must run
    .macro MUST_RUN enc
    li   a1, 0x0C020000 + \enc
    li   s7, 0
    .align 2
    .half \enc
    .half 0x0001
    bnez s7, rs_fail
    bne  s0, s8, rs_fail
    .endm

RVTEST_RV32U
RVTEST_CODE_BEGIN

#if defined(CORE_ENABLE_TRAPCSR) && defined(CORE_ENABLE_ZCMP) && defined(CORE_ENABLE_ZIMOP)

    .option push
    .option arch, +zicsr

    # Standard trap delivery, no interrupts
    li   a1, 0x0C030001
    la   t0, rs_handler
    csrw 0x305, t0
    csrr t1, 0x305
    bne  t1, t0, rs_fail
    csrw 0x7C0, x0
    csrr t1, 0x7C0
    bnez t1, rs_fail
    csrw 0x304, x0
    li   s8, 0x5A5A1234
    mv   s0, s8

    # ---- must trap ----
    # c.slli, c.srli and c.srai with shamt[5] set
    MUST_TRAP 0x1406                # c.slli s0, 33
    MUST_TRAP 0x1402                # c.slli s0, 32
    MUST_TRAP 0x9005                # c.srli s0, 33
    MUST_TRAP 0x9405                # c.srai s0, 33

    # c.lui with a zero immediate, outside the c.mop.n range
    MUST_TRAP 0x6401                # c.lui s0, 0
    MUST_TRAP 0x6881                # c.lui a7, 0
    MUST_TRAP 0x6F81                # c.lui t6, 0

    # cm.mvsa01 into one register
    MUST_TRAP 0xAC22                # cm.mvsa01 s0, s0

    # ---- must run ----
    # Shift hints
    MUST_RUN  0x0402                # c.slli s0, 0
    MUST_RUN  0x0006                # c.slli x0, 1
    MUST_RUN  0x8001                # c.srli s0, 0
    MUST_RUN  0x8401                # c.srai s0, 0

    # c.lui hint, and c.mop.n
    MUST_RUN  0x6005                # c.lui x0, 1
    MUST_RUN  0x6081                # c.mop.1
    MUST_RUN  0x6781                # c.mop.15

    # cm.mva01s may name one register twice
    li   a1, 0x0C030002
    li   s0, 0x12345678
    li   s7, 0
    .align 2
    .half 0xAC62                    # cm.mva01s s0, s0
    .half 0x0001
    li   t1, 0x12345678
    bnez s7, rs_fail
    bne  a0, t1, rs_fail
    bne  a1, t1, rs_fail

    li   t1, 1
    csrw 0x7C0, t1
    RVTEST_PASS

    # Exactly one trap, with cause 2, mepc at the encoding and s0 unchanged
rs_check:
    li   t1, 1
    bne  s7, t1, rs_fail
    li   t1, 2
    bne  s5, t1, rs_fail
    bne  s6, s9, rs_fail
    bne  s0, s8, rs_fail
    jr   s1

    # Record the trap and step over the 16-bit encoding
    .align 2
rs_handler:
    addi s7, s7, 1
    csrr s5, 0x342
    csrr s6, 0x341
    addi t0, s6, 2
    csrw 0x341, t0
    mret

    .option pop

#else
    li   a1, 0x5E10BAD0
    j    rs_fail
#endif

rs_fail:
    RVTEST_FAIL

    # NOTE: RVTEST_CODE_END is 'unimp' (traps!) in this env -- never fall through.
    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
