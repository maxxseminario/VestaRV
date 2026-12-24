-- Self-test of the shared testbench package
-- MODE pass must end with a PASS line; every other mode plants one fault that must fail the run

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use work.periph_tb_pkg.all;

entity periph_tb_pkg_tb is
    generic (
        MODE : string := "pass"
    );
end entity;

architecture sim of periph_tb_pkg_tb is

    -- === Constants and signals ===
    constant PERIOD : time := 10 ns;

    -- Clock of the package, and the concurrent assignment that it must match
    signal clk     : std_logic := '0';
    signal clk_ref : std_logic := '0';

    signal resetn : std_logic := '0';
    signal flag   : std_logic := '0';

    -- Register bus and a register with byte lanes
    signal pbus  : periph_bus_t := PERIPH_BUS_IDLE;
    signal reg   : std_logic_vector(31 downto 0) := x"8899AABB";
    signal rdata : std_logic_vector(31 downto 0) := (others => '0');

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and time limit ===
    clock_gen(clk, PERIOD);
    clk_ref <= not clk_ref after PERIOD / 2;
    time_limit("PERIPH_TB_PKG_TB", 10 us);

    -- Both clocks must change in the same delta cycle
    clock_proc : process(clk, clk_ref)
    begin
        if now > 0 ns then
            sb.check(clk = clk_ref, "clock_gen matches a concurrent clock");
        end if;
    end process;

    -- === Register ===
    register_proc : process(clk)
    begin
        if rising_edge(clk) and pbus.en_mem = '0' then
            rdata <= reg;
            for i in 0 to 3 loop
                if pbus.wen(i) = '0' then
                    reg(8*i + 7 downto 8*i) <= pbus.write_data(8*i + 7 downto 8*i);
                end if;
            end loop;
        end if;
    end process;

    -- === Tests ===
    stim_proc : process
        variable rand : random_gen;

        -- Text and value functions
        procedure test_values is
        begin
            sb.check_true("img prints decimal", img(x"0000002A") = "42");
            sb.check_true("img prints hex when bit 31 is set", img(x"8000002A") = "x8000002A");
            sb.check_true("img marks an undefined bit", img("1X") = "X");
            sb.check_true("hex and bin", hex(x"2A") = "2A" and bin("10") = "10");
            sb.check_true("to_sl", to_sl(true) = '1' and to_sl(false) = '0');
        end procedure;

        -- The generator must repeat the function that the benches used to copy
        procedure test_random is
            variable s1 : positive := 7;
            variable s2 : positive := 4711;
            variable r  : real;
            variable lo : integer;
            variable hi : integer;
        begin
            rand.seed(7, 4711);
            for i in 1 to 1000 loop
                lo := -(i mod 13);
                hi := i mod 97;
                uniform(s1, s2, r);
                sb.check(rand.int(lo, hi) = lo + integer(floor(r * real(hi - lo + 1))), "int repeats the common copy");
                uniform(s1, s2, r);
                sb.check(rand.chance(30) = (1 + integer(floor(r * 100.0)) <= 30), "chance repeats the common copy");
                uniform(s1, s2, r);
                sb.check(rand.frac = r, "frac repeats the common copy");
            end loop;
        end procedure;

        -- Reset, edge waits and pulse
        procedure test_timing is
            variable t0 : time;
        begin
            t0 := now;
            reset_pulse(resetn, PERIOD);
            sb.check_true("reset_pulse lasts 10 clocks and 1 ns", now - t0 = 10 * PERIOD + 1 ns);
            sb.check_true("reset_pulse is low for 6 clocks and 1 ns", resetn'last_event = 4 * PERIOD);
            wait_rising(clk);
            t0 := now;
            wait_rising(clk, 3);
            sb.check_true("wait_rising counts edges", now - t0 = 3 * PERIOD and clk = '1');
            wait_falling(clk, 2);
            sb.check_true("wait_falling counts edges", now - t0 = 4.5 * PERIOD and clk = '0');
            pulse_high(clk, flag);
            sb.check_true("pulse_high is high for one clock", flag = '1' and flag'last_event = PERIOD);
            wait for 0 ns;
            sb.check_true("pulse_high ends on the falling edge", flag = '0' and now - t0 = 6.5 * PERIOD);
        end procedure;

        -- Register bus
        procedure test_bus is
            variable rd : std_logic_vector(31 downto 0);
        begin
            bus_write_lanes(clk, pbus, 5, "1101", x"11223344");
            bus_read(clk, pbus, rdata, 5, rd);
            sb.check_slv("bus_write_lanes writes one lane", rd, x"889933BB");
            bus_write(clk, pbus, 5, x"01234567");
            bus_read(clk, pbus, rdata, 5, rd);
            sb.check_slv("bus_write writes the word", rd, x"01234567");
            sb.check_true("the bus is idle again", pbus.wen = "1111");
        end procedure;

    begin
        -- A run without any check must not pass
        if MODE = "no_check" then
            sb.finish("PERIPH_TB_PKG_TB");
        end if;

        test_values;
        test_random;
        test_timing;
        test_bus;

        -- One fault for each mode
        if MODE = "bad_bit" then
            sb.check_bit("planted wrong bit", '0', '1');
        elsif MODE = "bad_word" then
            sb.check_slv("planted wrong word", x"80000000", x"00000000");
        elsif MODE = "bad_condition" then
            sb.check_true("planted false condition", false);
        elsif MODE = "bad_quiet" then
            sb.check(false, "planted quiet failure");
        elsif MODE = "x_bit" then
            sb.check_bit("planted X bit, also expected as X", 'X', 'X');
        elsif MODE = "x_word" then
            sb.check_slv("planted X in a word, also expected as X", "10X1", "10X1");
        elsif MODE = "no_finish" then
            wait for 1 us;
            std.env.stop;
        elsif MODE = "hang" then
            wait;
        elsif MODE = "replaced" then
            sb.check_true("other failure in place of the planted one", false);
        elsif MODE = "expected" or MODE = "surplus" then
            sb.check_true("planted failure that is expected", false);
        end if;
        if MODE = "surplus" then
            sb.check_true("second failure that is not expected", false);
        end if;

        -- Verdict
        if MODE = "expected" or MODE = "replaced" then
            sb.finish("PERIPH_TB_PKG_TB", expected_errors => 1, expected_fail => "planted failure");
        elsif MODE = "surplus" or MODE = "not_planted" then
            sb.finish("PERIPH_TB_PKG_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        else
            sb.finish("PERIPH_TB_PKG_TB");
        end if;
        wait;
    end process;

end architecture;
