# Peripheral, clock and nested-interrupt errata, run from RAM on the whole chip. chip.sh wires the pins
# (see PERIPH_WIRES there). Result n leaves through a0 after the marker 0xA5A50000 + n.
# "good" is what a chip without the defect returns; the workaround lines use the same setup.
    .option norvc
    .equ SYS,   0x4900
    .equ GPIO1, 0x4100
    .equ GPIO2, 0x4800
    .equ GPIO3, 0x4D00
    .equ SPI1,  0x4300
    .equ UART0, 0x4400
    .equ UART1, 0x4500
    .equ TIM0,  0x4600
    .equ TIM1,  0x4700
    .equ I2C0,  0x4E00
    .equ OUTS,  8
    .equ OUTC,  12
    .equ PDIR,  0x14
    .equ PSEL,  0x24
#ifndef STEPS
#define STEPS 200
#endif

    .macro RETIRQ
    .word 0x0000000B
    .endm
    .macro DLY n                 # about 2n MCLK cycles
    li   t6, \n
1:  addi t6, t6, -1
    bnez t6, 1b
    .endm
    .macro LRW d, a              # lr.w d, (a)
    .insn r 0x2F, 2, 0x08, \d, \a, x0
    .endm
    .macro PUT n, r
    li   a0, 0xA5A50000 + \n
    DLY  15
    mv   a0, \r
    DLY  15
    .endm

    .section .ivt, "ax"
    .org 4*13
    j    isr_rx
    .org 4*19
    j    isr_inner
    .org 4*25
    j    isr_outer
    .org 0x150                   # where the boot ROM jumps
    j    _start

    .section .text.init, "ax"
    .globl _start
_start:
    li   sp, 0xBF00
    li   s1, SYS
    li   s2, SPI1
    li   s3, UART0
    li   s4, UART1
    li   s5, TIM0
    li   s6, TIM1
    li   s7, GPIO2
    sw   zero, 0(s1)             # MCLK and SMCLK from HFXT, both /1
    sw   zero, 0x2C(s1)          # IRQCR has no reset value
    li   t0, GPIO1
    li   t1, 0xFE
    sw   t1, PSEL(t0)            # SPI1, UART0, UART1
    li   t1, 0xF3
    sw   t1, PDIR(s7)            # P3 drives the bench, except T0CAP0 and T0CAP1
    li   t0, GPIO3
    li   t1, 0x03
    sw   t1, PSEL(t0)            # I2C0
#ifdef FIRST
    j    nested
#endif
#ifdef SHORT
    j    dividers
#endif
#ifdef SLAVE
    li   t0, 0x0380              # a master frame gives the netlist a known state
    sw   t0, 0(s2)
    sw   t0, 8(s2)
    DLY  100
    lw   t0, 12(s2)
#else

# 0-2: time for two SPI frames of 1040 cycles, the second queued after SPITEIF.
    li   t0, 0x4080              # master, 8 bits, SPIBR = 0x40
    sw   t0, 0(s2)
    .macro SPI2 n, wait
    li   t0, 3
    sw   t0, 4(s2)
    csrw mcycle, zero
    sw   t0, 8(s2)
1:  lw   t0, 4(s2)
    andi t0, t0, 1
    beqz t0, 1b
    DLY  \wait
    sw   t0, 8(s2)
2:  lw   t0, 4(s2)
    andi t0, t0, 4
    bnez t0, 2b
    csrr t1, mcycle
    PUT  \n, t1
    .endm
    SPI2 0, 1                    # at once: good is above 2000
    SPI2 1, 20                   # still inside the half SCK period
    SPI2 2, 40                   # workaround: one half SCK period later

# 3-5: the same with UART1 and TEIF, frames of 1280 cycles, bits of 128.
    li   t0, 7
    sw   t0, 8(s3)
    sw   t0, 8(s4)
    li   t0, 0x20
    sw   t0, 0(s3)
    sw   t0, 0(s4)
    .macro UART2 n, wait
    li   t0, 3
    sw   t0, 4(s4)
    csrw mcycle, zero
    sw   t0, 16(s4)
1:  lw   t0, 4(s4)
    andi t0, t0, 2
    beqz t0, 1b
    DLY  \wait
    sw   t0, 16(s4)
2:  lw   t0, 4(s4)
    andi t0, t0, 0x40
    bnez t0, 2b
    csrr t1, mcycle
    PUT  \n, t1
    .endm
    UART2 3, 1                   # good is above 2500
    UART2 4, 50
    UART2 5, 80                  # workaround: one bit time later

# 6-9: UART0 receives a byte while software leaves its registers alone after reading UART0RX.
    .macro SEND v                # UART1 sends, no UART0 access
    li   t0, \v
    sw   t0, 16(s4)
2:  lw   t0, 4(s4)
    andi t0, t0, 0x40
    bnez t0, 2b
    DLY  200
    .endm
    lw   t0, 12(s3)
    lw   t0, 4(s3)
    SEND 0xA5
    lw   t1, 12(s3)              # reads 0xA5, starts the clear
    SEND 0x5A
    lw   t1, 4(s3)
    PUT  6, t1                   # UART0SR: good has RCIF, bit 2
    lw   t1, 12(s3)
    PUT  7, t1                   # UART0RX, 0x5A: only the flag is lost
    lw   t1, 4(s3)               # workaround: any access to UART0 ends the clear
    SEND 0x33
    lw   t1, 4(s3)
    PUT  8, t1
    lw   t1, 12(s3)
    PUT  9, t1

# 10-11: receive interrupts for four bytes, the ISR reading only UART0RX, then UART0SR as well.
    li   t0, 0x2000
    sw   t0, 0x14(s1)            # IRQENL: UART0 receive
    li   t0, 0x24
    sw   t0, 0(s3)
    .macro RXIRQ n
    li   s8, 0
    li   t0, 1
    sw   t0, 0x2C(s1)
    SEND 1
    SEND 2
    SEND 3
    SEND 4
    PUT  \n, s8                  # good is 4
    sw   zero, 0x2C(s1)
    lw   t0, 12(s3)
    lw   t0, 4(s3)
    .endm
    li   s11, 0
    RXIRQ 10
    li   s11, 1
    RXIRQ 11
    li   t0, 0x20
    sw   t0, 0(s3)
    sw   zero, 0x14(s1)

# 12-13: TCIF of a frame during which software clears TEIF and TCIF in UART1SR.
    .macro TCCLR n, extra
    li   t0, 0x11
    sw   t0, 16(s4)
    DLY  100
    li   t0, 3
    sw   t0, 4(s4)
    .if \extra
    lw   t0, 4(s4)
    .endif
    DLY  1000
    lw   t1, 4(s4)
    andi t1, t1, 1
    PUT  \n, t1                  # good is 1
    .endm
    TCCLR 12, 0
    TCCLR 13, 1                  # workaround: a read after the clear

# 14-19: SPI1 master with MOSI wired to MISO. SPI1RX is read on every cycle around the end of the
# second of two frames.
    li   t0, 0x0380
    sw   t0, 0(s2)
    li   a2, 0                   # lost: the first frame was read and SPITCIF ends at 0
    li   a3, 0                   # the first frame was read and SPITCIF ends at 1
    li   a4, 0                   # the second frame was read
    li   a5, 0                   # anything else
    li   a6, -1                  # SPI1RX after a loss
    li   s8, 0
sweep_m:
    li   t0, 3
    sw   t0, 4(s2)
    li   t2, 0xA5
    li   t3, 0x3C
    sw   t2, 8(s2)
    DLY  12
    sw   t3, 8(s2)
    DLY  38
    la   t0, sled_m
    slli t1, s8, 2
    add  t0, t0, t1
    jr   t0
sled_m:
    .rept 40
    nop
    .endr
    lw   t1, 12(s2)
    DLY  60
    lw   t4, 4(s2)
    andi t4, t4, 2
    lw   t5, 12(s2)
    jal  ra, classify
    addi s8, s8, 1
    li   t0, 40
    bne  s8, t0, sweep_m
    PUT  14, a2                  # good is 0
    PUT  15, a3
    PUT  16, a4
    PUT  17, a5                  # 0
    PUT  18, a6                  # 0x3C: the data is there

#endif

# 19-23: the same with SPI1 as a slave; the bench delays SCK by a step per pass.
    li   t0, 0x80
    sw   t0, 0(s2)
    li   t0, 0x40081             # slave, CPHA = 1
    sw   t0, 0(s2)
    li   t0, 0x80
    sw   t0, OUTS(s7)            # step 0
    sw   t0, OUTC(s7)
    li   a2, 0
    li   a3, 0
    li   a4, 0
    li   a5, 0
    li   a6, -1
    li   s8, 0
sweep_s:
    li   t0, 3
    sw   t0, 4(s2)
    li   t2, 0xA5
    li   t3, 0x3C
    mv   s9, t2
    li   s10, 8
    jal  ra, spi_bits
    mv   s9, t3
    li   s10, 7
    jal  ra, spi_bits
    li   t1, 0x10                # the last bit of 0x3C is 0
    sw   t1, OUTC(s7)
    li   t1, 0x20
    sw   t1, OUTS(s7)
    DLY  6
    sw   t1, OUTC(s7)            # the last SCK edge
    lw   t1, 12(s2)
    DLY  60
    lw   t4, 4(s2)
    andi t4, t4, 2
    lw   t5, 12(s2)
    jal  ra, classify
    li   t0, 0x40
    sw   t0, OUTS(s7)
    sw   t0, OUTC(s7)
    li   t0, 0x80
    sw   t0, 0(s2)
    li   t0, 0x40081
    sw   t0, 0(s2)
    addi s8, s8, 1
    li   t0, STEPS
    bne  s8, t0, sweep_s
    PUT  19, a2                  # good is 0
    PUT  20, a3
    PUT  21, a4
    PUT  22, a5
    PUT  23, a6

# 66-69: SPI1RX of the slave between frames, during the next frame and after CS1 rises.
    li   s9, 0xA5
    li   s10, 8
    jal  ra, spi_bits
    lw   t1, 12(s2)
    PUT  66, t1                  # workaround, 0xA5: the read before the next frame
    li   s9, 0x3C
    li   s10, 1
    jal  ra, spi_bits
    lw   t1, 12(s2)
    PUT  67, t1                  # good is 0xA5; the netlist has lost it after one bit
    li   s9, 0x3C >> 1
    li   s10, 7
    jal  ra, spi_bits
    lw   t1, 12(s2)
    PUT  68, t1                  # workaround, 0x3C: the read before CS1 rises
    li   t0, 2
    sw   t0, OUTS(s7)
    DLY  6
    lw   t1, 12(s2)
    PUT  69, t1                  # good is 0x3C
    sw   t0, OUTC(s7)
    sw   zero, 0(s2)
#ifndef SLAVE

# 24-27: a T0CAP0 edge around the clear of TCAP0IF; the bench delays the edge by a step per pass.
# T0CAP1 gets the same edge, and its flag is cleared a little earlier.
    li   t0, 0x80
    sw   t0, OUTS(s7)
    sw   t0, OUTC(s7)
    li   t0, 0xD40               # MCLK, TEN, TCAP0EN, TCAP1EN
    sw   t0, 0(s5)
    DLY  40
    li   a2, 0                   # lost: neither a new value nor a flag
    li   a3, 0                   # flag set after the clear
    li   a4, 0                   # captured before the clear
    li   a5, 0                   # lost on both channels
    li   s8, 0
sweep_c:
    li   t0, 0xFF
    sw   t0, 4(s5)
    lw   t2, 24(s5)
    lw   a6, 28(s5)
    li   t0, 1
    li   t1, 0x10
    li   t3, 0x20
    sw   t3, 4(s5)
    nop
    sw   t0, OUTS(s7)            # the bench raises both pins a little later
    sw   t1, 4(s5)
    DLY  20
    sw   t0, OUTC(s7)
    lw   t3, 4(s5)
    andi t3, t3, 0x10
    lw   t4, 24(s5)
    bnez t3, 1f
    bne  t4, t2, 2f
    addi a2, a2, 1
    lw   t4, 28(s5)
    bne  t4, a6, 3f
    addi a5, a5, 1
    j    3f
1:  addi a3, a3, 1
    j    3f
2:  addi a4, a4, 1
3:  li   t0, 0x40
    sw   t0, OUTS(s7)
    sw   t0, OUTC(s7)
    addi s8, s8, 1
    li   t0, STEPS
    bne  s8, t0, sweep_c
    PUT  24, a2                  # good is 0
    PUT  25, a3
    PUT  26, a4
    PUT  27, a5                  # workaround: 0
    sw   zero, 0(s5)

# 28-31: I2C0AR written with 0x2A, then read with loads and with lr.w. I2C0CR is 0x100000.
    li   t0, I2C0
    li   t1, 0x100000
    sw   t1, 0(t0)
    li   t1, 0x2A
    sw   t1, 28(t0)
    lw   t2, 28(t0)
    PUT  28, t2                  # good is 0x2A
    lbu  t2, 28(t0)
    PUT  29, t2                  # good is 0x2A
    addi t1, t0, 28
    LRW  t2, t1
    PUT  30, t2                  # workaround: lr.w
    addi t1, t0, 8
    LRW  t2, t1
    PUT  31, t2                  # I2C0SR by lr.w: 0, the bus is idle

# 32-35: the end of an I2C0 slave byte around the clear of I2CSXC, SCL delayed by a step per pass.
    li   t0, 0x80
    sw   t0, OUTS(s7)
    sw   t0, OUTC(s7)
    li   a2, 0                   # lost: neither I2CSXC nor I2CSOVF
    li   a3, 0                   # I2CSXC
    li   a4, 0                   # I2CSOVF
    li   a5, 0                   # wrong data
    li   s8, 0
    li   t0, I2C0
    li   t1, 0x2A
    sw   t1, 28(t0)
sweep_i:
    li   t0, 0x30
    sw   t0, OUTS(s7)            # SDA = SCL = 1
    DLY  12
    li   t0, I2C0
    li   t1, 0x100000
    sw   t1, 0(t0)               # I2CSEN
    li   t1, 0x1FFF
    sw   t1, 8(t0)
    li   t1, 0x10
    sw   t1, OUTC(s7)            # START
    DLY  12
    li   t1, 0x20
    sw   t1, OUTC(s7)
    DLY  12
    li   s9, 0x54
    li   s10, 8
    jal  ra, i2c_bits
    li   s9, 1
    li   s10, 1
    jal  ra, i2c_bits            # acknowledge
    li   s9, 0xC3
    li   s10, 8
    jal  ra, i2c_bits
    li   s9, 1
    li   s10, 1
    jal  ra, i2c_bits
    li   s9, 0x69 >> 1
    li   s10, 7
    slli s9, s9, 1
    jal  ra, i2c_bits
    li   t1, 0x10
    sw   t1, OUTS(s7)
    DLY  12
    li   t1, 0x20
    sw   t1, OUTS(s7)
    DLY  12
    li   t0, I2C0
    li   t2, 0x100
    sw   t1, OUTC(s7)            # the byte ends
    sw   t2, 8(t0)
    DLY  12
    addi t1, t0, 8
    LRW  t3, t1
    addi t1, t0, 24
    LRW  t4, t1
    li   t5, 0x69
    beq  t4, t5, 1f
    addi a5, a5, 1
1:  andi t5, t3, 0x100
    andi t6, t3, 0x400
    bnez t5, 1f
    bnez t6, 2f
    addi a2, a2, 1
    j    3f
1:  addi a3, a3, 1
    j    3f
2:  addi a4, a4, 1
3:  sw   zero, 0(t0)
    li   t0, 0x40
    sw   t0, OUTS(s7)
    sw   t0, OUTC(s7)
    addi s8, s8, 1
    li   t0, STEPS
    bne  s8, t0, sweep_i
    PUT  32, a2                  # good is 0
    PUT  33, a3
    PUT  34, a4
    PUT  35, a5                  # 0

# 36-47: a higher-priority interrupt on every cycle of a running ISR.
# TIMER1 compare 0 (IRQ 25) starts the outer ISR, TIMER0 compare 0 (IRQ 19) preempts it.
nested:
    li   t0, 0x02080000
    sw   t0, 0x14(s1)
    li   t0, 0x00080000
    sw   t0, 0x20(s1)            # IRQPRIL: TIMER0 compare 0 is the higher priority
    li   t0, 0x100
    sw   t0, 0(s5)
    sw   t0, 0(s6)
    DLY  50
    .macro NEST n, cr, first, last
    li   a2, 0                   # passes where the return of the outer ISR was dropped
    li   a3, 0                   # passes that end with a wrong stack pointer
    li   a4, 0                   # inner interrupts taken
    li   a5, 0                   # outer interrupts taken
    li   s8, \first
9:  li   t0, 0x100
    sw   t0, 0(s5)
    sw   t0, 0(s6)
    li   t0, 0xFF
    sw   t0, 4(s5)
    sw   t0, 4(s6)
    sw   zero, 8(s5)
    sw   zero, 8(s6)
    li   t0, 40
    sw   t0, 12(s6)
    add  t0, t0, s8
    sw   t0, 12(s5)
    li   sp, 0xBF00
    li   s9, 0
    li   t0, 0x141
    li   t1, \cr
    sw   t1, 0x2C(s1)
    sw   t0, 0(s6)
    sw   t0, 0(s5)
    DLY  150
    sw   zero, 0x2C(s1)
    beqz s9, 4f
    addi a2, a2, 1
4:  li   t0, 0xBF00
    beq  sp, t0, 5f
    addi a3, a3, 1
5:  addi s8, s8, 1
    li   t0, \last
    bne  s8, t0, 9b
    PUT  \n, a2
    PUT  \n+1, a3
    PUT  \n+2, a4
    PUT  \n+3, a5
    .endm
#ifdef FIRST
    NEST 40, 3, FIRST, FIRST+1   # one pass from reset, because a nested interrupt spoils the later ones
    j    end
#endif
    NEST 36, 1, 0, 64            # IRQRECEN = 0, the workaround: 0, 0, 64, 64
    NEST 40, 3, 0, 64            # IRQRECEN = 1: good is the same
    NEST 44, 1, 0, 64            # and IRQRECEN = 0 again
    sw   zero, 0x14(s1)

# 48-54: TIMER0 on LFXT, LFXTOFF set, then TIMER0 moved to MCLK.
    .macro VALS n, d             # counts in a fixed time
    lw   t2, 8(s5)
    DLY  \d
    lw   t3, 8(s5)
    sub  t3, t3, t2
    PUT  \n, t3
    .endm
    li   t0, 0x240
    sw   t0, 0(s5)
    DLY  3000
    VALS 48, 1500                # 4 or 5: runs from LFXT
    li   t0, 0x20
    sw   t0, 0(s1)
    DLY  1000
    VALS 49, 1500                # 0: LFXT is off
    li   t0, 0x140
    sw   t0, 0(s5)
    DLY  3000
    VALS 50, 100                 # good is above 200
    sw   zero, 0(s1)
    DLY  3000
    VALS 51, 100                 # runs once LFXT is back
    li   t0, 0x240
    sw   t0, 0(s5)
    DLY  3000
    li   t0, 0x140
    sw   t0, 0(s5)
    DLY  3000
    li   t0, 0x20
    sw   t0, 0(s1)
    DLY  1000
    VALS 52, 100                 # workaround: move the timer first
    sw   zero, 0(s1)
    li   t0, 0x40                # the same with SMCLK and SMCLKOFF
    sw   t0, 0(s5)
    DLY  50
    li   t0, 0x10
    sw   t0, 0(s1)
    li   t0, 0x140
    sw   t0, 0(s5)
    DLY  50
    VALS 53, 100                 # good is above 200
    sw   zero, 0(s1)
    DLY  50
    VALS 54, 100

# 55-58: TIMER0 taken from HFXT to LFXT and back after 1000 cycles. mcycle over the same time is the control.
    li   t0, 0x340
    li   t1, 0x240
    sw   t0, 0(s5)
    DLY  50
    csrr t3, mcycle
    lw   t2, 8(s5)
    sw   t1, 0(s5)
    DLY  500
    sw   t0, 0(s5)
    DLY  2000
    lw   t4, 8(s5)
    csrr t5, mcycle
    sub  t4, t4, t2
    sub  t5, t5, t3
    PUT  55, t4
    PUT  56, t5
    VALS 57, 1500                # good is above 3000
    sw   t1, 0(s5)
    DLY  3000
    sw   t0, 0(s5)
    DLY  3000
    VALS 58, 1500                # workaround: wait before the second change

# 59-61: reserved encodings. An illegal instruction would stop the core here.
    li   t0, 3
    li   t1, 5
    li   t2, 0
    .insn r 0x33, 1, 0x20, t2, t0, t1
    PUT  59, t2                  # sll with funct7 0x20
    li   t2, 0
    .insn r 0x13, 1, 0x01, t2, t0, x4
    PUT  60, t2                  # slli with shamt 36
    li   t2, 0
    .insn r 0x33, 3, 0x20, t2, t0, t1
    PUT  61, t2                  # sltu with funct7 0x20

# 62-64: SMCLK /2, then /1. TIMER0 counts SMCLK.
dividers:
    li   t0, 0x40
    sw   t0, 0(s5)
    DLY  50
    li   t0, 0x08
    sw   t0, 4(s1)
    DLY  50
    VALS 62, 100                 # about 100
    sw   zero, 4(s1)
    DLY  50
    VALS 63, 100                 # good is about 200
    li   t0, 0x10
    sw   t0, 4(s1)
    DLY  50
    VALS 64, 100                 # about 50: another divider starts it again

# 65: MCLK from SMCLK with a divider set runs; what follows shows that it stops.
    li   t0, 0x01
    sw   t0, 0(s1)
    DLY  50
    VALS 65, 100
    sw   zero, 0(s1)
    DLY  50
    li   t0, 0x01
    sw   t0, 0(s1)
    DLY  50
#endif
end:
    li   a0, 0x600D0001
    DLY  100
#if defined(FIRST) || defined(SLAVE)
#elif LAST == 1
    sw   zero, 4(s1)             # MCLK stops: the divider goes to /1
#else
    li   t0, 0x11
    sw   t0, 0(s1)               # MCLK stops: SMCLKOFF
#endif
    DLY  100
    li   a0, 0xCAFEBABE
1:  j    1b

# One pass of the SPI sweeps: t1 is the word read, t4 is SPITCIF and t5 SPI1RX afterwards.
classify:
    beq  t1, t3, 2f
    bnez t4, 1f
    addi a2, a2, 1
    mv   a6, t5
    ret
1:  addi a3, a3, 1
    ret
2:  bnez t4, 3f
    addi a4, a4, 1
    ret
3:  addi a5, a5, 1
    ret

# s10 bits of s9, LSB first, on SCK (P3.5) and MOSI (P3.4), CPHA = 1.
spi_bits:
    li   t1, 0x20
    li   t4, 0x10
5:  andi t0, s9, 1
    beqz t0, 2f
    sw   t4, OUTS(s7)
    j    3f
2:  sw   t4, OUTC(s7)
3:  sw   t1, OUTS(s7)
    DLY  6
    sw   t1, OUTC(s7)
    DLY  6
    srli s9, s9, 1
    addi s10, s10, -1
    bnez s10, 5b
    ret

# s10 bits of s9, MSB (bit 7) first unless there is one, on SCL (P3.5) and SDA (P3.4).
i2c_bits:
    li   t1, 0x20
    li   t4, 0x10
5:  addi t0, s10, -1
    andi t2, s9, 0x80
    bnez t2, 4f
    bnez t0, 2f
    andi t2, s9, 1
    beqz t2, 2f
4:  sw   t4, OUTS(s7)
    j    3f
2:  sw   t4, OUTC(s7)
3:  DLY  8
    sw   t1, OUTS(s7)
    DLY  8
    sw   t1, OUTC(s7)
    DLY  8
    slli s9, s9, 1
    addi s10, s10, -1
    bnez s10, 5b
    ret

isr_rx:
    lw   a7, 12(s3)
    addi s8, s8, 1
    beqz s11, 1f
    lw   a7, 4(s3)
1:  RETIRQ

isr_inner:
    li   a7, 0xFF
    sw   a7, 4(s5)
    addi a4, a4, 1
    RETIRQ

isr_outer:
    li   a6, 0xFF
    sw   a6, 4(s6)
    addi a5, a5, 1
    nop
    nop
    nop
    nop
    RETIRQ
    addi s9, s9, 1               # reached only when the retirq above was dropped
    RETIRQ
