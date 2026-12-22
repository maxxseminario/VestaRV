-- Behavioural power-on-reset stand-in: a pass-through, so the testbench owns the reset shape.
-- Simulation only: synthesis and P&R bind the real macro.

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity PowerOnResetCheng is
    port (
        resetn_in  : in  sl;
        resetn_out : out sl
    );
end PowerOnResetCheng;

architecture behavioral of PowerOnResetCheng is
begin
    resetn_out <= resetn_in;
end behavioral;
