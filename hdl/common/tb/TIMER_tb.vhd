-- Self-checking test of the TIMER peripheral, with its event outputs and tasks
-- The clock switch of the timer takes time, so the tests wait until it counts

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.MemoryMap.all;

entity TIMER_tb is
end entity TIMER_tb;

architecture sim of TIMER_tb is

    -- === Constants ===
    -- Clock period
    constant PERIOD : time := 20 ns;

    -- === Component declaration ===
    -- The port list must match the entity, which default binding looks up by name
    component TIMER is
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
            task_stop    : in  std_logic := '0'
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk      : std_logic := '0';
    signal mclk     : std_logic;
    signal smclk    : std_logic;
    signal smclk_on : std_logic := '1';
    signal clk_lfxt : std_logic;
    signal clk_hfxt : std_logic;
    signal clk_mem  : std_logic;
    signal resetn   : std_logic := '0';

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- Interrupts
    signal irq_cap0 : std_logic;
    signal irq_cap1 : std_logic;
    signal irq_ovf  : std_logic;
    signal irq_cmp0 : std_logic;
    signal irq_cmp1 : std_logic;
    signal irq_cmp2 : std_logic;

    -- Compare and capture pins
    signal cmp0_ren_in : std_logic := '0';
    signal cmp1_ren_in : std_logic := '0';
    signal cmp0_out    : std_logic;
    signal cmp0_dir    : std_logic;
    signal cmp0_ren    : std_logic;
    signal cmp1_out    : std_logic;
    signal cmp1_dir    : std_logic;
    signal cmp1_ren    : std_logic;
    signal cap0_ren_in : std_logic := '0';
    signal cap0_in     : std_logic := '0';
    signal cap0_dir    : std_logic;
    signal cap0_ren    : std_logic;
    signal cap1_ren_in : std_logic := '0';
    signal cap1_in     : std_logic := '0';
    signal cap1_dir    : std_logic;
    signal cap1_ren    : std_logic;

    -- Event outputs and task inputs
    signal evt_compare0 : std_logic;
    signal evt_overflow : std_logic;
    signal task_start   : std_logic := '0';
    signal task_stop    : std_logic := '0';

    -- Event monitor: level changes of each event output, and the time of the last overflow
    signal evt_cmp0_flips : natural := 0;
    signal evt_ovf_flips  : natural := 0;
    signal evt_cmp0_prev  : std_logic := '0';
    signal evt_ovf_prev   : std_logic := '0';
    signal evt_mon_clear  : std_logic := '0';
    signal evt_ovf_time   : time := 0 ns;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks, time limit and monitor ===
    -- One clock for all inputs; the bus clock must run freely for the tasks to act
    clock_gen(clk, PERIOD);
    time_limit("TIMER_TB", 20 ms);
    mclk     <= clk;
    smclk    <= clk and smclk_on;
    clk_lfxt <= clk;
    clk_hfxt <= clk;
    clk_mem  <= clk;

    -- Counts the level changes of the event outputs since the last clear
    evt_mon_proc : process(clk)
        variable c_lvl : std_logic;
        variable o_lvl : std_logic;
    begin
        if rising_edge(clk) then
            c_lvl := to_X01(evt_compare0);
            o_lvl := to_X01(evt_overflow);
            if evt_mon_clear = '1' then
                evt_cmp0_flips <= 0;
                evt_ovf_flips  <= 0;
                evt_cmp0_prev  <= c_lvl;
                evt_ovf_prev   <= o_lvl;
            else
                if c_lvl /= evt_cmp0_prev then
                    evt_cmp0_flips <= evt_cmp0_flips + 1;
                end if;
                if o_lvl /= evt_ovf_prev then
                    evt_ovf_time  <= now - PERIOD;
                    evt_ovf_flips <= evt_ovf_flips + 1;
                end if;
                evt_cmp0_prev <= c_lvl;
                evt_ovf_prev  <= o_lvl;
            end if;
        end if;
    end process;

    -- === Device under test ===
    -- TIMER peripheral
    dut : component TIMER
        port map (
            mclk         => mclk,
            smclk        => smclk,
            clk_lfxt     => clk_lfxt,
            clk_hfxt     => clk_hfxt,
            resetn       => resetn,
            irq_cap0     => irq_cap0,
            irq_cap1     => irq_cap1,
            irq_ovf      => irq_ovf,
            irq_cmp0     => irq_cmp0,
            irq_cmp1     => irq_cmp1,
            irq_cmp2     => irq_cmp2,
            clk_mem      => clk_mem,
            en_mem       => pbus.en_mem,
            wen          => pbus.wen,
            addr_periph  => pbus.addr_periph,
            write_data   => pbus.write_data,
            read_data    => read_data,
            cmp0_ren_in  => cmp0_ren_in,
            cmp0_out     => cmp0_out,
            cmp0_dir     => cmp0_dir,
            cmp0_ren     => cmp0_ren,
            cmp1_ren_in  => cmp1_ren_in,
            cmp1_out     => cmp1_out,
            cmp1_dir     => cmp1_dir,
            cmp1_ren     => cmp1_ren,
            cap0_ren_in  => cap0_ren_in,
            cap0_in      => cap0_in,
            cap0_dir     => cap0_dir,
            cap0_ren     => cap0_ren,
            cap1_ren_in  => cap1_ren_in,
            cap1_in      => cap1_in,
            cap1_dir     => cap1_dir,
            cap1_ren     => cap1_ren,
            evt_compare0 => evt_compare0,
            evt_overflow => evt_overflow,
            task_start   => task_start,
            task_stop    => task_stop
        );

    -- === Test sequence ===
    -- Runs all test groups
    stim_proc : process

        -- Flags that software took
        variable n_cmp0 : natural;
        variable n_cmp2 : natural;

        -- Waits n clock edges, then for the falling edge
        procedure wait_edges(n : natural) is
        begin
            wait_rising(clk, n);
            wait_falling(clk);
        end procedure;

        -- Reads a register and checks it
        procedure check_reg(
            tag  : string;
            slot : natural;
            exp  : std_logic_vector(31 downto 0)) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, read_data, slot, got);
            sb.check_slv(tag, got, exp);
        end procedure;

        -- Reads a register and checks one bit
        procedure check_reg_bit(
            tag     : string;
            slot    : natural;
            bit_idx : natural;
            exp     : std_logic) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, read_data, slot, got);
            sb.check_bit(tag, to_X01(got(bit_idx)), exp);
        end procedure;

        -- Drives both tasks in the same cycle
        procedure pulse_both_tasks is
        begin
            wait until clk = '0';
            task_start <= '1';
            task_stop  <= '1';
            wait until clk = '1';
            wait until clk = '0';
            task_start <= '0';
            task_stop  <= '0';
        end procedure;

        -- Writes the control register in the same cycle as a task
        procedure coincident_cr_write_task(
            cr_word  : std_logic_vector(31 downto 0);
            do_start : std_logic;
            do_stop  : std_logic) is
        begin
            wait until clk = '0';
            pbus.addr_periph <= std_logic_vector(to_unsigned(RegSlotTIMxCR, 6));
            pbus.write_data  <= cr_word;
            pbus.wen         <= (others => '0');
            pbus.en_mem      <= '0';
            task_start       <= do_start;
            task_stop        <= do_stop;
            wait until clk = '1';
            wait until clk = '0';
            pbus.en_mem <= '1';
            pbus.wen    <= (others => '1');
            task_start  <= '0';
            task_stop   <= '0';
        end procedure;

        -- Checks that the counter moves, which takes a while after the clock switch
        procedure wait_counting(tag : string) is
            variable v0 : std_logic_vector(31 downto 0);
            variable v1 : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, read_data, RegSlotTIMxVAL, v1);
            for i in 0 to 60 loop
                v0 := v1;
                wait_edges(3);
                bus_read(clk, pbus, read_data, RegSlotTIMxVAL, v1);
                exit when v1 /= v0;
            end loop;
            sb.check_true(tag, v1 /= v0 and not is_x(v1));
        end procedure;

        -- Checks that a status bit reaches a value within the limit
        procedure wait_flag(
            tag     : string;
            bit_idx : natural;
            exp     : std_logic;
            guard   : natural) is
            variable sr : std_logic_vector(31 downto 0);
        begin
            for i in 0 to guard loop
                bus_read(clk, pbus, read_data, RegSlotTIMxSR, sr);
                exit when to_X01(sr(bit_idx)) = exp;
            end loop;
            sb.check_true(tag, to_X01(sr(bit_idx)) = exp);
        end procedure;

        -- Checks that an event count is reached within the limit
        procedure wait_flips(
            tag          : string;
            signal count : in natural;
            target       : natural;
            guard_edges  : natural) is
        begin
            for i in 0 to guard_edges loop
                wait_rising(clk);
                exit when count >= target;
            end loop;
            sb.check_true(tag, count >= target);
        end procedure;

        -- Takes the compare 0 and 2 interrupts for n cycles and counts them
        procedure take_ticks(n : natural) is
            variable took : std_logic_vector(31 downto 0);
        begin
            for i in 1 to n loop
                wait until clk = '1';
                took := (
                    0      => irq_cmp0,
                    2      => irq_cmp2,
                    others => '0'
                );
                if irq_cmp0 = '1' then
                    n_cmp0 := n_cmp0 + 1;
                end if;
                if irq_cmp2 = '1' then
                    n_cmp2 := n_cmp2 + 1;
                end if;
                if unsigned(took) /= 0 then
                    bus_write(clk, pbus, RegSlotTIMxSR, took);
                    wait_edges(1);
                end if;
            end loop;
        end procedure;

        -- Group G1: the timer counts and sets the compare 0 flag
        procedure test_counting is
        begin
            report "=== GROUP G1: baseline (mux-release + compare0 flag) ===" severity note;
            bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000020");
            bus_write(clk, pbus, RegSlotTIMxCR,   x"00000140");
            wait_counting("G1: TIMxVAL visibly counting after enable (mux-release gotcha, bounded poll)");
            wait_flag("G1: compare0 flag (SR bit0) sets (bounded poll)", 0, '1', 80);
        end procedure;

        -- Group G2: compare 0 event; compare 2 restarts the counter for a short period
        procedure test_compare_event is
        begin
            report "=== GROUP G2: evt_compare0 flip count ===" severity note;
            reset_pulse(resetn, PERIOD);
            bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000010");
            bus_write(clk, pbus, RegSlotTIMxCMP2, x"00000020");
            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, RegSlotTIMxCR, x"000001C0");
            wait_counting("G2: TIMxVAL visibly counting (mux-release gotcha, bounded poll)");

            wait_flips(
                "G2a: evt_compare0 reaches 3 flips across 3 compare events (bounded poll)",
                evt_cmp0_flips,
                3,
                400);

            -- Stop at once, so that no further event can come
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            sb.check_true("G2a: evt_compare0 flip count is EXACTLY 3 (no overshoot after disable)", evt_cmp0_flips = 3);

            -- A stopped timer gives no event
            pulse_high(clk, evt_mon_clear);
            wait_edges(80);
            sb.check_true("G2b: STOPPED timer produces zero evt_compare0 flips over a bounded window",
                          evt_cmp0_flips = 0);
            sb.check_true("G2b: STOPPED timer produces zero evt_overflow flips over the same window",
                          evt_ovf_flips = 0);
        end procedure;

        -- Group G3: overflow event, from a start value just before the wrap
        procedure test_overflow_event is
        begin
            report "=== GROUP G3: evt_overflow flip count ===" severity note;
            reset_pulse(resetn, PERIOD);

            -- Compare 0 out of reach, as its reset value matches right after the wrap
            bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000100");
            bus_write(clk, pbus, RegSlotTIMxVAL, x"FFFFFFF0");
            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
            wait_counting("G3: TIMxVAL visibly counting from the loaded value (mux-release gotcha, bounded poll)");

            wait_flips("G3a: evt_overflow reaches 1 flip after the wrap (bounded poll)", evt_ovf_flips, 1, 80);

            -- Stop at once, so that no further event can come
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            sb.check_true("G3a: evt_overflow flip count is EXACTLY 1 (no overshoot after disable)", evt_ovf_flips = 1);
            sb.check_true("G3a: evt_compare0 did not spuriously flip on this run (never neared compare0)",
                          evt_cmp0_flips = 0);

            -- Overflow flag
            wait_flag("G3b: overflow flag (SR bit3) sets", 3, '1', 20);
        end procedure;

        -- Group G4: start and stop tasks
        procedure test_tasks is
            variable rdw  : std_logic_vector(31 downto 0);
            variable rdw2 : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP G4: task_start / task_stop ===" severity note;
            reset_pulse(resetn, PERIOD);
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000100");

            -- Start
            pulse_high(clk, task_start);
            check_reg_bit("G4a: task_start sets CR(6) (timer enable)", RegSlotTIMxCR, 6, '1');
            wait_counting("G4a: TIMxVAL visibly counting after task_start (bounded poll)");

            -- Stop
            pulse_high(clk, task_stop);
            check_reg_bit("G4b: task_stop clears CR(6) (timer enable)", RegSlotTIMxCR, 6, '0');
            wait_edges(8);
            bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw);
            wait_edges(20);
            bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw2);
            sb.check_true("G4b: TIMxVAL frozen after task_stop", rdw = rdw2);

            -- Both in one cycle: the stop wins
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
            pulse_both_tasks;
            check_reg_bit("G4c: coincident task_start+task_stop -> CR(6)=0 (stop wins)", RegSlotTIMxCR, 6, '0');

            -- A start task wins over a write that disables the timer
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            coincident_cr_write_task(x"00000000", '1', '0');
            check_reg_bit(
                "G4d: coincident CPU write (bit6=0) + task_start -> CR(6)=1 (task wins)",
                RegSlotTIMxCR,
                6,
                '1');

            -- A stop task wins over a write that enables the timer
            coincident_cr_write_task(x"00000040", '0', '1');
            check_reg_bit(
                "G4e: coincident CPU write (bit6=1) + task_stop -> CR(6)=0 (task wins)",
                RegSlotTIMxCR,
                6,
                '0');
        end procedure;

        -- Group G5: the event does not depend on the interrupt enable
        procedure test_masked_event is
        begin
            report "=== GROUP G5: evt_compare0 independent of the masked IRQ enable ===" severity note;
            reset_pulse(resetn, PERIOD);
            bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000020");
            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
            wait_counting("G5: TIMxVAL visibly counting (mux-release gotcha, bounded poll)");

            wait_flips(
                "G5a: evt_compare0 still flips on match with compare0_int_enable masked (bounded poll)",
                evt_cmp0_flips,
                1,
                80);
            sb.check_bit(
                "G5b: irq_cmp0 stays 0 (post-mask IRQ, unlike the raw evt_compare0 tap)",
                to_X01(irq_cmp0),
                '0');
            check_reg_bit(
                "G5c: the raw compare0 flag (SR bit0) is set even though the IRQ is masked",
                RegSlotTIMxSR,
                0,
                '1');
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
        end procedure;

        -- Group G6: compare 1 and the captures
        procedure test_captures is
            variable rdw  : std_logic_vector(31 downto 0);
            variable rdw2 : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP G6: TIMxCMP1 / TIMxCAP0 / TIMxCAP1 ===" severity note;
            reset_pulse(resetn, PERIOD);

            bus_write(clk, pbus, RegSlotTIMxCMP1, x"0000ABCD");
            check_reg("G6a: TIMxCMP1 readback", RegSlotTIMxCMP1, x"0000ABCD");
            bus_write(clk, pbus, RegSlotTIMxCMP1, x"FFFFFFFF");
            check_reg("G6b: TIMxCMP1 stores all four byte lanes", RegSlotTIMxCMP1, x"FFFFFFFF");

            -- Captures read 0 before any edge
            check_reg("G6c: TIMxCAP0 reads 0 before any capture", RegSlotTIMxCAP0, x"00000000");
            check_reg("G6d: TIMxCAP1 reads 0 before any capture", RegSlotTIMxCAP1, x"00000000");

            -- Both captures on the rising edge
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000D40");
            wait_counting("G6e: TIMxVAL visibly counting before the capture edge");
            wait_edges(20);

            -- Capture 0
            cap0_in <= '1';
            wait_flag("G6f: a cap0 rising edge sets CAP0IF (SR bit 4)", 4, '1', 80);
            bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw);
            sb.check_true("G6g: TIMxCAP0 holds a non-zero snapshot of the counter", unsigned(rdw) > 0);

            -- Capture 1
            cap1_in <= '1';
            wait_flag("G6h: a cap1 rising edge sets CAP1IF (SR bit 5)", 5, '1', 80);
            bus_read(clk, pbus, read_data, RegSlotTIMxCAP1, rdw2);
            sb.check_true("G6i: TIMxCAP1 holds a non-zero snapshot of the counter", unsigned(rdw2) > 0);

            -- Clear the capture flags
            bus_write(clk, pbus, RegSlotTIMxSR, x"00000030");
            wait_flag("G6j: a written 1 clears CAP0IF", 4, '0', 20);
            wait_flag("G6k: a written 1 clears CAP1IF", 5, '0', 20);
            bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw);
            sb.check_true("G6l: clearing the flag leaves TIMxCAP0 standing", unsigned(rdw) > 0);

            -- A switch to the falling edge while the pin is high captures nothing
            bus_write(clk, pbus, RegSlotTIMxCR, x"00001D40");
            wait_edges(20);
            bus_write(clk, pbus, RegSlotTIMxSR, x"00000010");
            wait_flag("G6m: arming CAP0FE with cap0_in already high raises no flag", 4, '0', 20);

            -- The selected edge captures
            cap0_in <= '0';
            wait_flag("G6n: with CAP0FE set a FALLING cap0 edge sets CAP0IF", 4, '1', 80);
            bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw2);
            sb.check_true("G6o: the second capture takes a fresh, later snapshot", unsigned(rdw2) > 0 and rdw2 > rdw);

            -- The other edge does not
            bus_write(clk, pbus, RegSlotTIMxSR, x"00000010");
            wait_flag("G6p: CAP0IF clear before the unselected edge", 4, '0', 20);
            cap0_in <= '1';
            wait_edges(40);
            check_reg_bit("G6p: the unselected cap0 edge leaves CAP0IF clear", RegSlotTIMxSR, 4, '0');
        end procedure;

        -- Group G7: a capture around a clear is either read or flagged again
        procedure test_capture_near_clear is
            variable first : std_logic_vector(31 downto 0);
            variable rdw   : std_logic_vector(31 downto 0);
            variable rdw2  : std_logic_vector(31 downto 0);
            variable sr    : std_logic_vector(31 downto 0);
            variable last0 : std_logic_vector(31 downto 0);
            variable last1 : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP G7: a capture around the clear of the one before ===" severity note;

            -- Both captures and their interrupts, rising edge
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000D70");

            -- Second capture at every offset around the clear
            for d in 0 to 20 loop
                cap0_in <= '0';
                cap1_in <= '0';
                wait_edges(8);
                bus_write(clk, pbus, RegSlotTIMxSR, x"00000030");
                cap0_in <= '1', '0' after 5 * PERIOD, '1' after (12 + d) * PERIOD;
                cap1_in <= '1', '0' after 5 * PERIOD, '1' after (12 + d) * PERIOD;
                wait_edges(10);
                bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, first);
                wait_edges(12);
                bus_write(clk, pbus, RegSlotTIMxSR, x"00000030");
                wait_edges(1);
                bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw);
                bus_read(clk, pbus, read_data, RegSlotTIMxCAP1, rdw2);
                wait_edges(20);
                bus_read(clk, pbus, read_data, RegSlotTIMxSR, sr);
                bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, last0);
                bus_read(clk, pbus, read_data, RegSlotTIMxCAP1, last1);
                sb.check_true("G7: both captures at offset " & integer'image(d) & " are recorded",
                              unsigned(last0) = unsigned(first) + 12 + d and last1 = last0);
                sb.check_true("G7: capture 0 at offset " & integer'image(d) & " is read or flagged",
                              rdw = last0 or (sr(4) = '1' and irq_cap0 = '1'));
                sb.check_true("G7: capture 1 at offset " & integer'image(d) & " is read or flagged",
                              rdw2 = last1 or (sr(5) = '1' and irq_cap1 = '1'));
            end loop;

            -- Disable the timer
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            cap0_in <= '0';
            cap1_in <= '0';
        end procedure;

        -- Group G8: compares and overflow on one edge, swept across a clear
        procedure test_events_near_clear is
            variable sr : std_logic_vector(31 downto 0);

            -- Time of the last clear, and events that fell just after one
            variable t_clr : time;
            variable met   : natural := 0;
        begin
            report "=== GROUP G8: compare and overflow events around a clear ===" severity note;
            bus_write(clk, pbus, RegSlotTIMxCMP0, x"FFFFFFFF");
            bus_write(clk, pbus, RegSlotTIMxCMP1, x"FFFFFFFF");
            bus_write(clk, pbus, RegSlotTIMxCMP2, x"FFFFFFFF");
            for d in 0 to 30 loop
                bus_write(clk, pbus, RegSlotTIMxVAL, std_logic_vector(to_unsigned(d, 32) - 40));
                wait_edges(50);
                bus_write(clk, pbus, RegSlotTIMxSR, x"0000000F");
                pulse_high(clk, evt_mon_clear);

                -- Enable the timer with the four interrupts
                bus_write(clk, pbus, RegSlotTIMxCR, x"000001CF");
                wait_edges(25);
                bus_write(clk, pbus, RegSlotTIMxSR, x"0000000F");
                t_clr := now - PERIOD / 2;
                wait_edges(40);
                bus_read(clk, pbus, read_data, RegSlotTIMxSR, sr);

                -- Events after the clear must be flagged, events before it must be gone
                sb.check_true("G8: one overflow at offset " & integer'image(d), evt_ovf_flips = 1);
                if evt_ovf_time > t_clr then
                    sb.check_true("G8: the events at offset " & integer'image(d) & " are flagged",
                                  sr(3 downto 0) = "1111" and irq_ovf = '1' and
                                  irq_cmp0 = '1' and irq_cmp1 = '1' and irq_cmp2 = '1');
                    if evt_ovf_time < t_clr + 3 * PERIOD then
                        met := met + 1;
                    end if;
                elsif evt_ovf_time < t_clr - 4 * PERIOD then
                    sb.check_true(
                        "G8: the events at offset " & integer'image(d) & " are cleared",
                        sr(3 downto 0) = "0000");
                end if;

                -- Stopping the timer clears the compare 2 flag only
                bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
                check_reg("G8: stopping the timer clears CMP2IF only", RegSlotTIMxSR, sr and x"0000003B");
            end loop;
            sb.check_true("G8: some events fell just after the clear", met >= 2);
        end procedure;

        -- Group G9: short periods on a slow timer clock
        procedure test_short_periods is
        begin
            report "=== GROUP G9: a tick of 1 and 2 counts on a slow timer clock ===" severity note;
            for counts in 1 to 2 loop
                for by_task in boolean loop
                    reset_pulse(resetn, PERIOD);
                    bus_write(clk, pbus, RegSlotTIMxCMP2, std_logic_vector(to_unsigned(counts - 1, 32)));
                    bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000000");
                    pulse_high(clk, evt_mon_clear);
                    n_cmp0 := 0;
                    n_cmp2 := 0;

                    -- Slow clock, restart at compare 2, and two interrupts
                    bus_write(clk, pbus, RegSlotTIMxCR, x"000601C5");
                    take_ticks(64 * 40);
                    sb.check_true(
                        "G9: tick of " & integer'image(counts) & ", " & integer'image(evt_cmp0_flips)
                            & " compare 0 matches, " & integer'image(n_cmp0) & " flags",
                        n_cmp0 = evt_cmp0_flips and evt_cmp0_flips > 15);
                    sb.check_true("G9: tick of " & integer'image(counts) & ", " & integer'image(n_cmp2) & " CMP2IF",
                                  n_cmp2 <= n_cmp0 and n_cmp2 >= n_cmp0 - 1);

                    -- A stop right after an event keeps its flag, and the restart adds none
                    for n in 1 to 8 loop
                        wait until evt_compare0'event;
                        if by_task then
                            pulse_high(clk, task_stop);
                        else
                            bus_write(clk, pbus, RegSlotTIMxCR, x"00060185");
                        end if;
                        take_ticks(6);
                        sb.check_true(
                            "G9: a stop right after an event leaves its flag, " & integer'image(evt_cmp0_flips)
                                & " matches, " & integer'image(n_cmp0) & " flags",
                            n_cmp0 = evt_cmp0_flips);
                        take_ticks(200);
                        if by_task then
                            pulse_high(clk, task_start);
                        else
                            bus_write(clk, pbus, RegSlotTIMxCR, x"000601C5");
                        end if;
                        take_ticks(20);
                        sb.check_true("G9: the restart sets no flag", n_cmp0 = evt_cmp0_flips);
                    end loop;
                end loop;
            end loop;
        end procedure;

        -- Group G10: writes in a row, and writes without a timer clock
        procedure test_register_writes is
            variable rdw  : std_logic_vector(31 downto 0);
            variable rdw2 : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP G10: register writes against the timer clock ===" severity note;
            reset_pulse(resetn, PERIOD);

            -- The timer clock is off: the count reads back at once and starts when the clock returns
            smclk_on <= '0';
            bus_write(clk, pbus, RegSlotTIMxVAL, x"00001234");
            check_reg("G10a: TIMxVAL reads back right after the write", RegSlotTIMxVAL, x"00001234");
            bus_write(clk, pbus, RegSlotTIMxCMP0, x"00001240");
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000040");
            wait_edges(50);
            check_reg("G10b: TIMxVAL holds without a clock", RegSlotTIMxVAL, x"00001234");
            smclk_on <= '1';
            wait_edges(80);
            bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw);
            sb.check_true("G10c: the writes take effect when the clock returns, count " & hex(rdw),
                          unsigned(rdw) > x"00001240" and unsigned(rdw) < x"00001234" + 80 and cmp0_out = '1');

            -- A stop without a clock still restores the output
            smclk_on <= '0';
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            wait_edges(1);
            sb.check_bit("G10d: a stop without a clock restores the output", cmp0_out, '0');
            smclk_on <= '1';

            -- The last of two writes counts, in a stopped and in a running timer
            for ten in 0 to 1 loop
                bus_write(clk, pbus, RegSlotTIMxCR, std_logic_vector(to_unsigned(64 * ten, 32)));
                wait_edges(20);
                bus_write(clk, pbus, RegSlotTIMxSR, x"0000003F");
                bus_write(clk, pbus, RegSlotTIMxVAL, x"00000200");
                bus_write(clk, pbus, RegSlotTIMxVAL, x"00000500");
                bus_write(clk, pbus, RegSlotTIMxCMP1, x"00000530");
                bus_write(clk, pbus, RegSlotTIMxCMP1, x"00000580");
                bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw);
                bus_write(clk, pbus, RegSlotTIMxCR, x"00000040");
                wait_edges(80);
                bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw2);
                sb.check_true("G10e: the second TIMxVAL counts, " & hex(rdw) & " then " & hex(rdw2),
                              unsigned(rdw) >= x"500" and unsigned(rdw) < x"510"
                              and unsigned(rdw2) > x"530" and unsigned(rdw2) < x"570");
                check_reg_bit("G10f: the first TIMxCMP1 sets no flag", RegSlotTIMxSR, 1, '0');
                wait_edges(80);
                check_reg_bit("G10f: the second TIMxCMP1 sets the flag", RegSlotTIMxSR, 1, '1');
            end loop;

            -- Stop, load and start in a row
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            bus_write(clk, pbus, RegSlotTIMxVAL, x"00000007");
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000040");
            wait_edges(60);
            bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw);
            sb.check_true("G10g: stop, load and start in a row, count " & hex(rdw),
                          unsigned(rdw) > 20 and unsigned(rdw) < 70);
        end procedure;

        -- Group G-NEG: negative control, one check that must fail
        procedure negative_control is
        begin
            report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
            reset_pulse(resetn, PERIOD);
            bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000008");
            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
            wait_flips("G-NEG setup: one compare event", evt_cmp0_flips, 1, 80);
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            sb.check_true("NEGATIVE CONTROL: wrong expected evt_compare0 flip count (must FAIL)",
                          evt_cmp0_flips = 2);
        end procedure;

    begin
        reset_pulse(resetn, PERIOD);
        test_counting;
        test_compare_event;
        test_overflow_event;
        test_tasks;
        test_masked_event;
        test_captures;
        test_capture_near_clear;
        test_events_near_clear;
        test_short_periods;
        test_register_writes;
        negative_control;

        -- Verdict: exactly one failure is expected
        wait for 1 us;
        sb.finish("TIMER_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process stim_proc;

end architecture sim;
