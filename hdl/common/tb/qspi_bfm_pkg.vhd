-- VestaRV: QSPI bench support package
-- Register map, word builders and status poll for the QSPI bench and its flash model
-- Both sides use the same read pattern, so an error in it goes unnoticed

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package qspi_bfm_pkg is

    -- Register slots
    constant SlotQSPIxCR  : natural := 0;
    constant SlotQSPIxCMD : natural := 1;
    constant SlotQSPIxADR : natural := 2;
    constant SlotQSPIxTX  : natural := 3;
    constant SlotQSPIxRX  : natural := 4;
    constant SlotQSPIxSR  : natural := 5;

    -- Lanes of a width code
    function qspi_width_lanes(w : std_logic_vector(1 downto 0)) return natural;

    -- Address length in bits
    function qspi_awid_bits(w : std_logic_vector(1 downto 0)) return natural;

    -- Data length in bits
    function qspi_dlen_bits(w : std_logic_vector(1 downto 0)) return natural;

    -- Control word
    function qspi_mk_cr(
        en    : std_logic;
        cpol  : std_logic;
        cpha  : std_logic;
        tcie  : std_logic;
        rxfie : std_logic;
        cmdw  : std_logic_vector(1 downto 0);
        adrw  : std_logic_vector(1 downto 0);
        datw  : std_logic_vector(1 downto 0);
        awid  : std_logic_vector(1 downto 0);
        dummy : std_logic_vector(4 downto 0);
        br    : std_logic_vector(7 downto 0))
        return std_logic_vector;

    -- Command word; writing it starts the transfer
    function qspi_mk_cmd(
        opcode : std_logic_vector(7 downto 0);
        dlen   : std_logic_vector(1 downto 0);
        dir    : std_logic)
        return std_logic_vector;

    -- Read data of the flash model, first byte in the high bits
    function qspi_read_pattern(
        addr : std_logic_vector(31 downto 0);
        seed : std_logic_vector(7 downto 0))
        return std_logic_vector;

    -- Wait until the transfer is over, or return false at the limit
    procedure qspi_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

end package qspi_bfm_pkg;

package body qspi_bfm_pkg is

    -- === Field decoders ===
    -- Lanes of a width code
    function qspi_width_lanes(w : std_logic_vector(1 downto 0)) return natural is
    begin
        case w is
            when "00"   => return 1;
            when "01"   => return 2;
            when "10"   => return 4;
            when others => return 1;
        end case;
    end function;

    -- Address length in bits
    function qspi_awid_bits(w : std_logic_vector(1 downto 0)) return natural is
    begin
        case w is
            when "00"   => return 0;
            when "01"   => return 24;
            when "10"   => return 32;
            when others => return 0;
        end case;
    end function;

    -- Data length in bits
    function qspi_dlen_bits(w : std_logic_vector(1 downto 0)) return natural is
    begin
        case w is
            when "00"   => return 0;
            when "01"   => return 8;
            when "10"   => return 16;
            when others => return 32;
        end case;
    end function;

    -- === Register word builders ===
    -- Control word
    function qspi_mk_cr(
        en    : std_logic;
        cpol  : std_logic;
        cpha  : std_logic;
        tcie  : std_logic;
        rxfie : std_logic;
        cmdw  : std_logic_vector(1 downto 0);
        adrw  : std_logic_vector(1 downto 0);
        datw  : std_logic_vector(1 downto 0);
        awid  : std_logic_vector(1 downto 0);
        dummy : std_logic_vector(4 downto 0);
        br    : std_logic_vector(7 downto 0))
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(0)            := en;
        v(2 downto 1)   := cmdw;
        v(4 downto 3)   := adrw;
        v(6 downto 5)   := datw;
        v(7)            := cpol;
        v(8)            := cpha;
        v(10 downto 9)  := awid;
        v(15 downto 11) := dummy;
        v(18 downto 16) := "000";
        v(26 downto 19) := br;
        v(27)           := tcie;
        v(28)           := rxfie;
        return v;
    end function;

    -- Command word
    function qspi_mk_cmd(
        opcode : std_logic_vector(7 downto 0);
        dlen   : std_logic_vector(1 downto 0);
        dir    : std_logic)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(7 downto 0) := opcode;
        v(9 downto 8) := dlen;
        v(10)         := dir;
        return v;
    end function;

    -- === Read data and polling ===
    -- Read data of the flash model
    function qspi_read_pattern(
        addr : std_logic_vector(31 downto 0);
        seed : std_logic_vector(7 downto 0))
        return std_logic_vector is
        variable w : std_logic_vector(31 downto 0);
    begin
        -- First byte in the high bits
        for i in 0 to 3 loop
            w(31 - 8 * i downto 24 - 8 * i) :=
                seed xor std_logic_vector(unsigned(addr(7 downto 0)) + i);
        end loop;
        return w;
    end function;

    -- Waits for the end of a transaction
    procedure qspi_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, SlotQSPIxSR, s);
            if s(0) = '0' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > 500;
        end loop;
    end procedure;

end package body qspi_bfm_pkg;
