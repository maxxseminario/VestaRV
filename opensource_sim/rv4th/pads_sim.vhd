-- VestaRV: simulation model of the foundry pad cell PDUW16SDGZ_G
-- Stands in for the foundry's Verilog model, which is not in this repository
-- Keep it out of hdl/common/sim, or a cell list could take both models

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- Bidirectional pad with a pull-up, where both enables are active-low
entity PDUW16SDGZ_G is
    port (
        I   : in    std_logic;
        OEN : in    std_logic;
        REN : in    std_logic;
        PAD : inout std_logic;
        C   : out   std_logic
    );
end PDUW16SDGZ_G;

architecture behavioural of PDUW16SDGZ_G is
begin
    -- Output driver
    PAD <= I when OEN = '0' else 'Z';

    -- Receiver, where the pull acts only on a floating pad
    C <= '1' when (REN = '0' and PAD = 'Z') else To_X01(PAD);
end behavioural;
