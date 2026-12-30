# See LICENSE for license details.

# VestaRV: compressed code and narrow reads in the flash window
# Runs each function in the RAM, then from the flash with MCLK equal to SMCLK and divided by 2 and 4, and compares the results.
# The name must contain SPIFM: the bench keeps the flash selected after the boot only for such names.
# ONLY=n builds one function alone, MDIV_LAST=n sets the last clock divider.

#include "riscv_test.h"
#include "test_macros.h"
#include "myshkin_s.h"

#ifndef MDIV_LAST
#define MDIV_LAST   2
#endif
#define CR_CMD      (SPI_EN_MASK | (7 << 8) | SPI_MSB_MASK)
#define CR_WINDOW   (SPI_FEN_MASK | SPI_EN_MASK | SPI_MSB_MASK | SPI_DL_32BIT | SPI_RXSB_MASK)
#define WINDOW      0x40000
#define FOS         0xFC0000        // window address + FOS = flash address, modulo 2^24
#define PROGRESS    0x10400         // divider and function under test, for the log

RVTEST_RV32U
RVTEST_CODE_BEGIN

    li   s10, PERIPH_GPIO3_BASE     # verdict for flash_boot_tb: 5A passes, 80 fails
    li   s2, PERIPH_SYSTEM0_BASE
    sw   zero, SYS_CLK_CR(s2)       # MCLK and SMCLK from HFXT
    sw   zero, SYS_CLK_DIV_CR(s2)

    # Wake the flash
    li   s0, PERIPH_SPI0_BASE
    li   s1, PERIPH_GPIO0_BASE
    sw   zero, SPI_CR(s0)
    li   t0, 0x01
    sw   t0, GPIO_PxOUTS(s1)
    li   t1, 0x0D
    sw   t1, GPIO_PxDIR(s1)
    li   t1, 0x0E
    sw   t1, GPIO_PxSEL(s1)
    li   t1, CR_CMD
    sw   t1, SPI_CR(s0)
    sw   t0, GPIO_PxOUTC(s1)
    li   t1, 0xAB
    sw   t1, SPI_TX(s0)
    li   t2, 500
1:  addi t2, t2, -1
    bnez t2, 1b
    sw   t0, GPIO_PxOUTS(s1)
    li   t2, 3000
1:  addi t2, t2, -1
    bnez t2, 1b

    # Open the window
    sw   zero, SPI_CR(s0)
    li   t1, FOS
    sw   t1, SPI_FOS(s0)
    li   t1, 0x0F
    sw   t1, GPIO_PxSEL(s1)
    li   t1, CR_WINDOW
    sw   t1, SPI_CR(s0)

    # The payload in the flash follows two marker words
    li   a0, WINDOW
    li   a2, 1000
    li   t3, 0x5EEDF1A5
    li   t4, 0x0F1A5C0D
1:  lw   t1, 0(a0)
    addi a0, a0, 4
    addi a2, a2, -1
    beqz a2, fail
    bne  t1, t3, 1b
    lw   t1, 0(a0)
    bne  t1, t4, 1b
    addi s4, a0, 4
    la   s3, payload
    sub  s4, s4, s3                 # from an address in the RAM to the same code in the flash

    li   s5, 0                      # clock divider
divider:
    la   s6, table
    li   s7, 1                      # function
function:
    lw   s8, 0(s6)
    beqz s8, table_end
#ifdef ONLY
    li   t0, ONLY
    bne  t0, s7, skip
#endif
    jal  ra, clear
    jalr ra, s8, 0
    mv   s9, a0
    li   t0, PROGRESS
    slli t1, s5, 8
    add  t1, t1, s7
    sw   t1, 0(t0)
    jal  ra, clear
    add  t0, s8, s4
    beqz s5, 1f
    sw   s5, SYS_CLK_DIV_CR(s2)
    nop
    nop
1:  jalr ra, t0, 0
    sw   zero, SYS_CLK_DIV_CR(s2)
    bne  a0, s9, fail
skip:
    addi s6, s6, 4
    addi s7, s7, 1
    j    function
table_end:
    addi s5, s5, 1
    li   t0, MDIV_LAST
    ble  s5, t0, divider

    sw   zero, SPI_CR(s0)
    li   t0, 0x5A
    sw   t0, GPIO_PxOUTS(s10)
    RVTEST_PASS

fail:
    sw   zero, SYS_CLK_DIV_CR(s2)
    li   t0, 0x80
    sw   t0, GPIO_PxOUTS(s10)
    RVTEST_FAIL

clear:
    li   a0, 0
    li   a1, 1
    li   a2, 3
    la   a5, ram_function
    ret

    # Called from the flash
    .balign 4
.option push
.option rvc
ram_function:
    slli a0, a0, 1
    addi a0, a0, 5
    ret
.option pop

    .balign 4
table:
    .word words
    .word sequential
    .word split
    .word jump_half
    .word jump_split
    .word loop_half
    .word calls
    .word narrow
    .word narrow_next
    .word 0

    # Position independent. The comments give the address modulo 4.
    .balign 4
    .word 0x5EEDF1A5
    .word 0x0F1A5C0D
payload:

    # 1: control, no compressed code
.option push
.option norvc
words:
    addi a0, a0, 11
1:  slli a0, a0, 1
    addi a2, a2, -1
    bnez a2, 1b
    ret
.option pop

.option push
.option rvc
    # 2: compressed code in sequence
    .balign 4
sequential:
    addi a0, a0, 7                  # 0
    slli a0, a0, 3                  # 2
    add  a0, a0, a2                 # 0
    addi a0, a0, -9                 # 2
    ret                             # 0

    # 3: 32-bit instructions across a word, in sequence
    .balign 4
split:
    addi a0, a0, 3                  # 0
    addi a0, a0, 0x123              # 2, split
    xori a0, a0, 0x456              # 2, split
    slli a0, a0, 2                  # 2
    ret                             # 0

    # 4: jump to a compressed instruction at a half-word address
    .balign 4
jump_half:
    addi a0, a0, 1                  # 0
    j    1f                         # 2
    addi a0, a0, 16                 # 0
    addi a0, a0, 17                 # 2
    addi a0, a0, 18                 # 0
1:  addi a0, a0, 2                  # 2
    slli a0, a0, 2                  # 0
    ret                             # 2

    # 5: jump to a 32-bit instruction across a word
    .balign 4
jump_split:
    addi a0, a0, 1                  # 0
    j    1f                         # 2
    addi a0, a0, 16                 # 0
    addi a0, a0, 17                 # 2
    addi a0, a0, 18                 # 0
1:  addi a0, a0, 0x234              # 2, split
    slli a0, a0, 2                  # 2
    ret                             # 0

    # 6: loop with its start at a half-word address
    .balign 4
loop_half:
    nop                             # 0
1:  xori a0, a0, 0x155              # 2, split
    slli a0, a0, 1                  # 2
    add  a0, a0, a2                 # 0
    addi a2, a2, -1                 # 2
    bnez a2, 1b                     # 0
    ret                             # 2

    # 7: calls into the RAM that return to both halves of a word, and into the flash
    .balign 4
calls:
    mv   a4, ra                     # 0
    jalr a5                         # 2
    addi a0, a0, 3                  # 0
    nop                             # 2
    jalr a5                         # 0
    addi a0, a0, 0x321              # 2, split
.option push
.option norvc
    jal  ra, 1f                     # 2, split
.option pop
    slli a0, a0, 1                  # 2
    jr   a4                         # 0
1:  addi a0, a0, 6                  # 2
    ret                             # 0

    # 8: byte and half-word reads, no compressed code
    .balign 4                       # before norvc, which would drop it
.option push
.option norvc
narrow:
    auipc a3, 0
    lbu  a0, 60(a3)
    lbu  t1, 61(a3)
    slli a0, a0, 4
    add  a0, a0, t1
    lbu  t1, 62(a3)
    slli a0, a0, 4
    add  a0, a0, t1
    lb   t1, 63(a3)
    slli a0, a0, 4
    add  a0, a0, t1
    lhu  t1, 62(a3)
    add  a0, a0, t1
    ret
    nop
    .word 0x91827364
    .word 0xA5B6C7D8

    # 9: narrow read of the word in front of the next instruction
narrow_next:
    auipc a3, 0
    j    1f
    .word 0x00B50513                # addi a0, a0, 11
1:  lhu  a1, 14(a3)
    addi a0, a0, 0x111
    add  a0, a0, a1
    ret
.option pop
.option pop
    .word 0
    .word 0

    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
