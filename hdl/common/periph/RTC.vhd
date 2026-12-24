-- VestaRV: real-time clock
-- 32.768 kHz wall clock with a one-shot alarm and a periodic tick on one IRQ. EnMemPeriph and WEn are active-low.
-- Counters run on lfxt_in, flags on the free-running clk, registers on the gated ClkMem; domains exchange toggles and
-- held levels.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rtc_regs_pkg.all;

entity RTC is
    port (
        -- Clocks, reset and interrupt
        clk         : in  std_logic;
        resetn      : in  std_logic;
        lfxt_in     : in  std_logic;
        irq_rtc     : out std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Event fabric
        evt_alarm   : out std_logic;
        evt_tick    : out std_logic
    );
end RTC;

architecture behavioral of RTC is

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal wen_eff : std_logic_vector(3 downto 0);
    signal cr      : std_logic_vector(31 downto 0);
    signal sec_rd  : std_logic_vector(31 downto 0);
    signal sub_rd  : std_logic_vector(31 downto 0);
    signal sr_rd   : std_logic_vector(31 downto 0);

    -- Staged settings and request toggles
    signal stage_sub    : unsigned(14 downto 0);
    signal stage_per    : unsigned(15 downto 0);
    signal commit_mask  : std_logic_vector(2 downto 0);
    signal wr_req_tgl   : std_logic;
    signal clr_alm_tgl  : std_logic;
    signal clr_tick_tgl : std_logic;

    -- Synchronizers into clk
    signal cap_sync_d   : std_logic_vector(0 downto 0);
    signal cap_sync_q   : std_logic_vector(0 downto 0);
    signal wrack_sync_d : std_logic_vector(0 downto 0);
    signal wrack_sync_q : std_logic_vector(0 downto 0);
    signal evt_sync_d   : std_logic_vector(3 downto 0);
    signal evt_sync_q   : std_logic_vector(3 downto 0);
    signal wrack_c2     : std_logic;
    signal almt_c2      : std_logic;
    signal tickt_c2     : std_logic;
    signal clra_c2      : std_logic;
    signal clrt_c2      : std_logic;

    -- Edge detection
    signal cap_prev   : std_logic;
    signal almt_prev  : std_logic;
    signal tickt_prev : std_logic;
    signal clra_prev  : std_logic;
    signal clrt_prev  : std_logic;

    -- Time snapshot and status flags
    signal snap_sync  : std_logic_vector(46 downto 0);
    signal sync_busy  : std_logic;
    signal almf_flag  : std_logic;
    signal tickf_flag : std_logic;

    -- Synchronizers into lfxt_in
    signal rst_sync_d    : std_logic_vector(0 downto 0);
    signal rst_sync_q    : std_logic_vector(0 downto 0);
    signal en_sync_d     : std_logic_vector(2 downto 0);
    signal en_sync_q     : std_logic_vector(2 downto 0);
    signal wrreq_sync_d  : std_logic_vector(0 downto 0);
    signal wrreq_sync_q  : std_logic_vector(0 downto 0);
    signal rtc_lfxt_rstn : std_logic;
    signal rtcen_sync    : std_logic;
    signal almen_sync    : std_logic;
    signal ticken_sync   : std_logic;

    -- Write handshake
    signal wrreq_prev : std_logic;
    signal wr_apply   : std_logic;
    signal wr_ack_tgl : std_logic;

    -- Wall clock
    signal sec_cnt   : unsigned(31 downto 0);
    signal alm_live  : unsigned(31 downto 0);
    signal sub_cnt   : unsigned(14 downto 0);
    signal snap_lfxt : std_logic_vector(46 downto 0);

    -- Alarm and tick
    signal per_live       : unsigned(15 downto 0);
    signal tick_cnt       : unsigned(15 downto 0);
    signal cap_tgl        : std_logic;
    signal alm_match_prev : std_logic;
    signal alm_tgl        : std_logic;
    signal tick_tgl       : std_logic;

begin

    -- === Registers and outputs ===
    -- Register fields
    cr        <= regs_q(SLOT_CR);
    stage_sub <= unsigned(regs_q(SLOT_SUB)(RTCSUB_MSB downto RTCSUB_LSB));
    stage_per <= unsigned(regs_q(SLOT_PER)(RTCPER_MSB downto RTCPER_LSB));

    -- Write still crossing to the low-frequency domain
    sync_busy <= '1' when wr_req_tgl /= wrack_c2 else '0';

    -- Combined interrupt
    irq_rtc <= (almf_flag and cr(RTCALMIE_LSB)) or (tickf_flag and cr(RTCTICKIE_LSB));

    -- Time and status for register reads
    sec_rd <= snap_sync(snap_sync'high downto RTCSUB_MSB + 1);
    sub_rd <= (31 downto RTCSUB_MSB + 1 => '0') & snap_sync(RTCSUB_MSB downto 0);
    sr_rd  <= (31 downto RTCTICKF_MSB + 1 => '0') & tickf_flag & almf_flag & sync_busy;

    hw_rd_s <= (
        SLOT_SEC => sec_rd,
        SLOT_SUB => sub_rd,
        SLOT_SR  => sr_rd,
        others   => (others => '0')
    );

    -- Ignores writes that leave out the low byte
    wen_eff <= WEn when WEn(0) = '0' else "1111";

    -- Register file
    u_regs: entity work.periph_regs
        generic map (
            NWORDS => NWORDS,
            RSTVAL => RSTVAL,
            IMPL   => IMPL,
            W1C    => W1C,
            WOSET  => WOSET,
            WOT    => WOT,
            PULSE  => PULSE,
            RCLR   => RCLR,
            HWOWN  => HWOWN,
            RDTHRU => "0110000",
            WIDEWR => "0111100"
        )
        port map (
            ClkMem      => ClkMem,
            resetn      => resetn,
            EnMemPeriph => EnMemPeriph,
            WEn         => wen_eff,
            MABPart     => MABPart,
            wdata       => wdata,
            rdata_out   => rdata_out,
            regs        => regs_q,
            hw_rd       => hw_rd_s,
            acc_hit     => acc_s
        );

    -- === Bus-side requests ===
    -- A SUB write only stages; the following SEC write commits the pair.
    req_proc: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            commit_mask  <= (others => '0');
            wr_req_tgl   <= '0';
            clr_alm_tgl  <= '0';
            clr_tick_tgl <= '0';
        elsif rising_edge(ClkMem) then
            if WEn(0) = '0' then
                if acc_s(SLOT_SEC) = '1' then
                    commit_mask <= "001";
                    wr_req_tgl  <= not wr_req_tgl;
                elsif acc_s(SLOT_ALM) = '1' then
                    commit_mask <= "010";
                    wr_req_tgl  <= not wr_req_tgl;
                elsif acc_s(SLOT_PER) = '1' then
                    commit_mask <= "100";
                    wr_req_tgl  <= not wr_req_tgl;
                elsif acc_s(SLOT_SR) = '1' then
                    if wdata(RTCALMF_LSB)  = '1' then clr_alm_tgl  <= not clr_alm_tgl;  end if;
                    if wdata(RTCTICKF_LSB) = '1' then clr_tick_tgl <= not clr_tick_tgl; end if;
                end if;
            end if;
        end if;
    end process;

    -- === Synchronizers into clk ===
    -- New time snapshot
    cap_sync_d(0) <= cap_tgl;
    u_sync_cap_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => cap_sync_d,
            q      => cap_sync_q
        );

    -- Write acknowledge
    wrack_sync_d(0) <= wr_ack_tgl;
    u_sync_wr_ack_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => wrack_sync_d,
            q      => wrack_sync_q
        );
    wrack_c2 <= wrack_sync_q(0);

    -- Alarm, tick and flag-clear toggles
    evt_sync_d <= alm_tgl & tick_tgl & clr_alm_tgl & clr_tick_tgl;
    u_sync_evt_tgl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => evt_sync_d,
            q      => evt_sync_q
        );
    almt_c2  <= evt_sync_q(3);
    tickt_c2 <= evt_sync_q(2);
    clra_c2  <= evt_sync_q(1);
    clrt_c2  <= evt_sync_q(0);

    -- === Snapshot and flags ===
    -- Set wins over a coincident clear on both flags.
    clk_cdc: process(resetn, clk)
    begin
        if resetn = '0' then
            cap_prev   <= '0';
            snap_sync  <= (others => '0');
            almt_prev  <= '0';
            tickt_prev <= '0';
            clra_prev  <= '0';
            clrt_prev  <= '0';
            almf_flag  <= '0';
            tickf_flag <= '0';
        elsif rising_edge(clk) then
            cap_prev   <= cap_sync_q(0);
            almt_prev  <= almt_c2;
            tickt_prev <= tickt_c2;
            clra_prev  <= clra_c2;
            clrt_prev  <= clrt_c2;

            -- Takes a new time snapshot
            if cap_sync_q(0) /= cap_prev then
                snap_sync <= snap_lfxt;
            end if;

            -- Alarm flag
            if almt_c2 /= almt_prev then
                almf_flag <= '1';
            elsif clra_c2 /= clra_prev then
                almf_flag <= '0';
            end if;

            -- Tick flag
            if tickt_c2 /= tickt_prev then
                tickf_flag <= '1';
            elsif clrt_c2 /= clrt_prev then
                tickf_flag <= '0';
            end if;
        end if;
    end process;

    -- Event outputs
    evt_alarm <= '1' when almt_c2 /= almt_prev else '0';
    evt_tick  <= '1' when tickt_c2 /= tickt_prev else '0';

    -- === Synchronizers into lfxt_in ===
    -- Reset released on the low-frequency clock
    rst_sync_d(0) <= '1';
    u_sync_rtc_lfxt_rstn : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => lfxt_in,
            areset => resetn,
            d      => rst_sync_d,
            q      => rst_sync_q
        );
    rtc_lfxt_rstn <= rst_sync_q(0);

    -- Enable bits
    en_sync_d <= cr(RTCEN_LSB) & cr(RTCALMEN_LSB) & cr(RTCTICKEN_LSB);
    u_sync_en_cr : entity work.sync
        generic map (
            WIDTH => 3,
            DEPTH => 2
        )
        port map (
            clk    => lfxt_in,
            areset => rtc_lfxt_rstn,
            d      => en_sync_d,
            q      => en_sync_q
        );
    rtcen_sync  <= en_sync_q(2);
    almen_sync  <= en_sync_q(1);
    ticken_sync <= en_sync_q(0);

    -- Write request
    wrreq_sync_d(0) <= wr_req_tgl;
    u_sync_wr_req_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => lfxt_in,
            areset => rtc_lfxt_rstn,
            d      => wrreq_sync_d,
            q      => wrreq_sync_q
        );
    wr_apply <= '1' when wrreq_sync_q(0) /= wrreq_prev else '0';

    -- === Low-frequency domain ===
    -- Acknowledges each write request
    wrsync: process(rtc_lfxt_rstn, lfxt_in)
    begin
        if rtc_lfxt_rstn = '0' then
            wrreq_prev <= '0';
            wr_ack_tgl <= '0';
        elsif rising_edge(lfxt_in) then
            wrreq_prev <= wrreq_sync_q(0);
            if wr_apply = '1' then
                wr_ack_tgl <= not wr_ack_tgl;
            end if;
        end if;
    end process;

    -- Counts seconds and subseconds, and loads a new time
    wallclock: process(rtc_lfxt_rstn, lfxt_in)
        variable nsec : unsigned(31 downto 0);
        variable nsub : unsigned(14 downto 0);
    begin
        if rtc_lfxt_rstn = '0' then
            sec_cnt   <= (others => '0');
            sub_cnt   <= (others => '0');
            snap_lfxt <= (others => '0');
            cap_tgl   <= '0';
        elsif rising_edge(lfxt_in) then
            nsec := sec_cnt;
            nsub := sub_cnt;
            if wr_apply = '1' and commit_mask(0) = '1' then
                nsec := unsigned(regs_q(SLOT_SEC));
                nsub := stage_sub;
            elsif rtcen_sync = '1' then
                if sub_cnt = "111111111111111" then
                    nsec := sec_cnt + 1;
                end if;
                nsub := sub_cnt + 1;
            end if;
            sec_cnt   <= nsec;
            sub_cnt   <= nsub;
            -- The snapshot and its toggle must be written on the same edge.
            snap_lfxt <= std_logic_vector(nsec & nsub);
            cap_tgl   <= not cap_tgl;
        end if;
    end process;

    -- Compares the seconds with the alarm time
    alarm: process(rtc_lfxt_rstn, lfxt_in)
        variable match_v : std_logic;
    begin
        if rtc_lfxt_rstn = '0' then
            alm_live       <= (others => '0');
            alm_match_prev <= '0';
            alm_tgl        <= '0';
        elsif rising_edge(lfxt_in) then
            if wr_apply = '1' and commit_mask(1) = '1' then
                alm_live <= unsigned(regs_q(SLOT_ALM));
            end if;
            if sec_cnt = alm_live then
                match_v := '1';
            else
                match_v := '0';
            end if;
            if match_v = '1' and alm_match_prev = '0' and almen_sync = '1' then
                alm_tgl <= not alm_tgl;
            end if;
            alm_match_prev <= match_v;
        end if;
    end process;

    -- Periodic tick
    tick: process(rtc_lfxt_rstn, lfxt_in)
    begin
        if rtc_lfxt_rstn = '0' then
            per_live <= (others => '0');
            tick_cnt <= (others => '0');
            tick_tgl <= '0';
        elsif rising_edge(lfxt_in) then
            if wr_apply = '1' and commit_mask(2) = '1' then
                per_live <= stage_per;
                tick_cnt <= stage_per;
            elsif ticken_sync = '0' then
                tick_cnt <= per_live;
            elsif tick_cnt = 0 then
                tick_cnt <= per_live;
                tick_tgl <= not tick_tgl;
            else
                tick_cnt <= tick_cnt - 1;
            end if;
        end if;
    end process;

end behavioral;
