// VestaRV: checks of the Myshkin C library on the fabricated RTL
// Uses MemoryMap.h, start.S, irq.c and MCU.ld as a user program does. ONLY=n builds one check, and
// LIBROOT in chip.sh takes the library from another tree. Each result is a marker A5A50000+n, then a word.

#include <stdint.h>
#include <irq.h>

#ifndef ONLY
#define ONLY 0
#endif
#define CHECK(n)	(ONLY == 0 || ONLY == (n))

// The watchdog passwords as numbers, so that a library without their names builds
#define UNLOCK	0x5F3759DF
#define CLEAR	0xA0C8A620
#define CALLER_SAVED	"ra", "t0", "t1", "t2", "t3", "t4", "t5", "t6", "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7"

volatile uint32_t count, order, wake_at;

RVISR(IRQ_19_VECTOR, timer0_isr)
RVISR(IRQ_25_VECTOR, timer1_isr)
RVISR(IRQ_53_VECTOR, uart1_isr)

static void put(uint32_t n, uint32_t v)
{
	__asm__ volatile(
		"mv a0, %0\nli t0, 40\n1: addi t0, t0, -1\nbnez t0, 1b\n"
		"mv a0, %1\nli t0, 40\n2: addi t0, t0, -1\nbnez t0, 2b\n"
		: : "r"(0xA5A50000 + n), "r"(v) : "a0", "t0");
}

static void delay(uint32_t n)
{
	while (n--) __asm__ volatile("nop");
}

static void wait_order(uint32_t n)
{
	for (uint32_t i = 0; i < 100000 && order < n; i++) {}
}

static void timer_start(uint32_t base, uint32_t match, uint32_t period)
{
	TIMxSR_PTR(base) = CMP0IF_BIT;
	TIMxCMP0_PTR(base) = match;
	TIMxCMP2_PTR(base) = period;
	TIMxVAL_PTR(base) = 0;
	TIMxCR_PTR(base) = SSEL_MCLK | CMP2RST_BIT | TEN_BIT | CMP0IE_BIT;
}

void timer0_isr(void)
{
	TIMxCR_PTR(TIMER0_BASE) = 0;
	TIMxSR_PTR(TIMER0_BASE) = CMP0IF_BIT;
	order = (order << 4) | 1;
}

void timer1_isr(void)
{
	TIMxSR_PTR(TIMER1_BASE) = CMP0IF_BIT;
	order = (order << 4) | 2;
	if (++count == wake_at) cpu_wake();
	// Change every register that a C function may change
	__asm__ volatile(
		"li ra, -1; li t0, -1; li t1, -1; li t2, -1; li t3, -1; li t4, -1; li t5, -1; li t6, -1\n"
		"li a0, -1; li a1, -1; li a2, -1; li a3, -1; li a4, -1; li a5, -1; li a6, -1; li a7, -1\n"
		: : : CALLER_SAVED);
}

void uart1_isr(void)
{
	UARTxCR_PTR(UART1_BASE) = 0;
	order = (order << 4) | 3;
}

// Wait for n timer interrupts with a known value in each register. Returns the registers that changed.
static uint32_t registers_changed(uint32_t n)
{
	uint32_t sp_before, sp_after, bad = 0;
	register uint32_t limit __asm__("s2") = n;
	register uint32_t v __asm__("s3");
	uint32_t saved[16];
	register uint32_t *p __asm__("s4") = saved;
	register volatile uint32_t *c __asm__("s5") = &count;

	__asm__ volatile("mv %0, sp" : "=r"(sp_before));
	__asm__ volatile(
		"li ra, 0x101; li t0, 0x202; li t1, 0x303; li t2, 0x404; li t3, 0x505; li t4, 0x606; li t5, 0x707; li t6, 0x7F8\n"
		"li a0, 0x111; li a1, 0x222; li a2, 0x333; li a3, 0x444; li a4, 0x555; li a5, 0x666; li a6, 0x777; li a7, 0x7F9\n"
		"1: lw %0, 0(%1)\n"
		"bltu %0, %2, 1b\n"
		"sw ra, 0(%3); sw t0, 4(%3); sw t1, 8(%3); sw t2, 12(%3)\n"
		"sw t3, 16(%3); sw t4, 20(%3); sw t5, 24(%3); sw t6, 28(%3)\n"
		"sw a0, 32(%3); sw a1, 36(%3); sw a2, 40(%3); sw a3, 44(%3)\n"
		"sw a4, 48(%3); sw a5, 52(%3); sw a6, 56(%3); sw a7, 60(%3)\n"
		: "=&r"(v) : "r"(c), "r"(limit), "r"(p) : CALLER_SAVED, "memory");
	__asm__ volatile("mv %0, sp" : "=r"(sp_after));
	TIMxCR_PTR(TIMER1_BASE) = 0;

	static const uint16_t expected[16] = {
		0x101, 0x202, 0x303, 0x404, 0x505, 0x606, 0x707, 0x7F8,
		0x111, 0x222, 0x333, 0x444, 0x555, 0x666, 0x777, 0x7F9 };
	for (uint32_t i = 0; i < 16; i++)
		if (saved[i] != expected[i]) bad |= 1 << i;
	if (sp_before != sp_after) bad |= 1 << 16;
	return bad;
}

int main(void)
{
	IRQCR_PTR(SYSTEM_BASE) = SYSIRQGEN_BIT;
	put(0, 0x57A27ED0);

	if (CHECK(1)) {
		// Timer interrupt through RVISR: 5 interrupts and no changed register
		count = 0;
		wake_at = 0;
		IRQENL_PTR(SYSTEM_BASE) = 1 << 25;
		timer_start(TIMER1_BASE, 300, 1501);
		put(1, 0xB0000000 | registers_changed(5));	// B0000000
		put(2, count);					// 5
	}

	if (CHECK(2)) {
		// Sleep, wake in the third interrupt
		count = 0;
		wake_at = 3;
		IRQENL_PTR(SYSTEM_BASE) = 1 << 25;
		timer_start(TIMER1_BASE, 300, 1500);
		cpu_sleep();
		uint32_t n = count;
		TIMxCR_PTR(TIMER1_BASE) = 0;
		put(3, n);					// 3
	}

	if (CHECK(3)) {
		// TIMER0, TIMER1, then UART1, whose vector is above 31
		order = 0;
		count = 0;
		wake_at = 0;
		disable_all_interrupts();
		enable_all_interrupts();
		timer_start(TIMER0_BASE, 400, 100000);
		wait_order(1);
		timer_start(TIMER1_BASE, 400, 100000);
		wait_order(0x10);
		TIMxCR_PTR(TIMER1_BASE) = 0;
		UARTxBR_PTR(UART1_BASE) = 12;
		UARTxCR_PTR(UART1_BASE) = UEN_BIT | TEIE_BIT;
		UARTxTX_PTR(UART1_BASE) = 0x55;
		wait_order(0x100);
		put(4, order);					// 123
	}

	if (CHECK(4)) {
		// Watchdog registers (the watchdog never fires on this chip)
		WDTCR_PTR(SYSTEM_BASE) = 15 << SYSWDTCDIV_LSB;
		put(5, WDTCR_PTR(SYSTEM_BASE));			// 0: locked
		WDTPASS_PTR(SYSTEM_BASE) = UNLOCK;
		WDTCR_PTR(SYSTEM_BASE) = 15 << SYSWDTCDIV_LSB;
		put(6, WDTCR_PTR(SYSTEM_BASE));			// 3C
		WDTPASS_PTR(SYSTEM_BASE) = UNLOCK;
		WDTCR_PTR(SYSTEM_BASE) = SYSWDTEN_BIT;
		uint32_t a = WDTVAL_PTR(SYSTEM_BASE);
		delay(50);
		uint32_t b = WDTVAL_PTR(SYSTEM_BASE);
		WDTPASS_PTR(SYSTEM_BASE) = CLEAR;
		uint32_t c = WDTVAL_PTR(SYSTEM_BASE);
		put(7, (b > a) | ((b > 100 && c < 50) << 1));	// 3: counts, and CLEAR restarts it
		WDTPASS_PTR(SYSTEM_BASE) = UNLOCK;
		WDTCR_PTR(SYSTEM_BASE) = 0;
		put(8, WDTCR_PTR(SYSTEM_BASE));			// 0
	}

	put(15, 0x600D0001);
	while (1) {}
}
