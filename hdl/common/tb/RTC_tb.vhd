-- VestaRV: RTC testbench
-- Checks set-time, alarm, periodic tick, interrupt and event taps of the RTC peripheral
-- The bench keeps its own wall clock from lfxt_in and never reads one inside the DUT

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.rtc_bfm_pkg.all;

entity RTC_tb is
end entity RTC_tb;

architecture sim of RTC_tb is

    -- === Constants ===
    -- Clock periods
    constant PERIOD      : time := 20 ns;
    constant LFXT_PERIOD : time := 100 ns;

    -- Allowed lag of a read behind the reference, in lfxt ticks, for the clock crossings
    constant CMP_BOUND : natural := 8;

    -- Fraction of a second just before the next one, to keep the alarm waits short
    constant SUB_LATE : std_logic_vector(14 downto 0) := "111111100000000";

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

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks, time limit and monitors ===
    -- Clocks, with the bus clock gated by the select
    clock_gen(clk, PERIOD);
    clock_gen(lfxt_in, LFXT_PERIOD);
    time_limit("RTC_TB", 20 ms);
    ClkMem <= clk when pbus.en_mem = '0' else '0';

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
    -- Runs every test group in order
    stim_proc : process
        -- Last wall clock read, with the reference before and after it, and the read before that
        variable dut47  : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable ref_lo : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable ref_hi : unsigned(RTC_CNT_BITS - 1 downto 0);
        variable prev47 : unsigned(RTC_CNT_BITS - 1 downto 0);

        -- Reference time of the last tick
        variable last_tick : unsigned(RTC_CNT_BITS - 1 downto 0);

        -- Reads a register and checks it
        procedure check_reg(
            tag  : in string;
            slot : in natural;
            exp  : in std_logic_vector(31 downto 0)) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, rdata_out, slot, got);
            sb.check_slv(tag, got, exp);
        end procedure;

        -- Reads the status register and checks one bit
        procedure check_flag(
            tag     : in string;
            bit_idx : in natural;
            exp     : in std_logic) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, got);
            sb.check_bit(tag, to_X01(got(bit_idx)), exp);
        end procedure;

        -- Waits until a status flag is set
        procedure wait_flag(
            tag     : in string;
            bit_idx : in natural) is
            variable done_ok : boolean;
        begin
            rtc_wait_flag(clk, pbus, rdata_out, bit_idx, '1', done_ok);
            sb.check_true(tag, done_ok);
        end procedure;

        -- Waits until a write has crossed to the slow clock, and prints the check if it has a name
        procedure wait_commit(tag : in string := "") is
            variable done_ok : boolean;
        begin
            rtc_wait_sync_clear(clk, pbus, rdata_out, done_ok);
            if tag = "" then
                sb.check(done_ok, "SR.SYNC cleared");
            else
                sb.check_true(tag, done_ok);
            end if;
        end procedure;

        -- Writes a register of the slow clock and waits until the write has crossed
        procedure commit(
            slot : in natural;
            data : in std_logic_vector(31 downto 0);
            tag  : in string := "") is
        begin
            bus_write(clk, pbus, slot, data);
            wait_commit(tag);
        end procedure;

        -- Clears status bits, then reads CR so that the clear lands before the next SR read
        procedure w1c(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, RTC_SLOT_SR, mask);
            bus_read(clk, pbus, rdata_out, RTC_SLOT_CR, r);
        end procedure;

        -- Leaves only the counter running and clears both flags
        procedure stop_engines is
        begin
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
            w1c(x"00000006");
        end procedure;

        -- Reads the wall clock
        procedure read_wall is
            variable sec : std_logic_vector(31 downto 0);
            variable sub : std_logic_vector(31 downto 0);
        begin
            ref_lo := ref_count;
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, sec);
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SUB, sub);
            ref_hi := ref_count;
            dut47  := rtc_combined(sec, sub);
        end procedure;

        -- True if the last wall clock read agrees with the reference
        impure function tracks_ref return boolean is
        begin
            return rtc_within(dut47, ref_lo, CMP_BOUND) and dut47 <= ref_hi;
        end function;

        -- Sets the time in the DUT and the reference, then waits for the load
        procedure set_time(
            sec : std_logic_vector(31 downto 0);
            sub : std_logic_vector(14 downto 0)) is
        begin
            bus_write(clk, pbus, RTC_SLOT_SUB, x"0000" & '0' & sub);

            -- Load the reference before the poll, so that the DUT is never ahead of it
            ref_load_val <= unsigned(sec) & unsigned(sub);
            ref_load     <= '1';
            bus_write(clk, pbus, RTC_SLOT_SEC, sec);
            wait for LFXT_PERIOD;
            ref_load     <= '0';
            wait_commit("set_time: SR.SYNC asserted then cleared (D8)");
        end procedure;

        -- Leaves the alarm and tick flags both set
        procedure make_both_pending(secbase : std_logic_vector(31 downto 0)) is
            variable alm_ok  : boolean;
            variable tick_ok : boolean;
        begin
            set_time(secbase, SUB_LATE);
            commit(RTC_SLOT_ALM, std_logic_vector(unsigned(secbase) + 1));
            commit(RTC_SLOT_PER, x"00000004");

            -- Clear old flags first, or the wait for the alarm could end too early
            w1c(x"00000006");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '1', '1', '1', '1'));
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_ALMF, '1', alm_ok);
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', tick_ok);
            sb.check(alm_ok and tick_ok, "alarm and tick flags both set");
        end procedure;

        -- Checks n ticks, each period lfxt ticks after the one before, give or take the crossings
        procedure measure_ticks(
            n        : in natural;
            period   : in natural;
            tag_seen : in string;
            tag_gap  : in string) is
            variable tick : unsigned(RTC_CNT_BITS - 1 downto 0);
            variable gap  : integer;
            variable ok   : boolean;
        begin
            for i in 1 to n loop
                rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
                tick := ref_count;
                gap  := to_integer(tick - last_tick);
                sb.check_true(tag_seen, ok);
                sb.check_true(tag_gap, gap >= period - 2 and gap <= period + 2);
                w1c(x"00000004");
                last_tick := tick;
            end loop;
        end procedure;

        -- Group G0: reset values
        procedure test_reset_values is
        begin
            report "=== GROUP G0: reset defaults ===" severity note;
            check_reg("G0: CR resets to 0", RTC_SLOT_CR, x"00000000");
            check_reg("G0: SR resets to 0", RTC_SLOT_SR, x"00000000");
            check_reg("G0: SEC resets to 0", RTC_SLOT_SEC, x"00000000");
            check_reg("G0: SUB resets to 0", RTC_SLOT_SUB, x"00000000");
            check_reg("G0: ALM resets to 0", RTC_SLOT_ALM, x"00000000");
            check_reg("G0: PER resets to 0", RTC_SLOT_PER, x"00000000");
            check_reg("G0: TRIM (reserved) reads 0", RTC_SLOT_TRIM, x"00000000");
            check_reg("G0: slot 7 reads 0", 7, x"00000000");
            sb.check_bit("G0: irq_rtc = 0 out of reset", to_X01(irq_rtc), '0');
        end procedure;

        -- Group G0b: register readback, implemented bits and the lane 0 write rule
        procedure test_registers is
        begin
            report "=== GROUP G0b: register file ===" severity note;

            bus_write(clk, pbus, RTC_SLOT_CR, x"7FFFFFE0");
            check_reg("G0b: CR implements bits 4:0 only", RTC_SLOT_CR, x"00000000");
            bus_write(clk, pbus, RTC_SLOT_CR, x"00000018");
            check_reg("G0b: CR holds the two IE bits", RTC_SLOT_CR, x"00000018");
            bus_write_lanes(clk, pbus, RTC_SLOT_CR, "1101", x"0000FF00");
            check_reg("G0b: a CR write without lane 0 changes nothing", RTC_SLOT_CR, x"00000018");
            bus_write(clk, pbus, RTC_SLOT_CR, x"00000000");
            check_reg("G0b: CR back to 0", RTC_SLOT_CR, x"00000000");

            -- A write with lane 0 replaces the whole ALM word, any other is ignored
            commit(RTC_SLOT_ALM, x"5AC3961E", "G0b: ALM commit SR.SYNC cleared");
            check_reg("G0b: ALM holds all 32 bits", RTC_SLOT_ALM, x"5AC3961E");
            bus_write_lanes(clk, pbus, RTC_SLOT_ALM, "1110", x"000000A7");
            wait_commit;
            check_reg("G0b: a lane-0 ALM write replaces all 32 bits", RTC_SLOT_ALM, x"000000A7");
            bus_write_lanes(clk, pbus, RTC_SLOT_ALM, "0111", x"3B000000");
            check_reg("G0b: an ALM write without lane 0 is ignored", RTC_SLOT_ALM, x"000000A7");
            commit(RTC_SLOT_ALM, x"00000000");
            check_reg("G0b: ALM back to 0", RTC_SLOT_ALM, x"00000000");

            -- Period register
            commit(RTC_SLOT_PER, x"7FFFFFFF");
            check_reg("G0b: PER implements bits 15:0 only", RTC_SLOT_PER, x"0000FFFF");
            commit(RTC_SLOT_PER, x"00000000");
            check_reg("G0b: PER back to 0", RTC_SLOT_PER, x"00000000");

            -- TRIM is reserved
            bus_write(clk, pbus, RTC_SLOT_TRIM, x"7FFFFFFF");
            check_reg("G0b: a TRIM write does not make TRIM readable", RTC_SLOT_TRIM, x"00000000");
            check_reg("G0b: a TRIM write does not reach CR", RTC_SLOT_CR, x"00000000");
        end procedure;

        -- Group G1: the wall clock advances with the reference
        procedure test_wall_clock is
        begin
            report "=== GROUP G1: wall-clock advance ===" severity note;
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
            ref_en <= '1';
            wait for 200 * LFXT_PERIOD;

            prev47 := (others => '0');
            for i in 0 to 5 loop
                wait for 300 * LFXT_PERIOD;
                read_wall;
                sb.check_true("G1: DUT wall clock advanced (monotonic non-decreasing)", dut47 >= prev47);
                sb.check_true("G1: DUT snapshot never ahead of reference (dut <= ref_hi)", dut47 <= ref_hi);
                sb.check_true("G1: DUT snapshot within staleness bound of reference",
                              rtc_within(dut47, ref_lo, CMP_BOUND));
                sb.check_true("G1: SUB field in range (< 32768)",
                              to_integer(dut47(RTC_SUB_BITS - 1 downto 0)) < RTC_SUB_MOD);
                prev47 := dut47;
            end loop;
        end procedure;

        -- Group G2: coherent reads of SEC and SUB
        procedure test_coherent_reads is
            variable secw : std_logic_vector(31 downto 0);
            variable subw : std_logic_vector(31 downto 0);
            variable rdw  : std_logic_vector(31 downto 0);
        begin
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
                    sb.check_true("G2: coherent pair within staleness bound of reference", tracks_ref);
                    sb.check_true("G2: coherent pair monotonic vs previous read", dut47 >= prev47);
                    prev47 := dut47;
                else
                    -- SEC ticked between the reads, so it may only have advanced
                    sb.check_true("G2: SEC recompare only advances (retry case)", unsigned(rdw) >= unsigned(secw));
                end if;
                wait for 40 * LFXT_PERIOD;
            end loop;
        end procedure;

        -- Group G3: setting the time
        procedure test_set_time is
        begin
            report "=== GROUP G3: set-time ===" severity note;
            set_time(x"12345678", "011111111110000");

            read_wall;
            check_reg("G3: SEC read-back = loaded 0x12345678", RTC_SLOT_SEC, x"12345678");
            sb.check_true("G3: loaded {SEC,SUB} within staleness bound of reference", tracks_ref);

            -- The clock moves on after the load
            prev47 := dut47;
            wait for 200 * LFXT_PERIOD;
            read_wall;
            sb.check_true("G3: counting resumes from loaded value (strictly greater)", dut47 > prev47);

            -- A wrap of SUB adds one to SEC
            set_time(x"00001000", "111111111110000");
            check_reg("G3: pre-wrap SEC = 0x1000", RTC_SLOT_SEC, x"00001000");
            wait for 40 * LFXT_PERIOD;
            check_reg("G3: sub-carry: SEC incremented by exactly one", RTC_SLOT_SEC, x"00001001");

            -- Clear the flags
            w1c(x"00000006");
        end procedure;

        -- Group G4: alarm
        procedure test_alarm is
        begin
            report "=== GROUP G4: alarm ===" severity note;

            -- G4a: the alarm fires in the next second
            set_time(x"00000100", SUB_LATE);
            commit(RTC_SLOT_ALM, x"00000101", "G4a: ALM commit SR.SYNC cleared");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '1', '0', '1', '0'));
            wait_flag("G4a: ALMF set at the alarm match (bounded wait)", RTC_SR_ALMF);
            check_flag("G4a: ALMF sticky set", RTC_SR_ALMF, '1');
            wait for 4 * PERIOD;
            sb.check_bit("G4a: irq_rtc asserted (ALMF & ALMIE)", to_X01(irq_rtc), '1');

            -- G4b: clearing the flag drops the interrupt
            w1c(x"00000002");
            check_flag("G4b: ALMF cleared after W1C", RTC_SR_ALMF, '0');
            wait for 4 * PERIOD;
            sb.check_bit("G4b: irq_rtc dropped after ALMF W1C", to_X01(irq_rtc), '0');

            -- G4c: no second alarm for the same match
            wait for 400 * LFXT_PERIOD;
            check_flag("G4c: one-shot -- no ALMF re-fire the next second", RTC_SR_ALMF, '0');

            -- G4d: a new alarm value fires again
            commit(RTC_SLOT_ALM, x"00000103");
            set_time(x"00000102", SUB_LATE);
            wait_flag("G4d: re-armed alarm fires again", RTC_SR_ALMF);
            check_flag("G4d: ALMF set on re-arm", RTC_SR_ALMF, '1');
            w1c(x"00000002");

            -- G4e: no alarm while it is disabled
            commit(RTC_SLOT_ALM, x"00000201");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '1', '0'));
            set_time(x"00000200", SUB_LATE);
            wait for 400 * LFXT_PERIOD;
            check_flag("G4e: ALMEN=0 suppresses ALMF (no fire)", RTC_SR_ALMF, '0');

            -- Disable the alarm and clear the flags
            stop_engines;
        end procedure;

        -- Group G5: periodic tick, every PER+1 lfxt ticks
        procedure test_tick is
            variable ok : boolean;
        begin
            report "=== GROUP G5: periodic tick ===" severity note;
            commit(RTC_SLOT_PER, x"00000004", "G5: PER commit SR.SYNC cleared");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '1', '0', '1'));

            -- Skip the first tick, whose phase includes the enable crossing
            wait_flag("G5: first TICKF observed (bounded)", RTC_SR_TICKF);
            wait for 2 * PERIOD;
            sb.check_bit("G5: irq_rtc asserted (TICKF & TICKIE)", to_X01(irq_rtc), '1');
            last_tick := ref_count;
            w1c(x"00000004");
            measure_ticks(5, 5, "G5: TICKF recurs (bounded wait)", "G5: tick cadence ~= PER+1 (=5) lfxt ticks");

            -- Change the period and check the new spacing
            commit(RTC_SLOT_PER, x"00000009");
            rtc_wait_flag(clk, pbus, rdata_out, RTC_SR_TICKF, '1', ok);
            sb.check(ok, "G5: TICKF sets after PER reprogram");
            last_tick := ref_count;
            w1c(x"00000004");
            measure_ticks(3, 10, "G5: TICKF recurs after PER reprogram", "G5: new cadence ~= PER+1 (=10) lfxt ticks");

            -- The tick does not disturb the wall clock
            read_wall;
            sb.check_true("G5: wall clock undisturbed by tick engine (tracks reference)", tracks_ref);

            -- Disable the tick and clear the flags
            stop_engines;
        end procedure;

        -- Group G6: the shared interrupt and its two enables
        procedure test_interrupt is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP G6: combined-IRQ demux ===" severity note;
            make_both_pending(x"00000300");
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
            sb.check_bit("G6: ALMF pending", to_X01(rdw(RTC_SR_ALMF)), '1');
            sb.check_bit("G6: TICKF pending", to_X01(rdw(RTC_SR_TICKF)), '1');
            wait for 2 * PERIOD;
            sb.check_bit("G6: irq_rtc high with both flags pending", to_X01(irq_rtc), '1');

            -- Stop both engines so that the flags are not set again
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '1', '1'));
            wait for 12 * LFXT_PERIOD;

            -- Clear one flag, then the other
            w1c(x"00000002");
            check_flag("G6: ALMF cleared, TICKF still pending", RTC_SR_TICKF, '1');
            wait for 2 * PERIOD;
            sb.check_bit("G6: irq_rtc still high (TICKF & TICKIE)", to_X01(irq_rtc), '1');
            w1c(x"00000004");
            wait for 2 * PERIOD;
            sb.check_bit("G6: irq_rtc drops only when BOTH cleared", to_X01(irq_rtc), '0');

            -- Alarm interrupt masked
            make_both_pending(x"00000400");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '1'));
            wait for 12 * LFXT_PERIOD;
            sb.check_bit("G6: ALMIE=0/TICKIE=1 -> irq high from TICKF", to_X01(irq_rtc), '1');
            w1c(x"00000004");
            check_flag("G6: ALMF still pending under ALMIE=0", RTC_SR_ALMF, '1');
            wait for 2 * PERIOD;
            sb.check_bit("G6: irq low with ALMF pending but ALMIE=0 (masked)", to_X01(irq_rtc), '0');

            -- Both interrupts masked
            make_both_pending(x"00000500");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
            wait for 12 * LFXT_PERIOD;
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SR, rdw);
            sb.check_bit("G6: ALMF pending, IE masked", to_X01(rdw(RTC_SR_ALMF)), '1');
            sb.check_bit("G6: TICKF pending, IE masked", to_X01(rdw(RTC_SR_TICKF)), '1');
            sb.check_bit("G6: irq low with both flags set but both IE=0", to_X01(irq_rtc), '0');

            -- Clear the flags
            w1c(x"00000006");
        end procedure;

        -- Group G7a: the tick raises the interrupt with the bus idle
        procedure test_idle_bus is
            variable ok : boolean := false;
        begin
            report "=== GROUP G7: always-on / reset-sync ===" severity note;
            set_time(x"00000600", "000000000000000");
            commit(RTC_SLOT_PER, x"00000004");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '1', '0', '1'));
            w1c(x"00000006");
            pbus <= PERIPH_BUS_IDLE;
            wait for 2 * PERIOD;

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
        end procedure;

        -- Group G7b: a reset in the middle of a count clears the clock
        procedure test_reset_in_count is
        begin
            wait for 100 * LFXT_PERIOD;
            resetn <= '0';
            ref_en <= '0';
            wait for 5 * PERIOD;
            resetn <= '1';
            ref_load_val <= (others => '0');
            ref_load     <= '1';
            wait for 2 * LFXT_PERIOD;
            ref_load     <= '0';
            wait for 8 * PERIOD;

            check_reg("G7b: SEC back to 0 after reset", RTC_SLOT_SEC, x"00000000");
            check_reg("G7b: SUB back to 0 after reset", RTC_SLOT_SUB, x"00000000");
            check_reg("G7b: CR back to 0 after reset", RTC_SLOT_CR, x"00000000");
            sb.check_bit("G7b: irq_rtc low after reset", to_X01(irq_rtc), '0');

            -- The clock restarts from zero
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
            ref_en <= '1';
            wait for 300 * LFXT_PERIOD;
            read_wall;
            sb.check_true("G7b: counter restarts and advances from 0", dut47 > to_unsigned(0, RTC_CNT_BITS));
            sb.check_true("G7b: restarted count tracks reference within bound", tracks_ref);
        end procedure;

        -- Group G-EV-a: one tap pulse for each tick, after skipping the first tick
        procedure test_tick_tap is
            variable tickcnt : natural := 0;
        begin
            report "=== GROUP G-EV: EVFAB taps (evt_alarm/evt_tick) ===" severity note;

            commit(RTC_SLOT_PER, x"00000004", "G-EV a0: PER commit SR.SYNC cleared");
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '1', '0', '1'));

            wait_flag("G-EV a1: first TICKF observed (bounded, priming the cadence)", RTC_SR_TICKF);
            w1c(x"00000004");

            pulse_high(clk, evt_mon_clear);
            for i in 0 to 4 loop
                wait_flag("G-EV a2: TICKF recurs (bounded wait)", RTC_SR_TICKF);
                w1c(x"00000004");
                tickcnt := tickcnt + 1;
            end loop;
            sb.check_true("G-EV a3: evt_tick pulses exactly N times matching N TICKF events",
                          evt_tick_starts = tickcnt);
            sb.check_true("G-EV a4: every evt_tick pulse is exactly one clk wide (highs = starts)",
                          evt_tick_highs = evt_tick_starts);

            -- Disable the tick and clear the flags
            stop_engines;
        end procedure;

        -- Group G-EV-b: one tap pulse for one alarm
        procedure test_alarm_tap is
        begin
            set_time(x"00000700", SUB_LATE);
            commit(RTC_SLOT_ALM, x"00000701", "G-EV b0: ALM commit SR.SYNC cleared");

            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '1', '0', '1', '0'));
            wait_flag("G-EV b1: ALMF set at the alarm match (bounded wait)", RTC_SR_ALMF);
            sb.check_true("G-EV b2: evt_alarm pulsed exactly once for the alarm match", evt_alarm_starts = 1);
            sb.check_true("G-EV b3: that evt_alarm pulse is exactly one clk wide", evt_alarm_highs = 1);

            -- Disable the alarm and clear the flags
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '0', '0', '0', '0'));
            w1c(x"00000002");
        end procedure;

        -- Group G-EV-c: both taps pulse with the interrupts masked, and irq_rtc stays low
        procedure test_masked_taps is
        begin
            set_time(x"00000800", SUB_LATE);
            commit(RTC_SLOT_ALM, x"00000801");
            commit(RTC_SLOT_PER, x"00000004");
            w1c(x"00000006");

            -- Set both flags with both enables off
            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, RTC_SLOT_CR, rtc_mk_cr('1', '1', '1', '0', '0'));
            sb.check_bit("G-EV c0: irq_rtc low right after enabling with both IE=0", to_X01(irq_rtc), '0');

            wait_flag("G-EV c1: TICKF still sets with TICKIE=0 (bounded wait)", RTC_SR_TICKF);
            sb.check_true("G-EV c2: evt_tick still pulsed (>=1) with TICKIE=0 (pre-IE tap)", evt_tick_starts >= 1);
            sb.check_bit("G-EV c3: irq_rtc stays low with TICKF pending but TICKIE=0", to_X01(irq_rtc), '0');
            w1c(x"00000004");

            -- The alarm still sets its flag
            wait_flag("G-EV c4: ALMF still sets with ALMIE=0 (bounded wait)", RTC_SR_ALMF);
            sb.check_true("G-EV c5: evt_alarm still pulsed exactly once with ALMIE=0 (pre-IE tap, one-shot)",
                          evt_alarm_starts = 1);
            sb.check_true("G-EV c6: that evt_alarm pulse is exactly one clk wide", evt_alarm_highs = 1);
            sb.check_bit("G-EV c7: irq_rtc stays low with ALMF pending but ALMIE=0", to_X01(irq_rtc), '0');

            -- Disable both engines and clear the flags
            stop_engines;
        end procedure;

        -- Group G-EV-d: no pulses with both engines off
        procedure test_quiet_taps is
        begin
            pulse_high(clk, evt_mon_clear);
            wait for 200 * LFXT_PERIOD;
            sb.check_true("G-EV d1: evt_tick stays 0 with nothing pending (bounded window)",
                          evt_tick_starts = 0 and evt_tick_highs = 0);
            sb.check_true("G-EV d2: evt_alarm stays 0 with nothing pending (bounded window)",
                          evt_alarm_starts = 0 and evt_alarm_highs = 0);
        end procedure;

        -- Group G-NEG: negative control, one check that must fail
        procedure negative_control is
            variable secw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
            bus_read(clk, pbus, rdata_out, RTC_SLOT_SEC, secw);
            sb.check_slv(
                "NEGATIVE CONTROL: wrong expected SEC (must FAIL)",
                secw,
                std_logic_vector(unsigned(secw) + 1));
        end procedure;

    begin
        ref_en <= '0';
        reset_pulse(resetn, PERIOD, 12, 8);
        test_reset_values;
        test_registers;
        test_wall_clock;
        test_coherent_reads;
        test_set_time;
        test_alarm;
        test_tick;
        test_interrupt;
        test_idle_bus;
        test_reset_in_count;
        test_tick_tap;
        test_alarm_tap;
        test_masked_taps;
        test_quiet_taps;
        negative_control;

        -- Verdict: exactly one failure is expected
        wait for 1 us;
        sb.finish("RTC_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process stim_proc;

end architecture sim;
