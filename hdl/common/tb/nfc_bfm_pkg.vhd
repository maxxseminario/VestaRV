-- Helpers shared by the NFC bench and its reader model
-- The bit coding stays in the reader model, so a coding error cannot hide in shared code

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package nfc_bfm_pkg is

    -- === Register map ===
    -- Word address of each register
    constant SlotNFCxCR    : natural := 0;
    constant SlotNFCxSR    : natural := 1;
    constant SlotNFCxUID   : natural := 2;
    constant SlotNFCxCFG   : natural := 3;
    constant SlotNFCxTIM   : natural := 4;
    constant SlotNFCxRXST  : natural := 5;
    constant SlotNFCxIDX   : natural := 6;
    constant SlotNFCxDATA  : natural := 7;
    constant SlotNFCxTXCTL : natural := 8;
    constant SlotNFCxDBG   : natural := 9;

    -- Bits of the status register; STATE takes four bits from SrStateLo
    constant SrBitBUSY     : natural := 0;
    constant SrBitFIELDF   : natural := 1;
    constant SrBitRXFRAMEF : natural := 2;
    constant SrBitTXDONEF  : natural := 3;
    constant SrBitCRCERRF  : natural := 4;
    constant SrBitPARERRF  : natural := 5;
    constant SrBitFIELDLIVE : natural := 6;
    constant SrBitHALTED   : natural := 7;
    constant SrStateLo     : natural := 8;

    -- Bits of the control register
    constant CrBitNFCEN    : natural := 0;
    constant CrBitLISTEN   : natural := 1;
    constant CrBitHALTCLR  : natural := 2;
    constant CrBitFIELDIE  : natural := 8;
    constant CrBitRXFIE    : natural := 9;
    constant CrBitTXIE     : natural := 10;
    constant CrBitCRCIE    : natural := 11;
    constant CrBitAUTOREAD : natural := 12;

    -- Values of the STATE field
    constant StPOWEROFF : natural := 0;
    constant StIDLE     : natural := 1;
    constant StREADY    : natural := 2;
    constant StACTIVE   : natural := 3;
    constant StHALT     : natural := 4;

    -- === Function and procedure declarations ===
    -- Bytes of a frame, up to the longest one
    constant NFC_MAX_BYTES : natural := 256;
    type nfc_byte_array is array (natural range <>) of std_logic_vector(7 downto 0);

    -- Odd parity of a byte
    function nfc_parity(data : std_logic_vector(7 downto 0)) return std_logic;

    -- Check byte of the identity
    function nfc_bcc(
        u0 : std_logic_vector(7 downto 0);
        u1 : std_logic_vector(7 downto 0);
        u2 : std_logic_vector(7 downto 0);
        u3 : std_logic_vector(7 downto 0))
        return std_logic_vector;

    -- CRC_A over the first n bytes; the low byte goes on air first
    function nfc_crc_a(
        data : nfc_byte_array;
        n    : natural)
        return std_logic_vector;

    -- Control register word
    function nfc_mk_cr(
        nfcen    : std_logic;
        listen   : std_logic;
        autoread : std_logic;
        fieldie  : std_logic;
        rxfie    : std_logic;
        txie     : std_logic;
        crcie    : std_logic;
        rfdiv    : std_logic_vector(3 downto 0) := (others => '0'))
        return std_logic_vector;

    -- Configuration word: ATQA and SAK
    function nfc_mk_cfg(
        atqa : std_logic_vector(15 downto 0);
        sak  : std_logic_vector(7 downto 0))
        return std_logic_vector;

    -- Timing word: frame delay, bit time and subcarrier divider
    function nfc_mk_tim(
        fdt     : natural;
        etu     : natural;
        subcdiv : natural)
        return std_logic_vector;

    -- Index word: index, auto-increment and buffer select
    function nfc_mk_idx(
        idx  : natural;
        ainc : std_logic;
        sel  : std_logic)
        return std_logic_vector;

    -- Waits until the peripheral is not busy, with a limit
    procedure nfc_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

    -- Waits until a status bit is set, with a limit
    procedure nfc_wait_sr_bit_set(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        done_ok          : out   boolean);

end package nfc_bfm_pkg;

package body nfc_bfm_pkg is

    -- === Checksums ===
    -- Odd parity of a byte
    function nfc_parity(data : std_logic_vector(7 downto 0)) return std_logic is
        variable p : std_logic := '0';
    begin
        for i in data'range loop
            p := p xor data(i);
        end loop;
        return not p;
    end function;

    -- Check byte of the identity
    function nfc_bcc(
        u0 : std_logic_vector(7 downto 0);
        u1 : std_logic_vector(7 downto 0);
        u2 : std_logic_vector(7 downto 0);
        u3 : std_logic_vector(7 downto 0))
        return std_logic_vector is
    begin
        return u0 xor u1 xor u2 xor u3;
    end function;

    -- CRC_A, one bit at a time
    function nfc_crc_a(
        data : nfc_byte_array;
        n    : natural)
        return std_logic_vector is
        variable crc : std_logic_vector(15 downto 0) := x"6363";
        variable b   : std_logic_vector(7 downto 0);
    begin
        for j in 0 to n - 1 loop
            b := data(data'low + j);
            crc(7 downto 0) := crc(7 downto 0) xor b;
            for i in 0 to 7 loop
                if crc(0) = '1' then
                    crc := ('0' & crc(15 downto 1)) xor x"8408";
                else
                    crc := ('0' & crc(15 downto 1));
                end if;
            end loop;
        end loop;
        return crc;
    end function;

    -- === Register words ===
    -- Control register word
    function nfc_mk_cr(
        nfcen    : std_logic;
        listen   : std_logic;
        autoread : std_logic;
        fieldie  : std_logic;
        rxfie    : std_logic;
        txie     : std_logic;
        crcie    : std_logic;
        rfdiv    : std_logic_vector(3 downto 0) := (others => '0'))
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(CrBitNFCEN)    := nfcen;
        v(CrBitLISTEN)   := listen;
        v(CrBitFIELDIE)  := fieldie;
        v(CrBitRXFIE)    := rxfie;
        v(CrBitTXIE)     := txie;
        v(CrBitCRCIE)    := crcie;
        v(CrBitAUTOREAD) := autoread;
        v(19 downto 16)  := rfdiv;
        return v;
    end function;

    -- Configuration word
    function nfc_mk_cfg(
        atqa : std_logic_vector(15 downto 0);
        sak  : std_logic_vector(7 downto 0))
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(15 downto 0)  := atqa;
        v(23 downto 16) := sak;
        return v;
    end function;

    -- Timing word
    function nfc_mk_tim(
        fdt     : natural;
        etu     : natural;
        subcdiv : natural)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(15 downto 0)  := std_logic_vector(to_unsigned(fdt, 16));
        v(23 downto 16) := std_logic_vector(to_unsigned(etu, 8));
        v(31 downto 24) := std_logic_vector(to_unsigned(subcdiv, 8));
        return v;
    end function;

    -- Index word
    function nfc_mk_idx(
        idx  : natural;
        ainc : std_logic;
        sel  : std_logic)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(5 downto 0) := std_logic_vector(to_unsigned(idx, 6));
        v(6)          := ainc;
        v(8)          := sel;
        return v;
    end function;

    -- === Status polls ===
    -- Waits until the peripheral is not busy; the limit covers the longest response
    procedure nfc_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, SlotNFCxSR, s);
            if to_X01(s(SrBitBUSY)) = '0' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > 8000;
        end loop;
    end procedure;

    -- Waits until a status bit is set
    procedure nfc_wait_sr_bit_set(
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
            bus_read(clk, b, read_data, SlotNFCxSR, s);
            if to_X01(s(bit_idx)) = '1' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > 8000;
        end loop;
    end procedure;

end package body nfc_bfm_pkg;
