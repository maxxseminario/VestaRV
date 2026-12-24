-- Debug Module, one per chip: DMI registers, per-hart run control, abstract commands, two-word program buffer and
-- halt groups.
-- An mp_arbiter master, because an abstract command is code the halted hart runs from the shared window.
-- No system bus access and no triggers; with ENABLE_DEBUG false every output is tied off.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity debug_module is
    generic (
        ENABLE_DEBUG : boolean := false;
        NHARTS       : natural := 4;
        SH_AW        : natural := 15;

        -- Addresses of the debug memory in the shared window
        DATA0_ADDR   : std_logic_vector(31 downto 0) := x"00010680";
        FLAGS_ADDR   : std_logic_vector(31 downto 0) := x"00010700";
        ENTRY_ADDR   : std_logic_vector(31 downto 0) := x"00010780"
    );
    port (
        clk    : in  std_logic;
        resetn : in  std_logic;

        -- Debug module interface (DMI)
        dmi_req_valid : in  std_logic := '0';
        dmi_req_op    : in  std_logic_vector(1 downto 0) := "00";
        dmi_req_addr  : in  std_logic_vector(6 downto 0) := (others => '0');
        dmi_req_data  : in  std_logic_vector(31 downto 0) := (others => '0');
        dmi_req_ready : out std_logic;
        dmi_rsp_valid : out std_logic;
        dmi_rsp_data  : out std_logic_vector(31 downto 0);
        dmi_rsp_op    : out std_logic_vector(1 downto 0);

        -- Halt control and state of the harts
        dbg_haltreq      : out std_logic_vector(NHARTS-1 downto 0);
        dbg_resethaltreq : out std_logic_vector(NHARTS-1 downto 0);
        dbg_halted       : in  std_logic_vector(NHARTS-1 downto 0) := (others => '0');
        hart_unavail     : in  std_logic_vector(NHARTS-1 downto 0) := (others => '0');

        -- Shared bus master
        m_req   : out std_logic;
        m_we    : out std_logic_vector(3 downto 0);
        m_addr  : out std_logic_vector(SH_AW-1 downto 0);
        m_wdata : out std_logic_vector(31 downto 0);
        m_gnt   : in  std_logic := '0';
        m_done  : in  std_logic := '0';
        m_rdata : in  std_logic_vector(31 downto 0) := (others => '0')
    );
end entity;

architecture rtl of debug_module is
    -- === Constants ===
    -- Byte address to shared-window word address
    function w(a : std_logic_vector(31 downto 0)) return integer is
    begin
        return to_integer(unsigned(a(SH_AW+1 downto 2)));
    end function;

    -- Word addresses of the debug memory
    constant W_DATA0     : integer := w(DATA0_ADDR);
    constant W_PROGBUF0  : integer := w(DATA0_ADDR) + 1;
    constant W_PROGBUF1  : integer := w(DATA0_ADDR) + 2;
    constant W_IMPLICIT  : integer := w(DATA0_ADDR) + 3;
    constant W_PBSTUB    : integer := w(DATA0_ADDR) + 4;
    constant W_PB_LEAVE  : integer := W_PBSTUB + 3;
    constant W_FLAGS0    : integer := w(FLAGS_ADDR);
    constant W_ENTRY     : integer := w(ENTRY_ADDR);
    constant TRAMP_WORDS : integer := 40;
    constant W_ABST      : integer := W_ENTRY + TRAMP_WORDS;
    constant W_EPILOG    : integer := W_ENTRY + 48;

    -- Every word the master may touch: a read outside this band could claim a mutex.
    constant W_BAND_LO : integer := W_DATA0;
    constant W_BAND_HI : integer := W_ENTRY + 63;

    -- Flag values exchanged with the harts
    constant TOK_HALTED : integer := 1;
    constant TOK_RESUME : integer := 2;
    constant TOK_GO     : integer := 4;
    constant TOK_DONE   : integer := 12;
    constant TOK_PBDONE : integer := 8;

    -- Debug register addresses
    constant A_DATA0      : std_logic_vector(6 downto 0) := "0000100";
    constant A_DMCONTROL  : std_logic_vector(6 downto 0) := "0010000";
    constant A_DMSTATUS   : std_logic_vector(6 downto 0) := "0010001";
    constant A_HARTINFO   : std_logic_vector(6 downto 0) := "0010010";
    constant A_HALTSUM1   : std_logic_vector(6 downto 0) := "0010011";
    constant A_ABSTRACTCS : std_logic_vector(6 downto 0) := "0010110";
    constant A_COMMAND    : std_logic_vector(6 downto 0) := "0010111";
    constant A_ABSTAUTO   : std_logic_vector(6 downto 0) := "0011000";
    constant A_PROGBUF0   : std_logic_vector(6 downto 0) := "0100000";
    constant A_PROGBUF1   : std_logic_vector(6 downto 0) := "0100001";
    constant A_DMCS2      : std_logic_vector(6 downto 0) := "0110010";
    constant A_SBCS       : std_logic_vector(6 downto 0) := "0111000";
    constant A_HALTSUM0   : std_logic_vector(6 downto 0) := "1000000";

    -- DMI response codes
    constant OP_OK   : std_logic_vector(1 downto 0) := "00";
    constant OP_FAIL : std_logic_vector(1 downto 0) := "10";

    -- Abstract command errors
    constant ERR_NONE    : std_logic_vector(2 downto 0) := "000";
    constant ERR_BUSY    : std_logic_vector(2 downto 0) := "001";
    constant ERR_NOTSUP  : std_logic_vector(2 downto 0) := "010";
    constant ERR_EXCEPT  : std_logic_vector(2 downto 0) := "011";
    constant ERR_HALTRES : std_logic_vector(2 downto 0) := "100";
    constant ERR_OTHER   : std_logic_vector(2 downto 0) := "111";

    -- Longest wait for a hart
    constant POLL_LIMIT : integer := 65535;

    -- === Signal declarations ===
    -- Debug register state
    signal dmactive    : std_logic;
    signal haltreq_r   : std_logic;
    signal hartsel_r   : std_logic_vector(9 downto 0);
    signal rsthalt_r   : std_logic_vector(NHARTS-1 downto 0);
    signal resumeack_r : std_logic_vector(NHARTS-1 downto 0);
    signal havereset_r : std_logic_vector(NHARTS-1 downto 0);
    signal cmderr_r    : std_logic_vector(2 downto 0);
    signal busy_r      : std_logic;
    signal auto_data_r : std_logic;
    signal auto_pb_r   : std_logic_vector(1 downto 0);
    signal auto_pend   : std_logic;

    -- Halt groups
    type grp_t is array (0 to NHARTS-1) of std_logic_vector(2 downto 0);
    signal grp_r    : grp_t;
    signal grp_pend : std_logic_vector(NHARTS-1 downto 0);

    -- Selected hart
    signal sel_idx     : integer range 0 to 1023;
    signal sel_safe    : integer range 0 to 1023;
    signal sel_exists  : std_logic;
    signal sel_unavail : std_logic;
    signal sel_halted  : std_logic;
    signal sel_running : std_logic;

    -- State changes and pending requests of each hart
    signal halted_d    : std_logic_vector(NHARTS-1 downto 0);
    signal unavail_d   : std_logic_vector(NHARTS-1 downto 0);
    signal resume_pend : std_logic_vector(NHARTS-1 downto 0);
    signal want_halt   : std_logic_vector(NHARTS-1 downto 0);
    signal rst_edge    : std_logic_vector(NHARTS-1 downto 0);
    signal halt_edge   : std_logic_vector(NHARTS-1 downto 0);
    signal resumed     : std_logic_vector(NHARTS-1 downto 0);

    -- Shared bus master
    type m_state_t is (
        MS_IDLE,
        MS_REQ,
        MS_CAP,
        MS_GAP
    );
    signal m_state  : m_state_t;
    signal m_req_r  : std_logic;
    signal m_we_r   : std_logic_vector(3 downto 0);
    signal m_addr_r : std_logic_vector(SH_AW-1 downto 0);
    signal m_wd_r   : std_logic_vector(31 downto 0);
    signal m_rd_r   : std_logic_vector(31 downto 0);
    signal m_start  : std_logic;
    signal m_ack    : std_logic;
    signal m_go_we  : std_logic_vector(3 downto 0);
    signal m_go_a   : integer range 0 to 2**20-1;
    signal m_go_d   : std_logic_vector(31 downto 0);

    -- Command sequencer
    type s_state_t is (
        S_IDLE,
        S_PROXY,
        S_PROXY_RSP,
        S_TRAMP,
        S_EPI,
        S_BODY,
        S_IMPL,
        S_GO,
        S_POLL,
        S_FIN,
        S_WAITH,
        S_RESUME,
        S_RESWAIT
    );
    signal s_state    : s_state_t;
    signal step       : integer range 0 to 63;
    signal epi_done   : std_logic;
    signal tramp_arm  : std_logic;
    signal tramp_halt : std_logic;
    signal cmd_r      : std_logic_vector(31 downto 0);
    signal cmd_hart   : integer range 0 to 1023;

    -- DMI response and sequencer status
    constant RSP_HOLD_CYCLES : integer := 7;

    signal rsp_valid_r : std_logic;
    signal rsp_data_r  : std_logic_vector(31 downto 0);
    signal rsp_op_r    : std_logic_vector(1 downto 0);
    signal ready_r     : std_logic;
    signal mst_free    : std_logic;
    signal rsp_hold    : integer range 0 to RSP_HOLD_CYCLES;
    signal rsp_arm     : std_logic;
    signal pend_wr     : std_logic;
    signal res_hart    : integer range 0 to 1023;
    signal res_busy    : std_logic;
    signal waith_go    : std_logic;
    signal poll_to     : integer range 0 to POLL_LIMIT;
    signal flag_hart   : integer range 0 to 1023;
    signal timed_out   : std_logic;
    signal resume_drop : std_logic;

    -- Bus accesses of the current state, and the start of the next one
    signal words : integer range 0 to TRAMP_WORDS;
    signal send  : std_logic;

    -- Decode of the DMI request accepted this cycle.
    signal dmi_take   : std_logic;
    signal dmi_write  : std_logic;
    signal ctl_write  : std_logic;
    signal dm_reset   : std_logic;
    signal proxy_req  : std_logic;
    signal proxy_go   : std_logic;
    signal cmd_write  : std_logic;
    signal cmd_auto   : std_logic;
    signal cmd_go     : std_logic;
    signal cmd_word   : std_logic_vector(31 downto 0);
    signal cmd_err    : std_logic_vector(2 downto 0);
    signal proxy_auto : std_logic;

    -- === Code run by a halted hart ===
    -- Registers used by the code
    constant R_S0          : integer := 8;
    constant R_S1          : integer := 9;
    constant CSR_DSCRATCH0 : integer := 16#7B2#;
    constant CSR_DSCRATCH1 : integer := 16#7B3#;
    constant CSR_MHARTID   : integer := 16#F14#;

    -- Integer to a fixed-width field
    function u32(n : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_signed(n, 32));
    end function;
    function u5(n : integer) return std_logic_vector is
    begin
        return u32(n)(4 downto 0);
    end function;
    function u12(n : integer) return std_logic_vector is
    begin
        return u32(n)(11 downto 0);
    end function;
    function u20(n : integer) return std_logic_vector is
    begin
        return u32(n)(19 downto 0);
    end function;

    -- Instruction encoders
    function i_lui(
        rd    : integer;
        imm20 : integer) return std_logic_vector is
    begin
        return u20(imm20) & u5(rd) & "0110111";
    end function;
    function i_addi(
        rd  : integer;
        rs1 : integer;
        imm : integer) return std_logic_vector is
    begin
        return u12(imm) & u5(rs1) & "000" & u5(rd) & "0010011";
    end function;
    function i_slli(
        rd  : integer;
        rs1 : integer;
        sh  : integer) return std_logic_vector is
    begin
        return "0000000" & u5(sh) & u5(rs1) & "001" & u5(rd) & "0010011";
    end function;
    function i_add(
        rd  : integer;
        rs1 : integer;
        rs2 : integer) return std_logic_vector is
    begin
        return "0000000" & u5(rs2) & u5(rs1) & "000" & u5(rd) & "0110011";
    end function;
    function i_lw(
        rd  : integer;
        rs1 : integer;
        off : integer) return std_logic_vector is
    begin
        return u12(off) & u5(rs1) & "010" & u5(rd) & "0000011";
    end function;
    function i_sw(
        rs2 : integer;
        rs1 : integer;
        off : integer) return std_logic_vector is
        variable o : std_logic_vector(11 downto 0) := u12(off);
    begin
        return o(11 downto 5) & u5(rs2) & u5(rs1) & "010" & o(4 downto 0) & "0100011";
    end function;
    function i_jal(
        rd  : integer;
        off : integer) return std_logic_vector is
        variable o : std_logic_vector(20 downto 0) := u32(off)(20 downto 0);
    begin
        return o(20) & o(10 downto 1) & o(11) & o(19 downto 12) & u5(rd) & "1101111";
    end function;
    function i_csrr(
        rd  : integer;
        csr : integer) return std_logic_vector is
    begin
        return u12(csr) & u5(0) & "010" & u5(rd) & "1110011";
    end function;
    function i_csrw(
        csr : integer;
        rs1 : integer) return std_logic_vector is
    begin
        return u12(csr) & u5(rs1) & "001" & u5(0) & "1110011";
    end function;

    -- Ends a command
    constant I_EBREAK : std_logic_vector(31 downto 0) := x"00100073";

    -- Data offsets from the base address
    constant HI20     : integer := to_integer(unsigned(DATA0_ADDR(31 downto 12)));
    constant OFF_BASE : integer := HI20 * 4096;
    constant O_DATA0  : integer := to_integer(unsigned(DATA0_ADDR)) - OFF_BASE;
    constant O_FLAGS  : integer := to_integer(unsigned(FLAGS_ADDR)) - OFF_BASE;
    constant O_MIRROR0: integer := 16#6F0#;
    constant O_MIRROR1: integer := 16#6F4#;

    type word_arr is array (natural range <>) of std_logic_vector(31 downto 0);
    -- DONE is stored before the ebreak, so an exception in the body leaves GO behind and is reported.
    constant EPILOGUE : word_arr(0 to 8) := (
        0 => i_csrr(R_S0, CSR_MHARTID),
        1 => i_slli(R_S0, R_S0, 2),
        2 => i_lui (R_S1, HI20),
        3 => i_add (R_S0, R_S0, R_S1),
        4 => i_addi(R_S1, 0, TOK_DONE),
        5 => i_sw  (R_S1, R_S0, O_FLAGS),
        6 => i_csrr(R_S1, CSR_DSCRATCH1),
        7 => i_csrr(R_S0, CSR_DSCRATCH0),
        8 => I_EBREAK
    );

    -- Implicit ebreak after the program buffer
    constant I_IMPLICIT : std_logic_vector(31 downto 0) :=
        i_jal(0, (W_PB_LEAVE - W_IMPLICIT) * 4);

    -- Restores s0 and s1, then enters the program buffer
    constant PB_ENTER : word_arr(0 to 2) := (
        0 => i_csrr(R_S0, CSR_DSCRATCH0),
        1 => i_csrr(R_S1, CSR_DSCRATCH1),
        2 => i_jal (0, (W_PROGBUF0 - (W_PBSTUB + 2)) * 4)
    );

    -- Saves s0/s1 to dscratch before it clobbers them to publish PBDONE.
    constant PB_LEAVE : word_arr(0 to 10) := (
        0  => i_csrw(CSR_DSCRATCH0, R_S0),
        1  => i_csrw(CSR_DSCRATCH1, R_S1),
        2  => i_csrr(R_S1, CSR_MHARTID),
        3  => i_slli(R_S1, R_S1, 2),
        4  => i_lui (R_S0, HI20),
        5  => i_add (R_S0, R_S0, R_S1),
        6  => i_addi(R_S1, 0, TOK_PBDONE),
        7  => i_sw  (R_S1, R_S0, O_FLAGS),
        8  => i_csrr(R_S1, CSR_DSCRATCH1),
        9  => i_csrr(R_S0, CSR_DSCRATCH0),
        10 => I_EBREAK
    );

    -- Jumps that replace an ebreak in the program buffer
    constant I_PB0_JAL : std_logic_vector(31 downto 0) :=
        i_jal(0, (W_PB_LEAVE - W_PROGBUF0) * 4);
    constant I_PB1_JAL : std_logic_vector(31 downto 0) :=
        i_jal(0, (W_PB_LEAVE - W_PROGBUF1) * 4);

    -- A copy of software/dbg_trampoline/dbg_trampoline.S, checked against it: never edit by hand.
    constant TRAMP : word_arr(0 to TRAMP_WORDS-1) := (
        0  => x"7B241073",
        1  => x"7B349073",
        2  => x"F14024F3",
        3  => x"00249493",
        4  => x"00010437",
        5  => x"00940433",
        6  => x"70042483",
        7  => x"0044F493",
        8  => x"00048E63",
        9  => x"000104B7",
        10 => x"6F04A483",
        11 => x"7B249073",
        12 => x"000104B7",
        13 => x"6F44A483",
        14 => x"7B349073",
        15 => x"00100493",
        16 => x"70942023",
        17 => x"70042483",
        18 => x"FFC48493",
        19 => x"00048E63",
        20 => x"00248493",
        21 => x"02048663",
        22 => x"04000493",
        23 => x"FFF48493",
        24 => x"FE049EE3",
        25 => x"FE1FF06F",
        26 => x"000104B7",
        27 => x"7B202473",
        28 => x"6E84A823",
        29 => x"7B302473",
        30 => x"6E84AA23",
        31 => x"0240006F",
        32 => x"7B3024F3",
        33 => x"7B202473",
        34 => x"7B200073",
        35 => x"00000013",
        36 => x"00000013",
        37 => x"00000013",
        38 => x"00000013",
        39 => x"00000013"
    );

    -- Code of the current command
    signal body_w : word_arr(0 to 7);
begin
    -- === Debug disabled ===
    -- Ties off every output
    gen_dm_off: if not ENABLE_DEBUG generate
        dmi_req_ready    <= '0';
        dmi_rsp_valid    <= '0';
        dmi_rsp_data     <= (others => '0');
        dmi_rsp_op       <= OP_FAIL;
        dbg_haltreq      <= (others => '0');
        dbg_resethaltreq <= (others => '0');
        m_req            <= '0';
        m_we             <= (others => '0');
        m_addr           <= (others => '0');
        m_wdata          <= (others => '0');
    end generate;

    gen_dm: if ENABLE_DEBUG generate
        -- === Hart selection ===
        -- Selected hart and its state
        sel_idx     <= to_integer(unsigned(hartsel_r));
        sel_exists  <= '1' when sel_idx < NHARTS else '0';
        sel_safe    <= sel_idx when sel_idx < NHARTS else 0;
        sel_unavail <= hart_unavail(sel_safe) and sel_exists;
        sel_halted  <= sel_exists and not sel_unavail and dbg_halted(sel_safe);
        sel_running <= sel_exists and not sel_unavail and not dbg_halted(sel_safe);

        -- State changes of each hart
        rst_edge    <= (not hart_unavail) and unavail_d;
        halt_edge   <= dbg_halted and not halted_d;
        resumed     <= (not dbg_halted) and halted_d and resume_pend;

        -- Halt request from the debugger or a halt group
        gen_hw: for h in 0 to NHARTS-1 generate
            want_halt(h) <= grp_pend(h) or (haltreq_r and dmactive) when h = sel_idx else grp_pend(h);
        end generate;
        gen_hq: for h in 0 to NHARTS-1 generate
            dbg_haltreq(h) <= want_halt(h) and not dbg_halted(h);
        end generate;
        dbg_resethaltreq <= rsthalt_r;

        -- === Shared bus master ===
        -- Registered bus outputs
        m_req   <= m_req_r;
        m_we    <= m_we_r;
        m_addr  <= m_addr_r;
        m_wdata <= m_wd_r;

        -- Runs one bus access at a time
        master_proc: process (clk, resetn)
        begin
            if resetn = '0' then
                m_state  <= MS_IDLE;
                m_req_r  <= '0';
                m_we_r   <= (others => '0');
                m_addr_r <= (others => '0');
                m_wd_r   <= (others => '0');
                m_rd_r   <= (others => '0');
                m_ack    <= '0';
            elsif rising_edge(clk) then
                m_ack <= '0';
                case m_state is
                    when MS_IDLE =>
                        if m_start = '1' then
                            assert m_go_a >= W_BAND_LO and m_go_a <= W_BAND_HI
                                report "debug_module: master address outside the claimed debug band (mutex-page guard)"
                                severity failure;
                            m_we_r   <= m_go_we;
                            m_addr_r <= std_logic_vector(to_unsigned(m_go_a, SH_AW));
                            m_wd_r   <= m_go_d;
                            m_req_r  <= '1';
                            m_state  <= MS_REQ;
                        end if;
                    when MS_REQ =>
                        if m_done = '1' then
                            m_rd_r  <= m_rdata;
                            m_state <= MS_CAP;
                        end if;
                    when MS_CAP =>
                        m_req_r <= '0';
                        m_state <= MS_GAP;
                    when MS_GAP =>
                        m_ack   <= '1';
                        m_state <= MS_IDLE;
                end case;
            end if;
        end process;

        -- === Abstract command code ===
        -- Builds the instructions of the current command
        body_proc: process (cmd_r)
            variable regno : integer;
            variable isgpr : boolean;
            variable n     : integer;
        begin
            body_w <= (others => i_addi(0, 0, 0));
            regno  := to_integer(unsigned(cmd_r(15 downto 0)));
            isgpr  := regno >= 16#1000# and regno <= 16#101F#;
            n      := regno - 16#1000#;

            -- No register transfer
            if cmd_r(17) = '0' then
                if cmd_r(18) = '1' then
                    body_w(0) <= i_jal(0, (W_PBSTUB - W_ABST) * 4);
                else
                    body_w(0) <= i_jal(0, (W_EPILOG - W_ABST) * 4);
                end if;
            else
                -- Register read: stores the value in data0
                if cmd_r(16) = '0' then
                    if isgpr and n /= R_S0 and n /= R_S1 then
                        body_w(0) <= i_lui(R_S1, HI20);
                        body_w(1) <= i_sw(n, R_S1, O_DATA0);
                    else
                        if isgpr and n = R_S0 then
                            body_w(0) <= i_csrr(R_S0, CSR_DSCRATCH0);
                        elsif isgpr then
                            body_w(0) <= i_csrr(R_S0, CSR_DSCRATCH1);
                        else
                            body_w(0) <= i_csrr(R_S0, regno);
                        end if;
                        body_w(1) <= i_lui(R_S1, HI20);
                        body_w(2) <= i_sw(R_S0, R_S1, O_DATA0);
                    end if;
                else
                    -- Register write: loads the value from data0
                    body_w(0) <= i_lui(R_S1, HI20);
                    body_w(1) <= i_lw(R_S0, R_S1, O_DATA0);
                    -- A write to s0 or s1 must also update the trampoline's mirror, or the next re-entry reverts it.
                    if isgpr and n = R_S0 then
                        body_w(2) <= i_csrw(CSR_DSCRATCH0, R_S0);
                        body_w(3) <= i_sw(R_S0, R_S1, O_MIRROR0);
                    elsif isgpr and n = R_S1 then
                        body_w(2) <= i_csrw(CSR_DSCRATCH1, R_S0);
                        body_w(3) <= i_sw(R_S0, R_S1, O_MIRROR1);
                    elsif isgpr then
                        body_w(1) <= i_lw(n, R_S1, O_DATA0);
                    else
                        body_w(2) <= i_csrw(regno, R_S0);
                    end if;
                end if;

                -- Continues with the program buffer or the end
                if cmd_r(18) = '1' then
                    body_w(4) <= i_jal(0, (W_PBSTUB - (W_ABST + 4)) * 4);
                else
                    body_w(4) <= i_jal(0, (W_EPILOG - (W_ABST + 4)) * 4);
                end if;
            end if;
        end process;

        -- === DMI requests ===
        -- Response outputs
        dmi_req_ready <= ready_r;
        dmi_rsp_valid <= rsp_valid_r;
        dmi_rsp_data  <= rsp_data_r;
        dmi_rsp_op    <= rsp_op_r;

        -- Accepts and decodes a request
        mst_free  <= '1' when s_state = S_IDLE else '0';
        dmi_take  <= '1' when dmi_req_valid = '1' and rsp_hold = 0 and rsp_arm = '0'
                              and s_state /= S_PROXY and s_state /= S_PROXY_RSP and s_state /= S_TRAMP else '0';
        dmi_write <= dmi_take when dmi_req_op = "10" else '0';
        ctl_write <= dmi_write when dmi_req_addr = A_DMCONTROL else '0';
        dm_reset  <= '1' when ctl_write = '1' and dmi_req_data(0) = '0' else '0';

        -- data0 and progbuf live in shared memory, so the sequencer proxies the access.
        proxy_req <= dmi_take when dmi_req_addr = A_DATA0 or dmi_req_addr = A_PROGBUF0
                                   or dmi_req_addr = A_PROGBUF1 else '0';
        proxy_go  <= proxy_req and mst_free;

        -- Whether abstractauto repeats the command after this access
        proxy_auto <= auto_data_r  when dmi_req_addr = A_DATA0 else
                      auto_pb_r(0) when dmi_req_addr = A_PROGBUF0 else
                      auto_pb_r(1);

        -- A command comes from a write to `command`, or from abstractauto once its proxied access is done.
        cmd_write <= dmi_write when dmi_req_addr = A_COMMAND and cmderr_r = ERR_NONE else '0';
        cmd_auto  <= auto_pend when s_state = S_PROXY_RSP and cmderr_r = ERR_NONE else '0';
        cmd_word  <= dmi_req_data when cmd_write = '1' else cmd_r;
        cmd_err   <= ERR_NONE    when cmd_write = '0' and cmd_auto = '0' else
                     ERR_BUSY    when cmd_write = '1' and busy_r = '1' else
                     ERR_NOTSUP  when cmd_word(31 downto 24) /= x"00" or cmd_word(22 downto 20) /= "010" else
                     ERR_HALTRES when sel_halted = '0' else
                     ERR_BUSY    when cmd_write = '1' and mst_free = '0' else
                     ERR_NONE;
        cmd_go    <= cmd_write or cmd_auto when cmd_err = ERR_NONE else '0';

        -- Hart whose flag is polled
        flag_hart   <= cmd_hart when waith_go = '1' else res_hart;
        -- Only between polls: a read still in flight would answer the next master request.
        timed_out   <= '1' when (s_state = S_WAITH or s_state = S_POLL)
                                and m_ack = '0' and step = 0 and poll_to >= POLL_LIMIT else '0';
        resume_drop <= '1' when (s_state = S_WAITH and waith_go = '0' and timed_out = '1')
                                or (s_state = S_RESWAIT and poll_to >= POLL_LIMIT) else '0';

        -- === Debug registers ===
        -- DMI handshake and register reads.
        rsp_proc: process (clk, resetn)
            variable rsp  : std_logic_vector(31 downto 0);
            variable load : boolean;
        begin
            if resetn = '0' then
                rsp_valid_r <= '0';
                rsp_data_r  <= (others => '0');
                rsp_op_r    <= OP_OK;
                pend_wr     <= '0';
                ready_r     <= '0';
                rsp_hold    <= 0;
                rsp_arm     <= '0';
            elsif rising_edge(clk) then
                ready_r <= dmi_take;
                rsp_arm <= '0';

                -- Holds the response valid for a while
                if rsp_arm = '1' then
                    rsp_valid_r <= '1';
                    rsp_hold    <= RSP_HOLD_CYCLES;
                end if;
                if rsp_hold > 0 then
                    rsp_hold <= rsp_hold - 1;
                    if rsp_hold = 1 then
                        rsp_valid_r <= '0';
                    end if;
                end if;

                -- Response to a memory access
                if s_state = S_PROXY_RSP then
                    rsp_arm    <= '1';
                    rsp_op_r   <= OP_OK;
                    rsp_data_r <= m_rd_r;
                    if pend_wr = '1' then
                        rsp_data_r <= (others => '0');
                    end if;

                -- Response to a register access
                elsif dmi_take = '1' then
                    pend_wr  <= dmi_write;
                    rsp_arm  <= not proxy_go;
                    rsp_op_r <= OP_OK;
                    rsp      := (others => '0');
                    load     := dmi_write = '0';  -- a write to a writable register leaves rsp_data_r alone
                    case dmi_req_addr is
                        when A_DMCONTROL =>
                            rsp(31)           := haltreq_r;
                            rsp(25 downto 16) := hartsel_r;
                            rsp(0)            := dmactive;
                            rsp(3)            := rsthalt_r(sel_safe) and sel_exists;
                        when A_DMSTATUS =>
                            load              := true;
                            rsp(22)           := '1';
                            rsp(19 downto 18) := (others => havereset_r(sel_safe) and sel_exists);
                            rsp(17 downto 16) := (others => resumeack_r(sel_safe) and sel_exists);
                            rsp(15 downto 14) := (others => not sel_exists);
                            rsp(13 downto 12) := (others => sel_unavail);
                            rsp(11 downto 10) := (others => sel_running);
                            rsp(9 downto 8)   := (others => sel_halted);
                            rsp(7 downto 0)   := "10100011";
                        when A_HALTSUM0 =>
                            load                   := true;
                            rsp(NHARTS-1 downto 0) := dbg_halted and not hart_unavail;
                        when A_ABSTRACTCS =>
                            rsp(28 downto 24) := "00010";
                            rsp(12)           := busy_r;
                            rsp(10 downto 8)  := cmderr_r;
                            rsp(3 downto 0)   := "0001";
                        when A_ABSTAUTO =>
                            rsp(17 downto 16) := auto_pb_r;
                            rsp(0)            := auto_data_r;
                        when A_DMCS2 =>
                            if sel_idx < NHARTS then
                                rsp(4 downto 2) := grp_r(sel_idx);
                            end if;
                        when A_COMMAND =>
                            null;
                        -- These must answer zero with success: a failed probe makes a debugger give up on the hart.
                        when A_HARTINFO | A_HALTSUM1 | A_SBCS | A_DATA0 | A_PROGBUF0 | A_PROGBUF1 =>
                            load := true;
                        when others =>
                            load     := true;
                            rsp_op_r <= OP_FAIL;
                    end case;
                    if load and proxy_go = '0' then
                        rsp_data_r <= rsp;
                    end if;
                end if;
            end if;
        end process;

        -- Chip-wide registers that only a DMI write changes.
        dmreg_proc: process (clk, resetn)
        begin
            if resetn = '0' then
                dmactive    <= '0';
                haltreq_r   <= '0';
                hartsel_r   <= (others => '0');
                auto_data_r <= '0';
                auto_pb_r   <= (others => '0');
                grp_r       <= (others => (others => '0'));
            elsif rising_edge(clk) then
                if dm_reset = '1' then
                    dmactive    <= '0';
                    haltreq_r   <= '0';
                    auto_data_r <= '0';
                    auto_pb_r   <= (others => '0');
                elsif ctl_write = '1' then
                    dmactive  <= '1';
                    haltreq_r <= dmi_req_data(31);
                    hartsel_r <= dmi_req_data(25 downto 16);
                elsif dmi_write = '1' and dmi_req_addr = A_ABSTAUTO and busy_r = '0' then
                    auto_data_r <= dmi_req_data(0);
                    auto_pb_r   <= dmi_req_data(17 downto 16);
                elsif dmi_write = '1' and dmi_req_addr = A_DMCS2 and dmi_req_data(1 downto 0) = "10"
                      and sel_idx < NHARTS then
                    grp_r(sel_idx) <= dmi_req_data(4 downto 2);
                end if;
            end if;
        end process;

        -- Per-hart halt, resume and reset tracking. The dmcontrol write comes last, so it wins.
        hart_proc: process (clk, resetn)
            variable hs : integer;
        begin
            if resetn = '0' then
                halted_d    <= (others => '0');
                unavail_d   <= (others => '1');
                havereset_r <= (others => '1');
                resumeack_r <= (others => '0');
                resume_pend <= (others => '0');
                grp_pend    <= (others => '0');
                rsthalt_r   <= (others => '0');
            elsif rising_edge(clk) then
                halted_d  <= dbg_halted;
                unavail_d <= hart_unavail;

                -- Follows halts, resumes and resets of the harts
                for i in 0 to NHARTS-1 loop
                    if halt_edge(i) = '1' then
                        grp_pend(i) <= '0';
                        for j in 0 to NHARTS-1 loop
                            if j /= i and grp_r(i) /= "000" and grp_r(j) = grp_r(i) and dbg_halted(j) = '0' then
                                grp_pend(j) <= '1';
                            end if;
                        end loop;
                    end if;
                    if resumed(i) = '1' then
                        resumeack_r(i) <= '1';
                        resume_pend(i) <= '0';
                    end if;
                    if rst_edge(i) = '1' then
                        havereset_r(i) <= '1';
                    end if;
                end loop;
                if resume_drop = '1' then
                    resume_pend(res_hart) <= '0';
                end if;

                -- Requests from the debugger
                if dm_reset = '1' then
                    -- havereset stays: it reports the harts, which this does not reset.
                    grp_pend    <= (others => '0');
                    resume_pend <= (others => '0');
                    rsthalt_r   <= (others => '0');
                elsif ctl_write = '1' then
                    hs := to_integer(unsigned(dmi_req_data(25 downto 16)));
                    if hs < NHARTS then
                        if dmi_req_data(30) = '1' and dbg_halted(hs) = '1' and hart_unavail(hs) = '0' then
                            resume_pend(hs) <= '1';
                            resumeack_r(hs) <= '0';
                        end if;
                        if dmi_req_data(28) = '1' and rst_edge(hs) = '0' then
                            havereset_r(hs) <= '0';
                        end if;
                        if dmi_req_data(3) = '1' then
                            rsthalt_r(hs) <= '1';
                        elsif dmi_req_data(2) = '1' then
                            rsthalt_r(hs) <= '0';
                        end if;
                    end if;
                end if;
            end if;
        end process;

        -- A DMI access in the same cycle overrides the running command's own error.
        cmderr_proc: process (clk, resetn)
        begin
            if resetn = '0' then
                cmderr_r <= ERR_NONE;
            elsif rising_edge(clk) then
                -- A module reset drops the command (busy_r = 0); its result must not surface later.
                if busy_r = '1' and s_state = S_POLL and m_ack = '1' and m_rd_r = u32(TOK_HALTED) then
                    cmderr_r <= ERR_EXCEPT;
                elsif busy_r = '1' and timed_out = '1' and
                      (s_state = S_POLL or (s_state = S_WAITH and waith_go = '1')) then
                    cmderr_r <= ERR_OTHER;
                end if;

                -- Debugger clears and new errors
                if dm_reset = '1' then
                    cmderr_r <= ERR_NONE;
                elsif dmi_write = '1' and dmi_req_addr = A_ABSTRACTCS and dmi_req_data(10 downto 8) /= "000" then
                    cmderr_r <= cmderr_r and not dmi_req_data(10 downto 8);
                elsif cmderr_r = ERR_NONE and ((proxy_req = '1' and mst_free = '0')
                      or (dmi_write = '1' and dmi_req_addr = A_ABSTAUTO and busy_r = '1')) then
                    cmderr_r <= ERR_BUSY;
                elsif cmd_err /= ERR_NONE then
                    cmderr_r <= cmd_err;
                end if;
            end if;
        end process;

        -- === Command state ===
        -- The accepted command, and the repeat that abstractauto asks for
        cmd_proc: process (clk, resetn)
        begin
            if resetn = '0' then
                cmd_r     <= (others => '0');
                cmd_hart  <= 0;
                busy_r    <= '0';
                auto_pend <= '0';
            elsif rising_edge(clk) then
                if cmd_go = '1' then
                    cmd_r    <= cmd_word;
                    cmd_hart <= sel_safe;
                    busy_r   <= '1';
                elsif dm_reset = '1' or s_state = S_FIN then
                    busy_r <= '0';
                end if;

                if proxy_go = '1' then
                    auto_pend <= proxy_auto;
                elsif dm_reset = '1' or s_state = S_PROXY_RSP then
                    auto_pend <= '0';
                end if;
            end if;
        end process;

        -- Tracks which code the shared memory still needs
        plant_proc: process (clk, resetn)
        begin
            if resetn = '0' then
                tramp_arm  <= '0';
                tramp_halt <= '0';
                epi_done   <= '0';
            elsif rising_edge(clk) then
                -- Armed on the rise only: every poll rewrites dmactive = 1.
                if ctl_write = '1' and dmactive = '0' then
                    tramp_arm <= '1';
                end if;
                for i in 0 to NHARTS-1 loop
                    if halt_edge(i) = '1' then
                        tramp_halt <= '1';
                    end if;
                end loop;
                if s_state = S_EPI and m_ack = '1' and send = '0' then
                    epi_done <= '1';
                end if;

                -- Writing the trampoline settles both requests
                if dm_reset = '1' or (s_state = S_TRAMP and step = 0) then
                    tramp_arm  <= '0';
                    tramp_halt <= '0';
                end if;
                if dm_reset = '1' then
                    epi_done <= '0';
                end if;
            end if;
        end process;

        -- === Bus accesses ===
        -- Number of accesses in each state
        with s_state select words <=
            TRAMP_WORDS when S_TRAMP,
            23          when S_EPI,
            8           when S_BODY,
            1           when S_IMPL | S_WAITH | S_GO | S_POLL | S_RESUME,
            0           when others;

        -- Starts an access as soon as the one before it is done
        send <= '1' when step < words and (step = 0 or m_ack = '1') and timed_out = '0' else '0';

        -- Address and data of each access
        access_proc: process (clk, resetn)
            variable adr   : integer range 0 to 2**20-1;
            variable leave : std_logic_vector(31 downto 0);

            -- Starts a bus write
            procedure master_write(
                adr  : integer;
                data : std_logic_vector(31 downto 0)) is
            begin
                m_go_we <= "1111";
                m_go_a  <= adr;
                m_go_d  <= data;
            end procedure;

            -- Starts a bus read
            procedure master_read(adr : integer) is
            begin
                master_write(adr, x"00000000");
                m_go_we <= "0000";
            end procedure;
        begin
            if resetn = '0' then
                m_start <= '0';
                m_go_we <= (others => '0');
                m_go_a  <= 0;
                m_go_d  <= (others => '0');
            elsif rising_edge(clk) then
                m_start <= send or proxy_go;

                -- Accesses of the sequencer
                if send = '1' then
                    case s_state is
                        when S_TRAMP =>
                            master_write(W_ENTRY + step, TRAMP(step));
                        when S_EPI =>
                            if step <= 8 then
                                master_write(W_EPILOG + step, EPILOGUE(step));
                            elsif step <= 11 then
                                master_write(W_PBSTUB + (step - 9), PB_ENTER(step - 9));
                            else
                                master_write(W_PB_LEAVE + (step - 12), PB_LEAVE(step - 12));
                            end if;
                        when S_IMPL =>
                            master_write(W_IMPLICIT, I_IMPLICIT);
                        when S_BODY =>
                            master_write(W_ABST + step, body_w(step));
                        when S_WAITH =>
                            master_read(W_FLAGS0 + flag_hart);
                        when S_GO =>
                            master_write(W_FLAGS0 + cmd_hart, u32(TOK_GO));
                        when S_POLL =>
                            master_read(W_FLAGS0 + cmd_hart);
                        when S_RESUME =>
                            master_write(W_FLAGS0 + res_hart, u32(TOK_RESUME));
                        when others =>
                            null;
                    end case;
                end if;

                -- Debugger access to data0 or the program buffer
                if proxy_go = '1' then
                    -- An ebreak written to progbuf is stored as a jump to PB_LEAVE.
                    case dmi_req_addr is
                        when A_DATA0 =>
                            adr   := W_DATA0;
                            leave := I_EBREAK;
                        when A_PROGBUF0 =>
                            adr   := W_PROGBUF0;
                            leave := I_PB0_JAL;
                        when others =>
                            adr   := W_PROGBUF1;
                            leave := I_PB1_JAL;
                    end case;
                    if dmi_write = '0' then
                        master_read(adr);
                    elsif dmi_req_data = I_EBREAK then
                        master_write(adr, leave);
                    else
                        master_write(adr, dmi_req_data);
                    end if;
                end if;
            end if;
        end process;

        -- === Command sequencer ===
        -- Order of the command, resume and proxy steps
        main_proc: process (clk, resetn)
            -- Enters a state at its first step
            procedure next_state(s : s_state_t) is
            begin
                step    <= 0;
                s_state <= s;
            end procedure;

            -- A halt since the last plant means the trampoline must be written again first.
            procedure wait_halted(go : std_logic) is
            begin
                waith_go <= go;
                if tramp_halt = '1' then
                    next_state(S_TRAMP);
                else
                    next_state(S_WAITH);
                end if;
            end procedure;
        begin
            if resetn = '0' then
                s_state  <= S_IDLE;
                step     <= 0;
                res_hart <= 0;
                res_busy <= '0';
                waith_go <= '0';
                poll_to  <= 0;
            elsif rising_edge(clk) then
                -- Counts the accesses of the state
                if send = '1' then
                    step <= step + 1;
                end if;

                -- Notes finished resumes
                for i in 0 to NHARTS-1 loop
                    if resumed(i) = '1' then
                        res_busy <= '0';
                    end if;
                end loop;

                -- Counts the wait for a hart
                if (s_state = S_WAITH or s_state = S_POLL or s_state = S_RESWAIT) and poll_to < POLL_LIMIT then
                    poll_to <= poll_to + 1;
                end if;

                case s_state is
                    -- Waits for work, and starts pending resumes
                    when S_IDLE =>
                        if tramp_arm = '1' and dmactive = '1' then
                            next_state(S_TRAMP);
                        elsif res_busy = '0' and cmd_go = '0' and proxy_go = '0' then
                            for i in 0 to NHARTS-1 loop
                                if resume_pend(i) = '1' and dbg_halted(i) = '1' then
                                    res_hart <= i;
                                    res_busy <= '1';
                                    poll_to  <= 0;
                                    wait_halted('0');
                                end if;
                            end loop;
                        end if;

                    -- Waits for the access to data0 or the program buffer
                    when S_PROXY =>
                        if m_ack = '1' then
                            s_state <= S_PROXY_RSP;
                        end if;

                    -- Passes on the result of that access
                    when S_PROXY_RSP =>
                        s_state <= S_IDLE;

                    -- Writes the trampoline to shared memory
                    when S_TRAMP =>
                        if m_ack = '1' and send = '0' then
                            if busy_r = '1' or res_busy = '1' then
                                next_state(S_WAITH);
                            else
                                next_state(S_IDLE);
                            end if;
                        end if;

                    -- Writes the fixed entry and exit code
                    when S_EPI =>
                        if m_ack = '1' and send = '0' then
                            next_state(S_IMPL);
                        end if;

                    -- Writes the implicit ebreak
                    when S_IMPL =>
                        if m_ack = '1' then
                            next_state(S_BODY);
                        end if;

                    -- Writes the command code
                    when S_BODY =>
                        if m_ack = '1' and send = '0' then
                            wait_halted('1');
                        end if;

                    -- Wait for HALTED before writing GO or RESUME: the hart's own late store would overwrite the token.
                    when S_WAITH =>
                        if m_ack = '1' then
                            step <= 0;
                            if m_rd_r = u32(TOK_HALTED) then
                                if waith_go = '1' then
                                    s_state <= S_GO;
                                else
                                    s_state <= S_RESUME;
                                end if;
                            end if;
                        elsif timed_out = '1' then
                            if waith_go = '1' then
                                s_state <= S_FIN;
                            else
                                res_busy <= '0';
                                s_state  <= S_IDLE;
                            end if;
                        end if;

                    -- Tells the hart to run the command
                    when S_GO =>
                        if m_ack = '1' then
                            poll_to <= 0;
                            next_state(S_POLL);
                        end if;

                    -- Waits for the hart to finish
                    when S_POLL =>
                        if m_ack = '1' then
                            if m_rd_r = u32(TOK_DONE)
                               or m_rd_r = u32(TOK_PBDONE)
                               or m_rd_r = u32(TOK_HALTED) then
                                s_state <= S_FIN;
                            else
                                step <= 0;
                            end if;
                        elsif timed_out = '1' then
                            s_state <= S_FIN;
                        end if;

                    -- Ends the command
                    when S_FIN =>
                        next_state(S_IDLE);

                    -- Tells the hart to resume
                    when S_RESUME =>
                        if m_ack = '1' then
                            poll_to <= 0;
                            next_state(S_RESWAIT);
                        end if;

                    -- Waits for the hart to resume
                    when S_RESWAIT =>
                        if resume_pend(res_hart) = '0' or resume_drop = '1' then
                            res_busy <= '0';
                            s_state  <= S_IDLE;
                        end if;
                end case;

                -- Last, because an accepted request overrides what the sequencer chose above.
                if cmd_go = '1' then
                    poll_to <= 0;
                    if epi_done = '1' then
                        next_state(S_IMPL);
                    else
                        next_state(S_EPI);
                    end if;
                elsif proxy_go = '1' then
                    next_state(S_PROXY);
                end if;
            end if;
        end process;
    end generate;
end architecture;
