# I2C0 master and compressed shift errata, run from RAM on the whole chip. chip.sh wires P3.4 to SDA0 and
# P3.5 to SCL0 (see PERIPH_WIRES there), and this program is also the slave and the second master.
# Result n leaves through a0 after the marker 0xA5A50000 + n. "good" is what a chip without the
# defect returns; the workaround lines use the same setup.
    .option norvc
    .equ SYS,   0x4900
    .equ GPIO2, 0x4800
    .equ GPIO3, 0x4D00
    .equ I2C0,  0x4E00
    .equ OUTS,  8
    .equ OUTC,  12
    .equ PDIR,  0x14
    .equ PSEL,  0x24
    .equ SDA,   0x10
    .equ SCL,   0x20
    .equ MRB,   1
    .equ MSP,   2
    .equ MST,   4
    .equ SPR,   0x01
    .equ STR,   0x02
    .equ MXC,   0x04
    .equ MNR,   0x08
    .equ MSPS,  0x40
    .equ MSTS,  0x80
    .equ CR,    0x20C000         # I2CMEN, master clock SMCLK / 64
    .equ HOLD,  500

    .macro DLY n                 # about 2n MCLK cycles
    li   t6, \n
1:  addi t6, t6, -1
    bnez t6, 1b
    .endm
    .macro PUT n, r
    li   a0, 0xA5A50000 + \n
    DLY  15
    mv   a0, \r
    DLY  15
    .endm
    .macro LOW w                 # pull a wire low
    li   t0, \w
    sw   t0, OUTC(s7)
    .endm
    .macro FREE w
    li   t0, \w
    sw   t0, OUTS(s7)
    .endm
    .macro CMD c                 # write I2C0FCR
    li   t0, \c
    sw   t0, 4(s5)
    .endm
    .macro CLR                   # clear all flags
    li   t0, 0x1FFF
    sw   t0, 8(s5)
    .endm
    .macro SR d                  # loads from I2C0 return I2C0CR, so read with lr.w
    addi t1, s5, 8
    .insn r 0x2F, 2, 0x08, \d, t1, x0
    .endm
    .macro WAIT m                # until a flag of m sets, or a time limit
    li   a1, \m
    jal  s10, wait_flag
    .endm
    .macro RESTART               # free wires, module off and on
    FREE SDA+SCL
    sw   zero, 0(s5)
    DLY  100
    li   t0, CR
    sw   t0, 0(s5)
    CLR
    .endm
    .macro ADDR a                # START, then address byte a with an acknowledge
    CMD  MST
    WAIT MSTS
    li   a3, \a
    jal  s11, send_ack
    .endm

    .section .ivt, "ax"
    .org 0x150                   # where the boot ROM jumps
    j    _start

    .section .text.init, "ax"
    .globl _start
_start:
    li   sp, 0xBF00
    li   s0, 0
    li   s1, SYS
    li   s5, I2C0
    li   s6, GPIO3
    li   s7, GPIO2
    sw   zero, 0(s1)             # MCLK and SMCLK from HFXT, both /1
    sw   zero, 0x2C(s1)          # IRQCR has no reset value
    li   t0, 0xB0
    sw   t0, OUTS(s7)            # wires free, bench delay step 0
    li   t0, 0xF3
    sw   t0, PDIR(s7)
    li   t0, 0x80
    sw   t0, OUTC(s7)
    li   t0, 0x03
    sw   t0, PSEL(s6)            # I2C0

# 0-1: a two-byte read, 0xA5 then 0x3C, with SCL held low from the end of the first byte.
    .macro READ2 n, early
    RESTART
    ADDR 0x55
    CLR
    CMD  MRB
    li   a3, 0xA5
    jal  s11, slave_byte
    LOW  SCL
    WAIT MXC
    CLR
    .if \early
    CMD  MRB
    .endif
    DLY  HOLD
    FREE SCL
    .if !\early
    CMD  MRB
    .endif
    jal  s10, scl_hi             # the acknowledge
    jal  s10, scl_lo
    li   a3, 0x3C
    jal  s11, slave_byte
    WAIT MXC
    addi t1, s5, 16
    .insn r 0x2F, 2, 0x08, a4, t1, x0
    PUT  \n, a4
    .endm
    READ2 0, 1                   # good is 0x3C
    READ2 1, 0                   # workaround, 0x3C: command after the hold

# 2-5: I2CMNR after a one-byte read that ends with a STOP, then with a repeated START.
    .macro READ1 n, c, f
    RESTART
    ADDR 0x55
    CLR
    CMD  MRB
    li   a3, 0xA5
    jal  s11, slave_byte
    WAIT MXC
    CLR
    CMD  \c
    WAIT \f
    andi a4, a2, MNR
    PUT  \n, a4
    .endm
    READ1 2, MSP, MSPS           # good is 0
    CLR                          # workaround: clear the flag after the read
    ADDR 0x54
    SR   a4
    andi a4, a4, MNR
    PUT  3, a4                   # 0: the slave acknowledged
    CLR
    li   a3, 0x54
    jal  s11, send_nack
    SR   a4
    andi a4, a4, MNR
    PUT  4, a4                   # 8: a NACK from the slave
    READ1 5, MST, MSTS           # good is 0

# 6-9: a STOP after a write, with SCL held low from the end of the acknowledge.
    .macro FLAGS n, m
    SR   a4
    li   t0, \m
    and  a4, a4, t0
    PUT  \n, a4
    .endm
    .macro ENDW n, c, f, m, early
    RESTART
    ADDR 0x54
    LOW  SCL
    WAIT MXC
    CLR
    .if \early
    CMD  \c
    WAIT \f
    FREE SCL
    .else
    DLY  HOLD
    FREE SCL
    CMD  \c
    WAIT \f
    .endif
    DLY  200
    FLAGS \n, \m
    .endm
    ENDW 6, MSP, MSPS, 0xC041, 1 # good is 0x0041: I2CMSPS and I2CSPR, bus idle
    CLR
    CMD  MST
    WAIT MSTS
    andi a4, a2, MSTS
    PUT  7, a4                   # good is 0x80: the next START
    .macro GOODW n               # a complete write after the module is turned off and on
    RESTART
    ADDR 0x54
    CMD  MSP
    WAIT MSPS
    DLY  200
    FLAGS \n, 0xC0CB
    .endm
    GOODW 8                      # workaround, 0x00C3
    ENDW 9, MSP, MSPS, 0xC041, 0 # workaround, 0x0041: command after the hold

# 10-12: the same with a repeated START.
    ENDW 10, MST, MSTS, 0x82, 1  # good is 0x82: I2CMSTS and I2CSTR
    GOODW 11                     # workaround, 0x00C3
    ENDW 12, MST, MSTS, 0x82, 0  # workaround, 0x82

# 13-14: a STOP after a read, with SCL held low from the end of the NACK.
    RESTART
    ADDR 0x55
    CLR
    CMD  MRB
    li   a3, 0xA5
    jal  s11, slave_byte
    WAIT MXC
    CLR
    CMD  MSP
    jal  s10, scl_hi
    jal  s10, scl_lo
    LOW  SCL
    WAIT MSPS
    FREE SCL
    DLY  200
    FLAGS 13, 0xC041             # good is 0x0041
    GOODW 14                     # workaround, 0x00C3

# 15-20: I2C0 sends 0xFF and loses the first bit to a second master that sends 0x7F.
# The master clock of I2C0 is 32 cycles, so its SCL period is 128 cycles.
    .macro RIVAL n, h            # h: half an SCL period of the second master, in units of 2 cycles
    li   a4, 0                   # passes with a wrong byte
    li   a5, 0                   # passes with a START or STOP inside the byte
    li   s8, 0                   # phase
9:  li   s9, \h
    jal  s11, rival
    li   t0, 0x7F
    beq  a3, t0, 8f
    addi a4, a4, 1
8:  andi a2, a2, SPR+STR
    beqz a2, 7f
    addi a5, a5, 1
7:  addi s8, s8, 3
    li   t0, 24
    bltu s8, t0, 9b
    PUT  \n, a4
    PUT  \n+1, a5
    .endm
    RIVAL 15, 16                 # twice as fast as I2C0: good is 0
    RIVAL 17, 32                 # as fast as I2C0: good is 0
    RIVAL 19, 64                 # workaround, 0: half as fast as I2C0
    sw   zero, 0(s5)

# 21-24: compressed shifts with bit 12 set. An illegal instruction would stop the core here.
    li   s0, 1
    .option rvc
    .hword 0x1406                # c.slli s0, 33
    c.nop
    .option norvc
    PUT  21, s0
    li   s0, 0x80000000
    .option rvc
    .hword 0x9005                # c.srli s0, 33
    c.nop
    .option norvc
    PUT  22, s0
    li   s0, 0x80000000
    .option rvc
    .hword 0x9405                # c.srai s0, 33
    c.nop
    .option norvc
    PUT  23, s0
    li   s0, 0x5A
    .option rvc
    .hword 0x1402                # c.slli s0, 32
    c.nop
    .option norvc
    PUT  24, s0

# 25-28: SCL held low at the end of the last byte of a read, with the STOP or repeated START after the
# hold, and SCL held low in every low phase of an address byte and a data byte.
    .macro ENDR n, c, f, m
    RESTART
    ADDR 0x55
    CLR
    CMD  MRB
    li   a3, 0xA5
    jal  s11, slave_byte
    LOW  SCL
    WAIT MXC
    CLR
    DLY  HOLD
    FREE SCL
    CMD  \c
    WAIT \f
    DLY  200
    FLAGS \n, \m
    .endm
    ENDR 25, MSP, MSPS, 0xC041   # workaround, 0x0041
    ENDR 26, MST, MSTS, 0x82     # workaround, 0x82
    RESTART
    CMD  MST
    WAIT MSTS
    li   s0, 1
    li   a3, 0x55
    jal  s11, send_ack
    SR   a4
    andi a4, a4, MXC+MNR
    PUT  27, a4                  # 4: acknowledged
    CLR
    CMD  MRB
    li   a3, 0xA5
    jal  s11, slave_byte
    li   s0, 0
    WAIT MXC
    addi t1, s5, 16
    .insn r 0x2F, 2, 0x08, a4, t1, x0
    PUT  28, a4                  # 0xA5
    sw   zero, 0(s5)

    li   a0, 0x600D0001
1:  j    1b

# With s0 set, the slave holds SCL low past the next rising edge of the master.
stretch:
    beqz s0, 2f
    LOW  SCL
    DLY  150
    FREE SCL
2:  jr   s9

# Wait for a flag of a1 in I2C0SR, which returns in a2.
wait_flag:
    li   t5, 1500
1:  SR   a2
    and  t0, a2, a1
    bnez t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
2:  jr   s10

# Wait for a level of SCL0 or SDA0 on the pin, or a time limit.
scl_hi:
    li   t5, 400
1:  lw   t0, 0(s6)
    andi t0, t0, 2
    bnez t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
2:  jr   s10
scl_lo:
    li   t5, 400
1:  lw   t0, 0(s6)
    andi t0, t0, 2
    beqz t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
2:  jr   s10
sda_lo:
    li   t5, 400
1:  lw   t0, 0(s6)
    andi t0, t0, 1
    beqz t0, 2f
    addi t5, t5, -1
    bnez t5, 1b
2:  jr   s10

# The master sends byte a3 and the slave answers. Returns after the ninth SCL pulse, SDA free.
send_ack:
    li   a5, SDA
    j    1f
send_nack:
    li   a5, 0
1:  sw   a3, 12(s5)
    jal  s10, scl_lo
    li   a4, 8
2:  jal  s9, stretch
    jal  s10, scl_hi
    jal  s10, scl_lo
    addi a4, a4, -1
    bnez a4, 2b
    sw   a5, OUTC(s7)
    jal  s9, stretch
    jal  s10, scl_hi
    jal  s10, scl_lo
    FREE SDA
    jr   s11

# The slave sends byte a3. Returns after the eighth SCL pulse, SDA free.
slave_byte:
    li   a4, 8
1:  li   t1, SDA
    andi t0, a3, 0x80
    beqz t0, 2f
    sw   t1, OUTS(s7)
    j    3f
2:  sw   t1, OUTC(s7)
3:  jal  s9, stretch
    jal  s10, scl_hi
    jal  s10, scl_lo
    slli a3, a3, 1
    addi a4, a4, -1
    bnez a4, 1b
    FREE SDA
    jr   s11

# One transfer of the second master. s9 is half its SCL period and s8 an extra delay. The byte on the
# bus returns in a3, and I2C0SR in a2 with the flags since the START.
    .macro HALF
    mv   t6, s9
1:  addi t6, t6, -1
    bnez t6, 1b
    .endm
rival:
    FREE SDA+SCL
    sw   zero, 0(s5)
    DLY  100
    li   t0, 0x20A000            # I2CMEN, master clock SMCLK / 32
    sw   t0, 0(s5)
    CLR
    CMD  MST
    li   t0, 0xFF
    sw   t0, 12(s5)
    jal  s10, sda_lo
    LOW  SDA
    jal  s10, scl_lo
    LOW  SCL
    addi t6, s8, 40
1:  addi t6, t6, -1
    bnez t6, 1b
    CLR
    li   a1, 8
    li   a3, 0
4:  FREE SCL
    jal  s10, scl_hi
    srli t6, s9, 1
1:  addi t6, t6, -1
    bnez t6, 1b
    lw   t0, 0(s6)               # sample in the middle of the pulse
    andi t0, t0, 1
    slli a3, a3, 1
    or   a3, a3, t0
    srli t6, s9, 1
1:  addi t6, t6, -1
    bnez t6, 1b
    LOW  SCL
    FREE SDA                     # all later bits are 1
    HALF
    addi a1, a1, -1
    bnez a1, 4b
    SR   a2
    FREE SCL
    HALF
    jr   s11
