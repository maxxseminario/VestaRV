-- FPGA power-of-two clock divider: one counter on the undivided clock and one clock buffer.
-- ClkOut has the ASIC cell's rising-edge rate but not its 50 per cent duty cycle.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity ClkDivPower2 is
    generic (
        nbits : natural range 1 to 32
    );
    port (
        resetn : in  sl;
        En     : in  sl;
        ClkIn  : in  sl;
        DivSel : in  slv(nbits - 1 downto 0);
        ClkOut : out sl
    );
end ClkDivPower2;

architecture fpga of ClkDivPower2 is
    constant CntWidth : natural := 2**nbits - 1;

    signal Cnt    : unsigned(CntWidth - 1 downto 0) := (others => '0');
    signal Mask   : unsigned(CntWidth downto 0);
    signal Tick   : sl;
    signal GateEn : sl;
begin
    -- Marks the input clock cycles that reach the output
    Mask   <= shift_left(to_unsigned(1, CntWidth + 1), to_integer(unsigned(DivSel))) - 1;
    Tick   <= '1' when (Cnt and Mask(CntWidth - 1 downto 0)) = 0 else '0';
    GateEn <= En and Tick;

    -- Counts input clocks while enabled
    div_count_proc: process (
        resetn,
        En,
        ClkIn)
    begin
        if resetn = '0' or En = '0' then
            Cnt <= (others => '0');
        elsif rising_edge(ClkIn) then
            Cnt <= Cnt + 1;
        end if;
    end process;

    -- Passes the marked clock pulses
    out_gate: entity work.ClkBufEn
        port map (
            ClkIn  => ClkIn,
            En     => GateEn,
            ClkOut => ClkOut
        );
end fpga;
