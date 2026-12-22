-- JTAG TAP and Debug Transport Module: one DR scan of dmi becomes one DMI transaction in the mclk domain.
-- dmistat is sticky for both BUSY and FAILED, and a dmi update is ignored until dmireset clears it.
-- trstn resets the whole TCK side, resetn only the mclk side; with ENABLE_DEBUG false every output is tied off.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity jtag_dtm is
    generic (
        ENABLE_DEBUG : boolean := false;
        IDCODE       : std_logic_vector(31 downto 0) := x"00000001";
        IDLE_CYCLES  : natural range 0 to 7 := 0
    );
    port (
        tck           : in  std_logic := '0';
        tms           : in  std_logic := '0';
        tdi           : in  std_logic := '0';
        tdo           : out std_logic;
        trstn         : in  std_logic := '0';
        clk           : in  std_logic;
        resetn        : in  std_logic;
        dmi_req_valid : out std_logic;
        dmi_req_op    : out std_logic_vector(1 downto 0);
        dmi_req_addr  : out std_logic_vector(6 downto 0);
        dmi_req_data  : out std_logic_vector(31 downto 0);
        dmi_req_ready : in  std_logic := '0';
        dmi_rsp_valid : in  std_logic := '0';
        dmi_rsp_data  : in  std_logic_vector(31 downto 0) := (others => '0');
        dmi_rsp_op    : in  std_logic_vector(1 downto 0) := "00"
    );
end entity;

architecture rtl of jtag_dtm is
    constant ST_TLR        : integer := 0;
    constant ST_RTI        : integer := 1;
    constant ST_SEL_DR     : integer := 2;
    constant ST_CAPTURE_DR : integer := 3;
    constant ST_SHIFT_DR   : integer := 4;
    constant ST_EXIT1_DR   : integer := 5;
    constant ST_PAUSE_DR   : integer := 6;
    constant ST_EXIT2_DR   : integer := 7;
    constant ST_UPDATE_DR  : integer := 8;
    constant ST_SEL_IR     : integer := 9;
    constant ST_CAPTURE_IR : integer := 10;
    constant ST_SHIFT_IR   : integer := 11;
    constant ST_EXIT1_IR   : integer := 12;
    constant ST_PAUSE_IR   : integer := 13;
    constant ST_EXIT2_IR   : integer := 14;
    constant ST_UPDATE_IR  : integer := 15;

    type tap_next_t is array (0 to 15, 0 to 1) of integer range 0 to 15;
    constant TAP_NEXT : tap_next_t := (
        (1, 0),   (1, 2),   (3, 9),    (4, 5),
        (4, 5),   (6, 8),   (6, 7),    (4, 8),
        (1, 2),   (10, 0),  (11, 12),  (11, 12),
        (13, 15), (13, 14), (11, 15),  (1, 2));

    constant IR_IDCODE : std_logic_vector(4 downto 0) := "00001";
    constant IR_DTMCS  : std_logic_vector(4 downto 0) := "10000";
    constant IR_DMI    : std_logic_vector(4 downto 0) := "10001";

    constant SEL_IDCODE : integer := 0;
    constant SEL_DTMCS  : integer := 1;
    constant SEL_DMI    : integer := 2;
    constant SEL_BYPASS : integer := 3;

    constant DR_HI     : integer := 40;
    constant OP_NOP    : std_logic_vector(1 downto 0) := "00";
    constant OP_FAILED : std_logic_vector(1 downto 0) := "10";
    constant ST_NONE   : std_logic_vector(1 downto 0) := "00";
    constant ST_FAILED : std_logic_vector(1 downto 0) := "10";
    constant ST_BUSY   : std_logic_vector(1 downto 0) := "11";

    constant IDLE_SLV : std_logic_vector(2 downto 0) := conv_std_logic_vector(IDLE_CYCLES, 3);

    constant M_IDLE : integer := 0;
    constant M_REQ  : integer := 1;
    constant M_RSP  : integer := 2;

    signal tap_state              : integer range 0 to 15;
    signal ir_r                   : std_logic_vector(4 downto 0);
    signal ir_sh                  : std_logic_vector(4 downto 0);
    signal dr                     : std_logic_vector(DR_HI downto 0);
    signal sticky                 : std_logic_vector(1 downto 0);
    signal pending                : std_logic;
    signal req_tgl                : std_logic;
    signal req_hold               : std_logic_vector(DR_HI downto 0);
    signal shadow                 : std_logic_vector(DR_HI downto 0);
    signal rsp_sync_d, rsp_sync_q : std_logic_vector(0 downto 0);
    signal rsp_s2, rsp_s3         : std_logic;
    signal tdo_r                  : std_logic;
    signal sel                    : integer range 0 to 3;
    signal dtmcs_w                : std_logic_vector(31 downto 0);

    signal req_sync_d, req_sync_q     : std_logic_vector(0 downto 0);
    signal trstn_sync_d, trstn_sync_q : std_logic_vector(0 downto 0);
    signal req_s2, req_s3             : std_logic;
    signal trstn_s2                   : std_logic;
    signal trstn_guard                : std_logic_vector(2 downto 0);
    signal rst_guard                  : std_logic_vector(2 downto 0);
    signal m_state                    : integer range 0 to 2;
    signal req_vld_r                  : std_logic;
    signal rsp_op_h                   : std_logic_vector(1 downto 0);
    signal rsp_data_h                 : std_logic_vector(31 downto 0);
    signal rsp_tgl                    : std_logic;
begin
    gen_dtm_off: if not ENABLE_DEBUG generate
        tdo           <= '0';
        dmi_req_valid <= '0';
        dmi_req_op    <= (others => '0');
        dmi_req_addr  <= (others => '0');
        dmi_req_data  <= (others => '0');
    end generate;

    gen_dtm: if ENABLE_DEBUG generate
        sel <= SEL_IDCODE when ir_r = IR_IDCODE else
               SEL_DTMCS  when ir_r = IR_DTMCS else
               SEL_DMI    when ir_r = IR_DMI else
               SEL_BYPASS;

        dtmcs_w <= x"0000" & '0' & IDLE_SLV & sticky & "000111" & "0001";

        tap_proc: process (tck, trstn)
            variable tmsi : integer range 0 to 1;
            variable nxt  : integer range 0 to 15;
        begin
            if trstn = '0' then
                tap_state <= ST_TLR;
                ir_r      <= IR_IDCODE;
                ir_sh     <= (others => '0');
                dr        <= (others => '0');
                sticky    <= ST_NONE;
                pending   <= '0';
                req_tgl   <= '0';
                req_hold  <= (others => '0');
                shadow    <= (others => '0');
                rsp_s3    <= '0';
            elsif rising_edge(tck) then
                rsp_s3 <= rsp_s2;
                if (rsp_s2 /= rsp_s3) and pending = '1' then
                    shadow  <= req_hold(DR_HI downto 34) & rsp_data_h & rsp_op_h;
                    pending <= '0';
                    -- Latched on arrival, never at capture: a stale op would raise it again after dmireset.
                    if rsp_op_h = OP_FAILED then
                        sticky <= ST_FAILED;
                    end if;
                end if;

                if tap_state = ST_SHIFT_DR then
                    if sel = SEL_DMI then
                        dr <= tdi & dr(DR_HI downto 1);
                    elsif sel = SEL_BYPASS then
                        dr(0) <= tdi;
                    else
                        dr(31 downto 0) <= tdi & dr(31 downto 1);
                    end if;
                end if;
                if tap_state = ST_SHIFT_IR then
                    ir_sh <= tdi & ir_sh(4 downto 1);
                end if;

                tmsi := 0;
                if tms = '1' then
                    tmsi := 1;
                end if;
                nxt := TAP_NEXT(tap_state, tmsi);
                tap_state <= nxt;

                case nxt is
                    when ST_TLR =>
                        ir_r <= IR_IDCODE;
                    when ST_CAPTURE_IR =>
                        ir_sh <= "00001";
                    when ST_UPDATE_IR =>
                        ir_r <= ir_sh;
                    when ST_CAPTURE_DR =>
                        if sel = SEL_IDCODE then
                            dr <= "000000000" & IDCODE;
                        elsif sel = SEL_DTMCS then
                            dr <= "000000000" & dtmcs_w;
                        elsif sel = SEL_BYPASS then
                            dr <= (others => '0');
                        elsif pending = '1' or sticky = ST_BUSY then
                            dr     <= (1 => '1', 0 => '1', others => '0');
                            sticky <= ST_BUSY;
                        else
                            dr <= shadow;
                        end if;
                    when ST_UPDATE_DR =>
                        if sel = SEL_DTMCS then
                            if dr(17) = '1' or dr(16) = '1' then
                                sticky  <= ST_NONE;
                                pending <= '0';
                            end if;
                            if dr(17) = '1' then
                                shadow <= (others => '0');
                            end if;
                        elsif sel = SEL_DMI and dr(1 downto 0) /= OP_NOP and sticky = ST_NONE then
                            if pending = '1' then
                                sticky <= ST_BUSY;
                            else
                                req_hold <= dr;
                                req_tgl  <= not req_tgl;
                                pending  <= '1';
                            end if;
                        end if;
                    when others =>
                        null;
                end case;
            end if;
        end process;

        tdo_proc: process (tck, trstn)
        begin
            if trstn = '0' then
                tdo_r <= '0';
            elsif falling_edge(tck) then
                if tap_state = ST_SHIFT_DR then
                    tdo_r <= dr(0);
                elsif tap_state = ST_SHIFT_IR then
                    tdo_r <= ir_sh(0);
                end if;
            end if;
        end process;

        tdo <= tdo_r;

        rsp_sync_d(0) <= rsp_tgl;
        u_sync_rsp_tgl : entity work.sync
            generic map (WIDTH => 1, DEPTH => 2)
            port map (clk => tck, areset => trstn, d => rsp_sync_d, q => rsp_sync_q);
        rsp_s2 <= rsp_sync_q(0);

        req_sync_d(0) <= req_tgl;
        u_sync_req_tgl : entity work.sync
            generic map (WIDTH => 1, DEPTH => 2)
            port map (clk => clk, areset => resetn, d => req_sync_d, q => req_sync_q);
        req_s2 <= req_sync_q(0);

        trstn_sync_d(0) <= trstn;
        u_sync_trstn : entity work.sync
            generic map (WIDTH => 1, DEPTH => 2)
            port map (clk => clk, areset => resetn, d => trstn_sync_d, q => trstn_sync_q);
        trstn_s2 <= trstn_sync_q(0);

        mst_proc: process (clk, resetn)
        begin
            if resetn = '0' then
                req_s3      <= '0';
                rst_guard   <= (others => '0');
                trstn_guard <= (others => '0');
                m_state     <= M_IDLE;
                req_vld_r   <= '0';
                rsp_op_h    <= (others => '0');
                rsp_data_h  <= (others => '0');
                rsp_tgl     <= '0';
            elsif rising_edge(clk) then
                req_s3    <= req_s2;
                rst_guard <= rst_guard(1 downto 0) & '1';
                if trstn_s2 = '0' then
                    trstn_guard <= (others => '0');
                else
                    trstn_guard <= trstn_guard(1 downto 0) & '1';
                end if;

                if m_state = M_IDLE then
                    -- Both guards are needed: a reset of either side fakes a toggle edge.
                    if rst_guard(2) = '1' and trstn_guard(2) = '1' and trstn_s2 = '1' and (req_s2 /= req_s3) then
                        req_vld_r <= '1';
                        m_state   <= M_REQ;
                    end if;
                elsif m_state = M_REQ then
                    if dmi_req_ready = '1' then
                        req_vld_r <= '0';
                        m_state   <= M_RSP;
                    end if;
                elsif dmi_rsp_valid = '1' then
                    rsp_op_h   <= dmi_rsp_op;
                    rsp_data_h <= dmi_rsp_data;
                    rsp_tgl    <= not rsp_tgl;
                    m_state    <= M_IDLE;
                end if;
            end if;
        end process;

        dmi_req_valid <= req_vld_r;
        dmi_req_op    <= req_hold(1 downto 0);
        dmi_req_data  <= req_hold(33 downto 2);
        dmi_req_addr  <= req_hold(DR_HI downto 34);
    end generate;
end architecture;
