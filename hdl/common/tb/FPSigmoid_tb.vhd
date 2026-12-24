-- VestaRV: FPSigmoid testbench
-- Drives every input value and compares each output with the file VECFILE

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.periph_tb_pkg.all;

entity FPSigmoid_tb is
    generic (
        VECFILE : string := "sig_approx_fp.txt"
    );
end FPSigmoid_tb;

architecture test of FPSigmoid_tb is

    -- === Constants and signals ===
    -- DUT generics, which must equal the defaults in FPSigmoid.vhd
    constant X_M_BITS  : integer := 3;
    constant XY_N_BITS : integer := 15;

    -- DUT ports
    signal X : std_logic_vector(X_M_BITS + XY_N_BITS downto 0);
    signal Y : std_logic_vector(XY_N_BITS downto 0);

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Device under test ===
    -- FPSigmoid with its default generics
    DUT: entity work.FPSigmoid
        port map (
            X => X,
            Y => Y
        );

    -- === Test ===
    -- Fails a run that hangs
    time_limit("FPSigmoid_tb", 10 ms);

    -- Sweep of all inputs, with one expected value per line of the file
    SIM_PROCESS: process
        constant X_LIMIT : integer := 2 ** (X_M_BITS + XY_N_BITS);
        file vectors     : text open read_mode is VECFILE;
        variable vec     : line;
        variable exp     : integer;
        variable got     : integer;
    begin
        for x_val in -X_LIMIT to X_LIMIT - 1 loop
            readline(vectors, vec);
            read(vec, exp);
            X <= std_logic_vector(to_signed(x_val, X'length));
            wait for 10 ns;
            got := to_integer(signed(Y));
            sb.check(got = exp,
                     "X = " & integer'image(x_val) & ": expected " & integer'image(exp)
                     & ", got " & integer'image(got));
        end loop;

        -- Verdict
        sb.finish("FPSigmoid_tb");
        wait;
    end process;
end test;