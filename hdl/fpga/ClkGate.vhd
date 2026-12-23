-- FPGA stand-in for the clock-gating cell; each instance costs one global clock buffer.

library ieee;
use ieee.std_logic_1164.all;

entity ClkGate is
    port (
        ClkIn  : in  std_logic;
        En     : in  std_logic;
        ClkOut : out std_logic
    );
end ClkGate;

architecture fpga of ClkGate is
begin
    -- Clock buffer with enable
    gate : entity work.ClkBufEn
        port map (
            ClkIn  => ClkIn,
            En     => En,
            ClkOut => ClkOut
        );
end fpga;
