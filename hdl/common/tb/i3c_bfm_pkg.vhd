-- VestaRV: I3C testbench support package
-- Register map, reference formulas and polling procedures for the I3C testbench
-- The target model uses the same formulas, so the bench must also check a fixed value

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package i3c_bfm_pkg is

    -- === Register map ===
    -- Register word slots; slot 9 is reserved and reads zero
    constant SlotI3CxCR      : natural := 0;
    constant SlotI3CxCMD     : natural := 1;
    constant SlotI3CxTX      : natural := 2;
    constant SlotI3CxRX      : natural := 3;
    constant SlotI3CxSR      : natural := 4;
    constant SlotI3CxDAT     : natural := 5;
    constant SlotI3CxDATPID  : natural := 6;
    constant SlotI3CxDATINFO : natural := 7;
    constant SlotI3CxIBI     : natural := 8;

    -- I3CxSR bit positions
    constant SrBitBUSY    : natural := 0;
    constant SrBitTCIF    : natural := 1;
    constant SrBitRXFULL  : natural := 2;
    constant SrBitTXEIF   : natural := 3;
    constant SrBitANACK   : natural := 4;
    constant SrBitEODF    : natural := 5;
    constant SrBitARBLOST : natural := 6;
    constant SrBitDAADONE : natural := 7;
    constant SrBitDAAFULL : natural := 8;
    constant SrBitIBIP    : natural := 9;
    constant SrBitIBIWON  : natural := 10;

    -- === Target model types ===
    -- Bytes that the target model holds for one transaction
    constant I3C_MODEL_MAX_BYTES : natural := 16;
    type i3c_byte_array is array (natural range <>) of std_logic_vector(7 downto 0);

    -- === Function and procedure declarations ===
    -- Odd parity of a byte, sent as the T bit of a write
    function i3c_parity(data : std_logic_vector(7 downto 0)) return std_logic;

    -- Data byte that the target returns: seed xor (target address + byte index)
    function i3c_read_pattern(
        target_addr : std_logic_vector(6 downto 0);
        seed        : std_logic_vector(7 downto 0);
        byte_idx    : natural)
        return std_logic_vector;

    -- Builds an I3CxCR word; reserved bits stay zero
    function i3c_mk_cr(
        i3cen   : std_logic;
        busmode : std_logic;
        sdapp   : std_logic;
        ibien   : std_logic;
        tcie    : std_logic;
        errie   : std_logic;
        daaie   : std_logic;
        ibiie   : std_logic;
        rxfie   : std_logic;
        txeie   : std_logic;
        odbr    : std_logic_vector(7 downto 0);
        ppbr    : std_logic_vector(7 downto 0))
        return std_logic_vector;

    -- Builds an I3CxCMD word; writing it starts the transaction
    function i3c_mk_cmd(
        addr   : std_logic_vector(6 downto 0);
        rnw    : std_logic;
        sr     : std_logic;
        stopen : std_logic;
        ccc    : std_logic;
        cccdir : std_logic;
        daarun : std_logic;
        dasa   : std_logic;
        dlen   : std_logic_vector(7 downto 0);
        ccop   : std_logic_vector(7 downto 0) := (others => '0'))
        return std_logic_vector;

    -- Waits until BUSY is low, for a limited time; done_ok is false on a timeout
    procedure i3c_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

    -- Waits until BUSY is high; use it first when the bus starts an IBI by itself
    procedure i3c_wait_busy_set(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

    -- Waits until one status bit is set
    procedure i3c_wait_sr_bit_set(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        done_ok          : out   boolean);

end package i3c_bfm_pkg;

package body i3c_bfm_pkg is

    -- === Package body ===
    -- Odd parity of a byte
    function i3c_parity(data : std_logic_vector(7 downto 0)) return std_logic is
        variable p : std_logic := '0';
    begin
        for i in data'range loop
            p := p xor data(i);
        end loop;
        return not p;
    end function;

    -- Data byte that the target returns
    function i3c_read_pattern(
        target_addr : std_logic_vector(6 downto 0);
        seed        : std_logic_vector(7 downto 0);
        byte_idx    : natural)
        return std_logic_vector is
        variable addr8 : unsigned(7 downto 0);
    begin
        addr8 := unsigned('0' & target_addr);
        return seed xor std_logic_vector(addr8 + byte_idx);
    end function;

    -- Builds an I3CxCR word
    function i3c_mk_cr(
        i3cen   : std_logic;
        busmode : std_logic;
        sdapp   : std_logic;
        ibien   : std_logic;
        tcie    : std_logic;
        errie   : std_logic;
        daaie   : std_logic;
        ibiie   : std_logic;
        rxfie   : std_logic;
        txeie   : std_logic;
        odbr    : std_logic_vector(7 downto 0);
        ppbr    : std_logic_vector(7 downto 0))
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(0)            := i3cen;
        v(1)            := busmode;
        v(2)            := sdapp;
        v(3)            := ibien;
        v(15 downto 8)  := odbr;
        v(23 downto 16) := ppbr;
        v(24)           := tcie;
        v(25)           := errie;
        v(26)           := daaie;
        v(27)           := ibiie;
        v(28)           := rxfie;
        v(29)           := txeie;
        return v;
    end function;

    -- Builds an I3CxCMD word
    function i3c_mk_cmd(
        addr   : std_logic_vector(6 downto 0);
        rnw    : std_logic;
        sr     : std_logic;
        stopen : std_logic;
        ccc    : std_logic;
        cccdir : std_logic;
        daarun : std_logic;
        dasa   : std_logic;
        dlen   : std_logic_vector(7 downto 0);
        ccop   : std_logic_vector(7 downto 0) := (others => '0'))
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(6 downto 0)   := addr;
        v(7)            := rnw;
        v(8)            := sr;
        v(9)            := stopen;
        v(10)           := ccc;
        v(11)           := cccdir;
        v(12)           := daarun;
        v(13)           := dasa;
        v(23 downto 16) := dlen;
        v(31 downto 24) := ccop;
        return v;
    end function;

    -- Waits until BUSY is low
    procedure i3c_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, SlotI3CxSR, s);
            if s(SrBitBUSY) = '0' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;

            -- Long enough for address assignment, which takes far longer than one byte
            exit when guard > 4000;
        end loop;
    end procedure;

    -- Waits until one status bit is set
    procedure i3c_wait_sr_bit_set(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, SlotI3CxSR, s);
            if s(bit_idx) = '1' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > 4000;
        end loop;
    end procedure;

    -- Waits until BUSY is high
    procedure i3c_wait_busy_set(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, SlotI3CxSR, s);
            if s(SrBitBUSY) = '1' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > 4000;
        end loop;
    end procedure;

end package body i3c_bfm_pkg;
