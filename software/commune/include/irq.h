// VestaRV: interrupt control and CPU sleep intrinsics
// MemoryMap.h holds RVISR, which connects a C function to an interrupt vector.

#pragma once

#ifdef __cplusplus
extern "C" {
#endif

#include <stdint.h>
#include <MemoryMap.h>
#include <custom_ops.S>



/** Define Macros **/
// MemoryMap.h defines cpu_sleep() and cpu_wake()
// The CPU stays asleep after an ISR that does not call cpu_wake()
#define halt_cpu_until_interrupt()	cpu_sleep()



// Write IRQCR (global enable on, nested interrupts off), then enable every vector
void enable_all_interrupts();
void disable_all_interrupts();



#ifdef __cplusplus
}
#endif
