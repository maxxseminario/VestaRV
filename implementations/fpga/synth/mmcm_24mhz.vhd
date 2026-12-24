-- VestaRV: board clock source, any oscillator in, 24 MHz out
-- For Vivado board ports only: not in any GHDL file list, as MMCME2_BASE has no model here
-- The benches and the firmware UART divisors assume 24 MHz, and the chip runs on HFXT after reset

library ieee;
use ieee.std_logic_1164.all;

entity FpgaClkSource24 is
	generic
	(
		-- ClkInPeriod is in ns; the defaults suit 100 MHz, and the VCO limit is 600 to 1200 MHz (-1 Artix-7)
		ClkInPeriod	: real		:= 10.0;
		Mult		: real		:= 12.0;
		DivIn		: integer	:= 1;
		DivOut		: integer	:= 50
	);
	port
	(
		-- Board oscillator, and board reset, active low
		ClkIn	: in	std_logic;
		Resetn	: in	std_logic;

		-- 24 MHz output to the HFXT pad, which is prt1_in(5) of the MCU
		ClkOut	: out	std_logic;

		-- Hold resetn_in of the MCU low until this is high, or it fetches before the clock is stable
		Locked	: out	std_logic
	);
end FpgaClkSource24;

architecture xilinx of FpgaClkSource24 is

	-- === Vendor primitives ===
	-- Clock manager
	component MMCME2_BASE
		generic
		(
			CLKIN1_PERIOD		: real;
			CLKFBOUT_MULT_F		: real;
			DIVCLK_DIVIDE		: integer;
			CLKOUT0_DIVIDE_F	: real
		);
		port
		(
			CLKIN1		: in	std_ulogic;
			CLKFBIN		: in	std_ulogic;
			CLKFBOUT	: out	std_ulogic;
			CLKOUT0		: out	std_ulogic;
			LOCKED		: out	std_ulogic;
			PWRDWN		: in	std_ulogic;
			RST			: in	std_ulogic
		);
	end component;

	-- Clock buffer
	component BUFG
		port
		(
			O	: out	std_ulogic;
			I	: in	std_ulogic
		);
	end component;

	-- === Signal declarations ===
	-- Feedback clock and unbuffered output clock
	signal fb_out	: std_logic;
	signal fb_in	: std_logic;
	signal clk_raw	: std_logic;

begin

	-- === Clock generation ===
	-- Makes the output clock from the board oscillator
	mmcm : MMCME2_BASE
		generic map
		(
			CLKIN1_PERIOD    => ClkInPeriod,
			CLKFBOUT_MULT_F  => Mult,
			DIVCLK_DIVIDE    => DivIn,
			CLKOUT0_DIVIDE_F => real(DivOut)
		)
		port map
		(
			CLKIN1   => ClkIn,
			CLKFBIN  => fb_in,
			CLKFBOUT => fb_out,
			CLKOUT0  => clk_raw,
			LOCKED   => Locked,
			PWRDWN   => '0',
			RST      => not Resetn
		);

	-- Buffers the feedback, so the MMCM compensates for the delay of the clock network
	fb_buf : BUFG
		port map
		(
			O => fb_in,
			I => fb_out
		);

	-- Buffers the output clock
	out_buf : BUFG
		port map
		(
			O => ClkOut,
			I => clk_raw
		);

end xilinx;
