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
        clk         : in  std_logic;
        resetn      : in  std_logic;

        irq_rc      : out std_logic;
        irq_te      : out std_logic;
        irq_tc      : out std_logic;

        clk_mem     : in  std_logic;
        en_mem      : in  std_logic;
        wen         : in  std_logic_vector(3 downto 0);
        addr_periph : in  std_logic_vector(7 downto 2);
        write_data  : in  word;
        read_data   : out word;

        TX_OUT      : out std_logic;
        TX_DIR      : out std_logic;
        TX_REN      : out std_logic;

        RX_IN       : in  std_logic;
        RX_OUT      : out std_logic;
        RX_DIR      : out std_logic;
        RX_REN      : out std_logic;

        evt_rx      : out std_logic
    );
end entity UART;

architecture Behavioral of UART is

    constant BIT_COUNTER_START : std_logic_vector(3 downto 0) := "1010";
    constant BIT_COUNT_PARITY  : std_logic_vector(3 downto 0) := "0001";
    constant BIT_COUNT_STOP    : std_logic_vector(3 downto 0) := "0000";
    constant RX_SAMPLE_POINT   : std_logic_vector(3 downto 0) := "0111";
    constant UD_COUNTER_INIT   : std_logic_vector(5 downto 0) := "100000";

    signal regs_q, hw_rd_s, w1c_s : reg_arr_t;
    signal acc_s, rd_str, wr_str  : std_logic_vector(0 to NWORDS-1);
    signal cr, sr_rd              : std_logic_vector(31 downto 0);

    signal UCR_EN, UCR_PEN, UCR_PSEL     : std_logic;
    signal UART_BR                       : std_logic_vector(11 downto 0);
    signal UART_TX, UART_RX, UART_RX_mem : std_logic_vector(7 downto 0);

    signal USR_RX_busy, USR_TX_busy                 : std_logic;
    signal USR_FEF, USR_PEF, USR_OVF                : std_logic;
    signal USR_RCIF, USR_UTEIF, USR_UTCIF           : std_logic;
    signal clr_SR_RX, clr_UTEIF, clr_UTCIF, clr_URCIF : std_logic;

    signal en_baud_clk_src, baud_clk_src : std_logic;
    signal en_clk_baud, clk_baud         : std_logic;
    signal en_clk_tx, clk_tx             : std_logic;
    signal baud_cntr                     : std_logic_vector(11 downto 0);

    signal tx_sr                               : std_logic_vector(8 downto 0);
    signal tx_clk_cntr, tx_bit_cntr            : std_logic_vector(3 downto 0);
    signal tx_in_progress, tx_parity, start_tx : std_logic;

    signal rx_sr                                         : std_logic_vector(8 downto 0);
    signal rx_clk_cntr, rx_bit_cntr                      : std_logic_vector(3 downto 0);
    signal rx_in_progress, clr_rx_in_progress, rx_parity : std_logic;
    signal ud_cntr, ud_cntr_next                         : std_logic_vector(5 downto 0);

    signal tx_done_tgl, tx_empty_tgl, tx_start_ack_tgl : std_logic;
    signal rx_done_tgl, fef_val, pef_val               : std_logic;
    signal evt_sync_d, evt_sync_q                      : std_logic_vector(2 downto 0);
    signal busy_sync_d, busy_sync_q                    : std_logic_vector(1 downto 0);
    signal ack_sync_d, ack_sync_q                      : std_logic_vector(0 downto 0);
    signal starttx_sync_d, starttx_sync_q              : std_logic_vector(0 downto 0);
    signal tx_done_s2, tx_empty_s2, rx_done_s2         : std_logic;
    signal tx_done_s3, tx_empty_s3, rx_done_s3         : std_logic;
    signal tx_ack_s3, tx_sync_rstn, rx_new             : std_logic;

begin

    cr       <= regs_q(RegSlotUARTxCR);
    UCR_EN   <= regs_q(RegSlotUARTxCR)(UEN_LSB);
    UCR_PEN  <= regs_q(RegSlotUARTxCR)(UPEN_LSB);
    UCR_PSEL <= regs_q(RegSlotUARTxCR)(PSEL_LSB);
    UART_BR  <= regs_q(RegSlotUARTxBR)(BR_MSB downto BR_LSB);
    UART_TX  <= regs_q(RegSlotUARTxTX)(TX_MSB downto TX_LSB);

    irq_rc <= cr(CIE_LSB)  and USR_RCIF;
    irq_te <= cr(TEIE_LSB) and USR_UTEIF;
    irq_tc <= cr(TCIE_LSB) and USR_UTCIF;

    TX_DIR <= '1';
    TX_REN <= '0';
    RX_OUT <= '0';
    RX_DIR <= '0';
    RX_REN <= '0';

    en_baud_clk_src <= UCR_EN and (tx_in_progress or rx_in_progress or start_tx or clr_rx_in_progress);

    cgu_baud_clk_src : entity work.ClkGate
        port map (
            ClkIn  => clk,
            En     => en_baud_clk_src,
            ClkOut => baud_clk_src
        );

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

    en_clk_baud <= '1' when en_baud_clk_src = '1' and baud_cntr = x"000" else '0';

    cg_clk_baud : entity work.ClkGate
        port map (
            ClkIn  => baud_clk_src,
            En     => en_clk_baud,
            ClkOut => clk_baud
        );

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

    en_clk_tx <= '1' when en_clk_baud = '1' and (tx_in_progress = '1' or start_tx = '1')
                          and tx_clk_cntr = "0000" else '0';

    cg_clk_tx : entity work.ClkGate
        port map (
            ClkIn  => clk_baud,
            En     => en_clk_tx,
            ClkOut => clk_tx
        );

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
            elsif rx_in_prev = '1' and RX_IN = '0' then
                rx_in_progress <= '1';
            end if;
            rx_in_prev := RX_IN;
        end if;
    end process;

    ud_cntr_next <= std_logic_vector(unsigned(ud_cntr) + 1) when RX_IN = '1' else
                    std_logic_vector(unsigned(ud_cntr) - 1);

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

            if rx_clk_cntr = RX_SAMPLE_POINT and
               (rx_bit_cntr = BIT_COUNT_STOP or (rx_bit_cntr = BIT_COUNT_PARITY and UCR_PEN = '0')) then
                if UCR_PEN = '1' then
                    pef_val <= rx_parity;
                    UART_RX <= rx_sr(7 downto 0);
                else
                    pef_val <= '0';
                    UART_RX <= rx_sr(8 downto 1);
                end if;
                fef_val            <= not RX_IN;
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

    USR_RX_busy <= rx_in_progress;
    USR_TX_busy <= tx_in_progress or start_tx;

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

    -- The clears come first so a coincident set wins and no event is lost. clr_SR_RX comes one edge after the RX access,
    -- so it must also spare a byte that arrived at the access itself (rx_new), which the access did not return.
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

    evt_rx <= '1' when rx_done_s2 /= rx_done_s3 else '0';

    sr_rd   <= (31 downto RXBF_MSB + 1 => '0') & busy_sync_q(0) & busy_sync_q(1) & USR_FEF & USR_PEF &
               USR_OVF & USR_RCIF & USR_UTEIF & USR_UTCIF;
    hw_rd_s <= (
        RegSlotUARTxSR => sr_rd,
        RegSlotUARTxRX => (31 downto RX_MSB + 1 => '0') & UART_RX_mem,
        others         => (others => '0')
    );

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

    clr_UTCIF <= w1c_s(RegSlotUARTxSR)(TCIF_LSB);
    clr_UTEIF <= w1c_s(RegSlotUARTxSR)(TEIF_LSB);
    clr_URCIF <= w1c_s(RegSlotUARTxSR)(RCIF_LSB);
    clr_SR_RX <= rd_str(RegSlotUARTxRX) or wr_str(RegSlotUARTxRX);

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
