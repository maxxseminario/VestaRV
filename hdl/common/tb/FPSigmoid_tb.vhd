-- VestaRV: FPSigmoid testbench
-- Drives every input value and compares each output with the file VECFILE

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_unsigned.all;
-- Standard library text io
use std.textio.all;
library work;

entity FPSigmoid_tb is
	generic (
		VECFILE : string := "sig_approx_fp.txt"
	);
end FPSigmoid_tb;

architecture test of FPSigmoid_tb is
	-- === Constants ===
	-- DUT generics, which must equal the defaults in FPSigmoid.vhd
	constant	X_M_BITS	: integer := 3;
	constant	XY_N_BITS	: integer := 15;
	constant	RHO			: integer := 2;
	
	-- === Signal declarations ===
	-- DUT ports
	signal 		X    		: std_logic_vector((X_M_BITS + XY_N_BITS) downto 0);
	signal		X_int 		: integer := -(2**(X_M_BITS + XY_N_BITS -1));
	signal 		Y    		: std_logic_vector(XY_N_BITS downto 0);
	signal		Y_int 		: integer;
begin
    -- === Device under test ===
    -- FPSigmoid with its default generics
    DUT: entity work.FPSigmoid 
        port map    (
			X		=> X,
			Y		=> Y
        );

	-- === Test ===
	-- Sweep of all inputs, with one expected value per line of the file
    SIM_PROCESS: process
		-- Input range and output values
		constant XMin 				: integer := -(2**(X_M_BITS+XY_N_BITS));	
		constant XMax 				: integer := ((2**(X_M_BITS+XY_N_BITS))-1);	
		variable Ysw 				: integer;
		variable Yhw				: integer;
		-- Expected outputs
		file y_sw_file				: text open read_mode is VECFILE;
		variable y_sw_file_line		: line;
		variable errors				: natural := 0;
    begin
		-- Compare each input with its expected output
		for XCurr in XMin to XMax loop
			readline(y_sw_file, y_sw_file_line);
			read(y_sw_file_line, Ysw);
			X <= std_logic_vector(to_signed(XCurr, X'length));
			wait for 10 ns;
			Yhw := to_integer(signed(Y));
			if (Ysw /= Yhw) then
				errors := errors + 1;
				report "ERROR: For X = " & integer'image(XCurr) & ", outputs do not match! Y HW = "
						& integer'image(Yhw) & 	"Y SW = " & integer'image(Ysw)
						severity error;
			end if;
		end loop;
		file_close(y_sw_file);

		-- Pass only when every output matched
		if errors = 0 then
			report "FPSigmoid_tb: ALL CHECKS PASSED" severity note;
		else
			report "FPSigmoid_tb: FAILED, " & integer'image(errors) & " outputs do not match" severity error;
		end if;
		wait;
    end process;
end test;