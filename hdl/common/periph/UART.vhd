-- VestaRV: UART
-- 16x oversampled receiver with optional parity. en_mem and wen are active-low.
-- The serial side runs on gated baud clocks; every firmware-visible flag is a sticky W1C bit in clk_mem.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library work;
use work.constants.all;
use work.uart_regs_pkg.all;

entity UART is
    port (
        -- Clock and reset
        clk         : in  std_logic;
        resetn      : in  std_logic;

        -- Interrupts
        irq_rc      : out std_logic;
        irq_te      : out std_logic;
        irq_tc      : out std_logic;

        -- Register bus
        clk_mem     : in  std_logic;
        en_mem      : in  std_logic;
        wen         : in  std_logic_vector(3 downto 0);
        addr_periph : in  std_logic_vector(7 downto 2);
        write_data  : in  word;
        read_data   : out word;

        -- Transmit pin
        TX_OUT      : out std_logic;
        TX_DIR      : out std_logic;
        TX_REN      : out std_logic;

        -- Receive pin
        RX_IN       : in  std_logic;
        RX_OUT      : out std_logic;
        RX_DIR      : out std_logic;
        RX_REN      : out std_logic;

        -- Event fabric
        evt_rx      : out std_logic
    );
end entity UART;

architecture Behavioral of UART is

    -- === Constants ===
    -- Bit counter positions within a frame
    constant BIT_COUNTER_START : std_logic_vector(3 downto 0) := "1010";
    constant BIT_COUNT_PARITY  : std_logic_vector(3 downto 0) := "0001";
    constant BIT_COUNT_STOP    : std_logic_vector(3 downto 0) := "0000";

    -- Receive timing and majority vote start value
    constant RX_SAMPLE_POINT   : std_logic_vector(3 downto 0) := "0111";
    constant UD_COUNTER_INIT   : std_logic_vector(5 downto 0) := "100000";

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal w1c_s   : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal rd_str  : std_logic_vector(0 to NWORDS-1);
    signal wr_str  : std_logic_vector(0 to NWORDS-1);
    signal cr      : std_logic_vector(31 downto 0);
    signal sr_rd   : std_logic_vector(31 downto 0);

    -- Register fields and data
    signal UCR_EN      : std_logic;
    signal UCR_PEN     : std_logic;
    signal UCR_PSEL    : std_logic;
    signal UART_BR     : std_logic_vector(11 downto 0);
    signal UART_TX     : std_logic_vector(7 downto 0);
    signal UART_RX     : std_logic_vector(7 downto 0);
    signal UART_RX_mem : std_logic_vector(7 downto 0);

    -- Status flags and their clears
    signal USR_RX_busy : std_logic;
    signal USR_TX_busy : std_logic;
    signal USR_FEF     : std_logic;
    signal USR_PEF     : std_logic;
    signal USR_OVF     : std_logic;
    signal USR_RCIF    : std_logic;
    signal USR_UTEIF   : std_logic;
    signal USR_UTCIF   : std_logic;
    signal clr_SR_RX   : std_logic;
    signal clr_UTEIF   : std_logic;
    signal clr_UTCIF   : std_logic;
    signal clr_URCIF   : std_logic;

    -- Baud clocks
    signal en_baud_clk_src : std_logic;
    signal baud_clk_src    : std_logic;
    signal en_clk_baud     : std_logic;
    signal clk_baud        : std_logic;
    signal en_clk_tx       : std_logic;
    signal clk_tx          : std_logic;
    signal baud_cntr       : std_logic_vector(11 downto 0);

    -- Transmitter
    signal tx_sr          : std_logic_vector(8 downto 0);
    signal tx_clk_cntr    : std_logic_vector(3 downto 0);
    signal tx_bit_cntr    : std_logic_vector(3 downto 0);
    signal tx_in_progress : std_logic;
    signal tx_parity      : std_logic;
    signal start_tx       : std_logic;

    -- Receiver
    signal rx_in_s            : std_logic;
    signal rx_sr              : std_logic_vector(8 downto 0);
    signal rx_clk_cntr        : std_logic_vector(3 downto 0);
    signal rx_bit_cntr        : std_logic_vector(3 downto 0);
    signal rx_in_progress     : std_logic;
    signal clr_rx_in_progress : std_logic;
    signal rx_parity          : std_logic;
    signal ud_cntr            : std_logic_vector(5 downto 0);
    signal ud_cntr_next       : std_logic_vector(5 downto 0);

    -- Event toggles and values from the serial side
    signal tx_done_tgl      : std_logic;
    signal tx_empty_tgl     : std_logic;
    signal tx_start_ack_tgl : std_logic;
    signal rx_done_tgl      : std_logic;
    signal fef_val          : std_logic;
    signal pef_val          : std_logic;

    -- Synchronizers and edge detection
    signal evt_sync_d     : std_logic_vector(2 downto 0);
    signal evt_sync_q     : std_logic_vector(2 downto 0);
    signal busy_sync_d    : std_logic_vector(1 downto 0);
    signal busy_sync_q    : std_logic_vector(1 downto 0);
    signal ack_sync_d     : std_logic_vector(0 downto 0);
    signal ack_sync_q     : std_logic_vector(0 downto 0);
    signal starttx_sync_d : std_logic_vector(0 downto 0);
    signal starttx_sync_q : std_logic_vector(0 downto 0);
    signal tx_done_s2     : std_logic;
    signal tx_empty_s2    : std_logic;
    signal rx_done_s2     : std_logic;
    signal tx_done_s3     : std_logic;
    signal tx_empty_s3    : std_logic;
    signal rx_done_s3     : std_logic;
    signal tx_ack_s3      : std_logic;
    signal tx_sync_rstn   : std_logic;
    signal rx_new         : std_logic;

begin

    -- === Registers and outputs ===
    -- Register fields
    cr       <= regs_q(RegSlotUARTxCR);
    UCR_EN   <= regs_q(RegSlotUARTxCR)(UEN_LSB);
    UCR_PEN  <= regs_q(RegSlotUARTxCR)(UPEN_LSB);
    UCR_PSEL <= regs_q(RegSlotUARTxCR)(PSEL_LSB);
    UART_BR  <= regs_q(RegSlotUARTxBR)(BR_MSB downto BR_LSB);
    UART_TX  <= regs_q(RegSlotUARTxTX)(TX_MSB downto TX_LSB);

    -- Interrupts
    irq_rc <= cr(CIE_LSB)  and USR_RCIF;
    irq_te <= cr(TEIE_LSB) and USR_UTEIF;
    irq_tc <= cr(TCIE_LSB) and USR_UTCIF;

    -- Fixed pin directions
    TX_DIR <= '1';
    TX_REN <= '0';
    RX_OUT <= '0';
    RX_DIR <= '0';
    RX_REN <= '0';

    -- === Baud clocks ===
    -- Source clock, on only while a frame is active
    en_baud_clk_src <= UCR_EN and (tx_in_progress or rx_in_progress or start_tx or clr_rx_in_progress);

    cgu_baud_clk_src : entity work.ClkGate
        port map (
            ClkIn  => clk,
            En     => en_baud_clk_src,
            ClkOut => baud_clk_src
        );

    -- Divides the clock by the baud setting
    baud_counter_proc: process(
        resetn,
        baud_clk_src,
        UCR_EN)
    begin
        if resetn = '0' or UCR_EN = '0' then
            baud_cntr <= (others => '0');
        elsif rising_edge(baud_clk_src) then
            if baud_cntr = x"000" then
                baud_cntr <= UART_BR;
            else
                baud_cntr <= std_logic_vector(unsigned(baud_cntr) - 1);
            end if;
        end if;
    end process;

    -- Oversampling clock
    en_clk_baud <= '1' when en_baud_clk_src = '1' and baud_cntr = x"000" else '0';

    cg_clk_baud : entity work.ClkGate
        port map (
            ClkIn  => baud_clk_src,
            En     => en_clk_baud,
            ClkOut => clk_baud
        );

    -- Counts oversampling clocks within a transmitted bit
    tx_clock_gen_proc: process(
        resetn,
        clk_baud,
        UCR_EN)
    begin
        if resetn = '0' or UCR_EN = '0' then
            tx_clk_cntr <= (others => '0');
        elsif rising_edge(clk_baud) then
            if tx_in_progress = '1' or start_tx = '1' then
                tx_clk_cntr <= std_logic_vector(unsigned(tx_clk_cntr) - 1);
            end if;
        end if;
    end process;

    -- Transmit bit clock
    en_clk_tx <= '1' when en_clk_baud = '1' and (tx_in_progress = '1' or start_tx = '1')
                          and tx_clk_cntr = "0000" else '0';

    cg_clk_tx : entity work.ClkGate
        port map (
            ClkIn  => clk_baud,
            En     => en_clk_tx,
            ClkOut => clk_tx
        );

    -- === Transmitter ===
    -- Shifts out a frame and starts the next one
    TX_FSM : process(
        resetn,
        clk_tx,
        UCR_EN)
        variable last_bit : boolean;
    begin
        if resetn = '0' or UCR_EN = '0' then
            tx_in_progress   <= '0';
            tx_sr            <= (others => '0');
            tx_bit_cntr      <= (others => '0');
            tx_parity        <= '0';
            tx_done_tgl      <= '0';
            tx_empty_tgl     <= '0';
            tx_start_ack_tgl <= '0';
        elsif rising_edge(clk_tx) then
            last_bit := tx_bit_cntr = BIT_COUNT_STOP or (tx_bit_cntr = BIT_COUNT_PARITY and UCR_PEN = '0');
            if tx_in_progress = '1' then
                tx_sr <= '0' & tx_sr(8 downto 1);
            end if;
            if tx_in_progress = '1' and not last_bit then
                tx_bit_cntr <= std_logic_vector(unsigned(tx_bit_cntr) - 1);
                tx_parity   <= tx_parity xor tx_sr(0);
            elsif starttx_sync_q(0) = '1' then
                tx_in_progress   <= '1';
                tx_sr            <= UART_TX & '0';
                tx_bit_cntr      <= BIT_COUNTER_START;
                tx_parity        <= UCR_PSEL;
                tx_empty_tgl     <= not tx_empty_tgl;
                tx_start_ack_tgl <= not tx_start_ack_tgl;
            elsif tx_in_progress = '1' then
                tx_in_progress <= '0';
                tx_done_tgl    <= not tx_done_tgl;
            end if;
        end if;
    end process;

    -- Selects start, data, parity, stop or idle level
    tx_output_proc : process(
        resetn,
        UCR_EN,
        UCR_PEN,
        tx_in_progress,
        tx_sr,
        tx_bit_cntr,
        tx_parity)
    begin
        if resetn = '0' or UCR_EN = '0' or tx_in_progress = '0' then
            TX_OUT <= '1';
        elsif UCR_PEN = '1' and tx_bit_cntr = BIT_COUNT_PARITY then
            TX_OUT <= tx_parity;
        elsif tx_bit_cntr = BIT_COUNT_PARITY or (UCR_PEN = '1' and tx_bit_cntr = BIT_COUNT_STOP) then
            TX_OUT <= '1';
        else
            TX_OUT <= tx_sr(0);
        end if;
    end process;

    -- === Receiver ===
    -- Synchronizes the pin
    u_sync_rx_in : entity work.sync
        generic map (
            WIDTH   => 1,
            DEPTH   => 2,
            RST_VAL => "1"
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => RX_IN,
            q(0)   => rx_in_s
        );

    -- Start-bit detection runs on the falling edge of clk; do not re-time it.
    rx_start_detect_proc: process(clk, resetn)
        variable rx_in_prev : std_logic := '1';
    begin
        if resetn = '0' then
            rx_in_progress <= '0';
            rx_in_prev := '1';
        elsif falling_edge(clk) then
            if UCR_EN = '0' or clr_rx_in_progress = '1' then
                rx_in_progress <= '0';
            elsif rx_in_prev = '1' and rx_in_s = '0' then
                rx_in_progress <= '1';
            end if;
            rx_in_prev := rx_in_s;
        end if;
    end process;

    -- Majority vote over the samples of a bit
    ud_cntr_next <= std_logic_vector(unsigned(ud_cntr) + 1) when rx_in_s = '1' else
                    std_logic_vector(unsigned(ud_cntr) - 1);

    -- Samples the bits of a frame and checks it
    RX_FSM : process(
        resetn,
        clk_baud,
        rx_in_progress)
    begin
        if resetn = '0' or rx_in_progress = '0' then
            rx_bit_cntr        <= BIT_COUNTER_START;
            rx_clk_cntr        <= (others => '1');
            clr_rx_in_progress <= '0';
            ud_cntr            <= UD_COUNTER_INIT;
        elsif rising_edge(clk_baud) then
            clr_rx_in_progress <= '0';
            ud_cntr            <= ud_cntr_next;
            rx_clk_cntr        <= std_logic_vector(unsigned(rx_clk_cntr) - 1);

            -- End of a bit
            if rx_clk_cntr = "0000" then
                rx_sr       <= ud_cntr_next(5) & rx_sr(8 downto 1);
                rx_parity   <= rx_parity xor ud_cntr_next(5);
                rx_bit_cntr <= std_logic_vector(unsigned(rx_bit_cntr) - 1);
                ud_cntr     <= UD_COUNTER_INIT;
                if rx_bit_cntr = BIT_COUNTER_START and ud_cntr_next(5) = '1' then
                    clr_rx_in_progress <= '1';
                end if;
            elsif rx_bit_cntr = BIT_COUNTER_START then
                rx_parity <= UCR_PSEL;
            end if;

            -- End of the frame
            if rx_clk_cntr = RX_SAMPLE_POINT and
               (rx_bit_cntr = BIT_COUNT_STOP or (rx_bit_cntr = BIT_COUNT_PARITY and UCR_PEN = '0')) then
                if UCR_PEN = '1' then
                    pef_val <= rx_parity;
                    UART_RX <= rx_sr(7 downto 0);
                else
                    pef_val <= '0';
                    UART_RX <= rx_sr(8 downto 1);
                end if;
                fef_val            <= not rx_in_s;
                rx_done_tgl        <= not rx_done_tgl;
                clr_rx_in_progress <= '1';
            end if;
        end if;

        if resetn = '0' then
            UART_RX     <= (others => '0');
            rx_done_tgl <= '0';
            fef_val     <= '0';
            pef_val     <= '0';
        end if;
    end process;

    -- === Status flags ===
    -- Busy levels
    USR_RX_busy <= rx_in_progress;
    USR_TX_busy <= tx_in_progress or start_tx;

    -- Event toggles into the bus domain
    evt_sync_d <= tx_done_tgl & tx_empty_tgl & rx_done_tgl;
    u_sync_evt_tgl : entity work.sync
        generic map (
            WIDTH => 3,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => evt_sync_d,
            q      => evt_sync_q
        );
    tx_done_s2  <= evt_sync_q(2);
    tx_empty_s2 <= evt_sync_q(1);
    rx_done_s2  <= evt_sync_q(0);

    -- Busy levels into the bus domain
    busy_sync_d <= USR_TX_busy & USR_RX_busy;
    u_sync_busy : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => busy_sync_d,
            q      => busy_sync_q
        );

    -- Transmit-start acknowledge into the bus domain
    ack_sync_d(0) <= tx_start_ack_tgl;
    u_sync_tx_start_ack_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => ack_sync_d,
            q      => ack_sync_q
        );

    -- Transmit-start request into the transmit clock
    tx_sync_rstn      <= resetn and UCR_EN;
    starttx_sync_d(0) <= start_tx;
    u_sync_start_tx : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk_tx,
            areset => tx_sync_rstn,
            d      => starttx_sync_d,
            q      => starttx_sync_q
        );

    -- === Flags in the bus domain ===
    -- The clears come first so a coincident set wins and no event is lost. clr_SR_RX comes one edge after the RX
    -- access, so it must also spare a byte that arrived at the access itself (rx_new), which the access did not return.
    flags_cdc_proc: process(resetn, clk_mem)
    begin
        if resetn = '0' then
            tx_done_s3  <= '0';
            tx_empty_s3 <= '0';
            rx_done_s3  <= '0';
            rx_new      <= '0';
            UART_RX_mem <= (others => '0');
            USR_UTCIF   <= '0';
            USR_UTEIF   <= '0';
            USR_RCIF    <= '0';
            USR_OVF     <= '0';
            USR_FEF     <= '0';
            USR_PEF     <= '0';
        elsif rising_edge(clk_mem) then
            tx_done_s3  <= tx_done_s2;
            tx_empty_s3 <= tx_empty_s2;
            rx_done_s3  <= rx_done_s2;
            rx_new      <= rx_done_s2 xor rx_done_s3;

            -- Flag clears
            if clr_UTCIF = '1' then USR_UTCIF <= '0'; end if;
            if clr_UTEIF = '1' then USR_UTEIF <= '0'; end if;
            if clr_URCIF = '1' then USR_RCIF  <= '0'; end if;
            if clr_SR_RX = '1' then
                USR_OVF <= '0';
                if rx_new = '0' then
                    USR_FEF  <= '0';
                    USR_RCIF <= '0';
                    USR_PEF  <= '0';
                end if;
            end if;

            -- Transmit flags
            if UCR_EN = '0' then
                USR_UTCIF <= '0';
                USR_UTEIF <= '0';
            end if;
            if UCR_EN = '1' and tx_done_s2 /= tx_done_s3 then
                USR_UTCIF <= '1';
            end if;
            if UCR_EN = '1' and tx_empty_s2 /= tx_empty_s3 then
                USR_UTEIF <= '1';
            end if;

            if rx_done_s2 /= rx_done_s3 then
                -- RCIF still set means the previous byte was never read.
                if USR_RCIF = '1' and clr_SR_RX = '0' then
                    USR_OVF <= '1';
                end if;
                USR_RCIF    <= '1';
                USR_FEF     <= fef_val;
                USR_PEF     <= pef_val;
                UART_RX_mem <= UART_RX;
            end if;
        end if;
    end process;

    -- Receive event output
    evt_rx <= '1' when rx_done_s2 /= rx_done_s3 else '0';

    -- === Registers ===
    -- Hardware status for register reads
    sr_rd   <= (31 downto RXBF_MSB + 1 => '0') & busy_sync_q(0) & busy_sync_q(1) & USR_FEF & USR_PEF &
               USR_OVF & USR_RCIF & USR_UTEIF & USR_UTCIF;
    hw_rd_s <= (
        RegSlotUARTxSR => sr_rd,
        RegSlotUARTxRX => (31 downto RX_MSB + 1 => '0') & UART_RX_mem,
        others         => (others => '0')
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
            STROBE_HOLD => false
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
            rd_strobe   => rd_str,
            wr_strobe   => wr_str,
            w1c_hit     => w1c_s
        );

    -- Flag clears from register accesses
    clr_UTCIF <= w1c_s(RegSlotUARTxSR)(TCIF_LSB);
    clr_UTEIF <= w1c_s(RegSlotUARTxSR)(TEIF_LSB);
    clr_URCIF <= w1c_s(RegSlotUARTxSR)(RCIF_LSB);
    clr_SR_RX <= rd_str(RegSlotUARTxRX) or wr_str(RegSlotUARTxRX);

    -- Holds a transmit request until the transmitter takes it
    start_tx_proc: process(resetn, clk_mem)
    begin
        if resetn = '0' then
            start_tx  <= '0';
            tx_ack_s3 <= '0';
        elsif rising_edge(clk_mem) then
            tx_ack_s3 <= ack_sync_q(0);
            if acc_s(RegSlotUARTxTX) = '1' and wen(0) = '0' then
                start_tx <= '1';
            elsif ack_sync_q(0) /= tx_ack_s3 then
                start_tx <= '0';
            end if;
        end if;
    end process;

end Behavioral;
