-- VestaRV: capture-race testbench of the glitch-free clock mux
-- Moves the select just as one slice captures, swept over delta cycles as gate delays
-- Two slices must never be open at once, and the selected one must open
-- A new slice must also wait while the clock of the open one stands still

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity clock_mux_tb is
end entity clock_mux_tb;

architecture sim of clock_mux_tb is

    -- === Constants and signals ===
    -- Largest delta-cycle offset swept
    constant DELTAS : natural := 12;

    -- Mux inputs and output
    signal resetn : std_logic := '0';
    signal sel    : std_logic_vector(1 downto 0) := "00";
    signal ck     : std_logic_vector(2 downto 0) := "000";
    signal ck_out : std_logic;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Device under test ===
    -- The glitch-free clock mux
    dut: entity work.ClockMuxGlitchFree
        generic map (
            CLK_COUNT   => 3,
            SEL_WIDTH   => 2,
            CLK_DEFAULT => 0
        )
        port map (
            resetn => resetn,
            Sel    => sel,
            ClkIn  => ck,
            ClkEn  => open,
            ClkOut => ck_out
        );

    -- === Tests ===
    -- Fails a run that hangs
    time_limit("CLOCK_MUX_TB", 5 ms);

    -- Sweeps the capture race and grades both properties
    stim: process
        variable both    : natural := 0;
        variable stopped : natural := 0;
        variable early   : natural := 0;
        variable open1   : boolean;
        variable open2   : boolean;

        -- One pulse on clock i, and whether it reached the output
        procedure pulse(
            i      : natural;
            passed : out boolean) is
        begin
            ck(i) <= '1';
            wait for 5 ns;
            passed := ck_out = '1';
            ck(i) <= '0';
            wait for 5 ns;
        end procedure;
    begin
        for ratio1 in 1 to 3 loop
            for ratio2 in 1 to 3 loop
                for sel_delta in 0 to DELTAS loop
                    for ck_delta in 0 to DELTAS loop
                        -- Reset with every clock pulsed once
                        resetn <= '0';
                        sel    <= "00";
                        wait for 5 ns;
                        for i in 0 to 2 loop
                            pulse(i, open1);
                        end loop;

                        -- Run on slice 0, then move the select to slice 1
                        resetn <= '1';
                        sel    <= "01";
                        for i in 1 to 6 loop
                            pulse(0, open1);
                        end loop;

                        -- Slice 1 may capture now, as the select moves to slice 2 and its clock rises
                        ck(1) <= '1';
                        for d in 0 to DELTAS loop
                            if d = sel_delta then
                                sel <= "10";
                            end if;
                            if d = ck_delta then
                                ck(2) <= '1';
                            end if;
                            wait for 0 ns;
                        end loop;
                        wait for 5 ns;
                        ck <= "000";
                        wait for 5 ns;

                        -- Both clocks run at the given ratio
                        for round in 1 to 12 loop
                            for i in 1 to ratio1 loop
                                pulse(1, open1);
                            end loop;
                            for i in 1 to ratio2 loop
                                pulse(2, open2);
                            end loop;
                            if open1 and open2 then
                                both := both + 1;
                            end if;
                        end loop;

                        -- The selected slice must be the open one
                        if not open2 or open1 then
                            stopped := stopped + 1;
                        end if;
                    end loop;
                end loop;
            end loop;
        end loop;

        -- The old clock stops, the select moves, and the new slice must wait for the old one
        for old in 0 to 2 loop
            for next_i in 0 to 2 loop
                next when next_i = old;
                sel <= std_logic_vector(to_unsigned(old, 2));
                for round in 1 to 6 loop
                    for i in 0 to 2 loop
                        pulse(i, open1);
                    end loop;
                end loop;
                sel <= std_logic_vector(to_unsigned(next_i, 2));
                for i in 1 to 6 loop
                    pulse(next_i, open1);
                    if open1 then
                        early := early + 1;
                    end if;
                end loop;

                -- The old clock runs again and closes its slice
                for i in 1 to 6 loop
                    pulse(old, open1);
                    pulse(next_i, open2);
                end loop;
                if not open2 or open1 then
                    stopped := stopped + 1;
                end if;
            end loop;
        end loop;

        -- Verdict
        sb.check(both = 0, integer'image(both) & " times two slices were open");
        sb.check(early = 0, integer'image(early) & " times a slice opened before the old one closed");
        sb.check(stopped = 0, integer'image(stopped) & " times the selected slice was not the open one");
        sb.finish("CLOCK_MUX_TB");
        wait;
    end process;

end architecture sim;
