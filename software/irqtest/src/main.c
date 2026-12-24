// VestaRV: interrupts through RVISR on every hart of Castalia
// Each hart takes its software, timer and external interrupts several times from its own vector table.
// Hart 0 puts the verdict on port 4: 5A, or 80 + 10h * hart + the step that failed.

#include "irqtest.h"

#define HARTS	5
#define PASSED	0x600D

// Words in the shared RAM, which is 0 after reset
static volatile uint32_t *const result = (volatile uint32_t *) 0x10000;
static volatile uint32_t *const turn = (volatile uint32_t *) 0x10040;

uint32_t hart;
volatile uint32_t finished, wake, stack_errors;
static volatile uint32_t count, order;

RVISR(IRQ_MSIP_VECTOR, msip_isr)
RVISR(IRQ_MEIP_VECTOR, meip_isr)

int record(uint32_t handler)
{
	uint32_t sp;

	// The ABI wants a 16-byte aligned stack pointer in every function
	__asm__ volatile("mv %0, sp" : "=r"(sp));
	if (sp % 16 != 0) stack_errors++;

	// A handler may change every register that the ABI does not preserve
	__asm__ volatile(
		"li ra, -1; li t0, -1; li t1, -1; li t2, -1; li t3, -1; li t4, -1; li t5, -1; li t6, -1\n"
		"li a0, -1; li a1, -1; li a2, -1; li a3, -1; li a4, -1; li a5, -1; li a6, -1; li a7, -1\n"
		: : : "ra", "t0", "t1", "t2", "t3", "t4", "t5", "t6", "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7");

	order = (order << 4) | handler;
	return ++count == INTERRUPTS;
}

void msip_isr(void)
{
	if (record(MSIP)) {
		MSIP_REG(hart) = 0;
		finished = 1;
	}
}

void meip_isr(void)
{
	uint32_t vector = CLAIM_PTR(IRQROUTER_BASE);

	if (vector == IRQ_TIMER0_VECTOR + 3) {
		TIMxSR_PTR(TIMER0_BASE) = CMP0IF_BIT;
		if (record(MEIP)) {
			TIMxCR_PTR(TIMER0_BASE) = 0;
			finished = 1;
		}
	}
	CLAIM_PTR(IRQROUTER_BASE) = vector;
}

// Starts one source and checks the registers, the number of interrupts and the handler
static int check(volatile uint32_t *start, uint32_t value, uint32_t handler)
{
	count = 0;
	order = 0;
	finished = 0;
	return regcheck(start, value) == 0 && count == INTERRUPTS && order == handler * 0x1111 && stack_errors == 0;
}

static uint32_t run(void)
{
	// The software interrupt stays pending, so the handler runs again after each return
	if (!check(&MSIP_REG(hart), 1, MSIP)) return 1;

	MTIMECMPH_REG(hart) = 0;
	if (!check(&MTIMECMPL_REG(hart), 0, MTIP)) return 2;

	// One hart at a time uses the peripheral timer
	while (*turn != hart) {}
	MMR_32_PTR(IRQROUTER_BASE, H0ENL_OFFSET + 16 * hart) = 1 << (IRQ_TIMER0_VECTOR + 3);
	TIMxCMP0_PTR(TIMER0_BASE) = PERIOD;
	TIMxCMP2_PTR(TIMER0_BASE) = 2 * PERIOD;
	TIMxVAL_PTR(TIMER0_BASE) = 0;
	if (!check(&TIMxCR_PTR(TIMER0_BASE), SSEL_MCLK | CMP2RST_BIT | TEN_BIT | CMP0IE_BIT, MEIP)) return 3;
	MMR_32_PTR(IRQROUTER_BASE, H0ENL_OFFSET + 16 * hart) = 0;
	*turn = hart + 1;

	// Sleep through all timer interrupts but the last, which wakes the hart
	count = 0;
	order = 0;
	wake = 1;
	MTIMECMPL_REG(hart) = MTIMEL_PTR(CLINT_BASE) + PERIOD;
	MTIMECMPH_REG(hart) = 0;
	cpu_sleep();
	if (count != INTERRUPTS || order != MTIP * 0x1111) return 4;

	return PASSED;
}

int main(void)
{
	__asm__ volatile("csrr %0, mhartid" : "=r"(hart));
	result[hart] = run();
	if (hart != 0) for (;;) {}

	uint32_t verdict = 0x5A;
	for (uint32_t h = 0; h < HARTS; h++) {
		while (result[h] == 0) {}
		if (result[h] != PASSED && verdict == 0x5A) verdict = 0x80 | (h << 4) | result[h];
	}
	PxOUT_PTR(GPIO3_BASE) = verdict;
	for (;;) {}
}
