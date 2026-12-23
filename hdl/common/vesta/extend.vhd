-- VestaRV: immediate extractor
-- Gathers the immediate field of each instruction format and sign-extends it to XLEN.
library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity extend is
    port (
        instr   : in  std_logic_vector(ILEN-1 downto 7);
        imm_src : in  std_logic_vector(2 downto 0);
        imm_ext : out std_logic_vector(XLEN-1 downto 0)
    );
end entity extend;

architecture behave of extend is
begin
    -- Selects the I, S, B, J or U format
    with imm_src select
        imm_ext <=
            (XLEN-1 downto 12 => instr(31)) & instr(31 downto 20) when "000",
            (XLEN-1 downto 12 => instr(31)) & instr(31 downto 25) & instr(11 downto 7) when "001",
            (XLEN-1 downto 12 => instr(31)) & instr(7) & instr(30 downto 25) & instr(11 downto 8) & '0' when "010",
            (XLEN-1 downto 20 => instr(31)) & instr(19 downto 12) & instr(20) & instr(30 downto 21) & '0' when "011",
            instr(31 downto 12) & x"000" when "100",
            (XLEN-1 downto 0 => '-') when others;
end architecture;
