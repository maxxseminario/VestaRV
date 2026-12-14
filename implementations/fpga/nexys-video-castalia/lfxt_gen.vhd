-- VestaRV: LFXT for a board with no 32.768 kHz crystal, made from the chip clock
-- The chip's LFXT input toggles at the ratio every bench in the tree gives the two crystals, HFXT 24 MHz to LFXT 32.768 kHz, whatever rate the board runs HFXT at: at 1 MHz it is 1365.33 Hz. So a timeout the firmware counts in LFXT periods spans the same number of HFXT cycles on the board as in riscv_tb.
-- One LFXT half period is 24e6 / 65536 = 366.2109375 clock edges, which is 46875 / 128. A phase accumulator adds Num per edge and toggles the output each time it passes Den, so the ratio is exact on average and one half period is 366 or 367 edges.
-- The output holds low while InReset is high and starts on the first edge after it falls, so every run from reset has the same LFXT phase: the boot ROM reads the LFXT pad with the rest of GPIO0. Lfxt is a flop's output; give it a clock buffer.

library ieee;
use ieee.std_logic_1164.all;

entity lfxt_gen is
	generic
	(
		-- Lfxt toggles every Den / Num clock edges.
		Num	: positive	:= 128;
		Den	: positive	:= 46_875
	);
	port
	(
		Clk		: in	std_logic;	-- the chip's HFXT
		InReset	: in	std_logic;	-- '1' while the chip is in reset; sampled on Clk
		Lfxt	: out	std_logic
	);
end lfxt_gen;

architecture rtl of lfxt_gen is

	signal acc	: natural range 0 to Den + Num := 0;
	signal q	: std_logic := '0';

begin

	Lfxt <= q;

	process (Clk)
	begin
		if rising_edge(Clk) then
			if InReset = '1' then
				acc <= 0;
				q <= '0';
			elsif acc + Num >= Den then
				acc <= acc + Num - Den;
				q <= not q;
			else
				acc <= acc + Num;
			end if;
		end if;
	end process;

end rtl;
