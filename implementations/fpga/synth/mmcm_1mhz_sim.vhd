-- VestaRV: board clock source, 1 MHz out, simulation model
-- GHDL ONLY. mmcm_1mhz.vhd declares the same entity around MMCME2_BASE, which has no model here; EXACTLY ONE of the two files may appear in any file list. A board bench takes this one, the board's Vivado manifest takes the other.
--
-- ClkOut has the period the MMCM cascade would give it: ClkInPeriod * DivIn * DivCascade * DivOut / Mult nanoseconds. It does not follow ClkIn's edges, so a bench need not drive the board oscillator at all. Locked rises 1 us after Resetn is released and falls with it, which is the order a board sees: reset, lock, then the first clock edge the chip may use.

library ieee;
use ieee.std_logic_1164.all;

entity FpgaClkSource1 is
	generic
	(
		ClkInPeriod	: real		:= 10.0;
		Mult		: real		:= 10.0;
		DivIn		: integer	:= 1;
		DivCascade	: integer	:= 8;
		DivOut		: integer	:= 125
	);
	port
	(
		ClkIn	: in	std_logic;	-- board oscillator, not read by this model
		Resetn	: in	std_logic;	-- active low, from the board
		ClkOut	: out	std_logic;	-- ClkInPeriod * DivIn * DivCascade * DivOut / Mult ns
		Locked	: out	std_logic	-- '1' from 1 us after Resetn rises
	);
end FpgaClkSource1;

architecture sim of FpgaClkSource1 is

	constant HalfPeriod : time := (ClkInPeriod * real(DivIn) * real(DivCascade) * real(DivOut) / Mult) * 0.5 ns;

	signal clk : std_logic := '0';

begin

	clk <= not clk after HalfPeriod;
	ClkOut <= clk;

	Locked <= '0' when Resetn /= '1' else '1' after 1 us;

end sim;
