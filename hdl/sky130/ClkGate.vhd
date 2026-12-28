-- sky130 clock gate: the integrated clock-gating cell of sky130_fd_sc_hd, under the entity name of the simulation model.
-- Its names have upper case and double underscores, so they are extended identifiers.

library ieee;
use ieee.std_logic_1164.all;

entity ClkGate is
    port (
        ClkIn  : in  std_logic;
        En     : in  std_logic;
        ClkOut : out std_logic
    );
end ClkGate;

architecture sky130 of ClkGate is
    component \sky130_fd_sc_hd__dlclkp_1\ is
        port (
            \CLK\  : in  std_logic;
            \GATE\ : in  std_logic;
            \GCLK\ : out std_logic
        );
    end component;
begin
    icg: component \sky130_fd_sc_hd__dlclkp_1\
        port map (
            \CLK\  => ClkIn,
            \GATE\ => En,
            \GCLK\ => ClkOut
        );
end sky130;
