-- Debug Module, one per chip: DMI registers, per-hart run control, abstract commands, two-word program buffer, halt groups.
-- An mp_arbiter master, because an abstract command is code the halted hart runs from the shared window.
-- No system bus access and no triggers; with ENABLE_DEBUG false every output is tied off.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity debug_module is
    generic (
        ENABLE_DEBUG : boolean := false;
        NHARTS       : natural := 4;
        SH_AW        : natural := 15;
        DATA0_ADDR   : std_logic_vector(31 downto 0) := x"00010680";
        FLAGS_ADDR   : std_logic_vector(31 downto 0) := x"00010700";
        ENTRY_ADDR   : std_logic_vector(31 downto 0) := x"00010780"
    );
    port (
        clk    : in  std_logic;
        resetn : in  std_logic;

        dmi_req_valid : in  std_logic := '0';
        dmi_req_op    : in  std_logic_vector(1 downto 0) := "00";
        dmi_req_addr  : in  std_logic_vector(6 downto 0) := (others => '0');
        dmi_req_data  : in  std_logic_vector(31 downto 0) := (others => '0');
        dmi_req_ready : out std_logic;
        dmi_rsp_valid : out std_logic;
        dmi_rsp_data  : out std_logic_vector(31 downto 0);
        dmi_rsp_op    : out std_logic_vector(1 downto 0);

        dbg_haltreq      : out std_logic_vector(NHARTS-1 downto 0);
        dbg_resethaltreq : out std_logic_vector(NHARTS-1 downto 0);
        dbg_halted       : in  std_logic_vector(NHARTS-1 downto 0) := (others => '0');
        hart_unavail     : in  std_logic_vector(NHARTS-1 downto 0) := (others => '0');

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
    function w(a : std_logic_vector(31 downto 0)) return integer is
    begin
        return conv_integer(a(SH_AW+1 downto 2));
    end function;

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

    constant TOK_HALTED : integer := 1;
    constant TOK_RESUME : integer := 2;
    constant TOK_GO     : integer := 4;
    constant TOK_DONE   : integer := 12;
    constant TOK_PBDONE : integer := 8;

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

    constant OP_OK   : std_logic_vector(1 downto 0) := "00";
    constant OP_FAIL : std_logic_vector(1 downto 0) := "10";

    constant ERR_NONE    : std_logic_vector(2 downto 0) := "000";
    constant ERR_BUSY    : std_logic_vector(2 downto 0) := "001";
    constant ERR_NOTSUP  : std_logic_vector(2 downto 0) := "010";
    constant ERR_EXCEPT  : std_logic_vector(2 downto 0) := "011";
    constant ERR_HALTRES : std_logic_vector(2 downto 0) := "100";
    constant ERR_OTHER   : std_logic_vector(2 downto 0) := "111";

    constant POLL_LIMIT : integer := 65535;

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
    type grp_t is array (0 to NHARTS-1) of std_logic_vector(2 downto 0);
    signal grp_r    : grp_t;
    signal grp_pend : std_logic_vector(NHARTS-1 downto 0);

    signal sel_idx     : integer range 0 to 1023;
    signal sel_safe    : integer range 0 to 1023;
    signal sel_exists  : std_logic;
    signal sel_unavail : std_logic;
    signal sel_halted  : std_logic;
    signal sel_running : std_logic;

    signal halted_d    : std_logic_vector(NHARTS-1 downto 0);
    signal want_halt   : std_logic_vector(NHARTS-1 downto 0);
    signal resume_pend : std_logic_vector(NHARTS-1 downto 0);
    signal unavail_d   : std_logic_vector(NHARTS-1 downto 0);
    signal rst_edge    : std_logic_vector(NHARTS-1 downto 0);

    type m_state_t is (MS_IDLE, MS_REQ, MS_CAP, MS_GAP);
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

    type s_state_t is (S_IDLE, S_PROXY, S_PROXY_RSP, S_TRAMP, S_EPI, S_BODY, S_IMPL,
                       S_GO, S_POLL, S_FIN, S_WAITH, S_RESUME, S_RESWAIT);
    signal s_state    : s_state_t;
    signal step       : integer range 0 to 63;
    signal epi_done   : std_logic;
    signal tramp_arm  : std_logic;
    signal tramp_halt : std_logic;
    signal cmd_r      : std_logic_vector(31 downto 0);
    signal cmd_hart   : integer range 0 to 1023;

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

    constant R_S0          : integer := 8;
    constant R_S1          : integer := 9;
    constant CSR_DSCRATCH0 : integer := 16#7B2#;
    constant CSR_DSCRATCH1 : integer := 16#7B3#;
    constant CSR_MHARTID   : integer := 16#F14#;

    function u5(n : integer) return std_logic_vector is
    begin
        return conv_std_logic_vector(n, 5);
    end function;
    function u12(n : integer) return std_logic_vector is
    begin
        return conv_std_logic_vector(n, 12);
    end function;
    function u20(n : integer) return std_logic_vector is
    begin
        return conv_std_logic_vector(n, 20);
    end function;

    function i_lui(rd : integer; imm20 : integer) return std_logic_vector is
    begin
        return u20(imm20) & u5(rd) & "0110111";
    end function;
    function i_addi(rd, rs1, imm : integer) return std_logic_vector is
    begin
        return u12(imm) & u5(rs1) & "000" & u5(rd) & "0010011";
    end function;
    function i_slli(rd, rs1, sh : integer) return std_logic_vector is
    begin
        return "0000000" & u5(sh) & u5(rs1) & "001" & u5(rd) & "0010011";
    end function;
    function i_add(rd, rs1, rs2 : integer) return std_logic_vector is
    begin
        return "0000000" & u5(rs2) & u5(rs1) & "000" & u5(rd) & "0110011";
    end function;
    function i_lw(rd, rs1, off : integer) return std_logic_vector is
    begin
        return u12(off) & u5(rs1) & "010" & u5(rd) & "0000011";
    end function;
    function i_sw(rs2, rs1, off : integer) return std_logic_vector is
        variable o : std_logic_vector(11 downto 0) := u12(off);
    begin
        return o(11 downto 5) & u5(rs2) & u5(rs1) & "010" & o(4 downto 0) & "0100011";
    end function;
    function i_jal(rd, off : integer) return std_logic_vector is
        variable o : std_logic_vector(20 downto 0) := conv_std_logic_vector(off, 21);
    begin
        return o(20) & o(10 downto 1) & o(11) & o(19 downto 12) & u5(rd) & "1101111";
    end function;
    function i_csrr(rd, csr : integer) return std_logic_vector is
    begin
        return u12(csr) & u5(0) & "010" & u5(rd) & "1110011";
    end function;
    function i_csrw(csr, rs1 : integer) return std_logic_vector is
    begin
        return u12(csr) & u5(rs1) & "001" & u5(0) & "1110011";
    end function;
    constant I_EBREAK : std_logic_vector(31 downto 0) := x"00100073";

    constant HI20     : integer := conv_integer(DATA0_ADDR(31 downto 12));
    constant OFF_BASE : integer := conv_integer(DATA0_ADDR(31 downto 12)) * 4096;
    constant O_DATA0  : integer := conv_integer(DATA0_ADDR) - OFF_BASE;
    constant O_FLAGS  : integer := conv_integer(FLAGS_ADDR) - OFF_BASE;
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
        8 => I_EBREAK);

    constant I_IMPLICIT : std_logic_vector(31 downto 0) :=
        i_jal(0, (W_PB_LEAVE - W_IMPLICIT) * 4);

    constant PB_ENTER : word_arr(0 to 2) := (
        0 => i_csrr(R_S0, CSR_DSCRATCH0),
        1 => i_csrr(R_S1, CSR_DSCRATCH1),
        2 => i_jal (0, (W_PROGBUF0 - (W_PBSTUB + 2)) * 4));

    -- Saves s0/s1 to dscratch before it clobbers them to publish PBDONE.
    constant PB_LEAVE : word_arr(0 to 10) := (
        0 => i_csrw(CSR_DSCRATCH0, R_S0),
        1 => i_csrw(CSR_DSCRATCH1, R_S1),
        2 => i_csrr(R_S1, CSR_MHARTID),
        3 => i_slli(R_S1, R_S1, 2),
        4 => i_lui (R_S0, HI20),
        5 => i_add (R_S0, R_S0, R_S1),
        6 => i_addi(R_S1, 0, TOK_PBDONE),
        7 => i_sw  (R_S1, R_S0, O_FLAGS),
        8 => i_csrr(R_S1, CSR_DSCRATCH1),
        9 => i_csrr(R_S0, CSR_DSCRATCH0),
       10 => I_EBREAK);

    constant I_PB0_JAL : std_logic_vector(31 downto 0) :=
        i_jal(0, (W_PB_LEAVE - W_PROGBUF0) * 4);
    constant I_PB1_JAL : std_logic_vector(31 downto 0) :=
        i_jal(0, (W_PB_LEAVE - W_PROGBUF1) * 4);

    -- A copy of software/dbg_trampoline/dbg_trampoline.S, checked against it: never edit by hand.
    constant TRAMP : word_arr(0 to TRAMP_WORDS-1) := (
         0 => x"7B241073",
         1 => x"7B349073",
         2 => x"F14024F3",
         3 => x"00249493",
         4 => x"00010437",
         5 => x"00940433",
         6 => x"70042483",
         7 => x"0044F493",
         8 => x"00048E63",
         9 => x"000104B7",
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
        39 => x"00000013");

    signal body_w : word_arr(0 to 7);
begin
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
        sel_idx     <= conv_integer(hartsel_r);
        sel_exists  <= '1' when sel_idx < NHARTS else '0';
        sel_safe    <= sel_idx when sel_idx < NHARTS else 0;
        sel_unavail <= hart_unavail(sel_safe) and sel_exists;
        sel_halted  <= sel_exists and not sel_unavail and dbg_halted(sel_safe);
        sel_running <= sel_exists and not sel_unavail and not dbg_halted(sel_safe);
        rst_edge    <= (not hart_unavail) and unavail_d;

        gen_hw: for h in 0 to NHARTS-1 generate
            want_halt(h) <= grp_pend(h) or (haltreq_r and dmactive) when h = sel_idx else grp_pend(h);
        end generate;
        gen_hq: for h in 0 to NHARTS-1 generate
            dbg_haltreq(h) <= want_halt(h) and not dbg_halted(h);
        end generate;
        dbg_resethaltreq <= rsthalt_r;

        m_req   <= m_req_r;
        m_we    <= m_we_r;
        m_addr  <= m_addr_r;
        m_wdata <= m_wd_r;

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
                            m_addr_r <= conv_std_logic_vector(m_go_a, SH_AW);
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

        body_proc: process (cmd_r)
            variable regno : integer;
            variable isgpr : boolean;
            variable n     : integer;
        begin
            body_w <= (others => i_addi(0, 0, 0));
            regno  := conv_integer(cmd_r(15 downto 0));
            isgpr  := regno >= 16#1000# and regno <= 16#101F#;
            n      := regno - 16#1000#;

            if cmd_r(17) = '0' then
                if cmd_r(18) = '1' then
                    body_w(0) <= i_jal(0, (W_PBSTUB - W_ABST) * 4);
                else
                    body_w(0) <= i_jal(0, (W_EPILOG - W_ABST) * 4);
                end if;
            else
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
                if cmd_r(18) = '1' then
                    body_w(4) <= i_jal(0, (W_PBSTUB - (W_ABST + 4)) * 4);
                else
                    body_w(4) <= i_jal(0, (W_EPILOG - (W_ABST + 4)) * 4);
                end if;
            end if;
        end process;

        mst_free      <= '1' when s_state = S_IDLE else '0';
        dmi_req_ready <= ready_r;
        dmi_rsp_valid <= rsp_valid_r;
        dmi_rsp_data  <= rsp_data_r;
        dmi_rsp_op    <= rsp_op_r;

        main_proc: process (clk, resetn)
            variable a   : std_logic_vector(6 downto 0);
            variable d   : std_logic_vector(31 downto 0);
            variable wr  : boolean;
            variable hs  : integer;
            variable adr : integer range 0 to 2**20-1;
            variable rsp : std_logic_vector(31 downto 0);

            procedure master_write(adr : integer; data : std_logic_vector(31 downto 0)) is
            begin
                m_go_we <= "1111";
                m_go_a  <= adr;
                m_go_d  <= data;
                m_start <= '1';
            end procedure;

            procedure master_read(adr : integer) is
            begin
                m_go_we <= "0000";
                m_go_a  <= adr;
                m_go_d  <= (others => '0');
                m_start <= '1';
            end procedure;

            procedure start_command is
            begin
                cmd_hart <= sel_safe;
                busy_r   <= '1';
                step     <= 0;
                poll_to  <= 0;
                if epi_done = '1' then
                    s_state <= S_IMPL;
                else
                    s_state <= S_EPI;
                end if;
            end procedure;
        begin
            if resetn = '0' then
                dmactive    <= '0';
                haltreq_r   <= '0';
                hartsel_r   <= (others => '0');
                rsthalt_r   <= (others => '0');
                resumeack_r <= (others => '0');
                havereset_r <= (others => '1');
                unavail_d   <= (others => '1');
                cmderr_r    <= ERR_NONE;
                busy_r      <= '0';
                auto_data_r <= '0';
                auto_pb_r   <= (others => '0');
                auto_pend   <= '0';
                grp_pend    <= (others => '0');
                halted_d    <= (others => '0');
                resume_pend <= (others => '0');
                epi_done    <= '0';
                tramp_arm   <= '0';
                tramp_halt  <= '0';
                s_state     <= S_IDLE;
                step        <= 0;
                cmd_r       <= (others => '0');
                cmd_hart    <= 0;
                res_hart    <= 0;
                res_busy    <= '0';
                waith_go    <= '0';
                poll_to     <= 0;
                rsp_valid_r <= '0';
                rsp_data_r  <= (others => '0');
                rsp_op_r    <= OP_OK;
                pend_wr     <= '0';
                ready_r     <= '0';
                rsp_hold    <= 0;
                rsp_arm     <= '0';
                m_start     <= '0';
                m_go_we     <= (others => '0');
                m_go_a      <= 0;
                m_go_d      <= (others => '0');
                grp_r       <= (others => (others => '0'));
            elsif rising_edge(clk) then
                m_start   <= '0';
                ready_r   <= '0';
                rsp_arm   <= '0';
                halted_d  <= dbg_halted;
                unavail_d <= hart_unavail;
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

                for i in 0 to NHARTS-1 loop
                    if dbg_halted(i) = '1' and halted_d(i) = '0' then
                        grp_pend(i) <= '0';
                        tramp_halt  <= '1';
                        if grp_r(i) /= "000" then
                            for j in 0 to NHARTS-1 loop
                                if j /= i and grp_r(j) = grp_r(i) and dbg_halted(j) = '0' then
                                    grp_pend(j) <= '1';
                                end if;
                            end loop;
                        end if;
                    end if;
                    if dbg_halted(i) = '0' and halted_d(i) = '1' and resume_pend(i) = '1' then
                        resumeack_r(i) <= '1';
                        resume_pend(i) <= '0';
                        res_busy       <= '0';
                    end if;
                    if rst_edge(i) = '1' then
                        havereset_r(i) <= '1';
                    end if;
                end loop;

                if (s_state = S_WAITH or s_state = S_POLL or s_state = S_RESWAIT) and poll_to < POLL_LIMIT then
                    poll_to <= poll_to + 1;
                end if;

                case s_state is
                    when S_IDLE =>
                        if tramp_arm = '1' and dmactive = '1' then
                            step    <= 0;
                            s_state <= S_TRAMP;
                        elsif res_busy = '0' then
                            for i in 0 to NHARTS-1 loop
                                if resume_pend(i) = '1' and dbg_halted(i) = '1' then
                                    res_hart <= i;
                                    res_busy <= '1';
                                    waith_go <= '0';
                                    step     <= 0;
                                    poll_to  <= 0;
                                    if tramp_halt = '1' then
                                        s_state <= S_TRAMP;
                                    else
                                        s_state <= S_WAITH;
                                    end if;
                                end if;
                            end loop;
                        end if;

                    when S_PROXY =>
                        if m_ack = '1' then
                            s_state <= S_PROXY_RSP;
                        end if;

                    when S_PROXY_RSP =>
                        rsp_arm  <= '1';
                        rsp_op_r <= OP_OK;
                        if pend_wr = '1' then
                            rsp_data_r <= (others => '0');
                        else
                            rsp_data_r <= m_rd_r;
                        end if;
                        s_state   <= S_IDLE;
                        auto_pend <= '0';
                        if auto_pend = '1' and cmderr_r = ERR_NONE then
                            if cmd_r(22 downto 20) /= "010" then
                                cmderr_r <= ERR_NOTSUP;
                            elsif sel_halted = '0' then
                                cmderr_r <= ERR_HALTRES;
                            else
                                start_command;
                            end if;
                        end if;

                    when S_TRAMP =>
                        if step = 0 then
                            tramp_arm  <= '0';
                            tramp_halt <= '0';
                        end if;
                        if m_ack = '1' or step = 0 then
                            if step < TRAMP_WORDS then
                                master_write(W_ENTRY + step, TRAMP(step));
                                step <= step + 1;
                            else
                                step <= 0;
                                if busy_r = '1' or res_busy = '1' then
                                    s_state <= S_WAITH;
                                else
                                    s_state <= S_IDLE;
                                end if;
                            end if;
                        end if;

                    when S_EPI =>
                        if m_ack = '1' or step = 0 then
                            step <= step + 1;
                            if step <= 8 then
                                master_write(W_EPILOG + step, EPILOGUE(step));
                            elsif step <= 11 then
                                master_write(W_PBSTUB + (step - 9), PB_ENTER(step - 9));
                            elsif step <= 22 then
                                master_write(W_PB_LEAVE + (step - 12), PB_LEAVE(step - 12));
                            else
                                epi_done <= '1';
                                step     <= 0;
                                s_state  <= S_IMPL;
                            end if;
                        end if;

                    when S_IMPL =>
                        if step = 0 then
                            master_write(W_IMPLICIT, I_IMPLICIT);
                            step <= 1;
                        elsif m_ack = '1' then
                            step    <= 0;
                            s_state <= S_BODY;
                        end if;

                    when S_BODY =>
                        if m_ack = '1' or step = 0 then
                            if step <= 7 then
                                master_write(W_ABST + step, body_w(step));
                                step <= step + 1;
                            else
                                step     <= 0;
                                waith_go <= '1';
                                if tramp_halt = '1' then
                                    s_state <= S_TRAMP;
                                else
                                    s_state <= S_WAITH;
                                end if;
                            end if;
                        end if;

                    -- Wait to see HALTED before writing GO or RESUME: the hart's own late store would overwrite the token.
                    when S_WAITH =>
                        if m_ack = '1' then
                            step <= 0;
                            if m_rd_r = conv_std_logic_vector(TOK_HALTED, 32) then
                                if waith_go = '1' then
                                    s_state <= S_GO;
                                else
                                    s_state <= S_RESUME;
                                end if;
                            end if;
                        elsif poll_to >= POLL_LIMIT then
                            if waith_go = '1' then
                                cmderr_r <= ERR_OTHER;
                                s_state  <= S_FIN;
                            else
                                resume_pend(res_hart) <= '0';
                                res_busy <= '0';
                                s_state  <= S_IDLE;
                            end if;
                        elsif step = 0 then
                            if waith_go = '1' then
                                master_read(W_FLAGS0 + cmd_hart);
                            else
                                master_read(W_FLAGS0 + res_hart);
                            end if;
                            step <= 1;
                        end if;

                    when S_GO =>
                        if step = 0 then
                            master_write(W_FLAGS0 + cmd_hart, conv_std_logic_vector(TOK_GO, 32));
                            step <= 1;
                        elsif m_ack = '1' then
                            step    <= 0;
                            poll_to <= 0;
                            s_state <= S_POLL;
                        end if;

                    when S_POLL =>
                        if m_ack = '1' then
                            if m_rd_r = conv_std_logic_vector(TOK_DONE, 32)
                               or m_rd_r = conv_std_logic_vector(TOK_PBDONE, 32) then
                                s_state <= S_FIN;
                            elsif m_rd_r = conv_std_logic_vector(TOK_HALTED, 32) then
                                cmderr_r <= ERR_EXCEPT;
                                s_state  <= S_FIN;
                            else
                                step <= 0;
                            end if;
                        elsif poll_to >= POLL_LIMIT then
                            cmderr_r <= ERR_OTHER;
                            s_state  <= S_FIN;
                        elsif step = 0 then
                            master_read(W_FLAGS0 + cmd_hart);
                            step <= 1;
                        end if;

                    when S_FIN =>
                        busy_r  <= '0';
                        step    <= 0;
                        s_state <= S_IDLE;

                    when S_RESUME =>
                        if m_ack = '1' then
                            poll_to <= 0;
                            step    <= 0;
                            s_state <= S_RESWAIT;
                        elsif step = 0 then
                            master_write(W_FLAGS0 + res_hart, conv_std_logic_vector(TOK_RESUME, 32));
                            step <= 1;
                        end if;

                    when S_RESWAIT =>
                        if resume_pend(res_hart) = '0' or poll_to >= POLL_LIMIT then
                            resume_pend(res_hart) <= '0';
                            res_busy <= '0';
                            s_state  <= S_IDLE;
                        end if;
                end case;

                if dmi_req_valid = '1' and rsp_hold = 0 and rsp_arm = '0'
                   and s_state /= S_PROXY and s_state /= S_PROXY_RSP and s_state /= S_TRAMP then
                    a   := dmi_req_addr;
                    d   := dmi_req_data;
                    wr  := dmi_req_op = "10";
                    rsp := (others => '0');

                    if wr then
                        pend_wr <= '1';
                    else
                        pend_wr <= '0';
                    end if;
                    ready_r  <= '1';
                    rsp_arm  <= '1';
                    rsp_op_r <= OP_OK;

                    case a is
                        when A_DMCONTROL =>
                            if not wr then
                                rsp(31)           := haltreq_r;
                                rsp(25 downto 16) := hartsel_r;
                                rsp(0)            := dmactive;
                                if sel_idx < NHARTS then
                                    rsp(3) := rsthalt_r(sel_idx);
                                end if;
                                rsp_data_r <= rsp;
                            elsif d(0) = '0' then
                                -- havereset stays: it reports the harts, which this does not reset.
                                dmactive    <= '0';
                                haltreq_r   <= '0';
                                rsthalt_r   <= (others => '0');
                                grp_pend    <= (others => '0');
                                resume_pend <= (others => '0');
                                busy_r      <= '0';
                                cmderr_r    <= ERR_NONE;
                                tramp_arm   <= '0';
                                tramp_halt  <= '0';
                                epi_done    <= '0';
                                auto_data_r <= '0';
                                auto_pb_r   <= (others => '0');
                                auto_pend   <= '0';
                            else
                                -- Armed on the rise only: every poll rewrites dmactive = 1.
                                if dmactive = '0' then
                                    tramp_arm <= '1';
                                end if;
                                dmactive  <= '1';
                                haltreq_r <= d(31);
                                hartsel_r <= d(25 downto 16);
                                hs := conv_integer(d(25 downto 16));
                                if hs < NHARTS then
                                    if d(30) = '1' and dbg_halted(hs) = '1' and hart_unavail(hs) = '0' then
                                        resume_pend(hs) <= '1';
                                        resumeack_r(hs) <= '0';
                                    end if;
                                    if d(28) = '1' and rst_edge(hs) = '0' then
                                        havereset_r(hs) <= '0';
                                    end if;
                                    if d(3) = '1' then
                                        rsthalt_r(hs) <= '1';
                                    elsif d(2) = '1' then
                                        rsthalt_r(hs) <= '0';
                                    end if;
                                end if;
                            end if;

                        when A_DMSTATUS =>
                            rsp(22)           := '1';
                            rsp(15 downto 14) := (others => not sel_exists);
                            rsp(13 downto 12) := (others => sel_unavail);
                            rsp(11 downto 10) := (others => sel_running);
                            rsp(9 downto 8)   := (others => sel_halted);
                            rsp(7 downto 0)   := "10100011";
                            if sel_idx < NHARTS then
                                rsp(19 downto 18) := (others => havereset_r(sel_idx));
                                rsp(17 downto 16) := (others => resumeack_r(sel_idx));
                            end if;
                            rsp_data_r <= rsp;

                        when A_HALTSUM0 =>
                            rsp(NHARTS-1 downto 0) := dbg_halted and not hart_unavail;
                            rsp_data_r <= rsp;

                        -- These must read zero with success: a failed probe makes a debugger give up on the hart.
                        when A_HARTINFO | A_HALTSUM1 | A_SBCS =>
                            rsp_data_r <= rsp;

                        when A_ABSTRACTCS =>
                            if wr then
                                if d(10 downto 8) /= "000" then
                                    cmderr_r <= cmderr_r and not d(10 downto 8);
                                end if;
                            else
                                rsp(28 downto 24) := "00010";
                                rsp(12)           := busy_r;
                                rsp(10 downto 8)  := cmderr_r;
                                rsp(3 downto 0)   := "0001";
                                rsp_data_r <= rsp;
                            end if;

                        when A_ABSTAUTO =>
                            if not wr then
                                rsp(17 downto 16) := auto_pb_r;
                                rsp(0)            := auto_data_r;
                                rsp_data_r <= rsp;
                            elsif busy_r = '1' then
                                cmderr_r <= ERR_BUSY;
                            else
                                auto_data_r <= d(0);
                                auto_pb_r   <= d(17 downto 16);
                            end if;

                        when A_DMCS2 =>
                            if not wr then
                                if sel_idx < NHARTS then
                                    rsp(4 downto 2) := grp_r(sel_idx);
                                end if;
                                rsp_data_r <= rsp;
                            elsif d(1 downto 0) = "10" and sel_idx < NHARTS then
                                grp_r(sel_idx) <= d(4 downto 2);
                            end if;

                        when A_COMMAND =>
                            if not wr then
                                rsp_data_r <= rsp;
                            elsif cmderr_r = ERR_NONE then
                                if busy_r = '1' then
                                    cmderr_r <= ERR_BUSY;
                                elsif d(31 downto 24) /= x"00" or d(22 downto 20) /= "010" then
                                    cmderr_r <= ERR_NOTSUP;
                                elsif sel_halted = '0' then
                                    cmderr_r <= ERR_HALTRES;
                                elsif mst_free = '0' then
                                    cmderr_r <= ERR_BUSY;
                                else
                                    cmd_r <= d;
                                    start_command;
                                end if;
                            end if;

                        when A_DATA0 | A_PROGBUF0 | A_PROGBUF1 =>
                            if mst_free = '0' then
                                cmderr_r   <= ERR_BUSY;
                                rsp_data_r <= rsp;
                            else
                                rsp_arm     <= '0';
                                rsp_valid_r <= '0';
                                rsp_hold    <= 0;
                                step        <= 0;
                                s_state     <= S_PROXY;
                                if a = A_DATA0 then
                                    adr := W_DATA0;
                                    auto_pend <= auto_data_r;
                                elsif a = A_PROGBUF0 then
                                    adr := W_PROGBUF0;
                                    auto_pend <= auto_pb_r(0);
                                    if d = I_EBREAK then
                                        d := I_PB0_JAL;
                                    end if;
                                else
                                    adr := W_PROGBUF1;
                                    auto_pend <= auto_pb_r(1);
                                    if d = I_EBREAK then
                                        d := I_PB1_JAL;
                                    end if;
                                end if;
                                if wr then
                                    master_write(adr, d);
                                else
                                    master_read(adr);
                                end if;
                            end if;

                        when others =>
                            rsp_op_r   <= OP_FAIL;
                            rsp_data_r <= rsp;
                    end case;
                end if;
            end if;
        end process;
    end generate;
end architecture;
