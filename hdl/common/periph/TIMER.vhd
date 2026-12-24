-- VestaRV: timer
-- 32-bit timer with a selectable divided clock, three compare channels, two captures and one IRQ per event.
-- en_mem and wen are active-low.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library work;
use work.constants.all;
use work.timer_regs_pkg.all;

entity TIMER is
    port (
        -- Clocks and reset
        mclk         : in  std_logic;
        smclk        : in  std_logic;
        clk_lfxt     : in  std_logic;
        clk_hfxt     : in  std_logic;
        resetn       : in  std_logic;

        -- Interrupts
        irq_cap0     : out std_logic;
        irq_cap1     : out std_logic;
        irq_ovf      : out std_logic;
        irq_cmp0     : out std_logic;
        irq_cmp1     : out std_logic;
        irq_cmp2     : out std_logic;

        -- Register bus
        clk_mem      : in  std_logic;
        en_mem       : in  std_logic;
        wen          : in  std_logic_vector(3 downto 0);
        addr_periph  : in  std_logic_vector(7 downto 2);
        write_data   : in  std_logic_vector(31 downto 0);
        read_data    : out std_logic_vector(31 downto 0);

        -- Compare output pins
        cmp0_ren_in  : in  std_logic;
        cmp0_out     : out std_logic;
        cmp0_dir     : out std_logic;
        cmp0_ren     : out std_logic;

        cmp1_ren_in  : in  std_logic;
        cmp1_out     : out std_logic;
        cmp1_dir     : out std_logic;
        cmp1_ren     : out std_logic;

        -- Capture input pins
        cap0_ren_in  : in  std_logic;
        cap0_in      : in  std_logic;
        cap0_dir     : out std_logic;
        cap0_ren     : out std_logic;

        cap1_ren_in  : in  std_logic;
        cap1_in      : in  std_logic;
        cap1_dir     : out std_logic;
        cap1_ren     : out std_logic;

        -- Event fabric
        evt_compare0 : out std_logic;
        evt_overflow : out std_logic;

        task_start   : in  std_logic := '0';
        task_stop    : in  std_logic := '0';

        -- Clocks the timer still needs
        clk_req      : out std_logic_vector(2 downto 0)
    );
end TIMER;

architecture rtl of TIMER is

    -- === Functions ===
    -- Binary to Gray code
    function bin2gray(b : std_logic_vector) return std_logic_vector is
    begin
        return b xor ('0' & b(b'high downto 1));
    end function;

    -- Gray code to binary
    function gray2bin(g : std_logic_vector) return std_logic_vector is
        variable b : std_logic_vector(g'range);
    begin
        b(g'high) := g(g'high);
        for i in g'high - 1 downto g'low loop
            b(i) := b(i + 1) xor g(i);
        end loop;
        return b;
    end function;

    -- === Signal declarations ===
    -- Register file
    signal regs_q   : reg_arr_t;
    signal hw_rd_s  : reg_arr_t;
    signal hw_set_s : reg_arr_t;
    signal hw_clr_s : reg_arr_t;
    signal wr_str   : std_logic_vector(0 to NWORDS-1);
    signal wrh_s    : std_logic_vector(0 to NWORDS-1);
    signal cr       : std_logic_vector(31 downto 0);
    signal sr_rd    : std_logic_vector(31 downto 0);

    -- Register fields
    signal clock_divider       : std_logic_vector(3 downto 0);
    signal timer_enable        : std_logic;
    signal compare0_init_level : std_logic;
    signal compare1_init_level : std_logic;
    signal compare0_reg        : std_logic_vector(31 downto 0);
    signal compare1_reg        : std_logic_vector(31 downto 0);
    signal compare2_reg        : std_logic_vector(31 downto 0);
    signal timer_value_write   : std_logic_vector(31 downto 0);

    -- Compare outputs and status flags
    signal outputs     : std_logic_vector(CMP1OUT_LSB downto CMP0OUT_LSB);
    signal outputs_mem : std_logic_vector(CMP1OUT_LSB downto CMP0OUT_LSB);
    signal sr_evt      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_off      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_clr      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_new      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_flags    : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);

    -- Timer clock and divider
    signal clock_mux_output : std_logic;
    signal clock_source     : std_logic;
    signal timer_clock      : std_logic;
    signal mux_en           : std_logic_vector(3 downto 0);
    signal divider_enable   : std_logic;
    signal divider_input    : std_logic;
    signal divider_counter  : std_logic_vector(14 downto 0);

    -- Counter and its copy for register reads
    signal timer_value      : std_logic_vector(31 downto 0);
    signal timer_value_next : std_logic_vector(31 downto 0);
    signal timer_gray       : std_logic_vector(31 downto 0);
    signal timer_gray_s2    : std_logic_vector(31 downto 0);
    signal timer_value_mem  : std_logic_vector(31 downto 0);

    -- Counter load and rollover
    signal val_wr_now        : std_logic;
    signal latch_timer_value : std_logic;
    signal val_wr_pipe       : std_logic_vector(1 downto 0);
    signal timer_overflowing : std_logic;
    signal clear_timer_value : std_logic;

    -- Event toggles
    signal evt_cmp0_tgl : std_logic;
    signal evt_ovf_tgl  : std_logic;

    -- Compare outputs
    signal compare0_output : std_logic;
    signal compare1_output : std_logic;

    -- Capture channels
    signal capture0_lvl  : std_logic;
    signal capture0_s3   : std_logic;
    signal capture0_edge : std_logic;
    signal capture1_lvl  : std_logic;
    signal capture1_s3   : std_logic;
    signal capture1_edge : std_logic;
    signal capture0_s2   : std_logic_vector(0 downto 0);
    signal capture1_s2   : std_logic_vector(0 downto 0);
    signal capture0_reg  : std_logic_vector(31 downto 0);
    signal capture1_reg  : std_logic_vector(31 downto 0);
    signal capture0_mem  : std_logic_vector(31 downto 0);
    signal capture1_mem  : std_logic_vector(31 downto 0);

begin

    -- === Registers and outputs ===
    -- Register fields
    cr                  <= regs_q(RegSlotTIMxCR);
    clock_divider       <= regs_q(RegSlotTIMxCR)(DIV_MSB downto DIV_LSB);
    timer_enable        <= regs_q(RegSlotTIMxCR)(TEN_LSB);
    compare0_init_level <= regs_q(RegSlotTIMxCR)(CMP0IH_LSB);
    compare1_init_level <= regs_q(RegSlotTIMxCR)(CMP1IH_LSB);
    compare0_reg        <= regs_q(RegSlotTIMxCMP0);
    compare1_reg        <= regs_q(RegSlotTIMxCMP1);
    compare2_reg        <= regs_q(RegSlotTIMxCMP2);
    timer_value_write   <= regs_q(RegSlotTIMxVAL);

    -- Pin outputs and directions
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

    -- Interrupts
    irq_cap0 <= sr_flags(CAP0IF_LSB) and cr(CAP0IE_LSB);
    irq_cap1 <= sr_flags(CAP1IF_LSB) and cr(CAP1IE_LSB);
    irq_ovf  <= sr_flags(OVIF_LSB) and cr(OVIE_LSB);
    irq_cmp0 <= sr_flags(CMP0IF_LSB) and cr(CMP0IE_LSB);
    irq_cmp1 <= sr_flags(CMP1IF_LSB) and cr(CMP1IE_LSB);
    irq_cmp2 <= sr_flags(CMP2IF_LSB) and cr(CMP2IE_LSB);

    -- === Timer clock ===
    -- Clock source select
    clk_mux: entity work.ClockMuxGlitchFree
        generic map (
            CLK_COUNT   => 4,
            SEL_WIDTH   => 2,
            CLK_DEFAULT => 0
        )
        port map (
            resetn   => resetn,
            Sel      => cr(SSEL_MSB downto SSEL_LSB),
            ClkIn(0) => smclk,
            ClkIn(1) => mclk,
            ClkIn(2) => clk_lfxt,
            ClkIn(3) => clk_hfxt,
            ClkEn    => mux_en,
            ClkOut   => clock_mux_output
        );

    -- The mux cannot leave a stopped clock. SMCLKOFF still stops a timer that stays on SMCLK.
    clk_req(2) <= mux_en(3);
    clk_req(1) <= mux_en(2);
    clk_req(0) <= mux_en(0) when cr(SSEL_MSB downto SSEL_LSB) /= "00" else '0';

    -- Stops the clock while the timer is off
    clock_gate_timer: entity work.ClkGate
        port map (
            ClkIn  => clock_mux_output,
            En     => timer_enable,
            ClkOut => clock_source
        );

    -- Divider clock, off when no division is needed
    divider_enable <= '1' when timer_enable = '1' and clock_divider /= "0000" else '0';

    clock_gate_divider: entity work.ClkGate
        port map (
            ClkIn  => clock_mux_output,
            En     => divider_enable,
            ClkOut => divider_input
        );

    -- Clock divider
    divider_process: process(
        resetn,
        divider_input,
        timer_enable,
        clock_divider)
    begin
        if resetn = '0' or timer_enable = '0' or clock_divider = "0000" then
            divider_counter <= (others => '0');
        elsif rising_edge(divider_input) then
            divider_counter <= std_logic_vector(unsigned(divider_counter) + 1);
        end if;
    end process;

    -- Divider output select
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

    -- === Counter ===
    -- Next value, reset on compare 2 and overflow
    timer_value_next  <= std_logic_vector(unsigned(timer_value) + 1);
    clear_timer_value <= '1' when cr(CMP2RST_LSB) = '1' and timer_value = compare2_reg else '0';
    timer_overflowing <= '1' when timer_value = X"FFFFFFFF" else '0';

    -- Counts up, or loads a value written by software
    timer_counter: process(
        resetn,
        timer_clock,
        latch_timer_value,
        timer_value_write)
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
    timer_gray_mirror: process(
        resetn,
        timer_clock,
        latch_timer_value,
        timer_value_write)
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

    -- Counter value into the bus domain
    u_sync_timer_gray : entity work.sync
        generic map (
            WIDTH => 32,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => timer_gray,
            q      => timer_gray_s2
        );

    -- Converts the counter value back to binary
    timer_value_cdc: process(resetn, clk_mem)
    begin
        if resetn = '0' then
            timer_value_mem <= (others => '0');
        elsif rising_edge(clk_mem) then
            timer_value_mem <= gray2bin(timer_gray_s2);
        end if;
    end process;

    -- === Capture channels ===
    -- Capture 0 input, with the active edge made rising
    capture0_lvl <= '0' when cr(CAP0EN_LSB) = '0' else cap0_in xor cr(CAP0FE_LSB);

    u_sync_capture0_lvl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => timer_clock,
            areset => resetn,
            d(0)   => capture0_lvl,
            q      => capture0_s2
        );

    -- Finds the capture 0 edge
    capture0_edge_proc: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            capture0_s3 <= '0';
        elsif rising_edge(timer_clock) then
            capture0_s3 <= capture0_s2(0);
        end if;
    end process;

    capture0_edge <= capture0_s2(0) and not capture0_s3;

    -- Stores the counter on a capture 0 edge
    capture0_process: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            capture0_reg <= (others => '0');
        elsif rising_edge(timer_clock) then
            if capture0_edge = '1' then
                capture0_reg <= timer_value;
            end if;
        end if;
    end process;

    -- Capture 1 input, with the active edge made rising
    capture1_lvl <= '0' when cr(CAP1EN_LSB) = '0' else cap1_in xor cr(CAP1FE_LSB);

    u_sync_capture1_lvl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => timer_clock,
            areset => resetn,
            d(0)   => capture1_lvl,
            q      => capture1_s2
        );

    -- Finds the capture 1 edge
    capture1_edge_proc: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            capture1_s3 <= '0';
        elsif rising_edge(timer_clock) then
            capture1_s3 <= capture1_s2(0);
        end if;
    end process;

    capture1_edge <= capture1_s2(0) and not capture1_s3;

    -- Stores the counter on a capture 1 edge
    capture1_process: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            capture1_reg <= (others => '0');
        elsif rising_edge(timer_clock) then
            if capture1_edge = '1' then
                capture1_reg <= timer_value;
            end if;
        end if;
    end process;

    -- === Events and compare outputs ===
    -- Toggles for the event fabric
    evfab_tgl_process: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            evt_cmp0_tgl <= '0';
            evt_ovf_tgl  <= '0';
        elsif rising_edge(timer_clock) then
            evt_cmp0_tgl <= evt_cmp0_tgl xor sr_evt(CMP0IF_LSB);
            evt_ovf_tgl  <= evt_ovf_tgl xor sr_evt(OVIF_LSB);
        end if;
    end process;
    evt_compare0 <= evt_cmp0_tgl;
    evt_overflow <= evt_ovf_tgl;

    -- Sets each output on a match and restores it at rollover
    compare_process: process(
        resetn,
        timer_clock,
        timer_enable,
        compare0_init_level,
        compare1_init_level)
    begin
        if resetn = '0' or timer_enable = '0' then
            compare0_output <= compare0_init_level;
            compare1_output <= compare1_init_level;
        elsif rising_edge(timer_clock) then
            if sr_evt(CMP0IF_LSB) = '1' then
                compare0_output <= not compare0_init_level;
            end if;
            if sr_evt(CMP1IF_LSB) = '1' then
                compare1_output <= not compare1_init_level;
            end if;
            if clear_timer_value = '1' or timer_overflowing = '1' then
                compare0_output <= compare0_init_level;
                compare1_output <= compare1_init_level;
            end if;
        end if;
    end process;

    -- === Status flags ===
    -- Flag events
    sr_evt <= (
        CAP1IF_LSB => capture1_edge,
        CAP0IF_LSB => capture0_edge,
        OVIF_LSB   => timer_overflowing,
        CMP2IF_LSB => clear_timer_value,
        CMP1IF_LSB => bool2sl(timer_value = compare1_reg),
        CMP0IF_LSB => bool2sl(timer_value = compare0_reg)
    );

    -- Flag clears from software and from a stopped timer
    sr_off <= (
        CMP2IF_LSB => not timer_enable,
        others     => '0'
    );
    sr_clr <= (W1C(RegSlotTIMxSR)(sr_clr'range) and write_data(sr_clr'range) and
               (sr_clr'range => wrh_s(RegSlotTIMxSR) and not wen(0))) or sr_off;

    -- Sticky status flags
    u_flags: entity work.w1c_flags
        generic map (WIDTH => sr_evt'length)
        port map (
            clk    => timer_clock,
            ClkMem => clk_mem,
            resetn => resetn,
            evt    => sr_evt,
            clr    => sr_clr,
            new_q  => sr_new,
            flags  => sr_flags
        );

    -- Compare output levels into the bus domain
    outputs <= compare1_output & compare0_output;
    u_sync_outputs : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => outputs,
            q      => outputs_mem
        );

    -- Captured values for register reads
    capture_mem_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            capture0_mem <= (others => '0');
            capture1_mem <= (others => '0');
        elsif rising_edge(clk_mem) then
            if sr_new(CAP0IF_LSB) = '1' then
                capture0_mem <= capture0_reg;
            end if;
            if sr_new(CAP1IF_LSB) = '1' then
                capture1_mem <= capture1_reg;
            end if;
        end if;
    end process;

    -- === Registers ===
    -- Hardware status for register reads
    sr_rd   <= (31 downto CMP1OUT_LSB + 1 => '0') & outputs_mem & sr_flags;
    hw_rd_s <= (
        RegSlotTIMxSR   => sr_rd,
        RegSlotTIMxVAL  => timer_value_mem,
        RegSlotTIMxCAP0 => capture0_mem,
        RegSlotTIMxCAP1 => capture1_mem,
        others          => (others => '0')
    );

    -- Start and stop from the event fabric
    hw_set_s <= (
        RegSlotTIMxCR => (TEN_LSB => task_start, others => '0'),
        others        => (others => '0')
    );
    hw_clr_s <= (
        RegSlotTIMxCR => (TEN_LSB => task_stop,  others => '0'),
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
            RDTHRU      => "00100000",
            WIDEWR      => "00100000",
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
            hw_set      => hw_set_s,
            hw_clr      => hw_clr_s,
            wr_hit      => wrh_s,
            wr_strobe   => wr_str
        );

    -- === Counter load ===
    -- The load is asynchronous in timer_clock, where the strobe alone could be a runt; two stages widen it.
    val_wr_now        <= wrh_s(RegSlotTIMxVAL);
    latch_timer_value <= wr_str(RegSlotTIMxVAL) or val_wr_now or val_wr_pipe(0) or val_wr_pipe(1);

    -- Widens the load request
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

end rtl;
