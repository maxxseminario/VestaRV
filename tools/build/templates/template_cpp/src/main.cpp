/** Includes **/
#include <MemoryMap.h>



/** Defines **/



/** Global Variables **/



/** Interrupt Service Routine Declaration Macros **/
//RVISR(IRQ_name_VECTOR, ISR_name)



/** Function Declarations **/



/** Main Function **/
// C++ includes name mangling, so any function that it is necessary to preserve the name in a global scope must have a prefix of extern "C" to prevent name mangling, including the main function
extern "C" int main()
{
	// Power down the ROM
	BLOCKPWR_PTR(SYSTEM_BASE) |= SYSROMOFF_BIT;

	// To use interrupts, set them up with RVISR above and in the peripheral, then call
	// enable_all_interrupts() from irq.h, or write IRQCR before IRQENL, IRQENM and IRQENU
	
	// Put your code here

	return 0;
}



/** Function Definitions **/



/** Interrupt Service Routines **/
/*
void ISR_name(void)
{

}
*/
