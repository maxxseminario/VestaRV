-- VestaRV: registers of the NFC controller
-- Holds everything on the two bus-side clocks: ClkMem (registers and payload window) and clk (flags, events and the
-- field detector). The RF side is joined by levels, toggles and handshakes. EnMemPeriph and WEn are active-low.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.nfc_regs_pkg.all;
use work.nfc_pkg.all;

entity nfc_regs_block is
    port (
        -- Clocks and reset
        clk            : in  std_logic;
        rf_clk         : in  std_logic;
        resetn         : in  std_logic;

        -- Interrupts
        irq_field      : out std_logic;
        irq_rxf        : out std_logic;
        irq_txdone     : out std_logic;
        irq_crcerr     : out std_logic;

        -- Register bus
        ClkMem         : in  std_logic;
        EnMemPeriph    : in  std_logic;
        WEn            : in  std_logic_vector(3 downto 0);
        MABPart        : in  std_logic_vector(7 downto 2);
        wdata          : in  std_logic_vector(31 downto 0);
        rdata_out      : out std_logic_vector(31 downto 0);

        -- Event fabric
        evt_field      : out std_logic;
        evt_rxframe    : out std_logic;

        -- Field detector and front-end enable
        field_detect   : in  std_logic;
        afe_en         : out std_logic;
        field_live     : out std_logic;

        -- Control bits, and requests as toggles
        nfcen          : out std_logic;
        listen_bit     : out std_logic;
        autoread_bit   : out std_logic;
        halt_req_tgl   : out std_logic;
        pay_wr_tgl     : out std_logic;

        -- Tag identity and timing
        cfg_uid        : out std_logic_vector(31 downto 0);
        cfg_atqa       : out std_logic_vector(15 downto 0);
        cfg_sak        : out std_logic_vector(7 downto 0);
        cfg_fdt        : out std_logic_vector(15 downto 0);
        cfg_etu        : out std_logic_vector(7 downto 0);
        cfg_subcdiv    : out std_logic_vector(7 downto 0);

        -- Payload byte for the reply
        pay_ptr        : in  natural range 0 to 63;
        pay_byte       : out std_logic_vector(7 downto 0);

        -- Status from the RF clock
        rf_evt_lvl     : in  std_logic_vector(3 downto 0);
        rf_busy        : in  std_logic;
        rf_halted      : in  std_logic;
        rf_state       : in  std_logic_vector(3 downto 0);

        -- Received frame, taken when its toggle changes
        rx_pub_tgl     : in  std_logic;
        rxbuf_mem      : in  nfc_bytes_t(0 to 8);
        rx_cmd         : in  std_logic_vector(7 downto 0);
        rx_len         : in  std_logic_vector(7 downto 0);
        rx_crcok       : in  std_logic;
        rx_parok       : in  std_logic;

        -- Frame counts, taken when their toggle changes
        dbg_tgl        : in  std_logic;
        rx_frame_count : in  std_logic_vector(15 downto 0);
        tx_frame_count : in  std_logic_vector(15 downto 0)
    );
end entity nfc_regs_block;

architecture rtl of nfc_regs_block is

    -- === Signal declarations ===
    -- Register file
    signal regs_q     : reg_arr_t;
    signal hw_rd_s    : reg_arr_t;
    signal hw_we_s    : reg_arr_t;
    signal hw_wdata_s : reg_arr_t;
    signal acc_s      : std_logic_vector(0 to NWORDS-1);
    signal idx_inc    : std_logic;
    signal idx_next   : std_logic_vector(5 downto 0);

    -- Interrupt enables and window index
    signal fieldie  : std_logic;
    signal rxfie    : std_logic;
    signal txie     : std_logic;
    signal crcie    : std_logic;
    signal idx_ainc : std_logic;
    signal idx_sel  : std_logic;
    signal idx      : natural range 0 to 63;

    -- Status flags and levels
    signal sr_evt     : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal sr_clr     : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal sr_flags   : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal evt_prev   : std_logic_vector(NFCPARERRF_LSB downto NFCFIELDF_LSB);
    signal sr_level_d : std_logic_vector(2 downto 0);
    signal sr_level_q : std_logic_vector(2 downto 0);
    signal NFCxSR_rd  : std_logic_vector(NFCSTATE_MSB downto NFCBUSY_LSB);
    signal state_m2   : std_logic_vector(3 downto 0);

    -- Payload window and data register
    signal payload_mem : nfc_bytes_t(0 to 63);
    signal data_rd     : std_logic_vector(7 downto 0);

    -- Received frame and counts in the register clock
    signal rxbuf_sh    : nfc_bytes_t(0 to 8);
    signal rxst_mem    : std_logic_vector(17 downto 0);
    signal dbg_mem     : std_logic_vector(31 downto 0);
    signal pub_tgl_d   : std_logic_vector(1 downto 0);
    signal pub_tgl_q   : std_logic_vector(1 downto 0);
    signal rx_pub_prev : std_logic;
    signal dbg_prev    : std_logic;

    -- RF status in the free-running clock
    signal field_s2      : std_logic_vector(0 downto 0);
    signal evt_lvl_q     : std_logic_vector(3 downto 0);
    signal stat_lvl_d    : std_logic_vector(1 downto 0);
    signal stat_lvl_q    : std_logic_vector(1 downto 0);
    signal busy_s2       : std_logic;
    signal halted_s2     : std_logic;
    signal state_s2      : std_logic_vector(3 downto 0);
    signal evt_field_tgl : std_logic;
    signal evt_rxf_tgl   : std_logic;

begin

    -- === Register fields and interrupts ===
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
    cfg_uid     <= regs_q(SLOT_UID)(NFCUID_MSB downto NFCUID_LSB);
    cfg_atqa    <= regs_q(SLOT_CFG)(NFCATQA_MSB downto NFCATQA_LSB);
    cfg_sak     <= regs_q(SLOT_CFG)(NFCSAK_MSB downto NFCSAK_LSB);
    cfg_fdt     <= regs_q(SLOT_TIM)(NFCFDT_MSB downto NFCFDT_LSB);
    cfg_etu     <= regs_q(SLOT_TIM)(NFCETU_MSB downto NFCETU_LSB);
    cfg_subcdiv <= regs_q(SLOT_TIM)(NFCSUBCDIV_MSB downto NFCSUBCDIV_LSB);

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

    -- === Field and RF status in the free-running clock ===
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
    u_sync_rf_evt_lvl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => rf_evt_lvl,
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

    -- Brings the tag state to the free-running clock
    u_state_clk: entity work.nfc_state_sync
        port map (
            resetn    => resetn,
            src_clk   => rf_clk,
            src_state => rf_state,
            dst_clk   => clk,
            dst_state => state_s2
        );

    -- === Status in the register clock ===
    -- Brings the status levels to the register clock
    sr_level_d <= halted_s2 & field_live & busy_s2;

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

    -- Brings the tag state to the register clock
    u_state_mem: entity work.nfc_state_sync
        port map (
            resetn    => resetn,
            src_clk   => clk,
            src_state => state_s2,
            dst_clk   => ClkMem,
            dst_state => state_m2
        );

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

    -- Payload byte for the reply
    pay_byte <= payload_mem(pay_ptr);

end architecture rtl;
