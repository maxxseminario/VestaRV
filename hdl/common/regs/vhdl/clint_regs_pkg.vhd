-- Core-local interruptor for the five harts. Only what every configuration shares is a constant here.
-- Generated from hdl/common/regs/rdl/clint.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package clint_regs_pkg is

    -- === Registers ===
    -- Hart 0 software interrupt register
    constant MSIP0_WORD               : natural := 0;
    constant MSIP0_ADDR               : natural := 0;
    constant MSIP0_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MSIP0_IMPL               : std_logic_vector(31 downto 0) := "00000000000000000000000000000001";
    constant CLINTMSIPH0_MSB          : natural := 0;
    constant CLINTMSIPH0_LSB          : natural := 0;
    constant CLINTMSIPH0_RESET        : std_logic_vector(0 downto 0) := "0";

    -- Machine time counter, lower 32 bits
    constant MTIMEL_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTIMEL_IMPL              : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant CLINTMTIMEL_MSB          : natural := 31;
    constant CLINTMTIMEL_LSB          : natural := 0;
    constant CLINTMTIMEL_RESET        : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- Machine time counter, upper 32 bits
    constant MTIMEH_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTIMEH_IMPL              : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant CLINTMTIMEH_MSB          : natural := 31;
    constant CLINTMTIMEH_LSB          : natural := 0;
    constant CLINTMTIMEH_RESET        : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- Hart 0 timer compare register, lower 32 bits
    constant MTIMECMP0L_RESET         : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant MTIMECMP0L_IMPL          : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant CLINTMTIMECMP0L_MSB      : natural := 31;
    constant CLINTMTIMECMP0L_LSB      : natural := 0;
    constant CLINTMTIMECMP0L_RESET    : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";

    -- Hart 0 timer compare register, upper 32 bits
    constant MTIMECMP0H_RESET         : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant MTIMECMP0H_IMPL          : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant CLINTMTIMECMP0H_MSB      : natural := 31;
    constant CLINTMTIMECMP0H_LSB      : natural := 0;
    constant CLINTMTIMECMP0H_RESET    : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";

    -- === Register tables ===
    -- periph_regs tables, as functions of this block's own generics
    function NWORDS (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return natural;
    function RSTVAL (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;
    function IMPL (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;
    function W1C (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;
    function WOSET (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;
    function WOT (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;
    function PULSE (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;
    function RCLR (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;
    function HWOWN (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array;

end package clint_regs_pkg;

package body clint_regs_pkg is

    -- Number of words
    function NWORDS (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return natural is
    begin
        return CMP_W + 2*NHARTS;
    end function NWORDS;

    -- Reset values
    function RSTVAL (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
        variable r : word_array(0 to NWORDS(NHARTS, MTIME_W, CMP_W) - 1) := (others => (others => '0'));
    begin
        for k in 0 to NHARTS - 1 loop
            r(k) := MSIP0_RESET;
        end loop;
        r(MTIME_W) := MTIMEL_RESET;
        r(MTIME_W + 1) := MTIMEH_RESET;
        for k in 0 to NHARTS - 1 loop
            r(CMP_W + 2*k) := MTIMECMP0L_RESET;
            r(CMP_W + 2*k + 1) := MTIMECMP0H_RESET;
        end loop;
        return r;
    end function RSTVAL;

    -- Bits that software writes and a flop holds
    function IMPL (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
        variable r : word_array(0 to NWORDS(NHARTS, MTIME_W, CMP_W) - 1) := (others => (others => '0'));
    begin
        for k in 0 to NHARTS - 1 loop
            r(k) := MSIP0_IMPL;
        end loop;
        r(MTIME_W) := MTIMEL_IMPL;
        r(MTIME_W + 1) := MTIMEH_IMPL;
        for k in 0 to NHARTS - 1 loop
            r(CMP_W + 2*k) := MTIMECMP0L_IMPL;
            r(CMP_W + 2*k + 1) := MTIMECMP0H_IMPL;
        end loop;
        return r;
    end function IMPL;

    -- Bits with a side effect when written or read
    function W1C (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
    begin return zero_table(NWORDS(NHARTS, MTIME_W, CMP_W)); end function;
    function WOSET (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
    begin return zero_table(NWORDS(NHARTS, MTIME_W, CMP_W)); end function;
    function WOT (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
    begin return zero_table(NWORDS(NHARTS, MTIME_W, CMP_W)); end function;
    function PULSE (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
    begin return zero_table(NWORDS(NHARTS, MTIME_W, CMP_W)); end function;
    function RCLR (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
    begin return zero_table(NWORDS(NHARTS, MTIME_W, CMP_W)); end function;

    -- Bits that hardware drives
    function HWOWN (
        NHARTS  : natural;
        MTIME_W : natural;
        CMP_W   : natural) return word_array is
        variable r : word_array(0 to NWORDS(NHARTS, MTIME_W, CMP_W) - 1) := (others => (others => '0'));
    begin
        r(MTIME_W) := MTIMEL_IMPL;
        r(MTIME_W + 1) := MTIMEH_IMPL;
        return r;
    end function HWOWN;

end package body clint_regs_pkg;
