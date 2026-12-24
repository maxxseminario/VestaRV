-- Debug access of the testbenches: the DMI port of the debug module and the JTAG pins
-- The DMI port is driven and sampled on falling clock edges

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package dbg_bfm_pkg is

    -- === Debug module registers ===
    -- DMI addresses
    constant A_DATA0        : natural := 16#04#;
    constant A_DMCONTROL    : natural := 16#10#;
    constant A_DMSTATUS     : natural := 16#11#;
    constant A_HARTINFO     : natural := 16#12#;
    constant A_HALTSUM1     : natural := 16#13#;
    constant A_ABSTRACTCS   : natural := 16#16#;
    constant A_COMMAND      : natural := 16#17#;
    constant A_ABSTRACTAUTO : natural := 16#18#;
    constant A_PROGBUF0     : natural := 16#20#;
    constant A_PROGBUF1     : natural := 16#21#;
    constant A_DMCS2        : natural := 16#32#;
    constant A_HALTSUM0     : natural := 16#40#;

    -- Request bits of dmcontrol
    constant DM_HALT      : std_logic_vector(31 downto 0) := x"80000000";
    constant DM_RESUME    : std_logic_vector(31 downto 0) := x"40000000";
    constant DM_ACK_RESET : std_logic_vector(31 downto 0) := x"10000000";

    -- Fields of dmstatus, each with the all bit and the any bit
    subtype HALTED      is natural range 9 downto 8;
    subtype RUNNING     is natural range 11 downto 10;
    subtype UNAVAIL     is natural range 13 downto 12;
    subtype NONEXISTENT is natural range 15 downto 14;
    subtype RESUMEACK   is natural range 17 downto 16;
    subtype HAVERESET   is natural range 19 downto 18;

    -- Fields of abstractcs, and the error codes
    subtype  CMDERR            is natural range 10 downto 8;
    constant CMD_BUSY          : natural := 12;
    constant CMDERR_NONE       : std_logic_vector(2 downto 0) := "000";
    constant CMDERR_BUSY       : std_logic_vector(2 downto 0) := "001";
    constant CMDERR_NOTSUP     : std_logic_vector(2 downto 0) := "010";
    constant CMDERR_EXCEPTION  : std_logic_vector(2 downto 0) := "011";
    constant CMDERR_HALTRESUME : std_logic_vector(2 downto 0) := "100";
    constant CMDERR_TIMEOUT    : std_logic_vector(2 downto 0) := "111";

    -- dmcontrol for one hart; dmactive stays set, because clearing it resets the module
    function dmcontrol_word(
        hart : natural;
        bits : std_logic_vector(31 downto 0) := x"00000000")
        return std_logic_vector;

    -- === DMI port ===
    -- Request opcodes and response codes
    constant OP_NOP      : std_logic_vector(1 downto 0) := "00";
    constant OP_READ     : std_logic_vector(1 downto 0) := "01";
    constant OP_WRITE    : std_logic_vector(1 downto 0) := "10";
    constant RSP_SUCCESS : std_logic_vector(1 downto 0) := "00";
    constant RSP_FAILED  : std_logic_vector(1 downto 0) := "10";
    constant RSP_BUSY    : std_logic_vector(1 downto 0) := "11";

    -- Signals from the debugger side
    type dmi_req_t is record
        valid : std_logic;
        op    : std_logic_vector(1 downto 0);
        addr  : std_logic_vector(6 downto 0);
        data  : std_logic_vector(31 downto 0);
    end record;

    constant DMI_REQ_IDLE : dmi_req_t := (
        valid => '0',
        op    => OP_NOP,
        addr  => (others => '0'),
        data  => (others => '0')
    );

    -- Signals from the debug module side
    type dmi_rsp_t is record
        ready : std_logic;
        valid : std_logic;
        data  : std_logic_vector(31 downto 0);
        op    : std_logic_vector(1 downto 0);
    end record;

    constant DMI_RSP_IDLE : dmi_rsp_t := (
        ready => '0',
        valid => '0',
        data  => (others => '0'),
        op    => RSP_SUCCESS
    );

    -- One access; rop is RSP_BUSY if the port does not accept or answer in time
    procedure dmi_access(
        signal clk : in    std_logic;
        signal req : inout dmi_req_t;
        signal rsp : in    dmi_rsp_t;
        op         : in    std_logic_vector(1 downto 0);
        addr       : in    natural;
        wdata      : in    std_logic_vector(31 downto 0);
        rop        : out   std_logic_vector(1 downto 0);
        rdata      : out   std_logic_vector(31 downto 0);
        limit      : in    natural := 2000);

    -- === JTAG pins ===
    -- Instruction codes
    constant IR_IDCODE : std_logic_vector(4 downto 0) := "00001";
    constant IR_DTMCS  : std_logic_vector(4 downto 0) := "10000";
    constant IR_DMI    : std_logic_vector(4 downto 0) := "10001";
    constant IR_BYPASS : std_logic_vector(4 downto 0) := "11111";

    -- Reset bits of dtmcs
    constant DMIRESET     : std_logic_vector(31 downto 0) := x"00010000";
    constant DMIHARDRESET : std_logic_vector(31 downto 0) := x"00020000";

    -- Pins driven by the debugger
    type jtag_t is record
        tck : std_logic;
        tms : std_logic;
        tdi : std_logic;
    end record;

    constant JTAG_IDLE : jtag_t := (
        tck => '0',
        tms => '1',
        tdi => '0'
    );

    -- TCK cycles to wait in Pause-DR after each bit of a scan
    type pause_t is array (0 to 63) of natural;
    constant NO_PAUSE : pause_t := (others => 0);

    -- TCK cycles with constant inputs; half is half a TCK period
    procedure tck_run(
        signal jtag : inout jtag_t;
        half        : in    time;
        tms         : in    std_logic;
        n           : in    natural := 1;
        tdi         : in    std_logic := '0');

    -- Goes to Run-Test/Idle from any state, through Test-Logic-Reset
    procedure tap_reset(
        signal jtag : inout jtag_t;
        half        : in    time);

    -- Scans from and to Run-Test/Idle, lowest bit first, up to 64 bits
    procedure scan_ir(
        signal jtag : inout jtag_t;
        signal tdo  : in    std_logic;
        half        : in    time;
        din         : in    std_logic_vector(4 downto 0);
        dout        : out   std_logic_vector(4 downto 0));
    procedure scan_dr(
        signal jtag : inout jtag_t;
        signal tdo  : in    std_logic;
        half        : in    time;
        din         : in    std_logic_vector;
        dout        : out   std_logic_vector;
        pause       : in    pause_t := NO_PAUSE);

end package dbg_bfm_pkg;

package body dbg_bfm_pkg is

    -- === Debug module registers ===
    -- Control word
    function dmcontrol_word(
        hart : natural;
        bits : std_logic_vector(31 downto 0) := x"00000000")
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := bits;
    begin
        v(25 downto 16) := std_logic_vector(to_unsigned(hart, 10));
        v(0) := '1';
        return v;
    end function;

    -- === DMI port ===
    -- Holds the request until it is accepted, then waits for the response
    procedure dmi_access(
        signal clk : in    std_logic;
        signal req : inout dmi_req_t;
        signal rsp : in    dmi_rsp_t;
        op         : in    std_logic_vector(1 downto 0);
        addr       : in    natural;
        wdata      : in    std_logic_vector(31 downto 0);
        rop        : out   std_logic_vector(1 downto 0);
        rdata      : out   std_logic_vector(31 downto 0);
        limit      : in    natural := 2000) is
        variable accepted : boolean := false;
    begin
        rop   := RSP_BUSY;
        rdata := (rdata'range => '0');
        wait until falling_edge(clk);
        req.addr  <= std_logic_vector(to_unsigned(addr, 7));
        req.data  <= wdata;
        req.op    <= op;
        req.valid <= '1';
        for i in 0 to limit loop
            wait until falling_edge(clk);
            accepted := rsp.ready = '1';
            exit when accepted;
        end loop;
        req.valid <= '0';
        req.op    <= OP_NOP;
        if not accepted then
            return;
        end if;
        for i in 0 to limit loop
            wait until falling_edge(clk);
            if rsp.valid = '1' then
                rop   := rsp.op;
                rdata := rsp.data;
                return;
            end if;
        end loop;
    end procedure;

    -- === JTAG pins ===
    -- Some cycles
    procedure tck_run(
        signal jtag : inout jtag_t;
        half        : in    time;
        tms         : in    std_logic;
        n           : in    natural := 1;
        tdi         : in    std_logic := '0') is
    begin
        for i in 1 to n loop
            jtag.tms <= tms;
            jtag.tdi <= tdi;
            wait for half;
            jtag.tck <= '1';
            wait for half;
            jtag.tck <= '0';
        end loop;
    end procedure;

    -- Five cycles with TMS high reach Test-Logic-Reset from every state
    procedure tap_reset(
        signal jtag : inout jtag_t;
        half        : in    time) is
    begin
        tck_run(jtag, half, '1', 5);
        tck_run(jtag, half, '0');
    end procedure;

    -- Shifts all bits from a shift state, reading TDO just before each rising edge, then to Exit1
    procedure shift_bits(
        signal jtag : inout jtag_t;
        signal tdo  : in    std_logic;
        half        : in    time;
        din         : in    std_logic_vector;
        dout        : out   std_logic_vector;
        pause       : in    pause_t) is
        variable d     : std_logic_vector(din'length - 1 downto 0) := din;
        variable q     : std_logic_vector(din'length - 1 downto 0);
        variable leave : boolean;
    begin
        for i in 0 to d'high loop
            leave := i < d'high and pause(i) > 0;
            jtag.tms <= '0';
            if leave or i = d'high then
                jtag.tms <= '1';
            end if;
            jtag.tdi <= d(i);
            wait for half;
            q(i) := tdo;
            jtag.tck <= '1';
            wait for half;
            jtag.tck <= '0';

            -- Through the pause state and back
            if leave then
                tck_run(jtag, half, '0', pause(i));
                tck_run(jtag, half, '1');
                tck_run(jtag, half, '0');
            end if;
        end loop;
        dout := q;
    end procedure;

    -- Scan of the instruction register
    procedure scan_ir(
        signal jtag : inout jtag_t;
        signal tdo  : in    std_logic;
        half        : in    time;
        din         : in    std_logic_vector(4 downto 0);
        dout        : out   std_logic_vector(4 downto 0)) is
    begin
        -- Select-DR, Select-IR, Capture-IR, Shift-IR
        tck_run(jtag, half, '1', 2);
        tck_run(jtag, half, '0', 2);
        shift_bits(jtag, tdo, half, din, dout, NO_PAUSE);

        -- Update-IR, Run-Test/Idle
        tck_run(jtag, half, '1');
        tck_run(jtag, half, '0');
    end procedure;

    -- Scan of a data register
    procedure scan_dr(
        signal jtag : inout jtag_t;
        signal tdo  : in    std_logic;
        half        : in    time;
        din         : in    std_logic_vector;
        dout        : out   std_logic_vector;
        pause       : in    pause_t := NO_PAUSE) is
    begin
        -- Select-DR, Capture-DR, Shift-DR
        tck_run(jtag, half, '1');
        tck_run(jtag, half, '0', 2);
        shift_bits(jtag, tdo, half, din, dout, pause);

        -- Update-DR, Run-Test/Idle
        tck_run(jtag, half, '1');
        tck_run(jtag, half, '0');
    end procedure;

end package body dbg_bfm_pkg;
