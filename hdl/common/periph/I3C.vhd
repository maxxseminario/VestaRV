-- VestaRV: I3C controller
-- MIPI I3C Basic controller: SDR private transfers, common command codes, dynamic address assignment with a four-entry
-- device table, in-band interrupts and legacy I2C. EnMemPeriph and WEn are active-low.
-- The registers and the device table run on ClkMem, the interrupt sensor on clk, the framer on a baud clock gated from
-- the inverted clk.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use work.constants.all;
use work.i3c_regs_pkg.all;

entity I3C is
    port (
        clk         : in  std_logic;
        resetn      : in  std_logic;
        irq_tc      : out std_logic;
        irq_rxf     : out std_logic;
        irq_txe     : out std_logic;
        irq_nack    : out std_logic;
        irq_eod     : out std_logic;
        irq_arb     : out std_logic;
        irq_daa     : out std_logic;
        irq_ibi     : out std_logic;
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);
        SDA_IN      : in  std_logic;
        SDA_OUT     : out std_logic;
        SDA_DIR     : out std_logic;
        SCL_IN      : in  std_logic;
        SCL_OUT     : out std_logic;
        SCL_DIR     : out std_logic
    );
end I3C;

architecture behavioral of I3C is

    type ph_t is (P_IDLE, P_START, P_SR, P_ADDR, P_ACK, P_WLOAD, P_WDATA,
                  P_WT, P_RDATA, P_RT, P_RWAIT, P_STOP, P_DONE,
                  P_CCCOP, P_CCCOP_T,
                  P_DAA_SR, P_DAA_HDR, P_DAA_HACK, P_DAA_ARB, P_DAA_CAPTURE,
                  P_DAA_ASSIGN, P_DAA_AACK,
                  P_DASA_SR, P_DASA_HDR, P_DASA_HACK, P_DASA_DATA, P_DASA_DT,
                  P_IBI_HDR, P_IBI_ACK, P_IBI_MDB, P_IBI_MDBT, P_IBI_CAP);
    signal ph : ph_t;

    type dat_addr_arr is array (0 to 3) of std_logic_vector(6 downto 0);
    type dat_pid_arr  is array (0 to 3) of std_logic_vector(47 downto 0);
    type dat_byte_arr is array (0 to 3) of std_logic_vector(7 downto 0);

    function dat_hit(valid : std_logic_vector(0 to 3); addr : dat_addr_arr; key : std_logic_vector(6 downto 0))
        return std_logic_vector is
        variable h : std_logic_vector(0 to 3);
    begin
        for i in h'range loop
            h(i) := bool2sl(valid(i) = '1' and addr(i) = key);
        end loop;
        return h;
    end function;

    function first_of(h : std_logic_vector(0 to 3)) return natural is
        variable r : natural range 0 to 3 := 3;
    begin
        for i in 2 downto 0 loop
            if h(i) = '1' then
                r := i;
            end if;
        end loop;
        return r;
    end function;

    signal regs_q, hw_rd_s, w1c_s                                     : reg_arr_t;
    signal acc_s, wrh_s                                               : std_logic_vector(0 to NWORDS-1);
    signal cr_q, cmd_q, sr_rd, rx_rd, dat_rd, pid_rd, info_rd, ibi_rd : word;

    signal I3CxRX, I3CxRX_mem                       : std_logic_vector(7 downto 0);
    signal I3CxSR, I3CxSR_mem, I3CxSR_rd : std_logic_vector(10 downto 0);
    signal sr_clr_now, sr_clr_pipe0, sr_clr_pipe1   : std_logic_vector(10 downto 0);
    signal sr_clr                                   : std_logic_vector(10 downto 0);
    signal rx_tgl, rx_tgl_prev                      : std_logic;
    signal rx_tgl_d, rx_tgl_q                       : std_logic_vector(0 downto 0);

    constant HS_RX   : natural := 0;
    constant HS_IBI  : natural := 1;
    constant HS_DAT  : natural := 2;
    signal hs_req, hs_req_q   : std_logic_vector(2 downto 0);
    signal hs_ack             : std_logic;
    signal hs_ack_d, hs_ack_q : std_logic_vector(0 downto 0);

    signal launch_tgl, launch_done, i3c_launch : std_logic;
    signal launch_pend, launch_run             : std_logic;
    signal tx_tgl, tx_done, tx_arm             : std_logic;
    signal req_d, req_q                        : std_logic_vector(1 downto 0);
    signal ack_d, ack_q                        : std_logic_vector(1 downto 0);
    signal launch_done_d, launch_done_q        : std_logic_vector(0 downto 0);
    signal ibip_d, ibip_q                      : std_logic_vector(0 downto 0);
    signal q_en, live, busy                    : std_logic;

    signal tcif_flag, rxfull_flag, txeif_flag, anack_flag, eodf_flag : std_logic;
    signal arblost_flag, daadone_flag, daafull_flag, ibip_flag       : std_logic;
    signal clr_tcif, clr_rxfull, clr_txeif, clr_anack, clr_eodf      : std_logic;
    signal clr_arblost, clr_daadone, clr_daafull, clr_ibip           : std_logic;

    signal en_clk_baud_src, clk_baud_src, en_clk_baud, clk_baud, pp_rate : std_logic;
    signal baud_counter, baud_reload                                     : std_logic_vector(7 downto 0);

    signal sub                    : natural range 0 to 3;
    signal bitno                  : natural range 0 to 7;
    signal dbyte                  : natural range 0 to 255;
    signal shift, rx_acc, tx_byte : std_logic_vector(7 downto 0);
    signal ack_r, eod, wt_parity  : std_logic;

    signal t_addr                               : std_logic_vector(6 downto 0);
    signal t_rnw, t_stopen, t_busmode, t_ppdata : std_logic;
    signal t_ccc, t_cccdir, t_daarun, t_dasa    : std_logic;
    signal t_dlen                               : natural range 0 to 255;
    signal t_odbr, t_ppbr, t_cccop, hdr_byte    : std_logic_vector(7 downto 0);
    signal in_ccc_hdr, last_byte, cmd_7e        : std_logic;

    signal sda_drv, sda_release, sda_pp, scl_r : std_logic;

    signal dat_evalid, dat_dynvalid, dat_statvalid : std_logic_vector(0 to 3);
    signal dat_dynaddr, dat_stataddr               : dat_addr_arr;
    signal dat_pid                                 : dat_pid_arr;
    signal dat_bcr, dat_dcr                        : dat_byte_arr;
    signal dat_idx                                 : natural range 0 to 7;

    signal daa_bit     : natural range 0 to 63;
    signal daa_acc     : std_logic_vector(63 downto 0);
    signal daa_cap_idx : natural range 0 to 3;

    signal daa_free_idx, dasa_idx, ibi_dat_idx       : natural range 0 to 3;
    signal dasa_hit, ibi_hit                         : std_logic_vector(0 to 3);
    signal daa_has_free, dasa_match, daa_addr_parity : std_logic;
    signal daa_assign_addr                           : std_logic_vector(6 downto 0);

    signal pin_sync_d, pin_sync_q             : std_logic_vector(1 downto 0);
    signal sda_s, scl_s, sda_sd, scl_sd       : std_logic;
    signal start_det, ibi_req_s2, clr_ibi_req : std_logic;
    signal t_ibien, ibi_bcr2                  : std_logic;
    signal ibi_acc, ibi_mdb_acc, ibi_mdb      : std_logic_vector(7 downto 0);
    signal ibi_addr_cap, ibi_addr             : std_logic_vector(6 downto 0);
    signal ibi_valid, ibi_hasdata, ibi_acked  : std_logic;

begin

    cr_q  <= regs_q(SLOT_CR);
    cmd_q <= regs_q(SLOT_CMD);
    q_en  <= cr_q(I3CEN_LSB);
    live  <= resetn and q_en;

    I3CxSR(I3CBUSY_LSB)     <= busy;
    I3CxSR(I3CTCIF_LSB)     <= tcif_flag;
    I3CxSR(I3CRXFULL_LSB)   <= rxfull_flag;
    I3CxSR(I3CTXEIF_LSB)    <= txeif_flag;
    I3CxSR(I3CANACK_LSB)    <= anack_flag;
    I3CxSR(I3CEODF_LSB)     <= eodf_flag;
    I3CxSR(I3CARBLOST_LSB)  <= arblost_flag;
    I3CxSR(I3CDAADONE_LSB)  <= daadone_flag;
    I3CxSR(I3CDAAFULL_LSB)  <= daafull_flag;
    I3CxSR(I3CIBIP_LSB)     <= ibip_flag;
    I3CxSR(I3CIBIWON_LSB)   <= '1' when ph = P_IBI_HDR or ph = P_IBI_ACK or ph = P_IBI_MDB or
                                        ph = P_IBI_MDBT or ph = P_IBI_CAP else '0';

    wt_parity <= odd_parity(tx_byte);

    daa_free_idx    <= first_of(not dat_evalid);
    daa_has_free    <= or_reduct(not dat_evalid);
    daa_assign_addr <= dat_dynaddr(daa_free_idx);
    daa_addr_parity <= odd_parity(daa_assign_addr);

    dasa_hit   <= dat_hit(dat_statvalid, dat_stataddr, t_addr);
    dasa_idx   <= first_of(dasa_hit);
    dasa_match <= or_reduct(dasa_hit);

    ibi_hit     <= dat_hit(dat_dynvalid, dat_dynaddr, ibi_addr_cap);
    ibi_dat_idx <= first_of(ibi_hit);
    ibi_bcr2    <= or_reduct(ibi_hit) and dat_bcr(ibi_dat_idx)(2);

    u_sync_I3CxSR : entity work.sync
        generic map (WIDTH => 11, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => I3CxSR, q => I3CxSR_mem);

    rx_tgl_d(0) <= rx_tgl;
    u_sync_rx_tgl : entity work.sync
        generic map (WIDTH => 1, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => rx_tgl_d, q => rx_tgl_q);

    rx_cap_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            rx_tgl_prev <= '0';
            I3CxRX_mem  <= (others => '0');
        elsif rising_edge(ClkMem) then
            rx_tgl_prev <= rx_tgl_q(0);
            if rx_tgl_q(0) /= rx_tgl_prev then
                I3CxRX_mem <= I3CxRX;
            end if;
        end if;
    end process;

    sr_clr_now <= (W1C(SLOT_SR)(10 downto 8) and wdata(10 downto 8) and (10 downto 8 => not WEn(1)))
                & (W1C(SLOT_SR)(7 downto 0)  and wdata(7 downto 0)  and (7 downto 0 => not WEn(0)))
                  when wrh_s(SLOT_SR) = '1' else (others => '0');

    sr_shadow_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            sr_clr_pipe0 <= (others => '0');
            sr_clr_pipe1 <= (others => '0');
        elsif rising_edge(ClkMem) then
            sr_clr_pipe0 <= sr_clr_now;
            sr_clr_pipe1 <= sr_clr_pipe0;
        end if;
    end process;

    I3CxSR_rd <= (I3CxSR_mem or ("0000000000" & launch_pend))
                 and not (sr_clr_pipe0 or sr_clr_pipe1);

    sr_rd <= (31 downto I3CxSR_rd'high + 1 => '0') & I3CxSR_rd;
    rx_rd <= (31 downto I3CxRX_mem'high + 1 => '0') & I3CxRX_mem;

    dat_rd <= x"000" & dat_statvalid(dat_idx) & dat_stataddr(dat_idx) &
                       dat_dynvalid(dat_idx)  & dat_dynaddr(dat_idx)  &
                       dat_evalid(dat_idx)    & conv_std_logic_vector(dat_idx, 3)
              when dat_idx < 4 else
              (31 downto 3 => '0') & conv_std_logic_vector(dat_idx, 3);

    pid_rd  <= dat_pid(dat_idx)(31 downto 0) when dat_idx < 4 else (others => '0');

    info_rd <= dat_dcr(dat_idx) & dat_bcr(dat_idx) & dat_pid(dat_idx)(47 downto 32)
               when dat_idx < 4 else (others => '0');

    ibi_rd <= (31 downto 18 => '0') &
              ibi_acked & ibi_hasdata & ibi_mdb & ibi_valid & ibi_addr;

    hw_rd_s <= (SLOT_RX      => rx_rd,
                SLOT_SR      => sr_rd,
                SLOT_DAT     => dat_rd,
                SLOT_DATPID  => pid_rd,
                SLOT_DATINFO => info_rd,
                SLOT_IBI     => ibi_rd,
                others       => (others => '0'));

    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NWORDS,
            RSTVAL      => RSTVAL,
            IMPL        => IMPL,
            W1C         => W1C,
            WOSET       => WOSET,
            WOT         => WOT,
            PULSE       => PULSE,
            RCLR        => RCLR,
            HWOWN       => HWOWN,
            RDTHRU      => "000001110",
            STROBE_HOLD => true)
        port map (
            ClkMem      => ClkMem,
            resetn      => resetn,
            EnMemPeriph => EnMemPeriph,
            WEn         => WEn,
            MABPart     => MABPart,
            wdata       => wdata,
            rdata_out   => rdata_out,
            regs        => regs_q,
            hw_rd       => hw_rd_s,
            acc_hit     => acc_s,
            wr_hit      => wrh_s,
            w1c_hit     => w1c_s);

    sr_clr      <= sr_clr_now or sr_clr_pipe0 or sr_clr_pipe1;
    clr_tcif    <= w1c_s(SLOT_SR)(I3CTCIF_LSB) or sr_clr(I3CTCIF_LSB);
    clr_rxfull  <= w1c_s(SLOT_SR)(I3CRXFULL_LSB) or sr_clr(I3CRXFULL_LSB);
    clr_txeif   <= w1c_s(SLOT_SR)(I3CTXEIF_LSB) or sr_clr(I3CTXEIF_LSB);
    clr_anack   <= w1c_s(SLOT_SR)(I3CANACK_LSB) or sr_clr(I3CANACK_LSB);
    clr_eodf    <= w1c_s(SLOT_SR)(I3CEODF_LSB) or sr_clr(I3CEODF_LSB);
    clr_arblost <= w1c_s(SLOT_SR)(I3CARBLOST_LSB) or sr_clr(I3CARBLOST_LSB);
    clr_daadone <= w1c_s(SLOT_SR)(I3CDAADONE_LSB) or sr_clr(I3CDAADONE_LSB);
    clr_daafull <= w1c_s(SLOT_SR)(I3CDAAFULL_LSB) or sr_clr(I3CDAAFULL_LSB);
    clr_ibip    <= w1c_s(SLOT_SR)(I3CIBIP_LSB) or sr_clr(I3CIBIP_LSB);

    -- A launch or a TX byte is pending while its toggle differs from the framer's done bit. Only a launched transaction
    -- refuses a launch: software that read I3CBUSY = 0 cannot know that an in-band interrupt has started since.
    launch_pend <= launch_tgl xor launch_done_q(0);

    req_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            launch_tgl <= '0';
            tx_tgl     <= '0';
        elsif rising_edge(ClkMem) then
            if acc_s(SLOT_CMD) = '1' and WEn(0) = '0' and q_en = '1' and launch_pend = '0' and
               ack_q(0) = '0' then
                launch_tgl <= not launch_tgl;
            end if;
            if acc_s(SLOT_TX) = '1' and WEn(0) = '0' then
                tx_tgl <= not ack_q(1);
            end if;
        end if;
    end process;

    req_d <= tx_tgl & launch_tgl;
    u_sync_req : entity work.sync
        generic map (WIDTH => 2, DEPTH => 2)
        port map (clk => clk, areset => resetn, d => req_d, q => req_q);

    i3c_launch <= req_q(0) xor launch_done;
    tx_arm     <= req_q(1) xor tx_done;

    ack_d <= tx_done & launch_run;
    u_sync_ack : entity work.sync
        generic map (WIDTH => 2, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => ack_d, q => ack_q);

    -- One stage more than busy and launch_run take, so there is no gap between the pending launch and the running one.
    launch_done_d(0) <= launch_done;
    u_sync_launch_done : entity work.sync
        generic map (WIDTH => 1, DEPTH => 3)
        port map (clk => ClkMem, areset => resetn, d => launch_done_d, q => launch_done_q);

    -- Four-phase handshake with ClkMem. It holds the framer in P_RWAIT until I3CRXFULL and its clear are over, and in
    -- P_IBI_CAP and P_DAA_CAPTURE until ibi_result_proc and dat_proc have the result. I3CxSR_mem falls two ClkMem edges
    -- after a clear starts, so that clear is over once hs_ack rises.
    u_sync_hs_req : entity work.sync
        generic map (WIDTH => 3, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => hs_req, q => hs_req_q);

    hs_ack_d(0) <= hs_ack;
    u_sync_hs_ack : entity work.sync
        generic map (WIDTH => 1, DEPTH => 2)
        port map (clk => clk, areset => resetn, d => hs_ack_d, q => hs_ack_q);

    hs_ack_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            hs_ack <= '0';
        elsif rising_edge(ClkMem) then
            if hs_req_q = "000" then
                hs_ack <= '0';
            elsif hs_req_q(HS_DAT) = '1' or
                  (hs_req_q(HS_IBI) = '1' and clr_ibip = '0') or
                  (hs_req_q(HS_RX) = '1' and I3CxSR_mem(I3CRXFULL_LSB) = '0') then
                hs_ack <= '1';
            end if;
        end if;
    end process;

    dat_proc: process(ClkMem, resetn)
        variable idx_sel : natural range 0 to 7;
    begin
        if resetn = '0' then
            dat_evalid    <= (others => '0');
            dat_dynvalid  <= (others => '0');
            dat_statvalid <= (others => '0');
            dat_idx       <= 0;
        elsif rising_edge(ClkMem) then
            if WEn(0) = '0' then
                if acc_s(SLOT_DAT) = '1' then
                    idx_sel := slv2uint(wdata(I3CIDX_MSB downto I3CIDX_LSB));
                    dat_idx <= idx_sel;
                    if idx_sel < 4 then
                        dat_evalid(idx_sel)    <= wdata(I3CEVALID_LSB);
                        dat_dynaddr(idx_sel)   <= wdata(I3CDYNADDR_MSB downto I3CDYNADDR_LSB);
                        dat_dynvalid(idx_sel)  <= wdata(I3CDYNVALID_LSB);
                        dat_stataddr(idx_sel)  <= wdata(I3CSTATADDR_MSB downto I3CSTATADDR_LSB);
                        dat_statvalid(idx_sel) <= wdata(I3CSTATVALID_LSB);
                    end if;
                elsif acc_s(SLOT_DATPID) = '1' and dat_idx < 4 then
                    dat_pid(dat_idx)(31 downto 0) <= wdata;
                elsif acc_s(SLOT_DATINFO) = '1' and dat_idx < 4 then
                    dat_pid(dat_idx)(47 downto 32) <= wdata(15 downto 0);
                    dat_bcr(dat_idx)               <= wdata(23 downto 16);
                    dat_dcr(dat_idx)               <= wdata(31 downto 24);
                end if;
            end if;

            if hs_req_q(HS_DAT) = '1' and hs_ack = '0' then
                dat_dynvalid(daa_cap_idx) <= '1';
                if t_daarun = '1' then
                    dat_pid(daa_cap_idx)    <= daa_acc(63 downto 16);
                    dat_bcr(daa_cap_idx)    <= daa_acc(15 downto 8);
                    dat_dcr(daa_cap_idx)    <= daa_acc(7 downto 0);
                    dat_evalid(daa_cap_idx) <= '1';
                end if;
            end if;
        end if;
    end process;

    -- both gates take the inverted clk so clk_baud rises half a cycle away from the levels it samples
    en_clk_baud_src <= q_en and (busy or i3c_launch or ibi_req_s2);

    cg_clk_baud_src: entity work.ClkGate
        port map (ClkIn => not clk, En => en_clk_baud_src, ClkOut => clk_baud_src);

    baud_reload <= t_ppbr when pp_rate = '1' else t_odbr;

    baud_cntr_proc: process(clk_baud_src, resetn, q_en, busy)
    begin
        if resetn = '0' or q_en = '0' or busy = '0' then
            baud_counter <= (others => '0');
        elsif rising_edge(clk_baud_src) then
            if baud_counter = "00000000" then
                baud_counter <= baud_reload;
            else
                baud_counter <= baud_counter - 1;
            end if;
        end if;
    end process;

    en_clk_baud <= '1' when baud_counter = "00000000" and en_clk_baud_src = '1' else '0';

    cg_clk_baud: entity work.ClkGate
        port map (ClkIn => not clk, En => en_clk_baud, ClkOut => clk_baud);

    cmd_7e    <= cmd_q(I3CCCC_LSB) or cmd_q(I3CDAARUN_LSB) or cmd_q(I3CDASA_LSB);
    hdr_byte  <= x"FC" when cmd_7e = '1' else cmd_q(I3CADDR_MSB downto I3CADDR_LSB) & cmd_q(I3CRNW_LSB);
    last_byte <= bool2sl(dbyte = t_dlen - 1);

    -- the transfer's settings, frozen as it leaves P_IDLE; an in-band interrupt runs in I3C mode with open-drain data
    launch_proc: process(clk_baud)
    begin
        if rising_edge(clk_baud) and live = '1' then
            if ph = P_IDLE and (i3c_launch = '1' or ibi_req_s2 = '1') then
                t_busmode <= cr_q(I3CBUSMODE_LSB) and i3c_launch;
                t_ppdata  <= cr_q(I3CSDAPP_LSB) and not cr_q(I3CBUSMODE_LSB) and i3c_launch;
                t_odbr    <= cr_q(I3CODBR_MSB downto I3CODBR_LSB);
                t_ppbr    <= cr_q(I3CPPBR_MSB downto I3CPPBR_LSB);
            end if;
            if ph = P_IDLE and i3c_launch = '1' then
                t_addr   <= cmd_q(I3CADDR_MSB downto I3CADDR_LSB);
                t_rnw    <= cmd_q(I3CRNW_LSB);
                t_stopen <= cmd_q(I3CSTOPEN_LSB);
                t_dlen   <= slv2uint(cmd_q(I3CDLEN_MSB downto I3CDLEN_LSB));
                t_ccc    <= cmd_q(I3CCCC_LSB);
                t_cccdir <= cmd_q(I3CCCCDIR_LSB);
                t_daarun <= cmd_q(I3CDAARUN_LSB);
                t_dasa   <= cmd_q(I3CDASA_LSB);
                t_cccop  <= cmd_q(I3CCCCOP_MSB downto I3CCCCOP_LSB);
            end if;
        end if;
    end process;

    rx_proc: process(resetn, clk_baud, clr_rxfull)
    begin
        if rising_edge(clk_baud) and live = '1' then
            if ph = P_RDATA and sub = 2 then
                rx_acc <= rx_acc(6 downto 0) & bool2sl(SDA_IN /= '0');
            elsif ph = P_RDATA and sub = 3 and bitno = 7 then
                I3CxRX      <= rx_acc;
                rxfull_flag <= '1';
                rx_tgl      <= not rx_tgl;
            end if;
            if ph = P_DAA_HACK and sub = 3 and ack_r = '0' and daa_has_free = '1' then
                daa_acc <= (others => '0');
            elsif ph = P_DAA_ARB and sub = 2 then
                daa_acc <= daa_acc(62 downto 0) & bool2sl(SDA_IN /= '0');
            end if;
        end if;

        if resetn = '0' then
            I3CxRX <= (others => '0');
            rx_tgl <= '0';
        end if;
        if resetn = '0' or clr_rxfull = '1' then rxfull_flag <= '0'; end if;
    end process;

    -- An unread IBI is kept: the next one is NACKed until I3CIBIP is clear, and its device tries again.
    ibip_d(0) <= ibip_flag;
    u_sync_ibip_flag : entity work.sync
        generic map (WIDTH => 1, DEPTH => 2)
        port map (clk => clk, areset => resetn, d => ibip_d, q => ibip_q);

    ibi_rx_proc: process(resetn, clk_baud, q_en)
    begin
        if resetn = '0' or q_en = '0' then
            t_ibien      <= '0';
            ibi_acc      <= (others => '0');
            ibi_mdb_acc  <= (others => '0');
            ibi_addr_cap <= (others => '0');
        elsif rising_edge(clk_baud) then
            if ph = P_IDLE and i3c_launch = '0' and ibi_req_s2 = '1' then
                t_ibien     <= cr_q(I3CIBIEN_LSB) and not ibip_q(0);
                ibi_acc     <= (others => '0');
                ibi_mdb_acc <= (others => '0');
            elsif ph = P_IBI_HDR and sub = 2 then
                ibi_acc <= ibi_acc(6 downto 0) & bool2sl(SDA_IN /= '0');
            elsif ph = P_IBI_HDR and sub = 3 and bitno = 7 then
                ibi_addr_cap <= ibi_acc(7 downto 1);
            elsif ph = P_IBI_MDB and sub = 2 then
                ibi_mdb_acc <= ibi_mdb_acc(6 downto 0) & bool2sl(SDA_IN /= '0');
            end if;
        end if;
    end process;

    ibi_result_proc: process(resetn, ClkMem, clr_ibip)
    begin
        if resetn = '0' or clr_ibip = '1' then
            ibip_flag   <= '0';
            ibi_valid   <= '0';
            ibi_hasdata <= '0';
            ibi_acked   <= '0';
            ibi_addr    <= (others => '0');
            ibi_mdb     <= (others => '0');
        elsif rising_edge(ClkMem) then
            if hs_req_q(HS_IBI) = '1' and hs_ack = '0' and q_en = '1' then
                ibip_flag   <= '1';
                ibi_valid   <= '1';
                ibi_hasdata <= ibi_bcr2;
                ibi_acked   <= '1';
                ibi_addr    <= ibi_addr_cap;
                ibi_mdb     <= ibi_mdb_acc;
            end if;
        end if;
    end process;

    fsm_proc: process(resetn, clk_baud, q_en, clr_tcif, clr_txeif, clr_anack, clr_eodf,
                      clr_arblost, clr_daadone, clr_daafull)

        procedure release_sda is
        begin
            sda_release <= '1';
            sda_pp      <= '0';
        end procedure;

        procedure drive_sda(d, pp : std_logic) is
        begin
            sda_release <= '0';
            sda_pp      <= pp;
            sda_drv     <= d;
        end procedure;

        procedure next_bit(nxt : ph_t) is
        begin
            bitno <= (bitno + 1) mod 8;
            if bitno = 7 then
                ph <= nxt;
            end if;
        end procedure;

        procedure send(b : std_logic_vector(7 downto 0); nxt : ph_t) is
        begin
            shift <= b;
            bitno <= 0;
            ph    <= nxt;
        end procedure;

        procedure shift_out(pp : std_logic; nxt : ph_t) is
        begin
            if sub = 0 then
                drive_sda(shift(7), pp);
            elsif sub = 3 then
                shift <= shift(6 downto 0) & '0';
                next_bit(nxt);
            end if;
        end procedure;

        procedure shift_in(nxt : ph_t) is
        begin
            if sub = 0 then
                release_sda;
            elsif sub = 3 then
                next_bit(nxt);
            end if;
        end procedure;

        procedure start_cond is
        begin
            if sub = 0 then
                release_sda;
            elsif sub = 2 then
                drive_sda('0', '0');
            end if;
        end procedure;

        procedure read_ack is
        begin
            if sub = 0 then
                release_sda;
            elsif sub = 2 then
                ack_r <= SDA_IN;
            end if;
        end procedure;

        procedure finish is
        begin
            tcif_flag <= '1';
            ph        <= P_DONE;
            if t_stopen = '1' then
                ph <= P_STOP;
            end if;
        end procedure;

        procedure finish_daa is
        begin
            daadone_flag <= '1';
            finish;
        end procedure;

        -- A target that ACKs the round's header drives its ID next, and a 0 there would block the STOP.
        procedure next_round is
        begin
            if daa_has_free = '1' then
                ph <= P_DAA_SR;
            else
                finish_daa;
            end if;
        end procedure;

        procedure handshake(i : in natural; next_ph : in ph_t) is
        begin
            if hs_ack_q(0) = hs_req(i) then
                hs_req(i) <= not hs_req(i);
                if hs_req(i) = '1' then
                    ph <= next_ph;
                end if;
            end if;
        end procedure;

        procedure start_data is
        begin
            dbyte   <= 0;
            pp_rate <= t_ppdata;
            if t_dlen = 0 then
                finish;
            elsif t_rnw = '1' and ph = P_ACK then
                ph <= P_RDATA;
            else
                ph <= P_WLOAD;
            end if;
        end procedure;
    begin
        if resetn = '0' or q_en = '0' then
            ph          <= P_IDLE;
            sub         <= 0;
            bitno       <= 0;
            dbyte       <= 0;
            daa_bit     <= 0;
            scl_r       <= '1';
            sda_release <= '1';
            sda_pp      <= '0';
            sda_drv     <= '1';
            pp_rate     <= '0';
            eod         <= '0';
            ack_r       <= '0';
            in_ccc_hdr  <= '0';
            busy        <= '0';
            launch_run  <= '0';
            clr_ibi_req <= '0';
            hs_req      <= "000";
            daa_cap_idx <= 0;
        elsif rising_edge(clk_baud) then
            clr_ibi_req <= '0';

            -- every bit takes four quarter steps, SCL low, high, high, low; the phases in the first arm are not bits
            case ph is
                when P_IDLE | P_START | P_WLOAD | P_RWAIT | P_DONE | P_DAA_CAPTURE | P_IBI_CAP =>
                    null;
                when others =>
                    scl_r <= bool2sl(sub = 1 or sub = 2);
                    sub   <= (sub + 1) mod 4;
            end case;

            case ph is
                when P_IDLE =>
                    release_sda;
                    scl_r   <= '1';
                    sub     <= 0;
                    pp_rate <= '0';
                    if i3c_launch = '1' then
                        busy        <= '1';
                        launch_run  <= '1';
                        launch_done <= not launch_done;
                        clr_ibi_req <= '1';
                        eod         <= '0';
                        in_ccc_hdr  <= cmd_7e;
                        send(hdr_byte, P_START);
                        if cmd_q(I3CREPSTART_LSB) = '1' then
                            ph <= P_SR;
                        end if;
                    elsif ibi_req_s2 = '1' then
                        busy        <= '1';
                        clr_ibi_req <= '1';
                        bitno       <= 0;
                        ph          <= P_IBI_HDR;
                    end if;

                when P_START =>
                    if sub = 0 then
                        drive_sda('0', '0');
                        scl_r <= '1';
                        sub   <= 1;
                    else
                        scl_r <= '0';
                        sub   <= 0;
                        ph    <= P_ADDR;
                    end if;

                when P_SR =>
                    start_cond;
                    if sub = 3 then
                        ph <= P_ADDR;
                    end if;

                when P_ADDR =>
                    shift_out('0', P_ACK);
                    if sub = 2 and shift(7) = '1' and SDA_IN = '0' then
                        arblost_flag <= '1';
                        sub          <= 0;
                        ph           <= P_DONE;
                    end if;

                when P_ACK =>
                    read_ack;
                    if sub = 3 then
                        if ack_r /= '0' then
                            anack_flag <= '1';
                            finish;
                        elsif in_ccc_hdr = '1' then
                            in_ccc_hdr <= '0';
                            pp_rate    <= '0';
                            tx_byte    <= t_cccop;
                            send(t_cccop, P_CCCOP);
                        else
                            start_data;
                        end if;
                    end if;

                when P_WLOAD =>
                    release_sda;
                    scl_r <= '0';
                    if tx_arm = '1' then
                        tx_done <= not tx_done;
                        sub     <= 0;
                        tx_byte <= regs_q(SLOT_TX)(I3CTX_MSB downto I3CTX_LSB);
                        send(regs_q(SLOT_TX)(I3CTX_MSB downto I3CTX_LSB), P_WDATA);
                    end if;

                when P_WDATA =>
                    shift_out(not t_busmode, P_WT);
                    -- Not in P_WLOAD: ClkMem must see tx_done before software can answer I3CTXEIF.
                    if sub = 0 and bitno = 0 then
                        txeif_flag <= '1';
                    end if;

                when P_WT =>
                    if sub = 0 then
                        if t_busmode = '0' then
                            drive_sda(wt_parity, '1');
                        else
                            release_sda;
                        end if;
                    elsif sub = 2 and t_busmode = '1' and SDA_IN /= '0' then
                        anack_flag <= '1';
                    elsif sub = 3 then
                        if last_byte = '1' then
                            finish;
                        else
                            dbyte <= dbyte + 1;
                            ph    <= P_WLOAD;
                        end if;
                    end if;

                when P_RDATA =>
                    shift_in(P_RT);

                when P_RT =>
                    -- I3C pulls T low to end the read; I2C pulls ACK low to ask for another byte.
                    if sub = 0 then
                        if last_byte /= t_busmode then
                            drive_sda('0', not t_busmode);
                        else
                            release_sda;
                        end if;
                    elsif sub = 2 and last_byte = '0' and t_busmode = '0' and SDA_IN = '0' then
                        eod <= '1';
                    elsif sub = 3 then
                        if last_byte = '1' then
                            finish;
                        elsif eod = '1' then
                            eodf_flag <= '1';
                            finish;
                        else
                            dbyte <= dbyte + 1;
                            ph    <= P_RWAIT;
                        end if;
                    end if;

                when P_RWAIT =>
                    release_sda;
                    scl_r <= '0';
                    bitno <= 0;
                    sub   <= 0;
                    handshake(HS_RX, P_RDATA);

                when P_STOP =>
                    if sub = 0 then
                        drive_sda('0', '0');
                    elsif sub = 2 then
                        sda_release <= '1';
                    elsif sub = 3 then
                        scl_r <= '1';
                        ph    <= P_DONE;
                    end if;

                when P_DONE =>
                    release_sda;
                    scl_r      <= '1';
                    sub        <= 0;
                    busy       <= '0';
                    launch_run <= '0';
                    ph         <= P_IDLE;

                when P_CCCOP =>
                    shift_out('1', P_CCCOP_T);

                when P_CCCOP_T =>
                    if sub = 0 then
                        drive_sda(wt_parity, '1');
                    elsif sub = 3 then
                        if t_daarun = '1' then
                            next_round;
                        elsif t_dasa = '1' then
                            if dasa_match = '1' then
                                send(t_addr & '0', P_DASA_SR);
                            else
                                anack_flag <= '1';
                                finish_daa;
                            end if;
                        elsif t_cccdir = '1' then
                            in_ccc_hdr <= '0';
                            send(t_addr & t_rnw, P_SR);
                        else
                            start_data;
                        end if;
                    end if;

                when P_DAA_SR =>
                    start_cond;
                    if sub = 3 then
                        send(x"FD", P_DAA_HDR);
                    end if;

                when P_DAA_HDR =>
                    shift_out('0', P_DAA_HACK);

                when P_DAA_HACK =>
                    read_ack;
                    if sub = 3 then
                        if ack_r = '0' and daa_has_free = '1' then
                            daa_bit <= 0;
                            ph      <= P_DAA_ARB;
                        else
                            finish_daa;
                        end if;
                    end if;

                when P_DAA_ARB =>
                    if sub = 0 then
                        release_sda;
                    elsif sub = 3 then
                        daa_bit <= (daa_bit + 1) mod 64;
                        if daa_bit = 63 then
                            daa_cap_idx  <= daa_free_idx;
                            daafull_flag <= '1';
                            send(daa_assign_addr & daa_addr_parity, P_DAA_CAPTURE);
                        end if;
                    end if;

                when P_DAA_CAPTURE =>
                    if t_daarun = '1' then
                        handshake(HS_DAT, P_DAA_ASSIGN);
                    else
                        handshake(HS_DAT, P_DASA_DATA);
                    end if;

                when P_DAA_ASSIGN =>
                    shift_out('1', P_DAA_AACK);

                when P_DAA_AACK =>
                    read_ack;
                    if sub = 3 then
                        if ack_r = '0' then
                            next_round;
                        else
                            finish_daa;
                        end if;
                    end if;

                when P_DASA_SR =>
                    start_cond;
                    if sub = 3 then
                        bitno <= 0;
                        ph    <= P_DASA_HDR;
                    end if;

                when P_DASA_HDR =>
                    shift_out('0', P_DASA_HACK);

                when P_DASA_HACK =>
                    read_ack;
                    if sub = 3 then
                        if ack_r = '0' then
                            daa_cap_idx <= dasa_idx;
                            tx_byte     <= dat_dynaddr(dasa_idx) & '0';
                            send(dat_dynaddr(dasa_idx) & '0', P_DAA_CAPTURE);
                        else
                            anack_flag <= '1';
                            finish_daa;
                        end if;
                    end if;

                when P_DASA_DATA =>
                    shift_out('1', P_DASA_DT);

                when P_DASA_DT =>
                    if sub = 0 then
                        drive_sda(wt_parity, '1');
                    elsif sub = 3 then
                        finish;
                    end if;

                when P_IBI_HDR =>
                    shift_in(P_IBI_ACK);

                when P_IBI_ACK =>
                    if sub = 0 then
                        if t_ibien = '1' then
                            drive_sda('0', '0');
                        else
                            release_sda;
                        end if;
                    elsif sub = 3 then
                        if t_ibien = '0' then
                            ph <= P_STOP;
                        elsif ibi_bcr2 = '1' then
                            bitno <= 0;
                            ph    <= P_IBI_MDB;
                        else
                            ph <= P_IBI_CAP;
                        end if;
                    end if;

                when P_IBI_MDB =>
                    shift_in(P_IBI_MDBT);

                when P_IBI_MDBT =>
                    if sub = 0 then
                        release_sda;
                    elsif sub = 3 then
                        ph <= P_IBI_CAP;
                    end if;

                when P_IBI_CAP =>
                    handshake(HS_IBI, P_STOP);
            end case;
        end if;

        if resetn = '0' then
            launch_done <= '0';
            tx_done     <= '0';
        end if;
        if resetn = '0' or clr_tcif = '1'    then tcif_flag    <= '0'; end if;
        if resetn = '0' or clr_txeif = '1'   then txeif_flag   <= '0'; end if;
        if resetn = '0' or clr_anack = '1'   then anack_flag   <= '0'; end if;
        if resetn = '0' or clr_eodf = '1'    then eodf_flag    <= '0'; end if;
        if resetn = '0' or clr_arblost = '1' then arblost_flag <= '0'; end if;
        if resetn = '0' or clr_daadone = '1' then daadone_flag <= '0'; end if;
        if resetn = '0' or clr_daafull = '1' then daafull_flag <= '0'; end if;
    end process;

    pin_sync_d <= SDA_IN & SCL_IN;

    u_sync_i3c_pins : entity work.sync
        generic map (WIDTH => 2, DEPTH => 2, RST_VAL => "11")
        port map (clk => clk, areset => resetn, d => pin_sync_d, q => pin_sync_q);

    sda_s <= pin_sync_q(1);
    scl_s <= pin_sync_q(0);

    pin_edge_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            sda_sd <= '1';
            scl_sd <= '1';
        elsif rising_edge(clk) then
            sda_sd <= sda_s;
            scl_sd <= scl_s;
        end if;
    end process;

    -- START needs SCL high in both samples
    start_det <= not sda_s and sda_sd and scl_s and scl_sd;

    ibi_sensor: process(resetn, clr_ibi_req, clk)
    begin
        if resetn = '0' or clr_ibi_req = '1' then
            ibi_req_s2 <= '0';
        elsif rising_edge(clk) then
            -- With a slow divider a target may answer the STOP before the framer is back in P_IDLE.
            if start_det = '1' and q_en = '1' and (busy = '0' or ph = P_DONE or (ph = P_STOP and sub = 3)) then
                ibi_req_s2 <= '1';
            end if;
        end if;
    end process;

    SDA_OUT <= sda_drv;
    SDA_DIR <= '0' when sda_release = '1' else
               '1' when sda_pp = '1' else
               not sda_drv;
    SCL_OUT <= '0' when t_busmode = '1' else scl_r;
    SCL_DIR <= not scl_r when t_busmode = '1' else '1';

    irq_tc   <= tcif_flag    and cr_q(I3CTCIE_LSB);
    irq_rxf  <= rxfull_flag  and cr_q(I3CRXFIE_LSB);
    irq_txe  <= txeif_flag   and cr_q(I3CTXEIE_LSB);
    irq_nack <= anack_flag   and cr_q(I3CERRIE_LSB);
    irq_eod  <= eodf_flag    and cr_q(I3CERRIE_LSB);
    irq_arb  <= arblost_flag and cr_q(I3CERRIE_LSB);
    irq_daa  <= daadone_flag and cr_q(I3CDAAIE_LSB);
    irq_ibi  <= ibip_flag    and cr_q(I3CIBIIE_LSB);

end behavioral;
