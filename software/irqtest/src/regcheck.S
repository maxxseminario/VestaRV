// VestaRV: register check of the interrupt test
// uint32_t regcheck(volatile uint32_t *start, uint32_t value)
// s0 and s1 hold the addresses and the loop value; all other registers but gp hold a known value.

.macro pattern reg, number
	li \reg, 0x5A5A5000 + \number
.endm

.section .text.regcheck, "ax"
.global regcheck
.type regcheck, @function
regcheck:
	addi sp, sp, -64
	sw ra, 0(sp); sw tp, 4(sp); sw s0, 8(sp); sw s1, 12(sp)
	sw s2, 16(sp); sw s3, 20(sp); sw s4, 24(sp); sw s5, 28(sp); sw s6, 32(sp)
	sw s7, 36(sp); sw s8, 40(sp); sw s9, 44(sp); sw s10, 48(sp); sw s11, 52(sp)
	la s0, saved_sp
	sw sp, 0(s0)
	mv s0, a0
	mv s1, a1

	//; Fill the registers, start the interrupts and wait
	.irp n, 1, 4, 5, 6, 7, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
	pattern x\n, \n
	.endr
	sw s1, 0(s0)
	la s0, finished
1:	lw s1, 0(s0)
	beqz s1, 1b

	//; Compare the registers
	.irp n, 1, 4, 5, 6, 7, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
	pattern s1, \n
	beq x\n, s1, 2f
	li a0, \n
	j 3f
2:
	.endr
	li a0, 0
	la s0, saved_sp
	lw s1, 0(s0)
	beq s1, sp, 3f
	li a0, 2
3:	la s0, saved_sp
	lw sp, 0(s0)
	lw ra, 0(sp); lw tp, 4(sp); lw s0, 8(sp); lw s1, 12(sp)
	lw s2, 16(sp); lw s3, 20(sp); lw s4, 24(sp); lw s5, 28(sp); lw s6, 32(sp)
	lw s7, 36(sp); lw s8, 40(sp); lw s9, 44(sp); lw s10, 48(sp); lw s11, 52(sp)
	addi sp, sp, 64
	ret

.section .bss.saved_sp, "aw", @nobits
.balign 4
saved_sp:
	.zero 4
