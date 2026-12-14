-- VestaRV: board clock source, any oscillator in, 1 MHz out
-- VIVADO ONLY. This file is NOT in any GHDL file list and not under hdl/: it instantiates MMCME2_BASE, which has no model here, and it belongs to a board port rather than to the chip. mmcm_1mhz_sim.vhd declares the same entity for GHDL, and EXACTLY ONE of the two may appear in any file list.
--
-- WHY 1 MHz. It is the rate the boards under implementations/fpga/ run the chip at. Every setup path then has hundreds of nanoseconds of margin, so a board build has only hold to meet. The firmware's UART divisors are written against 24 MHz, so a UART runs at 1/24 of its nominal rate: the boot ROM's monitor is at 4800 baud.
-- WHY A CASCADE. An MMCM output divider stops at 128, so one divider cannot go below 4.6875 MHz from the lowest VCO a -1 Artix-7 allows, 600 MHz; mmcm_24mhz.vhd is that single divider. Here CLKOUT6 is cascaded into CLKOUT4: the VCO runs at ClkIn * Mult / DivIn, CLKOUT6 divides it by DivCascade, and CLKOUT4 divides that by DivOut. 100 MHz * 10 / 8 / 125 is 1.000 MHz exactly.
--
-- WIRING. ClkOut goes to fpga_top's clk_hfxt. Locked is the board reset qualifier: hold the chip's reset low until it is high.
-- One MMCM does not come out of the 32 BUFGCTRL budget; its output buffer and its feedback buffer do.

library ieee;
use ieee.std_logic_1164.all;

entity FpgaClkSource1 is
	generic
	(
		-- Board oscillator period in nanoseconds, and the MMCM's own multiply/divide. The VCO must land between 600 MHz and 1200 MHz on a -1 Artix-7: ClkInPeriod = 10.0 with Mult = 10.0 and DivIn = 1 gives 1000 MHz, DivCascade = 8 gives 125 MHz, and DivOut = 125 gives 1 MHz.
		ClkInPeriod	: real		:= 10.0;
		Mult		: real		:= 10.0;
		DivIn		: integer	:= 1;
		DivCascade	: integer	:= 8;
		DivOut		: integer	:= 125
	);
	port
	(
		ClkIn	: in	std_logic;	-- board oscillator
		Resetn	: in	std_logic;	-- active low, from the board
		ClkOut	: out	std_logic;	-- 1 MHz, to fpga_top's clk_hfxt
		Locked	: out	std_logic	-- hold the chip's reset low until this is high
	);
end FpgaClkSource1;

architecture xilinx of FpgaClkSource1 is

	component MMCME2_BASE
		generic
		(
			CLKIN1_PERIOD		: real;
			CLKFBOUT_MULT_F		: real;
			DIVCLK_DIVIDE		: integer;
			CLKOUT4_CASCADE		: boolean;
			CLKOUT6_DIVIDE		: integer;
			CLKOUT4_DIVIDE		: integer
		);
		port
		(
			CLKIN1		: in	std_ulogic;
			CLKFBIN		: in	std_ulogic;
			CLKFBOUT	: out	std_ulogic;
			CLKOUT4		: out	std_ulogic;
			LOCKED		: out	std_ulogic;
			PWRDWN		: in	std_ulogic;
			RST			: in	std_ulogic
		);
	end component;

	component BUFG
		port
		(
			O	: out	std_ulogic;
			I	: in	std_ulogic
		);
	end component;

	signal fb_out	: std_logic;
	signal fb_in	: std_logic;
	signal clk_raw	: std_logic;

begin

	mmcm : MMCME2_BASE
		generic map
		(
			CLKIN1_PERIOD   => ClkInPeriod,
			CLKFBOUT_MULT_F => Mult,
			DIVCLK_DIVIDE   => DivIn,
			CLKOUT4_CASCADE => true,
			CLKOUT6_DIVIDE  => DivCascade,
			CLKOUT4_DIVIDE  => DivOut
		)
		port map
		(
			CLKIN1   => ClkIn,
			CLKFBIN  => fb_in,
			CLKFBOUT => fb_out,
			CLKOUT4  => clk_raw,
			LOCKED   => Locked,
			PWRDWN   => '0',
			RST      => not Resetn
		);

	-- The feedback path is buffered so the MMCM compensates for the clock network delay rather than for a bare wire.
	fb_buf : BUFG
		port map
		(
			O => fb_in,
			I => fb_out
		);

	out_buf : BUFG
		port map
		(
			O => ClkOut,
			I => clk_raw
		);

end xilinx;
