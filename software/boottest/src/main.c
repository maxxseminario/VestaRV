// VestaRV: program that the boot ROM loads from SPI flash and enters
// Port 4 shows 5A when the startup code ran from its first instruction, and 80 when it did not.

#include "MemoryMap.h"

static volatile uint32_t initialized = 0x600D;
static volatile uint32_t cleared;

int main(void)
{
	uint32_t gp_error;

	// The boot ROM leaves gp at 0, so only the startup code can have set it
	__asm__ volatile(
		".option push\n"
		".option norelax\n"
		"la %0, __global_pointer$\n"
		".option pop\n"
		"sub %0, %0, gp\n"
		: "=r"(gp_error));

	PxOUT_PTR(GPIO3_BASE) = (gp_error == 0 && initialized == 0x600D && cleared == 0) ? 0x5A : 0x80;
	for (;;) {}
}
