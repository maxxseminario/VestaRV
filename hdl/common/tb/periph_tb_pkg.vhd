-- VestaRV: shared testbench package
-- Text, random numbers, checks, one final verdict, clocks, reset and a register bus driver
-- The bus clock must run freely if the DUT synchronizes its reads

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;

package periph_tb_pkg is

    -- === Text and values ===
    -- Decimal text, hex text above 31 bits, or X if a bit is undefined
    function img(v : std_logic_vector) return string;

    -- Hex text, bit text and OR of all bits, which some tools lack
    function hex(v : std_logic_vector) return string;
    function bin(v : std_logic_vector) return string;
    function any(v : std_logic_vector) return std_logic;

    -- '1' for true
    function to_sl(cond : boolean) return std_logic;

    -- One byte through the CRC, high bit first, with the polynomial of the SYSTEM block
    function crc16_byte(
        d       : std_logic_vector(7 downto 0);
        crc_old : std_logic_vector(15 downto 0);
        poly    : std_logic_vector(15 downto 0) := x"C857")
        return std_logic_vector;

    -- === Random numbers ===
    -- Declare one in each process that draws, and call seed first
    type random_gen is protected
        procedure seed(
            s1 : in positive;
            s2 : in positive);

        -- Real from 0 to 1, and integer from lo to hi with both ends included
        impure function frac return real;
        impure function int(
            lo : integer;
            hi : integer) return integer;

        -- True in that many of 100 calls
        impure function chance(percent : natural) return boolean;
    end protected random_gen;

    -- === Scoreboard ===
    -- Counts checks; each bench declares one as a shared variable
    type scoreboard is protected

        -- Checks that print a line each time; an undefined bit in got always fails
        procedure check_bit (
            tag : in string;
            got : in std_logic;
            exp : in std_logic);
        procedure check_slv (
            tag : in string;
            got : in std_logic_vector;
            exp : in std_logic_vector);
        procedure check_true(
            tag  : in string;
            cond : in boolean);

        -- Check that prints only a failure, for loops and monitors
        procedure check(
            cond : in boolean;
            msg  : in string);

        -- Number of failed checks and of all checks
        impure function errors return natural;
        impure function checks return natural;

        -- Banner of the benches that do not call finish
        procedure report_summary(name : in string);

        -- Prints the verdict; a pass needs expected_errors failures, the first starting with expected_fail
        procedure finish(
            name            : in string;
            expected_errors : in natural := 0;
            pass_text       : in string := "ALL CHECKS PASSED";
            expected_fail   : in string := "");
    end protected scoreboard;

    -- === Clock, reset and time limit ===
    -- Free-running clock, as a concurrent call; clk must start at '0' or '1'
    procedure clock_gen(
        signal clk : inout std_logic;
        period     : in    time);

    -- Clock whose period the bench can change, as a concurrent call; it rests at '0' while the period is 0
    procedure clock_gen_adjustable(
        signal clk    : inout std_logic;
        signal period : in    time);

    -- Fails a run that has not finished in time, as a concurrent call
    procedure time_limit(
        name  : in string;
        limit : in time);

    -- Active-low reset, released 1 ns off the clock edge
    procedure reset_pulse(
        signal resetn : out std_logic;
        period        : in  time;
        low_clocks    : in  natural := 6;
        after_clocks  : in  natural := 4);

    -- Wait for n edges
    procedure wait_rising(
        signal clk : in std_logic;
        n          : in natural := 1);
    procedure wait_falling(
        signal clk : in std_logic;
        n          : in natural := 1);

    -- High for one clock, from falling edge to falling edge
    procedure pulse_high(
        signal clk : in  std_logic;
        signal s   : out std_logic);

    -- === Register bus ===
    -- Register bus driven by the bench; select and write enables are active low
    type periph_bus_t is record
        en_mem      : std_logic;
        wen         : std_logic_vector(3 downto 0);
        addr_periph : std_logic_vector(7 downto 2);
        write_data  : std_logic_vector(31 downto 0);
    end record;

    constant PERIPH_BUS_IDLE : periph_bus_t := (
        en_mem      => '1',
        wen         => (others => '1'),
        addr_periph => (others => '0'),
        write_data  => (others => '0')
    );

    -- Write one register
    procedure bus_write(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0));

    -- Write chosen byte lanes; a lane is written where its bit is 0
    procedure bus_write_lanes(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        lanes      : in    std_logic_vector(3 downto 0);
        data       : in    std_logic_vector(31 downto 0));

    -- Read one register; status bits can be a few clocks old
    procedure bus_read (
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        slot             : in    natural;
        data             : out   std_logic_vector(31 downto 0));

    -- Write held for several clocks, for a flag that is cleared in another clock domain
    procedure bus_write_hold(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0);
        ncyc       : in    natural);

    -- Write that is gone before the clock edge, so it must do nothing
    procedure bus_write_glitch(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0);
        width      : in    time);

end package periph_tb_pkg;

package body periph_tb_pkg is

    -- === Text and values ===
    -- Decimal text
    function img(v : std_logic_vector) return string is
        variable n : unsigned(v'length downto 0) := unsigned('0' & v);
    begin
        if is_x(v) then
            return "X";
        elsif shift_right(n, 31) /= 0 then
            return "x" & hex(v);
        end if;
        return integer'image(to_integer(n));
    end function;

    -- Bits as hex text
    function hex(v : std_logic_vector) return string is
        constant DIGITS : string(1 to 16) := "0123456789ABCDEF";
        variable s : string(1 to (v'length + 3) / 4) := (others => 'X');
        variable n : std_logic_vector(4 * s'length - 1 downto 0) := (others => '0');
    begin
        n(v'length - 1 downto 0) := v;
        for i in s'range loop
            if not is_x(n(n'high downto n'high - 3)) then
                s(i) := DIGITS(to_integer(unsigned(n(n'high downto n'high - 3))) + 1);
            end if;
            n := std_logic_vector(shift_left(unsigned(n), 4));
        end loop;
        return s;
    end function;

    -- Bits as text
    function bin(v : std_logic_vector) return string is
        variable n : std_logic_vector(1 to v'length) := v;
        variable s : string(n'range);
        variable c : string(1 to 3);
    begin
        for i in s'range loop
            c := std_logic'image(n(i));
            s(i) := c(2);
        end loop;
        return s;
    end function;

    -- OR of every bit
    function any(v : std_logic_vector) return std_logic is
        variable r : std_logic := '0';
    begin
        for i in v'range loop
            r := r or v(i);
        end loop;
        return r;
    end function;

    -- Boolean as a bit
    function to_sl(cond : boolean) return std_logic is
    begin
        if cond then
            return '1';
        end if;
        return '0';
    end function;

    -- True if a bit has no level; a released bus line is not an error
    function undefined(v : std_logic_vector) return boolean is
    begin
        for i in v'range loop
            if v(i) = 'U' or v(i) = 'X' or v(i) = 'W' or v(i) = '-' then
                return true;
            end if;
        end loop;
        return false;
    end function;

    -- One byte through the CRC
    function crc16_byte(
        d       : std_logic_vector(7 downto 0);
        crc_old : std_logic_vector(15 downto 0);
        poly    : std_logic_vector(15 downto 0) := x"C857")
        return std_logic_vector is
        variable lfsr : std_logic_vector(15 downto 0);
    begin
        lfsr := (crc_old(15 downto 8) xor d) & crc_old(7 downto 0);
        for i in 0 to 7 loop
            if lfsr(15) = '1' then lfsr := (lfsr(14 downto 0) & '0') xor poly;
            else                   lfsr := (lfsr(14 downto 0) & '0'); end if;
        end loop;
        return lfsr;
    end function;

    -- === Random numbers ===
    type random_gen is protected body

        -- State of the generator
        variable state1 : positive := 1;
        variable state2 : positive := 1;

        -- Sets the state
        procedure seed(
            s1 : in positive;
            s2 : in positive) is
        begin
            state1 := s1;
            state2 := s2;
        end procedure;

        -- Real from 0 to 1
        impure function frac return real is
            variable r : real;
        begin
            uniform(state1, state2, r);
            return r;
        end function;

        -- Integer from lo to hi
        impure function int(
            lo : integer;
            hi : integer) return integer is
        begin
            return lo + integer(floor(frac * real(hi - lo + 1)));
        end function;

        -- True in that many of 100 calls
        impure function chance(percent : natural) return boolean is
        begin
            return int(1, 100) <= percent;
        end function;

    end protected body random_gen;

    -- === Scoreboard ===
    type scoreboard is protected body

        -- Number of checks and of failed checks
        variable total : natural := 0;
        variable err   : natural := 0;

        -- Text of the first failed check, for the verdict
        variable first : line;

        -- Counts one check
        procedure count(
            ok  : in boolean;
            tag : in string) is
        begin
            total := total + 1;
            if not ok then
                err := err + 1;
                if err = 1 then
                    write(first, tag);
                end if;
            end if;
        end procedure;

        -- Compares one bit
        procedure check_bit(
            tag : in string;
            got : in std_logic;
            exp : in std_logic) is
            constant ok : boolean := got = exp and not undefined((0 => got));
        begin
            count(ok, tag);
            if ok then report "PASS: " & tag severity note;
            else
                assert false report "FAIL: " & tag &
                    " (expected " & std_logic'image(exp) &
                    ", got " & std_logic'image(got) & ")" severity warning;
            end if;
        end procedure;

        -- Compares two words
        procedure check_slv(
            tag : in string;
            got : in std_logic_vector;
            exp : in std_logic_vector) is
            constant ok : boolean := got = exp and not undefined(got);
        begin
            count(ok, tag);
            if ok then report "PASS: " & tag severity note;
            else
                assert false report "FAIL: " & tag &
                    " (expected " & img(exp) & ", got " & img(got) & ")"
                    severity warning;
            end if;
        end procedure;

        -- Checks a condition
        procedure check_true(
            tag  : in string;
            cond : in boolean) is
        begin
            count(cond, tag);
            if cond then report "PASS: " & tag severity note;
            else
                assert false report "FAIL: " & tag severity warning;
            end if;
        end procedure;

        -- Checks a condition without a line for a pass
        procedure check(
            cond : in boolean;
            msg  : in string) is
        begin
            count(cond, msg);
            assert cond report "FAIL: " & msg severity warning;
        end procedure;

        -- Number of failed checks
        impure function errors return natural is
        begin
            return err;
        end function;

        -- Number of all checks
        impure function checks return natural is
        begin
            return total;
        end function;

        -- Prints the banner
        procedure report_summary(name : in string) is
        begin
            if err = 0 then
                report LF & LF &
                    "    ##################################################" & LF &
                    "    ##   " & name & ":  ALL CHECKS PASSED" & LF &
                    "    ##################################################" & LF
                    severity note;
            else
                report LF & LF &
                    "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                    "    !!   " & name & ":  " & integer'image(err) & " CHECK(S) FAILED" & LF &
                    "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                    severity warning;
            end if;
        end procedure;

        -- True if the first failed check starts with the text
        impure function first_starts_with(text : string) return boolean is
        begin
            return text = "" or (err > 0 and first.all'length >= text'length and first(1 to text'length) = text);
        end function;

        -- Prints the verdict and stops; runners search the log for both halves of the PASS line
        procedure finish(
            name            : in string;
            expected_errors : in natural := 0;
            pass_text       : in string := "ALL CHECKS PASSED";
            expected_fail   : in string := "") is
            variable text : line;
        begin
            if err = expected_errors and total > 0 and first_starts_with(expected_fail) then
                write(text, name & " PASS");
                if expected_errors = 1 then
                    write(text, string'(" (1 expected negative-control failure)"));
                elsif expected_errors > 1 then
                    write(text, " (" & integer'image(expected_errors) & " expected negative-control failures)");
                end if;
                write(text, ", " & name & ": " & pass_text & " (" & integer'image(total) & " checks)");
                report text.all severity note;
                std.env.stop;
            else
                write(text, name & " FAIL, " & integer'image(err) & " CHECKS FAILED of " & integer'image(total));
                write(text, ", " & integer'image(expected_errors) & " expected");
                if err > 0 then
                    write(text, ", first: " & first.all);
                end if;
                if not first_starts_with(expected_fail) then
                    write(text, ", missing: " & expected_fail);
                end if;
                report text.all severity failure;
            end if;
        end procedure;

    end protected body scoreboard;

    -- === Clock, reset and time limit ===
    -- Free-running clock, with its edges in the same delta cycle as a concurrent assignment
    procedure clock_gen(
        signal clk : inout std_logic;
        period     : in    time) is
    begin
        loop
            clk <= not clk after period / 2;
            wait on clk;
        end loop;
    end procedure;

    -- Clock that stops at '0' when its period becomes 0
    procedure clock_gen_adjustable(
        signal clk    : inout std_logic;
        signal period : in    time) is
    begin
        loop
            wait until period /= 0 ns;
            while period /= 0 ns loop
                clk <= not clk;
                wait for period / 2;
            end loop;
            clk <= '0';
        end loop;
    end procedure;

    -- Time limit of the run
    procedure time_limit(
        name  : in string;
        limit : in time) is
    begin
        wait for limit;
        report name & " FAIL, TEST TIMED OUT after " & integer'image(limit / 1 ns) & " ns" severity failure;
    end procedure;

    -- One reset
    procedure reset_pulse(
        signal resetn : out std_logic;
        period        : in  time;
        low_clocks    : in  natural := 6;
        after_clocks  : in  natural := 4) is
    begin
        resetn <= '0';
        wait for low_clocks * period;
        wait for 1 ns;
        resetn <= '1';
        wait for after_clocks * period;
    end procedure;

    -- Rising edges
    procedure wait_rising(
        signal clk : in std_logic;
        n          : in natural := 1) is
    begin
        for i in 1 to n loop
            wait until rising_edge(clk);
        end loop;
    end procedure;

    -- Falling edges
    procedure wait_falling(
        signal clk : in std_logic;
        n          : in natural := 1) is
    begin
        for i in 1 to n loop
            wait until falling_edge(clk);
        end loop;
    end procedure;

    -- One pulse
    procedure pulse_high(
        signal clk : in  std_logic;
        signal s   : out std_logic) is
    begin
        wait until clk = '0';
        s <= '1';
        wait until clk = '1';
        wait until clk = '0';
        s <= '0';
    end procedure;

    -- === Register bus ===
    -- Wait on clock values, not edges: an edge wait can miss the first edge after a resume

    -- One write of a whole word
    procedure bus_write(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0)) is
    begin
        bus_write_lanes(clk, b, slot, "0000", data);
    end procedure;

    -- One write of chosen lanes
    procedure bus_write_lanes(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        lanes      : in    std_logic_vector(3 downto 0);
        data       : in    std_logic_vector(31 downto 0)) is
    begin
        wait until clk = '0';
        b.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
        b.write_data  <= data;
        b.wen         <= lanes;
        b.en_mem      <= '0';
        wait until clk = '1';
        wait until clk = '0';
        b.en_mem <= '1';
        b.wen    <= (others => '1');
    end procedure;

    -- One read
    procedure bus_read(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        slot             : in    natural;
        data             : out   std_logic_vector(31 downto 0)) is
    begin
        wait until clk = '0';
        b.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
        b.en_mem      <= '0';
        wait until clk = '1';
        wait until clk = '0';
        data     := read_data;
        b.en_mem <= '1';
    end procedure;

    -- One write held for several clocks
    procedure bus_write_hold(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0);
        ncyc       : in    natural) is
    begin
        wait until clk = '0';
        b.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
        b.write_data  <= data;
        b.wen         <= (others => '0');
        b.en_mem      <= '0';
        for i in 1 to ncyc loop
            wait until clk = '1';
        end loop;
        wait until clk = '0';
        b.en_mem <= '1';
        b.wen    <= (others => '1');
    end procedure;

    -- One write that ends before the clock edge
    procedure bus_write_glitch(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0);
        width      : in    time) is
    begin
        wait until clk = '0';
        b <= ('0', "0000", std_logic_vector(to_unsigned(slot, 6)), data);
        wait for width;
        b <= PERIPH_BUS_IDLE;
    end procedure;

end package body periph_tb_pkg;
