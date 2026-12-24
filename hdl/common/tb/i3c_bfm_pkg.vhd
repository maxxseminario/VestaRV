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

    -- Every SR flag that a write of 1 clears
    constant SR_ALL_FLAGS : std_logic_vector(31 downto 0) := x"000003FE";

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

    -- SR word with one bit set
    function sr_mask(bit_idx : natural) return std_logic_vector;

    -- Builds an I3CxCR word; reserved bits stay zero
    function i3c_mk_cr(
        i3cen   : std_logic := '1';
        busmode : std_logic := '0';
        sdapp   : std_logic := '1';
        ibien   : std_logic := '0';
        tcie    : std_logic := '0';
        errie   : std_logic := '0';
        daaie   : std_logic := '0';
        ibiie   : std_logic := '0';
        rxfie   : std_logic := '0';
        txeie   : std_logic := '0';
        odbr    : std_logic_vector(7 downto 0) := x"04";
        ppbr    : std_logic_vector(7 downto 0) := x"01")
        return std_logic_vector;

    -- Builds an I3CxCMD word; writing it starts the transaction
    function i3c_mk_cmd(
        addr   : std_logic_vector(6 downto 0) := "0000000";
        rnw    : std_logic := '0';
        sr     : std_logic := '0';
        stopen : std_logic := '1';
        ccc    : std_logic := '0';
        cccdir : std_logic := '0';
        daarun : std_logic := '0';
        dasa   : std_logic := '0';
        dlen   : std_logic_vector(7 downto 0) := x"00";
        ccop   : std_logic_vector(7 downto 0) := (others => '0'))
        return std_logic_vector;

    -- Builds an I3CxDAT word, which selects and fills one entry of the device table
    function i3c_mk_dat(
        idx       : natural;
        evalid    : std_logic;
        dynaddr   : std_logic_vector(6 downto 0) := "0000000";
        dynvalid  : std_logic := '0';
        stataddr  : std_logic_vector(6 downto 0) := "0000000";
        statvalid : std_logic := '0')
        return std_logic_vector;

    -- I3CxIBI after an accepted IBI with a data byte
    function i3c_ibi_word(
        addr : std_logic_vector(6 downto 0);
        mdb  : std_logic_vector(7 downto 0))
        return std_logic_vector;

    -- === Transactions ===
    -- One transaction, with the CR settings it needs
    type i3c_txn_t is record
        addr    : std_logic_vector(6 downto 0);
        rnw     : std_logic;
        stop    : std_logic;
        legacy  : std_logic;
        sdapp   : std_logic;
        ibien   : std_logic;
        ccc     : std_logic;
        cccdir  : std_logic;
        daarun  : std_logic;
        dasa    : std_logic;
        op      : std_logic_vector(7 downto 0);
        n       : natural;
        od      : natural;
        pp      : natural;
        -- Largest software delay, and unrelated accesses while it runs
        gap     : natural;
        noise   : boolean;
        -- Clear I3CEN this many cycles after the launch
        stop_at : integer;
    end record;

    -- A plain write that tests start from
    constant TXN0 : i3c_txn_t := (
        addr    => "1010000",
        rnw     => '0',
        stop    => '1',
        legacy  => '0',
        sdapp   => '1',
        ibien   => '1',
        ccc     => '0',
        cccdir  => '0',
        daarun  => '0',
        dasa    => '0',
        op      => x"00",
        n       => 1,
        od      => 0,
        pp      => 0,
        gap     => 0,
        noise   => false,
        stop_at => -1
    );

    -- A plain write with one divider for both phases, and a dynamic address assignment
    function write_txn(
        div  : natural;
        addr : std_logic_vector(6 downto 0) := "1010000") return i3c_txn_t;
    function entdaa_txn return i3c_txn_t;

    -- Control and command words for a transaction
    function cr_of(
        t  : i3c_txn_t;
        en : std_logic := '1') return std_logic_vector;
    function cmd_of(
        t  : i3c_txn_t;
        sr : std_logic := '0') return std_logic_vector;

    -- Cycle scale set by the slower of the two dividers
    function slow(t : i3c_txn_t) return natural;

    -- === Bus procedures ===
    -- Polls one status bit until it has the value, for a limited time; done_ok is false on a timeout
    procedure i3c_wait_sr_bit(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        value            : in    std_logic;
        done_ok          : out   boolean);

    -- Length of the next low phase of SCL; got is false if none ends in time
    procedure i3c_measure_low(
        signal scl : in  std_logic;
        guard      : in  time;
        got        : out boolean;
        dur        : out time);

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

    -- SR word with one bit set
    function sr_mask(bit_idx : natural) return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(bit_idx) := '1';
        return v;
    end function;

    -- Builds an I3CxCR word
    function i3c_mk_cr(
        i3cen   : std_logic := '1';
        busmode : std_logic := '0';
        sdapp   : std_logic := '1';
        ibien   : std_logic := '0';
        tcie    : std_logic := '0';
        errie   : std_logic := '0';
        daaie   : std_logic := '0';
        ibiie   : std_logic := '0';
        rxfie   : std_logic := '0';
        txeie   : std_logic := '0';
        odbr    : std_logic_vector(7 downto 0) := x"04";
        ppbr    : std_logic_vector(7 downto 0) := x"01")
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
        addr   : std_logic_vector(6 downto 0) := "0000000";
        rnw    : std_logic := '0';
        sr     : std_logic := '0';
        stopen : std_logic := '1';
        ccc    : std_logic := '0';
        cccdir : std_logic := '0';
        daarun : std_logic := '0';
        dasa   : std_logic := '0';
        dlen   : std_logic_vector(7 downto 0) := x"00";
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

    -- Builds an I3CxDAT word
    function i3c_mk_dat(
        idx       : natural;
        evalid    : std_logic;
        dynaddr   : std_logic_vector(6 downto 0) := "0000000";
        dynvalid  : std_logic := '0';
        stataddr  : std_logic_vector(6 downto 0) := "0000000";
        statvalid : std_logic := '0')
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(2 downto 0)   := std_logic_vector(to_unsigned(idx, 3));
        v(3)            := evalid;
        v(10 downto 4)  := dynaddr;
        v(11)           := dynvalid;
        v(18 downto 12) := stataddr;
        v(19)           := statvalid;
        return v;
    end function;

    -- Address, valid, data byte, has data, accepted
    function i3c_ibi_word(
        addr : std_logic_vector(6 downto 0);
        mdb  : std_logic_vector(7 downto 0))
        return std_logic_vector is
    begin
        return x"0003" & mdb & '1' & addr;
    end function;

    -- === Transactions ===
    -- A plain write
    function write_txn(
        div  : natural;
        addr : std_logic_vector(6 downto 0) := "1010000") return i3c_txn_t is
        variable t : i3c_txn_t := TXN0;
    begin
        t.addr := addr;
        t.od   := div;
        t.pp   := div;
        return t;
    end function;

    -- A dynamic address assignment
    function entdaa_txn return i3c_txn_t is
        variable t : i3c_txn_t := TXN0;
    begin
        t.ccc    := '1';
        t.daarun := '1';
        t.op     := x"07";
        t.n      := 0;
        return t;
    end function;

    -- Control word, with every interrupt on
    function cr_of(
        t  : i3c_txn_t;
        en : std_logic := '1') return std_logic_vector is
    begin
        return i3c_mk_cr(
            en,
            t.legacy,
            t.sdapp,
            t.ibien,
            '1',
            '1',
            '1',
            '1',
            '1',
            '1',
            std_logic_vector(to_unsigned(t.od, 8)),
            std_logic_vector(to_unsigned(t.pp, 8)));
    end function;

    -- Command word
    function cmd_of(
        t  : i3c_txn_t;
        sr : std_logic := '0') return std_logic_vector is
    begin
        return i3c_mk_cmd(
            t.addr,
            t.rnw,
            sr,
            t.stop,
            t.ccc,
            t.cccdir,
            t.daarun,
            t.dasa,
            std_logic_vector(to_unsigned(t.n, 8)),
            t.op);
    end function;

    -- Cycle scale
    function slow(t : i3c_txn_t) return natural is
    begin
        return maximum(t.od, t.pp) + 1;
    end function;

    -- === Bus procedures ===
    -- Polls one status bit
    procedure i3c_wait_sr_bit(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        value            : in    std_logic;
        done_ok          : out   boolean) is
        variable s : std_logic_vector(31 downto 0);
    begin
        done_ok := false;
        -- Long enough for address assignment, which takes far longer than one byte
        for i in 0 to 4000 loop
            bus_read(clk, b, read_data, SlotI3CxSR, s);
            if s(bit_idx) = value then
                done_ok := true;
                exit;
            end if;
        end loop;
    end procedure;

    -- Low phase of SCL
    procedure i3c_measure_low(
        signal scl : in  std_logic;
        guard      : in  time;
        got        : out boolean;
        dur        : out time) is
        variable t_start : time := now;
    begin
        got := false;
        dur := 0 ns;
        wait until to_X01(scl) = '0' for guard;
        if now < t_start + guard then
            t_start := now;
            wait until to_X01(scl) = '1' for guard;
            if now < t_start + guard then
                dur := now - t_start;
                got := true;
            end if;
        end if;
    end procedure;

end package body i3c_bfm_pkg;
