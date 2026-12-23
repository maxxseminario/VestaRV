-- Ring-oscillator entropy source and harvest engine.
-- Generated from hdl/common/regs/rdl/trng.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package trng_regs_pkg is

    -- === Registers ===
    -- TRNG control register
    constant TRNGxCR_WORD             : natural := 0;
    constant TRNGxCR_ADDR             : natural := 0;
    constant TRNGxCR_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant TRNGxCR_IMPL             : std_logic_vector(31 downto 0) := "00000000000000000000111111110111";
    constant TRNGDECIM_MSB            : natural := 11;
    constant TRNGDECIM_LSB            : natural := 8;
    constant TRNGDECIM_RESET          : std_logic_vector(3 downto 0) := "0000";
    constant TRNGROSEL_MSB            : natural := 7;
    constant TRNGROSEL_LSB            : natural := 4;
    constant TRNGROSEL_RESET          : std_logic_vector(3 downto 0) := "0000";
    constant TRNGALMIE_MSB            : natural := 2;
    constant TRNGALMIE_LSB            : natural := 2;
    constant TRNGALMIE_RESET          : std_logic_vector(0 downto 0) := "0";
    constant TRNGDRDYIE_MSB           : natural := 1;
    constant TRNGDRDYIE_LSB           : natural := 1;
    constant TRNGDRDYIE_RESET         : std_logic_vector(0 downto 0) := "0";
    constant TRNGEN_MSB               : natural := 0;
    constant TRNGEN_LSB               : natural := 0;
    constant TRNGEN_RESET             : std_logic_vector(0 downto 0) := "0";

    -- TRNG status register
    constant TRNGxSR_WORD             : natural := 1;
    constant TRNGxSR_ADDR             : natural := 4;
    constant TRNGxSR_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant TRNGxSR_IMPL             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant TRNGRUN_MSB              : natural := 2;
    constant TRNGRUN_LSB              : natural := 2;
    constant TRNGRUN_RESET            : std_logic_vector(0 downto 0) := "0";
    constant TRNGALMF_MSB             : natural := 1;
    constant TRNGALMF_LSB             : natural := 1;
    constant TRNGALMF_RESET           : std_logic_vector(0 downto 0) := "0";
    constant TRNGDRDY_MSB             : natural := 0;
    constant TRNGDRDY_LSB             : natural := 0;
    constant TRNGDRDY_RESET           : std_logic_vector(0 downto 0) := "0";

    -- Entropy data register
    constant TRNGxDR_WORD             : natural := 2;
    constant TRNGxDR_ADDR             : natural := 8;
    constant TRNGxDR_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant TRNGxDR_IMPL             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant TRNGDR_MSB               : natural := 31;
    constant TRNGDR_LSB               : natural := 0;
    constant TRNGDR_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- Health-test control/diagnostic register
    constant TRNGxHT_WORD             : natural := 3;
    constant TRNGxHT_ADDR             : natural := 12;
    constant TRNGxHT_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant TRNGxHT_IMPL             : std_logic_vector(31 downto 0) := "00000000000000000000000011111111";
    constant TRNGRUNLEN_MSB           : natural := 21;
    constant TRNGRUNLEN_LSB           : natural := 16;
    constant TRNGRUNLEN_RESET         : std_logic_vector(5 downto 0) := "000000";
    constant TRNGRCTC_MSB             : natural := 7;
    constant TRNGRCTC_LSB             : natural := 0;
    constant TRNGRCTC_RESET           : std_logic_vector(7 downto 0) := "00000000";

    -- === Decoded names ===
    -- Word offsets under the names TRNG.vhd decodes
    constant SLOT_CR                  : natural := 0;
    constant SLOT_SR                  : natural := 1;
    constant SLOT_DR                  : natural := 2;
    constant SLOT_HT                  : natural := 3;

    -- === Register tables ===
    -- periph_regs tables, one row per word; a _reserved_ row has no register
    constant NWORDS                   : natural := 4;
    subtype  reg_arr_t is word_array(0 to NWORDS-1);

    -- Reset values
    constant RSTVAL   : reg_arr_t := (
        x"00000000",  -- TRNGxCR
        x"00000000",  -- TRNGxSR
        x"00000000",  -- TRNGxDR
        x"00000000"   -- TRNGxHT
    );

    -- Bits that software writes and a flop holds
    constant IMPL     : reg_arr_t := (
        x"00000FF7",  -- TRNGxCR
        x"00000000",  -- TRNGxSR
        x"00000000",  -- TRNGxDR
        x"000000FF"   -- TRNGxHT
    );

    -- Bits with a side effect when written or read
    constant W1C      : reg_arr_t := (
        TRNGxSR_WORD => x"00000002",
        others       => (others => '0')
    );
    constant WOSET    : reg_arr_t := (others => (others => '0'));
    constant WOT      : reg_arr_t := (others => (others => '0'));
    constant PULSE    : reg_arr_t := (others => (others => '0'));
    constant RCLR     : reg_arr_t := (
        TRNGxDR_WORD => x"FFFFFFFF",
        others       => (others => '0')
    );

    -- Bits that hardware drives
    constant HWOWN    : reg_arr_t := (
        TRNGxSR_WORD => x"00000007",
        TRNGxDR_WORD => x"FFFFFFFF",
        TRNGxHT_WORD => x"003F0000",
        others       => (others => '0')
    );

end package trng_regs_pkg;
