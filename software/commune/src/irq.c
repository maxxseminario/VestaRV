// VestaRV: interrupt enable and disable
// RVISR in MemoryMap.h connects a C function to an interrupt vector.

#include <irq.h>



/** Public Function Definitions **/
void enable_all_interrupts()
{
	// IRQCR is unknown after power-up, so write it before the enable registers.
	// SYSIRQRECEN must stay 0: nested interrupts do not work.
	IRQCR_PTR(SYSTEM_BASE) = SYSIRQGEN_BIT;
	IRQENL_PTR(SYSTEM_BASE) = 0xFFFFFFFF;
	IRQENM_PTR(SYSTEM_BASE) = 0xFFFFFFFF;
	IRQENU_PTR(SYSTEM_BASE) = 0xFFFFFFFF;
}

void disable_all_interrupts()
{
	IRQCR_PTR(SYSTEM_BASE) = 0;
	IRQENL_PTR(SYSTEM_BASE) = 0;
	IRQENM_PTR(SYSTEM_BASE) = 0;
	IRQENU_PTR(SYSTEM_BASE) = 0;
}
