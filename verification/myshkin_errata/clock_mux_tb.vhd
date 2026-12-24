-- VestaRV: testbench of the Myshkin clock multiplexer
-- Switches to the other clock and back, and counts output phases shorter than the inputs allow
library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

entity clock_mux_tb is
    generic (
        -- Periods of the slower clock before the select is taken back, or 0 for a random time
        SETTLE : natural := 0
    );
end entity;

architecture tb of clock_mux_tb is
    -- === Constants and signals ===
    -- Number of select changes to try
    constant EPISODES : natural := 2000;
    type time_arr is array (0 to 1) of time;

    -- Clocks, select and output
    signal half    : time_arr := (20 ns, 500 ns);
    signal clk     : std_logic_vector(1 downto 0) := "00";
    signal sel     : std_logic_vector(0 downto 0) := "0";
    signal resetn  : std_logic := '0';
    signal q       : std_logic;

    -- Progress and results
    signal episode : natural := 0;
    signal running : boolean := true;
    signal shorts  : natural := 0;
    signal bad     : natural := 0;
begin
    -- === Clocks ===
    -- The two input clocks
    osc: for i in 0 to 1 generate
        clk(i) <= not clk(i) after half(i) when running;
    end generate;

    -- === Device under test ===
    -- Glitch-free clock multiplexer
    dut: entity work.ClockMuxGlitchFree
        generic map (
            CLK_COUNT   => 2,
            SEL_WIDTH   => 1,
            CLK_DEFAULT => 0
        )
        port map (
            resetn => resetn,
            Sel    => sel,
            ClkIn  => clk,
            ClkEn  => open,
            ClkOut => q
        );

    -- === Tests ===
    -- Counts output phases that are too short
    watch: process (q)
        variable last  : time := 0 ns;
        variable in_ep : natural := 0;
    begin
        if resetn = '1' and last > 0 ns and now - last < half(0) - 1 ps then
            shorts <= shorts + 1;
            if in_ep /= episode then
                in_ep := episode;
                bad   <= bad + 1;
            end if;
        end if;
        last := now;
    end process;

    -- Switches between the clocks at random times
    stim: process
        variable s1 : positive := 1;
        variable s2 : positive := 1;
        variable r  : real;
    begin
        wait for 3 us;
        resetn <= '1';
        for i in 1 to EPISODES loop
            -- Random period of the second clock
            episode <= i;
            uniform(s1, s2, r);
            half(1) <= 50 ns + r * 1 us;
            wait for 8 * half(1);

            -- Select the second clock, as a register write would
            wait until rising_edge(clk(0));
            sel <= "1";

            -- Wait the chosen time, then switch back
            uniform(s1, s2, r);
            if SETTLE = 0 then
                wait for r * 6.0 * half(1);
            else
                wait for 2 * SETTLE * half(1);
            end if;
            wait until rising_edge(clk(0));
            sel <= "0";
            wait for 12 * half(1);
        end loop;

        -- Result
        report "END SETTLE " & integer'image(SETTLE) & ": " & integer'image(bad) & " of " & integer'image(EPISODES)
               & " passes with a short phase, " & integer'image(shorts) & " short phases" severity note;
        running <= false;
        wait;
    end process;
end architecture;
