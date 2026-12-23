-- Power controller for the switchable hart-tile power domains. Only what every configuration shares is a constant here.
-- Generated from hdl/common/regs/rdl/pwr_ctrl.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package pwr_ctrl_regs_pkg is

    -- === Registers ===
    -- Power gate control
    constant PWRCR_WORD               : natural := 0;
    constant PWRCR_ADDR               : natural := 0;
    constant PWRCR_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PWRH0_MSB                : natural := 0;
    constant PWRH0_LSB                : natural := 0;
    constant PWRH0_RESET              : std_logic_vector(0 downto 0) := "0";

    constant PWRST0_MSB               : natural := 3;
    constant PWRST0_LSB               : natural := 0;
    constant PWRST0_RESET             : std_logic_vector(3 downto 0) := "0000";

    -- Boot gate and wake source control
    constant PWRWAKE_WORD             : natural := 5;
    constant PWRWAKE_ADDR             : natural := 20;
    constant PWRWAKE_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PWRWAKE_IMPL             : std_logic_vector(31 downto 0) := "00000000000000000000000000011111";
    constant PWREHOLD_MSB             : natural := 4;
    constant PWREHOLD_LSB             : natural := 4;
    constant PWREHOLD_RESET           : std_logic_vector(0 downto 0) := "0";
    constant PWSWRLS_MSB              : natural := 3;
    constant PWSWRLS_LSB              : natural := 3;
    constant PWSWRLS_RESET            : std_logic_vector(0 downto 0) := "0";
    constant PWRLSFIELD_MSB           : natural := 2;
    constant PWRLSFIELD_LSB           : natural := 2;
    constant PWRLSFIELD_RESET         : std_logic_vector(0 downto 0) := "0";
    constant PWRLSPGOOD_MSB           : natural := 1;
    constant PWRLSPGOOD_LSB           : natural := 1;
    constant PWRLSPGOOD_RESET         : std_logic_vector(0 downto 0) := "0";
    constant PWGATEEN_MSB             : natural := 0;
    constant PWGATEEN_LSB             : natural := 0;
    constant PWGATEEN_RESET           : std_logic_vector(0 downto 0) := "0";

    -- Boot gate and wake source status, read only
    constant PWRSTS_WORD              : natural := 6;
    constant PWRSTS_ADDR              : natural := 24;
    constant PWRSTS_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PWRSTS_IMPL              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant PWRRLSLATCH_MSB          : natural := 5;
    constant PWRRLSLATCH_LSB          : natural := 5;
    constant PWRRLSLATCH_RESET        : std_logic_vector(0 downto 0) := "0";
    constant PWBOOTHOLD_MSB           : natural := 4;
    constant PWBOOTHOLD_LSB           : natural := 4;
    constant PWBOOTHOLD_RESET         : std_logic_vector(0 downto 0) := "0";
    constant PWSTRAPVLD_MSB           : natural := 3;
    constant PWSTRAPVLD_LSB           : natural := 3;
    constant PWSTRAPVLD_RESET         : std_logic_vector(0 downto 0) := "0";
    constant PWSTRAP_MSB              : natural := 2;
    constant PWSTRAP_LSB              : natural := 2;
    constant PWSTRAP_RESET            : std_logic_vector(0 downto 0) := "0";
    constant PWFIELDLIV_MSB           : natural := 1;
    constant PWFIELDLIV_LSB           : natural := 1;
    constant PWFIELDLIV_RESET         : std_logic_vector(0 downto 0) := "0";
    constant PWPGOODLIV_MSB           : natural := 0;
    constant PWPGOODLIV_LSB           : natural := 0;
    constant PWPGOODLIV_RESET         : std_logic_vector(0 downto 0) := "0";

    -- Event-fabric task-wake mask, one bit per gateable tile hart
    constant TASKWKM_WORD             : natural := 7;
    constant TASKWKM_ADDR             : natural := 28;
    constant TASKWKM_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- === Decoded names ===
    -- Word offsets under the names pwr_ctrl.vhd decodes
    constant W_PWRWAKE                : natural := 5;
    constant W_PWRSTS                 : natural := 6;
    constant W_TASKWKM                : natural := 7;

    -- === Register tables ===
    -- periph_regs tables, as functions of this block's own generics
    function NWORDS (NHARTS : natural) return natural;
    function RSTVAL (NHARTS : natural) return word_array;
    function IMPL   (NHARTS : natural) return word_array;
    function W1C    (NHARTS : natural) return word_array;
    function WOSET  (NHARTS : natural) return word_array;
    function WOT    (NHARTS : natural) return word_array;
    function PULSE  (NHARTS : natural) return word_array;
    function RCLR   (NHARTS : natural) return word_array;
    function HWOWN  (NHARTS : natural) return word_array;

end package pwr_ctrl_regs_pkg;

package body pwr_ctrl_regs_pkg is

    -- Number of words
    function NWORDS (NHARTS : natural) return natural is
    begin
        return 8;
    end function NWORDS;

    -- Reset values
    function RSTVAL (NHARTS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NHARTS) - 1) := (others => (others => '0'));
    begin
        r(0) := PWRCR_RESET;
        r(PWRWAKE_WORD) := PWRWAKE_RESET;
        r(PWRSTS_WORD) := PWRSTS_RESET;
        r(TASKWKM_WORD) := TASKWKM_RESET;
        return r;
    end function RSTVAL;

    -- Bits that software writes and a flop holds
    function IMPL   (NHARTS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NHARTS) - 1) := (others => (others => '0'));
    begin
        r(0) := bit_run(NHARTS-1, 1);
        r(PWRWAKE_WORD) := PWRWAKE_IMPL;
        r(PWRSTS_WORD) := PWRSTS_IMPL;
        r(TASKWKM_WORD) := bit_run(NHARTS-1, 1);
        return r;
    end function IMPL;

    -- Bits with a side effect when written or read
    function W1C    (NHARTS : natural) return word_array is begin return zero_table(NWORDS(NHARTS)); end function;
    function WOSET  (NHARTS : natural) return word_array is begin return zero_table(NWORDS(NHARTS)); end function;
    function WOT    (NHARTS : natural) return word_array is begin return zero_table(NWORDS(NHARTS)); end function;
    function PULSE  (NHARTS : natural) return word_array is begin return zero_table(NWORDS(NHARTS)); end function;
    function RCLR   (NHARTS : natural) return word_array is begin return zero_table(NWORDS(NHARTS)); end function;

    -- Bits that hardware drives
    function HWOWN  (NHARTS : natural) return word_array is
        variable r : word_array(0 to NWORDS(NHARTS) - 1) := (others => (others => '0'));
    begin
        r(0) := bit_run(NHARTS-1, 1) or bit_run(PWRH0_MSB, PWRH0_LSB);
        for k in 0 to (NHARTS + 7) / 8 - 1 loop
            r(1 + k) := bit_run(4*(NHARTS - 8*k) - 1, 0);
        end loop;
        r(PWRSTS_WORD) := bit_run(PWRRLSLATCH_MSB, PWPGOODLIV_LSB);
        return r;
    end function HWOWN;

end package body pwr_ctrl_regs_pkg;
