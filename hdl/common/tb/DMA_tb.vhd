-- Tests of the DMA peripheral: a directed bench and a random bench
-- Both check the data and the bus protocol at the ports of the DMA only

-- === Arbiter and memory model ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.dma_bfm_pkg.all;

-- Arbiter with one master, shared memory, paced data sources and a protocol monitor
entity dma_arb_model is
    generic (
        AW        : natural := 15;
        RAM_WORDS : natural := 16#5000#;

        -- Cycles until a source raises its flag again
        RAISE     : natural := 3
    );
    port (
        -- Clock and reset
        clk     : in  std_logic;
        resetn  : in  std_logic;

        -- DMA master port
        m_req   : in  std_logic;
        m_we    : in  std_logic_vector(3 downto 0);
        m_addr  : in  std_logic_vector(AW-1 downto 0);
        m_wdata : in  std_logic_vector(31 downto 0);
        m_gnt   : out std_logic;
        m_done  : out std_logic;
        m_rdata : out std_logic_vector(31 downto 0);

        -- Data-ready flags of the sources
        trig_uart : out std_logic;
        trig_qspi : out std_logic;
        trig_nfc  : out std_logic;

        -- A pulse restarts a source
        arm_uart  : in  std_logic := '0';
        arm_qspi  : in  std_logic := '0';
        arm_nfc   : in  std_logic := '0';

        -- Direct memory access for the test
        bd_addr   : in  std_logic_vector(AW-1 downto 0);
        bd_poke   : in  std_logic;
        bd_wdata  : in  std_logic_vector(31 downto 0);
        bd_rdata  : out std_logic_vector(31 downto 0);

        -- Results; denied_hits counts reads of an address that the DMA must not read
        prot_err       : out std_logic;
        denied_hits    : out natural;
        uart_reads     : out natural;
        nfc_reads      : out natural;
        qspi_sr_obs    : out std_logic_vector(7 downto 0);
        qspi_clr_wdata : out std_logic_vector(31 downto 0)
    );
end entity dma_arb_model;

architecture model of dma_arb_model is

    -- === Signal declarations ===
    -- Arbiter states
    type state_t is (
        A_IDLE,
        A_LATCH,
        A_DATA
    );
    signal state : state_t := A_IDLE;

    -- Access in progress
    signal a_addr       : std_logic_vector(AW-1 downto 0) := (others => '0');
    signal a_we         : std_logic_vector(3 downto 0)    := (others => '0');
    signal a_wdata      : std_logic_vector(31 downto 0)   := (others => '0');
    signal s_rdata      : std_logic_vector(31 downto 0)   := (others => '0');
    signal need_release : std_logic := '0';
    signal gnt_i        : std_logic := '0';
    signal done_i       : std_logic := '0';

    -- Shared memory
    type ram_t is array(0 to RAM_WORDS-1) of std_logic_vector(31 downto 0);
    signal mem : ram_t := (others => (others => '0'));

    -- Data sources
    signal uart_ready : std_logic := '0';
    signal qspi_ready : std_logic := '0';
    signal nfc_ready  : std_logic := '0';
    signal uart_byte  : unsigned(7 downto 0) := (others => '0');
    signal qspi_val   : unsigned(7 downto 0) := (others => '0');
    signal uart_rl    : natural := 0;
    signal qspi_rl    : natural := 0;
    signal nfc_rl     : natural := 0;
    signal nfc_idx    : natural := 0;
    signal qspi_sr_i  : std_logic_vector(7 downto 0) := DMA_QSPI_SR_OTHER;
    signal qspi_clr_i : std_logic_vector(31 downto 0) := (others => '0');

    -- Counters
    signal denied_i    : natural := 0;
    signal uart_rd_cnt : natural := 0;
    signal nfc_rd_cnt  : natural := 0;
    signal prot_i      : std_logic := '0';

    -- === Constants and helper functions ===
    -- Word addresses of the sources and of the protected addresses
    constant UART_RX_W  : natural := dma_word_idx(DMA_UART_RX_BYTE);
    constant QSPI_RX_W  : natural := dma_word_idx(DMA_QSPI_RX_BYTE);
    constant QSPI_SR_W  : natural := dma_word_idx(DMA_QSPI_SR_BYTE);
    constant NFC_DATA_W : natural := dma_word_idx(DMA_NFC_DATA_BYTE);
    constant NFC_SR_W   : natural := dma_word_idx(DMA_NFC_SR_BYTE);
    constant MUTEX_LO_W : natural := dma_word_idx(DMA_MUTEX_LO_BYTE);
    constant MUTEX_HI_W : natural := dma_word_idx(DMA_MUTEX_HI_BYTE);
    constant ROUTER_W   : natural := dma_word_idx(DMA_ROUTER_CLAIM);

    -- True for a read the DMA must refuse; writes are allowed
    function is_deny_read(
        idx : natural;
        we  : std_logic_vector(3 downto 0)) return boolean is
    begin
        if we /= "0000" then return false; end if;
        if idx >= MUTEX_LO_W and idx <= MUTEX_HI_W then return true; end if;
        if idx = ROUTER_W then return true; end if;
        return false;
    end function;

begin

    -- === Model outputs ===
    m_gnt   <= gnt_i;
    m_done  <= done_i;
    m_rdata <= s_rdata;
    trig_uart <= uart_ready;
    trig_qspi <= qspi_ready;
    trig_nfc  <= nfc_ready;
    bd_rdata  <= mem(to_integer(unsigned(bd_addr)) mod RAM_WORDS);
    prot_err  <= prot_i;
    denied_hits    <= denied_i;
    uart_reads     <= uart_rd_cnt;
    nfc_reads      <= nfc_rd_cnt;

    -- Bit 2 is the live data-ready flag
    qspi_sr_obs    <= (qspi_sr_i(7 downto 3) & qspi_ready & qspi_sr_i(1 downto 0));
    qspi_clr_wdata <= qspi_clr_i;

    -- === Arbiter and slave ===
    -- The only driver of the memory: DMA writes and test writes
    proc: process(clk, resetn)
        variable idx : natural;
    begin
        if resetn = '0' then
            state <= A_IDLE;
            gnt_i <= '0';
            done_i <= '0';
            need_release <= '0';
            s_rdata <= (others => '0');
            uart_ready <= '0';
            qspi_ready <= '0';
            nfc_ready <= '0';
            uart_rl <= 0;
            qspi_rl <= 0;
            nfc_rl <= 0;
            uart_byte <= (others => '0');
            qspi_val <= (others => '0');
            nfc_idx <= 0;
            qspi_sr_i <= DMA_QSPI_SR_OTHER;
            qspi_clr_i <= (others => '0');
            denied_i <= 0;
            uart_rd_cnt <= 0;
            nfc_rd_cnt <= 0;
        elsif rising_edge(clk) then
            done_i <= '0';

            -- Direct write from the test
            if bd_poke = '1' then
                mem(to_integer(unsigned(bd_addr)) mod RAM_WORDS) <= bd_wdata;
            end if;

            -- Count down to the next flag of each source
            if uart_rl = 1 then
                uart_ready <= '1';
                uart_rl <= 0;
            elsif uart_rl > 1 then
                uart_rl <= uart_rl - 1;
            end if;
            if qspi_rl = 1 then
                qspi_ready <= '1';
                qspi_rl <= 0;
            elsif qspi_rl > 1 then
                qspi_rl <= qspi_rl - 1;
            end if;
            if nfc_rl = 1 then
                nfc_ready <= '1';
                nfc_rl <= 0;
            elsif nfc_rl > 1 then
                nfc_rl <= nfc_rl - 1;
            end if;

            -- Restart a source
            if arm_uart = '1' then
                uart_ready <= '0';
                uart_byte <= to_unsigned(DMA_UART_SEED, 8);
                uart_rl <= RAISE;
                uart_rd_cnt <= 0;
            end if;
            if arm_qspi = '1' then
                qspi_ready <= '0';
                qspi_val <= to_unsigned(DMA_QSPI_SEED, 8);
                qspi_rl <= RAISE;
            end if;
            if arm_nfc = '1' then
                nfc_ready <= '0';
                nfc_idx <= 0;
                nfc_rl <= RAISE;
                nfc_rd_cnt <= 0;
            end if;

            -- A served master must drop its request before the next grant
            if m_req = '0' then
                need_release <= '0';
            end if;

            -- Arbiter
            case state is
                when A_IDLE =>
                    -- Accept a request
                    gnt_i <= '0';
                    if m_req = '1' and need_release = '0' then
                        a_addr  <= m_addr;
                        a_we    <= m_we;
                        a_wdata <= m_wdata;
                        gnt_i   <= '1';
                        state   <= A_LATCH;
                    end if;

                when A_LATCH =>
                    -- Do the access
                    gnt_i <= '1';
                    idx := to_integer(unsigned(a_addr)) mod RAM_WORDS;

                    -- Read; reading the UART clears its flag, reading the NFC moves to the next word
                    if a_we = "0000" then
                        if to_integer(unsigned(a_addr)) = UART_RX_W then
                            s_rdata <= x"000000" & std_logic_vector(uart_byte);
                            uart_ready <= '0';
                            uart_byte  <= uart_byte + 1;
                            uart_rl    <= RAISE;
                            uart_rd_cnt <= uart_rd_cnt + 1;
                        elsif to_integer(unsigned(a_addr)) = QSPI_RX_W then
                            s_rdata <= x"000000" & std_logic_vector(qspi_val);
                        elsif to_integer(unsigned(a_addr)) = NFC_DATA_W then
                            s_rdata <= std_logic_vector(to_unsigned(DMA_NFC_BASE + nfc_idx, 32));
                            nfc_idx <= nfc_idx + 1;
                            nfc_rd_cnt <= nfc_rd_cnt + 1;
                        else
                            s_rdata <= mem(idx);
                            if is_deny_read(to_integer(unsigned(a_addr)), a_we) then
                                denied_i <= denied_i + 1;
                            end if;
                        end if;
                    else
                        -- Write; a one in bit 2 of a source status register clears its flag
                        if to_integer(unsigned(a_addr)) = QSPI_SR_W then
                            qspi_clr_i <= a_wdata;
                            if a_wdata(2) = '1' then
                                qspi_ready <= '0';
                                qspi_val   <= qspi_val + 1;
                                qspi_rl    <= RAISE;
                            end if;
                        elsif to_integer(unsigned(a_addr)) = NFC_SR_W then
                            if a_wdata(2) = '1' then
                                nfc_ready <= '0';
                            end if;
                        else
                            for l in 0 to 3 loop
                                if a_we(l) = '1' then
                                    mem(idx)((l+1)*8-1 downto l*8) <= a_wdata((l+1)*8-1 downto l*8);
                                end if;
                            end loop;
                        end if;
                    end if;
                    state <= A_DATA;

                when A_DATA =>
                    -- End of the access
                    done_i <= '1';
                    gnt_i  <= '0';
                    need_release <= '1';
                    state <= A_IDLE;
            end case;
        end if;
    end process proc;

    -- === Protocol monitor ===
    -- The payload must be stable, and the request held until done, then released
    monitor: process(clk, resetn)
        variable prev_req  : std_logic := '0';
        variable hold_addr : std_logic_vector(AW-1 downto 0);
        variable hold_we   : std_logic_vector(3 downto 0);
        variable hold_wd   : std_logic_vector(31 downto 0);
        variable done_seen : boolean := false;
        variable post_done : natural := 0;
    begin
        if resetn = '0' then
            prev_req := '0';
            done_seen := false;
            post_done := 0;
        elsif rising_edge(clk) then
            -- New request: keep its payload
            if m_req = '1' and prev_req = '0' then
                hold_addr := m_addr;
                hold_we := m_we;
                hold_wd := m_wdata;
                done_seen := false;
                post_done := 0;
            elsif m_req = '1' and prev_req = '1' then
                if m_addr /= hold_addr or m_we /= hold_we or m_wdata /= hold_wd then
                    prot_i <= '1';
                    report "DMA_ARB_MODEL PROTOCOL VIOLATION: m_addr/m_we/m_wdata "
                        & "changed while m_req held high (mid-txn payload change)"
                        severity error;
                end if;
                if done_seen then
                    -- A short delay after done is allowed
                    post_done := post_done + 1;
                    if post_done > 4 then
                        prot_i <= '1';
                        report "DMA_ARB_MODEL PROTOCOL VIOLATION: m_req not "
                            & "released within 4 cycles after m_done (stale req "
                            & "held across words -- wait-for-release breach)"
                            severity error;
                    end if;
                end if;
            elsif m_req = '0' and prev_req = '1' then
                -- The request may drop only after done
                if not done_seen then
                    prot_i <= '1';
                    report "DMA_ARB_MODEL PROTOCOL VIOLATION: m_req dropped "
                        & "BEFORE m_done (truncated handshake / mid-txn abort)"
                        severity error;
                end if;
            end if;

            if done_i = '1' then
                done_seen := true;
            end if;
            prev_req := m_req;
        end if;
    end process monitor;

end architecture model;

-- === Directed testbench ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.dma_bfm_pkg.all;

entity DMA_tb is
end entity DMA_tb;

architecture sim of DMA_tb is

    -- === Constants and types ===
    -- Clock period and address width
    constant PERIOD : time    := 20 ns;
    constant AW     : natural := DMA_AW;

    -- Watched event outputs of channel 0
    type evt_t is (
        EV_DONE,
        EV_BUSY,
        EV_ERR
    );
    type evt_level is array (evt_t) of std_logic;
    type evt_count is array (evt_t) of natural;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Four-channel DMA and its model
    signal pbus           : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata          : word;
    signal m_req          : std_logic;
    signal m_we           : std_logic_vector(3 downto 0);
    signal m_addr         : std_logic_vector(AW-1 downto 0);
    signal m_wda          : word;
    signal m_gnt          : std_logic;
    signal m_done         : std_logic;
    signal m_rda          : word;
    signal trig_uart      : std_logic;
    signal trig_qspi      : std_logic;
    signal trig_nfc       : std_logic;
    signal irq_done       : std_logic;
    signal irq_err        : std_logic;
    signal arm_uart       : std_logic := '0';
    signal arm_qspi       : std_logic := '0';
    signal arm_nfc        : std_logic := '0';
    signal bd_addr        : std_logic_vector(AW-1 downto 0) := (others => '0');
    signal bd_poke        : std_logic := '0';
    signal bd_wda         : word := (others => '0');
    signal bd_rda         : word;
    signal prot_err       : std_logic;
    signal denied_hits    : natural;
    signal uart_reads     : natural;
    signal nfc_reads      : natural;
    signal qspi_sr_obs    : std_logic_vector(7 downto 0);
    signal qspi_clr_wdata : word;

    -- Event outputs and launch tasks of the four-channel DMA
    signal task_go  : std_logic_vector(3 downto 0) := "0000";
    signal evt_done : std_logic_vector(3 downto 0);
    signal evt_err  : std_logic;
    signal ch_busy  : std_logic_vector(3 downto 0);

    -- Event monitor: pulses seen and cycles high since the last clear
    signal evt_starts    : evt_count := (others => 0);
    signal evt_highs     : evt_count := (others => 0);
    signal evt_mon_clear : std_logic := '0';

    -- Two-channel DMA and its model
    signal pbus2     : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata2    : word;
    signal m_req2    : std_logic;
    signal m_we2     : std_logic_vector(3 downto 0);
    signal m_addr2   : std_logic_vector(AW-1 downto 0);
    signal m_wda2    : word;
    signal m_gnt2    : std_logic;
    signal m_done2   : std_logic;
    signal m_rda2    : word;
    signal bd_addr2  : std_logic_vector(AW-1 downto 0) := (others => '0');
    signal bd_poke2  : std_logic := '0';
    signal bd_wda2   : word := (others => '0');
    signal bd_rda2   : word;
    signal prot_err2 : std_logic;
    signal denied2   : natural;

    -- Reference checksum chain, one cell for each byte
    signal crc_word : word := (others => '0');
    signal crc_seed : std_logic_vector(15 downto 0) := (others => '0');
    signal crc_s1   : std_logic_vector(15 downto 0);
    signal crc_s2   : std_logic_vector(15 downto 0);
    signal crc_s3   : std_logic_vector(15 downto 0);
    signal crc_res  : std_logic_vector(15 downto 0);

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and time limit ===
    -- The bus clock must run freely: status and commands cross between the clocks
    clock_gen(clk, PERIOD);
    ClkMem <= clk;
    time_limit("DMA_TB", 20 ms);

    -- === Reference checksum ===
    -- Folds crc_word into crc_seed, low byte first
    c0: entity work.CRC16
        port map (
            DataIn => crc_word(7  downto 0),
            CrcOld => crc_seed,
            CrcOut => crc_s1
        );
    c1: entity work.CRC16
        port map (
            DataIn => crc_word(15 downto 8),
            CrcOld => crc_s1,
            CrcOut => crc_s2
        );
    c2: entity work.CRC16
        port map (
            DataIn => crc_word(23 downto 16),
            CrcOld => crc_s2,
            CrcOut => crc_s3
        );
    c3: entity work.CRC16
        port map (
            DataIn => crc_word(31 downto 24),
            CrcOld => crc_s3,
            CrcOut => crc_res
        );

    -- === Event monitor ===
    -- Counts the pulses and high cycles since the last clear
    evt_mon_proc : process(clk)
        variable level : evt_level;
        variable prev  : evt_level := (others => '0');
    begin
        if rising_edge(clk) then
            level := (
                EV_DONE => to_X01(evt_done(0)),
                EV_BUSY => to_X01(ch_busy(0)),
                EV_ERR  => to_X01(evt_err)
            );
            for e in evt_t loop
                if evt_mon_clear = '1' then
                    evt_starts(e) <= 0;
                    evt_highs(e)  <= 0;
                elsif level(e) = '1' then
                    evt_highs(e) <= evt_highs(e) + 1;
                    if prev(e) /= '1' then
                        evt_starts(e) <= evt_starts(e) + 1;
                    end if;
                end if;
            end loop;
            prev := level;
        end if;
    end process;

    -- === Devices under test ===
    -- Four-channel DMA
    dut : entity work.DMA
        generic map (
            NCH => 4,
            AW  => AW
        )
        port map (
            clk            => clk,
            resetn         => resetn,
            ClkMem         => ClkMem,
            EnMemPeriph    => pbus.en_mem,
            WEn            => pbus.wen,
            MABPart        => pbus.addr_periph,
            wdata          => pbus.write_data,
            rdata_out      => rdata,
            m_req          => m_req,
            m_we           => m_we,
            m_addr         => m_addr,
            m_wdata        => m_wda,
            m_gnt          => m_gnt,
            m_done         => m_done,
            m_rdata        => m_rda,
            trig_uart0_rc  => trig_uart,
            trig_qspi0_rxf => trig_qspi,
            trig_nfc0_rxf  => trig_nfc,
            irq_done       => irq_done,
            irq_err        => irq_err,
            task_go        => task_go,
            evt_done       => evt_done,
            evt_err        => evt_err,
            ch_busy        => ch_busy
        );

    -- Its arbiter and memory
    arb : entity work.dma_arb_model
        generic map (AW => AW)
        port map (
            clk            => clk,
            resetn         => resetn,
            m_req          => m_req,
            m_we           => m_we,
            m_addr         => m_addr,
            m_wdata        => m_wda,
            m_gnt          => m_gnt,
            m_done         => m_done,
            m_rdata        => m_rda,
            trig_uart      => trig_uart,
            trig_qspi      => trig_qspi,
            trig_nfc       => trig_nfc,
            arm_uart       => arm_uart,
            arm_qspi       => arm_qspi,
            arm_nfc        => arm_nfc,
            bd_addr        => bd_addr,
            bd_poke        => bd_poke,
            bd_wdata       => bd_wda,
            bd_rdata       => bd_rda,
            prot_err       => prot_err,
            denied_hits    => denied_hits,
            uart_reads     => uart_reads,
            nfc_reads      => nfc_reads,
            qspi_sr_obs    => qspi_sr_obs,
            qspi_clr_wdata => qspi_clr_wdata
        );

    -- Two-channel DMA, for memory copies and the register map only
    dut2 : entity work.DMA
        generic map (
            NCH => 2,
            AW  => AW
        )
        port map (
            clk         => clk,
            resetn      => resetn,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus2.en_mem,
            WEn         => pbus2.wen,
            MABPart     => pbus2.addr_periph,
            wdata       => pbus2.write_data,
            rdata_out   => rdata2,
            m_req       => m_req2,
            m_we        => m_we2,
            m_addr      => m_addr2,
            m_wdata     => m_wda2,
            m_gnt       => m_gnt2,
            m_done      => m_done2,
            m_rdata     => m_rda2
        );

    -- Its arbiter and memory
    arb2 : entity work.dma_arb_model
        generic map (AW => AW)
        port map (
            clk         => clk,
            resetn      => resetn,
            m_req       => m_req2,
            m_we        => m_we2,
            m_addr      => m_addr2,
            m_wdata     => m_wda2,
            m_gnt       => m_gnt2,
            m_done      => m_done2,
            m_rdata     => m_rda2,
            bd_addr     => bd_addr2,
            bd_poke     => bd_poke2,
            bd_wdata    => bd_wda2,
            bd_rdata    => bd_rda2,
            prot_err    => prot_err2,
            denied_hits => denied2
        );

    -- === Test sequence ===
    -- Runs all test groups
    stim_proc : process

        -- === Buffers and setup words ===
        -- Clear of the peripherals and of the protected addresses
        constant SRCA : natural := 16#10000#;
        constant DSTA : natural := 16#10400#;
        constant SRCB : natural := 16#10800#;
        constant DSTB : natural := 16#10C00#;
        constant DSTC : natural := 16#11000#;
        constant DSTU : natural := 16#11400#;
        constant DSTQ : natural := 16#11800#;
        constant DSTN : natural := 16#11C00#;
        constant SRR0 : natural := 16#12000#;
        constant DRR0 : natural := 16#12400#;
        constant SRR1 : natural := 16#12800#;
        constant DRR1 : natural := 16#12C00#;
        constant SRAB : natural := 16#13000#;
        constant DRAB : natural := 16#13400#;
        constant LEGM : natural := 16#6100#;
        constant LEGR : natural := 16#7804#;
        constant DLEG : natural := 16#13800#;
        constant DSTT : natural := 16#13C00#;

        -- Memory copy: normal, high priority, with checksum, and with fixed addresses
        constant COPY      : word := dma_mk_cfg('1', '1', DMA_TRIG_MEM, '0', '0');
        constant COPY_PRIO : word := dma_mk_cfg('1', '1', DMA_TRIG_MEM, '1', '0');
        constant COPY_CRC  : word := dma_mk_cfg('1', '1', DMA_TRIG_MEM, '0', '1');
        constant FIXED_SRC : word := dma_mk_cfg('0', '1', DMA_TRIG_MEM, '0', '0');
        constant FIXED_DST : word := dma_mk_cfg('1', '0', DMA_TRIG_MEM, '0', '0');
        constant FIXED     : word := dma_mk_cfg('0', '0', DMA_TRIG_MEM, '0', '0');

        -- Status flags of channels 0 and 1, and of all channels
        constant DONE0     : word := w32(2**DMA_SR_DONE0);
        constant DONE1     : word := w32(2**(DMA_SR_DONE0 + 1));
        constant DONE_ALL  : word := w32(15 * 2**DMA_SR_DONE0);
        constant ERR0      : word := w32(2**DMA_SR_ERR0);
        constant ERR1      : word := w32(2**(DMA_SR_ERR0 + 1));
        constant ALL_FLAGS : word := x"000001FE";
        constant ZERO      : word := x"00000000";

        -- Marker that shows whether a rejected launch wrote anything
        constant SENTINEL : word := x"5EED5EED";

        -- === Registers and memory ===
        -- Last register word and last memory word; nch picks the DMA by its number of channels
        variable rdw : word;
        variable got : word;

        -- Writes one register
        procedure write_reg(
            slot : natural;
            data : word;
            nch  : natural := 4) is
        begin
            if nch = 4 then
                bus_write(clk, pbus, slot, data);
            else
                bus_write(clk, pbus2, slot, data);
            end if;
        end procedure;

        -- Reads one register into rdw
        procedure read_reg(
            slot : natural;
            nch  : natural := 4) is
        begin
            if nch = 4 then
                bus_read(clk, pbus, rdata, slot, rdw);
            else
                bus_read(clk, pbus2, rdata2, slot, rdw);
            end if;
        end procedure;

        -- Reads and checks one register
        procedure check_reg(
            tag  : string;
            slot : natural;
            exp  : word;
            nch  : natural := 4) is
        begin
            read_reg(slot, nch);
            sb.check_slv(tag, rdw, exp);
        end procedure;

        -- Checks one bit of the last register read
        procedure check_flag(
            tag     : string;
            bit_idx : natural;
            exp     : std_logic) is
        begin
            sb.check_bit(tag, rdw(bit_idx), exp);
        end procedure;

        -- Writes one memory word
        procedure poke(
            addr : natural;
            data : word;
            nch  : natural := 4) is
        begin
            if nch = 4 then
                bd_addr <= dma_word_addr(addr);
                bd_wda  <= data;
                pulse_high(clk, bd_poke);
            else
                bd_addr2 <= dma_word_addr(addr);
                bd_wda2  <= data;
                pulse_high(clk, bd_poke2);
            end if;
        end procedure;

        -- Reads and checks one memory word
        procedure check_word(
            tag  : string;
            addr : natural;
            exp  : word;
            nch  : natural := 4) is
        begin
            if nch = 4 then
                bd_addr <= dma_word_addr(addr);
                wait for 2 * PERIOD;
                got := bd_rda;
            else
                bd_addr2 <= dma_word_addr(addr);
                wait for 2 * PERIOD;
                got := bd_rda2;
            end if;
            sb.check_slv(tag, got, exp);
        end procedure;

        -- Word k of a buffer that counts from its first word
        function nth(
            first : word;
            k     : integer) return word is
        begin
            return std_logic_vector(signed(first) + k);
        end function;

        -- Fills a buffer with counting words
        procedure fill(
            addr  : natural;
            count : natural;
            first : word;
            step  : integer := 1;
            nch   : natural := 4) is
        begin
            for k in 0 to count - 1 loop
                poke(addr + 4 * k, nth(first, step * k), nch);
            end loop;
        end procedure;

        -- Checks a buffer of counting words
        procedure check_words(
            tag   : string;
            addr  : natural;
            count : natural;
            first : word;
            step  : integer := 1) is
        begin
            for k in 0 to count - 1 loop
                check_word(tag, addr + 4 * k, nth(first, step * k));
            end loop;
        end procedure;

        -- === DMA commands ===
        -- Programs a channel
        procedure prog(
            ch  : natural;
            src : natural;
            dst : natural;
            len : natural;
            cfg : word    := COPY;
            nch : natural := 4) is
        begin
            write_reg(dma_ch_slot(ch, 0), w32(src), nch);
            write_reg(dma_ch_slot(ch, 1), w32(dst), nch);
            write_reg(dma_ch_slot(ch, 2), w32(len), nch);
            write_reg(dma_ch_slot(ch, 3), cfg, nch);
        end procedure;

        -- Launches the selected channels; with none, only enables the DMA and its interrupts
        procedure launch(
            mask   : std_logic_vector(3 downto 0);
            doneie : std_logic := '1';
            errie  : std_logic := '0';
            nch    : natural   := 4) is
        begin
            write_reg(DMA_SLOT_CR, dma_mk_cr('1', mask, "0000", doneie, errie), nch);
        end procedure;
        procedure enable(
            doneie : std_logic;
            errie  : std_logic;
            nch    : natural := 4) is
        begin
            launch("0000", doneie, errie, nch);
        end procedure;

        -- Aborts channel 0
        procedure abort is
        begin
            write_reg(DMA_SLOT_CR, dma_mk_cr('1', "0000", "0001", '0', '0'));
        end procedure;

        -- Clears status flags and waits until the clear has crossed the clocks
        procedure clear(
            flags : word;
            nch   : natural := 4) is
        begin
            write_reg(DMA_SLOT_SR, flags, nch);
            wait for 6 * PERIOD;
        end procedure;

        -- Waits until the DMA is idle; a wait without a tag prints only a failure
        procedure wait_idle(
            tag : string  := "";
            nch : natural := 4) is
            variable ok : boolean;
        begin
            if nch = 4 then
                dma_wait_busy_clear(clk, pbus, rdata, ok);
            else
                dma_wait_busy_clear(clk, pbus2, rdata2, ok);
            end if;
            if tag'length > 0 then
                sb.check_true(tag, ok);
            else
                sb.check(ok, "BUSY never clears");
            end if;
        end procedure;

        -- One complete run of channel 0
        procedure run_copy(
            src    : natural;
            dst    : natural;
            len    : natural;
            cfg    : word      := COPY;
            doneie : std_logic := '1';
            errie  : std_logic := '0';
            tag    : string    := "") is
        begin
            prog(0, src, dst, len, cfg);
            launch("0001", doneie, errie);
            wait_idle(tag);
        end procedure;

        -- Launches channel 0 on a data source, then starts the source
        procedure launch_paced(
            trig       : std_logic_vector(3 downto 0);
            src        : natural;
            dst        : natural;
            len        : natural;
            signal arm : out std_logic;
            dinc       : std_logic := '1') is
        begin
            prog(0, src, dst, len, dma_mk_cfg('0', dinc, trig, '0', '0'));
            launch("0001");
            pulse_high(clk, arm);
        end procedure;

        -- Launch that must be rejected
        procedure check_reject(
            tag : string;
            src : natural;
            dst : natural;
            len : natural) is
        begin
            prog(0, src, dst, len);
            launch("0001", '0', '1');
            wait for 12 * PERIOD;
            read_reg(DMA_SLOT_SR);
            check_flag(tag, DMA_SR_ERR0, '1');
        end procedure;

        -- Clears the event monitor, then launches channel 0 with a task
        procedure launch_task is
        begin
            pulse_high(clk, evt_mon_clear);
            pulse_high(clk, task_go(0));
        end procedure;

        -- === Registers and copies ===
        -- Group G0: reset values
        procedure test_reset_values is
        begin
            report "=== GROUP G0: reset defaults ===" severity note;
            check_reg("G0: DMA0CR resets to 0", DMA_SLOT_CR, ZERO);
            check_reg("G0: DMA0SR resets to 0 (BUSY/DONE/ERR/ACTIVECH)", DMA_SLOT_SR, ZERO);
            for ch in 0 to 3 loop
                check_reg("G0: CH SRC resets to 0", dma_ch_slot(ch, 0), ZERO);
                check_reg("G0: CH DST resets to 0", dma_ch_slot(ch, 1), ZERO);
                check_reg("G0: CH LEN resets to 0", dma_ch_slot(ch, 2), ZERO);
                check_reg("G0: CH CFG resets to 0", dma_ch_slot(ch, 3), ZERO);
            end loop;
            check_reg("G0: DMA0CRC resets to 0xFFFF", DMA_SLOT_CRC, x"0000FFFF");
            check_reg("G0: DMA0DESC (reserved) reads 0", DMA_SLOT_DESC, ZERO);
            check_reg("G0: slot 20 (>19) reads 0", 20, ZERO);
            sb.check_bit("G0: irq_done = 0 out of reset", irq_done, '0');
            sb.check_bit("G0: irq_err  = 0 out of reset", irq_err, '0');
            sb.check_true("G0: protocol monitor clean out of reset", prot_err = '0');
        end procedure;

        -- Group G1: memory copy
        procedure test_copy is
        begin
            report "=== GROUP G1: mem-to-mem copy ===" severity note;
            fill(SRCA, 4, x"A1B2C340");
            enable('1', '0');
            prog(0, SRCA, DSTA, 4);
            launch("0001");

            -- The busy flag must already show right after the launch
            read_reg(DMA_SLOT_SR);
            check_flag("G1: BUSY=1 same cycle as CH0 GO (D8 blind window)", DMA_SR_BUSY, '1');
            wait_idle("G1: BUSY clears (bounded)");
            check_words("G1: dst word matches src (mem-to-mem)", DSTA, 4, x"A1B2C340");
            check_reg("G1: CH0 LEN decremented to 0", dma_ch_slot(0, 2), ZERO);
            read_reg(DMA_SLOT_SR);
            check_flag("G1: CH0DONE set at completion", DMA_SR_DONE0, '1');
            sb.check_bit("G1: irq_done asserts (CH0DONE & DONEIE)", irq_done, '1');

            -- Clear the done flag
            clear(DONE0);
            read_reg(DMA_SLOT_SR);
            check_flag("G1: CH0DONE clears after W1C", DMA_SR_DONE0, '0');
            sb.check_bit("G1: irq_done drops after W1C CH0DONE", irq_done, '0');
        end procedure;

        -- Group G2: fixed source or destination
        procedure test_fixed_address is
        begin
            report "=== GROUP G2: increment modes ===" severity note;

            -- Fixed source: every destination word is the first source word
            fill(SRCB, 4, x"50000000");
            run_copy(SRCB, DSTB, 4, FIXED_SRC, tag => "G2: BUSY clears (SINC=0 fixed-src copy)");
            check_words("G2: SINC=0 -> every dst word = src[0]", DSTB, 4, x"50000000", step => 0);
            clear(DONE0);

            -- Fixed destination: it holds the last source word
            run_copy(SRCB, DSTC, 4, FIXED_DST, tag => "G2: BUSY clears (DINC=0 fixed-dst copy)");
            check_word("G2: DINC=0 -> fixed dst holds the LAST src word", DSTC, x"50000003");
            clear(DONE0);
        end procedure;

        -- === Arbitration between channels ===
        -- Group G3: two channels of equal priority both finish
        procedure test_equal_channels is
        begin
            report "=== GROUP G3: multi-channel round-robin / PRIO ===" severity note;
            fill(SRR0, 6, x"33000000");
            fill(SRR1, 6, x"3300FFFF", step => -1);
            enable('1', '0');
            prog(0, SRR0, DRR0, 6);
            prog(1, SRR1, DRR1, 6);
            launch("0011");
            wait_idle("G3: BUSY clears (two same-prio channels)");
            for k in 0 to 5 loop
                check_word("G3: CH0 dst correct (RR interleave)", DRR0 + 4 * k, nth(x"33000000", k));
                check_word("G3: CH1 dst correct (RR interleave)", DRR1 + 4 * k, nth(x"3300FFFF", -k));
            end loop;
            clear(DONE0 or DONE1);
        end procedure;

        -- A high-priority channel holds off a low-priority one until it ends
        procedure test_priority is
            variable ok : boolean := false;
        begin
            fill(SRR0, 10, x"AA000000");
            fill(SRR1, 3, x"BB000000");
            prog(0, SRR0, DRR0, 10, COPY_PRIO);
            prog(1, SRR1, DRR1, 3);
            launch("0011");

            -- Wait until the high-priority channel has started
            for i in 0 to 400 loop
                read_reg(dma_ch_slot(0, 2));
                ok := unsigned(rdw) < 10 and unsigned(rdw) > 0;
                exit when ok;
            end loop;
            sb.check_true("G3: CH0 (PRIO=1) is draining (bounded)", ok);
            check_reg(
                "G3: CH1 (PRIO=0) held off -- LEN still 3 while CH0 runs",
                dma_ch_slot(1, 2),
                x"00000003");
            wait_idle("G3: BUSY clears (both PRIO channels finished)");
            check_words("G3: CH0 (PRIO=1) dst correct", DRR0, 10, x"AA000000");
            check_words("G3: CH1 (PRIO=0) dst correct (ran after CH0)", DRR1, 3, x"BB000000");
            clear(DONE0 or DONE1);
            read_reg(DMA_SLOT_SR);
            sb.check_slv("G3: ACTIVECH reads 0 when idle", rdw(11 downto 9), "000");
        end procedure;

        -- The active-channel field shows a channel that runs alone
        procedure test_active_channel is
            variable ok : boolean := false;
        begin
            fill(SRR1, 6, x"C1000000");
            prog(1, SRR1, DRR1, 6);
            launch("0010");
            for i in 0 to 200 loop
                read_reg(DMA_SLOT_SR);
                ok := rdw(DMA_SR_BUSY) = '1' and rdw(11 downto 9) = "001";
                exit when ok;
            end loop;
            sb.check_true("G3: ACTIVECH = 1 during solo CH1 activity", ok);
            wait_idle;
            clear(DONE1);
        end procedure;

        -- Three equal channels take turns under a high-priority load
        procedure test_fairness is
            constant RR_LEN : natural := 6;
            type count_t is array (0 to 3) of natural;

            -- Words read by each channel, and words of its equals since its last one
            variable words   : count_t := (others => 0);
            variable waited  : count_t := (others => 0);
            variable longest : natural := 0;
            variable rd_ch   : natural range 0 to 3;
        begin
            prog(0, SRCA, DSTA, 1, COPY_PRIO);
            prog(1, SRR0, DRR0, RR_LEN);
            prog(2, SRR1, DRR1, RR_LEN);
            prog(3, SRAB, DRAB, RR_LEN);
            launch("1110");
            while words(1) + words(2) + words(3) < 3 * RR_LEN loop
                -- Each read names its channel by its buffer
                wait until m_req = '1' and m_we = "0000" for 200 * PERIOD;
                exit when m_req /= '1' or m_we /= "0000";
                case to_integer(unsigned(m_addr)) * 4 / 1024 * 1024 is
                    when SRR0   => rd_ch := 1;
                    when SRR1   => rd_ch := 2;
                    when SRAB   => rd_ch := 3;
                    when others => rd_ch := 0;
                end case;
                words(rd_ch) := words(rd_ch) + 1;
                if rd_ch > 0 then
                    for c in 1 to 3 loop
                        if c = rd_ch then
                            waited(c) := 0;
                        elsif words(c) < RR_LEN then
                            waited(c) := waited(c) + 1;
                            longest   := maximum(longest, waited(c));
                        end if;
                    end loop;

                    -- Relaunch the high-priority copy after each word
                    pulse_high(clk, task_go(0));
                end if;
            end loop;
            report "G3: longest wait within the PRIO=0 class is " & integer'image(longest) & " words" severity note;
            sb.check_true(
                "G3: every PRIO=0 word was read",
                words(1) = RR_LEN and words(2) = RR_LEN and words(3) = RR_LEN);
            sb.check_true("G3: a PRIO=1 word ran after every PRIO=0 word", words(0) >= 3 * RR_LEN - 1);
            sb.check_true("G3: no PRIO=0 channel waits for more than one word of each peer", longest <= 2);
            wait_idle("G3: BUSY clears (PRIO=0 peers under PRIO=1 load)");
            clear(DONE_ALL);
        end procedure;

        -- === Data sources ===
        -- Group G4: UART, one word for each event, and no extra read
        procedure test_uart is
        begin
            report "=== GROUP G4: pacing (UART / QSPI / NFC) ===" severity note;
            enable('1', '0');
            launch_paced(DMA_TRIG_UART, DMA_UART_RX_BYTE, DSTU, 4, arm_uart);
            wait_idle("G4-UART: BUSY clears (paced drain)");
            check_words("G4-UART: dst = seed+k byte-in-low-lane (A12)", DSTU, 4, w32(DMA_UART_SEED));
            sb.check_true("G4-UART: exactly LEN reads (one word per event)", uart_reads = 4);
            clear(DONE0);
        end procedure;

        -- QSPI: the DMA clears the source flag after each word, and no other bit
        procedure test_qspi is
        begin
            launch_paced(DMA_TRIG_QSPI, DMA_QSPI_RX_BYTE, DSTQ, 3, arm_qspi);
            wait_idle("G4-QSPI: BUSY clears (paced drain + M_CLR)");
            check_words("G4-QSPI: dst = seed+k (event-paced)", DSTQ, 3, w32(DMA_QSPI_SEED));
            sb.check_slv("G4-QSPI: M_CLR wrote ONLY bit 2 (W1C, A11)", qspi_clr_wdata, x"00000004");
            sb.check_slv("G4-QSPI: M_CLR disturbed no other SR bit (A11)", qspi_sr_obs and x"FB", x"0B");
            clear(DONE0);
        end procedure;

        -- NFC: one event drains the whole frame
        procedure test_nfc is
        begin
            launch_paced(DMA_TRIG_NFC, DMA_NFC_DATA_BYTE, DSTN, 4, arm_nfc);
            wait_idle("G4-NFC: BUSY clears (frame-burst drain)");
            check_words("G4-NFC: dst = payload base+k (IDX auto-advance, A10)", DSTN, 4, w32(DMA_NFC_BASE));
            sb.check_true("G4-NFC: one frame event drained exactly LEN words", nfc_reads = 4);
            clear(DONE0);
        end procedure;

        -- === Checksum, refused reads and errors ===
        -- Group G5: checksum of the copied data
        procedure test_checksum is
            type data_t is array (0 to 3) of word;

            -- Data that shows a wrong byte order
            constant DATA : data_t := (
                x"01020304",
                x"A5B6C7D8",
                x"DEADBEEF",
                x"0F1E2D3C"
            );

            -- Copy from one seed, against the reference
            procedure check_crc(
                tag  : string;
                seed : std_logic_vector(15 downto 0)) is
                variable acc : std_logic_vector(15 downto 0) := seed;
            begin
                write_reg(DMA_SLOT_CRC, x"0000" & seed);
                prog(0, SRCB, DSTB, 4, COPY_CRC);
                launch("0001");
                for k in DATA'range loop
                    crc_seed <= acc;
                    crc_word <= DATA(k);
                    wait for 2 * PERIOD;
                    acc := crc_res;
                end loop;
                if seed = x"FFFF" then
                    wait_idle("G5: BUSY clears (CRCEN copy)");
                else
                    wait_idle;
                end if;
                read_reg(DMA_SLOT_CRC);
                sb.check_slv(tag, rdw(15 downto 0), acc);
                clear(DONE0);
            end procedure;
        begin
            report "=== GROUP G5: CRC ride-along ===" severity note;
            for k in DATA'range loop
                poke(SRCB + 4 * k, DATA(k));
            end loop;
            check_crc("G5: DMA0CRC = independent CRC16-CDMA2000 ref (seed 0xFFFF, b0->b3)", x"FFFF");
            check_crc("G5: seed=0x0000 reprogram -> different, matching reference", x"0000");
        end procedure;

        -- Group G6: reads of protected addresses give an error and no bus access
        procedure test_refused_reads is
        begin
            report "=== GROUP G6: deny-guard ===" severity note;
            enable('0', '1');

            -- Mutex range
            run_copy(DMA_MUTEX_LO_BYTE, DLEG, 1, FIXED, '0', '1', "G6: BUSY clears after deny abort (mutex)");
            read_reg(DMA_SLOT_SR);
            check_flag("G6: CH0ERR set on mutex-read deny", DMA_SR_ERR0, '1');
            sb.check_bit("G6: irq_err asserts (CH0ERR & ERRIE)", irq_err, '1');
            sb.check_true("G6: NO master txn issued to a deny word (mutex)", denied_hits = 0);
            clear(ERR0);

            -- Interrupt claim word
            run_copy(DMA_ROUTER_CLAIM, DLEG, 1, FIXED, '0', '1', "G6: BUSY clears after deny abort (router CLAIM)");
            read_reg(DMA_SLOT_SR);
            check_flag("G6: CH0ERR set on router-CLAIM-read deny", DMA_SR_ERR0, '1');
            sb.check_true("G6: NO master txn issued to a deny word (router)", denied_hits = 0);
            clear(ERR0);

            -- Reads just past the protected addresses are allowed
            poke(LEGM, x"600DBEEF");
            poke(LEGR, x"78041234");
            run_copy(LEGM, DLEG, 1, FIXED_SRC, '0', '1');
            check_word("G6: legal read just past the mutex window proceeds", DLEG, x"600DBEEF");
            read_reg(DMA_SLOT_SR);
            check_flag("G6: legal read sets CH0DONE (no error)", DMA_SR_DONE0, '1');
            check_flag("G6: legal read did NOT set CH0ERR", DMA_SR_ERR0, '0');
            clear(DONE0);
            run_copy(LEGR, DLEG, 1, FIXED_SRC, '0', '1');
            check_word("G6: legal read one word past the router CLAIM proceeds", DLEG, x"78041234");
            sb.check_true("G6: deny counter still 0 after all legal reads", denied_hits = 0);
            clear(DONE0);
        end procedure;

        -- Group G7: launches that must be rejected
        procedure test_rejected_launches is
        begin
            report "=== GROUP G7: error model (reject-at-GO) ===" severity note;
            enable('0', '1');
            poke(DSTA, SENTINEL);

            -- Zero length
            check_reject("G7: LEN=0 GO -> CH0ERR", SRCA, DSTA, 0);
            sb.check_bit("G7: LEN=0 GO -> irq_err (ERRIE=1)", irq_err, '1');
            check_word("G7: LEN=0 GO -> NO transfer (dst sentinel intact)", DSTA, SENTINEL);
            clear(ERR0);

            -- Unaligned addresses, an address outside the window, and the unmapped hole
            check_reject("G7: unaligned SRC -> CH0ERR", SRCA + 1, DSTA, 1);
            clear(ERR0);
            check_reject("G7: unaligned DST -> CH0ERR", SRCA, DSTA + 2, 1);
            clear(ERR0);
            check_reject("G7: out-of-window SRC (>=0x20000) -> CH0ERR", DMA_OOW_BYTE, DSTA, 1);
            clear(ERR0);
            check_reject("G7: TCM-hole SRC (0x8000, A18) -> CH0ERR", DMA_TCM_LO_BYTE, DSTA, 1);
            clear(ERR0);
            check_reject("G7: TCM-hole DST (0x9000, A18) -> CH0ERR", SRCA, 16#9000#, 1);

            -- Error interrupt masked while the flag stays set
            enable('0', '0');
            wait for 4 * PERIOD;
            read_reg(DMA_SLOT_SR);
            check_flag("G7: CH0ERR still pending under ERRIE=0", DMA_SR_ERR0, '1');
            sb.check_bit("G7: irq_err masked when ERRIE=0", irq_err, '0');
            clear(ERR0);
        end procedure;

        -- Group G8: abort; the access in progress must finish
        procedure test_abort is
        begin
            report "=== GROUP G8: abort ===" severity note;
            fill(SRAB, 16, x"AB000000");
            enable('1', '0');
            prog(0, SRAB, DRAB, 16);
            launch("0001");

            -- Let a few words go, then abort
            wait for 20 * PERIOD;
            abort;
            wait_idle("G8: BUSY drops after abort (bounded)");
            read_reg(DMA_SLOT_SR);
            check_flag("G8: aborted channel does NOT set CH0DONE", DMA_SR_DONE0, '0');
            check_flag("G8: aborted channel does NOT set CH0ERR (A15)", DMA_SR_ERR0, '0');
            read_reg(dma_ch_slot(0, 2));
            sb.check_true(
                "G8: LEN reflects a partial stop (0 < LEN < 16)",
                unsigned(rdw) > 0 and unsigned(rdw) < 16);
            sb.check_bit("G8: handshake never truncated -- m_req never dropped mid-txn", prot_err, '0');
        end procedure;

        -- Group G9: status flags and interrupts
        procedure test_interrupts is
        begin
            report "=== GROUP G9: W1C + IRQ demux ===" severity note;
            fill(SRCA, 2, x"99000000");
            enable('1', '1');

            -- One channel completes and one is rejected
            prog(0, SRCA, DSTA, 2);
            prog(1, SRCA, DSTB, 0);
            launch("0011", '1', '1');
            wait_idle;
            wait for 4 * PERIOD;
            read_reg(DMA_SLOT_SR);
            check_flag("G9: CH0DONE set", DMA_SR_DONE0, '1');
            check_flag("G9: CH1ERR set", DMA_SR_ERR0 + 1, '1');
            sb.check_bit("G9: irq_done high (|CHnDONE & DONEIE)", irq_done, '1');
            sb.check_bit("G9: irq_err high (|CHnERR & ERRIE)", irq_err, '1');

            -- Clearing the done flag drops only its interrupt
            clear(DONE0);
            read_reg(DMA_SLOT_SR);
            check_flag("G9: W1C CH0DONE dropped only CH0DONE", DMA_SR_DONE0, '0');
            check_flag("G9: CH1ERR still set after W1C CH0DONE", DMA_SR_ERR0 + 1, '1');
            sb.check_bit("G9: irq_done dropped, irq_err still high", irq_done, '0');
            sb.check_bit("G9: irq_err still high", irq_err, '1');

            -- Clearing the error flag drops the other
            clear(ERR1);
            sb.check_bit("G9: irq_err drops after W1C CH1ERR", irq_err, '0');

            -- Done interrupt masked
            enable('0', '0');
            run_copy(SRCA, DSTA, 2, COPY, '0', '0');
            wait for 4 * PERIOD;
            read_reg(DMA_SLOT_SR);
            check_flag("G9: CH0DONE pending under DONEIE=0", DMA_SR_DONE0, '1');
            sb.check_bit("G9: irq_done masked when DONEIE=0", irq_done, '0');
            clear(DONE0);
        end procedure;

        -- === Two-channel DMA ===
        -- Group G10: registers of the absent channels, then a copy on both channels
        procedure test_two_channel_dma is
        begin
            report "=== GROUP G10: NCH=2 shape (dut2) ===" severity note;
            write_reg(dma_ch_slot(2, 0), x"DEADBEEF", nch => 2);
            check_reg("G10: NCH=2 CH2 SRC ignores writes / reads 0", dma_ch_slot(2, 0), ZERO, nch => 2);
            write_reg(dma_ch_slot(3, 3), x"12345678", nch => 2);
            check_reg("G10: NCH=2 CH3 CFG ignores writes / reads 0", dma_ch_slot(3, 3), ZERO, nch => 2);
            check_reg("G10: NCH=2 CH2 LEN reads 0", dma_ch_slot(2, 2), ZERO, nch => 2);

            -- Both channels copy
            fill(SRCA, 4, x"2C000000", nch => 2);
            fill(SRCB, 4, x"3E340000", nch => 2);
            enable('1', '0', nch => 2);
            prog(0, SRCA, DSTA, 4, nch => 2);
            prog(1, SRCB, DSTB, 4, nch => 2);
            launch("0011", nch => 2);
            wait_idle("G10: NCH=2 BUSY clears (CH0+CH1 copies)", nch => 2);
            for k in 0 to 3 loop
                check_word("G10: NCH=2 CH0 dst correct", DSTA + 4 * k, nth(x"2C000000", k), nch => 2);
                check_word("G10: NCH=2 CH1 dst correct", DSTB + 4 * k, nth(x"3E340000", k), nch => 2);
            end loop;
            read_reg(DMA_SLOT_SR, nch => 2);
            check_flag("G10: NCH=2 CH0DONE set", DMA_SR_DONE0, '1');
            check_flag("G10: NCH=2 CH1DONE set", DMA_SR_DONE0 + 1, '1');
            check_flag("G10: NCH=2 CH2DONE reads 0 (absent)", DMA_SR_DONE0 + 2, '0');
            check_flag("G10: NCH=2 CH3DONE reads 0 (absent)", DMA_SR_DONE0 + 3, '0');
            clear(DONE0 or DONE1, nch => 2);
        end procedure;

        -- No protocol error and no refused read so far
        procedure check_monitors is
        begin
            sb.check_bit("FINAL: DUT#1 arbiter protocol monitor clean", prot_err, '0');
            sb.check_bit("FINAL: DUT#2 arbiter protocol monitor clean", prot_err2, '0');
            sb.check_true("FINAL: no deny-word master txn ever issued (DUT#1)", denied_hits = 0);
            sb.check_true("FINAL: no deny-word master txn ever issued (DUT#2)", denied2 = 0);
        end procedure;

        -- === Event outputs and launch tasks ===
        -- Group G-EV: a copy launched by a task instead of a register write
        procedure test_task_launch is
        begin
            report "=== GROUP G-EV: EVFAB taps (task_go/evt_done/evt_err/ch_busy) ===" severity note;
            enable('1', '0');
            fill(SRCA, 4, x"A1B2C340");
            prog(0, SRCA, DSTT, 4);
            launch_task;

            -- The busy flag must already show right after the task
            read_reg(DMA_SLOT_SR);
            check_flag(
                "G-EV b: BUSY reads 1 immediately after task_go(0) (D8-identical same-cycle cover)",
                DMA_SR_BUSY,
                '1');
            sb.check_true(
                "G-EV b: ch_busy(0) was already high in the task_go(0) pulse cycle (monitor)",
                evt_highs(EV_BUSY) > 0);
            wait_idle("G-EV a: BUSY clears after the task-launched copy");
            check_words(
                "G-EV a: task-launched copy dst matches the register-launched equivalent (G1 values)",
                DSTT,
                4,
                x"A1B2C340");
            read_reg(DMA_SLOT_SR);
            check_flag("G-EV a: CH0DONE sets for a task-launched copy", DMA_SR_DONE0, '1');
            sb.check_true(
                "G-EV a: exactly one evt_done(0) pulse for the task-launched copy",
                evt_starts(EV_DONE) = 1);
            sb.check_true(
                "G-EV a: that evt_done(0) pulse is exactly one clk wide",
                evt_highs(EV_DONE) = evt_starts(EV_DONE));
            sb.check_true(
                "G-EV a: ch_busy(0) rose exactly once (one contiguous engaged episode, no double-run)",
                evt_starts(EV_BUSY) = 1);
            clear(DONE0);
        end procedure;

        -- A task does nothing with the DMA disabled
        procedure test_task_disabled is
        begin
            write_reg(DMA_SLOT_CR, dma_mk_cr('0', "0000", "0000", '0', '0'));
            wait for 4 * PERIOD;
            prog(0, SRCA, DSTT, 4);
            launch_task;
            wait for 12 * PERIOD;
            sb.check_true(
                "G-EV c: ch_busy(0) never asserts on a task_go(0) pulse while DMAEN=0",
                evt_starts(EV_BUSY) = 0 and evt_highs(EV_BUSY) = 0);
            sb.check_true("G-EV c: no evt_done(0) pulse while DMAEN=0", evt_starts(EV_DONE) = 0);
            sb.check_true("G-EV c: no evt_err pulse while DMAEN=0", evt_starts(EV_ERR) = 0);
            read_reg(DMA_SLOT_SR);
            check_flag("G-EV c: BUSY stays 0 (task_go inert under DMAEN=0)", DMA_SR_BUSY, '0');
            check_flag("G-EV c: CH0DONE stays 0 (no arm under DMAEN=0)", DMA_SR_DONE0, '0');
            check_flag("G-EV c: CH0ERR stays 0 (no arm under DMAEN=0)", DMA_SR_ERR0, '0');
        end procedure;

        -- A task to a busy channel does nothing
        procedure test_task_busy is
        begin
            enable('1', '1');
            fill(SRAB, 16, x"3D000000");
            prog(0, SRAB, DRAB, 16);
            launch("0001", '1', '1');
            wait for 20 * PERIOD;
            launch_task;
            sb.check_true(
                "G-EV d: ch_busy(0) already high at the mid-flight task_go(0) pulse",
                evt_highs(EV_BUSY) > 0);
            wait_idle("G-EV d: BUSY clears (mid-flight task pulse is a safe no-op)");
            read_reg(DMA_SLOT_SR);
            check_flag("G-EV d: CH0DONE set (copy completed normally)", DMA_SR_DONE0, '1');
            check_flag("G-EV d: CH0ERR stays 0 (mid-flight task pulse is not a reject-at-GO)", DMA_SR_ERR0, '0');
            check_reg("G-EV d: CH0 LEN drained to 0 (no double-run restart)", dma_ch_slot(0, 2), ZERO);
            check_words(
                "G-EV d: DRAB word correct after the mid-flight task pulse (no restart corruption)",
                DRAB,
                16,
                x"3D000000");
            sb.check_true("G-EV d: exactly one evt_done(0) pulse (no extra run fired)", evt_starts(EV_DONE) = 1);
            clear(DONE0);
        end procedure;

        -- A task with zero length is rejected
        procedure test_task_rejected is
        begin
            enable('0', '1');
            poke(DSTT, SENTINEL);
            prog(0, SRCA, DSTT, 0);
            launch_task;
            wait for 12 * PERIOD;
            read_reg(DMA_SLOT_SR);
            check_flag("G-EV e: LEN=0 task_go(0) -> CH0ERR", DMA_SR_ERR0, '1');
            sb.check_bit("G-EV e: LEN=0 task_go(0) -> irq_err asserts (ERRIE=1)", irq_err, '1');
            check_flag("G-EV e: LEN=0 task_go(0) -> CH0DONE stays 0 (channel never runs)", DMA_SR_DONE0, '0');
            check_flag("G-EV e: LEN=0 task_go(0) -> BUSY never asserts", DMA_SR_BUSY, '0');
            check_word("G-EV e: LEN=0 task_go(0) -> NO transfer (dst sentinel intact)", DSTT, SENTINEL);
            sb.check_true(
                "G-EV e: exactly one evt_err pulse for the task reject-at-GO",
                evt_starts(EV_ERR) = 1);
            sb.check_true(
                "G-EV e: that evt_err pulse is exactly one clk wide",
                evt_highs(EV_ERR) = evt_starts(EV_ERR));
            clear(ERR0);
        end procedure;

        -- The done event does not depend on the interrupt enable
        procedure test_event_masked is
        begin
            enable('0', '0');
            prog(0, SRCA, DSTT, 4);
            launch_task;
            wait_idle("G-EV f: BUSY clears (task-launched copy under DONEIE=0/ERRIE=0)");
            read_reg(DMA_SLOT_SR);
            check_flag("G-EV f: CH0DONE sets even though DONEIE=0 (status is unconditional)", DMA_SR_DONE0, '1');
            sb.check_true(
                "G-EV f: evt_done(0) still pulses under DONEIE=0 (EVFAB tap is pre-IE)",
                evt_starts(EV_DONE) = 1);
            sb.check_bit(
                "G-EV f: irq_done stays low under DONEIE=0 (only the irq path is IE-gated)",
                irq_done,
                '0');
            clear(DONE0);
        end procedure;

        -- A register launch gives the same event
        procedure test_event_register is
        begin
            pulse_high(clk, evt_mon_clear);
            run_copy(SRCA, DSTT, 4, tag => "G-EV g: BUSY clears (register-launched copy)");
            read_reg(DMA_SLOT_SR);
            check_flag("G-EV g: CH0DONE set (register path)", DMA_SR_DONE0, '1');
            sb.check_true(
                "G-EV g: evt_done(0) pulses once for a REGISTER CHnGO launch too (tap covers both paths)",
                evt_starts(EV_DONE) = 1);
            sb.check_bit("G-EV g: irq_done still asserts normally on the register path", irq_done, '1');
            clear(DONE0);
        end procedure;

        -- === Paced channels and single-cycle access ===
        -- Group G-ACK: a paced channel ends only after its source flag is cleared
        procedure test_acknowledge is
        begin
            report "=== GROUP G-ACK: chained paced launches ===" severity note;
            enable('1', '1');
            launch_paced(DMA_TRIG_QSPI, DMA_QSPI_RX_BYTE, DSTQ, 1, arm_qspi, dinc => '0');
            wait until evt_done(0) = '1' for 200 * PERIOD;
            sb.check_bit("G-ACK: no bus request is left at the QSPI done pulse", m_req, '0');
            wait_idle;

            -- A chained launch must wait for the next frame
            launch_paced(DMA_TRIG_NFC, DMA_NFC_DATA_BYTE, DSTN, 2, arm_nfc);
            wait until evt_done(0) = '1' for 200 * PERIOD;
            pulse_high(clk, task_go(0));
            wait for 60 * PERIOD;
            sb.check_true("G-ACK: a chained NFC run waits for the next frame", nfc_reads = 2);
            abort;
            wait_idle;
            clear(ALL_FLAGS);
        end procedure;

        -- Group G-RESUME: abort a paced drain at every cycle, then resume it
        procedure test_resume is
            constant DRAIN : word := dma_mk_cfg('0', '1', DMA_TRIG_QSPI, '0', '0');
            variable left  : natural;
        begin
            report "=== GROUP G-RESUME: abort and resume a paced drain ===" severity note;
            for d in 0 to 60 loop
                prog(0, DMA_QSPI_RX_BYTE, DSTQ, 2, DRAIN);
                pulse_high(clk, arm_qspi);
                launch("0001", '0', '0');
                wait for d * PERIOD;
                abort;
                wait_idle("G-RESUME: abort ends the channel");
                read_reg(dma_ch_slot(0, 2));
                left := to_integer(unsigned(rdw));

                -- Run the words that are left
                if left > 0 then
                    run_copy(
                        DMA_QSPI_RX_BYTE,
                        DSTQ + 4 * (2 - left),
                        left,
                        DRAIN,
                        '0',
                        '0',
                        "G-RESUME: resumed channel ends");
                end if;

                -- Each word must have arrived once
                for k in 0 to 1 loop
                    check_word(
                        "G-RESUME: word " & integer'image(k) & " after an abort at cycle " & integer'image(d),
                        DSTQ + 4 * k,
                        w32(DMA_QSPI_SEED + k));
                end loop;
            end loop;
            clear(ALL_FLAGS);
        end procedure;

        -- Group G-SEL: every command works from a one-cycle bus access
        procedure test_single_cycle is
        begin
            report "=== GROUP G-SEL: single-cycle select ===" severity note;
            fill(SRCA, 4, x"5E100000");
            enable('1', '1');

            -- Launch
            run_copy(SRCA, DSTA, 4, COPY, '1', '1', "G-SEL: a single-cycle CR write launches the channel");
            for k in 0 to 3 loop
                check_word("G-SEL: copied word " & integer'image(k), DSTA + 4 * k, nth(x"5E100000", k));
            end loop;
            read_reg(DMA_SLOT_SR);
            check_flag("G-SEL: CH0DONE set", DMA_SR_DONE0, '1');

            -- Status clear
            clear(DONE0);
            read_reg(DMA_SLOT_SR);
            check_flag("G-SEL: a single-cycle SR write retires CH0DONE", DMA_SR_DONE0, '0');

            -- Abort
            fill(SRAB, 16, x"5E200000");
            prog(0, SRAB, DRAB, 16);
            launch("0001");
            wait for 20 * PERIOD;
            abort;
            wait_idle("G-SEL: a single-cycle CR write aborts the channel");
            read_reg(DMA_SLOT_SR);
            check_flag("G-SEL: an aborted channel sets no CH0DONE", DMA_SR_DONE0, '0');

            -- Checksum seed
            write_reg(DMA_SLOT_CRC, x"00005A5A");
            wait for 4 * PERIOD;
            read_reg(DMA_SLOT_CRC);
            sb.check_slv("G-SEL: a single-cycle CRC write commits the seed", rdw(15 downto 0), x"5A5A");
            clear(DONE0 or ERR0);
        end procedure;

        -- Group G-NEG: negative control, one check that must fail
        procedure test_negative_control is
        begin
            report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
            poke(SRCA, x"4A11AB1E");
            enable('1', '0');
            run_copy(SRCA, DSTA, 1);
            check_word("NEGATIVE CONTROL: wrong expected dst word (must FAIL)", DSTA, x"5EADC0DE");
            clear(DONE0);
        end procedure;

    begin
        reset_pulse(resetn, PERIOD, 12, 8);

        -- Registers and copies
        test_reset_values;
        test_copy;
        test_fixed_address;

        -- Arbitration between channels
        test_equal_channels;
        test_priority;
        test_active_channel;
        test_fairness;

        -- Data sources
        test_uart;
        test_qspi;
        test_nfc;

        -- Checksum, refused reads and errors
        test_checksum;
        test_refused_reads;
        test_rejected_launches;
        test_abort;
        test_interrupts;

        -- Two-channel DMA
        test_two_channel_dma;
        check_monitors;

        -- Event outputs and launch tasks
        test_task_launch;
        test_task_disabled;
        test_task_busy;
        test_task_rejected;
        test_event_masked;
        test_event_register;

        -- Paced channels and single-cycle access
        test_acknowledge;
        test_resume;
        test_single_cycle;

        -- One failure is expected
        test_negative_control;
        wait for 1 us;
        sb.finish("DMA_TB", expected_errors => 1);
        wait;
    end process stim_proc;

end architecture sim;

-- === Random testbench ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.dma_bfm_pkg.all;

-- Random operations and delay sweeps; every word read must be written once, in order
entity DMA_rand_tb is
    generic (
        SEED : positive := 1;
        NOPS : natural  := 20000;
        NCH  : natural  := 4
    );
end entity DMA_rand_tb;

architecture sim of DMA_rand_tb is

    -- === Types and signals ===
    -- Clock period
    constant PERIOD : time := 20 ns;

    -- Channel descriptor and arrays over the channels
    type desc_t is record
        src : word;
        dst : word;
        len : word;
        cfg : word;
    end record;
    type desc_arr is array (0 to 3) of desc_t;
    type nat_arr  is array (0 to 3) of natural;
    type pipe_arr is array (0 to 3) of std_logic_vector(2 downto 0);

    -- What a channel copies from
    type kind_t is (
        K_MEM,
        K_UART,
        K_QSPI,
        K_NFC
    );

    -- DMA ports
    signal clk      : std_logic := '0';
    signal resetn   : std_logic := '0';
    signal bus_s    : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata    : word;
    signal m_req    : std_logic;
    signal m_done   : std_logic;
    signal irq_done : std_logic;
    signal irq_err  : std_logic;
    signal evt_err  : std_logic;
    signal m_we     : std_logic_vector(3 downto 0);
    signal m_addr   : std_logic_vector(DMA_AW-1 downto 0);
    signal m_wdata  : word;
    signal m_rdata  : word := (others => '0');
    signal task_go  : std_logic_vector(3 downto 0) := "0000";
    signal evt_done : std_logic_vector(3 downto 0);
    signal ch_busy  : std_logic_vector(3 downto 0);

    -- Source flags for UART, QSPI and NFC, and flags that software takes instead of the DMA
    signal flag : std_logic_vector(1 to 3) := "000";
    signal drop : std_logic_vector(1 to 3) := "000";

    -- Largest number of arbiter wait states and of cycles between source events
    signal max_lat : natural := 0;
    signal max_gap : natural := 20;

    -- Scoreboard state that steers the stimulus
    signal act_s    : std_logic_vector(3 downto 0) := "0000";
    signal ab_s     : std_logic_vector(3 downto 0) := "0000";
    signal prog_s   : desc_arr;
    signal finished : boolean := false;
    signal cycle    : natural := 0;

    -- === Helper functions ===
    -- True for an address outside the legal windows
    function bad(a : word) return boolean is
    begin
        return a(1 downto 0) /= "00" or unsigned(a) >= DMA_OOW_BYTE
            or (unsigned(a) >= DMA_TCM_LO_BYTE and unsigned(a) <= DMA_TCM_HI_BYTE);
    end function;

    -- True when a launch must be rejected
    function illegal(d : desc_t) return boolean is
    begin
        return d.len = x"00000000" or bad(d.src) or bad(d.dst);
    end function;

    -- True for an address the DMA must not read
    function denied(a : word) return boolean is
    begin
        return (unsigned(a) >= DMA_MUTEX_LO_BYTE and unsigned(a) <= DMA_MUTEX_HI_BYTE)
            or unsigned(a) = DMA_ROUTER_CLAIM;
    end function;

    -- Data source selected by a descriptor
    function kind(d : desc_t) return kind_t is
    begin
        case d.cfg(5 downto 2) is
            when DMA_TRIG_UART => return K_UART;
            when DMA_TRIG_QSPI => return K_QSPI;
            when DMA_TRIG_NFC  => return K_NFC;
            when others        => return K_MEM;
        end case;
    end function;

begin

    -- === Clock and device under test ===
    clock_gen(clk, PERIOD);

    -- The DMA engine
    dut : entity work.DMA
        generic map (
            NCH => NCH,
            AW  => DMA_AW
        )
        port map (
            clk            => clk,
            resetn         => resetn,
            ClkMem         => clk,
            EnMemPeriph    => bus_s.en_mem,
            WEn            => bus_s.wen,
            MABPart        => bus_s.addr_periph,
            wdata          => bus_s.write_data,
            rdata_out      => rdata,
            m_req          => m_req,
            m_we           => m_we,
            m_addr         => m_addr,
            m_wdata        => m_wdata,
            m_gnt          => '0',
            m_done         => m_done,
            m_rdata        => m_rdata,
            trig_uart0_rc  => flag(1),
            trig_qspi0_rxf => flag(2),
            trig_nfc0_rxf  => flag(3),
            irq_done       => irq_done,
            irq_err        => irq_err,
            task_go        => task_go,
            evt_done       => evt_done,
            evt_err        => evt_err,
            ch_busy        => ch_busy
        );

    -- === Scoreboard ===
    -- Arbiter, data sources and checks; sampled values belong to the cycle before the edge
    model : process
        variable rand : random_gen;

        -- Expected state of the DMA
        variable prog    : desc_arr := (others => (src | dst | len | cfg => (others => '0')));
        variable cur     : desc_arr := (others => (src | dst | len | cfg => (others => '0')));
        variable active  : std_logic_vector(3 downto 0) := "0000";
        variable abort_q : std_logic_vector(3 downto 0) := "0000";
        variable done_f  : std_logic_vector(3 downto 0) := "0000";
        variable err_f   : std_logic_vector(3 downto 0) := "0000";

        -- A launch met an abort: the channel may have restarted, so its state is uncertain
        variable maybe_restart : std_logic_vector(3 downto 0) := "0000";
        variable maybe_abort   : std_logic_vector(3 downto 0) := "0000";
        variable len_unknown   : std_logic_vector(3 downto 0) := "0000";

        -- Commands on their way through the clock crossing
        variable busy_d0  : std_logic_vector(3 downto 0) := "0000";
        variable busy_d1  : std_logic_vector(3 downto 0) := "0000";
        variable busy_d2  : std_logic_vector(3 downto 0) := "0000";
        variable go_p     : pipe_arr := (others => "000");
        variable ab_p     : pipe_arr := (others => "000");
        variable cd_p     : pipe_arr := (others => "000");
        variable ce_p     : pipe_arr := (others => "000");
        variable crc_p    : std_logic_vector(2 downto 0) := "000";
        variable cr       : word := (others => '0');
        variable crc      : std_logic_vector(15 downto 0) := x"FFFF";
        variable seed_reg : std_logic_vector(15 downto 0) := x"FFFF";
        variable exp_err  : std_logic := '0';

        -- Ages in cycles, and how often a channel was passed over
        variable abort_age   : nat_arr := (others => 0);
        variable passed_over : nat_arr := (others => 0);
        variable active_age  : nat_arr := (others => 0);

        -- The ages when the request appeared
        variable req_abort  : nat_arr;
        variable req_active : nat_arr;

        -- Access in progress, and the word between its read and its write
        type arb_t is (
            A_FREE,
            A_WAIT,
            A_DONE,
            A_RELEASE
        );
        variable arb      : arb_t := A_FREE;
        variable lat      : natural := 0;
        variable h_addr   : std_logic_vector(DMA_AW-1 downto 0);
        variable h_we     : std_logic_vector(3 downto 0);
        variable h_data   : word;
        variable held     : integer range -1 to 3 := -1;
        variable held_d   : word;
        variable need_ack : std_logic_vector(3 downto 0) := "0000";

        -- The current QSPI word has reached its destination
        variable moved    : boolean := false;
        variable fold     : boolean := false;
        variable quiet    : natural := 0;
        variable timer    : nat_arr := (others => 0);
        variable flag_age : nat_arr := (others => 0);

        -- Register read in progress
        variable rd_chk  : boolean := false;
        variable rd_exp  : word;
        variable rd_alt  : word;
        variable rd_slot : natural;

        variable slot     : natural;
        variable owner    : integer;
        variable addr     : word;
        variable n_word   : natural := 0;
        variable n_abort  : natural := 0;
        variable n_err    : natural := 0;
        variable n_done   : natural := 0;
        variable n_ack    : natural := 0;
        variable n_mid    : natural := 0;

        -- Stops the run with the seed and the cycle
        procedure fail(msg : string) is
        begin
            report "DMA_RAND_TB FAIL SEED=" & integer'image(SEED) & " NCH=" & integer'image(NCH)
                & " cycle=" & integer'image(cycle) & ": " & msg severity failure;
        end procedure;

        -- Fails when a condition does not hold
        procedure chk(
            ok  : boolean;
            msg : string) is
        begin
            if not ok then fail(msg); end if;
        end procedure;

        -- Starts tracking a launched channel
        procedure launch(c : natural) is
        begin
            active(c)        := '1';
            maybe_abort(c)   := maybe_abort(c) and maybe_restart(c);
            len_unknown(c)   := '0';
            abort_q(c)       := '0';
            cur(c)           := prog(c);
            active_age(c)    := 0;
            abort_age(c)     := 0;
            passed_over(c)   := 0;
            maybe_restart(c) := '0';
        end procedure;

        -- Stops tracking a finished channel
        procedure retire(c : natural) is
        begin
            chk(need_ack(c) = '0', "channel " & integer'image(c) & " ended before the source flag was acknowledged");
            active(c)        := '0';
            len_unknown(c)   := maybe_restart(c);
            maybe_restart(c) := '0';
            if held = c then held := -1; end if;
        end procedure;

        -- The channel that owns a read of an address
        impure function reader(a : word) return integer is
        begin
            for c in 0 to NCH - 1 loop
                if active(c) = '1' and need_ack(c) = '0' and cur(c).src = a then return c; end if;
            end loop;
            return -1;
        end function;

        -- Checks a bus read and picks its data
        procedure do_read is
            variable hit_high : boolean;
        begin
            owner := reader(addr);

            -- A channel in doubt has restarted if it reads its first address
            for c in 0 to NCH - 1 loop
                if maybe_restart(c) = '1' and held = c then held := -1; end if;
                if maybe_restart(c) = '1' and addr = prog(c).src and (owner < 0 or req_abort(c) > 2) then
                    launch(c);
                    req_abort(c) := 0;
                    owner := c;
                end if;
            end loop;
            chk(held < 0, "a read started while a word was still waiting for its write");
            chk(owner >= 0, "read of " & hex(addr) & " belongs to no channel");
            chk(not denied(addr), "read of a guarded address");
            chk(req_abort(owner) < 3 or maybe_restart(owner) = '1', "an aborted channel started a new word");

            -- Strict priority, and a fair share within a class
            hit_high := cur(owner).cfg(DMA_CFG_PRIO) = '1';
            for c in 0 to NCH - 1 loop
                if c = owner then
                    passed_over(c) := 0;
                elsif active(c) = '1' and req_active(c) > 2 and req_abort(c) = 0 and kind(cur(c)) = K_MEM then
                    if cur(c).cfg(DMA_CFG_PRIO) = '1' then
                        chk(hit_high, "a low-priority channel was served before a ready high-priority one");
                    end if;
                    if (cur(c).cfg(DMA_CFG_PRIO) = '1') = hit_high then
                        passed_over(c) := passed_over(c) + 1;
                        chk(
                            passed_over(c) < NCH or maybe_restart(c) = '1',
                            "a ready channel was passed over by its own class");
                    end if;
                end if;
            end loop;

            -- Random data, and the rules of each source
            held   := owner;
            held_d := w32(rand.int(0, 65535))(15 downto 0) & w32(rand.int(0, 65535))(15 downto 0);
            case kind(cur(owner)) is
                when K_UART =>
                    chk(flag(1) = '1', "read of an empty UART");
                    flag(1)  <= '0';
                    timer(1) := rand.int(1, max_gap + 1);
                when K_QSPI =>
                    chk(flag(2) = '1' and not moved, "a QSPI word was read again after it was moved");
                when K_NFC =>
                    chk(flag(3) = '1', "NFC read without a frame");
                when K_MEM => null;
            end case;
        end procedure;

        -- Checks a bus write
        procedure do_write is
        begin
            chk(h_we = "1111", "partial write");

            -- Write of the word that was read
            if held >= 0 then
                chk(addr = cur(held).dst, "write to " & hex(addr) & " instead of " & hex(cur(held).dst));
                chk(h_data = held_d, "wrong data written");
                if cur(held).cfg(DMA_CFG_SINC) = '1' then
                    cur(held).src := std_logic_vector(unsigned(cur(held).src) + 4);
                end if;
                if cur(held).cfg(DMA_CFG_DINC) = '1' then
                    cur(held).dst := std_logic_vector(unsigned(cur(held).dst) + 4);
                end if;
                cur(held).len := std_logic_vector(unsigned(cur(held).len) - 1);
                n_word := n_word + 1;
                if kind(cur(held)) = K_QSPI then
                    moved := true;
                    need_ack(held) := '1';
                elsif kind(cur(held)) = K_NFC and cur(held).len = x"00000000" then
                    need_ack(held) := '1';
                end if;
                held := -1;
            else
                -- Clear of a source flag
                owner := -1;
                for c in 0 to NCH - 1 loop
                    if need_ack(c) = '1' then owner := c; end if;
                end loop;
                chk(owner >= 0, "write to " & hex(addr) & " without a read");
                chk(h_data = x"00000004", "acknowledge clears the wrong bits");
                need_ack(owner) := '0';
                n_ack := n_ack + 1;
                if kind(cur(owner)) = K_QSPI then
                    chk(to_integer(unsigned(addr)) = DMA_QSPI_SR_BYTE, "QSPI acknowledge address");
                    flag(2) <= '0';
                    timer(2) := rand.int(1, max_gap + 1);
                else
                    chk(to_integer(unsigned(addr)) = DMA_NFC_SR_BYTE, "NFC acknowledge address");
                    flag(3) <= '0';
                    timer(3) := rand.int(1, max_gap + 1);
                end if;
            end if;
        end procedure;

        -- Checks the outputs of this cycle against the expected state
        procedure check_outputs is
        begin
            for c in 0 to 3 loop
                if evt_done(c) = '1' then
                    n_done := n_done + 1;
                    chk(active(c) = '1', "done pulse from an idle channel");
                    chk(cur(c).len = x"00000000" and held /= c, "done before the last word was written");
                    retire(c);
                    done_f(c) := '1';
                elsif active(c) = '1' and ch_busy(c) = '0' then
                    if denied(cur(c).src) and evt_err = '1' then
                        retire(c);
                        err_f(c) := '1';
                        exp_err  := '1';
                        n_mid    := n_mid + 1;
                    else
                        chk(
                            abort_q(c) = '1' or maybe_abort(c) = '1',
                            "channel " & integer'image(c) & " stopped by itself");
                        retire(c);
                        n_abort := n_abort + 1;
                    end if;
                end if;
                chk(ch_busy(c) = (active(c) or any(go_p(c)) or (task_go(c) and cr(0))),
                    "ch_busy(" & integer'image(c) & ") is " & std_logic'image(ch_busy(c)) & " with the channel "
                    & std_logic'image(active(c)) & " and a launch pending " & bin(go_p(c)));
            end loop;
            chk(evt_err = exp_err, "evt_err is wrong");
            chk(irq_done = (any(done_f) and cr(DMA_CR_DONEIE)), "irq_done is wrong");
            chk(irq_err = (any(err_f) and cr(DMA_CR_ERRIE)), "irq_err is wrong");
            chk(m_req = '0' or any(active) = '1', "bus request while every channel is idle");
            exp_err := '0';
        end procedure;

        -- Checks the data of the last register read
        procedure check_read_data is
        begin
            if rd_chk then
                chk(
                    rdata = rd_exp or std_match(rdata, rd_alt),
                    "slot " & integer'image(rd_slot) & " reads " & hex(rdata) & ", expected " & hex(rd_exp));
            end if;
        end procedure;

        -- Predicts the data of a register read in this cycle
        procedure predict_read is
            variable ch : natural;
        begin
            slot   := to_integer(unsigned(bus_s.addr_periph));
            rd_chk := bus_s.en_mem = '0' and bus_s.wen = "1111" and slot < 20;
            if rd_chk then
                rd_slot := slot;
                rd_exp  := (others => '0');
                ch      := (slot - 2) / 4 when slot >= 2 else 0;
                if slot = DMA_SLOT_CR then
                    rd_exp := cr;
                elsif slot = DMA_SLOT_SR then
                    rd_exp(8 downto 0) := err_f & done_f & any(ch_busy);
                    rd_chk := false;
                elsif slot = DMA_SLOT_CRC then
                    rd_exp(15 downto 0) := crc;
                elsif slot < DMA_SLOT_CRC and ch < NCH then
                    case (slot - 2) mod 4 is
                        when 0      => rd_exp := prog(ch).src;
                        when 1      => rd_exp := prog(ch).dst;
                        when 2      => rd_exp := cur(ch).len;
                        when others => rd_exp := prog(ch).cfg;
                    end case;
                end if;
                rd_alt := rd_exp;

                -- The length register follows the write by a few cycles
                if slot < DMA_SLOT_CRC and slot >= 2 and (slot - 2) mod 4 = 2 and ch < NCH then
                    if maybe_restart(ch) = '1' or len_unknown(ch) = '1' then
                        rd_alt := (others => '-');
                    elsif active(ch) = '1' then
                        rd_alt := std_logic_vector(unsigned(rd_exp) + 1);
                    end if;
                end if;
                if slot = DMA_SLOT_SR then
                    rd_chk := true;
                    rd_alt(11 downto 9) := "---";
                end if;
            end if;
        end procedure;

        -- Takes the clears and aborts that act at this edge
        procedure take_commands is
        begin
            for c in 0 to NCH - 1 loop
                if cd_p(c)(2) = '1' then done_f(c) := '0'; end if;
                if ce_p(c)(2) = '1' then err_f(c)  := '0'; end if;
                if ab_p(c)(2) = '1' and active(c) = '1' then
                    abort_q(c) := '1';
                    if maybe_restart(c) = '1' then maybe_abort(c) := '1'; end if;
                end if;
                if active(c) = '1' then
                    active_age(c) := active_age(c) + 1;
                else
                    active_age(c) := 0;
                    abort_age(c) := 0;
                end if;
                if active(c) = '1' and abort_q(c) = '1' then
                    abort_age(c) := abort_age(c) + 1;
                    chk(abort_age(c) < 40 + 8 * (max_lat + 4) or maybe_restart(c) = '1', "abort never ended");
                end if;
            end loop;
        end procedure;

        -- Takes the launches; a set of a flag wins over a clear
        procedure take_launches is
        begin
            for c in 0 to NCH - 1 loop
                if go_p(c)(2) = '1' or (task_go(c) = '1' and cr(0) = '1') then
                    if illegal(prog(c)) then
                        err_f(c) := '1';
                        exp_err  := '1';
                        n_err    := n_err + 1;
                    elsif active(c) = '0' then
                        launch(c);
                    elsif abort_q(c) = '1' or maybe_abort(c) = '1' or ab_p(c) /= "000" then
                        maybe_restart(c) := '1';
                    end if;
                end if;
            end loop;
        end procedure;

        -- Adds the word that was read to the checksum, or takes a new seed
        procedure update_checksum is
        begin
            if fold then
                crc := dma_crc_word(m_rdata, crc);
            elsif crc_p(2) = '1' then
                crc := seed_reg;
            end if;
            fold := false;
        end procedure;

        -- Takes a register write of this cycle
        procedure take_write is
            variable ch : natural;
        begin
            for c in 0 to 3 loop
                go_p(c) := go_p(c)(1 downto 0) & '0';
                ab_p(c) := ab_p(c)(1 downto 0) & '0';
                cd_p(c) := cd_p(c)(1 downto 0) & '0';
                ce_p(c) := ce_p(c)(1 downto 0) & '0';
            end loop;
            crc_p := crc_p(1 downto 0) & '0';
            if bus_s.en_mem = '0' and bus_s.wen = "0000" then
                if slot = DMA_SLOT_CR then
                    cr := bus_s.write_data and x"00003001";
                    for c in 0 to NCH - 1 loop
                        go_p(c)(0) := bus_s.write_data(DMA_CR_GO0 + c) and bus_s.write_data(0) and not busy_d2(c);
                        ab_p(c)(0) := bus_s.write_data(DMA_CR_ABORT0 + c);
                    end loop;
                elsif slot = DMA_SLOT_SR then
                    for c in 0 to NCH - 1 loop
                        cd_p(c)(0) := bus_s.write_data(DMA_SR_DONE0 + c);
                        ce_p(c)(0) := bus_s.write_data(DMA_SR_ERR0 + c);
                    end loop;
                elsif slot = DMA_SLOT_CRC then
                    seed_reg := bus_s.write_data(15 downto 0);
                    crc_p(0) := '1';
                elsif slot < DMA_SLOT_CRC then
                    ch := (slot - 2) / 4;
                    case (slot - 2) mod 4 is
                        when 0      => prog(ch).src := bus_s.write_data;
                        when 1      => prog(ch).dst := bus_s.write_data;
                        when 2      => prog(ch).len := bus_s.write_data;
                        when others => prog(ch).cfg := bus_s.write_data and x"000000FF";
                    end case;
                end if;
            end if;
        end procedure;

        -- Raises and drops the flags of the data sources
        procedure run_sources is
        begin
            for s in 1 to 3 loop
                if flag(s) = '1' then
                    flag_age(s) := flag_age(s) + 1;
                    if drop(s) = '1' then
                        flag(s)  <= '0';
                        timer(s) := rand.int(1, max_gap + 1);
                    end if;
                else
                    flag_age(s) := 0;
                    if timer(s) > 0 then
                        timer(s) := timer(s) - 1;
                    else
                        flag(s) <= '1';
                        if s = 2 then moved := false; end if;
                    end if;
                end if;
            end loop;
        end procedure;

        -- Arbiter: the request must hold until done, then drop
        procedure run_arbiter is
        begin
            m_done  <= '0';
            m_rdata <= w32(rand.int(0, 65535))(15 downto 0) & x"BAD0";
            quiet   := quiet + 1;
            case arb is
                when A_FREE =>
                    if m_req = '1' then
                        h_addr := m_addr;
                        h_we := m_we;
                        h_data := m_wdata;
                        lat    := rand.int(0, max_lat);
                        req_abort  := abort_age;
                        req_active := active_age;
                        arb    := A_WAIT;
                        quiet  := 0;
                    end if;
                when A_WAIT =>
                    chk(m_req = '1', "request dropped before done");
                    chk(m_addr = h_addr and m_we = h_we and m_wdata = h_data, "request changed while waiting");
                    if lat > 0 then
                        lat := lat - 1;
                    else
                        addr := (others => '0');
                        addr(DMA_AW+1 downto 2) := h_addr;
                        if h_we = "0000" then
                            do_read;
                            m_rdata <= held_d;
                        else
                            do_write;
                        end if;
                        m_done <= '1';
                        arb    := A_DONE;
                    end if;
                    quiet := 0;
                when A_DONE =>
                    chk(
                        m_req = '1' and m_addr = h_addr and m_we = h_we and m_wdata = h_data,
                        "request changed at done");
                    fold := false;
                    arb  := A_RELEASE;
                when A_RELEASE =>
                    if m_req = '0' then arb := A_FREE; end if;
                    chk(quiet < 4, "request not released after done");
            end case;

            -- The checksum takes the word at the end of the done cycle
            if arb = A_DONE and h_we = "0000" and held >= 0 then
                fold := cur(held).cfg(DMA_CFG_CRCEN) = '1';
            end if;
        end procedure;

        -- A channel that can move must move
        procedure check_progress is
            variable k : natural;
        begin
            if quiet > 30 then
                for c in 0 to NCH - 1 loop
                    if active(c) = '1' and active_age(c) > 30 and any(ch_busy) = '1' then
                        k := kind_t'pos(kind(cur(c)));
                        chk(k > 0 and flag_age(k) < 30, "channel " & integer'image(c) & " is stuck");
                    end if;
                end loop;
            end if;
        end procedure;

    begin
        rand.seed(SEED, 7919);
        m_done <= '0';
        wait until resetn = '1';
        loop
            wait until rising_edge(clk);
            exit when finished;
            cycle <= cycle + 1;

            -- This cycle against the expected state
            check_outputs;
            check_read_data;
            predict_read;

            -- Changes at this edge
            take_commands;
            busy_d0 := active;
            take_launches;
            update_checksum;
            take_write;

            -- The register side sees the busy state two cycles late
            busy_d2 := busy_d1;
            busy_d1 := busy_d0;

            -- Data sources and bus
            run_sources;
            run_arbiter;
            check_progress;

            -- State for the stimulus
            act_s <= active;
            for c in 0 to 3 loop
                ab_s(c) <= abort_q(c) or any(ab_p(c)) or maybe_restart(c);
            end loop;
            prog_s <= prog;
        end loop;

        -- The run must have covered every case
        chk(n_word > 0 and n_done > 0 and n_abort > 0 and n_err > 0, "the stimulus missed a case");
        if NCH = 4 then
            chk(n_ack > 0 and n_mid > 0, "the stimulus missed a paced or guarded case");
        end if;
        report "SEED=" & integer'image(SEED) & " cycles=" & integer'image(cycle) & " words=" & integer'image(n_word)
            & " done=" & integer'image(n_done) & " aborts=" & integer'image(n_abort)
            & " rejects=" & integer'image(n_err)
            & " guard stops=" & integer'image(n_mid) & " acks=" & integer'image(n_ack);
        report "DMA_RAND_TB: ALL CHECKS PASSED";
        stop;
        wait;
    end process;

    -- === Random stimulus ===
    -- Delay sweeps, rejected launches, then random operations
    stim : process
        variable rand : random_gen;

        -- Percent chance of a launch task in each cycle
        variable p_task : natural := 0;

        -- Channels whose descriptor is not ready for a random launch
        variable guard : std_logic_vector(3 downto 0) := "1111";
        variable ie    : word := x"00003001";

        -- One cycle, from falling edge to falling edge
        procedure tick is
            variable t : natural;
        begin
            task_go <= "0000";
            if p_task > 0 and rand.chance(p_task) then
                t := rand.int(0, NCH - 1);

                -- A launch that meets an abort can be tracked only on a copy that moves both addresses
                if guard(t) = '0' and (ab_s(t) = '0' or prog_s(t).cfg(5 downto 0) = "000011") then
                    task_go(t) <= '1';
                end if;
            end if;
            wait until falling_edge(clk);
            task_go <= "0000";
        end procedure;

        -- Waits n cycles
        procedure idle(n : natural) is
        begin
            for i in 1 to n loop tick; end loop;
        end procedure;

        -- Writes one register, or reads it with all lanes off
        procedure wr(
            slot  : natural;
            data  : word;
            lanes : std_logic_vector(3 downto 0) := "0000") is
        begin
            bus_s <= (
                en_mem      => '0',
                wen         => lanes,
                addr_periph => std_logic_vector(to_unsigned(slot, 6)),
                write_data  => data
            );
            tick;
            bus_s <= PERIPH_BUS_IDLE;
        end procedure;

        -- Reads one register; the scoreboard checks the data
        procedure rd(slot : natural) is
        begin
            wr(slot, x"FFFFFFFF", "1111");
        end procedure;

        -- Drives launch tasks for one cycle, without a random launch
        procedure pulse_task(mask : std_logic_vector(3 downto 0)) is
        begin
            task_go <= mask;
            wait until falling_edge(clk);
            task_go <= "0000";
        end procedure;

        -- Sends launches and aborts; the wait keeps the spacing of the real arbiter
        procedure cmd(
            go : std_logic_vector(3 downto 0);
            ab : std_logic_vector(3 downto 0)) is
        begin
            wr(DMA_SLOT_CR, ie or w32(to_integer(unsigned(go)) * 2 + to_integer(unsigned(ab)) * 32));
            idle(3);
        end procedure;

        -- Mask with only channel ch set
        function one(ch : natural) return std_logic_vector is
            variable v : std_logic_vector(3 downto 0) := "0000";
        begin
            v(ch) := '1';
            return v;
        end function;

        -- Data source paired with a channel for this seed
        impure function kind_of(ch : natural) return kind_t is
        begin
            return kind_t'val((ch + SEED) mod 4);
        end function;

        -- Random descriptor for a channel
        impure function mk(
            ch    : natural;
            paced : boolean;
            len   : word) return desc_t is
            variable r  : desc_t;
            variable kd : kind_t := K_MEM;
        begin
            if paced then kd := kind_of(ch); end if;
            r.len := len;
            r.dst := w32(16#11000# + ch * 16#2000# + 4 * rand.int(0, 63));
            r.src := w32(16#10000# + ch * 16#2000# + 4 * rand.int(0, 63));
            r.cfg := w32(rand.int(0, 3) + 64 * rand.int(0, 3));
            case kd is
                when K_UART =>
                    r.src := w32(DMA_UART_RX_BYTE);
                    r.cfg(5 downto 2) := DMA_TRIG_UART;
                    r.cfg(0) := '0';
                when K_QSPI =>
                    r.src := w32(DMA_QSPI_RX_BYTE);
                    r.cfg(5 downto 2) := DMA_TRIG_QSPI;
                    r.cfg(0) := '0';
                when K_NFC  =>
                    r.src := w32(DMA_NFC_DATA_BYTE);
                    r.cfg(5 downto 2) := DMA_TRIG_NFC;
                    r.cfg(0) := '0';
                when K_MEM  => null;
            end case;
            return r;
        end function;

        -- Waits for a channel to end, and aborts it if it takes too long
        procedure wait_idle(ch : natural) is
            variable n : natural := 0;
        begin
            while act_s(ch) = '1' or ch_busy(ch) = '1' loop
                tick;
                n := n + 1;
                if n > 400 + 60 * max_lat + 20 * max_gap and n mod 64 = 0 then cmd("0000", one(ch)); end if;
                assert n < 100000 report "DMA_RAND_TB FAIL SEED=" & integer'image(SEED) & ": channel never ended"
                    severity failure;
            end loop;
            idle(4);
        end procedure;

        -- Programs a channel, and allows random launches only if they are safe
        procedure program(
            ch  : natural;
            dsc : desc_t) is
        begin
            guard(ch) := '1';
            if ab_s(ch) = '1' then wait_idle(ch); end if;
            wr(dma_ch_slot(ch, 0), dsc.src);
            idle(rand.int(0, 1));
            wr(dma_ch_slot(ch, 1), dsc.dst);
            idle(rand.int(0, 1));
            wr(dma_ch_slot(ch, 2), dsc.len);
            idle(rand.int(0, 1));
            wr(dma_ch_slot(ch, 3), dsc.cfg);
            tick;
            if not illegal(dsc) and not (dsc.cfg(0) = '1' and unsigned(dsc.src) < 16#8000#) then
                guard(ch) := '0';
            end if;
        end procedure;

        -- Lets every channel finish, then reads every register
        procedure drain is
        begin
            p_task := 0;
            for ch in 0 to NCH - 1 loop wait_idle(ch); end loop;
            for s in 0 to 19 loop rd(s); end loop;
            tick;
        end procedure;

        -- Rejected descriptor, then back to a legal one
        procedure bad_launch(ch : natural) is
            variable b : desc_t := mk(ch, false, w32(rand.int(1, 4)));
        begin
            wait_idle(ch);
            guard(ch) := '1';
            wait_idle(ch);
            case rand.int(0, 9) is
                when 0      => b.len := w32(0);
                when 1      => b.src(1 downto 0) := "01";
                when 2      => b.src(1 downto 0) := "10";
                when 3      => b.dst(1 downto 0) := "10";
                when 4      => b.src := w32(DMA_OOW_BYTE);
                when 5      => b.dst := w32(DMA_OOW_BYTE);
                when 6      => b.src := w32(DMA_TCM_LO_BYTE);
                when 7      => b.dst := w32(DMA_TCM_HI_BYTE - 3);
                when 8      => b.src := x"80000000";
                when others => b.dst := w32(DMA_TCM_LO_BYTE);
            end case;
            program(ch, b);
            if rand.chance(50) then
                cmd(one(ch), "0000");
            else
                pulse_task(one(ch));
            end if;
            idle(rand.int(0, 3));
            rd(DMA_SLOT_SR);
            idle(4);
            program(ch, mk(ch, false, w32(1)));
        end procedure;

        -- Copy that runs up to, into or just past a protected address
        procedure guard_walk(ch : natural) is
            type addr_arr is array (0 to 5) of natural;
            constant A : addr_arr := (16#5FF8#, 16#6000#, 16#6100#, 16#77FC#, 16#7800#, 16#7804#);
            variable g : desc_t := mk(ch, false, w32(rand.int(1, 4)));
        begin
            wait_idle(ch);
            guard(ch) := '1';
            wait_idle(ch);
            g.src    := w32(A(rand.int(0, 5)));
            g.cfg(0) := '1';
            program(ch, g);
            cmd(one(ch), "0000");
            wait_idle(ch);
            program(ch, mk(ch, false, w32(1)));
        end procedure;

        -- Random length, mostly short
        impure function rand_len return word is
        begin
            case rand.int(0, 19) is
                when 0      => return x"FFFFFFFF";
                when 1      => return x"80000000";
                when 2 | 3  => return w32(rand.int(5, 40));
                when others => return w32(rand.int(1, 4));
            end case;
        end function;

        -- One launch with a second command dly cycles later
        procedure sweep(
            ch    : natural;
            paced : boolean;
            len   : natural;
            dly   : natural;
            what  : natural) is
        begin
            drain;
            program(ch, mk(ch, paced, w32(len)));
            wr(DMA_SLOT_CR, ie or w32(2 * 2**ch));
            idle(dly);
            case what is
                when 0 => cmd("0000", one(ch));
                when 1 => pulse_task(one(ch));
                when 2 => wr(DMA_SLOT_SR, x"000001FE");
                when 3 => if dly >= 3 then cmd(one(ch), "0000"); end if;
                when others =>
                    cmd("0000", one(ch));
                    if prog_s(ch).cfg(5 downto 0) = "000011" then
                        pulse_task(one(ch));
                    else
                        pulse_task("0000");
                    end if;
            end case;
        end procedure;

        -- Second command at every cycle around the end of a copy
        procedure test_sweeps is
        begin
            for lat in 0 to 1 loop
                max_lat <= 3 * lat;
                max_gap <= 2 + 8 * lat;
                for ch in 0 to NCH - 1 loop
                    for what in 0 to 4 loop
                        for dly in 0 to 36 loop
                            sweep(ch, kind_of(ch) /= K_MEM, 1 + dly mod 2, dly, what);
                        end loop;
                    end loop;
                end loop;
            end loop;
        end procedure;

        -- Rejected launches on all channels, protected reads on the memory channels
        procedure test_rejects is
        begin
            for ch in 0 to NCH - 1 loop
                for i in 1 to 6 loop
                    bad_launch(ch);
                    if kind_of(ch) = K_MEM then guard_walk(ch); end if;
                end loop;
            end loop;
        end procedure;

        -- New timing of the arbiter, the sources and the launch tasks
        procedure new_timing is
        begin
            drain;
            case rand.int(0, 4) is
                when 0      => max_lat <= 0;
                when 1      => max_lat <= 1;
                when 2      => max_lat <= 3;
                when 3      => max_lat <= 15;
                when others => max_lat <= 40;
            end case;
            max_gap <= 2 ** rand.int(0, 7);
            p_task  := rand.int(0, 2) * 8;
            tick;
        end procedure;

        -- One random operation, then a random pause
        procedure random_op is
            variable c : natural := rand.int(0, NCH - 1);
            variable k : natural;
        begin
            case rand.int(0, 19) is
                -- Program and launch
                when 0 to 4 =>
                    program(c, mk(c, rand.chance(60), rand_len));
                    if rand.chance(80) then cmd(one(c), "0000"); end if;

                -- Launch any set of channels as they are
                when 5 | 6 =>
                    cmd(std_logic_vector(to_unsigned(rand.int(0, 15), 4)) and not guard, "0000");

                -- Abort
                when 7 | 8 | 9 =>
                    cmd("0000", one(c));

                -- Launches and aborts together
                when 10 =>
                    cmd(std_logic_vector(to_unsigned(rand.int(0, 15), 4)) and not guard,
                        std_logic_vector(to_unsigned(rand.int(0, 15), 4)));

                -- Clear status flags
                when 11 | 12 =>
                    wr(DMA_SLOT_SR, w32(rand.int(0, 255) * 2));

                -- Interrupt enables, or a launch while disabled
                when 13 =>
                    ie := w32(1 + 4096 * rand.int(0, 3));
                    if rand.chance(30) then
                        wr(DMA_SLOT_CR, w32(16#1E#));
                        idle(rand.int(0, 4));
                    end if;
                    wr(DMA_SLOT_CR, ie);

                -- Rejected launch
                when 14 =>
                    if rand.chance(30) then bad_launch(c); end if;

                -- Protected read
                when 15 =>
                    if rand.chance(30) and kind_of(c) = K_MEM then guard_walk(c); end if;

                -- Checksum seed
                when 16 =>
                    wr(DMA_SLOT_CRC, w32(rand.int(0, 65535)));

                -- Software takes the data of an idle source
                when 17 =>
                    k := kind_t'pos(kind_of(c));
                    if k > 0 and act_s(c) = '0' and ch_busy(c) = '0' and p_task = 0 then
                        drop(k) <= '1';
                        tick;
                        drop(k) <= '0';
                        idle(5);
                    end if;

                -- Register reads
                when others =>
                    for i in 0 to rand.int(0, 3) loop rd(rand.int(0, 19)); end loop;
            end case;
            idle(rand.int(0, 1) * rand.int(0, 12));
        end procedure;

    begin
        rand.seed(SEED, 104729);
        wait for 10 * PERIOD;

        -- Reset and first legal descriptors
        wait until falling_edge(clk);
        resetn <= '1';
        idle(4);
        wr(DMA_SLOT_CR, ie);
        for ch in 0 to NCH - 1 loop program(ch, mk(ch, false, w32(1))); end loop;

        -- Directed sweeps, then random operations
        test_sweeps;
        test_rejects;
        for op in 1 to NOPS loop
            if op mod 200 = 1 then new_timing; end if;
            random_op;
        end loop;

        drain;
        finished <= true;
        wait;
    end process;

end architecture sim;
