-- Pin multiplexer for the spare digital pads. Only what every configuration shares is a constant here.
-- Generated from hdl/common/regs/rdl/pinmux.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package pinmux_regs_pkg is

    constant PMXCAP_WORD              : natural := 0;
    constant PMXCAP_ADDR              : natural := 0;
    constant PMXCAP_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PMXCAP_IMPL              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PMXREV_MSB               : natural := 15;
    constant PMXREV_LSB               : natural := 12;
    constant PMXREV_RESET             : std_logic_vector(3 downto 0) := "0000";
    constant PMXMENU_MSB              : natural := 11;
    constant PMXMENU_LSB              : natural := 8;
    constant PMXMENU_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXNPADS_MSB             : natural := 7;
    constant PMXNPADS_LSB             : natural := 0;
    constant PMXNPADS_RESET           : std_logic_vector(7 downto 0) := "00000000";

    constant PMXIN0_WORD              : natural := 1;
    constant PMXIN0_ADDR              : natural := 4;
    constant PMXIN0_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PMXIN0_IMPL              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PMXPIN0_MSB              : natural := 31;
    constant PMXPIN0_LSB              : natural := 0;
    constant PMXPIN0_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    constant PMXCFG0_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PMXCFG0_IMPL             : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant PMXSEL7_MSB              : natural := 31;
    constant PMXSEL7_LSB              : natural := 28;
    constant PMXSEL7_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXSEL6_MSB              : natural := 27;
    constant PMXSEL6_LSB              : natural := 24;
    constant PMXSEL6_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXSEL5_MSB              : natural := 23;
    constant PMXSEL5_LSB              : natural := 20;
    constant PMXSEL5_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXSEL4_MSB              : natural := 19;
    constant PMXSEL4_LSB              : natural := 16;
    constant PMXSEL4_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXSEL3_MSB              : natural := 15;
    constant PMXSEL3_LSB              : natural := 12;
    constant PMXSEL3_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXSEL2_MSB              : natural := 11;
    constant PMXSEL2_LSB              : natural := 8;
    constant PMXSEL2_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXSEL1_MSB              : natural := 7;
    constant PMXSEL1_LSB              : natural := 4;
    constant PMXSEL1_RESET            : std_logic_vector(3 downto 0) := "0000";
    constant PMXSEL0_MSB              : natural := 3;
    constant PMXSEL0_LSB              : natural := 0;
    constant PMXSEL0_RESET            : std_logic_vector(3 downto 0) := "0000";

    -- Word offsets under the names PINMUX.vhd decodes
    constant W_PMXCAP                 : natural := 0;

    -- periph_regs tables, as functions of this block's own generics
    function NWORDS (NPADS : natural) return natural;
    function RSTVAL (NPADS : natural) return word_array;
    function IMPL   (NPADS : natural) return word_array;
    function W1C    (NPADS : natural) return word_array;
    function WOSET  (NPADS : natural) return word_array;
    function WOT    (NPADS : natural) return word_array;
    function PULSE  (NPADS : natural) return word_array;
    function RCLR   (NPADS : natural) return word_array;
    function HWOWN  (NPADS : natural) return word_array;

end package pinmux_regs_pkg;

package body pinmux_regs_pkg is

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

    function NWORDS (NPADS : natural) return natural is
    begin
        return 1 + (NPADS + 31) / 32 + (NPADS + 7) / 8;
    end function NWORDS;

    function RSTVAL (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        r(0) := PMXCAP_RESET;
        for k in 0 to (NPADS + 31) / 32 - 1 loop
            r(1 + k) := PMXIN0_RESET;
        end loop;
        for k in 0 to (NPADS + 7) / 8 - 1 loop
            r(1 + (NPADS + 31) / 32 + k) := PMXCFG0_RESET;
        end loop;
        return r;
    end function RSTVAL;

    function IMPL   (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        r(0) := PMXCAP_IMPL;
        for k in 0 to (NPADS + 31) / 32 - 1 loop
            r(1 + k) := PMXIN0_IMPL;
        end loop;
        for k in 0 to (NPADS + 7) / 8 - 1 loop
            r(1 + (NPADS + 31) / 32 + k) := PMXCFG0_IMPL;
        end loop;
        return r;
    end function IMPL;

    function W1C    (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        return r;
    end function W1C;

    function WOSET  (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        return r;
    end function WOSET;

    function WOT    (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        return r;
    end function WOT;

    function PULSE  (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        return r;
    end function PULSE;

    function RCLR   (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        return r;
    end function RCLR;

    function HWOWN  (NPADS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NPADS) - 1) := (others => (others => '0'));
    begin
        r(0) := bitRun(PMXREV_MSB, PMXNPADS_LSB);
        for k in 0 to (NPADS + 31) / 32 - 1 loop
            r(1 + k) := bitRun(PMXPIN0_MSB, PMXPIN0_LSB);
        end loop;
        return r;
    end function HWOWN;

end package body pinmux_regs_pkg;
