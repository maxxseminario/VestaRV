-- VestaRV: quad-SPI controller
-- A write to CMD runs one transaction on CS0: command, address, dummy and data phases, each 1, 2 or 4 lines wide.
-- EnMemPeriph and WEn are active-low.
-- The registers run on the gated ClkMem and the serial core on a baud clock gated from the inverted clk.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use work.constants.all;
use work.qspi_regs_pkg.all;

entity QSPI is
    port (
        clk         : in  std_logic;
        resetn      : in  std_logic;
        irq_tc      : out std_logic;
        irq_rxf     : out std_logic;
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);
        sck_out     : out std_logic;
        sck_dir     : out std_logic;
        cs_out      : out std_logic;
        cs_dir      : out std_logic;
        io_in       : in  std_logic_vector(3 downto 0);
        io_out      : out std_logic_vector(3 downto 0);
        io_dir      : out std_logic_vector(3 downto 0)
    );
end QSPI;

architecture behavioral of QSPI is

    type QState_t is (ST_IDLE, ST_CMD, ST_ADDR, ST_DUMMY, ST_DATA, ST_DONE);
    signal state : QState_t;

    function width_bits(w : std_logic_vector(1 downto 0)) return natural is
    begin
        case w is
            when "01"   => return 2;
            when "10"   => return 4;
            when others => return 1;
        end case;
    end function;

    function dlen_bits_f(d : std_logic_vector(1 downto 0)) return natural is
    begin
        case d is
            when "01"   => return 8;
            when "10"   => return 16;
            when "11"   => return 32;
            when others => return 0;
        end case;
    end function;

    function shift_in(r : word; width : std_logic_vector(1 downto 0); d : std_logic_vector(3 downto 0)) return word is
    begin
        case width is
            when "01"   => return r(29 downto 0) & d(1 downto 0);
            when "10"   => return r(27 downto 0) & d;
            when others => return r(30 downto 0) & d(1);
        end case;
    end function;

    function next_phase(awid      : std_logic_vector(1 downto 0);
                        dummy_val : natural;
                        dlen      : std_logic_vector(1 downto 0);
                        from_st   : QState_t) return QState_t is
    begin
        if from_st = ST_CMD and (awid = "01" or awid = "10") then
            return ST_ADDR;
        elsif (from_st = ST_CMD or from_st = ST_ADDR) and dummy_val > 0 then
            return ST_DUMMY;
        elsif dlen /= "00" then
            return ST_DATA;
        end if;
        return ST_DONE;
    end function;

    signal regs_q, hw_rd_s, w1c_s : reg_arr_t;
    signal acc_s                  : std_logic_vector(0 to NWORDS-1);
    signal sr_rd                  : word;

    signal QSPIxRX, QSPIxRX_mem             : word;
    signal QSPIxSR_rd, sr_sync_d, sr_sync_q : std_logic_vector(3 downto 0);
    signal sr_clr_now, sr_clr               : std_logic_vector(3 downto 0);
    signal sr_clr_pipe0, sr_clr_pipe1       : std_logic_vector(3 downto 0);
    signal rx_tgl, rx_tgl_prev              : std_logic;
    signal busy_pend, busy_pend_d           : std_logic;
    signal rx_tgl_d, rx_tgl_q               : std_logic_vector(0 downto 0);

    signal q_en, q_cpol, q_cpha, q_tcie, q_rxfie : std_logic;
    signal q_cmdw, q_adrw, q_datw, q_awid        : std_logic_vector(1 downto 0);
    signal q_dummy                               : std_logic_vector(4 downto 0);
    signal q_br                                  : std_logic_vector(7 downto 0);

    signal clr_txeif, clr_rxfull, clr_tcif          : std_logic;
    signal txeif_flag, rxfull_flag, tcif_flag, busy : std_logic;
    signal qspi_launch, clr_qspi_launch             : std_logic;

    signal en_clk_baud_src, clk_baud_src : std_logic;
    signal en_clk_baud, clk_baud         : std_logic;
    signal baud_counter                  : std_logic_vector(7 downto 0);

    signal sck             : std_logic;
    signal edge_cnt        : natural range 0 to 64;
    signal t_sreg, rx_sreg : word;

    signal t_cmdw, t_adrw, t_datw, t_awid, t_dlen : std_logic_vector(1 downto 0);
    signal t_dummy_val                            : natural range 0 to 31;
    signal t_dir                                  : std_logic;
    signal t_cmd                                  : std_logic_vector(7 downto 0);
    signal t_addr                                 : word;

begin

    q_en    <= regs_q(SLOT_CR)(QSPIEN_LSB);
    q_cmdw  <= regs_q(SLOT_CR)(QSPICMDW_MSB  downto QSPICMDW_LSB);
    q_adrw  <= regs_q(SLOT_CR)(QSPIADRW_MSB  downto QSPIADRW_LSB);
    q_datw  <= regs_q(SLOT_CR)(QSPIDATW_MSB  downto QSPIDATW_LSB);
    q_cpol  <= regs_q(SLOT_CR)(QSPICPOL_LSB);
    q_cpha  <= regs_q(SLOT_CR)(QSPICPHA_LSB);
    q_awid  <= regs_q(SLOT_CR)(QSPIAWID_MSB  downto QSPIAWID_LSB);
    q_dummy <= regs_q(SLOT_CR)(QSPIDUMMY_MSB downto QSPIDUMMY_LSB);
    q_br    <= regs_q(SLOT_CR)(QSPIBR_MSB downto QSPIBR_LSB);
    q_tcie  <= regs_q(SLOT_CR)(QSPITCIE_LSB);
    q_rxfie <= regs_q(SLOT_CR)(QSPIRXFIE_LSB);

    busy <= '0' when state = ST_IDLE else '1';

    sck_out <= q_cpol when resetn = '0' or q_en = '0' else sck;
    sck_dir <= '1';
    cs_dir  <= '1';
    cs_out  <= not busy;

    irq_tc  <= tcif_flag  and q_tcie;
    irq_rxf <= rxfull_flag and q_rxfie;

    -- both gates take the inverted clk so clk_baud rises half a cycle away from the ClkMem-side levels it samples
    en_clk_baud_src <= q_en and (busy or qspi_launch);

    cg_clk_baud_src: entity work.ClkGate
        port map (ClkIn => not clk, En => en_clk_baud_src, ClkOut => clk_baud_src);

    baud_cntr_proc: process(clk_baud_src, resetn, q_en)
    begin
        if resetn = '0' or q_en = '0' then
            baud_counter <= (others => '0');
        elsif rising_edge(clk_baud_src) then
            if baud_counter = "00000000" then
                baud_counter <= q_br;
            else
                baud_counter <= baud_counter - 1;
            end if;
        end if;
    end process;

    en_clk_baud <= '1' when baud_counter = "00000000" and en_clk_baud_src = '1' else '0';
    cg_clk_baud: entity work.ClkGate
        port map (ClkIn => not clk, En => en_clk_baud, ClkOut => clk_baud);

    sr_sync_d <= tcif_flag & rxfull_flag & txeif_flag & (busy or qspi_launch);
    u_sync_QSPIxSR : entity work.sync
        generic map (WIDTH => 4, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => sr_sync_d, q => sr_sync_q);

    rx_tgl_d(0) <= rx_tgl;
    u_sync_rx_tgl : entity work.sync
        generic map (WIDTH => 1, DEPTH => 2)
        port map (clk => ClkMem, areset => resetn, d => rx_tgl_d, q => rx_tgl_q);

    rx_cap_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            rx_tgl_prev <= '0';
            QSPIxRX_mem <= (others => '0');
        elsif rising_edge(ClkMem) then
            rx_tgl_prev <= rx_tgl_q(0);
            if rx_tgl_q(0) /= rx_tgl_prev then
                QSPIxRX_mem <= QSPIxRX;
            end if;
        end if;
    end process;

    -- Covers the two edges a launch needs to come back through u_sync_QSPIxSR. Do not end it on the synchronized BUSY,
    -- which can still be the previous transaction's.
    busy_pend_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            busy_pend   <= '0';
            busy_pend_d <= '0';
        elsif rising_edge(ClkMem) then
            busy_pend   <= acc_s(SLOT_CMD) and not WEn(0) and q_en and not busy;
            busy_pend_d <= busy_pend;
        end if;
    end process;

    sr_clr_now <= wdata(QSPITCIF_LSB downto QSPITXEIF_LSB) & '0' when acc_s(SLOT_SR) = '1' and WEn(0) = '0'
                  else (others => '0');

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

    QSPIxSR_rd <= (sr_sync_q and not (sr_clr_pipe0 or sr_clr_pipe1)) or ("000" & (busy_pend or busy_pend_d));
    sr_rd      <= (31 downto QSPIxSR_rd'high + 1 => '0') & QSPIxSR_rd;

    hw_rd_s <= (SLOT_RX => QSPIxRX_mem,
                SLOT_SR => sr_rd,
                others  => (others => '0'));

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
            w1c_hit     => w1c_s);

    sr_clr     <= sr_clr_now or sr_clr_pipe0 or sr_clr_pipe1;
    clr_txeif  <= w1c_s(SLOT_SR)(QSPITXEIF_LSB) or sr_clr(QSPITXEIF_LSB);
    clr_rxfull <= w1c_s(SLOT_SR)(QSPIRXFULL_LSB) or sr_clr(QSPIRXFULL_LSB);
    clr_tcif   <= w1c_s(SLOT_SR)(QSPITCIF_LSB) or sr_clr(QSPITCIF_LSB);

    launch_proc: process(resetn, ClkMem, clr_qspi_launch)
    begin
        if rising_edge(ClkMem) then
            if acc_s(SLOT_CMD) = '1' and WEn(0) = '0' and q_en = '1' and busy = '0' then
                qspi_launch <= '1';
            end if;
        end if;

        if resetn = '0' or clr_qspi_launch = '1' then
            qspi_launch <= '0';
        end if;
    end process;

    fsm_proc: process(resetn, clk_baud, q_en, qspi_launch, clr_txeif, clr_rxfull, clr_tcif, q_cpol)
        procedure fold_from(from_st : in QState_t) is
        begin
            case next_phase(t_awid, t_dummy_val, t_dlen, from_st) is
                when ST_ADDR =>
                    if t_awid = "01" then
                        t_sreg   <= t_addr(23 downto 0) & x"00";
                        edge_cnt <= 2 * (24 / width_bits(t_adrw));
                    else
                        t_sreg   <= t_addr;
                        edge_cnt <= 2 * (32 / width_bits(t_adrw));
                    end if;
                    state <= ST_ADDR;
                when ST_DUMMY =>
                    edge_cnt <= 2 * t_dummy_val;
                    state    <= ST_DUMMY;
                when ST_DATA =>
                    if t_dir = '0' then
                        case t_dlen is
                            when "01"   => t_sreg <= regs_q(SLOT_TX)(7 downto 0) & x"000000";
                            when "10"   => t_sreg <= regs_q(SLOT_TX)(15 downto 0) & x"0000";
                            when others => t_sreg <= regs_q(SLOT_TX);
                        end case;
                    else
                        rx_sreg <= (others => '0');
                    end if;
                    edge_cnt <= 2 * (dlen_bits_f(t_dlen) / width_bits(t_datw));
                    state    <= ST_DATA;
                when others =>
                    tcif_flag <= '1';
                    state     <= ST_DONE;
            end case;
        end procedure;
    begin
        if resetn = '0' or q_en = '0' then
            state           <= ST_IDLE;
            edge_cnt        <= 0;
            sck             <= '0';
            clr_qspi_launch <= '0';
        elsif rising_edge(clk_baud) then
            clr_qspi_launch <= '0';

            case state is
                when ST_IDLE =>
                    sck <= q_cpol;
                    if qspi_launch = '1' then
                        txeif_flag      <= '1';
                        clr_qspi_launch <= '1';
                        if q_cpha = '1' then
                            sck <= not q_cpol;
                        end if;
                        t_cmdw      <= q_cmdw;
                        t_adrw      <= q_adrw;
                        t_datw      <= q_datw;
                        t_awid      <= q_awid;
                        t_dummy_val <= slv2uint(q_dummy);
                        t_dlen      <= regs_q(SLOT_CMD)(QSPIDLEN_MSB downto QSPIDLEN_LSB);
                        t_dir       <= regs_q(SLOT_CMD)(QSPIDIR_LSB);
                        t_cmd       <= regs_q(SLOT_CMD)(QSPICMD_MSB downto QSPICMD_LSB);
                        t_addr      <= regs_q(SLOT_ADR);
                        t_sreg      <= regs_q(SLOT_CMD)(QSPICMD_MSB downto QSPICMD_LSB) & x"000000";
                        edge_cnt    <= 2 * (8 / width_bits(q_cmdw));
                        state       <= ST_CMD;
                    end if;

                -- edge_cnt counts SCK edges, two per bit: sample on even counts, shift out on odd ones
                when ST_CMD | ST_ADDR | ST_DUMMY =>
                    sck <= not sck;
                    if edge_cnt = 1 then
                        fold_from(state);
                    else
                        edge_cnt <= edge_cnt - 1;
                        if edge_cnt mod 2 = 1 then
                            if state = ST_CMD then
                                t_sreg <= shift_in(t_sreg, t_cmdw, "0000");
                            elsif state = ST_ADDR then
                                t_sreg <= shift_in(t_sreg, t_adrw, "0000");
                            end if;
                        end if;
                    end if;

                when ST_DATA =>
                    sck <= not sck;
                    if edge_cnt = 1 then
                        if t_dir = '1' then
                            QSPIxRX     <= rx_sreg;
                            rx_tgl      <= not rx_tgl;
                            rxfull_flag <= '1';
                        end if;
                        tcif_flag <= '1';
                        state     <= ST_DONE;
                    else
                        edge_cnt <= edge_cnt - 1;
                        if t_dir = '1' and edge_cnt mod 2 = 0 then
                            rx_sreg <= shift_in(rx_sreg, t_datw, io_in);
                        elsif t_dir = '0' and edge_cnt mod 2 = 1 then
                            t_sreg <= shift_in(t_sreg, t_datw, "0000");
                        end if;
                    end if;

                when ST_DONE =>
                    state <= ST_IDLE;
                    sck   <= q_cpol;

            end case;
        end if;

        if resetn = '0' then
            QSPIxRX <= (others => '0');
            rx_tgl  <= '0';
        end if;

        if resetn = '0' or clr_txeif = '1' then
            txeif_flag <= '0';
        end if;
        if resetn = '0' or clr_rxfull = '1' then
            rxfull_flag <= '0';
        end if;
        if resetn = '0' or clr_tcif = '1' then
            tcif_flag <= '0';
        end if;
    end process;

    io_mux: process(state, t_cmdw, t_adrw, t_datw, t_dir, t_sreg)
        variable w : std_logic_vector(1 downto 0);
    begin
        case state is
            when ST_CMD  => w := t_cmdw;
            when ST_ADDR => w := t_adrw;
            when others  => w := t_datw;
        end case;

        io_out <= (others => '0');
        io_dir <= (others => '0');
        if state = ST_CMD or state = ST_ADDR or (state = ST_DATA and t_dir = '0') then
            case width_bits(w) is
                when 1 =>
                    io_dir <= "1101";
                    io_out <= "110" & t_sreg(31);
                when 2 =>
                    io_dir <= "1111";
                    io_out <= "11" & t_sreg(31 downto 30);
                when others =>
                    io_dir <= "1111";
                    io_out <= t_sreg(31 downto 28);
            end case;
        elsif state = ST_DATA and width_bits(w) = 1 then
            io_dir <= "1101";
            io_out <= "1100";
        end if;
    end process;

end behavioral;
