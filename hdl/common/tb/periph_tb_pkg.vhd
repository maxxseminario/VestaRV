-- VestaRV: peripheral bench support package
-- Text helpers, a scoreboard and a register bus driver for the peripheral benches
-- The bus clock must run freely if the DUT synchronizes its reads

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package periph_tb_pkg is

    -- Decimal text, or X if a bit is undefined
    -- Bit 31 must be 0, or the conversion stops the run
    function img(v : std_logic_vector) return string;

    -- Hex text, bit text and OR of all bits, which some tools lack
    function hex(v : std_logic_vector) return string;
    function bin(v : std_logic_vector) return string;
    function any(v : std_logic_vector) return std_logic;

    -- One byte through the CRC, high bit first, with the polynomial of the SYSTEM block
    function crc16_byte(
        d       : std_logic_vector(7 downto 0);
        crc_old : std_logic_vector(15 downto 0);
        poly    : std_logic_vector(15 downto 0) := x"C857")
        return std_logic_vector;

    -- Counts failed checks; each bench declares one as a shared variable
    type scoreboard is protected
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
        impure function errors return natural;
        procedure report_summary(name : in string);
    end protected scoreboard;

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

    -- Read one register; status bits can be a few clocks old
    procedure bus_read (
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        slot             : in    natural;
        data             : out   std_logic_vector(31 downto 0));

    -- Write held for several clocks
    -- Needed when the flag is cleared in another clock domain
    procedure bus_write_hold(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0);
        ncyc       : in    natural);

end package periph_tb_pkg;

package body periph_tb_pkg is

    -- === Formatting ===
    -- Decimal text
    function img(v : std_logic_vector) return string is
    begin
        if is_x(v) then return "X";
        else return integer'image(to_integer(unsigned(v))); end if;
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

    -- === CRC model ===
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

    -- === Scoreboard ===
    type scoreboard is protected body

        -- Number of failed checks
        variable err : natural := 0;

        -- Compares one bit
        procedure check_bit(
            tag : in string;
            got : in std_logic;
            exp : in std_logic) is
        begin
            if got = exp then report "PASS: " & tag severity note;
            else
                err := err + 1;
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
        begin
            if got = exp then report "PASS: " & tag severity note;
            else
                err := err + 1;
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
            if cond then report "PASS: " & tag severity note;
            else
                err := err + 1;
                assert false report "FAIL: " & tag severity warning;
            end if;
        end procedure;

        -- Number of failed checks
        impure function errors return natural is
        begin
            return err;
        end function;

        -- Print the final verdict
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

    end protected body scoreboard;

    -- === Register bus ===
    -- Wait on clock values, not edges: an edge wait can miss the first edge after a resume

    -- One write
    procedure bus_write(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0)) is
    begin
        wait until clk = '0';
        b.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
        b.write_data  <= data;
        b.wen         <= (others => '0');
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

end package body periph_tb_pkg;
