-- Helpers shared by the NFC benches and their reader model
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

    -- Mask that clears every event flag
    constant SR_ALL_FLAGS : std_logic_vector(31 downto 0) := x"0000003E";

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

    -- === Frames ===
    -- Bytes of a frame, up to the longest one
    constant NFC_MAX_BYTES : natural := 256;
    type nfc_byte_array is array (natural range <>) of std_logic_vector(7 downto 0);

    -- Commands of the reader; REQA and WUPA are short frames
    constant NFC_REQA : nfc_byte_array(0 to 0) := (0 => x"26");
    constant NFC_WUPA : nfc_byte_array(0 to 0) := (0 => x"52");
    constant NFC_HLTA : nfc_byte_array(0 to 1) := (x"50", x"00");

    -- Frame that the reader model sends, wired to its cfg ports
    type nfc_request_t is record
        short        : boolean;
        bytes        : nfc_byte_array(0 to NFC_MAX_BYTES - 1);
        nbytes       : natural;
        partial_bits : natural;
        append_crc   : boolean;
        bad_parity   : boolean;
        parity_at    : natural;
        bad_crc      : boolean;
        resp_parity  : boolean;
    end record;

    constant NFC_REQUEST_IDLE : nfc_request_t := (
        short        => false,
        bytes        => (others => (others => '0')),
        nbytes       => 0,
        partial_bits => 0,
        append_crc   => false,
        bad_parity   => false,
        parity_at    => 0,
        bad_crc      => false,
        resp_parity  => true
    );

    -- What the reader model saw of the reply, wired to its obs ports
    type nfc_reply_t is record
        txn_count : natural;
        seen      : std_logic;
        fdt_ticks : natural;
        sof_ok    : std_logic;
        nbytes    : natural;
        bytes     : nfc_byte_array(0 to NFC_MAX_BYTES - 1);
        first_bit : std_logic;
        parity_ok : std_logic;
        crc_ok    : std_logic;
    end record;

    -- === Function and procedure declarations ===
    -- One byte of the identity, in the order on air
    function nfc_uid_byte(
        uid : std_logic_vector(31 downto 0);
        i   : natural)
        return std_logic_vector;

    -- SELECT command for an identity, without CRC
    function nfc_select(uid : std_logic_vector(31 downto 0)) return nfc_byte_array;

    -- STATE field of a status word
    function nfc_sr_state(sr : std_logic_vector(31 downto 0)) return natural;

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

    -- Frame followed by its CRC_A
    function nfc_add_crc(data : nfc_byte_array) return nfc_byte_array;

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

    -- Writes the tag identity and the protocol timing
    procedure nfc_configure(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        uid        : in    std_logic_vector(31 downto 0);
        atqa       : in    std_logic_vector(15 downto 0);
        sak        : in    std_logic_vector(7 downto 0);
        fdt        : in    natural;
        etu        : in    natural;
        subcdiv    : in    natural);

    -- Fills the payload window from its start
    procedure nfc_load_window(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        data       : in    nfc_byte_array);

    -- Starts one frame of the reader model and returns at once
    -- With partial above 0, only that many bits of the last byte are sent
    procedure nfc_start(
        signal req : out nfc_request_t;
        signal go  : out std_logic;
        bytes      : in  nfc_byte_array;
        short      : in  boolean := false;
        crc        : in  boolean := false;
        partial    : in  natural := 0;
        bad_parity : in  boolean := false;
        parity_at  : in  natural := 0;
        bad_crc    : in  boolean := false);

end package nfc_bfm_pkg;

package body nfc_bfm_pkg is

    -- === Identity and status fields ===
    -- One byte of the identity
    function nfc_uid_byte(
        uid : std_logic_vector(31 downto 0);
        i   : natural)
        return std_logic_vector is
    begin
        return uid(8 * i + 7 downto 8 * i);
    end function;

    -- SELECT command
    function nfc_select(uid : std_logic_vector(31 downto 0)) return nfc_byte_array is
        variable b : nfc_byte_array(0 to 6) := (x"93", x"70", others => x"00");
    begin
        for i in 0 to 3 loop
            b(2 + i) := nfc_uid_byte(uid, i);
        end loop;
        b(6) := nfc_bcc(b(2), b(3), b(4), b(5));
        return b;
    end function;

    -- STATE field
    function nfc_sr_state(sr : std_logic_vector(31 downto 0)) return natural is
    begin
        return to_integer(unsigned(to_X01(sr(SrStateLo + 3 downto SrStateLo))));
    end function;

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

    -- Frame and CRC, low byte first
    function nfc_add_crc(data : nfc_byte_array) return nfc_byte_array is
        constant CRC : std_logic_vector(15 downto 0) := nfc_crc_a(data, data'length);
        variable b   : nfc_byte_array(0 to data'length + 1);
    begin
        b(0 to data'length - 1) := data;
        b(data'length)          := CRC(7 downto 0);
        b(data'length + 1)      := CRC(15 downto 8);
        return b;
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

    -- === Bus sequences ===
    -- Identity and timing registers
    procedure nfc_configure(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        uid        : in    std_logic_vector(31 downto 0);
        atqa       : in    std_logic_vector(15 downto 0);
        sak        : in    std_logic_vector(7 downto 0);
        fdt        : in    natural;
        etu        : in    natural;
        subcdiv    : in    natural) is
    begin
        bus_write(clk, b, SlotNFCxUID, uid);
        bus_write(clk, b, SlotNFCxCFG, nfc_mk_cfg(atqa, sak));
        bus_write(clk, b, SlotNFCxTIM, nfc_mk_tim(fdt, etu, subcdiv));
    end procedure;

    -- Payload window, through the auto-increment index
    procedure nfc_load_window(
        signal clk : in    std_logic;
        signal b   : inout periph_bus_t;
        data       : in    nfc_byte_array) is
    begin
        bus_write(clk, b, SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
        for i in data'range loop
            bus_write(clk, b, SlotNFCxDATA, x"000000" & data(i));
        end loop;
    end procedure;

    -- === Reader model ===
    -- One frame; a reply that starts inside a byte cannot be checked for parity
    procedure nfc_start(
        signal req : out nfc_request_t;
        signal go  : out std_logic;
        bytes      : in  nfc_byte_array;
        short      : in  boolean := false;
        crc        : in  boolean := false;
        partial    : in  natural := 0;
        bad_parity : in  boolean := false;
        parity_at  : in  natural := 0;
        bad_crc    : in  boolean := false) is
        variable r : nfc_request_t := NFC_REQUEST_IDLE;
    begin
        r.short := short;
        r.bytes(0 to bytes'length - 1) := bytes;
        r.nbytes := bytes'length;
        if partial > 0 then
            r.nbytes := bytes'length - 1;
        end if;
        r.partial_bits := partial;
        r.append_crc   := crc;
        r.bad_parity   := bad_parity;
        r.parity_at    := parity_at;
        r.bad_crc      := bad_crc;
        r.resp_parity  := partial = 0;
        req <= r;
        wait for 1 ns;
        go <= '1';
        wait for 2 ns;
        go <= '0';
    end procedure;

end package body nfc_bfm_pkg;
