-- VestaRV: RTC testbench
-- Checks set-time, alarm, periodic tick, interrupt and event taps of the RTC peripheral
-- The bench keeps its own wall clock from lfxt_in and never reads one inside the DUT

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.rtc_bfm_pkg.all;

entity RTC_tb is
end entity RTC_tb;

architecture sim of RTC_tb is

    -- === Constants ===
    -- Clock periods
    constant PERIOD   : time    := 20 ns;
    constant LFXT_HALF: time    := 50 ns;

    -- Allowed lag of a read behind the reference, in lfxt ticks, for the clock crossings
    constant CMP_BOUND : natural := 8;

    -- === Component declaration ===
    -- Component declaration, bound by default to the RTC entity
    component RTC is
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            lfxt_in     : in  std_logic;
            irq_rtc     : out std_logic;
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);

            evt_alarm   : out std_logic;
            evt_tick    : out std_logic
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk     : std_logic := '0';
    signal ClkMem  : std_logic := '0';
    signal lfxt_in : std_logic := '0';
    signal resetn  : std_logic := '0';

    -- Interrupt
    signal irq_rtc : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Event taps
    signal evt_alarm : std_logic;
    signal evt_tick  : std_logic;

    -- Pulse starts and high cycles of each event tap, equal when every pulse is one clk wide
    signal evt_alarm_starts : natural := 0;
    signal evt_alarm_highs  : natural := 0;
    signal evt_tick_starts  : natural := 0;
    signal evt_tick_highs   : natural := 0;
    signal evt_alarm_prev   : std_logic := '0';
    signal evt_tick_prev    : std_logic := '0';
    signal evt_mon_clear    : std_logic := '0';

    -- Reference wall clock, with its enable and load
    signal ref_count    : unsigned(RTC_CNT_BITS - 1 downto 0) := (others => '0');
    signal ref_en       : std_logic := '0';
    signal ref_load     : std_logic := '0';
    signal ref_load_val : unsigned(RTC_CNT_BITS - 1 downto 0) := (others => '0');

    -- Stops the clocks and the watchdog at the end
    signal tb_done : boolean := false;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and monitors ===
    -- Clocks, with the bus clock gated by the select
    clk     <= not clk after PERIOD / 2;
    lfxt_in <= not lfxt_in after LFXT_HALF;
    ClkMem  <= clk when pbus.en_mem = '0' else '0';

    -- Counts the reference wall clock
    ref_proc : process(lfxt_in)
    begin
        if rising_edge(lfxt_in) then
            if ref_load = '1' then
                ref_count <= ref_load_val;
            elsif ref_en = '1' then
                ref_count <= ref_count + 1;
            end if;
        end if;
    end process;

    -- Counts the pulses on each event tap
    evt_mon_proc : process(clk)
        variable a_lvl : std_logic;
        variable t_lvl : std_logic;
    begin
        if rising_edge(clk) then
            a_lvl := to_X01(evt_alarm);
            t_lvl := to_X01(evt_tick);
            if evt_mon_clear = '1' then
                evt_alarm_starts <= 0;
                evt_alarm_highs  <= 0;
                evt_tick_starts  <= 0;
                evt_tick_highs   <= 0;
                evt_alarm_prev   <= a_lvl;
                evt_tick_prev    <= t_lvl;
            else
                if a_lvl = '1' then
                    evt_alarm_highs <= evt_alarm_highs + 1;
                    if evt_alarm_prev /= '1' then
                        evt_alarm_starts <= evt_alarm_starts + 1;
                    end if;
                end if;
                if t_lvl = '1' then
                    evt_tick_highs <= evt_tick_highs + 1;
                    if evt_tick_prev /= '1' then
                        evt_tick_starts <= evt_tick_starts + 1;
                    end if;
                end if;
                evt_alarm_prev <= a_lvl;
                evt_tick_prev  <= t_lvl;
            end if;
        end if;
    end process;

    -- === Device under test ===
    dut : component RTC
        port map (
            clk         => clk,
            resetn      => resetn,
            lfxt_in     => lfxt_in,
            irq_rtc     => irq_rtc,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            evt_alarm   => evt_alarm,
            evt_tick    => evt_tick
        );

    -- === Test sequence ===
    -- Stops the bench with a failure if the test sequence hangs
    watchdog : process
    begin
        wait for 20 ms;
        if not tb_done then
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   RTC_TB FAIL (WATCHDOG TIMEOUT -- stimulus never finished)" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
            stop;
        end if;
        wait;
    end process;

    stim_proc : process
        variable rdw      : std_logic_vector(31 downto 0);
        variable secw     : std_logic_vector(31 downto 0);
        variable subw     : std_logic_vector(31 downto 0);
        variable dut47    : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable ref_lo   : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable ref_hi   : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable prev47   : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable ok       : boolean;
        variable alm_base : unsigned(31 downto 0) := x"00000100";
        variable d0       : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable d1       : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable delta    : integer;
        variable tickcnt  : natural;

        -- Writes chosen byte lanes, where bus_write always drives all of them
        procedure bus_write_lanes(
            slot  : in natural;
            lanes : in std_logic_vector(3 downto 0);
            data  : in std_logic_vector(31 downto 0)) is
        begin
            wait until clk = '0';
            pbus.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
            pbus.write_data  <= data;
            pbus.wen         <= lanes;
            pbus.en_mem      <= '0';
            wait until clk = '1';
            wait until clk = '0';
            pbus.en_mem <= '1';
            pbus.wen    <= (others => '1');
        end procedure;

        -- Clears status bits, then reads CR so that the clear lands before the next SR read
        procedure w1c(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, RTC_SLOT_SR, mask);
            bus_read (clk, pbus, rdata_out, RTC_SLOT_CR, r);
        end procedure;

        -- Clears the pulse counters, outside any timed window
        procedure evt_mon_reset is
        begin
            wait until clk = '0';
            evt_mon_clear <= '1';
            wait until clk = '1';
            wait until clk = '0';
            evt_mon_clear <= '0';
        end procedure;

        -- Reads the wall clock, with the reference before and after the two reads
        procedure read_wall(
            dutv : out unsigned(RTC_CNT_BITS - 1 downto 0);
            lo   : out unsigned(RTC_CNT_BITS - 1 downto 0);
            hi   : out unsigned(RTC_CNT_BITS - 1 downto 0)) is
            variable s : std_logic_vector(31 downto 0);
            variable u : std_logic_vector(31 downto 0);
        begin
            lo := ref_count;
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, s);
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SUB, u);
            hi := ref_count;
            dutv := rtc_combined(s, u);
        end procedure;

        -- Sets the time in the DUT and the reference, then waits for the load
        procedure set_time(
            sec : std_logic_vector(31 downto 0);
            sub : std_logic_vector(14 downto 0)) is
            variable done_ok : boolean;
        begin
            bus_write(clk, pbus, RTC_SLOT_SUB, x"0000" & '0' & sub);

            -- Load the reference before the poll, so that the DUT is never ahead of it
            ref_load_val <= unsigned(sec) & unsigned(sub);
            ref_load     <= '1';
            bus_write(clk, pbus, RTC_SLOT_SEC, sec);
            wait for 2 * LFXT_HALF;
            ref_load     <= '0';
            rtc_wait_sync_clear(clk, pbus, rdata_out, done_ok);
            sb.check_true("set_time: SR.SYNC asserted then cleared (D8)", done_ok);
        end procedure;

        -- Leaves the alarm and tick flags both set
        procedure make_both_pending(secbase : std_logic_vector(31 downto 0)) is
            variable done_ok : boolean;
        begin
            set_time(secbase, "111111100000000");
            bus_write(
                clk,
                pbus,
                RTC_SLOT_ALM,
                std_logic_vector(unsigned(secbase) + 1));
            rtc_wait_sync_clear(clk, pbus, rdata_out, done_ok);
            bus_write(clk, pbus, RTC_SLOT_PER, x"00000004");
            rtc_wait_sync_clear(clk, pbus, rdata_out, done_ok);

            -- Clear old flags first, or the wait for the alarm could end too early
            w1c(x"00000006");
            bus_write(
                clk,
                pbus,
                RTC_SLOT_CR,
                rtc_mk_cr('1', '1', '1', '1', '1'));
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_ALMF, '1', done_ok);
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', done_ok);
        end procedure;

    begin
        -- === Tests ===
        -- Reset
        resetn <= '0';
        pbus   <= PERIPH_BUS_IDLE;
        ref_en <= '0';
        wait for 12 * PERIOD;
        wait for 1 ns;
        resetn <= '1';
        wait for 8 * PERIOD;

        -- GROUP G0: reset defaults
        report "=== GROUP G0: reset defaults ===" severity note;
        bus_read(clk, pbus, rdata_out, RTC_SLOT_CR, rdw);
        sb.check_slv("G0: CR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_slv("G0: SR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, rdw);
        sb.check_slv("G0: SEC resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SUB, rdw);
        sb.check_slv("G0: SUB resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_ALM, rdw);
        sb.check_slv("G0: ALM resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_PER, rdw);
        sb.check_slv("G0: PER resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_TRIM, rdw);
        sb.check_slv("G0: TRIM (reserved) reads 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, 7, rdw);
        sb.check_slv("G0: slot 7 reads 0", rdw, x"00000000");
        sb.check_bit("G0: irq_rtc = 0 out of reset", to_X01(irq_rtc), '0');

        -- GROUP G0b: register readback, implemented bits and the lane 0 write rule
        report "=== GROUP G0b: register file ===" severity note;

        bus_write(clk, pbus, RTC_SLOT_CR, x"7FFFFFE0");
        bus_read (clk, pbus, rdata_out, RTC_SLOT_CR, rdw);
        sb.check_slv("G0b: CR implements bits 4:0 only", rdw, x"00000000");
        bus_write(clk, pbus, RTC_SLOT_CR, x"00000018");
        bus_read (clk, pbus, rdata_out, RTC_SLOT_CR, rdw);
        sb.check_slv("G0b: CR holds the two IE bits", rdw, x"00000018");
        bus_write_lanes(RTC_SLOT_CR, "1101", x"0000FF00");
        bus_read (clk, pbus, rdata_out, RTC_SLOT_CR, rdw);
        sb.check_slv("G0b: a CR write without lane 0 changes nothing", rdw, x"00000018");
        bus_write(clk, pbus, RTC_SLOT_CR, x"00000000");
        bus_read (clk, pbus, rdata_out, RTC_SLOT_CR, rdw);
        sb.check_slv("G0b: CR back to 0", rdw, x"00000000");

        -- A write with lane 0 replaces the whole ALM word, any other is ignored
        bus_write(clk, pbus, RTC_SLOT_ALM, x"5AC3961E");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        sb.check_true("G0b: ALM commit SR.SYNC cleared", ok);
        bus_read (clk, pbus, rdata_out, RTC_SLOT_ALM, rdw);
        sb.check_slv("G0b: ALM holds all 32 bits", rdw, x"5AC3961E");
        bus_write_lanes(RTC_SLOT_ALM, "1110", x"000000A7");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        bus_read (clk, pbus, rdata_out, RTC_SLOT_ALM, rdw);
        sb.check_slv("G0b: a lane-0 ALM write replaces all 32 bits", rdw, x"000000A7");
        bus_write_lanes(RTC_SLOT_ALM, "0111", x"3B000000");
        bus_read (clk, pbus, rdata_out, RTC_SLOT_ALM, rdw);
        sb.check_slv("G0b: an ALM write without lane 0 is ignored", rdw, x"000000A7");
        bus_write(clk, pbus, RTC_SLOT_ALM, x"00000000");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        bus_read (clk, pbus, rdata_out, RTC_SLOT_ALM, rdw);
        sb.check_slv("G0b: ALM back to 0", rdw, x"00000000");

        -- Period register
        bus_write(clk, pbus, RTC_SLOT_PER, x"7FFFFFFF");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        bus_read (clk, pbus, rdata_out, RTC_SLOT_PER, rdw);
        sb.check_slv("G0b: PER implements bits 15:0 only", rdw, x"0000FFFF");
        bus_write(clk, pbus, RTC_SLOT_PER, x"00000000");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        bus_read (clk, pbus, rdata_out, RTC_SLOT_PER, rdw);
        sb.check_slv("G0b: PER back to 0", rdw, x"00000000");

        -- TRIM is reserved
        bus_write(clk, pbus, RTC_SLOT_TRIM, x"7FFFFFFF");
        bus_read (clk, pbus, rdata_out, RTC_SLOT_TRIM, rdw);
        sb.check_slv("G0b: a TRIM write does not make TRIM readable", rdw, x"00000000");
        bus_read (clk, pbus, rdata_out, RTC_SLOT_CR, rdw);
        sb.check_slv("G0b: a TRIM write does not reach CR", rdw, x"00000000");

        -- GROUP G1: the wall clock advances with the reference
        report "=== GROUP G1: wall-clock advance ===" severity note;
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        ref_en <= '1';
        wait for 200 * (2 * LFXT_HALF);

        prev47 := (others => '0');
        for i in 0 to 5 loop
            wait for 300 * (2 * LFXT_HALF);
            read_wall(dut47, ref_lo, ref_hi);
            sb.check_true("G1: DUT wall clock advanced (monotonic non-decreasing)",
                          dut47 >= prev47);
            sb.check_true("G1: DUT snapshot never ahead of reference (dut <= ref_hi)",
                          dut47 <= ref_hi);
            sb.check_true("G1: DUT snapshot within staleness bound of reference",
                          rtc_within(dut47, ref_lo, CMP_BOUND));
            sb.check_true("G1: SUB field in range (< 32768)",
                          to_integer(dut47(RTC_SUB_BITS - 1 downto 0)) < RTC_SUB_MOD);
            prev47 := dut47;
        end loop;

        -- GROUP G2: coherent reads of SEC and SUB
        report "=== GROUP G2: coherent snapshot ===" severity note;
        prev47 := dut47;
        for i in 0 to 19 loop
            ref_lo := ref_count;
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, secw);
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SUB, subw);
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, rdw);
            ref_hi := ref_count;
            dut47  := rtc_combined(secw, subw);
            if secw = rdw then
                -- SEC did not change, so the pair is coherent
                sb.check_true("G2: coherent pair SUB in range (< 32768)",
                              to_integer(unsigned(subw(RTC_SUB_BITS - 1 downto 0))) < RTC_SUB_MOD);
                sb.check_true("G2: coherent pair within staleness bound of reference",
                              rtc_within(dut47, ref_lo, CMP_BOUND) and (dut47 <= ref_hi));
                sb.check_true("G2: coherent pair monotonic vs previous read",
                              dut47 >= prev47);
                prev47 := dut47;
            else
                -- SEC ticked between the reads, so it may only have advanced
                sb.check_true("G2: SEC recompare only advances (retry case)",
                              unsigned(rdw) >= unsigned(secw));
            end if;
            wait for 40 * (2 * LFXT_HALF);
        end loop;

        -- GROUP G3: set-time
        report "=== GROUP G3: set-time ===" severity note;
        set_time(x"12345678", "011111111110000");

        read_wall(dut47, ref_lo, ref_hi);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, secw);
        sb.check_slv("G3: SEC read-back = loaded 0x12345678", secw, x"12345678");
        sb.check_true("G3: loaded {SEC,SUB} within staleness bound of reference",
                      rtc_within(dut47, ref_lo, CMP_BOUND) and (dut47 <= ref_hi));

        -- The clock moves on after the load
        prev47 := dut47;
        wait for 200 * (2 * LFXT_HALF);
        read_wall(dut47, ref_lo, ref_hi);
        sb.check_true("G3: counting resumes from loaded value (strictly greater)",
                      dut47 > prev47);

        -- A wrap of SUB adds one to SEC
        set_time(x"00001000", "111111111110000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, secw);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SUB, subw);
        sb.check_slv("G3: pre-wrap SEC = 0x1000", secw, x"00001000");
        wait for 40 * (2 * LFXT_HALF);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, rdw);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SUB, subw);
        sb.check_slv("G3: sub-carry: SEC incremented by exactly one", rdw, x"00001001");

        -- Clear the flags
        w1c(x"00000006");

        -- GROUP G4: alarm, set close to a second boundary to keep the wait short
        report "=== GROUP G4: alarm ===" severity note;

        -- G4a: the alarm fires in the next second
        set_time(x"00000100", "111111100000000");
        bus_write(clk, pbus, RTC_SLOT_ALM, x"00000101");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        sb.check_true("G4a: ALM commit SR.SYNC cleared", ok);
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '1', '0', '1', '0'));
        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_ALMF, '1', ok);
        sb.check_true("G4a: ALMF set at the alarm match (bounded wait)", ok);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit("G4a: ALMF sticky set", to_X01(rdw(RTC_SR_ALMF)), '1');
        wait for 4 * PERIOD;
        sb.check_bit("G4a: irq_rtc asserted (ALMF & ALMIE)", to_X01(irq_rtc), '1');

        -- G4b: clearing the flag drops the interrupt
        w1c(x"00000002");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit("G4b: ALMF cleared after W1C", to_X01(rdw(RTC_SR_ALMF)), '0');
        wait for 4 * PERIOD;
        sb.check_bit("G4b: irq_rtc dropped after ALMF W1C", to_X01(irq_rtc), '0');

        -- G4c: no second alarm for the same match
        wait for 400 * (2 * LFXT_HALF);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit(
            "G4c: one-shot -- no ALMF re-fire the next second",
            to_X01(rdw(RTC_SR_ALMF)),
            '0');

        -- G4d: a new alarm value fires again
        bus_write(clk, pbus, RTC_SLOT_ALM, x"00000103");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        set_time(x"00000102", "111111100000000");
        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_ALMF, '1', ok);
        sb.check_true("G4d: re-armed alarm fires again", ok);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit("G4d: ALMF set on re-arm", to_X01(rdw(RTC_SR_ALMF)), '1');
        w1c(x"00000002");

        -- G4e: no alarm while it is disabled
        bus_write(clk, pbus, RTC_SLOT_ALM, x"00000201");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '1', '0'));
        set_time(x"00000200", "111111100000000");
        wait for 400 * (2 * LFXT_HALF);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit(
            "G4e: ALMEN=0 suppresses ALMF (no fire)",
            to_X01(rdw(RTC_SR_ALMF)),
            '0');

        -- Disable the alarm and clear the flags
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        w1c(x"00000006");

        -- GROUP G5: periodic tick, every PER+1 lfxt ticks
        report "=== GROUP G5: periodic tick ===" severity note;
        bus_write(clk, pbus, RTC_SLOT_PER, x"00000004");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        sb.check_true("G5: PER commit SR.SYNC cleared", ok);
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '1', '0', '1'));

        -- Skip the first tick, whose phase includes the enable crossing
        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
        sb.check_true("G5: first TICKF observed (bounded)", ok);
        wait for 2 * PERIOD;
        sb.check_bit("G5: irq_rtc asserted (TICKF & TICKIE)", to_X01(irq_rtc), '1');
        d0 := ref_count;
        w1c(x"00000004");

        for i in 0 to 4 loop
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
            d1 := ref_count;
            sb.check_true("G5: TICKF recurs (bounded wait)", ok);
            delta := to_integer(d1 - d0);
            sb.check_true("G5: tick cadence ~= PER+1 (=5) lfxt ticks",
                          delta >= 3 and delta <= 7);
            w1c(x"00000004");
            d0 := d1;
        end loop;

        -- Change the period and check the new spacing
        bus_write(clk, pbus, RTC_SLOT_PER, x"00000009");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
        d0 := ref_count;
        w1c(x"00000004");
        for i in 0 to 2 loop
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
            d1 := ref_count;
            sb.check_true("G5: TICKF recurs after PER reprogram", ok);
            delta := to_integer(d1 - d0);
            sb.check_true("G5: new cadence ~= PER+1 (=10) lfxt ticks",
                          delta >= 8 and delta <= 12);
            w1c(x"00000004");
            d0 := d1;
        end loop;

        -- The tick does not disturb the wall clock
        read_wall(dut47, ref_lo, ref_hi);
        sb.check_true("G5: wall clock undisturbed by tick engine (tracks reference)",
                      rtc_within(dut47, ref_lo, CMP_BOUND) and (dut47 <= ref_hi));

        -- Disable the tick and clear the flags
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        w1c(x"00000006");

        -- GROUP G6: the shared interrupt and its two enables
        report "=== GROUP G6: combined-IRQ demux ===" severity note;
        make_both_pending(x"00000300");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit("G6: ALMF pending", to_X01(rdw(RTC_SR_ALMF)), '1');
        sb.check_bit("G6: TICKF pending", to_X01(rdw(RTC_SR_TICKF)), '1');
        wait for 2 * PERIOD;
        sb.check_bit("G6: irq_rtc high with both flags pending", to_X01(irq_rtc), '1');

        -- Stop both engines so that the flags are not set again
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '1', '1'));
        wait for 12 * (2 * LFXT_HALF);

        -- Clear one flag, then the other
        w1c(x"00000002");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit("G6: ALMF cleared, TICKF still pending", to_X01(rdw(RTC_SR_TICKF)), '1');
        wait for 2 * PERIOD;
        sb.check_bit("G6: irq_rtc still high (TICKF & TICKIE)", to_X01(irq_rtc), '1');
        w1c(x"00000004");
        wait for 2 * PERIOD;
        sb.check_bit("G6: irq_rtc drops only when BOTH cleared", to_X01(irq_rtc), '0');

        -- Alarm interrupt masked
        make_both_pending(x"00000400");
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '1'));
        wait for 12 * (2 * LFXT_HALF);
        sb.check_bit("G6: ALMIE=0/TICKIE=1 -> irq high from TICKF", to_X01(irq_rtc), '1');
        w1c(x"00000004");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit("G6: ALMF still pending under ALMIE=0", to_X01(rdw(RTC_SR_ALMF)), '1');
        wait for 2 * PERIOD;
        sb.check_bit("G6: irq low with ALMF pending but ALMIE=0 (masked)", to_X01(irq_rtc), '0');

        -- Both interrupts masked
        make_both_pending(x"00000500");
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        wait for 12 * (2 * LFXT_HALF);
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
        sb.check_bit("G6: ALMF pending, IE masked", to_X01(rdw(RTC_SR_ALMF)), '1');
        sb.check_bit("G6: TICKF pending, IE masked", to_X01(rdw(RTC_SR_TICKF)), '1');
        sb.check_bit("G6: irq low with both flags set but both IE=0", to_X01(irq_rtc), '0');

        -- Clear the flags
        w1c(x"00000006");

        -- GROUP G7a: the tick raises the interrupt with the bus idle
        report "=== GROUP G7: always-on / reset-sync ===" severity note;
        set_time(x"00000600", "000000000000000");
        bus_write(clk, pbus, RTC_SLOT_PER, x"00000004");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '1', '0', '1'));
        w1c(x"00000006");
        pbus <= PERIPH_BUS_IDLE;
        wait for 2 * PERIOD;

        ok := false;
        for i in 0 to 400 loop
            wait until clk = '1';
            if to_X01(irq_rtc) = '1' then
                ok := true;
                exit;
            end if;
        end loop;
        sb.check_true("G7a: irq_rtc rose autonomously with the bus idle (D2)", ok);
        w1c(x"00000004");
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));

        -- GROUP G7b: a reset in the middle of a count clears the clock
        wait for 100 * (2 * LFXT_HALF);
        resetn <= '0';
        ref_en <= '0';
        wait for 5 * PERIOD;
        resetn <= '1';
        ref_load_val <= (others => '0');
        ref_load     <= '1';
        wait for 2 * LFXT_HALF * 2;
        ref_load     <= '0';
        wait for 8 * PERIOD;

        bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, rdw);
        sb.check_slv("G7b: SEC back to 0 after reset", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SUB, rdw);
        sb.check_slv("G7b: SUB back to 0 after reset", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, RTC_SLOT_CR, rdw);
        sb.check_slv("G7b: CR back to 0 after reset", rdw, x"00000000");
        sb.check_bit("G7b: irq_rtc low after reset", to_X01(irq_rtc), '0');

        -- The clock restarts from zero
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        ref_en <= '1';
        wait for 300 * (2 * LFXT_HALF);
        read_wall(dut47, ref_lo, ref_hi);
        sb.check_true("G7b: counter restarts and advances from 0",
                      dut47 > to_unsigned(0, RTC_CNT_BITS));
        sb.check_true("G7b: restarted count tracks reference within bound",
                      rtc_within(dut47, ref_lo, CMP_BOUND) and (dut47 <= ref_hi));

        -- GROUP G-EV: event taps, which ignore the interrupt enables
        report "=== GROUP G-EV: EVFAB taps (evt_alarm/evt_tick) ===" severity note;

        -- G-EV-a: one tap pulse for each tick, after skipping the first tick
        bus_write(clk, pbus, RTC_SLOT_PER, x"00000004");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        sb.check_true("G-EV a0: PER commit SR.SYNC cleared", ok);
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '1', '0', '1'));

        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
        sb.check_true("G-EV a1: first TICKF observed (bounded, priming the cadence)", ok);
        w1c(x"00000004");

        evt_mon_reset;
        tickcnt := 0;
        for i in 0 to 4 loop
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
            sb.check_true("G-EV a2: TICKF recurs (bounded wait)", ok);
            w1c(x"00000004");
            tickcnt := tickcnt + 1;
        end loop;
        sb.check_true("G-EV a3: evt_tick pulses exactly N times matching N TICKF events",
                      evt_tick_starts = tickcnt);
        sb.check_true("G-EV a4: every evt_tick pulse is exactly one clk wide (highs = starts)",
                      evt_tick_highs = evt_tick_starts);

        -- Disable the tick and clear the flags
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        w1c(x"00000006");

        -- G-EV-b: one tap pulse for one alarm
        set_time(x"00000700", "111111100000000");
        bus_write(clk, pbus, RTC_SLOT_ALM, x"00000701");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        sb.check_true("G-EV b0: ALM commit SR.SYNC cleared", ok);

        evt_mon_reset;
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '1', '0', '1', '0'));
        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_ALMF, '1', ok);
        sb.check_true("G-EV b1: ALMF set at the alarm match (bounded wait)", ok);
        sb.check_true("G-EV b2: evt_alarm pulsed exactly once for the alarm match",
                      evt_alarm_starts = 1);
        sb.check_true("G-EV b3: that evt_alarm pulse is exactly one clk wide",
                      evt_alarm_highs = 1);

        -- Disable the alarm and clear the flags
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        w1c(x"00000002");

        -- G-EV-c: both taps pulse with the interrupts masked, and irq_rtc stays low
        set_time(x"00000800", "111111100000000");
        bus_write(clk, pbus, RTC_SLOT_ALM, x"00000801");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        bus_write(clk, pbus, RTC_SLOT_PER, x"00000004");
        rtc_wait_sync_clear(clk, pbus, rdata_out, ok);
        w1c(x"00000006");

        -- Set both flags with both enables off
        evt_mon_reset;
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '1', '1', '0', '0'));
        sb.check_bit(
            "G-EV c0: irq_rtc low right after enabling with both IE=0",
            to_X01(irq_rtc),
            '0');

        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
        sb.check_true("G-EV c1: TICKF still sets with TICKIE=0 (bounded wait)", ok);
        sb.check_true("G-EV c2: evt_tick still pulsed (>=1) with TICKIE=0 (pre-IE tap)",
                      evt_tick_starts >= 1);
        sb.check_bit(
            "G-EV c3: irq_rtc stays low with TICKF pending but TICKIE=0",
            to_X01(irq_rtc),
            '0');
        w1c(x"00000004");

        -- The alarm still sets its flag
        rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_ALMF, '1', ok);
        sb.check_true("G-EV c4: ALMF still sets with ALMIE=0 (bounded wait)", ok);
        sb.check_true("G-EV c5: evt_alarm still pulsed exactly once with ALMIE=0 (pre-IE tap, one-shot)",
                      evt_alarm_starts = 1);
        sb.check_true("G-EV c6: that evt_alarm pulse is exactly one clk wide",
                      evt_alarm_highs = 1);
        sb.check_bit(
            "G-EV c7: irq_rtc stays low with ALMF pending but ALMIE=0",
            to_X01(irq_rtc),
            '0');

        -- Disable both engines and clear the flags
        bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
        w1c(x"00000006");

        -- G-EV-d: no pulses with both engines off
        evt_mon_reset;
        wait for 200 * (2 * LFXT_HALF);
        sb.check_true("G-EV d1: evt_tick stays 0 with nothing pending (bounded window)",
                      evt_tick_starts = 0 and evt_tick_highs = 0);
        sb.check_true("G-EV d2: evt_alarm stays 0 with nothing pending (bounded window)",
                      evt_alarm_starts = 0 and evt_alarm_highs = 0);

        -- Negative control: this check must fail, to prove that the scoreboard can
        report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
        bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, secw);
        sb.check_slv(
            "NEGATIVE CONTROL: wrong expected SEC (must FAIL)",
            secw,
            std_logic_vector(unsigned(secw) + 1));

        -- Verdict: exactly one error, from the negative control
        wait for 1 us;
        sb.report_summary("RTC TB");

        if sb.errors = 1 then
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   RTC_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   RTC TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   RTC_TB FAIL (expected exactly 1 failure [negative control], got " &
                integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        tb_done <= true;
        stop;
        wait;
    end process stim_proc;

end architecture sim;
