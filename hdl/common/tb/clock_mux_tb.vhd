-- VestaRV: clock-mux capture-race testbench
-- Two slices of ClockMuxGlitchFree capture their enables at the same moment, because the select moves on just as the first
-- of them captures. The select and the second clock edge are swept over delta cycles, which stand in for gate delays.
-- Two properties are graded: the two slices never pass their clocks at the same time, and the selected one opens.

library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity clock_mux_tb is
end entity clock_mux_tb;

architecture sim of clock_mux_tb is

    -- === Constants and signals ===
    -- Largest delta-cycle offset swept
    constant DELTAS : natural := 12;

    -- Mux inputs and output
    signal resetn   : std_logic := '0';
    signal sel      : std_logic_vector(1 downto 0) := "00";
    signal ck       : std_logic_vector(2 downto 0) := "000";
    signal ck_out   : std_logic;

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
    -- Sweeps the capture race and grades both properties
    stim: process
        variable both, stopped : natural := 0;
        variable open1, open2  : boolean;

        -- One pulse on clock i. passed says whether it reached the output.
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

                        -- Slice 1 may capture now. The select moves to slice 2, whose clock rises too.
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

        -- Final result
        report "clock_mux_tb: two slices open " & integer'image(both) & " selected slice not open "
            & integer'image(stopped) severity note;
        if both = 0 and stopped = 0 then
            report "CLOCK_MUX_TB PASS" severity note;
        else
            report "CLOCK_MUX_TB FAIL" severity note;
        end if;
        finish;
    end process;

end architecture sim;
