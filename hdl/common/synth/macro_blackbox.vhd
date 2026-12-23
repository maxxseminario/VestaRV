-- Black boxes for the memory macros and analog cells, for ghdl --synth only.
-- Port lists mirror the real cells; every output is driven because an undriven one fails the synthesis census.

-- === Small SRAM ===
library ieee;
use ieee.std_logic_1164.all;

entity sram1p8k_hvt_pg is
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(10 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        GWEN : in  std_logic;
        RETN : in  std_logic;
        PGEN : in  std_logic
    );
end sram1p8k_hvt_pg;

architecture blackbox of sram1p8k_hvt_pg is
begin
    Q <= (others => '0');
end architecture blackbox;

-- === Large SRAM ===
library ieee;
use ieee.std_logic_1164.all;

entity sram1p16k_hvt_pg is
    generic (
        INIT_FILE : string := ""
    );
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(11 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        GWEN : in  std_logic;
        RETN : in  std_logic;
        PGEN : in  std_logic
    );
end sram1p16k_hvt_pg;

architecture blackbox of sram1p16k_hvt_pg is
begin
    Q <= (others => '0');
end architecture blackbox;

-- === Boot ROM ===
library ieee;
use ieee.std_logic_1164.all;

entity rom2k_hvt_pg is
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        A    : in  std_logic_vector(10 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        PGEN : in  std_logic
    );
end rom2k_hvt_pg;

architecture blackbox of rom2k_hvt_pg is
begin
    Q <= (others => '0');
end architecture blackbox;

-- === Oscillator ===
library ieee;
use ieee.std_logic_1164.all;

entity OscillatorCurrentStarved is
    port (
        Reset  : in  std_logic;
        En     : in  std_logic;
        Freq   : in  std_logic_vector(11 downto 0);
        ClkOut : out std_logic
    );
end OscillatorCurrentStarved;

architecture blackbox of OscillatorCurrentStarved is
begin
    ClkOut <= '0';
end architecture blackbox;

-- === Power-on reset ===
library ieee;
use ieee.std_logic_1164.all;

entity PowerOnResetCheng is
    port (
        resetn_in  : in  std_logic;
        resetn_out : out std_logic
    );
end PowerOnResetCheng;

architecture blackbox of PowerOnResetCheng is
begin
    resetn_out <= '0';
end architecture blackbox;

-- === Interrupt glitch filter ===
library ieee;
use ieee.std_logic_1164.all;

entity GlitchFilter is
    port (
        IrqGlitchy    : in  std_logic_vector(31 downto 0);
        IrqDeglitched : out std_logic_vector(31 downto 0)
    );
end GlitchFilter;

architecture blackbox of GlitchFilter is
begin
    IrqDeglitched <= (others => '0');
end architecture blackbox;
