// VestaRV: the timer interrupt handler of the interrupt test, in C++

#include "irqtest.h"

RVISR(IRQ_MTIP_VECTOR, mtip_isr)

namespace {

class Timer {
public:
	explicit Timer(uint32_t h) : hart_(h) {}
	void next() const { MTIMECMPL_REG(hart_) = MTIMEL_PTR(CLINT_BASE) + PERIOD; }
	void stop() const { MTIMECMPH_REG(hart_) = 0xFFFFFFFF; }

private:
	uint32_t hart_;
};

}

void mtip_isr()
{
	const Timer timer(hart);

	if (record(MTIP)) {
		timer.stop();
		if (wake) cpu_wake();
		finished = 1;
	} else {
		timer.next();
	}
}
