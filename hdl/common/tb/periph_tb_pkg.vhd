-- VestaRV: peripheral bench support package
-- Shared support for the peripheral testbenches: img / crc16_byte formatting and reference models, a self-checking scoreboard, and the peripheral register-bus record with its BFM.
-- The bus is narrow and active-low: b.en_mem selects, b.wen writes, b.addr_periph is the word-slot index, and read_data is observed directly off the DUT.
-- Each bench drives its own memory-bus clock, since it depends on that bench's reference clock. A bench whose DUT carries volatile read words into that domain on work.sync must FREE-RUN it, as mclk does at the MCU (GPIO, TIMER, SPI, UART, QSPI, I2C, I3C, NFC since 2026-09-15): a clock gated to one edge per access starves the chain. DMA and SYSTEM free-run it too, not because they read through a chain but because a gated clock cannot present the one-edge select the arbiter drives, which is what makes a held strobe a runt. The remaining benches still gate it, which is legal only while their DUT neither reads through a synchroniser nor consumes a held strobe.
-- Sharp edges of this bus: a status read returns a value up to two clk_mem edges older than the select, and clear pulses that stick until the next access.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package periph_tb_pkg is

    /* ---- formatting / reference models -----------------------------------
       Decimal image of an SLV, or "X" if it holds metavalues.
       Keep doctor and expect words below 0x80000000: a bit-31-set value overflows the integer conversion and aborts the run. */
    function img(v : std_logic_vector) return string;

    -- Xcelium 20.09 lacks to_hstring, to_string and the unary or for std_logic_vector.
    function hex(v : std_logic_vector) return string;
    function bin(v : std_logic_vector) return string;
    function any(v : std_logic_vector) return std_logic;

    -- One byte through the CRC16 engine in commune/CRC16.vhd: MSB-first, no reflection, no final xor.
    -- The default polynomial matches the SYSTEM block.
    function crc16_byte(
        d       : std_logic_vector(7 downto 0);
        crc_old : std_logic_vector(15 downto 0);
        poly    : std_logic_vector(15 downto 0) := x"C857")
        return std_logic_vector;

    /* ---- self-checking scoreboard ----------------------------------------
       Encapsulates the running error count; failures report at severity WARNING so the whole suite still runs, and the tally drives one PASS/FAIL banner at the end.
       Declare one per bench: `shared variable sb : scoreboard;`. */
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

    /* ---- peripheral register-bus BFM -------------------------------------
       TB-driven side of the bus: all strobes active-low, addr_periph is the word-slot index, bits 7 downto 2.
       read_data is observed separately because the DUT drives it. */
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

    -- Single-cycle write: select on a falling clk, capture on the rising clk, deselect on the next falling clk.
    procedure bus_write(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0));

    -- Read: select, let read_data register on the rising clk, then sample after the following falling clk so it has settled.
    procedure bus_read (
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        slot             : in    natural;
        data             : out   std_logic_vector(31 downto 0));

    -- Multi-cycle write: holds the select low across `ncyc` bus clocks.
    -- Needed to clear flags whose clear pulse is consumed synchronously on a different peripheral clock and must overlap one of its edges, for example SYSTEM's wdt_if.
    procedure bus_write_hold(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        slot       : in    natural;
        data       : in    std_logic_vector(31 downto 0);
        ncyc       : in    natural);

end package periph_tb_pkg;


package body periph_tb_pkg is

    -- === Formatting ===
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
        variable err : natural := 0;   -- Running failure tally for this bench.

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

        -- End-of-bench banner: one loud block whose severity encodes the verdict.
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
    -- These procedures wait on clk VALUES (`wait until clk = '0'/'1'`), never rising_edge/falling_edge.
    -- The forms are equivalent for a two-value TB clock, but the edge form on an `in` signal parameter can miss a process's first edge-wait after it resumes off the clock grid.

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
