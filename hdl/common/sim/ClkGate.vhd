-- Behavioural latch-based clock gate; ASIC synthesis binds the technology gating cell.

library ieee;
use ieee.std_logic_1164.all;

entity ClkGate is
    port (
        ClkIn  : in  std_logic;
        En     : in  std_logic;
        ClkOut : out std_logic
    );
end ClkGate;

architecture behavioral of ClkGate is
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
end behavioral;
