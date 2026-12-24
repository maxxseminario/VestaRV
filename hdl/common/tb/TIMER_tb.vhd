-- Self-checking test of the TIMER peripheral, with its event outputs and tasks
-- The clock switch of the timer takes time, so the tests wait until it counts

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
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

    -- Stops the watchdog at the end
    signal tb_done : boolean := false;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and monitor ===
    -- One clock for all inputs; the bus clock must run freely for the tasks to act
    clk      <= not clk after PERIOD / 2;
    mclk     <= clk;
    smclk    <= clk;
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
    -- Stops a run that hangs
    watchdog : process
    begin
        wait for 20 ms;
        if not tb_done then
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   TIMER_TB FAIL (WATCHDOG TIMEOUT -- stimulus never finished)" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
            stop;
        end if;
        wait;
    end process;

    -- Runs all test groups
    stim_proc : process

        -- Scratch variables
        variable rdw   : std_logic_vector(31 downto 0);
        variable rdw2  : std_logic_vector(31 downto 0);
        variable sr    : std_logic_vector(31 downto 0);
        variable first : std_logic_vector(31 downto 0);
        variable last0 : std_logic_vector(31 downto 0);
        variable last1 : std_logic_vector(31 downto 0);
        variable ok    : boolean;

        -- Time of the last clear, and events that fell just after one
        variable t_clr : time;
        variable met   : natural := 0;

        -- Flags that software took
        variable n_cmp0 : natural;
        variable n_cmp2 : natural;

        -- Resets the peripheral
        procedure reset_pulse is
        begin
            resetn     <= '0';
            pbus       <= PERIPH_BUS_IDLE;
            task_start <= '0';
            task_stop  <= '0';
            wait for 6 * PERIOD;
            wait for 1 ns;
            resetn <= '1';
            wait for 4 * PERIOD;
        end procedure;

        -- Clears the event monitor; it takes time, so not inside a measurement
        procedure evt_mon_reset is
        begin
            wait until clk = '0';
            evt_mon_clear <= '1';
            wait until clk = '1';
            wait until clk = '0';
            evt_mon_clear <= '0';
        end procedure;

        -- Waits n clock edges, then for the falling edge
        procedure wait_edges(n : natural) is
        begin
            for i in 1 to n loop
                wait until clk = '1';
            end loop;
            wait until clk = '0';
        end procedure;

        -- Drives a task input one cycle long
        procedure pulse1(signal sig : out std_logic) is
        begin
            wait until clk = '0';
            sig <= '1';
            wait until clk = '1';
            wait until clk = '0';
            sig <= '0';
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

        -- Waits until the counter moves, with a limit
        procedure poll_val_counting(
            guard : natural;
            ok    : out boolean) is
            variable v0 : std_logic_vector(31 downto 0);
            variable v1 : std_logic_vector(31 downto 0);
            variable g  : natural := 0;
        begin
            ok := false;
            bus_read(clk, pbus, read_data, RegSlotTIMxVAL, v0);
            loop
                wait_edges(3);
                bus_read(clk, pbus, read_data, RegSlotTIMxVAL, v1);
                if v1 /= v0 then
                    ok := true;
                    exit;
                end if;
                v0 := v1;
                g := g + 1;
                exit when g > guard;
            end loop;
        end procedure;

        -- Waits for a status bit, with a limit
        procedure poll_sr_bit(
            bit_idx : natural;
            exp     : std_logic;
            guard   : natural;
            ok      : out boolean) is
            variable r : std_logic_vector(31 downto 0);
            variable g : natural := 0;
        begin
            ok := false;
            loop
                bus_read(clk, pbus, read_data, RegSlotTIMxSR, r);
                if to_X01(r(bit_idx)) = exp then
                    ok := true;
                    exit;
                end if;
                g := g + 1;
                exit when g > guard;
            end loop;
        end procedure;

        -- Waits until an event count is reached, with a limit
        procedure wait_flips_ge(
            signal cnt  : in  natural;
            target      : natural;
            guard_edges : natural;
            ok          : out boolean) is
            variable g : natural := 0;
        begin
            ok := false;
            loop
                wait until clk = '1';
                if cnt >= target then
                    ok := true;
                    exit;
                end if;
                g := g + 1;
                exit when g > guard_edges;
            end loop;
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

    begin
        -- === Tests ===
        -- Reset
        reset_pulse;

        -- Group G1: the timer counts and sets the compare 0 flag
        report "=== GROUP G1: baseline (mux-release + compare0 flag) ===" severity note;
        bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000020");
        bus_write(clk, pbus, RegSlotTIMxCR,   x"00000140");
        poll_val_counting(60, ok);
        sb.check_true("G1: TIMxVAL visibly counting after enable (mux-release gotcha, bounded poll)", ok);
        poll_sr_bit(0, '1', 80, ok);
        sb.check_true("G1: compare0 flag (SR bit0) sets (bounded poll)", ok);

        -- Group G2: compare 0 event; compare 2 restarts the counter for a short period
        report "=== GROUP G2: evt_compare0 flip count ===" severity note;
        reset_pulse;
        bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000010");
        bus_write(clk, pbus, RegSlotTIMxCMP2, x"00000020");
        evt_mon_reset;
        bus_write(clk, pbus, RegSlotTIMxCR, x"000001C0");
        poll_val_counting(60, ok);
        sb.check_true("G2: TIMxVAL visibly counting (mux-release gotcha, bounded poll)", ok);

        wait_flips_ge(evt_cmp0_flips, 3, 400, ok);
        sb.check_true("G2a: evt_compare0 reaches 3 flips across 3 compare events (bounded poll)", ok);

        -- Stop at once, so that no further event can come
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
        sb.check_true("G2a: evt_compare0 flip count is EXACTLY 3 (no overshoot after disable)",
                      evt_cmp0_flips = 3);

        -- A stopped timer gives no event
        evt_mon_reset;
        wait_edges(80);
        sb.check_true("G2b: STOPPED timer produces zero evt_compare0 flips over a bounded window",
                      evt_cmp0_flips = 0);
        sb.check_true("G2b: STOPPED timer produces zero evt_overflow flips over the same window",
                      evt_ovf_flips = 0);

        -- Group G3: overflow event, from a start value just before the wrap
        report "=== GROUP G3: evt_overflow flip count ===" severity note;
        reset_pulse;

        -- Compare 0 out of reach, as its reset value matches right after the wrap
        bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000100");
        bus_write(clk, pbus, RegSlotTIMxVAL, x"FFFFFFF0");
        evt_mon_reset;
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
        poll_val_counting(60, ok);
        sb.check_true("G3: TIMxVAL visibly counting from the loaded value (mux-release gotcha, bounded poll)", ok);

        wait_flips_ge(evt_ovf_flips, 1, 80, ok);
        sb.check_true("G3a: evt_overflow reaches 1 flip after the wrap (bounded poll)", ok);

        -- Stop at once, so that no further event can come
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
        sb.check_true("G3a: evt_overflow flip count is EXACTLY 1 (no overshoot after disable)",
                      evt_ovf_flips = 1);
        sb.check_true("G3a: evt_compare0 did not spuriously flip on this run (never neared compare0)",
                      evt_cmp0_flips = 0);

        -- Overflow flag
        poll_sr_bit(3, '1', 20, ok);
        sb.check_true("G3b: overflow flag (SR bit3) sets", ok);

        -- Group G4: start and stop tasks
        report "=== GROUP G4: task_start / task_stop ===" severity note;
        reset_pulse;
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000100");

        -- Start
        pulse1(task_start);
        bus_read(clk, pbus, read_data, RegSlotTIMxCR, rdw);
        sb.check_bit("G4a: task_start sets CR(6) (timer enable)", to_X01(rdw(6)), '1');
        poll_val_counting(60, ok);
        sb.check_true("G4a: TIMxVAL visibly counting after task_start (bounded poll)", ok);

        -- Stop
        pulse1(task_stop);
        bus_read(clk, pbus, read_data, RegSlotTIMxCR, rdw);
        sb.check_bit("G4b: task_stop clears CR(6) (timer enable)", to_X01(rdw(6)), '0');
        bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw);
        wait_edges(20);
        bus_read(clk, pbus, read_data, RegSlotTIMxVAL, rdw2);
        sb.check_true("G4b: TIMxVAL frozen after task_stop", rdw = rdw2);

        -- Both in one cycle: the stop wins
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
        pulse_both_tasks;
        bus_read(clk, pbus, read_data, RegSlotTIMxCR, rdw);
        sb.check_bit("G4c: coincident task_start+task_stop -> CR(6)=0 (stop wins)", to_X01(rdw(6)), '0');

        -- A start task wins over a write that disables the timer
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
        coincident_cr_write_task(x"00000000", '1', '0');
        bus_read(clk, pbus, read_data, RegSlotTIMxCR, rdw);
        sb.check_bit(
            "G4d: coincident CPU write (bit6=0) + task_start -> CR(6)=1 (task wins)",
            to_X01(rdw(6)),
            '1');

        -- A stop task wins over a write that enables the timer
        coincident_cr_write_task(x"00000040", '0', '1');
        bus_read(clk, pbus, read_data, RegSlotTIMxCR, rdw);
        sb.check_bit(
            "G4e: coincident CPU write (bit6=1) + task_stop -> CR(6)=0 (task wins)",
            to_X01(rdw(6)),
            '0');

        -- Group G5: the event does not depend on the interrupt enable
        report "=== GROUP G5: evt_compare0 independent of the masked IRQ enable ===" severity note;
        reset_pulse;
        bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000020");
        evt_mon_reset;
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
        poll_val_counting(60, ok);
        sb.check_true("G5: TIMxVAL visibly counting (mux-release gotcha, bounded poll)", ok);

        wait_flips_ge(evt_cmp0_flips, 1, 80, ok);
        sb.check_true("G5a: evt_compare0 still flips on match with compare0_int_enable masked (bounded poll)", ok);
        sb.check_bit(
            "G5b: irq_cmp0 stays 0 (post-mask IRQ, unlike the raw evt_compare0 tap)",
            to_X01(irq_cmp0),
            '0');
        bus_read(clk, pbus, read_data, RegSlotTIMxSR, rdw);
        sb.check_bit(
            "G5c: the raw compare0 flag (SR bit0) is set even though the IRQ is masked",
            to_X01(rdw(0)),
            '1');
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");

        -- Group G6: compare 1 and the captures
        report "=== GROUP G6: TIMxCMP1 / TIMxCAP0 / TIMxCAP1 ===" severity note;
        reset_pulse;

        bus_write(clk, pbus, RegSlotTIMxCMP1, x"0000ABCD");
        bus_read(clk, pbus, read_data, RegSlotTIMxCMP1, rdw);
        sb.check_slv("G6a: TIMxCMP1 readback", rdw, x"0000ABCD");
        bus_write(clk, pbus, RegSlotTIMxCMP1, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, RegSlotTIMxCMP1, rdw);
        sb.check_slv("G6b: TIMxCMP1 stores all four byte lanes", rdw, x"FFFFFFFF");

        -- Captures read 0 before any edge
        bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw);
        sb.check_slv("G6c: TIMxCAP0 reads 0 before any capture", rdw, x"00000000");
        bus_read(clk, pbus, read_data, RegSlotTIMxCAP1, rdw);
        sb.check_slv("G6d: TIMxCAP1 reads 0 before any capture", rdw, x"00000000");

        -- Both captures on the rising edge
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000D40");
        poll_val_counting(60, ok);
        sb.check_true("G6e: TIMxVAL visibly counting before the capture edge", ok);
        wait_edges(20);

        -- Capture 0
        cap0_in <= '1';
        poll_sr_bit(4, '1', 80, ok);
        sb.check_true("G6f: a cap0 rising edge sets CAP0IF (SR bit 4)", ok);
        bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw);
        sb.check_true("G6g: TIMxCAP0 holds a non-zero snapshot of the counter",
                      rdw /= x"00000000");

        -- Capture 1
        cap1_in <= '1';
        poll_sr_bit(5, '1', 80, ok);
        sb.check_true("G6h: a cap1 rising edge sets CAP1IF (SR bit 5)", ok);
        bus_read(clk, pbus, read_data, RegSlotTIMxCAP1, rdw2);
        sb.check_true("G6i: TIMxCAP1 holds a non-zero snapshot of the counter",
                      rdw2 /= x"00000000");

        -- Clear the capture flags
        bus_write(clk, pbus, RegSlotTIMxSR, x"00000030");
        poll_sr_bit(4, '0', 20, ok);
        sb.check_true("G6j: a written 1 clears CAP0IF", ok);
        poll_sr_bit(5, '0', 20, ok);
        sb.check_true("G6k: a written 1 clears CAP1IF", ok);
        bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw);
        sb.check_true("G6l: clearing the flag leaves TIMxCAP0 standing", rdw /= x"00000000");

        -- A switch to the falling edge while the pin is high captures nothing
        bus_write(clk, pbus, RegSlotTIMxCR, x"00001D40");
        wait_edges(20);
        bus_write(clk, pbus, RegSlotTIMxSR, x"00000010");
        poll_sr_bit(4, '0', 20, ok);
        sb.check_true("G6m: arming CAP0FE with cap0_in already high raises no flag", ok);

        -- The selected edge captures
        cap0_in <= '0';
        poll_sr_bit(4, '1', 80, ok);
        sb.check_true("G6n: with CAP0FE set a FALLING cap0 edge sets CAP0IF", ok);
        bus_read(clk, pbus, read_data, RegSlotTIMxCAP0, rdw2);
        sb.check_true("G6o: the second capture takes a fresh, later snapshot",
                      rdw2 /= x"00000000" and rdw2 > rdw);

        -- The other edge does not
        bus_write(clk, pbus, RegSlotTIMxSR, x"00000010");
        poll_sr_bit(4, '0', 20, ok);
        cap0_in <= '1';
        wait_edges(40);
        bus_read(clk, pbus, read_data, RegSlotTIMxSR, rdw);
        sb.check_bit("G6p: the unselected cap0 edge leaves CAP0IF clear", rdw(4), '0');

        -- Group G7: a capture around a clear is either read or flagged again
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

        -- Group G8: compares and overflow on one edge, swept across a clear
        report "=== GROUP G8: compare and overflow events around a clear ===" severity note;
        bus_write(clk, pbus, RegSlotTIMxCMP0, x"FFFFFFFF");
        bus_write(clk, pbus, RegSlotTIMxCMP1, x"FFFFFFFF");
        bus_write(clk, pbus, RegSlotTIMxCMP2, x"FFFFFFFF");
        for d in 0 to 30 loop
            bus_write(clk, pbus, RegSlotTIMxVAL, std_logic_vector(to_unsigned(d, 32) - 40));
            wait_edges(4);
            bus_write(clk, pbus, RegSlotTIMxSR, x"0000000F");
            evt_mon_reset;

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
                sb.check_true("G8: the events at offset " & integer'image(d) & " are cleared", sr(3 downto 0) = "0000");
            end if;

            -- Stopping the timer clears the compare 2 flag only
            bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
            bus_read(clk, pbus, read_data, RegSlotTIMxSR, rdw);
            sb.check_slv("G8: stopping the timer clears CMP2IF only", rdw, sr and x"0000003B");
        end loop;
        sb.check_true("G8: some events fell just after the clear", met >= 2);

        -- Group G9: short periods on a slow timer clock
        report "=== GROUP G9: a tick of 1 and 2 counts on a slow timer clock ===" severity note;
        for counts in 1 to 2 loop
            for by_task in boolean loop
                reset_pulse;
                bus_write(clk, pbus, RegSlotTIMxCMP2, std_logic_vector(to_unsigned(counts - 1, 32)));
                bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000000");
                evt_mon_reset;
                n_cmp0 := 0;
                n_cmp2 := 0;

                -- Slow clock, restart at compare 2, and two interrupts
                bus_write(clk, pbus, RegSlotTIMxCR, x"000601C5");
                take_ticks(64 * 40);
                sb.check_true(
                    "G9: tick of " & integer'image(counts) & ", " & integer'image(evt_cmp0_flips) & " compare 0 matches, "
                        & integer'image(n_cmp0) & " flags",
                    n_cmp0 = evt_cmp0_flips and evt_cmp0_flips > 15);
                sb.check_true("G9: tick of " & integer'image(counts) & ", " & integer'image(n_cmp2) & " CMP2IF",
                              n_cmp2 <= n_cmp0 and n_cmp2 >= n_cmp0 - 1);

                -- A stop right after an event keeps its flag, and the restart adds none
                for n in 1 to 8 loop
                    wait until evt_compare0'event;
                    if by_task then
                        pulse1(task_stop);
                    else
                        bus_write(clk, pbus, RegSlotTIMxCR, x"00060185");
                    end if;
                    take_ticks(6);
                    sb.check_true(
                        "G9: a stop right after an event leaves its flag, " & integer'image(evt_cmp0_flips) & " matches, "
                            & integer'image(n_cmp0) & " flags",
                        n_cmp0 = evt_cmp0_flips);
                    take_ticks(200);
                    if by_task then
                        pulse1(task_start);
                    else
                        bus_write(clk, pbus, RegSlotTIMxCR, x"000601C5");
                    end if;
                    take_ticks(20);
                    sb.check_true("G9: the restart sets no flag", n_cmp0 = evt_cmp0_flips);
                end loop;
            end loop;
        end loop;

        -- Group G-NEG: negative control, one check that must fail
        report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
        reset_pulse;
        bus_write(clk, pbus, RegSlotTIMxCMP0, x"00000008");
        evt_mon_reset;
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000140");
        wait_flips_ge(evt_cmp0_flips, 1, 80, ok);
        bus_write(clk, pbus, RegSlotTIMxCR, x"00000000");
        sb.check_true("NEGATIVE CONTROL: wrong expected evt_compare0 flip count (must FAIL)",
                      ok and evt_cmp0_flips = 2);

        -- Verdict: exactly one failure is expected
        wait for 1 us;
        sb.report_summary("TIMER TB");

        if sb.errors = 1 then
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   TIMER_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   TIMER TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   TIMER_TB FAIL (expected exactly 1 failure [negative control], got " &
                integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        tb_done <= true;
        stop;
        wait;
    end process stim_proc;

end architecture sim;
