-- FPGA stand-in for the clock-gating cell: the latch and AND of the simulation model, with its clock input marked, so
-- that gated clock conversion turns the gate into flop clock enables. See README.md for the gates that stay in fabric.

library ieee;
use ieee.std_logic_1164.all;

entity ClkGate is
    port (
        ClkIn  : in  std_logic;
        En     : in  std_logic;
        ClkOut : out std_logic
    );

    -- Tells Vivado which input is the clock
    attribute gated_clock : string;
    attribute gated_clock of ClkIn : signal is "yes";
end ClkGate;

architecture fpga of ClkGate is
    signal ClkSync : std_logic;
begin
    -- Latches the enable while the clock is low
    en_latch_proc: process (ClkIn, En)
    begin
        if ClkIn = '0' then
            ClkSync <= En;
        end if;
    end process;

    -- Gated clock
    ClkOut <= ClkSync and ClkIn;
end fpga;
