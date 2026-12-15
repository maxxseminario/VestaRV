-- VestaRV: FPGA stand-in for the ClkGate technology cell
-- The ASIC flow maps this entity onto an integrated clock-gating cell, and the simulation model in hdl/common/sim/ClkGate.vhd builds it from a level-sensitive latch and an AND. This version is that same latch and AND, with ClkIn marked as the clock side of the AND so a synthesizer can fold the gate into the clock-enable pins of the flops it clocks.
-- BEHAVIOUR is the simulation model's, line for line: En is active high, the latch is transparent while ClkIn is low, and ClkOut = latched En AND ClkIn, so a high phase passes whole or not at all.
-- COST on a 7-series part, with synth_design -gated_clock_conversion on: no clock buffer. Every flop on ClkOut moves onto ClkIn's own clock net with CE = the latched enable, sampled at the edge the gate would have passed. A gate with a load that is not a flop clock pin (a clock used as data, a clock-mux input, an inverted copy feeding another gate) keeps its latch and AND in fabric on that branch; implementations/fpga/synth/guard_fabric_gates.tcl makes those glitch-free and check_gated_clocks.tcl lists them.
-- WITHOUT gated-clock conversion every gate stays a latch and a LUT on the clock path. That is functionally the simulation model, but each gated domain is then a fabric-routed clock, so the option is part of the recipe and not a tuning knob.

library ieee;
use ieee.std_logic_1164.all;

entity ClkGate is
	port
	(
		ClkIn	: in	std_logic;
		En		: in	std_logic;
		ClkOut	: out	std_logic
	);

	-- Names the clock input of the gate. Vivado's gated-clock conversion needs it to tell the clock from the enable.
	attribute gated_clock : string;
	attribute gated_clock of ClkIn : signal is "yes";
end ClkGate;

architecture fpga of ClkGate is

	-- No initial value, as in the simulation model: unknown until ClkIn is first low. On the FPGA the latch, or the CE path that replaces it, powers up at 0 either way.
	signal ClkSync	: std_logic;

begin

	-- Level-sensitive latch, transparent while ClkIn is low.
	process (ClkIn, En)
	begin
		if ClkIn = '0' then
			ClkSync <= En;
		end if;
	end process;

	ClkOut <= ClkSync and ClkIn;

end fpga;
