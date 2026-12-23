-- Fixed-point multilayer perceptron.
-- Generated from hdl/common/regs/rdl/npu.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package npu_regs_pkg is

    -- === Registers ===
    -- NPU control register
    constant NPUCR_WORD               : natural := 0;
    constant NPUCR_ADDR               : natural := 0;
    constant NPUCR_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUCR_IMPL               : std_logic_vector(31 downto 0) := "00001111111111111111111111111111";
    constant NPUXPK_MSB               : natural := 27;
    constant NPUXPK_LSB               : natural := 27;
    constant NPUXPK_RESET             : std_logic_vector(0 downto 0) := "0";
    constant NPUWPK_MSB               : natural := 26;
    constant NPUWPK_LSB               : natural := 26;
    constant NPUWPK_RESET             : std_logic_vector(0 downto 0) := "0";
    constant NPUACTF_MSB              : natural := 25;
    constant NPUACTF_LSB              : natural := 23;
    constant NPUACTF_RESET            : std_logic_vector(2 downto 0) := "000";
    constant NPUMODE_MSB              : natural := 22;
    constant NPUMODE_LSB              : natural := 20;
    constant NPUMODE_RESET            : std_logic_vector(2 downto 0) := "000";
    constant NPUTDIE_MSB              : natural := 19;
    constant NPUTDIE_LSB              : natural := 19;
    constant NPUTDIE_RESET            : std_logic_vector(0 downto 0) := "0";
    constant NPUBEN_MSB               : natural := 18;
    constant NPUBEN_LSB               : natural := 18;
    constant NPUBEN_RESET             : std_logic_vector(0 downto 0) := "0";
    constant NPUAEN_MSB               : natural := 17;
    constant NPUAEN_LSB               : natural := 17;
    constant NPUAEN_RESET             : std_logic_vector(0 downto 0) := "0";
    constant NPUTHINK_MSB             : natural := 16;
    constant NPUTHINK_LSB             : natural := 16;
    constant NPUTHINK_RESET           : std_logic_vector(0 downto 0) := "0";
    constant NPUNI_MSB                : natural := 15;
    constant NPUNI_LSB                : natural := 8;
    constant NPUNI_RESET              : std_logic_vector(7 downto 0) := "00000000";
    constant NPUNN_MSB                : natural := 7;
    constant NPUNN_LSB                : natural := 0;
    constant NPUNN_RESET              : std_logic_vector(7 downto 0) := "00000000";

    -- Input vector start word index within the shared NPU staging RAM
    constant NPUIVSAR_WORD            : natural := 1;
    constant NPUIVSAR_ADDR            : natural := 4;
    constant NPUIVSAR_RESET           : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUIVSAR_IMPL            : std_logic_vector(31 downto 0) := "00000000000000000000111111111111";
    constant NPUIVSAR_MSB             : natural := 11;
    constant NPUIVSAR_LSB             : natural := 0;

    -- Synaptic weight matrix start word index within the shared NPU staging RAM
    constant NPUWVSAR_WORD            : natural := 2;
    constant NPUWVSAR_ADDR            : natural := 8;
    constant NPUWVSAR_RESET           : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUWVSAR_IMPL            : std_logic_vector(31 downto 0) := "00000000000000000000111111111111";
    constant NPUWVSAR_MSB             : natural := 11;
    constant NPUWVSAR_LSB             : natural := 0;

    -- Output vector start word index within the shared NPU staging RAM
    constant NPUOVSAR_WORD            : natural := 3;
    constant NPUOVSAR_ADDR            : natural := 12;
    constant NPUOVSAR_RESET           : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUOVSAR_IMPL            : std_logic_vector(31 downto 0) := "00000000000000000000111111111111";
    constant NPUOVSAR_MSB             : natural := 11;
    constant NPUOVSAR_LSB             : natural := 0;

    -- NPU status register
    constant NPUSR_WORD               : natural := 4;
    constant NPUSR_ADDR               : natural := 16;
    constant NPUSR_RESET              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUSR_IMPL               : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUTHINKDONE_MSB         : natural := 0;
    constant NPUTHINKDONE_LSB         : natural := 0;
    constant NPUTHINKDONE_RESET       : std_logic_vector(0 downto 0) := "0";

    -- NPU mode configuration word 1
    constant NPUCFG1_WORD             : natural := 5;
    constant NPUCFG1_ADDR             : natural := 20;
    constant NPUCFG1_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUCFG1_IMPL             : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant NPUCFG1_MSB              : natural := 31;
    constant NPUCFG1_LSB              : natural := 0;

    -- NPU mode configuration word 2
    constant NPUCFG2_WORD             : natural := 6;
    constant NPUCFG2_ADDR             : natural := 24;
    constant NPUCFG2_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant NPUCFG2_IMPL             : std_logic_vector(31 downto 0) := "00000000000000001111111111111111";
    constant NPUCFG2_MSB              : natural := 15;
    constant NPUCFG2_LSB              : natural := 0;

    -- === Decoded names ===
    -- Word offsets under the names NPU.vhd decodes
    constant MmrAddrNPUCR             : natural := 0;
    constant MmrAddrNPUIVSAR          : natural := 1;
    constant MmrAddrNPUWVSAR          : natural := 2;
    constant MmrAddrNPUOVSAR          : natural := 3;
    constant MmrAddrNPUSR             : natural := 4;
    constant MmrAddrNPUCFG1           : natural := 5;
    constant MmrAddrNPUCFG2           : natural := 6;

    -- === Register tables ===
    -- periph_regs tables, one row per word; a _reserved_ row has no register
    constant NWORDS                   : natural := 7;
    subtype  reg_arr_t is word_array(0 to NWORDS-1);

    -- Reset values
    constant RSTVAL   : reg_arr_t := (
        x"00000000",  -- NPUCR
        x"00000000",  -- NPUIVSAR
        x"00000000",  -- NPUWVSAR
        x"00000000",  -- NPUOVSAR
        x"00000000",  -- NPUSR
        x"00000000",  -- NPUCFG1
        x"00000000"   -- NPUCFG2
    );

    -- Bits that software writes and a flop holds
    constant IMPL     : reg_arr_t := (
        x"0FFFFFFF",  -- NPUCR
        x"00000FFF",  -- NPUIVSAR
        x"00000FFF",  -- NPUWVSAR
        x"00000FFF",  -- NPUOVSAR
        x"00000000",  -- NPUSR
        x"FFFFFFFF",  -- NPUCFG1
        x"0000FFFF"   -- NPUCFG2
    );

    -- Bits with a side effect when written or read
    constant W1C      : reg_arr_t := (
        NPUSR_WORD => x"00000001",
        others     => (others => '0')
    );
    constant WOSET    : reg_arr_t := (others => (others => '0'));
    constant WOT      : reg_arr_t := (others => (others => '0'));
    constant PULSE    : reg_arr_t := (others => (others => '0'));
    constant RCLR     : reg_arr_t := (others => (others => '0'));

    -- Bits that hardware drives
    constant HWOWN    : reg_arr_t := (
        NPUCR_WORD => x"00010000",
        NPUSR_WORD => x"00000001",
        others     => (others => '0')
    );

end package npu_regs_pkg;
