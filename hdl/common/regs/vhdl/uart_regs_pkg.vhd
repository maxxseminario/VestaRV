-- Full-duplex Universal Asynchronous Receiver/Transmitter with hardware parity support.
-- Generated from hdl/common/regs/rdl/uart.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package uart_regs_pkg is

    -- === Registers ===
    -- UART control register
    constant UARTxCR_WORD             : natural := 0;
    constant UARTxCR_ADDR             : natural := 0;
    constant UARTxCR_RESET            : std_logic_vector(7 downto 0) := "00000000";
    constant UARTxCR_IMPL             : std_logic_vector(7 downto 0) := "00111111";
    constant UEN_MSB                  : natural := 5;
    constant UEN_LSB                  : natural := 5;
    constant UEN_RESET                : std_logic_vector(0 downto 0) := "0";
    constant UPEN_MSB                 : natural := 4;
    constant UPEN_LSB                 : natural := 4;
    constant UPEN_RESET               : std_logic_vector(0 downto 0) := "0";
    constant PSEL_MSB                 : natural := 3;
    constant PSEL_LSB                 : natural := 3;
    constant PSEL_RESET               : std_logic_vector(0 downto 0) := "0";
    constant CIE_MSB                  : natural := 2;
    constant CIE_LSB                  : natural := 2;
    constant CIE_RESET                : std_logic_vector(0 downto 0) := "0";
    constant TEIE_MSB                 : natural := 1;
    constant TEIE_LSB                 : natural := 1;
    constant TEIE_RESET               : std_logic_vector(0 downto 0) := "0";
    constant TCIE_MSB                 : natural := 0;
    constant TCIE_LSB                 : natural := 0;
    constant TCIE_RESET               : std_logic_vector(0 downto 0) := "0";

    -- UART status register
    constant UARTxSR_WORD             : natural := 1;
    constant UARTxSR_ADDR             : natural := 4;
    constant UARTxSR_RESET            : std_logic_vector(7 downto 0) := "00000000";
    constant UARTxSR_IMPL             : std_logic_vector(7 downto 0) := "00000000";
    constant RXBF_MSB                 : natural := 7;
    constant RXBF_LSB                 : natural := 7;
    constant RXBF_RESET               : std_logic_vector(0 downto 0) := "0";
    constant TXBF_MSB                 : natural := 6;
    constant TXBF_LSB                 : natural := 6;
    constant TXBF_RESET               : std_logic_vector(0 downto 0) := "0";
    constant FEF_MSB                  : natural := 5;
    constant FEF_LSB                  : natural := 5;
    constant FEF_RESET                : std_logic_vector(0 downto 0) := "0";
    constant PEF_MSB                  : natural := 4;
    constant PEF_LSB                  : natural := 4;
    constant PEF_RESET                : std_logic_vector(0 downto 0) := "0";
    constant OVF_MSB                  : natural := 3;
    constant OVF_LSB                  : natural := 3;
    constant OVF_RESET                : std_logic_vector(0 downto 0) := "0";
    constant RCIF_MSB                 : natural := 2;
    constant RCIF_LSB                 : natural := 2;
    constant RCIF_RESET               : std_logic_vector(0 downto 0) := "0";
    constant TEIF_MSB                 : natural := 1;
    constant TEIF_LSB                 : natural := 1;
    constant TEIF_RESET               : std_logic_vector(0 downto 0) := "0";
    constant TCIF_MSB                 : natural := 0;
    constant TCIF_LSB                 : natural := 0;
    constant TCIF_RESET               : std_logic_vector(0 downto 0) := "0";

    -- UART baud rate register
    constant UARTxBR_WORD             : natural := 2;
    constant UARTxBR_ADDR             : natural := 8;
    constant UARTxBR_RESET            : std_logic_vector(15 downto 0) := "0000000000000000";
    constant UARTxBR_IMPL             : std_logic_vector(15 downto 0) := "0000111111111111";
    constant BR_MSB                   : natural := 11;
    constant BR_LSB                   : natural := 0;
    constant BR_RESET                 : std_logic_vector(11 downto 0) := "000000000000";

    -- UART receive buffer register
    constant UARTxRX_WORD             : natural := 3;
    constant UARTxRX_ADDR             : natural := 12;
    constant UARTxRX_RESET            : std_logic_vector(7 downto 0) := "00000000";
    constant UARTxRX_IMPL             : std_logic_vector(7 downto 0) := "00000000";
    constant RX_MSB                   : natural := 7;
    constant RX_LSB                   : natural := 0;
    constant RX_RESET                 : std_logic_vector(7 downto 0) := "00000000";

    -- UART transmit buffer register
    constant UARTxTX_WORD             : natural := 4;
    constant UARTxTX_ADDR             : natural := 16;
    constant UARTxTX_RESET            : std_logic_vector(7 downto 0) := "00000000";
    constant UARTxTX_IMPL             : std_logic_vector(7 downto 0) := "11111111";
    constant TX_MSB                   : natural := 7;
    constant TX_LSB                   : natural := 0;
    constant TX_RESET                 : std_logic_vector(7 downto 0) := "00000000";

    -- === Decoded names ===
    -- Word offsets under the names UART.vhd decodes
    constant RegSlotUARTxCR           : natural := 0;
    constant RegSlotUARTxSR           : natural := 1;
    constant RegSlotUARTxBR           : natural := 2;
    constant RegSlotUARTxRX           : natural := 3;
    constant RegSlotUARTxTX           : natural := 4;

    -- === Register tables ===
    -- periph_regs tables, one row per word; a _reserved_ row has no register
    constant NWORDS                   : natural := 5;
    subtype  reg_arr_t is word_array(0 to NWORDS-1);

    -- Reset values
    constant RSTVAL   : reg_arr_t := (
        x"00000000",  -- UARTxCR
        x"00000000",  -- UARTxSR
        x"00000000",  -- UARTxBR
        x"00000000",  -- UARTxRX
        x"00000000"   -- UARTxTX
    );

    -- Bits that software writes and a flop holds
    constant IMPL     : reg_arr_t := (
        x"0000003F",  -- UARTxCR
        x"00000000",  -- UARTxSR
        x"00000FFF",  -- UARTxBR
        x"00000000",  -- UARTxRX
        x"000000FF"   -- UARTxTX
    );

    -- Bits with a side effect when written or read
    constant W1C      : reg_arr_t := (
        UARTxSR_WORD => x"00000007",
        others       => (others => '0')
    );
    constant WOSET    : reg_arr_t := (others => (others => '0'));
    constant WOT      : reg_arr_t := (others => (others => '0'));
    constant PULSE    : reg_arr_t := (others => (others => '0'));
    constant RCLR     : reg_arr_t := (others => (others => '0'));

    -- Bits that hardware drives
    constant HWOWN    : reg_arr_t := (
        UARTxSR_WORD => x"000000FF",
        UARTxRX_WORD => x"000000FF",
        others       => (others => '0')
    );

end package uart_regs_pkg;
