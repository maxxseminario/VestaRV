-- VestaRV: NFC controller
-- ISO/IEC 14443-3 Type A tag emulation: the digital protocol engine only, the RF front end being off-die behind the
-- rf_* pins. EnMemPeriph and WEn are active-low.
-- Domains: ClkMem (gated bus and registers), clk (flags and synchronizers) and rf_clk (carrier-derived protocol core),
-- joined by levels, toggles and handshakes.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.nfc_regs_pkg.all;

entity NFC is
    port (
        -- Clock and reset
        clk          : in  std_logic;
        resetn       : in  std_logic;

        -- Interrupts
        irq_field    : out std_logic;
        irq_rxf      : out std_logic;
        irq_txdone   : out std_logic;
        irq_crcerr   : out std_logic;

        -- Register bus
        ClkMem       : in  std_logic;
        EnMemPeriph  : in  std_logic;
        WEn          : in  std_logic_vector(3 downto 0);
        MABPart      : in  std_logic_vector(7 downto 2);
        wdata        : in  std_logic_vector(31 downto 0);
        rdata_out    : out std_logic_vector(31 downto 0);

        -- RF front end
        rf_clk       : in  std_logic;
        field_detect : in  std_logic;
        rf_rx        : in  std_logic;
        rf_txmod     : out std_logic;
        rf_tx_en     : out std_logic;
        afe_en       : out std_logic;

        -- Event fabric
        evt_field    : out std_logic;
        evt_rxframe  : out std_logic
    );
end NFC;

architecture behavioral of NFC is

    -- === Functions ===
    -- Adds one byte to the Type A checksum
    function crc_a_byte(
        crc_in : std_logic_vector(15 downto 0);
        b      : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable c : std_logic_vector(15 downto 0);
    begin
        c := crc_in;
        c(7 downto 0) := c(7 downto 0) xor b;
        for i in 0 to 7 loop
            if c(0) = '1' then
                c := ('0' & c(15 downto 1)) xor x"8408";
            else
                c := '0' & c(15 downto 1);
            end if;
        end loop;
        return c;
    end function;

    -- Byte with its odd parity bit
    function with_parity(b : std_logic_vector(7 downto 0)) return std_logic_vector is
    begin
        return odd_parity(b) & b;
    end function;

    -- Shifts a byte right by a variable amount
    function shr8(
        b : std_logic_vector(7 downto 0);
        n : natural) return std_logic_vector is
        variable r : std_logic_vector(7 downto 0) := (others => '0');
    begin
        for j in 0 to 7 loop
            if j + n <= 7 then
                r(j) := b(j + n);
            end if;
        end loop;
        return r;
    end function;

    -- === Types ===
    -- Tag states of the protocol
    type iso_t is (
        POWER_OFF,
        ISO_IDLE,
        ISO_READY,
        ISO_ACTIVE,
        ISO_HALT
    );
    signal iso_state : iso_t;

    -- Steps from a received frame to its reply
    type act_t is (
        ACT_LISTEN,
        ACT_PARSE,
        ACT_DECIDE,
        ACT_FDT,
        ACT_COMPOSE,
        ACT_TX,
        ACT_TXWAIT
    );
    signal act : act_t;

    -- Payload and receive buffers
    type mem64_t is array (0 to 63) of std_logic_vector(7 downto 0);
    type rxwin_t is array (0 to 8) of std_logic_vector(7 downto 0);

    -- Source of the reply bytes
    type rsrc_t is (
        RS_ATQA,
        RS_UID,
        RS_SAK,
        RS_PAY
    );
    type pay16_t is array (0 to 15) of std_logic_vector(7 downto 0);

    -- Reply composer steps
    type cmp_t is (
        CMP_BYTES,
        CMP_CRCLO,
        CMP_CRCHI,
        CMP_FIN
    );

    -- Transmitter phases
    type txph_t is (
        TXP_IDLE,
        TXP_SOF,
        TXP_DATA,
        TXP_EOF,
        TXP_DONE
    );
    type tfeed_t is (
        TF_BYTES,
        TF_CRCHI,
        TF_DONE
    );

    -- Reply and next state chosen for a frame
    type decision_t is record
        reply  : std_logic;
        src    : rsrc_t;
        len    : natural range 0 to 32;
        start  : natural range 0 to 4;
        split  : std_logic;
        splitb : natural range 0 to 7;
        appcrc : std_logic;
        crcerr : std_logic;
        state  : iso_t;
    end record;
    constant DEC_NONE : decision_t := (
        reply  => '0',
        src    => RS_ATQA,
        len    => 0,
        start  => 0,
        split  => '0',
        splitb => 0,
        appcrc => '0',
        crcerr => '0',
        state  => POWER_OFF
    );

    -- === Signal declarations ===
    -- Register file
    signal regs_q     : reg_arr_t;
    signal hw_rd_s    : reg_arr_t;
    signal hw_we_s    : reg_arr_t;
    signal hw_wdata_s : reg_arr_t;
    signal acc_s      : std_logic_vector(0 to NWORDS-1);
    signal idx_inc    : std_logic;
    signal idx_next   : std_logic_vector(5 downto 0);

    -- Tag identity and timing
    signal NFCxUID : std_logic_vector(31 downto 0);
    signal NFCxTIM : std_logic_vector(31 downto 0);
    signal NFCxCFG : std_logic_vector(23 downto 0);

    -- Status flags
    signal sr_evt     : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal sr_clr     : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal sr_flags   : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal evt_prev   : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal sr_level_d : std_logic_vector(2 downto 0);
    signal sr_level_q : std_logic_vector(2 downto 0);

    -- Payload window
    signal payload_mem : mem64_t;

    -- Received frame and status for the registers
    signal rxbuf_sh        : rxwin_t;
    signal rxbuf_mem       : rxwin_t;
    signal rxst_mem        : std_logic_vector(17 downto 0);
    signal dbg_mem         : std_logic_vector(31 downto 0);
    signal data_rd         : std_logic_vector(7 downto 0);
    signal NFCxSR_rd       : std_logic_vector(NFCSTATE_MSB downto NFCBUSY_LSB);
    signal state_mcap      : std_logic_vector(3 downto 0);
    signal state_m2        : std_logic_vector(3 downto 0);
    signal state_mreq      : std_logic;
    signal state_mack      : std_logic;
    signal state_mreq_prev : std_logic;
    signal rx_pub_ev       : std_logic;
    signal dbg_ev          : std_logic;
    signal rx_pub_tgl      : std_logic;
    signal dbg_tgl         : std_logic;
    signal nfcen_rprev     : std_logic;
    signal rx_pub_prev     : std_logic;
    signal dbg_prev        : std_logic;
    signal state_mreq_q    : std_logic_vector(0 downto 0);
    signal state_mack_q    : std_logic_vector(0 downto 0);
    signal pub_tgl_d       : std_logic_vector(1 downto 0);
    signal pub_tgl_q       : std_logic_vector(1 downto 0);

    -- Control bits and window index
    signal nfcen        : std_logic;
    signal listen_bit   : std_logic;
    signal autoread_bit : std_logic;
    signal fieldie      : std_logic;
    signal rxfie        : std_logic;
    signal txie         : std_logic;
    signal crcie        : std_logic;
    signal idx_ainc     : std_logic;
    signal idx_sel      : std_logic;
    signal idx          : natural range 0 to 63;

    -- Requests to the RF clock
    signal halt_req_tgl : std_logic;
    signal pay_wr_tgl   : std_logic;

    -- RF status in the free-running clock
    signal field_s2       : std_logic_vector(0 downto 0);
    signal state_req_q    : std_logic_vector(0 downto 0);
    signal state_ack_q    : std_logic_vector(0 downto 0);
    signal field_live     : std_logic;
    signal evt_field_tgl  : std_logic;
    signal evt_rxf_tgl    : std_logic;
    signal busy_s2        : std_logic;
    signal halted_s2      : std_logic;
    signal state_req      : std_logic;
    signal state_ack      : std_logic;
    signal state_req_prev : std_logic;
    signal evt_lvl_d      : std_logic_vector(3 downto 0);
    signal evt_lvl_q      : std_logic_vector(3 downto 0);
    signal state_s2       : std_logic_vector(3 downto 0);
    signal state_cap      : std_logic_vector(3 downto 0);
    signal stat_lvl_d     : std_logic_vector(1 downto 0);
    signal stat_lvl_q     : std_logic_vector(1 downto 0);

    -- Control in the RF clock
    signal nfcen_r1   : std_logic;
    signal nfcen_r2   : std_logic;
    signal listen_r1  : std_logic;
    signal listen_r2  : std_logic;
    signal field_r1   : std_logic;
    signal field_r2   : std_logic;
    signal halt_r1    : std_logic;
    signal halt_r2    : std_logic;
    signal halt_rprev : std_logic;
    signal halt_pulse : std_logic;

    -- Event levels and state from the RF clock
    signal rf_rxframe_lvl : std_logic;
    signal rf_txdone_lvl  : std_logic;
    signal rf_crcerr_lvl  : std_logic;
    signal rf_parerr_lvl  : std_logic;
    signal rf_busy        : std_logic;
    signal rf_halted      : std_logic;
    signal rf_state       : std_logic_vector(3 downto 0);

    -- Receiver
    signal rx_s2        : std_logic_vector(0 downto 0);
    signal rx_prev      : std_logic;
    signal rx_rstn      : std_logic;
    signal rx_active    : std_logic;
    signal soc_period   : std_logic;
    signal pause_seen   : std_logic;
    signal pause_second : std_logic;
    signal prev_nopause : std_logic;
    signal rx_soc       : std_logic;
    signal rx_eoc       : std_logic;
    signal last_rx_bit  : std_logic;
    signal rx_par_acc   : std_logic;
    signal rx_pause     : std_logic;
    signal rx_open      : std_logic;
    signal rx_bound     : std_logic;
    signal rx_defer     : std_logic;
    signal rx_bit       : std_logic;
    signal rx_close     : std_logic;
    signal etu_cnt      : std_logic_vector(15 downto 0);
    signal t_etu        : std_logic_vector(15 downto 0);
    signal t_etu_half   : std_logic_vector(15 downto 0);
    signal crc_run      : std_logic_vector(15 downto 0);
    signal crc_m1       : std_logic_vector(15 downto 0);
    signal crc_m2       : std_logic_vector(15 downto 0);
    signal since_pause  : std_logic_vector(16 downto 0);
    signal t_eoc_thresh : std_logic_vector(16 downto 0);
    signal rx_win       : std_logic_vector(8 downto 0);
    signal rx_wn        : natural range 0 to 8;
    signal rx_nbits     : natural range 0 to 9;
    signal rxb_m1       : std_logic_vector(7 downto 0);
    signal rxb_m2       : std_logic_vector(7 downto 0);

    -- Settings held for the current frame
    signal t_uid      : std_logic_vector(31 downto 0);
    signal t_atqa     : std_logic_vector(15 downto 0);
    signal t_fdt      : std_logic_vector(15 downto 0);
    signal t_sak      : std_logic_vector(7 downto 0);
    signal t_autoread : std_logic;
    signal fdt_cnt    : std_logic_vector(16 downto 0);

    -- Result of the received frame
    signal rx_cmd         : std_logic_vector(7 downto 0);
    signal rx_len         : std_logic_vector(7 downto 0);
    signal rx_crcok       : std_logic;
    signal rx_parok       : std_logic;
    signal rx_frame_count : std_logic_vector(15 downto 0);
    signal tx_frame_count : std_logic_vector(15 downto 0);

    -- Reply and payload copy
    signal resp_src    : rsrc_t;
    signal byte_ptr    : natural range 0 to 31;
    signal src_byte    : std_logic_vector(7 downto 0);
    signal bcc_s       : std_logic_vector(7 downto 0);
    signal resp_len    : natural range 0 to 32;
    signal resp_start  : natural range 0 to 32;
    signal rx_nbytes   : natural range 0 to 255;
    signal resp_split  : std_logic;
    signal resp_appcrc : std_logic;
    signal do_respond  : std_logic;
    signal pay_copy    : std_logic;
    signal pay_mark    : std_logic;
    signal pay_dirty   : std_logic;
    signal pay_busy    : std_logic;
    signal is_short    : std_logic;
    signal resp_splitb : natural range 0 to 7;
    signal pay_wait    : natural range 0 to 7;
    signal next_state  : iso_t;
    signal pay_wr_s2   : std_logic_vector(0 downto 0);
    signal paybuf      : pay16_t;
    signal pay_ptr     : natural range 0 to 63;
    signal pay_wi      : natural range 0 to 15;
    signal shortval    : std_logic_vector(6 downto 0);

    -- Frame decision
    signal dec        : decision_t;
    signal ac_match   : std_logic;
    signal sel_match  : std_logic;
    signal respond    : std_logic;
    signal fdt_done   : std_logic;
    signal reply_drop : std_logic;
    signal ac_nfull   : natural range 0 to 4;
    signal ac_rbits   : natural range 0 to 7;

    -- Reply composer
    signal cmp_ph  : cmp_t;
    signal cmp_k   : natural range 0 to 32;
    signal cmp_wr  : natural range 0 to 511;
    signal crc_cmp : std_logic_vector(15 downto 0);

    -- Transmitter
    signal txph      : txph_t;
    signal tx_start  : std_logic;
    signal tx_active : std_logic;
    signal tx_done   : std_logic;
    signal subc_lvl  : std_logic;
    signal tx_modnow : std_logic;
    signal tx_sh     : std_logic_vector(8 downto 0);
    signal tx_grp    : natural range 0 to 9;
    signal tx_bptr   : natural range 0 to 31;
    signal tx_fph    : tfeed_t;
    signal tx_nbits  : natural range 0 to 512;
    signal tx_bidx   : natural range 0 to 511;
    signal tx_half   : natural range 0 to 1;
    signal tx_tick   : std_logic_vector(15 downto 0);
    signal t_subc    : std_logic_vector(7 downto 0);
    signal subc_cnt  : std_logic_vector(7 downto 0);

begin

    -- === Register fields, status and interrupts ===
    -- Control bits
    nfcen        <= regs_q(SLOT_CR)(NFCEN_LSB);
    listen_bit   <= regs_q(SLOT_CR)(NFCLISTEN_LSB);
    fieldie      <= regs_q(SLOT_CR)(NFCFIELDIE_LSB);
    rxfie        <= regs_q(SLOT_CR)(NFCRXFIE_LSB);
    txie         <= regs_q(SLOT_CR)(NFCTXIE_LSB);
    crcie        <= regs_q(SLOT_CR)(NFCCRCIE_LSB);
    autoread_bit <= regs_q(SLOT_CR)(NFCAUTOREAD_LSB);

    -- Window index
    idx      <= slv2uint(regs_q(SLOT_IDX)(NFCIDX_MSB downto NFCIDX_LSB));
    idx_ainc <= regs_q(SLOT_IDX)(NFCIDXAINC_LSB);
    idx_sel  <= regs_q(SLOT_IDX)(NFCIDXSEL_LSB);

    -- Tag identity and timing
    NFCxUID  <= regs_q(SLOT_UID)(NFCUID_MSB downto NFCUID_LSB);
    NFCxCFG  <= regs_q(SLOT_CFG)(NFCSAK_MSB downto NFCATQA_LSB);
    NFCxTIM  <= regs_q(SLOT_TIM)(NFCSUBCDIV_MSB downto NFCFDT_LSB);

    -- Status levels
    sr_level_d <= halted_s2 & field_live & busy_s2;

    -- Busy, halted and tag state from the protocol core
    rf_busy   <= '1' when rx_active = '1' or rx_eoc = '1' or tx_active = '1' or act /= ACT_LISTEN else '0';
    rf_halted <= '1' when iso_state = ISO_HALT else '0';
    rf_state  <= x"0" when iso_state = POWER_OFF else
                 x"1" when iso_state = ISO_IDLE  else
                 x"2" when iso_state = ISO_READY else
                 x"3" when iso_state = ISO_ACTIVE else x"4";

    -- Front end is on while the tag listens
    afe_en <= nfcen and listen_bit;

    -- Events, as toggles
    evt_field   <= evt_field_tgl;
    evt_rxframe <= evt_rxf_tgl;

    -- Interrupts
    irq_field   <= sr_flags(NFCFIELDF_LSB) and fieldie;
    irq_rxf     <= sr_flags(NFCRXFRAMEF_LSB) and rxfie;
    irq_txdone  <= sr_flags(NFCTXDONEF_LSB) and txie;
    irq_crcerr  <= (sr_flags(NFCCRCERRF_LSB) or sr_flags(NFCPARERRF_LSB)) and crcie;

    -- === Reply bytes ===
    -- Check byte of the tag identity
    bcc_s <= t_uid(7 downto 0) xor t_uid(15 downto 8) xor t_uid(23 downto 16) xor t_uid(31 downto 24);

    -- Byte asked for by the composer or the transmitter
    byte_ptr <= cmp_k when act = ACT_COMPOSE else tx_bptr;

    -- Selects the reply byte
    src_byte_mux: process(
        resp_src,
        byte_ptr,
        t_atqa,
        t_sak,
        t_uid,
        bcc_s,
        paybuf)
    begin
        case resp_src is
            when RS_ATQA =>
                if byte_ptr = 0 then
                    src_byte <= t_atqa(7 downto 0);
                else
                    src_byte <= t_atqa(15 downto 8);
                end if;
            when RS_UID =>
                case byte_ptr is
                    when 0      => src_byte <= t_uid(7 downto 0);
                    when 1      => src_byte <= t_uid(15 downto 8);
                    when 2      => src_byte <= t_uid(23 downto 16);
                    when 3      => src_byte <= t_uid(31 downto 24);
                    when others => src_byte <= bcc_s;
                end case;
            when RS_SAK =>
                src_byte <= t_sak;
            when others =>
                if byte_ptr <= 15 then
                    src_byte <= paybuf(byte_ptr);
                else
                    src_byte <= (others => '0');
                end if;
        end case;
    end process;

    -- === Status to the registers ===
    -- Brings the status levels to the register clock
    u_sync_sr_level : entity work.sync
        generic map (
            WIDTH => 3,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => sr_level_d,
            q      => sr_level_q
        );

    -- Brings the new-frame and counter toggles to the register clock
    pub_tgl_d <= dbg_tgl & rx_pub_tgl;

    u_sync_rf_pub : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => pub_tgl_d,
            q      => pub_tgl_q
        );

    -- Copies the received frame and counters to the register clock
    rf_cap_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            rx_pub_prev <= '0';
            dbg_prev    <= '0';
            rxst_mem    <= (others => '0');
            dbg_mem     <= (others => '0');
            rxbuf_sh    <= (others => (others => '0'));
        elsif rising_edge(ClkMem) then
            rx_pub_prev <= pub_tgl_q(0);
            dbg_prev    <= pub_tgl_q(1);
            if pub_tgl_q(0) /= rx_pub_prev then
                rxst_mem <= rx_parok & rx_crcok & rx_len & rx_cmd;
                rxbuf_sh <= rxbuf_mem;
            end if;
            if pub_tgl_q(1) /= dbg_prev then
                dbg_mem <= tx_frame_count & rx_frame_count;
            end if;
        end if;
    end process;

    -- Tag state handshake to the register clock
    u_sync_state_mreq : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d(0)   => state_mreq,
            q      => state_mreq_q
        );

    u_sync_state_mack : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => state_mack,
            q      => state_mack_q
        );

    -- Sends each new tag state
    state_bus_src: process(clk, resetn)
    begin
        if resetn = '0' then
            state_mcap <= (others => '0');
            state_mreq <= '0';
        elsif rising_edge(clk) then
            if state_mreq = state_mack_q(0) and state_s2 /= state_mcap then
                state_mcap <= state_s2;
                state_mreq <= not state_mreq;
            end if;
        end if;
    end process;

    -- Receives the tag state
    state_bus_dst: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            state_m2        <= (others => '0');
            state_mreq_prev <= '0';
            state_mack      <= '0';
        elsif rising_edge(ClkMem) then
            state_mreq_prev <= state_mreq_q(0);
            if state_mreq_q(0) /= state_mreq_prev then
                state_m2   <= state_mcap;
                state_mack <= not state_mack;
            end if;
        end if;
    end process;

    -- Status register
    NFCxSR_rd <= state_m2 & sr_level_q(2 downto 1) & sr_flags & sr_level_q(0);

    -- Events and flag clears
    sr_evt <= (evt_lvl_q & field_live) and not evt_prev;
    sr_clr <= W1C(SLOT_SR)(sr_clr'range) and wdata(sr_clr'range) and (sr_clr'range => acc_s(SLOT_SR) and not WEn(0));

    -- Status flags
    u_flags: entity work.w1c_flags
        generic map (
            WIDTH => sr_evt'length,
            COUNT => 2
        )
        port map (
            clk    => clk,
            ClkMem => ClkMem,
            resetn => resetn,
            evt    => sr_evt,
            clr    => sr_clr,
            new_q  => open,
            flags  => sr_flags
        );

    -- Reads the payload window or the received frame
    data_rd_mux: process(
        idx_sel,
        idx,
        rxbuf_sh,
        payload_mem)
    begin
        if idx_sel = '0' then
            data_rd <= payload_mem(idx);
        elsif idx <= 8 then
            data_rd <= rxbuf_sh(idx);
        else
            data_rd <= (others => '0');
        end if;
    end process;

    -- === Registers ===
    -- Read values that do not come from storage
    hw_rd_s <= (
        SLOT_SR   => (31 downto NFCxSR_rd'high + 1 => '0') & NFCxSR_rd,
        SLOT_RXST => (31 downto rxst_mem'high + 1  => '0') & rxst_mem,
        SLOT_DATA => (31 downto data_rd'high + 1   => '0') & data_rd,
        SLOT_DBG  => dbg_mem,
        others    => (others => '0')
    );

    -- Moves the window index on after each data access
    idx_inc  <= acc_s(SLOT_DATA) and idx_ainc;
    idx_next <= uint2slv((idx + 1) mod 64, 6);

    hw_we_s    <= (
        SLOT_IDX => (NFCIDX_MSB downto NFCIDX_LSB => idx_inc, others => '0'),
        others   => (others => '0')
    );
    hw_wdata_s <= (
        SLOT_IDX => (31 downto NFCIDX_MSB + 1 => '0') & idx_next,
        others   => (others => '0')
    );

    -- Register file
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
            RDTHRU      => "0000000100",
            STROBE_HOLD => true
        )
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
            hw_we       => hw_we_s,
            hw_wdata    => hw_wdata_s,
            acc_hit     => acc_s
        );

    -- Payload window writes and the halt clear request
    reg_write: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            halt_req_tgl <= '0';
            pay_wr_tgl   <= '0';
            payload_mem  <= (others => (others => '0'));
        elsif rising_edge(ClkMem) then
            if acc_s(SLOT_CR) = '1' and WEn(0) = '0' and wdata(NFCHALTCLR_LSB) = '1' then
                halt_req_tgl <= not halt_req_tgl;
            end if;
            if acc_s(SLOT_DATA) = '1' and WEn(0) = '0' and idx_sel = '0' then
                payload_mem(idx) <= wdata(NFCDATA_MSB downto NFCDATA_LSB);
                pay_wr_tgl       <= not pay_wr_tgl;
            end if;
        end if;
    end process;

    -- === Clock domain crossing ===
    -- Synchronizes the field detector
    u_sync_field_detect : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => field_detect,
            q      => field_s2
        );

    -- Brings the RF event levels to the free-running clock
    evt_lvl_d <= rf_parerr_lvl & rf_crcerr_lvl & rf_txdone_lvl & rf_rxframe_lvl;

    u_sync_rf_evt_lvl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => evt_lvl_d,
            q      => evt_lvl_q
        );

    -- Brings the busy and halted levels to the free-running clock
    stat_lvl_d <= rf_halted & rf_busy;

    u_sync_rf_status : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => stat_lvl_d,
            q      => stat_lvl_q
        );

    busy_s2   <= stat_lvl_q(0);
    halted_s2 <= stat_lvl_q(1);

    -- Edge detectors and event toggles
    bcdc: process(clk, resetn)
    begin
        if resetn = '0' then
            field_live    <= '0';
            evt_prev      <= (others => '0');
            evt_field_tgl <= '0';
            evt_rxf_tgl   <= '0';
        elsif rising_edge(clk) then
            field_live    <= field_s2(0);
            evt_prev      <= evt_lvl_q & field_live;
            evt_field_tgl <= evt_field_tgl xor sr_evt(NFCFIELDF_LSB);
            evt_rxf_tgl   <= evt_rxf_tgl xor sr_evt(NFCRXFRAMEF_LSB);
        end if;
    end process;

    -- Tag state handshake from the RF clock
    u_sync_state_req : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => state_req,
            q      => state_req_q
        );

    u_sync_state_ack : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => rf_clk,
            areset => resetn,
            d(0)   => state_ack,
            q      => state_ack_q
        );

    -- Sends each new tag state
    state_mcp_src: process(rf_clk, resetn)
    begin
        if resetn = '0' then
            state_cap <= (others => '0');
            state_req <= '0';
        elsif rising_edge(rf_clk) then
            if state_req = state_ack_q(0) and rf_state /= state_cap then
                state_cap <= rf_state;
                state_req <= not state_req;
            end if;
        end if;
    end process;

    -- Receives the tag state
    state_mcp_dst: process(clk, resetn)
    begin
        if resetn = '0' then
            state_s2       <= (others => '0');
            state_req_prev <= '0';
            state_ack      <= '0';
        elsif rising_edge(clk) then
            state_req_prev <= state_req_q(0);
            if state_req_q(0) /= state_req_prev then
                state_s2  <= state_cap;
                state_ack <= not state_ack;
            end if;
        end if;
    end process;

    -- Brings the control bits and field level to the RF clock
    rfsync: process(rf_clk, resetn)
    begin
        if resetn = '0' then
            nfcen_r1   <= '0';
            nfcen_r2   <= '0';
            listen_r1  <= '0';
            listen_r2  <= '0';
            field_r1   <= '0';
            field_r2   <= '0';
            halt_r1    <= '0';
            halt_r2    <= '0';
            halt_rprev <= '0';
        elsif rising_edge(rf_clk) then
            nfcen_r1   <= nfcen;
            nfcen_r2   <= nfcen_r1;
            listen_r1  <= listen_bit;
            listen_r2  <= listen_r1;
            field_r1   <= field_live;
            field_r2   <= field_r1;
            halt_r1    <= halt_req_tgl;
            halt_r2    <= halt_r1;
            halt_rprev <= halt_r2;
        end if;
    end process;
    halt_pulse <= halt_r2 xor halt_rprev;

    -- Brings the payload write toggle to the RF clock
    u_sync_pay_wr_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => rf_clk,
            areset => resetn,
            d(0)   => pay_wr_tgl,
            q      => pay_wr_s2
        );

    -- Tells the register clock about new frames and counts
    rf_pub_proc: process(rf_clk, resetn)
    begin
        if resetn = '0' then
            rx_pub_tgl  <= '0';
            dbg_tgl     <= '0';
            nfcen_rprev <= '0';
        elsif rising_edge(rf_clk) then
            nfcen_rprev <= nfcen_r2;
            if rx_pub_ev = '1' or (nfcen_rprev = '1' and nfcen_r2 = '0') then
                rx_pub_tgl <= not rx_pub_tgl;
            end if;
            if dbg_ev = '1' or (nfcen_rprev = '1' and nfcen_r2 = '0') then
                dbg_tgl <= not dbg_tgl;
            end if;
        end if;
    end process;

    -- === Receiver ===
    -- Receiver is held in reset while the block is off
    rx_rstn <= resetn and nfcen_r2;

    -- Synchronizes the received signal
    u_sync_rf_rx : entity work.sync
        generic map (
            WIDTH   => 1,
            DEPTH   => 2,
            RST_VAL => "1"
        )
        port map (
            clk    => rf_clk,
            areset => rx_rstn,
            d(0)   => rf_rx,
            q      => rx_s2
        );

    -- Miller decoder: a pause in the second half of a bit period is a 1, in the first half a 0. A period without a
    -- pause is a 0 deferred by one period, and two of them in a row end the frame.
    rx_pause <= rx_prev and not rx_s2(0);
    rx_open  <= field_r2 and not rx_active and rx_pause;
    rx_bound <= field_r2 and rx_active and bool2sl(unsigned(etu_cnt) = unsigned(t_etu) - 1);
    rx_defer <= rx_bound and not soc_period and prev_nopause;
    rx_bit   <= rx_bound and not soc_period and pause_seen;
    rx_close <= (rx_defer and not pause_seen) or
                (field_r2 and rx_active and bool2sl(unsigned(since_pause) >= unsigned(t_eoc_thresh)));

    -- Times the bit periods and finds the start and end of a frame
    rx_timing: process(
        rf_clk,
        resetn,
        nfcen_r2)
        variable etu16 : std_logic_vector(15 downto 0);
        variable half  : std_logic_vector(15 downto 0);
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            rx_prev      <= '1';
            rx_soc       <= '0';
            rx_eoc       <= '0';
            rx_active    <= '0';
            soc_period   <= '0';
            prev_nopause <= '0';
            etu_cnt      <= (others => '0');
            pause_seen   <= '0';
            pause_second <= '0';
            since_pause  <= (others => '0');
            t_etu        <= x"0080";
            t_etu_half   <= x"0040";
            t_eoc_thresh <= '0' & x"0140";
        elsif rising_edge(rf_clk) then
            rx_prev <= rx_s2(0);
            rx_soc  <= rx_open;
            rx_eoc  <= rx_close;

            if field_r2 = '0' or rx_open = '1' then
                rx_active    <= rx_open;
                soc_period   <= rx_open;
                prev_nopause <= '0';
                etu_cnt      <= (others => '0');
                pause_seen   <= '0';
                pause_second <= '0';
                since_pause  <= (others => '0');
            elsif rx_active = '1' then
                rx_active <= not rx_close;
                if rx_pause = '1' then
                    pause_seen   <= '1';
                    pause_second <= bool2sl(unsigned(etu_cnt) >= unsigned(t_etu_half));
                    since_pause  <= (others => '0');
                else
                    since_pause <= std_logic_vector(unsigned(since_pause) + 1);
                end if;
                if rx_bound = '1' then
                    etu_cnt      <= (others => '0');
                    soc_period   <= '0';
                    prev_nopause <= not (soc_period or pause_seen or prev_nopause);
                    pause_seen   <= '0';
                    pause_second <= '0';
                else
                    etu_cnt <= std_logic_vector(unsigned(etu_cnt) + 1);
                end if;
            end if;

            if rx_open = '1' then
                etu16 := x"00" & NFCxTIM(NFCETU_MSB downto NFCETU_LSB);
                half  := '0' & etu16(15 downto 1);
                -- start at 4, not 0, so the bit boundary falls clear of a first-half pause
                etu_cnt      <= x"0004";
                t_etu        <= etu16;
                t_etu_half   <= half;
                t_eoc_thresh <= std_logic_vector(resize(unsigned(etu16), 17) + unsigned(etu16) + unsigned(half));
            end if;
        end if;
    end process;

    -- Collects the bits into bytes, checks parity and CRC as they arrive, and gives the verdict on the closing edge.
    rx_decode: process(
        rf_clk,
        resetn,
        nfcen_r2)
        variable w     : std_logic_vector(8 downto 0);
        variable wn    : natural range 0 to 8;
        variable wk    : natural range 0 to 8;
        variable nbits : natural range 0 to 9;
        variable nby   : natural range 0 to 255;
        variable bb    : std_logic_vector(7 downto 0);
        variable bm1   : std_logic_vector(7 downto 0);
        variable bm2   : std_logic_vector(7 downto 0);
        variable cv    : std_logic_vector(15 downto 0);
        variable cv1   : std_logic_vector(15 downto 0);
        variable cv2   : std_logic_vector(15 downto 0);
        variable par   : std_logic;
        variable lastb : std_logic;

        -- Clears the collected frame
        procedure open_frame is
        begin
            w     := (others => '0');
            wn    := 0;
            nbits := 0;
            nby   := 0;
            cv    := x"6363";
            cv1   := x"6363";
            cv2   := x"6363";
            bm1   := (others => '0');
            bm2   := (others => '0');
            par   := '1';
            lastb := '0';
        end procedure;

        -- Bytes past the receive buffer are counted and checked, but not stored
        procedure close_byte is
        begin
            bb := w(7 downto 0);
            -- The first byte clears what the previous frame left
            if nby = 0 then
                rxbuf_mem <= (others => (others => '0'));
            end if;
            if nby <= 8 then
                wk := nby;
                rxbuf_mem(wk) <= bb;
            end if;
            if odd_parity(bb) /= w(8) then
                par := '0';
            end if;
            cv2 := cv1;
            cv1 := cv;
            cv  := crc_a_byte(cv, bb);
            bm2 := bm1;
            bm1 := bb;
            if nby < 255 then
                nby := nby + 1;
            end if;
            w  := (others => '0');
            wn := 0;
        end procedure;

        -- Adds a bit and closes the byte when it is full
        procedure insert_bit(b : std_logic) is
        begin
            w(wn) := b;
            lastb := b;
            if nbits < 9 then
                nbits := nbits + 1;
            end if;
            if wn = 8 then
                close_byte;
            else
                wn := wn + 1;
            end if;
        end procedure;
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            rx_win      <= (others => '0');
            rx_wn       <= 0;
            rx_nbits    <= 0;
            rx_nbytes   <= 0;
            crc_run     <= (others => '0');
            crc_m1      <= (others => '0');
            crc_m2      <= (others => '0');
            rxb_m1      <= (others => '0');
            rxb_m2      <= (others => '0');
            rx_par_acc  <= '1';
            last_rx_bit <= '0';
            rx_cmd      <= (others => '0');
            rx_len      <= (others => '0');
            rx_crcok    <= '0';
            rx_parok    <= '0';
            is_short    <= '0';
            shortval    <= (others => '0');
            rxbuf_mem   <= (others => (others => '0'));
        elsif rising_edge(rf_clk) then
            w     := rx_win;
            wn    := rx_wn;
            nbits := rx_nbits;
            nby   := rx_nbytes;
            cv    := crc_run;
            cv1   := crc_m1;
            cv2   := crc_m2;
            bm1   := rxb_m1;
            bm2   := rxb_m2;
            par   := rx_par_acc;
            lastb := last_rx_bit;

            if rx_open = '1' then
                open_frame;
            end if;
            if rx_defer = '1' then
                insert_bit('0');
            end if;
            if rx_bit = '1' then
                insert_bit(pause_second);
            end if;

            rx_win      <= w;
            rx_wn       <= wn;
            rx_nbits    <= nbits;
            rx_nbytes   <= nby;
            crc_run     <= cv;
            crc_m1      <= cv1;
            crc_m2      <= cv2;
            rxb_m1      <= bm1;
            rxb_m2      <= bm2;
            rx_par_acc  <= par;
            last_rx_bit <= lastb;

            -- Result of the frame, short or standard
            if rx_close = '1' then
                if nbits <= 8 then
                    is_short  <= '1';
                    shortval  <= w(6 downto 0);
                    rx_cmd    <= '0' & w(6 downto 0);
                    rx_len    <= x"00";
                    rx_parok  <= '1';
                    rx_crcok  <= '0';
                    rxbuf_mem <= (others => (others => '0'));
                else
                    is_short <= '0';
                    shortval <= (others => '0');
                    rx_cmd   <= rxbuf_mem(0);
                    rx_len   <= uint2slv(nby, 8);
                    rx_parok <= par;
                    rx_crcok <= bool2sl(nby >= 2 and cv2 = bm1 & bm2);
                end if;
            end if;
        end if;
    end process;

    -- === Transmitter ===
    -- Sends the reply bits with parity and checksum
    tx_encode: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            txph      <= TXP_IDLE;
            tx_active <= '0';
            tx_done   <= '0';
            tx_bidx   <= 0;
            tx_half   <= 0;
            tx_tick   <= (others => '0');
            subc_cnt  <= (others => '0');
            subc_lvl  <= '0';
            t_subc    <= x"08";
            tx_sh     <= (others => '0');
            tx_grp    <= 0;
            tx_bptr   <= 0;
            tx_fph    <= TF_BYTES;
        elsif rising_edge(rf_clk) then
            tx_done <= '0';
            case txph is
                -- Wait for a reply and load its first byte
                when TXP_IDLE =>
                    tx_active <= '0';
                    tx_bptr   <= resp_start;
                    if tx_start = '1' then
                        t_subc    <= NFCxTIM(NFCSUBCDIV_MSB downto NFCSUBCDIV_LSB);
                        tx_bidx   <= 0;
                        tx_half   <= 0;
                        tx_tick   <= (others => '0');
                        subc_cnt  <= (others => '0');
                        subc_lvl  <= '0';
                        tx_active <= '1';
                        txph      <= TXP_SOF;
                        if resp_split = '1' then
                            tx_sh  <= '0' & shr8(src_byte, resp_splitb);
                            tx_grp <= 8 - resp_splitb;
                        else
                            tx_sh  <= with_parity(src_byte);
                            tx_grp <= 9;
                        end if;
                        tx_bptr <= resp_start + 1;
                        tx_fph  <= TF_BYTES;
                    end if;

                -- Make the subcarrier and step through the bits
                when TXP_SOF | TXP_DATA | TXP_EOF =>
                    if unsigned(subc_cnt) = unsigned(t_subc) - 1 then
                        subc_cnt <= (others => '0');
                        subc_lvl <= not subc_lvl;
                    else
                        subc_cnt <= std_logic_vector(unsigned(subc_cnt) + 1);
                    end if;
                    if unsigned(tx_tick) = unsigned(t_etu_half) - 1 then
                        tx_tick  <= (others => '0');
                        subc_cnt <= (others => '0');
                        subc_lvl <= '0';
                        tx_half  <= 1 - tx_half;
                        if tx_half = 1 then
                            case txph is
                                when TXP_SOF =>
                                    if tx_nbits = 0 then
                                        txph <= TXP_EOF;
                                    else
                                        tx_bidx <= 0;
                                        txph    <= TXP_DATA;
                                    end if;
                                when TXP_DATA =>
                                    if tx_bidx = tx_nbits - 1 then
                                        txph <= TXP_EOF;
                                    else
                                        tx_bidx <= tx_bidx + 1;
                                        if tx_grp > 1 then
                                            tx_sh  <= '0' & tx_sh(8 downto 1);
                                            tx_grp <= tx_grp - 1;
                                        else
                                            tx_grp <= 9;
                                            if tx_fph = TF_BYTES and tx_bptr < resp_len then
                                                tx_sh   <= with_parity(src_byte);
                                                tx_bptr <= tx_bptr + 1;
                                            elsif tx_fph = TF_BYTES then
                                                tx_sh  <= with_parity(crc_cmp(7 downto 0));
                                                tx_fph <= TF_CRCHI;
                                            else
                                                tx_sh  <= with_parity(crc_cmp(15 downto 8));
                                                tx_fph <= TF_DONE;
                                            end if;
                                        end if;
                                    end if;
                                when others =>
                                    txph <= TXP_DONE;
                            end case;
                        end if;
                    else
                        tx_tick <= std_logic_vector(unsigned(tx_tick) + 1);
                    end if;

                -- Report the end of the frame
                when TXP_DONE =>
                    tx_active <= '0';
                    tx_done   <= '1';
                    txph      <= TXP_IDLE;
            end case;
            if field_r2 = '0' then
                txph      <= TXP_IDLE;
                tx_active <= '0';
            end if;
        end if;
    end process;

    -- Subcarrier in the first half of a one or the second half of a zero
    tx_modnow <= '1' when (txph = TXP_SOF  and tx_half = 0) or
                          (txph = TXP_DATA and tx_half = 0 and tx_sh(0) = '1') or
                          (txph = TXP_DATA and tx_half = 1 and tx_sh(0) = '0') else '0';
    rf_txmod <= subc_lvl when tx_modnow = '1' else '0';
    rf_tx_en <= '1' when txph = TXP_SOF or txph = TXP_DATA or txph = TXP_EOF else '0';

    -- === Protocol ===
    -- Holds the settings from the start of each frame
    cfg_latch: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            t_uid      <= (others => '0');
            t_atqa     <= x"0044";
            t_sak      <= x"00";
            t_fdt      <= x"04D4";
            t_autoread <= '1';
        elsif rising_edge(rf_clk) then
            if rx_soc = '1' then
                t_uid      <= NFCxUID;
                t_atqa     <= NFCxCFG(NFCATQA_MSB downto NFCATQA_LSB);
                t_sak      <= NFCxCFG(NFCSAK_MSB downto NFCSAK_LSB);
                t_fdt      <= NFCxTIM(NFCFDT_MSB downto NFCFDT_LSB);
                t_autoread <= autoread_bit;
            end if;
        end if;
    end process;

    -- The UID bits a reader already knows, as claimed by the frame's NVB byte.
    anticoll: process(
        rxbuf_mem,
        rx_nbytes,
        rx_win,
        t_uid)
        variable nvb     : std_logic_vector(7 downto 0);
        variable tailref : std_logic_vector(7 downto 0);
        variable bytecnt : natural;
        variable nvbits  : natural;
        variable nfull   : natural range 0 to 4;
        variable rbits   : natural range 0 to 7;
    begin
        nvb     := rxbuf_mem(1);
        bytecnt := slv2uint(nvb(7 downto 4));
        nvbits  := 0;
        if bytecnt >= 2 then
            nvbits := (bytecnt - 2) * 8 + slv2uint(nvb(3 downto 0));
        end if;
        if nvbits > 32 then
            nvbits := 32;
        end if;
        nfull := nvbits / 8;
        rbits := nvbits mod 8;

        ac_match <= bool2sl(rx_nbytes = bytecnt);
        for b in 0 to 3 loop
            if b < nfull and rxbuf_mem(2 + b) /= t_uid(8*b + 7 downto 8*b) then
                ac_match <= '0';
            end if;
        end loop;
        case nfull is
            when 0      => tailref := t_uid(7 downto 0);
            when 1      => tailref := t_uid(15 downto 8);
            when 2      => tailref := t_uid(23 downto 16);
            when others => tailref := t_uid(31 downto 24);
        end case;
        for j in 0 to 6 loop
            if j < rbits and rx_win(j) /= tailref(j) then
                ac_match <= '0';
            end if;
        end loop;
        ac_nfull <= nfull;
        ac_rbits <= rbits;
    end process;

    -- Select command with the full tag identity
    sel_match <= bool2sl(rxbuf_mem(2) = t_uid(7 downto 0) and rxbuf_mem(3) = t_uid(15 downto 8)
                         and rxbuf_mem(4) = t_uid(23 downto 16) and rxbuf_mem(5) = t_uid(31 downto 24)
                         and rxbuf_mem(6) = bcc_s and rx_nbytes = 9);

    -- What the received frame asks for; registered in ACT_DECIDE.
    decide: process(
        iso_state,
        halt_pulse,
        is_short,
        shortval,
        rx_parok,
        rx_crcok,
        rx_cmd,
        rx_nbytes,
        rxbuf_mem,
        sel_match,
        ac_match,
        ac_nfull,
        ac_rbits,
        t_autoread)
    begin
        dec <= DEC_NONE;
        dec.state <= iso_state;
        if halt_pulse = '1' and iso_state = ISO_HALT then
            dec.state <= ISO_IDLE;
        end if;

        -- Short frame
        if is_short = '1' then
            -- REQA, or WUPA which also wakes a halted tag
            if ((shortval = "0100110" or shortval = "1010010") and (iso_state = ISO_IDLE or iso_state = ISO_READY))
               or (shortval = "1010010" and iso_state = ISO_HALT) then
                dec.reply <= '1';
                dec.src   <= RS_ATQA;
                dec.len   <= 2;
                dec.state <= ISO_READY;
            end if;
        elsif rx_parok = '1' then
            if iso_state = ISO_READY and rx_cmd = x"93" and rx_nbytes >= 2 then
                if rxbuf_mem(1) /= x"70" then
                    if ac_match = '1' then
                        dec.reply  <= '1';
                        dec.src    <= RS_UID;
                        dec.len    <= 5;
                        dec.start  <= ac_nfull;
                        dec.split  <= bool2sl(ac_rbits /= 0);
                        dec.splitb <= ac_rbits;
                    end if;
                elsif rx_crcok = '0' then
                    dec.crcerr <= '1';
                elsif sel_match = '1' then
                    dec.reply  <= '1';
                    dec.src    <= RS_SAK;
                    dec.len    <= 1;
                    dec.appcrc <= '1';
                    dec.state  <= ISO_ACTIVE;
                end if;
            elsif iso_state = ISO_ACTIVE and (rx_cmd = x"30" or rx_cmd = x"50") then
                if rx_crcok = '0' then
                    dec.crcerr <= '1';
                elsif rx_cmd = x"30" and t_autoread = '1' then
                    dec.reply  <= '1';
                    dec.src    <= RS_PAY;
                    dec.len    <= 16;
                    dec.appcrc <= '1';
                elsif rx_cmd = x"50" and rxbuf_mem(1) = x"00" then
                    dec.state <= ISO_HALT;
                end if;
            end if;
        end if;
    end process;

    -- Reply permission, end of the frame delay and dropped replies
    respond    <= dec.reply and listen_r2;
    fdt_done   <= bool2sl(field_r2 = '1' and act = ACT_FDT and unsigned(fdt_cnt) = 0 and pay_wait = 0
                          and pay_busy = '0');
    reply_drop <= pay_copy and pay_dirty;

    -- Moves from a received frame to its reply and the next tag state
    bfsm: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            iso_state  <= POWER_OFF;
            next_state <= POWER_OFF;
            act        <= ACT_LISTEN;
            do_respond <= '0';
            tx_start   <= '0';
            fdt_cnt    <= (others => '0');
        elsif rising_edge(rf_clk) then
            tx_start <= '0';
            if field_r2 = '0' then
                iso_state <= POWER_OFF;
                act       <= ACT_LISTEN;
            else
                if iso_state = POWER_OFF or (halt_pulse = '1' and iso_state = ISO_HALT) then
                    iso_state <= ISO_IDLE;
                end if;

                case act is
                    -- Wait for a frame and let the decision settle
                    when ACT_LISTEN =>
                        if rx_eoc = '1' then
                            act <= ACT_PARSE;
                        end if;

                    when ACT_PARSE =>
                        act <= ACT_DECIDE;

                    -- Reply after the frame delay, or just change state
                    when ACT_DECIDE =>
                        do_respond <= respond;
                        next_state <= dec.state;
                        if respond = '1' then
                            act     <= ACT_FDT;
                            fdt_cnt <= '0' & t_fdt;
                            if last_rx_bit = '1' then
                                fdt_cnt <= std_logic_vector(resize(unsigned(t_fdt), 17) + unsigned(t_etu_half));
                            end if;
                        else
                            act       <= ACT_LISTEN;
                            iso_state <= dec.state;
                        end if;

                    -- Wait out the frame delay
                    when ACT_FDT =>
                        if unsigned(fdt_cnt) /= 0 then
                            fdt_cnt <= std_logic_vector(unsigned(fdt_cnt) - 1);
                        end if;
                        if fdt_done = '1' then
                            act <= ACT_COMPOSE;
                            if reply_drop = '1' then
                                act        <= ACT_LISTEN;
                                do_respond <= '0';
                                iso_state  <= next_state;
                            end if;
                        end if;

                    -- Compose and send the reply
                    when ACT_COMPOSE =>
                        if cmp_ph = CMP_FIN then
                            act <= ACT_TX;
                        end if;

                    when ACT_TX =>
                        tx_start <= '1';
                        act      <= ACT_TXWAIT;

                    when ACT_TXWAIT =>
                        if tx_done = '1' then
                            iso_state <= next_state;
                            act       <= ACT_LISTEN;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- Holds the reply that was decided
    resp_regs: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            resp_src    <= RS_ATQA;
            resp_len    <= 0;
            resp_start  <= 0;
            resp_split  <= '0';
            resp_splitb <= 0;
            resp_appcrc <= '0';
        elsif rising_edge(rf_clk) then
            if field_r2 = '1' and act = ACT_DECIDE then
                if dec.reply = '1' then
                    resp_src <= dec.src;
                    resp_len <= dec.len;
                end if;
                resp_start  <= dec.start;
                resp_split  <= dec.split;
                resp_splitb <= dec.splitb;
                resp_appcrc <= dec.appcrc;
            end if;
        end if;
    end process;

    -- The event levels hold until the next frame starts, so clk sees each one as a single edge.
    rf_events: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            rf_rxframe_lvl <= '0';
            rf_txdone_lvl  <= '0';
            rf_crcerr_lvl  <= '0';
            rf_parerr_lvl  <= '0';
            rx_frame_count <= (others => '0');
            tx_frame_count <= (others => '0');
            rx_pub_ev      <= '0';
            dbg_ev         <= '0';
        elsif rising_edge(rf_clk) then
            rx_pub_ev <= '0';
            dbg_ev    <= '0';
            if rx_soc = '1' then
                rf_rxframe_lvl <= '0';
                rf_txdone_lvl  <= '0';
                rf_crcerr_lvl  <= '0';
                rf_parerr_lvl  <= '0';
            end if;
            if field_r2 = '1' then
                if act = ACT_PARSE then
                    rf_rxframe_lvl <= '1';
                    rx_frame_count <= std_logic_vector(unsigned(rx_frame_count) + 1);
                    rx_pub_ev      <= '1';
                    dbg_ev         <= '1';
                    if is_short = '0' and rx_parok = '0' then
                        rf_parerr_lvl <= '1';
                    end if;
                end if;
                if act = ACT_DECIDE and dec.crcerr = '1' then
                    rf_crcerr_lvl <= '1';
                end if;
                if act = ACT_TXWAIT and tx_done = '1' then
                    rf_txdone_lvl  <= '1';
                    tx_frame_count <= std_logic_vector(unsigned(tx_frame_count) + 1);
                    dbg_ev         <= '1';
                end if;
            end if;
        end if;
    end process;

    -- Copies the addressed payload block under the frame delay. A firmware write to the window from the start of the
    -- copy until pay_wait has run out marks it dirty, and the reply is dropped.
    pay_stage: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            pay_copy  <= '0';
            pay_mark  <= '0';
            pay_dirty <= '0';
            pay_busy  <= '0';
            pay_wait  <= 0;
            pay_ptr   <= 0;
            pay_wi    <= 0;
            paybuf    <= (others => (others => '0'));
        elsif rising_edge(rf_clk) then
            if field_r2 = '1' then
                if pay_copy = '1' then
                    if pay_wr_s2(0) /= pay_mark then
                        pay_dirty <= '1';
                    end if;
                    pay_mark <= pay_wr_s2(0);
                end if;

                case act is
                    when ACT_PARSE =>
                        pay_busy <= '0';

                    when ACT_DECIDE =>
                        pay_copy <= '0';
                        if dec.reply = '1' and dec.src = RS_PAY then
                            pay_copy  <= '1';
                            pay_mark  <= pay_wr_s2(0);
                            pay_dirty <= '0';
                            pay_busy  <= '1';
                            pay_wait  <= 4;
                            pay_ptr   <= slv2uint(rxbuf_mem(1)(3 downto 0)) * 4;
                            pay_wi    <= 0;
                        end if;

                    when ACT_FDT =>
                        if pay_busy = '1' then
                            paybuf(pay_wi) <= payload_mem(pay_ptr);
                            pay_ptr        <= (pay_ptr + 1) mod 64;
                            if pay_wi = 15 then
                                pay_busy <= '0';
                            else
                                pay_wi <= pay_wi + 1;
                            end if;
                        elsif pay_wait /= 0 then
                            pay_wait <= pay_wait - 1;
                        end if;
                        if fdt_done = '1' and reply_drop = '1' then
                            pay_copy <= '0';
                        end if;

                    when others =>
                        null;
                end case;
            end if;
        end if;
    end process;

    -- Counts the reply's bits and folds its CRC, one byte per cycle on purpose: composing in parallel costs an order of
    -- magnitude more area.
    compose: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            cmp_ph   <= CMP_BYTES;
            cmp_k    <= 0;
            cmp_wr   <= 0;
            crc_cmp  <= (others => '0');
            tx_nbits <= 0;
        elsif rising_edge(rf_clk) then
            if fdt_done = '1' and reply_drop = '0' then
                cmp_ph  <= CMP_BYTES;
                cmp_k   <= resp_start;
                cmp_wr  <= 0;
                crc_cmp <= x"6363";
            elsif field_r2 = '1' and act = ACT_COMPOSE then
                case cmp_ph is
                    when CMP_BYTES =>
                        if cmp_k < resp_len then
                            cmp_k <= cmp_k + 1;
                            if cmp_k = resp_start and resp_split = '1' then
                                cmp_wr <= cmp_wr + (8 - resp_splitb);
                            else
                                cmp_wr <= cmp_wr + 9;
                            end if;
                            if resp_appcrc = '1' then
                                crc_cmp <= crc_a_byte(crc_cmp, src_byte);
                            end if;
                        elsif resp_appcrc = '1' then
                            cmp_ph <= CMP_CRCLO;
                        else
                            cmp_ph <= CMP_FIN;
                        end if;
                    when CMP_CRCLO =>
                        cmp_wr <= cmp_wr + 9;
                        cmp_ph <= CMP_CRCHI;
                    when CMP_CRCHI =>
                        cmp_wr <= cmp_wr + 9;
                        cmp_ph <= CMP_FIN;
                    when CMP_FIN =>
                        tx_nbits <= cmp_wr;
                end case;
            end if;
        end if;
    end process;

end behavioral;
