-- FPGA stand-ins for the analog macros the MCU instantiates; the simulation oscillator is not synthesizable.

library ieee;
use ieee.std_logic_1164.all;

entity GlitchFilter is
    port (
        IrqGlitchy    : in  std_logic_vector(31 downto 0);
        IrqDeglitched : out std_logic_vector(31 downto 0)
    );
end GlitchFilter;

architecture fpga of GlitchFilter is
begin
    IrqDeglitched <= IrqGlitchy;
end fpga;

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity PowerOnResetCheng is
    port (
        resetn_in  : in  sl;
        resetn_out : out sl
    );
end PowerOnResetCheng;

architecture fpga of PowerOnResetCheng is
begin
    resetn_out <= resetn_in;
end fpga;

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity OscillatorCurrentStarved is
    port (
        Reset  : in  sl;
        En     : in  sl;
        Freq   : in  slv(11 downto 0);
        ClkOut : out sl
    );
end OscillatorCurrentStarved;

architecture fpga of OscillatorCurrentStarved is
begin
    ClkOut <= '0';
end fpga;

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity DCO is
    port (
        Reset  : in  sl;
        En     : in  sl;
        Freq   : in  slv(11 downto 0);
        ClkOut : out sl
    );
end DCO;

architecture fpga of DCO is
begin
    ClkOut <= '0';
end fpga;
