-- FPGA clock mux: a registered one-hot select and an AND-OR into a single clock buffer.
-- NOT glitch-free between asynchronous sources: switch a clock source only with its consumers in reset.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_misc.all;
use ieee.numeric_std.all;

entity ClockMuxGlitchFree is
    generic (
        CLK_COUNT   : natural;
        SEL_WIDTH   : natural;
        CLK_DEFAULT : natural
    );
    port (
        resetn : in  std_logic;
        Sel    : in  std_logic_vector(SEL_WIDTH-1 downto 0);
        ClkIn  : in  std_logic_vector(CLK_COUNT-1 downto 0);
        ClkEn  : out std_logic_vector(CLK_COUNT-1 downto 0);
        ClkOut : out std_logic
    );
end ClockMuxGlitchFree;

architecture fpga of ClockMuxGlitchFree is
    function OneHot(
        n : natural;
        w : natural) return std_logic_vector is
        variable r : std_logic_vector(w-1 downto 0) := (others => '0');
    begin
        r(n) := '1';
        return r;
    end function;

    constant SelReset : std_logic_vector(CLK_COUNT-1 downto 0) := OneHot(CLK_DEFAULT, CLK_COUNT);

    signal RefClk : std_logic;
    signal SelReq : std_logic_vector(CLK_COUNT-1 downto 0);
    signal SelQ   : std_logic_vector(CLK_COUNT-1 downto 0) := SelReset;
    signal SelQQ  : std_logic_vector(CLK_COUNT-1 downto 0) := SelReset;
    signal Muxed  : std_logic;
begin
    RefClk <= ClkIn(CLK_DEFAULT);

    SelReq <= OneHot(to_integer(unsigned(Sel)), CLK_COUNT) when to_integer(unsigned(Sel)) < CLK_COUNT else SelReset;

    process (resetn, RefClk)
    begin
        if resetn = '0' then
            SelQ  <= SelReset;
            SelQQ <= SelReset;
        elsif rising_edge(RefClk) then
            SelQ  <= SelReq;
            SelQQ <= SelQ;
        end if;
    end process;

    ClkEn <= SelReq or SelQQ;

    Muxed <= or_reduce(SelQQ and ClkIn);

    ob: entity work.ClkBuf
        port map (
            ClkIn  => Muxed,
            ClkOut => ClkOut
        );
end fpga;
