# A TIMER0 interrupt while the core runs from flash extended memory. The ISR and its vector are in RAM.
# The flash part adds 1 to s2 forty times: with the timer off, with IRQGEN off, and with an interrupt every
# 700 cycles. Marker 0 shows IRQCR before and after its first write.
#include "myshkin_s.h"
#define P1_DIR_BOOT     (GPIO0_CS_MASK)
#define P1_SEL_BOOT     (GPIO0_MISO_MASK | GPIO0_MOSI_MASK | GPIO0_SCK_MASK | GPIO0_TRAP_MASK)
#define SPI_CR_INIT     0x304C8
#define SPI_CR_FLASH    (SPI_FEN_MASK | SPI_BR(SPI_BR_DIV2) | SPI_EN_MASK | SPI_MSB_MASK | SPI_DL_32BIT | SPI_RXSB_MASK)
    .option norvc
    .macro WAIT
    li   a6, 20
9:  addi a6, a6, -1
    bnez a6, 9b
    .endm
    .section .ivt, "ax"
    .org 4*19
    j    isr
    .org 0x150                   # where the boot ROM jumps
    j    _start

    .section .text.init, "ax"
    .globl _start
_start:
    li   sp, 0xBF00
    li   s1, PERIPH_SYSTEM0_BASE
    sw   zero, SYS_CLK_CR(s1)    # MCLK and SMCLK from HFXT
    li   a0, 0xA5A50000          # IRQCR after the boot ROM: unknown, because nothing resets it
    WAIT
    lw   a0, 0x2C(s1)
    WAIT
    li   a0, 0xA5A50000          # and after a write: 0
    WAIT
    sw   zero, 0x2C(s1)
    lw   a0, 0x2C(s1)
    WAIT
    li   t0, PERIPH_SPI0_BASE
    li   a0, PERIPH_GPIO0_BASE
    sw   zero, SPI_CR(t0)
    li   a2, P1_DIR_BOOT
    sb   a2, GPIO_PxDIR(a0)
    li   a2, P1_SEL_BOOT
    sb   a2, GPIO_PxSEL(a0)
    li   a6, SPI_CR_INIT
    sw   a6, SPI_CR(t0)
    li   a4, GPIO0_CS_MASK
    sw   a4, GPIO_PxOUTC(a0)
    li   a6, 0xAB                # flash power up
    sw   a6, SPI_TX(t0)
    li   a6, 2000
1:  addi a6, a6, -1
    bnez a6, 1b
    li   t1, 0xFFF2000           # flash offset
    sw   t1, SPI_FOS(t0)
    li   t1, SPI_CR_FLASH
    li   t2, 0x0F
    sw   t2, GPIO_PxSEL(a0)
    sw   t1, SPI_CR(t0)
    li   s5, 0x4600              # TIMER0: MCLK, compare 0 at 700
    li   t1, 700
    sw   t1, 12(s5)
    li   t1, 0x100
    sw   t1, 0(s5)
    li   t1, 1 << 19
    sw   t1, 0x14(s1)            # IRQENL
    li   s8, 0
    li   a0, 0xA5A50000
    li   t0, 0x10000
    jr   t0

isr:
    li   a7, 0xFF
    sw   a7, 4(s5)
    sw   zero, 8(s5)
    addi s8, s8, 1
    .word 0x0000000B             # retirq

    .section .flash, "ax"
    .macro COUNT n
    li   a0, 0xA5A50000 + \n
    li   s2, 0
    .rept 40
    addi s2, s2, 1
    .endr
    mv   a0, s2
    nop
    nop
    .endm
    COUNT 1                      # 40
    li   t1, 0x141
    sw   t1, 0(s5)
    COUNT 2                      # workaround: IRQGEN is off while the timer raises its flag, 40
    li   t1, 1
    sw   t1, 0x2C(s1)            # IRQGEN
    COUNT 3                      # good is 40, but the core stops
    li   a0, 0xA5A50004
    nop
    mv   a0, s8                  # interrupts taken
    nop
    nop
    li   a0, 0x600D0001
1:  j    1b
