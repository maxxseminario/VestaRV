-- sky130 glitch-free clock mux, break before make: the logic of hdl/common/sim/ClockMuxGlitchFree.vhd.
-- Each source passes through its own ClkGate; the synchronizers are plain flops that synthesis maps.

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

architecture sky130 of ClockMuxGlitchFree is
    -- Stage value in reset: only the default source is open
    function reset_value(source : natural) return std_logic is
    begin
        if source = CLK_DEFAULT then
            return '1';
        end if;
        return '0';
    end function;

    -- Request, three enable stages and gated clock of each source
    signal En       : std_logic_vector(CLK_COUNT-1 downto 0);
    signal EnQ      : std_logic_vector(CLK_COUNT-1 downto 0);
    signal EnQQ     : std_logic_vector(CLK_COUNT-1 downto 0);
    signal EnQQQ    : std_logic_vector(CLK_COUNT-1 downto 0);
    signal Busy     : std_logic_vector(CLK_COUNT-1 downto 0);
    signal Opened   : std_logic_vector(CLK_COUNT-1 downto 0);
    signal ClkGated : std_logic_vector(CLK_COUNT-1 downto 0);
begin
    ClkOut <= or_reduce(ClkGated);

    -- A source blocks the others until all its stages are clear
    Busy  <= EnQ or EnQQ or EnQQQ;
    ClkEn <= En or Busy;

    -- Needs two captures in a row, because two sources can capture at the same moment
    Opened <= EnQQ and EnQQQ;

    -- A source may open only while no other is busy
    open_proc: process (all)
        variable other_busy : std_logic;
    begin
        for i in 0 to CLK_COUNT-1 loop
            other_busy := '0';
            for j in 0 to CLK_COUNT-1 loop
                if j /= i then
                    other_busy := other_busy or Busy(j);
                end if;
            end loop;
            En(i) <= '0';
            if unsigned(Sel) = i then
                En(i) <= not other_busy;
            end if;
        end loop;
    end process;

    mux_gen: for i in 0 to CLK_COUNT-1 generate
        -- Enable stages
        stages_proc: process (resetn, ClkIn(i))
        begin
            if resetn = '0' then
                EnQ(i)   <= reset_value(i);
                EnQQ(i)  <= reset_value(i);
                EnQQQ(i) <= reset_value(i);
            elsif rising_edge(ClkIn(i)) then
                EnQ(i)   <= En(i);
                EnQQ(i)  <= EnQ(i);
                EnQQQ(i) <= EnQQ(i);
            end if;
        end process;

        cg: entity work.ClkGate
            port map (
                ClkIn  => ClkIn(i),
                En     => Opened(i),
                ClkOut => ClkGated(i)
            );
    end generate;
end sky130;
