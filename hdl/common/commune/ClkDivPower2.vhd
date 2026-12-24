-- Power-of-two clock divider: a gated ripple counter gives division by 1 to 2^(2^nbits - 1), selected by DivSel.
-- The input and output run through ClkGate cells, so it starts and stops without glitching.

library ieee;
use ieee.std_logic_1164.all;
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

architecture behavioral of ClkDivPower2 is
    -- === Signal declarations ===
    -- Enable and gated input clock
    signal EnLat         : sl;
    signal Clk           : sl;
    signal EnClk         : sl;

    -- Divider stages and selected clock
    signal ClkStagesFF   : slv(2**nbits - 1 downto 0);
    signal ClkStages     : slv(2**nbits - 1 downto 0);
    signal ClkDivided    : sl;
    signal DivSelInteger : integer range 0 to 2**nbits - 1;
begin
    -- === Clock divider ===
    -- Keeps the input clock on until the divider has seen the enable drop
    EnClk <= (En or EnLat) and resetn;
    DivSelInteger <= slv2uint(DivSel);

    -- Gates the input clock
    CG0: entity work.ClkGate
        port map (
            ClkIn  => ClkIn,
            En     => EnClk,
            ClkOut => Clk
        );

    -- Enable register and divider count
    div_count_proc: process (
        resetn,
        EnClk,
        Clk,
        DivSelInteger)
    begin
        if EnClk = '0' then
            ClkStagesFF <= (others => '1');
            ClkStagesFF(DivSelInteger) <= '0';
        elsif rising_edge(Clk) then
            EnLat <= En;
            if En = '1' then
                ClkStagesFF(ClkStagesFF'high downto 1) <= uint2slv(slv2uint(ClkStagesFF(ClkStagesFF'high downto 1)) + 1,
                                                                   2**nbits - 1);
            end if;
        end if;

        if resetn = '0' then
            EnLat <= '0';
        end if;
    end process;

    -- Selects the divided clock
    ClkStages <= ClkStagesFF(ClkStagesFF'high downto 1) & Clk;
    ClkDivided <= ClkStages(DivSelInteger);

    -- Gates the output clock
    CG1: entity work.ClkGate
        port map (
            ClkIn  => ClkDivided,
            En     => En,
            ClkOut => ClkOut
        );
end behavioral;
