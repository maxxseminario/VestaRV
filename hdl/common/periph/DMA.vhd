-- VestaRV: DMA controller
-- NCH (1 to 4) single-shot word-copy channels, software or trigger paced, with a CRC16 ride-along.
-- EnMemPeriph and WEn are active-low.
-- The registers run on the gated ClkMem and the arbiter-master engine on clk; m_req must drop for one cycle between
-- transfers.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.dma_regs_pkg.all;

entity DMA is
    -- Number of channels and bus address width
    generic (
        NCH : natural := 4;
        AW  : natural := 15
    );
    port (
        -- Clock and reset
        clk         : in  std_logic;
        resetn      : in  std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Bus master
        m_req       : out std_logic;
        m_we        : out std_logic_vector(3 downto 0);
        m_addr      : out std_logic_vector(AW-1 downto 0);
        m_wdata     : out std_logic_vector(31 downto 0);
        m_gnt       : in  std_logic;
        m_done      : in  std_logic;
        m_rdata     : in  std_logic_vector(31 downto 0);

        -- Peripheral triggers
        trig_uart0_rc  : in std_logic := '0';
        trig_qspi0_rxf : in std_logic := '0';
        trig_nfc0_rxf  : in std_logic := '0';

        -- Interrupts
        irq_done    : out std_logic;
        irq_err     : out std_logic;

        -- Event fabric tasks, events and status
        task_go     : in  std_logic_vector(3 downto 0) := (others => '0');
        evt_done    : out std_logic_vector(3 downto 0);
        evt_err     : out std_logic;
        ch_busy     : out std_logic_vector(3 downto 0)
    );
end DMA;

architecture behavioral of DMA is

    -- === Types, constants and functions ===
    -- One entry per channel
    type slv32_arr is array(0 to 3) of std_logic_vector(31 downto 0);
    type slv17_arr is array(0 to 3) of std_logic_vector(16 downto 0);
    type slv8_arr  is array(0 to 3) of std_logic_vector(7 downto 0);
    subtype sl_arr is std_logic_vector(3 downto 0);

    -- unaligned, beyond 17 bits, or inside the tile-private memory window
    function bad_addr(a : std_logic_vector(31 downto 0)) return boolean is
    begin
        return a(1 downto 0) /= "00" or a(31 downto 17) /= "000000000000000" or a(16 downto 14) = "010";
    end function;

    -- Trigger choices of a channel
    constant TRG_NONE : std_logic_vector(3 downto 0) := "0000";
    constant TRG_UART : std_logic_vector(3 downto 0) := "0001";
    constant TRG_QSPI : std_logic_vector(3 downto 0) := "0010";
    constant TRG_NFC  : std_logic_vector(3 downto 0) := "0011";

    -- Picks the trigger that a channel waits for
    function trig_sel(
        trg  : std_logic_vector(3 downto 0);
        uart : std_logic;
        qspi : std_logic;
        nfc  : std_logic) return std_logic is
    begin
        case trg is
            when TRG_UART => return uart;
            when TRG_QSPI => return qspi;
            when TRG_NFC  => return nfc;
            when others   => return '0';
        end case;
    end function;

    -- Bus master states
    type t_dma_state is (
        M_IDLE,
        M_RD_REQ,
        M_RD_CAP,
        M_RD_GAP,
        M_WR_REQ,
        M_WR_CAP,
        M_WR_GAP,
        M_CLR
    );
    signal dstate : t_dma_state;

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal cr_hit  : std_logic;
    signal sr_hit  : std_logic;
    signal crc_hit : std_logic;
    signal cr_rd   : std_logic_vector(31 downto 0);
    signal sr_rd   : std_logic_vector(31 downto 0);
    signal crc_rd  : std_logic_vector(31 downto 0);

    -- Register fields and command toggles
    signal dmaen        : std_logic;
    signal doneie       : std_logic;
    signal errie        : std_logic;
    signal src_reg      : slv32_arr;
    signal dst_reg      : slv32_arr;
    signal len_reg      : slv32_arr;
    signal cfg_reg      : slv8_arr;
    signal crc_seed_reg : std_logic_vector(15 downto 0);
    signal go_tgl       : sl_arr;
    signal abort_tgl    : sl_arr;
    signal clr_done_tgl : sl_arr;
    signal clr_err_tgl  : sl_arr;
    signal crc_wr_tgl   : std_logic;

    -- Register word of each channel setting
    function wSrc(ch : natural) return natural is begin return DMAxC0SRC_WORD + 4 * ch; end function;
    function wDst(ch : natural) return natural is begin return DMAxC0DST_WORD + 4 * ch; end function;
    function wLen(ch : natural) return natural is begin return DMAxC0LEN_WORD + 4 * ch; end function;
    function wCfg(ch : natural) return natural is begin return DMAxC0CFG_WORD + 4 * ch; end function;

    -- Words read from the engine, or as zero, instead of from their register
    function dmaRdThru return std_logic_vector is
        variable r : std_logic_vector(0 to NWORDS-1) := (others => '0');
    begin
        r(DMAxCR_WORD)  := '1';
        r(DMAxCRC_WORD) := '1';
        for ch in 0 to 3 loop
            r(wLen(ch)) := '1';
            if ch >= NCH then
                r(wSrc(ch)) := '1';
                r(wDst(ch)) := '1';
                r(wCfg(ch)) := '1';
            end if;
        end loop;
        return r;
    end function;

    constant DMA_RDTHRU : std_logic_vector(0 to NWORDS-1) := dmaRdThru;

    -- Words written whole, whatever the byte enables
    constant DMA_WIDEWR : std_logic_vector(0 to NWORDS-1) := (others => '1');

    -- Control bits that can be read back
    constant CR_RD_MASK : word := (
        DMAERRIE_LSB  => '1',
        DMADONEIE_LSB => '1',
        DMAEN_LSB     => '1',
        others        => '0'
    );

    -- Commands and triggers across the clock domains
    signal busy_slv      : sl_arr;
    signal busy_sync_slv : sl_arr;
    signal go_slv        : sl_arr;
    signal go_sync_slv   : sl_arr;
    signal go_prev       : sl_arr;
    signal ab_slv        : sl_arr;
    signal ab_sync_slv   : sl_arr;
    signal ab_prev       : sl_arr;
    signal cd_slv        : sl_arr;
    signal cd_sync_slv   : sl_arr;
    signal cd_prev       : sl_arr;
    signal ce_slv        : sl_arr;
    signal ce_sync_slv   : sl_arr;
    signal ce_prev       : sl_arr;
    signal crcw_c2       : std_logic;
    signal crcw_prev     : std_logic;
    signal tu2           : std_logic;
    signal tu_prev       : std_logic;
    signal tq2           : std_logic;
    signal tq_prev       : std_logic;
    signal tn2           : std_logic;
    signal tn_prev       : std_logic;

    -- One-cycle pulses made from the toggles and triggers
    signal go_pulse       : sl_arr;
    signal abort_pulse    : sl_arr;
    signal clr_done_pulse : sl_arr;
    signal clr_err_pulse  : sl_arr;
    signal crc_wr_pulse   : std_logic;
    signal evt_uart       : std_logic;
    signal evt_qspi       : std_logic;
    signal evt_nfc        : std_logic;

    -- Working copy of each descriptor
    signal src_work : slv17_arr;
    signal dst_work : slv17_arr;
    signal len_work : slv32_arr;
    signal cfg_work : slv8_arr;

    -- Channel state and flags
    signal go_pending  : sl_arr;
    signal task_go_eff : sl_arr;
    signal busy        : sl_arr;
    signal pace_go     : sl_arr;
    signal abort_req   : sl_arr;
    signal done_flag   : sl_arr;
    signal err_flag    : sl_arr;
    signal evt_done_p  : sl_arr;
    signal evt_err_p   : std_logic;
    signal busy_any    : std_logic;
    signal in_clr      : std_logic;

    -- Launch, channel choice and end of a word
    signal go_req     : sl_arr;
    signal refuse     : sl_arr;
    signal start      : sl_arr;
    signal stop       : sl_arr;
    signal sel        : natural range 0 to 3;
    signal sel_addr   : std_logic_vector(14 downto 0);
    signal sel_valid  : std_logic;
    signal sel_guard  : std_logic;
    signal read_start : std_logic;
    signal read_deny  : std_logic;
    signal cur_trg    : std_logic_vector(3 downto 0);
    signal word_end   : std_logic;
    signal ack_end    : std_logic;
    signal need_ack   : std_logic;
    signal last_word  : std_logic;
    signal all_moved  : std_logic;
    signal finish     : std_logic;

    -- Channel and data of the current transfer
    signal cur_ch    : natural range 0 to 3;
    signal activech  : std_logic_vector(2 downto 0);
    signal data_hold : std_logic_vector(31 downto 0);

    -- Last channel picked in each priority class
    type ptr_arr is array(0 to 1) of natural range 0 to 3;
    signal rr_ptr : ptr_arr;

    -- Checksum
    signal crc_acc : std_logic_vector(15 downto 0);
    signal crc1    : std_logic_vector(15 downto 0);
    signal crc2    : std_logic_vector(15 downto 0);
    signal crc3    : std_logic_vector(15 downto 0);
    signal crc4    : std_logic_vector(15 downto 0);

    -- Registered bus master outputs
    signal m_req_r   : std_logic;
    signal m_we_r    : std_logic_vector(3 downto 0);
    signal m_addr_r  : std_logic_vector(14 downto 0);
    signal m_wdata_r : std_logic_vector(31 downto 0);
    constant M_ADDR_PAD : std_logic_vector(AW-1 downto 15) := (others => '0');

begin

    -- === Registers ===
    -- Register fields
    dmaen        <= regs_q(DMAxCR_WORD)(DMAEN_LSB);
    doneie       <= regs_q(DMAxCR_WORD)(DMADONEIE_LSB);
    errie        <= regs_q(DMAxCR_WORD)(DMAERRIE_LSB);
    crc_seed_reg <= regs_q(DMAxCRC_WORD)(DMACRC_MSB downto DMACRC_LSB);

    -- Descriptor of each channel
    chan_taps: for ch in 0 to 3 generate
        src_reg(ch) <= regs_q(wSrc(ch));
        dst_reg(ch) <= regs_q(wDst(ch));
        len_reg(ch) <= regs_q(wLen(ch));
        cfg_reg(ch) <= regs_q(wCfg(ch))(DMAC0CRCEN_MSB downto DMAC0SINC_LSB);
    end generate;

    -- Bus master outputs
    m_req   <= m_req_r;
    m_we    <= m_we_r;
    m_addr  <= M_ADDR_PAD & m_addr_r;
    m_wdata <= m_wdata_r;

    -- Busy status and interrupts
    busy_any <= or_reduct(busy or go_pending or task_go_eff);
    irq_done <= or_reduct(done_flag) and doneie;
    irq_err  <= or_reduct(err_flag) and errie;

    -- Checksum of a word, one byte per stage
    u_crc0: entity work.CRC16
        port map (
            DataIn => m_rdata(7  downto 0),
            CrcOld => crc_acc,
            CrcOut => crc1
        );
    u_crc1: entity work.CRC16
        port map (
            DataIn => m_rdata(15 downto 8),
            CrcOld => crc1,
            CrcOut => crc2
        );
    u_crc2: entity work.CRC16
        port map (
            DataIn => m_rdata(23 downto 16),
            CrcOld => crc2,
            CrcOut => crc3
        );
    u_crc3: entity work.CRC16
        port map (
            DataIn => m_rdata(31 downto 24),
            CrcOld => crc3,
            CrcOut => crc4
        );

    -- Read values
    cr_rd  <= regs_q(DMAxCR_WORD) and CR_RD_MASK;
    sr_rd  <= (31 downto DMAACTIVECH_MSB + 1 => '0') & activech & err_flag & done_flag & busy_any;
    crc_rd <= (31 downto DMACRC_MSB + 1 => '0') & crc_acc;

    -- Read values that come from the engine
    hw_rd_map: process(
        cr_rd,
        sr_rd,
        crc_rd,
        len_work)
    begin
        hw_rd_s <= (others => (others => '0'));
        hw_rd_s(DMAxCR_WORD)  <= cr_rd;
        hw_rd_s(DMAxSR_WORD)  <= sr_rd;
        hw_rd_s(DMAxCRC_WORD) <= crc_rd;
        for ch in 0 to NCH - 1 loop
            hw_rd_s(wLen(ch)) <= len_work(ch);
        end loop;
    end process;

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
            RDTHRU      => DMA_RDTHRU,
            WIDEWR      => DMA_WIDEWR,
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
            acc_hit     => acc_s
        );

    -- Writes to the command and status registers
    cr_hit  <= acc_s(DMAxCR_WORD)  and not WEn(0);
    sr_hit  <= acc_s(DMAxSR_WORD)  and not WEn(0);
    crc_hit <= acc_s(DMAxCRC_WORD) and not WEn(0);

    -- Turns each command write into a toggle for the engine clock
    commands: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            go_tgl       <= (others => '0');
            abort_tgl    <= (others => '0');
            clr_done_tgl <= (others => '0');
            clr_err_tgl  <= (others => '0');
            crc_wr_tgl   <= '0';
        elsif rising_edge(ClkMem) then
            for ch in 0 to NCH - 1 loop
                if cr_hit = '1' and wdata(DMAGO_LSB + ch) = '1'
                   and wdata(DMAEN_LSB) = '1' and busy_sync_slv(ch) = '0' then
                    go_tgl(ch) <= not go_tgl(ch);
                end if;
                if cr_hit = '1' and wdata(DMAABORT_LSB + ch) = '1' then
                    abort_tgl(ch) <= not abort_tgl(ch);
                end if;
                if sr_hit = '1' and wdata(DMADONE_LSB + ch) = '1' then
                    clr_done_tgl(ch) <= not clr_done_tgl(ch);
                end if;
                if sr_hit = '1' and wdata(DMAERR_LSB + ch) = '1' then
                    clr_err_tgl(ch) <= not clr_err_tgl(ch);
                end if;
            end loop;
            if crc_hit = '1' then
                crc_wr_tgl <= not crc_wr_tgl;
            end if;
        end if;
    end process;

    -- === Clock domain crossing ===
    -- Busy to the register clock
    busy_slv <= busy;
    u_sync_busy : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d      => busy_slv,
            q      => busy_sync_slv
        );

    -- Start commands to the engine clock
    go_slv <= go_tgl;
    u_sync_go_tgl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => go_slv,
            q      => go_sync_slv
        );

    -- Abort commands to the engine clock
    ab_slv <= abort_tgl;
    u_sync_abort_tgl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => ab_slv,
            q      => ab_sync_slv
        );

    -- Clears of the done flags to the engine clock
    cd_slv <= clr_done_tgl;
    u_sync_clr_done_tgl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => cd_slv,
            q      => cd_sync_slv
        );

    -- Clears of the error flags to the engine clock
    ce_slv <= clr_err_tgl;
    u_sync_clr_err_tgl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => ce_slv,
            q      => ce_sync_slv
        );

    -- Checksum seed write to the engine clock
    u_sync_crc_wr_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => crc_wr_tgl,
            q(0)   => crcw_c2
        );

    -- Peripheral triggers to the engine clock
    u_sync_trig : entity work.sync
        generic map (
            WIDTH => 3,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => trig_uart0_rc,
            d(1)   => trig_qspi0_rxf,
            d(2)   => trig_nfc0_rxf,
            q(0)   => tu2,
            q(1)   => tq2,
            q(2)   => tn2
        );

    -- Previous values for the edge detectors
    clk_cdc: process(resetn, clk)
    begin
        if resetn = '0' then
            go_prev   <= (others => '0');
            ab_prev   <= (others => '0');
            cd_prev   <= (others => '0');
            ce_prev   <= (others => '0');
            crcw_prev <= '0';
            tu_prev   <= '0';
            tq_prev   <= '0';
            tn_prev   <= '0';
        elsif rising_edge(clk) then
            go_prev   <= go_sync_slv;
            ab_prev   <= ab_sync_slv;
            cd_prev   <= cd_sync_slv;
            ce_prev   <= ce_sync_slv;
            crcw_prev <= crcw_c2;
            tu_prev   <= tu2;
            tq_prev   <= tq2;
            tn_prev   <= tn2;
        end if;
    end process;

    -- Fabric tasks and channel busy
    task_gates: for i in 0 to 3 generate
        task_go_eff(i) <= task_go(i) and dmaen;
        ch_busy(i)     <= busy(i) or go_pending(i) or task_go_eff(i);
    end generate;
    evt_done <= evt_done_p;
    evt_err  <= evt_err_p;

    -- Command pulses, one per toggle change
    go_edges: for i in 0 to 3 generate
        go_pulse(i)       <= '1' when go_sync_slv(i) /= go_prev(i) else '0';
        abort_pulse(i)    <= '1' when ab_sync_slv(i) /= ab_prev(i) else '0';
        clr_done_pulse(i) <= '1' when cd_sync_slv(i) /= cd_prev(i) else '0';
        clr_err_pulse(i)  <= '1' when ce_sync_slv(i) /= ce_prev(i) else '0';
        go_pending(i)     <= '1' when go_tgl(i) /= go_prev(i) else '0';
    end generate;
    crc_wr_pulse <= '1' when crcw_c2 /= crcw_prev else '0';

    -- Rising edges of the triggers
    evt_uart <= '1' when tu2 = '1' and tu_prev = '0' else '0';
    evt_qspi <= '1' when tq2 = '1' and tq_prev = '0' else '0';
    evt_nfc  <= '1' when tn2 = '1' and tn_prev = '0' else '0';

    -- === Channels ===
    -- Launch: a bad descriptor is rejected, and a GO to a busy channel is ignored.
    go_req <= go_pulse or task_go_eff;
    launch: for ch in 0 to 3 generate
        refuse(ch) <= go_req(ch) when len_reg(ch) = X"00000000" or bad_addr(src_reg(ch)) or bad_addr(dst_reg(ch)) else
                      '0';
        start(ch)  <= go_req(ch) and not refuse(ch) and not busy(ch);
    end generate;

    -- High-priority channels first, round robin within a priority.
    pick: process(
        busy,
        abort_req,
        pace_go,
        cfg_work,
        rr_ptr)
        variable idx   : natural range 0 to 3;
        variable found : boolean;
    begin
        found := false;
        sel   <= 0;
        for pr in 1 downto 0 loop
            for k in 1 to NCH loop
                idx := (rr_ptr(pr) + k) mod NCH;
                if not found and cfg_work(idx)(6) = bool2sl(pr = 1)
                   and busy(idx) = '1' and abort_req(idx) = '0'
                   and (cfg_work(idx)(5 downto 2) = TRG_NONE or pace_go(idx) = '1') then
                    sel   <= idx;
                    found := true;
                end if;
            end loop;
        end loop;
        sel_valid <= bool2sl(found);
    end process;

    -- reading 0x6000 to 0x60FF or 0x7800 has side effects
    sel_addr   <= src_work(sel)(16 downto 2);
    sel_guard  <= '1' when sel_addr(14 downto 6) = "001100000" or sel_addr = "001111000000000" else '0';
    read_start <= sel_valid and not sel_guard when dstate = M_IDLE else '0';
    read_deny  <= sel_valid and sel_guard when dstate = M_IDLE else '0';

    -- End of a word, of its acknowledge write, and of the channel.
    cur_trg   <= cfg_work(cur_ch)(5 downto 2);
    word_end  <= not in_clr when dstate = M_WR_GAP else '0';
    ack_end   <= in_clr when dstate = M_WR_GAP else '0';
    last_word <= '1' when len_work(cur_ch) = X"00000001" else '0';
    need_ack  <= '1' when cur_trg = TRG_QSPI or (cur_trg = TRG_NFC and last_word = '1') else '0';
    all_moved <= '1' when (word_end = '1' and need_ack = '0' and last_word = '1')
                          or (ack_end = '1' and len_work(cur_ch) = X"00000000") else '0';
    finish    <= all_moved and not abort_req(cur_ch);

    -- An abort takes effect between words, after a read, or after a write that needs no acknowledge.
    stops: for ch in 0 to 3 generate
        stop(ch) <= abort_req(ch) when (dstate = M_IDLE and busy(ch) = '1')
                                       or (cur_ch = ch and (dstate = M_RD_GAP or (word_end = '1' and need_ack = '0')))
                    else '0';
    end generate;

    -- Tracks which channels run, wait for a trigger or must abort
    channel_state: process(resetn, clk)
    begin
        if resetn = '0' then
            busy      <= (others => '0');
            pace_go   <= (others => '0');
            abort_req <= (others => '0');
        elsif rising_edge(clk) then
            for ch in 0 to NCH - 1 loop
                if start(ch) = '1' then
                    busy(ch)      <= '1';
                    abort_req(ch) <= '0';
                    pace_go(ch)   <= trig_sel(cfg_reg(ch)(5 downto 2), tu2, tq2, tn2);
                elsif busy(ch) = '1' then
                    if trig_sel(cfg_work(ch)(5 downto 2), evt_uart, evt_qspi, evt_nfc) = '1' then
                        pace_go(ch) <= '1';
                    end if;
                    if abort_pulse(ch) = '1' then
                        abort_req(ch) <= '1';
                    end if;
                end if;
                if stop(ch) = '1' then
                    busy(ch)      <= '0';
                    abort_req(ch) <= '0';
                end if;
            end loop;

            -- UART and QSPI events are worth one word, an NFC event a whole frame
            if read_start = '1' and (cfg_work(sel)(5 downto 2) = TRG_UART or cfg_work(sel)(5 downto 2) = TRG_QSPI) then
                pace_go(sel) <= '0';
            end if;
            if read_deny = '1' then
                busy(sel) <= '0';
            end if;
            if finish = '1' then
                busy(cur_ch) <= '0';
            end if;
        end if;
    end process;

    -- Loads the descriptor at launch and steps it after each word
    counters: process(resetn, clk)
    begin
        if resetn = '0' then
            src_work <= (others => (others => '0'));
            dst_work <= (others => (others => '0'));
            len_work <= (others => (others => '0'));
            cfg_work <= (others => (others => '0'));
        elsif rising_edge(clk) then
            for ch in 0 to NCH - 1 loop
                if start(ch) = '1' then
                    src_work(ch) <= src_reg(ch)(16 downto 0);
                    dst_work(ch) <= dst_reg(ch)(16 downto 0);
                    len_work(ch) <= len_reg(ch);
                    cfg_work(ch) <= cfg_reg(ch);
                end if;
            end loop;
            if word_end = '1' then
                len_work(cur_ch) <= slv(unsigned(len_work(cur_ch)) - 1);
                if cfg_work(cur_ch)(0) = '1' then
                    src_work(cur_ch) <= slv(unsigned(src_work(cur_ch)) + 4);
                end if;
                if cfg_work(cur_ch)(1) = '1' then
                    dst_work(cur_ch) <= slv(unsigned(dst_work(cur_ch)) + 4);
                end if;
            end if;
        end if;
    end process;

    -- The clears come first so that a same-cycle set wins.
    flags: process(resetn, clk)
    begin
        if resetn = '0' then
            done_flag  <= (others => '0');
            err_flag   <= (others => '0');
            evt_done_p <= (others => '0');
            evt_err_p  <= '0';
        elsif rising_edge(clk) then
            evt_done_p <= (others => '0');
            evt_err_p  <= '0';
            for ch in 0 to NCH - 1 loop
                if clr_done_pulse(ch) = '1' then
                    done_flag(ch) <= '0';
                end if;
                if clr_err_pulse(ch) = '1' then
                    err_flag(ch) <= '0';
                end if;
                if refuse(ch) = '1' then
                    err_flag(ch) <= '1';
                    evt_err_p    <= '1';
                end if;
            end loop;
            if read_deny = '1' then
                err_flag(sel) <= '1';
                evt_err_p     <= '1';
            end if;
            if finish = '1' then
                done_flag(cur_ch)  <= '1';
                evt_done_p(cur_ch) <= '1';
            end if;
        end if;
    end process;

    -- Updates the checksum with each word read, or loads the seed
    checksum: process(resetn, clk)
    begin
        if resetn = '0' then
            crc_acc <= X"FFFF";
        elsif rising_edge(clk) then
            if dstate = M_RD_REQ and m_done = '1' and cfg_work(cur_ch)(7) = '1' then
                crc_acc <= crc4;
            elsif crc_wr_pulse = '1' then
                crc_acc <= crc_seed_reg;
            end if;
        end if;
    end process;

    -- === Bus master ===
    -- Copies one word at a time: read, write, then acknowledge if needed
    engine: process(resetn, clk)

        -- Starts a bus transfer
        procedure request(
            we   : std_logic_vector(3 downto 0);
            addr : std_logic_vector(14 downto 0);
            nxt  : t_dma_state) is
        begin
            m_req_r  <= '1';
            m_we_r   <= we;
            m_addr_r <= addr;
            dstate   <= nxt;
        end procedure;
    begin
        if resetn = '0' then
            dstate    <= M_IDLE;
            cur_ch    <= 0;
            rr_ptr    <= (others => 0);
            activech  <= "000";
            in_clr    <= '0';
            data_hold <= (others => '0');
            m_req_r   <= '0';
            m_we_r    <= "0000";
            m_addr_r  <= (others => '0');
            m_wdata_r <= (others => '0');
        elsif rising_edge(clk) then
            case dstate is
                -- Pick a channel and start the read
                when M_IDLE =>
                    m_req_r  <= '0';
                    activech <= "000";
                    in_clr   <= '0';
                    if sel_valid = '1' then
                        if cfg_work(sel)(6) = '1' then
                            rr_ptr(1) <= sel;
                        else
                            rr_ptr(0) <= sel;
                        end if;
                    end if;
                    if read_start = '1' then
                        cur_ch   <= sel;
                        activech <= uint2slv(sel, 3);
                        request("0000", sel_addr, M_RD_REQ);
                    end if;

                -- Read, then drop the request
                when M_RD_REQ =>
                    if m_done = '1' then
                        data_hold <= m_rdata;
                        dstate    <= M_RD_CAP;
                    end if;

                when M_RD_CAP =>
                    m_req_r <= '0';
                    dstate  <= M_RD_GAP;

                -- Write the word unless the channel was aborted
                when M_RD_GAP =>
                    if abort_req(cur_ch) = '1' then
                        dstate <= M_IDLE;
                    else
                        m_wdata_r <= data_hold;
                        request("1111", dst_work(cur_ch)(16 downto 2), M_WR_REQ);
                    end if;

                -- Write, then drop the request
                when M_WR_REQ | M_CLR =>
                    if m_done = '1' then
                        dstate <= M_WR_CAP;
                    end if;

                when M_WR_CAP =>
                    m_req_r <= '0';
                    dstate  <= M_WR_GAP;

                -- End of the word, or acknowledge the source peripheral
                when M_WR_GAP =>
                    in_clr <= '0';
                    dstate <= M_IDLE;
                    if word_end = '1' and need_ack = '1' then
                        -- clear RXFULL in QSPI SR (+0x14) or RXFRAMEF in NFC SR (+0x04)
                        in_clr    <= '1';
                        m_wdata_r <= X"00000004";
                        if cur_trg = TRG_QSPI then
                            request("1111", src_work(cur_ch)(16 downto 8) & "000101", M_CLR);
                        else
                            request("1111", src_work(cur_ch)(16 downto 8) & "000001", M_CLR);
                        end if;
                    end if;

                when others =>
                    dstate <= M_IDLE;
            end case;
        end if;
    end process;

end behavioral;
