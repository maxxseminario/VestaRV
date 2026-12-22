-- VestaRV: timer
-- 32-bit timer with a selectable divided clock, three compare channels, two captures and one IRQ per event.
-- en_mem and wen are active-low.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
library work;
use work.constants.all;
use work.timer_regs_pkg.all;

entity TIMER is
    port (
        mclk         : in  std_logic;
        smclk        : in  std_logic;
        clk_lfxt     : in  std_logic;
        clk_hfxt     : in  std_logic;
        resetn       : in  std_logic;

        irq_cap0     : out std_logic;
        irq_cap1     : out std_logic;
        irq_ovf      : out std_logic;
        irq_cmp0     : out std_logic;
        irq_cmp1     : out std_logic;
        irq_cmp2     : out std_logic;

        clk_mem      : in  std_logic;
        en_mem       : in  std_logic;
        wen          : in  std_logic_vector(3 downto 0);
        addr_periph  : in  std_logic_vector(7 downto 2);
        write_data   : in  std_logic_vector(31 downto 0);
        read_data    : out std_logic_vector(31 downto 0);

        cmp0_ren_in  : in  std_logic;
        cmp0_out     : out std_logic;
        cmp0_dir     : out std_logic;
        cmp0_ren     : out std_logic;

        cmp1_ren_in  : in  std_logic;
        cmp1_out     : out std_logic;
        cmp1_dir     : out std_logic;
        cmp1_ren     : out std_logic;

        cap0_ren_in  : in  std_logic;
        cap0_in      : in  std_logic;
        cap0_dir     : out std_logic;
        cap0_ren     : out std_logic;

        cap1_ren_in  : in  std_logic;
        cap1_in      : in  std_logic;
        cap1_dir     : out std_logic;
        cap1_ren     : out std_logic;

        evt_compare0 : out std_logic;
        evt_overflow : out std_logic;

        task_start   : in  std_logic := '0';
        task_stop    : in  std_logic := '0';

        clk_req      : out std_logic_vector(2 downto 0)
    );
end TIMER;

architecture rtl of TIMER is

    function bin2gray(b : std_logic_vector) return std_logic_vector is
    begin
        return b xor ('0' & b(b'high downto 1));
    end function;

    function gray2bin(g : std_logic_vector) return std_logic_vector is
        variable b : std_logic_vector(g'range);
    begin
        b(g'high) := g(g'high);
        for i in g'high - 1 downto g'low loop
            b(i) := b(i + 1) xor g(i);
        end loop;
        return b;
    end function;

    signal regs_q, hw_rd_s, hw_set_s, hw_clr_s, w1c_s : reg_arr_t;
    signal wr_str, wrh_s                              : std_logic_vector(0 to NWORDS-1);
    signal cr, sr_rd                                  : std_logic_vector(31 downto 0);

    signal clock_divider                                      : std_logic_vector(3 downto 0);
    signal timer_enable                                       : std_logic;
    signal compare0_init_level, compare1_init_level           : std_logic;
    signal compare0_reg, compare1_reg, compare2_reg           : std_logic_vector(31 downto 0);
    signal timer_value_write                                  : std_logic_vector(31 downto 0);
    signal status_reg, status_reg_mem, status_reg_rd          : std_logic_vector(7 downto 0);
    signal sr_clr_now, sr_clr_pipe0, sr_clr_pipe1             : std_logic_vector(7 downto 0);

    signal clock_mux_output, clock_source, timer_clock        : std_logic;
    signal mux_en                                             : std_logic_vector(3 downto 0);
    signal divider_enable, divider_input                      : std_logic;
    signal divider_counter                                    : std_logic_vector(14 downto 0);

    signal timer_value, timer_value_next                      : std_logic_vector(31 downto 0);
    signal timer_gray, timer_gray_s2, timer_value_mem         : std_logic_vector(31 downto 0);
    signal val_wr_now, latch_timer_value                      : std_logic;
    signal val_wr_pipe                                        : std_logic_vector(1 downto 0);
    signal timer_overflowing, clear_timer_value               : std_logic;
    signal evt_cmp0_tgl, evt_ovf_tgl                          : std_logic;

    signal compare0_output, compare1_output                   : std_logic;
    signal compare0_int_flag, compare1_int_flag               : std_logic;
    signal compare2_int_flag, overflow_int_flag               : std_logic;
    signal capture0_int_flag, capture1_int_flag               : std_logic;
    signal clear_compare0_flag, clear_compare1_flag           : std_logic;
    signal clear_compare2_flag, clear_overflow_flag           : std_logic;
    signal clear_capture0_flag, clear_capture1_flag           : std_logic;

    signal capture0_lvl, capture0_s3, capture0_edge           : std_logic;
    signal capture1_lvl, capture1_s3, capture1_edge           : std_logic;
    signal capture0_s2, capture1_s2                           : std_logic_vector(0 downto 0);
    signal capture0_reg, capture1_reg                         : std_logic_vector(31 downto 0);
    signal capture0_mem, capture1_mem                         : std_logic_vector(31 downto 0);
    signal capture0_tgl, capture1_tgl                         : std_logic;
    signal cap0_tgl_prev, cap1_tgl_prev                       : std_logic;
    signal capture0_late, capture1_late                       : std_logic;
    signal cap_tgl_d, cap_tgl_q                               : std_logic_vector(1 downto 0);

begin

    cr                  <= regs_q(RegSlotTIMxCR);
    clock_divider       <= regs_q(RegSlotTIMxCR)(DIV_MSB downto DIV_LSB);
    timer_enable        <= regs_q(RegSlotTIMxCR)(TEN_LSB);
    compare0_init_level <= regs_q(RegSlotTIMxCR)(CMP0IH_LSB);
    compare1_init_level <= regs_q(RegSlotTIMxCR)(CMP1IH_LSB);
    compare0_reg        <= regs_q(RegSlotTIMxCMP0);
    compare1_reg        <= regs_q(RegSlotTIMxCMP1);
    compare2_reg        <= regs_q(RegSlotTIMxCMP2);
    timer_value_write   <= regs_q(RegSlotTIMxVAL);

    status_reg <= (
        CMP1OUT_LSB => compare1_output,
        CMP0OUT_LSB => compare0_output,
        CAP1IF_LSB  => capture1_int_flag,
        CAP0IF_LSB  => capture0_int_flag,
        OVIF_LSB    => overflow_int_flag,
        CMP2IF_LSB  => compare2_int_flag,
        CMP1IF_LSB  => compare1_int_flag,
        CMP0IF_LSB  => compare0_int_flag
    );

    cap0_dir <= '0';
    cap0_ren <= cap0_ren_in;
    cap1_dir <= '0';
    cap1_ren <= cap1_ren_in;
    cmp0_dir <= '1';
    cmp0_ren <= cmp0_ren_in;
    cmp1_dir <= '1';
    cmp1_ren <= cmp1_ren_in;
    cmp0_out <= compare0_output;
    cmp1_out <= compare1_output;

    irq_cap0 <= (capture0_int_flag or capture0_late) and cr(CAP0IE_LSB);
    irq_cap1 <= (capture1_int_flag or capture1_late) and cr(CAP1IE_LSB);
    irq_ovf  <= overflow_int_flag and cr(OVIE_LSB);
    irq_cmp0 <= compare0_int_flag and cr(CMP0IE_LSB);
    irq_cmp1 <= compare1_int_flag and cr(CMP1IE_LSB);
    irq_cmp2 <= compare2_int_flag and cr(CMP2IE_LSB);

    clk_mux: entity work.ClockMuxGlitchFree
        generic map (CLK_COUNT => 4, SEL_WIDTH => 2, CLK_DEFAULT => 0)
        port map (
            resetn   => resetn,
            Sel      => cr(SSEL_MSB downto SSEL_LSB),
            ClkIn(0) => smclk,
            ClkIn(1) => mclk,
            ClkIn(2) => clk_lfxt,
            ClkIn(3) => clk_hfxt,
            ClkEn    => mux_en,
            ClkOut   => clock_mux_output);

    -- The mux cannot leave a stopped clock. SMCLKOFF still stops a timer that stays on SMCLK.
    clk_req(2) <= mux_en(3);
    clk_req(1) <= mux_en(2);
    clk_req(0) <= mux_en(0) when cr(SSEL_MSB downto SSEL_LSB) /= "00" else '0';

    clock_gate_timer: entity work.ClkGate
        port map (ClkIn => clock_mux_output, En => timer_enable, ClkOut => clock_source);

    divider_enable <= '1' when timer_enable = '1' and clock_divider /= "0000" else '0';

    clock_gate_divider: entity work.ClkGate
        port map (ClkIn => clock_mux_output, En => divider_enable, ClkOut => divider_input);

    divider_process: process(resetn, divider_input, timer_enable, clock_divider)
    begin
        if resetn = '0' or timer_enable = '0' or clock_divider = "0000" then
            divider_counter <= (others => '0');
        elsif rising_edge(divider_input) then
            divider_counter <= divider_counter + 1;
        end if;
    end process;

    with clock_divider select timer_clock <=
        clock_source         when "0000",
        divider_counter(0)   when "0001",
        divider_counter(1)   when "0010",
        divider_counter(2)   when "0011",
        divider_counter(3)   when "0100",
        divider_counter(4)   when "0101",
        divider_counter(5)   when "0110",
        divider_counter(6)   when "0111",
        divider_counter(7)   when "1000",
        divider_counter(8)   when "1001",
        divider_counter(9)   when "1010",
        divider_counter(10)  when "1011",
        divider_counter(11)  when "1100",
        divider_counter(12)  when "1101",
        divider_counter(13)  when "1110",
        divider_counter(14)  when others;

    timer_value_next  <= timer_value + 1;
    clear_timer_value <= '1' when cr(CMP2RST_LSB) = '1' and timer_value = compare2_reg else '0';
    timer_overflowing <= '1' when timer_value = X"FFFFFFFF" else '0';

    timer_counter: process(resetn, timer_clock, latch_timer_value, timer_value_write)
    begin
        if resetn = '0' then
            timer_value <= (others => '0');
        elsif latch_timer_value = '1' then
            timer_value <= timer_value_write;
        elsif rising_edge(timer_clock) then
            if clear_timer_value = '1' then
                timer_value <= (others => '0');
            else
                timer_value <= timer_value_next;
            end if;
        end if;
    end process;

    -- Always bin2gray(timer_value), registered: one bit changes per count, so all 32 bits may share one synchronizer.
    timer_gray_mirror: process(resetn, timer_clock, latch_timer_value, timer_value_write)
    begin
        if resetn = '0' then
            timer_gray <= (others => '0');
        elsif latch_timer_value = '1' then
            timer_gray <= bin2gray(timer_value_write);
        elsif rising_edge(timer_clock) then
            if clear_timer_value = '1' then
                timer_gray <= (others => '0');
            else
                timer_gray <= bin2gray(timer_value_next);
            end if;
        end if;
    end process;

    u_sync_timer_gray : entity work.sync
        generic map (WIDTH => 32, DEPTH => 2)
        port map (clk => clk_mem, areset => resetn, d => timer_gray, q => timer_gray_s2);

    timer_value_cdc: process(resetn, clk_mem)
    begin
        if resetn = '0' then
            timer_value_mem <= (others => '0');
        elsif rising_edge(clk_mem) then
            timer_value_mem <= gray2bin(timer_gray_s2);
        end if;
    end process;

    -- Each capture register and its toggle must be written on the same edge.
    capture0_lvl <= '0' when cr(CAP0EN_LSB) = '0' else cap0_in xor cr(CAP0FE_LSB);

    u_sync_capture0_lvl : entity work.sync
        generic map (WIDTH => 1, DEPTH => 2)
        port map (clk => timer_clock, areset => resetn, d(0) => capture0_lvl, q => capture0_s2);

    capture0_edge_proc: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            capture0_s3 <= '0';
        elsif rising_edge(timer_clock) then
            capture0_s3 <= capture0_s2(0);
        end if;
    end process;

    capture0_edge <= capture0_s2(0) and not capture0_s3;

    capture0_process: process(resetn, clear_capture0_flag, timer_clock)
    begin
        if resetn = '0' then
            capture0_reg <= (others => '0');
            capture0_tgl <= '0';
        elsif rising_edge(timer_clock) then
            if capture0_edge = '1' then
                capture0_reg      <= timer_value;
                capture0_int_flag <= '1';
                capture0_tgl      <= not capture0_tgl;
            end if;
        end if;

        if resetn = '0' or clear_capture0_flag = '1' then
            capture0_int_flag <= '0';
        end if;
    end process;

    capture1_lvl <= '0' when cr(CAP1EN_LSB) = '0' else cap1_in xor cr(CAP1FE_LSB);

    u_sync_capture1_lvl : entity work.sync
        generic map (WIDTH => 1, DEPTH => 2)
        port map (clk => timer_clock, areset => resetn, d(0) => capture1_lvl, q => capture1_s2);

    capture1_edge_proc: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            capture1_s3 <= '0';
        elsif rising_edge(timer_clock) then
            capture1_s3 <= capture1_s2(0);
        end if;
    end process;

    capture1_edge <= capture1_s2(0) and not capture1_s3;

    capture1_process: process(resetn, clear_capture1_flag, timer_clock)
    begin
        if resetn = '0' then
            capture1_reg <= (others => '0');
            capture1_tgl <= '0';
        elsif rising_edge(timer_clock) then
            if capture1_edge = '1' then
                capture1_reg      <= timer_value;
                capture1_int_flag <= '1';
                capture1_tgl      <= not capture1_tgl;
            end if;
        end if;

        if resetn = '0' or clear_capture1_flag = '1' then
            capture1_int_flag <= '0';
        end if;
    end process;

    overflow_process: process(resetn, timer_clock, clear_overflow_flag)
    begin
        if resetn = '0' or clear_overflow_flag = '1' then
            overflow_int_flag <= '0';
        elsif rising_edge(timer_clock) then
            if timer_overflowing = '1' then
                overflow_int_flag <= '1';
            end if;
        end if;
    end process;

    evfab_tgl_process: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            evt_cmp0_tgl <= '0';
            evt_ovf_tgl  <= '0';
        elsif rising_edge(timer_clock) then
            if timer_value = compare0_reg then
                evt_cmp0_tgl <= not evt_cmp0_tgl;
            end if;
            if timer_overflowing = '1' then
                evt_ovf_tgl <= not evt_ovf_tgl;
            end if;
        end if;
    end process;
    evt_compare0 <= evt_cmp0_tgl;
    evt_overflow <= evt_ovf_tgl;

    compare_process: process(resetn, timer_clock, timer_enable, clear_compare0_flag, clear_compare1_flag,
                             compare0_init_level, compare1_init_level)
    begin
        if resetn = '0' or timer_enable = '0' then
            compare0_output <= compare0_init_level;
            compare1_output <= compare1_init_level;
        elsif rising_edge(timer_clock) then
            if timer_value = compare0_reg then
                compare0_int_flag <= '1';
                compare0_output   <= not compare0_init_level;
            end if;
            if timer_value = compare1_reg then
                compare1_int_flag <= '1';
                compare1_output   <= not compare1_init_level;
            end if;
            if clear_timer_value = '1' or timer_overflowing = '1' then
                compare0_output <= compare0_init_level;
                compare1_output <= compare1_init_level;
            end if;
        end if;

        if resetn = '0' or clear_compare0_flag = '1' then
            compare0_int_flag <= '0';
        end if;
        if resetn = '0' or clear_compare1_flag = '1' then
            compare1_int_flag <= '0';
        end if;
    end process;

    compare2_process: process(resetn, timer_clock, clear_compare2_flag, timer_enable)
    begin
        if resetn = '0' or clear_compare2_flag = '1' or timer_enable = '0' then
            compare2_int_flag <= '0';
        elsif rising_edge(timer_clock) then
            if clear_timer_value = '1' then
                compare2_int_flag <= '1';
            end if;
        end if;
    end process;

    u_sync_status_reg : entity work.sync
        generic map (WIDTH => 8, DEPTH => 2)
        port map (clk => clk_mem, areset => resetn, d => status_reg, q => status_reg_mem);

    cap_tgl_d <= capture1_tgl & capture0_tgl;
    u_sync_cap_tgl : entity work.sync
        generic map (WIDTH => 2, DEPTH => 2)
        port map (clk => clk_mem, areset => resetn, d => cap_tgl_d, q => cap_tgl_q);

    -- The late flags keep a capture whose flag the clear of the one before swallows.
    cap_cap_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            capture0_late <= '0';
            capture1_late <= '0';
            cap0_tgl_prev <= '0';
            cap1_tgl_prev <= '0';
            capture0_mem  <= (others => '0');
            capture1_mem  <= (others => '0');
        elsif rising_edge(clk_mem) then
            cap0_tgl_prev <= cap_tgl_q(0);
            cap1_tgl_prev <= cap_tgl_q(1);
            capture0_late <= capture0_late and not sr_clr_now(CAP0IF_LSB);
            capture1_late <= capture1_late and not sr_clr_now(CAP1IF_LSB);
            if cap_tgl_q(0) /= cap0_tgl_prev then
                capture0_late <= '1';
                capture0_mem  <= capture0_reg;
            end if;
            if cap_tgl_q(1) /= cap1_tgl_prev then
                capture1_late <= '1';
                capture1_mem  <= capture1_reg;
            end if;
        end if;
    end process;

    sr_clr_now <= W1C(RegSlotTIMxSR)(7 downto 0) and write_data(7 downto 0)
                  when wrh_s(RegSlotTIMxSR) = '1' and wen(0) = '0' else (others => '0');

    sr_shadow_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            sr_clr_pipe0 <= (others => '0');
            sr_clr_pipe1 <= (others => '0');
        elsif rising_edge(clk_mem) then
            sr_clr_pipe0 <= sr_clr_now;
            sr_clr_pipe1 <= sr_clr_pipe0;
        end if;
    end process;

    status_reg_rd <= (status_reg_mem and not (sr_clr_pipe0 or sr_clr_pipe1))
                     or ("00" & capture1_late & capture0_late & "0000");

    sr_rd   <= (31 downto status_reg_rd'high + 1 => '0') & status_reg_rd;
    hw_rd_s <= (RegSlotTIMxSR   => sr_rd,
                RegSlotTIMxVAL  => timer_value_mem,
                RegSlotTIMxCAP0 => capture0_mem,
                RegSlotTIMxCAP1 => capture1_mem,
                others          => (others => '0'));

    hw_set_s <= (RegSlotTIMxCR => (TEN_LSB => task_start, others => '0'), others => (others => '0'));
    hw_clr_s <= (RegSlotTIMxCR => (TEN_LSB => task_stop,  others => '0'), others => (others => '0'));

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
            RDTHRU      => "00100000",
            WIDEWR      => "00100000",
            STROBE_HOLD => true)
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
            hw_set      => hw_set_s,
            hw_clr      => hw_clr_s,
            wr_hit      => wrh_s,
            wr_strobe   => wr_str,
            w1c_hit     => w1c_s);

    -- The load and clears are asynchronous in timer_clock, where the strobe alone could be a runt; two stages widen
    -- each.
    val_wr_now        <= wrh_s(RegSlotTIMxVAL);
    latch_timer_value <= wr_str(RegSlotTIMxVAL) or val_wr_now or val_wr_pipe(0) or val_wr_pipe(1);

    val_wr_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            val_wr_pipe <= (others => '0');
        elsif rising_edge(clk_mem) then
            if val_wr_now = '1' then
                val_wr_pipe <= (others => '1');
            else
                val_wr_pipe <= '0' & val_wr_pipe(1);
            end if;
        end if;
    end process;

    clear_compare0_flag <= w1c_s(RegSlotTIMxSR)(CMP0IF_LSB) or sr_clr_now(CMP0IF_LSB)
                           or sr_clr_pipe0(CMP0IF_LSB) or sr_clr_pipe1(CMP0IF_LSB);
    clear_compare1_flag <= w1c_s(RegSlotTIMxSR)(CMP1IF_LSB) or sr_clr_now(CMP1IF_LSB)
                           or sr_clr_pipe0(CMP1IF_LSB) or sr_clr_pipe1(CMP1IF_LSB);
    clear_compare2_flag <= w1c_s(RegSlotTIMxSR)(CMP2IF_LSB) or sr_clr_now(CMP2IF_LSB)
                           or sr_clr_pipe0(CMP2IF_LSB) or sr_clr_pipe1(CMP2IF_LSB);
    clear_overflow_flag <= w1c_s(RegSlotTIMxSR)(OVIF_LSB)   or sr_clr_now(OVIF_LSB)
                           or sr_clr_pipe0(OVIF_LSB)   or sr_clr_pipe1(OVIF_LSB);
    clear_capture0_flag <= w1c_s(RegSlotTIMxSR)(CAP0IF_LSB) or sr_clr_now(CAP0IF_LSB)
                           or sr_clr_pipe0(CAP0IF_LSB) or sr_clr_pipe1(CAP0IF_LSB);
    clear_capture1_flag <= w1c_s(RegSlotTIMxSR)(CAP1IF_LSB) or sr_clr_now(CAP1IF_LSB)
                           or sr_clr_pipe0(CAP1IF_LSB) or sr_clr_pipe1(CAP1IF_LSB);

end rtl;
