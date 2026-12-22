-- Hardware mutex bank. Only what every configuration shares is a constant here.
-- Generated from hdl/common/regs/rdl/mutex_bank.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package mutex_bank_regs_pkg is

    constant MUTEX0_WORD              : natural := 0;
    constant MUTEX0_ADDR              : natural := 0;
    constant MUTEX0_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN0_LSB              : natural := 0;

    constant MUTEX1_WORD              : natural := 1;
    constant MUTEX1_ADDR              : natural := 4;
    constant MUTEX1_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN1_LSB              : natural := 0;

    constant MUTEX2_WORD              : natural := 2;
    constant MUTEX2_ADDR              : natural := 8;
    constant MUTEX2_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN2_LSB              : natural := 0;

    constant MUTEX3_WORD              : natural := 3;
    constant MUTEX3_ADDR              : natural := 12;
    constant MUTEX3_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN3_LSB              : natural := 0;

    constant MUTEX4_WORD              : natural := 4;
    constant MUTEX4_ADDR              : natural := 16;
    constant MUTEX4_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN4_LSB              : natural := 0;

    constant MUTEX5_WORD              : natural := 5;
    constant MUTEX5_ADDR              : natural := 20;
    constant MUTEX5_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN5_LSB              : natural := 0;

    constant MUTEX6_WORD              : natural := 6;
    constant MUTEX6_ADDR              : natural := 24;
    constant MUTEX6_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN6_LSB              : natural := 0;

    constant MUTEX7_WORD              : natural := 7;
    constant MUTEX7_ADDR              : natural := 28;
    constant MUTEX7_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN7_LSB              : natural := 0;

    constant MUTEX8_WORD              : natural := 8;
    constant MUTEX8_ADDR              : natural := 32;
    constant MUTEX8_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN8_LSB              : natural := 0;

    constant MUTEX9_WORD              : natural := 9;
    constant MUTEX9_ADDR              : natural := 36;
    constant MUTEX9_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN9_LSB              : natural := 0;

    constant MUTEX10_WORD             : natural := 10;
    constant MUTEX10_ADDR             : natural := 40;
    constant MUTEX10_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN10_LSB             : natural := 0;

    constant MUTEX11_WORD             : natural := 11;
    constant MUTEX11_ADDR             : natural := 44;
    constant MUTEX11_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN11_LSB             : natural := 0;

    constant MUTEX12_WORD             : natural := 12;
    constant MUTEX12_ADDR             : natural := 48;
    constant MUTEX12_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN12_LSB             : natural := 0;

    constant MUTEX13_WORD             : natural := 13;
    constant MUTEX13_ADDR             : natural := 52;
    constant MUTEX13_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN13_LSB             : natural := 0;

    constant MUTEX14_WORD             : natural := 14;
    constant MUTEX14_ADDR             : natural := 56;
    constant MUTEX14_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN14_LSB             : natural := 0;

    constant MUTEX15_WORD             : natural := 15;
    constant MUTEX15_ADDR             : natural := 60;
    constant MUTEX15_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant MTXOWN15_LSB             : natural := 0;

    -- periph_regs tables, as functions of this block's own generics
    function NWORDS (NMUTEX, MW : natural) return natural;
    function RSTVAL (NMUTEX, MW : natural) return word_array;
    function IMPL   (NMUTEX, MW : natural) return word_array;
    function W1C    (NMUTEX, MW : natural) return word_array;
    function WOSET  (NMUTEX, MW : natural) return word_array;
    function WOT    (NMUTEX, MW : natural) return word_array;
    function PULSE  (NMUTEX, MW : natural) return word_array;
    function RCLR   (NMUTEX, MW : natural) return word_array;
    function HWOWN  (NMUTEX, MW : natural) return word_array;

end package mutex_bank_regs_pkg;

package body mutex_bank_regs_pkg is

    -- Bits hi downto lo; zero when the range is empty.
    function bitRun (hi, lo : integer) return word is
        variable r : word := (others => '0');
    begin
        for b in 0 to 31 loop
            if b >= lo and b <= hi then
                r(b) := '1';
            end if;
        end loop;
        return r;
    end function bitRun;

    function NWORDS (NMUTEX, MW : natural) return natural is
    begin
        return NMUTEX;
    end function NWORDS;

    function RSTVAL (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        for k in 0 to NMUTEX - 1 loop
            r(k) := MUTEX0_RESET;
        end loop;
        return r;
    end function RSTVAL;

    function IMPL   (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        for k in 0 to NMUTEX - 1 loop
            r(k) := bitRun(MW, MTXOWN0_LSB);
        end loop;
        return r;
    end function IMPL;

    function W1C    (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        return r;
    end function W1C;

    function WOSET  (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        return r;
    end function WOSET;

    function WOT    (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        return r;
    end function WOT;

    function PULSE  (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        return r;
    end function PULSE;

    function RCLR   (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        return r;
    end function RCLR;

    function HWOWN  (NMUTEX, MW : natural) return word_array is
        variable r : word_array(0 to NWORDS(NMUTEX, MW) - 1) := (others => (others => '0'));
    begin
        for k in 0 to NMUTEX - 1 loop
            r(k) := bitRun(MW, MTXOWN0_LSB);
        end loop;
        return r;
    end function HWOWN;

end package body mutex_bank_regs_pkg;
