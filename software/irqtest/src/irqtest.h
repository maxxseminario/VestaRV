// VestaRV: shared part of the interrupt test
// The C and the C++ handlers call record() with their number, and stop their source when it returns 1.

#pragma once

#include <stdint.h>
#include <MemoryMap.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { MSIP = 1, MTIP = 2, MEIP = 3 };
enum { INTERRUPTS = 4, PERIOD = 400 };

// The CLINT registers of one hart
#define MSIP_REG(_hart)		MMR_32_PTR(CLINT_BASE, MSIP0_OFFSET + 4 * (_hart))
#define MTIMECMPL_REG(_hart)	MMR_32_PTR(CLINT_BASE, MTIMECMP0L_OFFSET + 8 * (_hart))
#define MTIMECMPH_REG(_hart)	MMR_32_PTR(CLINT_BASE, MTIMECMP0H_OFFSET + 8 * (_hart))

extern uint32_t hart;
extern volatile uint32_t finished;
extern volatile uint32_t wake;

int record(uint32_t handler);

// Write value to *start, then wait for finished with a known value in every register.
// Returns 0, or the number of a register that changed.
uint32_t regcheck(volatile uint32_t *start, uint32_t value);

#ifdef __cplusplus
}
#endif
