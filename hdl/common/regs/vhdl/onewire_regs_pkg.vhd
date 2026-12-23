-- 1-Wire Master.
-- Generated from hdl/common/regs/rdl/onewire.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package onewire_regs_pkg is

    -- === Registers ===
    -- 1-Wire control register
    constant OWxCR_WORD               : natural := 0;
    constant OWxCR_ADDR               : natural := 0;
    constant OWxCR_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWxCR_IMPL               : std_logic_vector(31 downto 0) := "00000000000000000000000000011111";
    constant OWERRIE_MSB              : natural := 4;
    constant OWERRIE_LSB              : natural := 4;
    constant OWERRIE_RESET            : std_logic_vector(0 downto 0) := "0";
    constant OWTCIE_MSB               : natural := 3;
    constant OWTCIE_LSB               : natural := 3;
    constant OWTCIE_RESET             : std_logic_vector(0 downto 0) := "0";
    constant OWSPUEN_MSB              : natural := 2;
    constant OWSPUEN_LSB              : natural := 2;
    constant OWSPUEN_RESET            : std_logic_vector(0 downto 0) := "0";
    constant OWODS_MSB                : natural := 1;
    constant OWODS_LSB                : natural := 1;
    constant OWODS_RESET              : std_logic_vector(0 downto 0) := "0";
    constant OWEN_MSB                 : natural := 0;
    constant OWEN_LSB                 : natural := 0;
    constant OWEN_RESET               : std_logic_vector(0 downto 0) := "0";

    -- 1-Wire command register
    constant OWxCMD_WORD              : natural := 1;
    constant OWxCMD_ADDR              : natural := 4;
    constant OWxCMD_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWxCMD_IMPL              : std_logic_vector(31 downto 0) := "00000000000000000000000100000111";
    constant OWBITVAL_MSB             : natural := 8;
    constant OWBITVAL_LSB             : natural := 8;
    constant OWBITVAL_RESET           : std_logic_vector(0 downto 0) := "0";
    constant OWOP_MSB                 : natural := 2;
    constant OWOP_LSB                 : natural := 0;
    constant OWOP_RESET               : std_logic_vector(2 downto 0) := "000";

    -- Next write byte, the write-byte source, transmitted LSB-first
    constant OWxTX_WORD               : natural := 2;
    constant OWxTX_ADDR               : natural := 8;
    constant OWxTX_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWxTX_IMPL               : std_logic_vector(31 downto 0) := "00000000000000000000000011111111";
    constant OWTX_MSB                 : natural := 7;
    constant OWTX_LSB                 : natural := 0;
    constant OWTX_RESET               : std_logic_vector(7 downto 0) := "00000000";

    -- Last received data
    constant OWxRX_WORD               : natural := 3;
    constant OWxRX_ADDR               : natural := 12;
    constant OWxRX_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWxRX_IMPL               : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWRX_MSB                 : natural := 7;
    constant OWRX_LSB                 : natural := 0;
    constant OWRX_RESET               : std_logic_vector(7 downto 0) := "00000000";

    -- Time-base divisor
    constant OWxDIV_WORD              : natural := 4;
    constant OWxDIV_ADDR              : natural := 16;
    constant OWxDIV_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWxDIV_IMPL              : std_logic_vector(31 downto 0) := "00000000000000001111111111111111";
    constant OWDIV_MSB                : natural := 15;
    constant OWDIV_LSB                : natural := 0;
    constant OWDIV_RESET              : std_logic_vector(15 downto 0) := "0000000000000000";

    -- 1-Wire status register
    constant OWxSR_WORD               : natural := 5;
    constant OWxSR_ADDR               : natural := 20;
    constant OWxSR_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWxSR_IMPL               : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWSHORT_MSB              : natural := 4;
    constant OWSHORT_LSB              : natural := 4;
    constant OWSHORT_RESET            : std_logic_vector(0 downto 0) := "0";
    constant OWNOPRES_MSB             : natural := 3;
    constant OWNOPRES_LSB             : natural := 3;
    constant OWNOPRES_RESET           : std_logic_vector(0 downto 0) := "0";
    constant OWPRES_MSB               : natural := 2;
    constant OWPRES_LSB               : natural := 2;
    constant OWPRES_RESET             : std_logic_vector(0 downto 0) := "0";
    constant OWTCIF_MSB               : natural := 1;
    constant OWTCIF_LSB               : natural := 1;
    constant OWTCIF_RESET             : std_logic_vector(0 downto 0) := "0";
    constant OWBUSY_MSB               : natural := 0;
    constant OWBUSY_LSB               : natural := 0;
    constant OWBUSY_RESET             : std_logic_vector(0 downto 0) := "0";

    -- Reserved for the strong-pullup / parasite-power stage
    constant OWxSPU_WORD              : natural := 6;
    constant OWxSPU_ADDR              : natural := 24;
    constant OWxSPU_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant OWxSPU_IMPL              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- === Decoded names ===
    -- Word offsets under the names OneWire.vhd decodes
    constant SLOT_CR                  : natural := 0;
    constant SLOT_CMD                 : natural := 1;
    constant SLOT_TX                  : natural := 2;
    constant SLOT_RX                  : natural := 3;
    constant SLOT_DIV                 : natural := 4;
    constant SLOT_SR                  : natural := 5;
    constant SLOT_SPU                 : natural := 6;

    -- === Register tables ===
    -- periph_regs tables, one row per word; a _reserved_ row has no register
    constant NWORDS                   : natural := 7;
    subtype  reg_arr_t is word_array(0 to NWORDS-1);

    -- Reset values
    constant RSTVAL   : reg_arr_t := (
        x"00000000",  -- OWxCR
        x"00000000",  -- OWxCMD
        x"00000000",  -- OWxTX
        x"00000000",  -- OWxRX
        x"00000000",  -- OWxDIV
        x"00000000",  -- OWxSR
        x"00000000"   -- OWxSPU
    );

    -- Bits that software writes and a flop holds
    constant IMPL     : reg_arr_t := (
        x"0000001F",  -- OWxCR
        x"00000107",  -- OWxCMD
        x"000000FF",  -- OWxTX
        x"00000000",  -- OWxRX
        x"0000FFFF",  -- OWxDIV
        x"00000000",  -- OWxSR
        x"00000000"   -- OWxSPU
    );

    -- Bits with a side effect when written or read
    constant W1C      : reg_arr_t := (
        OWxSR_WORD => x"0000001A",
        others     => (others => '0')
    );
    constant WOSET    : reg_arr_t := (others => (others => '0'));
    constant WOT      : reg_arr_t := (others => (others => '0'));
    constant PULSE    : reg_arr_t := (others => (others => '0'));
    constant RCLR     : reg_arr_t := (others => (others => '0'));

    -- Bits that hardware drives
    constant HWOWN    : reg_arr_t := (
        OWxRX_WORD => x"000000FF",
        OWxSR_WORD => x"0000001F",
        others     => (others => '0')
    );

end package onewire_regs_pkg;
