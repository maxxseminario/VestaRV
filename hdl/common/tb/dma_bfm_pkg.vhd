-- VestaRV: DMA bench support package
-- Register map, word builders, status polls and a CRC reference for the DMA bench
-- A poll that never ends returns false instead of hanging

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package dma_bfm_pkg is

    -- === Register map ===
    -- Register slots; each channel has a block of four between these and the CRC
    constant DMA_SLOT_CR   : natural := 0;
    constant DMA_SLOT_SR   : natural := 1;
    constant DMA_SLOT_CRC  : natural := 18;
    constant DMA_SLOT_DESC : natural := 19;

    -- Slot of a channel register: source, destination, length or setup
    function dma_ch_slot(
        ch    : natural;
        which : natural) return natural;

    -- Control register bits; start and abort have one bit per channel and clear themselves
    constant DMA_CR_DMAEN  : natural := 0;
    constant DMA_CR_GO0    : natural := 1;
    constant DMA_CR_ABORT0 : natural := 5;
    constant DMA_CR_DONEIE : natural := 12;
    constant DMA_CR_ERRIE  : natural := 13;

    -- Status register bits; done and error have one bit per channel
    constant DMA_SR_BUSY   : natural := 0;
    constant DMA_SR_DONE0  : natural := 1;
    constant DMA_SR_ERR0   : natural := 5;
    constant DMA_SR_ACTLO  : natural := 9;

    -- Channel setup bits
    constant DMA_CFG_SINC  : natural := 0;
    constant DMA_CFG_DINC  : natural := 1;
    constant DMA_CFG_PRIO  : natural := 6;
    constant DMA_CFG_CRCEN : natural := 7;

    -- Trigger sources: software, UART, QSPI, NFC
    constant DMA_TRIG_MEM  : std_logic_vector(3 downto 0) := "0000";
    constant DMA_TRIG_UART : std_logic_vector(3 downto 0) := "0001";
    constant DMA_TRIG_QSPI : std_logic_vector(3 downto 0) := "0010";
    constant DMA_TRIG_NFC  : std_logic_vector(3 downto 0) := "0011";

    -- === Modeled bus addresses ===
    -- Peripheral registers that the DMA reads or clears by itself; they must match the RTL
    constant DMA_UART_RX_BYTE  : natural := 16#440C#;
    constant DMA_QSPI_RX_BYTE  : natural := 16#4C10#;
    constant DMA_QSPI_SR_BYTE  : natural := 16#4C14#;
    constant DMA_NFC_DATA_BYTE : natural := 16#621C#;
    constant DMA_NFC_SR_BYTE   : natural := 16#6204#;

    -- Addresses that the DMA must refuse
    constant DMA_MUTEX_LO_BYTE : natural := 16#6000#;
    constant DMA_MUTEX_HI_BYTE : natural := 16#60FF#;
    constant DMA_ROUTER_CLAIM  : natural := 16#7800#;
    constant DMA_TCM_LO_BYTE   : natural := 16#8000#;
    constant DMA_TCM_HI_BYTE   : natural := 16#BFFF#;
    constant DMA_OOW_BYTE      : natural := 16#20000#;

    -- === Bench settings ===
    -- Word address width of the master port
    constant DMA_AW : natural := 15;

    -- First value of each source; later values count up
    constant DMA_UART_SEED : natural := 16#10#;
    constant DMA_QSPI_SEED : natural := 16#A0#;
    constant DMA_NFC_BASE  : natural := 16#50#;

    -- Other QSPI status bits, which a clear must leave set
    constant DMA_QSPI_SR_OTHER : std_logic_vector(7 downto 0) := x"0B";

    -- === Function and procedure declarations ===
    -- Channel setup word
    function dma_mk_cfg(
        sinc  : std_logic;
        dinc  : std_logic;
        trig  : std_logic_vector(3 downto 0);
        prio  : std_logic;
        crcen : std_logic) return std_logic_vector;

    -- Control word, with one start and one abort bit per channel
    function dma_mk_cr(
        dmaen      : std_logic;
        go_mask    : std_logic_vector(3 downto 0);
        abort_mask : std_logic_vector(3 downto 0);
        doneie     : std_logic;
        errie      : std_logic) return std_logic_vector;

    -- Byte address to word address
    function dma_word_addr(byte_addr : natural) return std_logic_vector;

    -- Byte address to memory model index
    function dma_word_idx(byte_addr : natural) return natural;

    -- Add one word to the CRC, low byte first; start from all ones
    function dma_crc_word(
        word : std_logic_vector(31 downto 0);
        acc  : std_logic_vector(15 downto 0))
        return std_logic_vector;

    -- Limit on polls, well inside the watchdog of the bench
    constant DMA_POLL_GUARD : natural := 8000;

    -- Wait until the DMA is idle
    procedure dma_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

    -- Wait until one status bit has the expected value
    procedure dma_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean);

end package dma_bfm_pkg;

package body dma_bfm_pkg is

    -- === Package body ===
    -- Channel blocks follow the two common registers
    function dma_ch_slot(
        ch    : natural;
        which : natural) return natural is
    begin
        return 2 + 4*ch + which;
    end function;

    -- Channel setup word
    function dma_mk_cfg(
        sinc  : std_logic;
        dinc  : std_logic;
        trig  : std_logic_vector(3 downto 0);
        prio  : std_logic;
        crcen : std_logic) return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(DMA_CFG_SINC)     := sinc;
        v(DMA_CFG_DINC)     := dinc;
        v(5 downto 2)       := trig;
        v(DMA_CFG_PRIO)     := prio;
        v(DMA_CFG_CRCEN)    := crcen;
        return v;
    end function;

    -- Control word
    function dma_mk_cr(
        dmaen      : std_logic;
        go_mask    : std_logic_vector(3 downto 0);
        abort_mask : std_logic_vector(3 downto 0);
        doneie     : std_logic;
        errie      : std_logic) return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(DMA_CR_DMAEN)   := dmaen;
        v(4 downto 1)     := go_mask;
        v(8 downto 5)     := abort_mask;
        v(DMA_CR_DONEIE)  := doneie;
        v(DMA_CR_ERRIE)   := errie;
        return v;
    end function;

    -- Byte address to word address
    function dma_word_addr(byte_addr : natural) return std_logic_vector is
        variable w : unsigned(31 downto 0);
    begin
        w := to_unsigned(byte_addr, 32) srl 2;
        return std_logic_vector(w(DMA_AW-1 downto 0));
    end function;

    -- Byte address to memory model index
    function dma_word_idx(byte_addr : natural) return natural is
    begin
        return byte_addr / 4;
    end function;

    -- One word through the CRC
    function dma_crc_word(
        word : std_logic_vector(31 downto 0);
        acc  : std_logic_vector(15 downto 0))
        return std_logic_vector is
        variable c : std_logic_vector(15 downto 0);
    begin
        c := crc16_byte(word(7  downto 0),  acc);
        c := crc16_byte(word(15 downto 8),  c);
        c := crc16_byte(word(23 downto 16), c);
        c := crc16_byte(word(31 downto 24), c);
        return c;
    end function;

    -- Wait until idle; busy rises with the start write, so no delay is needed first
    procedure dma_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, DMA_SLOT_SR, s);
            if to_X01(s(DMA_SR_BUSY)) = '0' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > DMA_POLL_GUARD;
        end loop;
    end procedure;

    -- Wait for one status bit
    procedure dma_wait_flag(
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
            bus_read(clk, b, read_data, DMA_SLOT_SR, s);
            if to_X01(s(bit_idx)) = exp_val then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > DMA_POLL_GUARD;
        end loop;
    end procedure;

end package body dma_bfm_pkg;
