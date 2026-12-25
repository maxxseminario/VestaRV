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
    signal wrh_s    : std_logic_vector(0 to NWORDS-1);
    signal cr       : std_logic_vector(31 downto 0);
    signal sr_rd    : std_logic_vector(31 downto 0);
    signal val_rd   : std_logic_vector(31 downto 0);

    -- Transfer of the written words into the timer clock domain
    signal pending   : std_logic_vector(RegSlotTIMxCR to RegSlotTIMxCMP2);
    signal next_word : natural range RegSlotTIMxCR to RegSlotTIMxCMP2;
    signal word_sel  : natural range RegSlotTIMxCR to RegSlotTIMxCMP2;
    signal word_data : std_logic_vector(31 downto 0);
    signal req       : std_logic;
    signal req_s     : std_logic;
    signal ack       : std_logic;
    signal ack_s     : std_logic;
    signal load      : std_logic;
    signal load_cr   : std_logic;
    signal load_val  : std_logic;
    signal val_busy  : std_logic;

    -- Words in use by the timer
    signal live   : reg_arr_t;
    signal run    : std_logic;
    signal div    : std_logic_vector(3 downto 0);

    -- Compare outputs and status flags
    signal matched     : std_logic_vector(CMP1OUT_LSB downto CMP0OUT_LSB);
    signal outputs     : std_logic_vector(CMP1OUT_LSB downto CMP0OUT_LSB);
    signal outputs_mem : std_logic_vector(CMP1OUT_LSB downto CMP0OUT_LSB);
    signal sr_evt      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_off      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_clr      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_new      : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);
    signal sr_flags    : std_logic_vector(CAP1IF_LSB downto CMP0IF_LSB);

    -- Timer clock and divider
    signal clock_mux_output : std_logic;
    signal timer_clock      : std_logic;
    signal clock_enable     : std_logic;
    signal mux_en           : std_logic_vector(3 downto 0);
    signal divider_counter  : std_logic_vector(14 downto 0);
    signal divider_next     : std_logic_vector(14 downto 0);
    signal divider_rise     : std_logic_vector(15 downto 0);
    signal tick             : std_logic;

    -- Counter and its copy for register reads
    signal timer_value      : std_logic_vector(31 downto 0);
    signal timer_value_next : std_logic_vector(31 downto 0);
    signal timer_gray       : std_logic_vector(31 downto 0);
    signal timer_gray_s2    : std_logic_vector(31 downto 0);
    signal timer_value_mem  : std_logic_vector(31 downto 0);

    -- Restart at compare 2, a toggle that travels with the Gray value
    signal restart    : std_logic;
    signal restart_s2 : std_logic;
    signal restart_s3 : std_logic;
    signal restart_s4 : std_logic;
    signal restarting : std_logic;

    -- Rollover
    signal timer_overflowing : std_logic;
    signal clear_timer_value : std_logic;

    -- Event toggles
    signal evt_cmp0_tgl : std_logic;
    signal evt_ovf_tgl  : std_logic;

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
    cr <= regs_q(RegSlotTIMxCR);

    -- Pin outputs and directions
    cap0_dir <= '0';
    cap0_ren <= cap0_ren_in;
    cap1_dir <= '0';
    cap1_ren <= cap1_ren_in;
    cmp0_dir <= '1';
    cmp0_ren <= cmp0_ren_in;
    cmp1_dir <= '1';
    cmp1_ren <= cmp1_ren_in;
    cmp0_out <= outputs(CMP0OUT_LSB);
    cmp1_out <= outputs(CMP1OUT_LSB);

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

    -- Stops the clock while the timer is off and has nothing to load
    clock_enable <= run or load;

    clock_gate_timer: entity work.ClkGate
        port map (
            ClkIn  => clock_mux_output,
            En     => clock_enable,
            ClkOut => timer_clock
        );

    -- Clock divider
    divider_next <= std_logic_vector(unsigned(divider_counter) + 1);

    divider_process: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            divider_counter <= (others => '0');
        elsif rising_edge(timer_clock) then
            if run = '0' or div = "0000" then
                divider_counter <= (others => '0');
            else
                divider_counter <= divider_next;
            end if;
        end if;
    end process;

    -- One count each time the divider bit that DIV selects rises
    divider_rise <= (divider_next and not divider_counter) & '1';
    tick         <= run and divider_rise(to_integer(unsigned(div)));

    -- === Register writes into the timer clock ===
    -- Next word to transfer. A stop goes first and a start last, so writes around them act in the order of software.
    next_word_proc: process(pending, cr)
    begin
        next_word <= RegSlotTIMxCR;
        for i in RegSlotTIMxVAL to RegSlotTIMxCMP2 loop
            if pending(i) = '1' and (pending(RegSlotTIMxCR) = '0' or cr(TEN_LSB) = '1') then
                next_word <= i;
            end if;
        end loop;
    end process;

    -- Sends one word at a time and holds it until the timer has it. A word written again meanwhile is sent again.
    send_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            pending   <= (others => '0');
            word_sel  <= RegSlotTIMxCR;
            word_data <= (others => '0');
            req       <= '0';
        elsif rising_edge(clk_mem) then
            if req = ack_s and pending /= (pending'range => '0') then
                word_sel           <= next_word;
                word_data          <= regs_q(next_word);
                req                <= not req;
                pending(next_word) <= '0';
            end if;
            for i in pending'range loop
                if wrh_s(i) = '1' and i /= RegSlotTIMxSR then
                    pending(i) <= '1';
                end if;
            end loop;
            if task_start = '1' or task_stop = '1' then
                pending(RegSlotTIMxCR) <= '1';
            end if;
        end if;
    end process;

    -- Request into the timer clock, which runs here also while the timer is off
    u_sync_req : entity work.sync
        port map (
            clk    => clock_mux_output,
            areset => resetn,
            d(0)   => req,
            q(0)   => req_s
        );

    -- Acknowledge, late enough for the loaded count to be in timer_value_mem
    u_sync_ack : entity work.sync
        generic map (DEPTH => 4)
        port map (
            clk    => clk_mem,
            areset => resetn,
            d(0)   => ack,
            q(0)   => ack_s
        );

    load     <= req_s xor ack;
    load_cr  <= load when word_sel = RegSlotTIMxCR else '0';
    load_val <= load when word_sel = RegSlotTIMxVAL else '0';

    -- Takes a whole word over on one edge
    live_proc: process(timer_clock, resetn)
    begin
        if resetn = '0' then
            ack  <= '0';
            live <= (others => (others => '0'));
        elsif rising_edge(timer_clock) then
            ack <= req_s;
            if load = '1' then
                live(word_sel) <= word_data;
            end if;
        end if;
    end process;

    run <= live(RegSlotTIMxCR)(TEN_LSB);
    div <= live(RegSlotTIMxCR)(DIV_MSB downto DIV_LSB);

    -- A written count reads back at once
    val_busy <= '1' when pending(RegSlotTIMxVAL) = '1' or (req /= ack_s and word_sel = RegSlotTIMxVAL) else '0';

    -- === Counter ===
    -- Next value, reset on compare 2 and overflow
    timer_value_next  <= std_logic_vector(unsigned(timer_value) + 1);
    clear_timer_value <= '1' when live(RegSlotTIMxCR)(CMP2RST_LSB) = '1' and timer_value = live(RegSlotTIMxCMP2)
                         else '0';
    timer_overflowing <= '1' when timer_value = X"FFFFFFFF" else '0';

    -- Counts up, or loads a value written by software
    timer_counter: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            timer_value <= (others => '0');
        elsif rising_edge(timer_clock) then
            if load_val = '1' then
                timer_value <= word_data;
            elsif tick = '1' then
                if clear_timer_value = '1' then
                    timer_value <= (others => '0');
                else
                    timer_value <= timer_value_next;
                end if;
            end if;
        end if;
    end process;

    -- Always bin2gray(timer_value), registered: one bit changes per count, so all 32 bits may share one synchronizer.
    -- Many bits change at a restart, which toggles restart.
    timer_gray_mirror: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            timer_gray <= (others => '0');
            restart    <= '0';
        elsif rising_edge(timer_clock) then
            if load_val = '1' then
                timer_gray <= bin2gray(word_data);
            elsif tick = '1' then
                if clear_timer_value = '1' then
                    timer_gray <= (others => '0');
                    restart    <= not restart;
                else
                    timer_gray <= bin2gray(timer_value_next);
                end if;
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

    u_sync_restart : entity work.sync
        port map (
            clk    => clk_mem,
            areset => resetn,
            d(0)   => restart,
            q(0)   => restart_s2
        );

    -- Converts the counter value back to binary
    timer_value_cdc: process(resetn, clk_mem)
    begin
        if resetn = '0' then
            timer_value_mem <= (others => '0');
            restart_s3      <= '0';
            restart_s4      <= '0';
        elsif rising_edge(clk_mem) then
            timer_value_mem <= gray2bin(timer_gray_s2);
            restart_s3      <= restart_s2;
            restart_s4      <= restart_s3;
        end if;
    end process;

    -- The value was sampled together with restart_s3. If the sample before or after it differs, the value can be a mix.
    restarting <= (restart_s2 xor restart_s3) or (restart_s3 xor restart_s4);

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

    -- Matches since the last rollover
    compare_process: process(resetn, timer_clock)
    begin
        if resetn = '0' then
            matched <= (others => '0');
        elsif rising_edge(timer_clock) then
            if sr_evt(CMP2IF_LSB) = '1' or sr_evt(OVIF_LSB) = '1' or (load_cr = '1' and word_data(TEN_LSB) = '0') then
                matched <= (others => '0');
            else
                matched <= matched or (sr_evt(CMP1IF_LSB) & sr_evt(CMP0IF_LSB));
            end if;
        end if;
    end process;

    -- Each output leaves its initial level at the match. A stop restores the level at once.
    outputs <= cr(CMP1IH_LSB downto CMP0IH_LSB) xor (matched and (matched'range => cr(TEN_LSB)));

    -- === Status flags ===
    -- Flag events
    sr_evt <= (
        CAP1IF_LSB => capture1_edge,
        CAP0IF_LSB => capture0_edge,
        OVIF_LSB   => tick and timer_overflowing,
        CMP2IF_LSB => tick and clear_timer_value,
        CMP1IF_LSB => tick and bool2sl(timer_value = live(RegSlotTIMxCMP1)),
        CMP0IF_LSB => tick and bool2sl(timer_value = live(RegSlotTIMxCMP0))
    );

    -- Flag clears from software and from a stopped timer
    sr_off <= (
        CMP2IF_LSB => not cr(TEN_LSB),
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
    val_rd  <= regs_q(RegSlotTIMxVAL) when val_busy = '1' else
               (others => '0') when restarting = '1' else timer_value_mem;
    sr_rd   <= (31 downto CMP1OUT_LSB + 1 => '0') & outputs_mem & sr_flags;
    hw_rd_s <= (
        RegSlotTIMxSR   => sr_rd,
        RegSlotTIMxVAL  => val_rd,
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
            WIDEWR      => "00100000"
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
            wr_hit      => wrh_s
        );

end rtl;
