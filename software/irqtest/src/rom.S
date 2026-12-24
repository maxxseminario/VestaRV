// VestaRV: boot ROM of the interrupt test
// Every hart copies the same program to its own TCM and starts it, so every hart has its own vector table.

#include "periph.S"

.section .text, "ax"
.global _start
_start:
	la a0, program
	la a1, program_end
	li a2, RamStartAddress
1:	.irp offset, 0, 4, 8, 12, 16, 20, 24, 28
	lw a3, \offset(a0)
	sw a3, \offset(a2)
	.endr
	addi a0, a0, 32
	addi a2, a2, 32
	bltu a0, a1, 1b
	li sp, StackPointerInit
	li a2, RamProgramStartAddress
	jr a2

.balign 32
program:
	.incbin PROGRAM
.balign 32
program_end:
