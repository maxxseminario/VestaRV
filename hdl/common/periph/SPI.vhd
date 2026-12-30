-- VestaRV: SPI controller
-- Master and slave SPI; ENABLE_EXTENDED_MEM adds a flash execute-in-place read port. en_mem and wen are active-low.
-- The slave is oversampled on clk, so SCK never clocks a flop and must stay at or below PCLK_HZ / 8.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library work;
use work.constants.all;
use work.spi_regs_pkg.all;

entity SPI is
    generic (
        -- Optional flash port and clock-rate limits
        ENABLE_EXTENDED_MEM : boolean := false;
        PCLK_HZ             : natural := 24000000;
        SCK_SLAVE_MAX_HZ    : natural := 3000000
    );
    port (
        -- Clocks and reset
        clk             : in  std_logic;
        mclk            : in  std_logic;
        resetn          : in  std_logic;

        -- Interrupts
        irq_tc          : out std_logic;
        irq_te          : out std_logic;

        -- Register bus
        clk_mem         : in  std_logic;
        en_mem          : in  std_logic;
        wen             : in  std_logic_vector(3 downto 0);
        write_data      : in  std_logic_vector(31 downto 0);
        read_data       : out std_logic_vector(31 downto 0);
        addr_periph     : in  std_logic_vector(7 downto 2);

        -- Slave chip select
        cs_in           : in  std_logic;

        -- SCK pin
        sck_in          : in  std_logic;
        sck_out         : out std_logic;
        sck_dir         : out std_logic;
        sck_ren         : out std_logic;
        sck_ren_in      : in  std_logic;

        -- MOSI pin
        mosi_in         : in  std_logic;
        mosi_out        : out std_logic;
        mosi_dir        : out std_logic;
        mosi_ren        : out std_logic;
        mosi_ren_in     : in  std_logic;

        -- MISO pin
        miso_in         : in  std_logic;
        miso_out        : out std_logic;
        miso_dir        : out std_logic;
        miso_ren        : out std_logic;
        miso_ren_in     : in  std_logic;

        -- Flash execute-in-place port
        en_mem_flash    : in  std_logic;
        clk_mem_flash   : in  std_logic;
        mab             : in  std_logic_vector(31 downto 0);
        rdata_flash     : out std_logic_vector(31 downto 0);
        disable_clk_cpu : out std_logic;

        -- Flash chip-select pin
        cs_flash_out    : out std_logic;
        cs_flash_dir    : out std_logic;
        cs_flash_ren    : out std_logic
    );
end entity SPI;

architecture behavioral of SPI is

    -- === Constants ===
    -- Slowest clk allowed relative to a slave SCK
    constant MIN_PCLK_PER_SCK : natural := 8;

    -- === Functions ===
    -- Read behavior of the flash offset register
    function fosRdThru return std_logic_vector is
        variable r : std_logic_vector(0 to NWORDS-1) := (others => '0');
    begin
        if not ENABLE_EXTENDED_MEM then
            r(RegSlotSPIxFOS) := '1';
        end if;
        return r;
    end function;

    constant SPI_RDTHRU : std_logic_vector(0 to NWORDS-1) := fosRdThru;

    -- Right-aligns the 8, 16 or 32-bit frame held at the top or bottom of v, then optionally swaps its bytes.
    function align(
        v      : std_logic_vector(31 downto 0);
        at_top : std_logic;
        swap   : std_logic;
        dl     : std_logic_vector(1 downto 0))
        return std_logic_vector is
        variable r : std_logic_vector(31 downto 0) := v;
    begin
        case dl is
            when "00" =>
                if at_top = '1' then
                    r := x"000000" & v(31 downto 24);
                else
                    r := x"000000" & v(7 downto 0);
                end if;
            when "01" =>
                if at_top = '1' then
                    r := x"0000" & v(31 downto 16);
                else
                    r := x"0000" & v(15 downto 0);
                end if;
                if swap = '1' then
                    r := x"0000" & r(7 downto 0) & r(15 downto 8);
                end if;
            when others =>
                if swap = '1' then
                    r := v(7 downto 0) & v(15 downto 8) & v(23 downto 16) & v(31 downto 24);
                end if;
        end case;
        return r;
    end function;

    -- === Signal declarations ===
    -- Register file
    signal regs_q     : reg_arr_t;
    signal hw_rd_s    : reg_arr_t;
    signal acc_s      : std_logic_vector(0 to NWORDS-1);
    signal wrh_s      : std_logic_vector(0 to NWORDS-1);
    signal rd_str     : std_logic_vector(0 to NWORDS-1);
    signal wr_str     : std_logic_vector(0 to NWORDS-1);
    signal sr_rd      : std_logic_vector(31 downto 0);
    signal SPIxSR_mem : std_logic_vector(2 downto 0);
    signal SPIxTX     : std_logic_vector(31 downto 0);
    signal SPIxRX_mem : std_logic_vector(31 downto 0);
    signal SPIxFOS    : std_logic_vector(23 downto 0);

    -- Control register fields
    signal spi_fen   : std_logic;
    signal spi_mode  : std_logic;
    signal spi_en    : std_logic;
    signal spi_tx_sb : std_logic;
    signal spi_rx_sb : std_logic;
    signal spi_msb   : std_logic;
    signal spi_tcie  : std_logic;
    signal spi_teie  : std_logic;
    signal spi_cpol  : std_logic;
    signal spi_cpha  : std_logic;
    signal spi_br    : std_logic_vector(7 downto 0);
    signal spi_dl    : std_logic_vector(1 downto 0);

    -- Status
    signal spi_busy  : std_logic;
    signal spi_tcif  : std_logic;
    signal spi_txeif : std_logic;

    -- Baud clock
    signal en_clk_baud_src : std_logic;
    signal clk_baud_src    : std_logic;
    signal en_clk_baud     : std_logic;
    signal clk_baud        : std_logic;
    signal baud_counter    : std_logic_vector(7 downto 0);

    -- Master mode
    signal tx_data_align   : std_logic_vector(31 downto 0);
    signal m_rx_data_align : std_logic_vector(31 downto 0);
    signal start_tx        : std_logic;
    signal clr_start_tx    : std_logic;
    signal start_go        : std_logic;
    signal start_q         : std_logic_vector(0 downto 0);
    signal tx_in_progress  : std_logic;
    signal sck             : std_logic;
    signal m_len           : std_logic_vector(1 downto 0);
    signal m_counter       : std_logic_vector(5 downto 0);
    signal m_spi_teif      : std_logic;
    signal m_rx_tgl        : std_logic;
    signal m_tx_sreg       : std_logic_vector(31 downto 0);
    signal m_rx_sreg       : std_logic_vector(31 downto 0);
    signal m_SPIxRX        : std_logic_vector(31 downto 0);

    -- Slave mode
    signal slv_sync_d  : std_logic_vector(2 downto 0);
    signal slv_sync_q  : std_logic_vector(2 downto 0);
    signal cs_s        : std_logic;
    signal mosi_s      : std_logic;
    signal sck_slave   : std_logic;
    signal sck_slave_d : std_logic;
    signal sck_lead    : std_logic;
    signal sck_trail   : std_logic;
    signal s_counter   : std_logic_vector(5 downto 0);
    signal s_spi_teif  : std_logic;
    signal s_gap       : std_logic;
    signal s_rx_tgl    : std_logic;
    signal s_tx_sreg   : std_logic_vector(31 downto 0);
    signal s_rx_sreg   : std_logic_vector(31 downto 0);
    signal s_rx_hold   : std_logic_vector(31 downto 0);
    signal s_SPIxRX    : std_logic_vector(31 downto 0);

    -- Status and data crossing into the bus domain
    signal sr_sync_d     : std_logic_vector(1 downto 0);
    signal sr_sync_q     : std_logic_vector(1 downto 0);
    signal rx_tgl_d      : std_logic_vector(1 downto 0);
    signal rx_tgl_q      : std_logic_vector(1 downto 0);
    signal m_rx_prev     : std_logic;
    signal s_rx_prev     : std_logic;
    signal rx_done       : std_logic;
    signal teif_clr_pipe : std_logic_vector(1 downto 0);
    signal teif_shadow   : std_logic;
    signal clr_teif_now  : std_logic;
    signal clr_spi_tcif  : std_logic;
    signal clr_spi_teif  : std_logic;
    signal busy_pend     : std_logic;
    signal busy_pend_d   : std_logic;

    -- Flash read state machine
    type FlashState_t is (
        FlashStateCSHigh,
        FlashStateSendCmd,
        FlashStateWaitCmd,
        FlashStateAddr,
        FlashStateRead,
        FlashStateIdle
    );
    signal FlashState             : FlashState_t;
    signal ClkFlash               : std_logic;
    signal FlashActive            : std_logic;
    signal FlashCs                : std_logic;
    signal FlashDelay             : std_logic_vector(1 downto 0);
    signal NextMAB                : std_logic_vector(23 downto 2);
    signal StartTXFlash           : std_logic;
    signal FlashDL                : std_logic;
    signal TXDataFlash            : std_logic_vector(31 downto 0);
    signal FlashResetn            : std_logic;
    signal FlashReq               : std_logic_vector(0 downto 0);
    signal FlashReq_s2            : std_logic_vector(0 downto 0);
    signal FlashAck               : std_logic_vector(0 downto 0);
    signal FlashAck_s2            : std_logic_vector(0 downto 0);
    signal FlashAck_s3            : std_logic;
    signal ClearFlashActive       : std_logic;

begin

    -- === Generic checks ===
    assert PCLK_HZ >= MIN_PCLK_PER_SCK * SCK_SLAVE_MAX_HZ
        report "SPI: peripheral clock " & integer'image(PCLK_HZ)
               & " Hz is below the " & integer'image(MIN_PCLK_PER_SCK)
               & "x minimum for SCK_SLAVE_MAX_HZ " & integer'image(SCK_SLAVE_MAX_HZ)
               & " Hz; the oversampled slave cannot follow that master."
        severity failure;

    -- === Registers and outputs ===
    -- Register fields
    spi_fen   <= regs_q(RegSlotSPIxCR)(SPIFEN_LSB) when ENABLE_EXTENDED_MEM else '0';
    spi_mode  <= regs_q(RegSlotSPIxCR)(SPISM_LSB);
    spi_tx_sb <= regs_q(RegSlotSPIxCR)(SPITXSB_LSB);
    spi_rx_sb <= regs_q(RegSlotSPIxCR)(SPIRXSB_LSB);
    spi_br    <= regs_q(RegSlotSPIxCR)(SPIBR_MSB downto SPIBR_LSB);
    spi_en    <= regs_q(RegSlotSPIxCR)(SPIEN_LSB);
    spi_msb   <= regs_q(RegSlotSPIxCR)(SPIMSB_LSB);
    spi_tcie  <= regs_q(RegSlotSPIxCR)(SPITCIE_LSB);
    spi_teie  <= regs_q(RegSlotSPIxCR)(SPITEIE_LSB);
    spi_dl    <= regs_q(RegSlotSPIxCR)(SPIDL_MSB downto SPIDL_LSB);
    spi_cpol  <= regs_q(RegSlotSPIxCR)(SPICPOL_LSB);
    spi_cpha  <= regs_q(RegSlotSPIxCR)(SPICPHA_LSB);
    SPIxTX    <= regs_q(RegSlotSPIxTX)(SPITX_MSB downto SPITX_LSB);
    SPIxFOS   <= regs_q(RegSlotSPIxFOS)(SPIFOS_MSB downto SPIFOS_LSB);

    -- Pin outputs and directions
    sck_out  <= sck xor spi_cpol;
    sck_dir  <= '1' when spi_mode = '0' else '0';
    sck_ren  <= sck_ren_in;
    mosi_out <= m_tx_sreg(0);
    mosi_dir <= '1' when spi_mode = '0' else '0';
    mosi_ren <= mosi_ren_in;
    miso_out <= s_tx_sreg(0);
    miso_dir <= '0' when spi_mode = '0' or cs_in = '1' or spi_en = '0' else '1';
    miso_ren <= miso_ren_in;

    -- Status and interrupts
    -- start_q covers the launch, where tx_in_progress rises and start_tx is cleared at the same edge.
    spi_busy  <= (tx_in_progress or start_tx or start_q(0) or StartTXFlash) when spi_mode = '0' else not cs_in;
    spi_txeif <= m_spi_teif or s_spi_teif;
    irq_tc    <= '1' when spi_tcie = '1' and spi_tcif = '1' else '0';
    irq_te    <= '1' when spi_teie = '1' and spi_txeif = '1' else '0';

    -- === Baud clock ===
    -- Source clock for the baud counter
    en_clk_baud_src <= spi_en and (tx_in_progress or start_go or StartTXFlash) and not spi_mode;

    cg_clk_baud_src: entity work.ClkGate
        port map (
            ClkIn  => not clk,
            En     => en_clk_baud_src,
            ClkOut => clk_baud_src
        );

    -- Divides the clock by the baud setting
    baud_cntr_proc: process(
        clk_baud_src,
        resetn,
        spi_en)
    begin
        if resetn = '0' or spi_en = '0' then
            baud_counter <= (others => '0');
        elsif rising_edge(clk_baud_src) then
            if baud_counter = "00000000" then
                baud_counter <= spi_br;
            else
                baud_counter <= std_logic_vector(unsigned(baud_counter) - 1);
            end if;
        end if;
    end process;

    -- Serial clock for the master
    en_clk_baud <= '1' when baud_counter = "00000000" and en_clk_baud_src = '1' else '0';

    cg_clk_baud: entity work.ClkGate
        port map (
            ClkIn  => not clk,
            En     => en_clk_baud,
            ClkOut => clk_baud
        );

    -- === Data alignment ===
    -- Frames shift LSB first, so MSB-first frames are bit-reversed, which also moves them to the other end of the word.
    tx_data_align   <= reverse_slv_order(TXDataFlash) when spi_fen = '1' else
                       align(reverse_slv_order(SPIxTX), '1', spi_tx_sb, spi_dl) when spi_msb = '1' else
                       align(SPIxTX, '0', spi_tx_sb, spi_dl);
    m_rx_data_align <= align(reverse_slv_order(m_rx_sreg), '0', spi_rx_sb, spi_dl) when spi_msb = '1' else
                       align(m_rx_sreg, '1', spi_rx_sb, spi_dl);
    s_SPIxRX        <= align(reverse_slv_order(s_rx_hold), '0', spi_rx_sb, spi_dl) when spi_msb = '1' else
                       align(s_rx_hold, '1', spi_rx_sb, spi_dl);

    -- Frame length, chosen by the flash reader when it is enabled
    m_len <= spi_dl when spi_fen = '0' else FlashDL & '0';

    -- === Master mode ===
    -- clr_start_tx ends start_go at once, before start_q has followed.
    u_sync_start_tx : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => start_tx,
            q      => start_q
        );

    start_go <= start_tx and start_q(0);

    -- Shifts frames out on MOSI and in from MISO
    -- sck is low between frames whatever the polarity, so no idle condition has to load it while a frame starts.
    master_shift_proc: process(
        resetn,
        clk_baud,
        spi_en,
        spi_mode,
        clr_spi_teif)
        variable load : boolean;
    begin
        if resetn = '0' or spi_en = '0' or spi_mode = '1' then
            tx_in_progress <= '0';
            clr_start_tx   <= '0';
            sck            <= '0';
            m_tx_sreg      <= (others => '0');
            m_rx_sreg      <= (others => '0');
        elsif rising_edge(clk_baud) then
            clr_start_tx <= '0';
            -- Not at the load: a word written while clr_start_tx is still high would be lost.
            if clr_start_tx = '1' and spi_fen = '0' then
                m_spi_teif <= '1';
            end if;
            load := (tx_in_progress = '0' or m_counter = "000000") and (start_go = '1' or StartTXFlash = '1');

            -- First clock of a transfer
            if tx_in_progress = '0' then
                if load then
                    tx_in_progress <= '1';
                    if spi_cpha = '1' then
                        sck <= not sck;
                    end if;
                end if;
            else
                if m_counter /= "000000" or load or spi_cpha = '0' then
                    sck <= not sck;
                end if;

                -- Shift out and sample on alternate edges
                if m_counter(0) = '0' then
                    m_tx_sreg <= '0' & m_tx_sreg(31 downto 1);
                else
                    m_rx_sreg <= miso_in & m_rx_sreg(31 downto 1);
                end if;

                -- End of a frame
                if m_counter = "000000" then
                    m_SPIxRX <= m_rx_data_align;
                    m_rx_tgl <= not m_rx_tgl;
                    if not load then
                        tx_in_progress <= '0';
                        sck            <= '0';
                    end if;
                else
                    m_counter <= std_logic_vector(unsigned(m_counter) - 1);
                end if;
            end if;

            -- Load the next frame
            if load then
                clr_start_tx <= '1';
                m_tx_sreg    <= tx_data_align;
                case m_len is
                    when "00"   => m_counter <= "001111";
                    when "01"   => m_counter <= "011111";
                    when "10"   => m_counter <= "111111";
                    when others => null;
                end case;
            end if;
        end if;

        if resetn = '0' or clr_spi_teif = '1' or spi_en = '0' or spi_mode = '1' then
            m_spi_teif <= '0';
        end if;
        if resetn = '0' then
            m_rx_tgl <= '0';
        end if;
    end process;

    -- === Slave mode ===
    -- Synchronizes the slave pins
    slv_sync_d <= cs_in & sck_in & mosi_in;

    u_sync_slave_pins : entity work.sync
        generic map (
            WIDTH   => 3,
            DEPTH   => 2,
            RST_VAL => "100"
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => slv_sync_d,
            q      => slv_sync_q
        );

    cs_s      <= slv_sync_q(2);
    sck_slave <= slv_sync_q(1) xor spi_cpol;
    mosi_s    <= slv_sync_q(0);

    -- Finds SCK edges
    sck_edge_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            sck_slave_d <= '0';
        elsif rising_edge(clk) then
            sck_slave_d <= sck_slave;
        end if;
    end process;

    sck_lead  <= sck_slave and not sck_slave_d;
    sck_trail <= not sck_slave and sck_slave_d;

    -- Shifts data out on MISO
    slave_tx_proc: process(
        resetn,
        spi_mode,
        spi_en,
        clk)
    begin
        if resetn = '0' or spi_en = '0' or spi_mode = '0' then
            s_tx_sreg <= (others => '0');
        elsif rising_edge(clk) then
            if s_counter = "000000" then
                s_tx_sreg <= tx_data_align;
            elsif sck_lead = '1' then
                s_tx_sreg <= '0' & s_tx_sreg(31 downto 1);
            end if;
        end if;
    end process;

    -- Transmit-empty flag of the slave
    slave_teif_proc: process(
        clk,
        resetn,
        clr_spi_teif,
        spi_en,
        spi_mode)
    begin
        if resetn = '0' or clr_spi_teif = '1' or spi_en = '0' or spi_mode = '0' then
            s_spi_teif <= '0';
        elsif rising_edge(clk) then
            if s_gap = '1' then
                s_spi_teif <= '1';
            end if;
        end if;
    end process;

    -- Shifts data in from MOSI and counts bits
    slave_rx_proc: process(
        resetn,
        spi_en,
        spi_mode,
        cs_s,
        clk)
        variable last_bit : boolean;
    begin
        if resetn = '0' or spi_en = '0' or spi_mode = '0' or cs_s = '1' then
            s_counter <= (others => '0');
            s_rx_sreg <= (others => '0');
            s_gap     <= '1';
        elsif rising_edge(clk) then
            if sck_trail = '1' then
                case spi_dl is
                    when "00"   => last_bit := s_counter = "000111";
                    when "01"   => last_bit := s_counter = "001111";
                    when "10"   => last_bit := s_counter = "011111";
                    when others => last_bit := false;
                end case;
                s_rx_sreg <= mosi_s & s_rx_sreg(31 downto 1);
                if last_bit then
                    s_counter <= (others => '0');
                    s_gap     <= '1';
                    s_rx_hold <= mosi_s & s_rx_sreg(31 downto 1);
                    s_rx_tgl  <= not s_rx_tgl;
                else
                    s_counter <= std_logic_vector(unsigned(s_counter) + 1);
                    s_gap     <= '0';
                end if;
            end if;
        end if;

        if resetn = '0' or spi_en = '0' or spi_mode = '0' then
            s_rx_hold <= (others => '0');
        end if;
        if resetn = '0' then
            s_rx_tgl <= '0';
        end if;
    end process;

    -- === Flash execute-in-place ===
    gen_flash: if ENABLE_EXTENDED_MEM generate
        FlashResetn <= resetn and spi_en and spi_fen;

        -- A read starts when FlashReq toggles and is done when FlashAck follows it
        flash_req_proc: process(clk_mem_flash, FlashResetn)
        begin
            if FlashResetn = '0' then
                FlashReq <= "0";
            elsif rising_edge(clk_mem_flash) then
                if en_mem_flash = '0' and FlashActive = '0' and ClearFlashActive = '0' then
                    FlashReq <= not FlashReq;
                end if;
            end if;
        end process;

        -- Start toggle into the flash clock domain
        u_sync_FlashReq : entity work.sync
            generic map (
                WIDTH => 1,
                DEPTH => 2
            )
            port map (
                clk    => ClkFlash,
                areset => FlashResetn,
                d      => FlashReq,
                q      => FlashReq_s2
            );

        -- Done toggle into the CPU clock domain
        u_sync_FlashAck : entity work.sync
            generic map (
                WIDTH => 1,
                DEPTH => 2
            )
            port map (
                clk    => mclk,
                areset => FlashResetn,
                d      => FlashAck,
                q      => FlashAck_s2
            );

        -- Turns the done toggle into a pulse
        -- The pulse covers a coincident clk_mem_flash edge, so the read just done does not start again.
        flash_done_proc: process(mclk, FlashResetn)
        begin
            if FlashResetn = '0' then
                FlashAck_s3      <= '0';
                ClearFlashActive <= '0';
            elsif rising_edge(mclk) then
                FlashAck_s3      <= FlashAck_s2(0);
                ClearFlashActive <= FlashAck_s2(0) xor FlashAck_s3;
            end if;
        end process;

        -- Marks a flash read in progress
        flash_active_proc: process(
            resetn,
            spi_en,
            spi_fen,
            ClearFlashActive,
            clk_mem_flash)
        begin
            if resetn = '0' or spi_en = '0' or spi_fen = '0' or ClearFlashActive = '1' then
                FlashActive <= '0';
            elsif rising_edge(clk_mem_flash) then
                if en_mem_flash = '0' then
                    FlashActive <= '1';
                end if;
            end if;
        end process;

        -- Clock for the flash state machine, which rests while the clock starts and stops
        CGFlash: entity work.ClkGate
            port map (
                ClkIn  => clk,
                En     => FlashActive,
                ClkOut => ClkFlash
            );

        -- Sends the read command and address, then reads words
        flash_fsm_proc: process(
            resetn,
            spi_en,
            spi_fen,
            ClkFlash)
        begin
            if resetn = '0' or spi_en = '0' or spi_fen = '0' then
                FlashState   <= FlashStateCSHigh;
                FlashDelay   <= (others => '0');
                StartTXFlash <= '0';
                FlashAck     <= "0";
                FlashCs      <= '1';
                NextMAB      <= (others => '0');
            elsif rising_edge(ClkFlash) then
                if clr_start_tx = '1' then
                    StartTXFlash <= '0';
                end if;

                case FlashState is
                    -- Keep chip select high between commands
                    when FlashStateCSHigh =>
                        FlashDelay <= std_logic_vector(unsigned(FlashDelay) + 1);
                        if FlashDelay = "11" then
                            FlashState <= FlashStateSendCmd;
                            FlashCs    <= '0';
                        end if;

                    -- Send the read command
                    when FlashStateSendCmd =>
                        StartTXFlash <= '1';
                        FlashState   <= FlashStateWaitCmd;

                    -- Send the address
                    when FlashStateWaitCmd =>
                        if tx_in_progress = '0' and StartTXFlash = '0' then
                            StartTXFlash <= '1';
                            FlashState   <= FlashStateAddr;
                            NextMAB      <= mab(23 downto 2);
                        end if;

                    -- Read the first word
                    when FlashStateAddr =>
                        if tx_in_progress = '0' and StartTXFlash = '0' then
                            StartTXFlash <= '1';
                            FlashState   <= FlashStateRead;
                        end if;

                    -- Finish the word and expect the next address
                    when FlashStateRead =>
                        if tx_in_progress = '0' and StartTXFlash = '0' then
                            FlashState <= FlashStateIdle;
                            FlashAck   <= FlashReq_s2;
                            NextMAB    <= std_logic_vector(unsigned(NextMAB) + 1);
                        end if;

                    -- Wait for the next read, then continue a sequential one or start a new command
                    when FlashStateIdle =>
                        if FlashReq_s2 /= FlashAck then
                            if mab(23 downto 2) = NextMAB then
                                StartTXFlash <= '1';
                                FlashState   <= FlashStateRead;
                            else
                                FlashState <= FlashStateCSHigh;
                                FlashCs    <= '1';
                            end if;
                        end if;
                end case;
            end if;
        end process;

        -- Word sent in each phase and its length
        -- mab also carries the half-word address of compressed code; the flash would start in the middle of the word.
        TXDataFlash <= X"0B000000" when FlashState = FlashStateWaitCmd else
                       std_logic_vector((unsigned(mab(23 downto 2)) & "00") + unsigned(SPIxFOS)) & X"00"
                           when FlashState = FlashStateAddr else
                       (others => '0');
        FlashDL     <= '0' when FlashState = FlashStateWaitCmd else '1';

        -- CPU stall, read data and chip select
        disable_clk_cpu <= FlashActive;
        rdata_flash     <= m_SPIxRX;
        cs_flash_out    <= FlashCs;
        cs_flash_dir    <= '1';
        cs_flash_ren    <= '0';
    end generate;

    -- Ties off the flash port when it is not built
    gen_no_flash: if not ENABLE_EXTENDED_MEM generate
        StartTXFlash    <= '0';
        FlashDL         <= '0';
        TXDataFlash     <= (others => '0');
        disable_clk_cpu <= '0';
        rdata_flash     <= (others => '0');
        cs_flash_out    <= '1';
        cs_flash_dir    <= '0';
        cs_flash_ren    <= '0';
    end generate;

    -- === Status flags ===
    -- Busy and transmit-empty levels into the bus domain
    sr_sync_d <= spi_busy & spi_txeif;
    u_sync_SPIxSR : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => sr_sync_d,
            q      => sr_sync_q
        );

    -- Flag clears from register accesses
    clr_spi_tcif <= (wrh_s(RegSlotSPIxSR) and not wen(0) and write_data(SPITCIF_LSB)) or acc_s(RegSlotSPIxRX)
                    or rd_str(RegSlotSPIxRX) or wr_str(RegSlotSPIxRX)
                    or (wrh_s(RegSlotSPIxCR) and not wen(SPISM_LSB / 8) and (write_data(SPISM_LSB) xor spi_mode));
    clr_teif_now <= wrh_s(RegSlotSPIxSR) and not wen(0) and write_data(SPITEIF_LSB);

    -- A cleared SPITEIF is masked from reads for the two clk_mem edges its clear takes to cross back.
    clr_shadow_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            teif_clr_pipe <= (others => '0');
        elsif rising_edge(clk_mem) then
            if clr_teif_now = '1' then
                teif_clr_pipe <= (others => '1');
            else
                teif_clr_pipe <= '0' & teif_clr_pipe(1);
            end if;
        end if;
    end process;

    teif_shadow <= teif_clr_pipe(0) or teif_clr_pipe(1);

    -- Covers the two edges a TX write needs to come back through u_sync_SPIxSR, so a read right after it already shows
    -- BUSY. Do not end it on the synchronized BUSY, which can still be the previous frame's.
    busy_pend_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            busy_pend   <= '0';
            busy_pend_d <= '0';
        elsif rising_edge(clk_mem) then
            busy_pend   <= wrh_s(RegSlotSPIxTX) and spi_en and not spi_mode and not spi_fen;
            busy_pend_d <= busy_pend;
        end if;
    end process;

    -- rx_done keeps SPITCIF in step with SPIBUSY, which falls one edge before the flop.
    SPIxSR_mem <= (
        SPIBUSY_LSB => sr_sync_q(1) or busy_pend or busy_pend_d,
        SPITCIF_LSB => spi_tcif or (rx_done and spi_en and not spi_fen),
        SPITEIF_LSB => sr_sync_q(0) and not teif_shadow
    );

    -- Frame-done toggles into the bus domain
    rx_tgl_d <= s_rx_tgl & m_rx_tgl;
    u_sync_rx_tgl : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => rx_tgl_d,
            q      => rx_tgl_q
        );

    rx_done <= (rx_tgl_q(0) xor m_rx_prev) or (rx_tgl_q(1) xor s_rx_prev);

    -- SPITCIF is set at the edge that loads SPIxRX_mem and wins over a clear, so a read clears only the frame it
    -- returns.
    rx_cap_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            spi_tcif   <= '0';
            m_rx_prev  <= '0';
            s_rx_prev  <= '0';
            SPIxRX_mem <= (others => '0');
        elsif rising_edge(clk_mem) then
            m_rx_prev <= rx_tgl_q(0);
            s_rx_prev <= rx_tgl_q(1);
            if rx_tgl_q(0) /= m_rx_prev then
                SPIxRX_mem <= m_SPIxRX;
            end if;
            if rx_tgl_q(1) /= s_rx_prev then
                SPIxRX_mem <= s_SPIxRX;
            end if;
            if spi_en = '0' then
                spi_tcif <= '0';
            elsif rx_done = '1' and spi_fen = '0' then
                spi_tcif <= '1';
            elsif clr_spi_tcif = '1' then
                spi_tcif <= '0';
            end if;
        end if;
    end process;

    -- === Register file ===
    -- Hardware status for register reads
    sr_rd   <= (31 downto SPIxSR_mem'high + 1 => '0') & SPIxSR_mem;
    hw_rd_s <= (
        RegSlotSPIxSR => sr_rd,
        RegSlotSPIxRX => SPIxRX_mem,
        others        => (others => '0')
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
            RDTHRU      => SPI_RDTHRU,
            STROBE_HOLD => true
        )
        port map (
            ClkMem      => clk_mem,
            resetn      => resetn,
            EnMemPeriph => en_mem,
            WEn         => wen,
            MABPart     => addr_periph,
            wdata       => write_data,
            rdata_out   => read_data,
            regs        => regs_q,
            hw_rd       => hw_rd_s,
            acc_hit     => acc_s,
            wr_hit      => wrh_s,
            rd_strobe   => rd_str,
            wr_strobe   => wr_str
        );

    -- Clears the transmit-empty flag in the serial domain; the clear is asynchronous, so only flops may drive it
    clr_spi_teif <= teif_shadow;

    -- Starts a master transfer on a transmit write
    start_tx_proc: process(
        resetn,
        clk_mem,
        clr_start_tx)
    begin
        if resetn = '0' or clr_start_tx = '1' then
            start_tx <= '0';
        elsif rising_edge(clk_mem) then
            if wrh_s(RegSlotSPIxTX) = '1' and spi_fen = '0' then
                start_tx <= '1';
            end if;
        end if;
    end process;

end behavioral;
