-- Behavioural stand-in for the IRQ glitch filter macro: a pass-through, no filtering.

library ieee;
use ieee.std_logic_1164.all;

entity GlitchFilter is
    port (
        IrqGlitchy    : in  std_logic_vector(31 downto 0);
        IrqDeglitched : out std_logic_vector(31 downto 0)
    );
end GlitchFilter;

architecture behavioral of GlitchFilter is
begin
    IrqDeglitched <= IrqGlitchy;
end behavioral;
