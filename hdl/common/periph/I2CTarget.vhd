-- VestaRV: I2C target
-- Autonomous 7-bit slave with address mask, general call, optional clock stretching and an SCL-low watchdog.
-- EnMemPeriph and WEn are active-low.
-- The engine runs on the free-running clk; SDA and SCL are sampled data, never clocks, and DIR '1' pulls a line low.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.i2ctarget_regs_pkg.all;

entity I2CTarget is
    port (
        -- Clock, reset and interrupts
        clk         : in  std_logic;
        resetn      : in  std_logic;
        irq_ae      : out std_logic;
        irq_data    : out std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Bus pins
        SDA_IN      : in  std_logic;
        SDA_DIR     : out std_logic;
        SCL_IN      : in  std_logic;
        SCL_DIR     : out std_logic;

        -- Address match event
        evt_amf     : out std_logic
    );
end I2CTarget;

architecture behavioral of I2CTarget is

    -- === Types ===
    -- Target states
    type t_i2ct_state is (
        T_IDLE,
        T_ADDR,
        T_ACK_ADDR,
        T_RX_DATA,
        T_ACK_RX,
        T_TX_LOAD,
        T_TX_DATA,
        T_TX_ACK,
        T_IGNORE
    );
    signal state : t_i2ct_state;

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal cr      : std_logic_vector(31 downto 0);
    signal sr_rd   : std_logic_vector(31 downto 0);
    signal wdg     : unsigned(15 downto 0);

    -- Requests from the registers, as toggles
    signal tx_load_tgl     : std_logic;
    signal clr_amf_tgl     : std_logic;
    signal clr_gcf_tgl     : std_logic;
    signal clr_rxf_tgl     : std_logic;
    signal clr_ovf_tgl     : std_logic;
    signal clr_nackf_tgl   : std_logic;
    signal clr_stopf_tgl   : std_logic;
    signal clr_rstartf_tgl : std_logic;
    signal clr_errf_tgl    : std_logic;

    -- Synchronized pins and requests
    signal pad_d           : std_logic_vector(1 downto 0);
    signal pad_q           : std_logic_vector(1 downto 0);
    signal txl_c2          : std_logic_vector(0 downto 0);
    signal clr_tgl_d       : std_logic_vector(7 downto 0);
    signal clr_tgl_q       : std_logic_vector(7 downto 0);
    signal sda_s2          : std_logic;
    signal sda_prev        : std_logic;
    signal scl_s2          : std_logic;
    signal scl_prev        : std_logic;
    signal scl_rise        : std_logic;
    signal scl_fall        : std_logic;
    signal start_evt       : std_logic;
    signal stop_evt        : std_logic;
    signal txl_prev        : std_logic;
    signal tx_load_pending : std_logic;
    signal camf_p          : std_logic;
    signal cgcf_p          : std_logic;
    signal crxf_p          : std_logic;
    signal covf_p          : std_logic;
    signal cnackf_p        : std_logic;
    signal cstopf_p        : std_logic;
    signal crstf_p         : std_logic;
    signal cerrf_p         : std_logic;

    -- Byte progress and address match
    signal en        : std_logic;
    signal byte_end  : std_logic;
    signal rx_end    : std_logic;
    signal tx_take   : std_logic;
    signal sad_match : std_logic;
    signal gc_match  : std_logic;
    signal addr_hit  : std_logic;
    signal wdg_fire  : std_logic;
    signal rx_byte   : std_logic_vector(7 downto 0);

    -- Engine state
    signal bit_cnt      : natural range 0 to 8;
    signal ack_phase    : natural range 0 to 3;
    signal shift        : std_logic_vector(7 downto 0);
    signal rx_data      : std_logic_vector(7 downto 0);
    signal tx_shift     : std_logic_vector(7 downto 0);
    signal tx_hold      : std_logic_vector(7 downto 0);
    signal rx_accept    : std_logic;
    signal tx_loaded    : std_logic;
    signal tx_host_nack : std_logic;
    signal tx_e_level   : std_logic;
    signal sda_drv      : std_logic;
    signal scl_hold     : std_logic;
    signal busy         : std_logic;
    signal tm           : std_logic;

    -- Status flags
    signal amf     : std_logic;
    signal gcf     : std_logic;
    signal rxf     : std_logic;
    signal ovf     : std_logic;
    signal nackf   : std_logic;
    signal stopf   : std_logic;
    signal rstartf : std_logic;
    signal errf    : std_logic;

    -- Watchdog counters
    signal wdg_pre : unsigned(7 downto 0);
    signal wdg_cnt : unsigned(15 downto 0);

begin

    -- === Registers and pins ===
    -- Register fields
    cr  <= regs_q(SLOT_CR);
    wdg <= unsigned(regs_q(SLOT_WDG)(I2CTWDTO_MSB downto I2CTWDTO_LSB));

    -- Pin drivers
    SDA_DIR <= sda_drv;
    SCL_DIR <= scl_hold;

    -- Clock edges, START and STOP
    scl_rise  <= scl_s2 and not scl_prev;
    scl_fall  <= not scl_s2 and scl_prev;
    start_evt <= '1' when (not sda_s2 and sda_prev) = '1' and scl_s2 = '1' and scl_prev = '1' else '0';
    stop_evt  <= '1' when (sda_s2 and not sda_prev) = '1' and scl_s2 = '1' and scl_prev = '1' else '0';

    -- A transmit byte is on its way, or is needed
    tx_load_pending <= '1' when tx_load_tgl /= txl_prev else '0';
    tx_e_level      <= '1' when state = T_TX_LOAD and tx_loaded = '0' else '0';

    -- Interrupts
    irq_ae   <= (amf or gcf or ovf or nackf or stopf or rstartf or errf) and cr(I2CTAEIE_LSB);
    irq_data <= (rxf or tx_e_level) and cr(I2CTDATAIE_LSB);

    -- Status and data read values
    sr_rd   <= (31 downto I2CTERRF_MSB + 1 => '0') & errf & rstartf & stopf & nackf & ovf &
               (tx_e_level and not tx_load_pending) & rxf & gcf & amf & tm & busy;
    hw_rd_s <= (
        SLOT_SR => sr_rd,
        SLOT_RX => (31 downto I2CTRX_MSB + 1 => '0') & rx_data,
        others  => (others => '0')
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
            WIDEWR      => "10001",
            STROBE_HOLD => false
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

    -- ClkMem gives one edge per access, so requests use the combinational acc_hit, never a registered strobe.
    reg_req: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            tx_load_tgl     <= '0';
            clr_amf_tgl     <= '0';
            clr_gcf_tgl     <= '0';
            clr_rxf_tgl     <= '0';
            clr_ovf_tgl     <= '0';
            clr_nackf_tgl   <= '0';
            clr_stopf_tgl   <= '0';
            clr_rstartf_tgl <= '0';
            clr_errf_tgl    <= '0';
        elsif rising_edge(ClkMem) then
            if acc_s(SLOT_TX) = '1' and WEn(0) = '0' then
                tx_load_tgl <= not tx_load_tgl;
            end if;
            if acc_s(SLOT_SR) = '1' and WEn(0) = '0' then
                if wdata(I2CTAMF_LSB)     = '1' then clr_amf_tgl     <= not clr_amf_tgl;     end if;
                if wdata(I2CTGCF_LSB)     = '1' then clr_gcf_tgl     <= not clr_gcf_tgl;     end if;
                if wdata(I2CTRXF_LSB)     = '1' then clr_rxf_tgl     <= not clr_rxf_tgl;     end if;
                if wdata(I2CTOVF_LSB)     = '1' then clr_ovf_tgl     <= not clr_ovf_tgl;     end if;
                if wdata(I2CTNACKF_LSB)   = '1' then clr_nackf_tgl   <= not clr_nackf_tgl;   end if;
                if wdata(I2CTSTOPF_LSB)   = '1' then clr_stopf_tgl   <= not clr_stopf_tgl;   end if;
                if wdata(I2CTRSTARTF_LSB) = '1' then clr_rstartf_tgl <= not clr_rstartf_tgl; end if;
                if wdata(I2CTERRF_LSB)    = '1' then clr_errf_tgl    <= not clr_errf_tgl;    end if;
            end if;
        end if;
    end process;

    -- === Clock domain crossing ===
    -- Synchronizes the bus pins
    pad_d <= SCL_IN & SDA_IN;
    u_sync_sda_scl : entity work.sync
        generic map (
            WIDTH   => 2,
            DEPTH   => 2,
            RST_VAL => "11"
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => pad_d,
            q      => pad_q
        );
    sda_s2 <= pad_q(0);
    scl_s2 <= pad_q(1);

    -- Brings the transmit request to the engine clock
    u_sync_tx_load_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => tx_load_tgl,
            q      => txl_c2
        );

    -- Brings the flag clears to the engine clock
    clr_tgl_d <= clr_errf_tgl & clr_rstartf_tgl & clr_stopf_tgl & clr_nackf_tgl &
                 clr_ovf_tgl & clr_rxf_tgl & clr_gcf_tgl & clr_amf_tgl;
    u_sync_clr_tgl : entity work.sync
        generic map (
            WIDTH => 8,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => clr_tgl_d,
            q      => clr_tgl_q
        );

    -- Previous values for the edge detectors
    bus_sync: process(resetn, clk)
    begin
        if resetn = '0' then
            sda_prev <= '1';
            scl_prev <= '1';
            txl_prev <= '0';
            camf_p   <= '0';
            cgcf_p   <= '0';
            crxf_p   <= '0';
            covf_p   <= '0';
            cnackf_p <= '0';
            cstopf_p <= '0';
            crstf_p  <= '0';
            cerrf_p  <= '0';
        elsif rising_edge(clk) then
            sda_prev <= sda_s2;
            scl_prev <= scl_s2;
            txl_prev <= txl_c2(0);
            camf_p   <= clr_tgl_q(0);
            cgcf_p   <= clr_tgl_q(1);
            crxf_p   <= clr_tgl_q(2);
            covf_p   <= clr_tgl_q(3);
            cnackf_p <= clr_tgl_q(4);
            cstopf_p <= clr_tgl_q(5);
            crstf_p  <= clr_tgl_q(6);
            cerrf_p  <= clr_tgl_q(7);
        end if;
    end process;

    -- === Engine ===
    -- Received byte, address match and watchdog timeout
    en        <= cr(I2CTEN_LSB);
    rx_byte   <= shift(6 downto 0) & sda_s2;
    byte_end  <= en and scl_rise when bit_cnt = 7 else '0';
    sad_match <= '1' when (not (rx_byte(7 downto 1) xor cr(I2CTSAD_MSB downto I2CTSAD_LSB))
                           or cr(I2CTSADM_MSB downto I2CTSADM_LSB)) = "1111111" else '0';
    gc_match  <= cr(I2CTGCEN_LSB) when rx_byte = "00000000" else '0';
    addr_hit  <= byte_end and (sad_match or gc_match) when state = T_ADDR else '0';
    rx_end    <= byte_end when state = T_RX_DATA else '0';
    tx_take   <= en and tx_loaded when state = T_TX_LOAD else '0';
    wdg_fire  <= en and busy and not scl_s2 when wdg /= 0 and wdg_pre = "11111111" and wdg_cnt = wdg else '0';

    -- The clears come first so a coincident set wins.
    flags: process(resetn, clk)
    begin
        if resetn = '0' then
            amf     <= '0';
            gcf     <= '0';
            rxf     <= '0';
            ovf     <= '0';
            nackf   <= '0';
            stopf   <= '0';
            rstartf <= '0';
            errf    <= '0';
            evt_amf <= '0';
        elsif rising_edge(clk) then
            if clr_tgl_q(0) /= camf_p   then amf     <= '0'; end if;
            if clr_tgl_q(1) /= cgcf_p   then gcf     <= '0'; end if;
            if clr_tgl_q(2) /= crxf_p   then rxf     <= '0'; end if;
            if clr_tgl_q(3) /= covf_p   then ovf     <= '0'; end if;
            if clr_tgl_q(4) /= cnackf_p then nackf   <= '0'; end if;
            if clr_tgl_q(5) /= cstopf_p then stopf   <= '0'; end if;
            if clr_tgl_q(6) /= crstf_p  then rstartf <= '0'; end if;
            if clr_tgl_q(7) /= cerrf_p  then errf    <= '0'; end if;

            evt_amf <= addr_hit;
            if addr_hit = '1' then
                amf <= '1';
                if gc_match = '1' then gcf <= '1'; end if;
            end if;
            if rx_end = '1' then
                if rxf = '0' then
                    rxf <= '1';
                else
                    ovf   <= '1';
                    nackf <= '1';
                end if;
            end if;
            if en = '1' then
                if state = T_TX_ACK and ack_phase = 0 and scl_rise = '1' and sda_s2 = '1' then nackf <= '1'; end if;
                if stop_evt = '1' then stopf <= '1'; end if;
                if start_evt = '1' and busy = '1' then rstartf <= '1'; end if;
                if wdg_fire = '1' then errf <= '1'; end if;
            end if;
        end if;
    end process;

    -- Shifts in the address and data bytes
    receive: process(resetn, clk)
    begin
        if resetn = '0' then
            shift     <= (others => '0');
            rx_data   <= (others => '0');
            rx_accept <= '0';
            tm        <= '0';
        elsif rising_edge(clk) then
            if en = '1' and start_evt = '1' then
                shift <= (others => '0');
            elsif en = '1' and scl_rise = '1' and (state = T_ADDR or state = T_RX_DATA) then
                shift <= rx_byte;
            end if;
            if addr_hit = '1' then
                tm <= rx_byte(0);
            end if;
            if rx_end = '1' then
                rx_accept <= not rxf;
                if rxf = '0' then
                    rx_data <= rx_byte;
                end if;
            end if;
        end if;
    end process;

    -- A byte written while the previous one leaves stays staged.
    transmit: process(resetn, clk)
    begin
        if resetn = '0' then
            tx_hold      <= (others => '0');
            tx_loaded    <= '0';
            tx_shift     <= (others => '0');
            tx_host_nack <= '0';
        elsif rising_edge(clk) then
            if txl_c2(0) /= txl_prev then
                tx_hold   <= regs_q(SLOT_TX)(I2CTTX_MSB downto I2CTTX_LSB);
                tx_loaded <= '1';
            elsif tx_take = '1' then
                tx_loaded <= '0';
            end if;

            if en = '1' then
                if state = T_TX_LOAD and tx_loaded = '1' then
                    tx_shift <= tx_hold(6 downto 0) & '0';
                elsif state = T_TX_LOAD and cr(I2CTCSEN_LSB) = '0' then
                    tx_shift <= "11111110";
                elsif state = T_TX_DATA and scl_fall = '1' and bit_cnt /= 8 then
                    tx_shift <= tx_shift(6 downto 0) & '0';
                end if;
                if state = T_TX_ACK and ack_phase = 0 and scl_rise = '1' then
                    tx_host_nack <= sda_s2;
                end if;
            end if;
        end if;
    end process;

    -- Tracks the busy bus and times how long SCL stays low
    watchdog: process(resetn, clk)
    begin
        if resetn = '0' then
            busy    <= '0';
            wdg_pre <= (others => '0');
            wdg_cnt <= (others => '0');
        elsif rising_edge(clk) then
            if en = '0' or stop_evt = '1' or wdg_fire = '1' then
                busy <= '0';
            elsif start_evt = '1' then
                busy <= '1';
            end if;

            if en = '0' or busy = '0' or scl_s2 = '1' or wdg_fire = '1' then
                wdg_pre <= (others => '0');
                wdg_cnt <= (others => '0');
            elsif wdg /= 0 then
                wdg_pre <= wdg_pre + 1;
                if wdg_pre = "11111111" then
                    wdg_cnt <= wdg_cnt + 1;
                end if;
            end if;
        end if;
    end process;

    -- Follows the bus and drives SDA and SCL
    fsm: process(resetn, clk)

        -- Releases both lines and changes state
        procedure let_go(nxt : t_i2ct_state) is
        begin
            sda_drv   <= '0';
            scl_hold  <= '0';
            ack_phase <= 0;
            state     <= nxt;
        end procedure;
    begin
        if resetn = '0' then
            state     <= T_IDLE;
            bit_cnt   <= 0;
            ack_phase <= 0;
            sda_drv   <= '0';
            scl_hold  <= '0';
        elsif rising_edge(clk) then
            if en = '0' then
                let_go(T_IDLE);
            else
                case state is

                    when T_IDLE | T_IGNORE =>
                        null;

                    -- Collect an address or data byte
                    when T_ADDR | T_RX_DATA =>
                        if byte_end = '1' then
                            bit_cnt <= 0;
                            if state = T_RX_DATA then
                                state <= T_ACK_RX;
                            elsif addr_hit = '1' then
                                state <= T_ACK_ADDR;
                            else
                                state <= T_IGNORE;
                            end if;
                        elsif scl_rise = '1' then
                            bit_cnt <= bit_cnt + 1;
                        end if;

                    -- Acknowledge the address, then receive or transmit
                    when T_ACK_ADDR =>
                        if scl_fall = '1' then
                            if ack_phase = 0 then
                                sda_drv   <= '1';
                                ack_phase <= 1;
                            else
                                sda_drv   <= '0';
                                ack_phase <= 0;
                                if tm = '1' then
                                    state <= T_TX_LOAD;
                                else
                                    state <= T_RX_DATA;
                                end if;
                            end if;
                        end if;

                    -- Acknowledge the byte, then hold SCL until it is read if stretching is on
                    when T_ACK_RX =>
                        if ack_phase = 2 then
                            if rxf = '0' then
                                scl_hold  <= '0';
                                ack_phase <= 0;
                                state     <= T_RX_DATA;
                            end if;
                        elsif scl_fall = '1' then
                            if ack_phase = 0 then
                                sda_drv   <= rx_accept;
                                ack_phase <= 1;
                            else
                                sda_drv <= '0';
                                if cr(I2CTCSEN_LSB) = '1' and rxf = '1' then
                                    scl_hold  <= '1';
                                    ack_phase <= 2;
                                else
                                    ack_phase <= 0;
                                    state     <= T_RX_DATA;
                                end if;
                            end if;
                        end if;

                    -- Take the next byte, or hold SCL for it if stretching is on
                    when T_TX_LOAD =>
                        if tx_loaded = '1' or cr(I2CTCSEN_LSB) = '0' then
                            sda_drv  <= tx_loaded and not tx_hold(7);
                            scl_hold <= '0';
                            bit_cnt  <= 1;
                            state    <= T_TX_DATA;
                        else
                            scl_hold <= '1';
                        end if;

                    -- Send the byte
                    when T_TX_DATA =>
                        if scl_fall = '1' then
                            if bit_cnt = 8 then
                                sda_drv <= '0';
                                state   <= T_TX_ACK;
                            else
                                sda_drv <= not tx_shift(7);
                                bit_cnt <= bit_cnt + 1;
                            end if;
                        end if;

                    -- Go on or stop, as the host acknowledges
                    when T_TX_ACK =>
                        if ack_phase = 0 then
                            if scl_rise = '1' then
                                ack_phase <= 1;
                            end if;
                        elsif scl_fall = '1' then
                            ack_phase <= 0;
                            if tx_host_nack = '1' then
                                state <= T_IGNORE;
                            else
                                state <= T_TX_LOAD;
                            end if;
                        end if;

                    when others =>
                        state <= T_IDLE;

                end case;

                -- START, STOP and the watchdog come after the case so they win in any state.
                if stop_evt = '1' or wdg_fire = '1' then
                    let_go(T_IDLE);
                elsif start_evt = '1' then
                    let_go(T_ADDR);
                    bit_cnt <= 0;
                end if;
            end if;
        end if;
    end process;

end behavioral;
