-- VestaRV: sync testbench
-- Checks the synchronizer at several widths and depths for exact delay, reset value and glitches
-- A chain with one stage less must fail the delay check, which proves that the check works

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity sync_tb is
end entity sync_tb;

architecture sim of sync_tb is

    -- === Constants ===
    -- Clock period, and delay of a sample after a clock edge
    constant PERIOD : time := 20 ns;
    constant SETTLE : time := 1 ns;

    -- Nonzero reset value, on one instance only
    constant RSTV4 : std_logic_vector(3 downto 0) := "1010";

    -- Value used only for the glitch, so seeing it on an output means the glitch was sampled
    constant GLITCHV : std_logic_vector(3 downto 0) := "0110";

    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal areset : std_logic := '0';

    -- Inputs of the chains, by width
    signal d1 : std_logic_vector(0 downto 0) := (others => '0');
    signal d4 : std_logic_vector(3 downto 0) := (others => '0');

    -- Outputs of the chains, by width and depth
    signal q1_d2 : std_logic_vector(0 downto 0);
    signal q1_d3 : std_logic_vector(0 downto 0);
    signal q4_d2 : std_logic_vector(3 downto 0);
    signal q4_d3 : std_logic_vector(3 downto 0);

    -- Output with a literal reset value, whose bit order must be kept
    signal q3_lit : std_logic_vector(2 downto 0);

    -- Output of the one-stage chain
    signal nc_q : std_logic;

    -- Every value that q4_d3 has held
    signal seen : std_logic_vector(0 to 15) := (others => '0');

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clock and time limit ===
    clock_gen(clk, PERIOD);
    time_limit("SYNC_TB", 100 us);

    -- === Devices under test ===
    -- One bit, two stages
    dut_w1_d2 : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => areset,
            d      => d1,
            q      => q1_d2
        );

    -- One bit, three stages
    dut_w1_d3 : entity work.sync
        generic map (
            WIDTH   => 1,
            DEPTH   => 3,
            RST_VAL => "1"
        )
        port map (
            clk    => clk,
            areset => areset,
            d      => d1,
            q      => q1_d3
        );

    -- Four bits, two stages, non-zero reset value
    dut_w4_d2 : entity work.sync
        generic map (
            WIDTH   => 4,
            DEPTH   => 2,
            RST_VAL => RSTV4
        )
        port map (
            clk    => clk,
            areset => areset,
            d      => d4,
            q      => q4_d2
        );

    -- Four bits, three stages
    dut_w4_d3 : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 3
        )
        port map (
            clk    => clk,
            areset => areset,
            d      => d4,
            q      => q4_d3
        );

    -- Reset value given as a literal
    dut_w3_lit : entity work.sync
        generic map (
            WIDTH   => 3,
            DEPTH   => 2,
            RST_VAL => "100"
        )
        port map (
            clk    => clk,
            areset => areset,
            d      => d4(2 downto 0),
            q      => q3_lit
        );

    -- === Monitors ===
    -- Chain with one stage missing, for the negative control
    negctl : process (clk, areset)
    begin
        if areset = '0' then
            nc_q <= '0';
        elsif rising_edge(clk) then
            nc_q <= d1(0);
        end if;
    end process negctl;

    -- Records every value of q4_d3
    watcher : process (q4_d3)
    begin
        if not is_x(q4_d3) then
            seen(to_integer(unsigned(q4_d3))) <= '1';
        end if;
    end process watcher;

    -- === Test sequence ===
    -- Runs every test group in order
    stim : process

        -- Waits for a clock edge and lets the outputs settle
        procedure edge is
        begin
            wait until rising_edge(clk);
            wait for SETTLE;
        end procedure;

        -- Steps d4 and checks that each chain moves after exactly its own depth
        procedure step4(
            tag   : in string;
            new_v : in std_logic_vector(3 downto 0)) is
            variable old2 : std_logic_vector(3 downto 0);
            variable old3 : std_logic_vector(3 downto 0);
        begin
            old2 := q4_d2;
            old3 := q4_d3;
            wait until falling_edge(clk);
            d4 <= new_v;

            -- After the first edge
            edge;
            sb.check_slv(tag & " w4 d2 unchanged at edge 1", q4_d2, old2);
            sb.check_slv(tag & " w4 d3 unchanged at edge 1", q4_d3, old3);

            -- After the second edge
            edge;
            sb.check_slv(tag & " w4 d2 arrives at edge 2", q4_d2, new_v);
            sb.check_slv(tag & " w4 d3 unchanged at edge 2", q4_d3, old3);

            -- After the third edge
            edge;
            sb.check_slv(tag & " w4 d3 arrives at edge 3", q4_d3, new_v);
            sb.check_slv(tag & " w4 d2 holds after arrival", q4_d2, new_v);
        end procedure;

        -- Same for the one-bit chains, with the one-stage chain beside them
        procedure step1(
            tag   : in string;
            new_v : in std_logic) is
            variable old2 : std_logic_vector(0 downto 0);
            variable old3 : std_logic_vector(0 downto 0);
            variable nv1  : std_logic_vector(0 downto 0);
        begin
            old2 := q1_d2;
            old3 := q1_d3;
            nv1  := (0 => new_v);
            wait until falling_edge(clk);
            d1(0) <= new_v;

            -- After the first edge, where only the one-stage chain has moved
            edge;
            sb.check_slv(tag & " w1 d2 unchanged at edge 1", q1_d2, old2);
            sb.check_slv(tag & " w1 d3 unchanged at edge 1", q1_d3, old3);
            sb.check_true(tag & " NEGCTRL one-deep chain has already moved at edge 1",
                          nc_q = new_v and q1_d2 = old2);

            -- After the second edge
            edge;
            sb.check_slv(tag & " w1 d2 arrives at edge 2", q1_d2, nv1);
            sb.check_slv(tag & " w1 d3 unchanged at edge 2", q1_d3, old3);

            -- After the third edge
            edge;
            sb.check_slv(tag & " w1 d3 arrives at edge 3", q1_d3, nv1);
        end procedure;

        -- Lets every chain settle
        procedure quiesce is
        begin
            wait_rising(clk, 5);
            wait for SETTLE;
        end procedure;

        -- Group 1: reset values, with the inputs at the opposite value
        procedure test_reset_values is
        begin
            d1(0) <= '1';
            d4    <= "1111";
            wait_rising(clk, 4);
            wait for SETTLE;

            sb.check_slv("G1 w1 d2 holds RST_VAL 0 under areset", q1_d2, "0");
            sb.check_slv("G1 w1 d3 holds RST_VAL 1 under areset", q1_d3, "1");
            sb.check_slv("G1 w4 d2 holds RST_VAL 1010 under areset", q4_d2, RSTV4);
            sb.check_slv("G1 w3 literal RST_VAL 100 is positional, bit 2 set", q3_lit, "100");
            sb.check_slv("G1 w4 d3 holds RST_VAL 0000 under areset", q4_d3, "0000");
        end procedure;

        -- Group 2: after reset the first data arrives with the exact delay
        procedure test_first_data is
        begin
            wait until falling_edge(clk);
            areset <= '1';

            edge;
            sb.check_slv("G2 w1 d2 still RST_VAL at edge 1", q1_d2, "0");
            sb.check_slv("G2 w1 d3 still RST_VAL at edge 1", q1_d3, "1");
            sb.check_slv("G2 w4 d2 still RST_VAL at edge 1", q4_d2, RSTV4);
            sb.check_slv("G2 w4 d3 still RST_VAL at edge 1", q4_d3, "0000");

            edge;
            sb.check_slv("G2 w1 d2 arrives at edge 2", q1_d2, "1");
            sb.check_slv("G2 w4 d2 arrives at edge 2", q4_d2, "1111");
            sb.check_slv("G2 w1 d3 still RST_VAL at edge 2", q1_d3, "1");
            sb.check_slv("G2 w4 d3 still RST_VAL at edge 2", q4_d3, "0000");

            edge;
            sb.check_slv("G2 w1 d3 arrives at edge 3", q1_d3, "1");
            sb.check_slv("G2 w4 d3 arrives at edge 3", q4_d3, "1111");
        end procedure;

        -- Group 3: a step on each bit, with the other bits unchanged
        procedure test_single_bits is
            variable v4 : std_logic_vector(3 downto 0) := "0000";
        begin
            d4    <= "0000";
            d1(0) <= '0';
            quiesce;
            sb.check_slv("G3 w4 d2 parked at 0000", q4_d2, "0000");
            sb.check_slv("G3 w4 d3 parked at 0000", q4_d3, "0000");

            for k in 0 to 3 loop
                v4(k) := '1';
                step4("G3 set bit " & integer'image(k), v4);
            end loop;
            for k in 0 to 3 loop
                v4(k) := '0';
                step4("G3 clear bit " & integer'image(k), v4);
            end loop;
        end procedure;

        -- Group 4: the one-bit chains and the negative control
        procedure test_one_bit is
        begin
            step1("G4 rise", '1');
            step1("G4 fall", '0');
        end procedure;

        -- Group 5: reset is asynchronous, so it acts between two clock edges
        procedure test_async_reset is
        begin
            d4    <= "1111";
            d1(0) <= '1';
            quiesce;
            sb.check_slv("G5 w4 d3 loaded with 1111", q4_d3, "1111");

            wait until rising_edge(clk);
            wait for PERIOD / 4;
            areset <= '0';
            wait for PERIOD / 8;
            sb.check_slv("G5 w1 d2 reset between edges", q1_d2, "0");
            sb.check_slv("G5 w1 d3 reset between edges", q1_d3, "1");
            sb.check_slv("G5 w4 d2 reset between edges", q4_d2, RSTV4);
            sb.check_slv("G5 w4 d3 reset between edges", q4_d3, "0000");

            wait until falling_edge(clk);
            areset <= '1';
            d4    <= "0000";
            d1(0) <= '0';
            quiesce;
        end procedure;

        -- Group 6: pulses shorter than one clock period
        procedure test_short_pulses is
            variable seen_before : std_logic_vector(0 to 15);
        begin
            sb.check_true("G6a GLITCHV unseen before the glitch", seen(to_integer(unsigned(GLITCHV))) = '0');

            -- 6a: a pulse between two clock edges is never seen
            for rep in 1 to 4 loop
                wait until rising_edge(clk);
                wait for PERIOD / 4;
                d4 <= GLITCHV;
                wait for PERIOD / 4;
                d4 <= "0000";
                wait for PERIOD / 4;
                sb.check_slv("G6a w4 d3 undisturbed by the sub-period pulse", q4_d3, "0000");
                sb.check_slv("G6a w4 d2 undisturbed by the sub-period pulse", q4_d2, "0000");
            end loop;
            quiesce;
            sb.check_true("G6a GLITCHV never reached q", seen(to_integer(unsigned(GLITCHV))) = '0');

            -- 6b: a pulse at any offset gives no value that q has not already held
            d4 <= "1111";
            quiesce;
            d4 <= "0000";
            quiesce;
            seen_before := seen;

            for off in 0 to 7 loop
                wait until rising_edge(clk);
                wait for (PERIOD * off) / 8;
                d4 <= "1111";
                wait for PERIOD / 8;
                d4 <= "0000";
                quiesce;
                for v in 0 to 15 loop
                    sb.check_true("G6b offset " & integer'image(off)
                                  & " produced no new pattern " & integer'image(v),
                                  seen(v) = '0' or seen_before(v) = '1');
                end loop;
            end loop;
        end procedure;

        -- Group 7: the one-stage chain moves one edge before the real one
        procedure test_one_stage is
        begin
            d1(0) <= '0';
            quiesce;
            wait until falling_edge(clk);
            d1(0) <= '1';
            edge;
            sb.check_true("G7 NEGCTRL one-deep moved at edge 1, DUT did not", nc_q = '1' and q1_d2 = "0");
            edge;
            sb.check_true("G7 DUT moved at edge 2", q1_d2 = "1");
        end procedure;

    begin
        test_reset_values;
        test_first_data;
        test_single_bits;
        test_one_bit;
        test_async_reset;
        test_short_pulses;
        test_one_stage;

        -- Verdict
        sb.finish("SYNC_TB");
        wait;
    end process stim;

end architecture sim;