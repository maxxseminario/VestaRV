-- VestaRV: helpers for the RTC testbench
-- The bench counts slow-clock edges itself and compares them with the time it reads
-- A poll that times out returns done_ok false, which the bench must check

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package rtc_bfm_pkg is

    -- === Register map ===
    constant RTC_SLOT_CR   : natural := 0;
    constant RTC_SLOT_SEC  : natural := 1;
    constant RTC_SLOT_SUB  : natural := 2;
    constant RTC_SLOT_ALM  : natural := 3;
    constant RTC_SLOT_PER  : natural := 4;
    constant RTC_SLOT_SR   : natural := 5;
    -- Reserved, reads 0
    constant RTC_SLOT_TRIM : natural := 6;

    -- Control bits: enables of the counter, alarm and tick, then their interrupts
    constant RTC_CR_RTCEN  : natural := 0;
    constant RTC_CR_ALMEN  : natural := 1;
    constant RTC_CR_TICKEN : natural := 2;
    constant RTC_CR_ALMIE  : natural := 3;
    constant RTC_CR_TICKIE : natural := 4;

    -- Status bits; SYNC is high while a write crosses to the slow clock
    constant RTC_SR_SYNC   : natural := 0;
    constant RTC_SR_ALMF   : natural := 1;
    constant RTC_SR_TICKF  : natural := 2;

    -- Time counter: seconds above a 15-bit fraction, one step for each slow clock
    constant RTC_SUB_BITS  : natural := 15;
    constant RTC_SEC_BITS  : natural := 32;
    constant RTC_CNT_BITS  : natural := RTC_SEC_BITS + RTC_SUB_BITS;
    constant RTC_SUB_MOD   : natural := 32768;

    -- Control word
    function rtc_mk_cr(
        rtcen  : std_logic;
        almen  : std_logic;
        ticken : std_logic;
        almie  : std_logic;
        tickie : std_logic)
        return std_logic_vector;

    -- Whole time from a read of the seconds and of the fraction
    function rtc_combined(
        sec : std_logic_vector(31 downto 0);
        sub : std_logic_vector(31 downto 0))
        return unsigned;

    -- True when two times differ by at most bound
    function rtc_within(
        a     : unsigned;
        b     : unsigned;
        bound : natural) return boolean;

    -- Waits until a write has crossed to the slow clock
    procedure rtc_wait_sync_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

    -- Polls one status bit until it has the expected value
    procedure rtc_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean);

    -- Longest status poll
    constant RTC_POLL_GUARD : natural := 8000;

end package rtc_bfm_pkg;


package body rtc_bfm_pkg is

    -- === Register word builders ===
    function rtc_mk_cr(
        rtcen  : std_logic;
        almen  : std_logic;
        ticken : std_logic;
        almie  : std_logic;
        tickie : std_logic)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(RTC_CR_RTCEN)  := rtcen;
        v(RTC_CR_ALMEN)  := almen;
        v(RTC_CR_TICKEN) := ticken;
        v(RTC_CR_ALMIE)  := almie;
        v(RTC_CR_TICKIE) := tickie;
        return v;
    end function;

    -- === Counter helpers ===
    function rtc_combined(
        sec : std_logic_vector(31 downto 0);
        sub : std_logic_vector(31 downto 0))
        return unsigned is
    begin
        return unsigned(sec) & unsigned(sub(RTC_SUB_BITS - 1 downto 0));
    end function;

    -- True when two counter values are close
    function rtc_within(
        a     : unsigned;
        b     : unsigned;
        bound : natural) return boolean is
    begin
        if a >= b then
            return (a - b) <= to_unsigned(bound, a'length);
        else
            return (b - a) <= to_unsigned(bound, b'length);
        end if;
    end function;

    -- === Status polls ===
    procedure rtc_wait_sync_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, RTC_SLOT_SR, s);
            if to_X01(s(RTC_SR_SYNC)) = '0' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > RTC_POLL_GUARD;
        end loop;
    end procedure;

    -- Waits for one status flag
    procedure rtc_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, RTC_SLOT_SR, s);
            if to_X01(s(bit_idx)) = exp_val then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > RTC_POLL_GUARD;
        end loop;
    end procedure;

end package body rtc_bfm_pkg;