// VestaRV: commune runtime startup
// The boot ROM has set the stack pointer and jumps here after it has loaded the program.
// RVISR in MemoryMap.h makes the interrupt entries, so there is no interrupt handler here.

.global __start_RAM_program__

//; MCU.ld puts this section first in .text, at RAM_PROGRAM_START_ADDRESS
.section .program_start, "ax"
.type __start_RAM_program__, @function
__start_RAM_program__:
	//; WARNING: this may be no longer than 16 bytes (4 uncompressed instructions)
	j __start_program__

.section .text.start_program, "ax"
__start_program__:
#ifdef RedefinedStackPointerInit
	//; Set the stack pointer
	li sp, RedefinedStackPointerInit
#endif

	//; With the -nostdlib linker flag, set the global pointer, clear .bss and call main
	//; Without it, call _start of the standard library, which does the same
	//; The makefiles should handle defining __nostdlib__ for you
#ifdef __nostdlib__
.option push
.option norelax
	la gp, __global_pointer$
.option pop
	la a0, __bss_start
	la a1, _end
1:	bgeu a0, a1, 2f
	sw zero, 0(a0)
	addi a0, a0, 4
	j 1b
2:	call main
#else
	call _start
#endif
	//; If the main function returns, cause a TRAP condition
	ebreak
