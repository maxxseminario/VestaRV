-- Self-checking test of the PWM peripheral
-- Period and duty are measured at the pins and compared with the programmed values

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.pwm_bfm_pkg.all;

entity PWM_tb is
end entity PWM_tb;

architecture sim of PWM_tb is

    -- === Constants ===
    -- Clock period
    constant PERIOD : time := 20 ns;

    -- Margin for the glitch monitor, which can miss the start of the first pulse
    constant MON_FLOOR_SLOP : natural := 2;

    -- === Component declaration ===
    -- The port list must match the entity, which default binding looks up by name
    component PWM is
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            irq_fault   : out std_logic;
            irq_evt     : out std_logic;
            pwm_out     : out std_logic_vector(1 downto 0);
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);

            evt_period   : out std_logic;
            evt_fault    : out std_logic;
            task_flttrig : in  std_logic := '0'
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Outputs and interrupts
    signal pwm_out   : std_logic_vector(1 downto 0);
    signal irq_fault : std_logic;
    signal irq_evt   : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Event outputs and fault task input
    signal evt_period   : std_logic;
    signal evt_fault    : std_logic;
    signal task_flttrig : std_logic := '0';

    -- Glitch monitor: shortest high and low pulse of each channel
    type nat_arr2 is array (0 to 1) of natural;
    signal mon_min_high : nat_arr2 := (others => natural'high);
    signal mon_min_low  : nat_arr2 := (others => natural'high);
    signal mon_run_high : nat_arr2 := (others => 0);
    signal mon_run_low  : nat_arr2 := (others => 0);
    signal mon_prev     : std_logic_vector(1 downto 0) := (others => '0');
    signal mon_clear    : std_logic := '0';

    -- Event monitor: pulses seen and cycles high, equal when each pulse is one cycle wide
    signal evt_period_starts : natural := 0;
    signal evt_period_highs  : natural := 0;
    signal evt_fault_starts  : natural := 0;
    signal evt_fault_highs   : natural := 0;
    signal evt_period_prev   : std_logic := '0';
    signal evt_fault_prev    : std_logic := '0';
    signal evt_mon_clear     : std_logic := '0';

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks, time limit and monitors ===
    -- Free-running clock and gated bus clock
    clock_gen(clk, PERIOD);
    time_limit("PWM_TB", 20 ms);
    ClkMem <= clk when pbus.en_mem = '0' else '0';

    -- Records the shortest complete high and low pulse since the last clear
    mon_proc : process(clk)
        variable lvl : std_logic;
    begin
        if rising_edge(clk) then
            for ch in 0 to 1 loop
                lvl := to_X01(pwm_out(ch));
                if mon_clear = '1' then
                    mon_min_high(ch) <= natural'high;
                    mon_min_low(ch)  <= natural'high;
                    mon_run_high(ch) <= 0;
                    mon_run_low(ch)  <= 0;
                    mon_prev(ch)     <= lvl;
                elsif lvl = mon_prev(ch) then
                    if lvl = '1' then
                        mon_run_high(ch) <= mon_run_high(ch) + 1;
                    else
                        mon_run_low(ch) <= mon_run_low(ch) + 1;
                    end if;
                else
                    -- A level change ends the pulse
                    if mon_prev(ch) = '1' then
                        if mon_run_high(ch) < mon_min_high(ch) then
                            mon_min_high(ch) <= mon_run_high(ch);
                        end if;
                        mon_run_low(ch) <= 1;
                    else
                        if mon_run_low(ch) < mon_min_low(ch) then
                            mon_min_low(ch) <= mon_run_low(ch);
                        end if;
                        mon_run_high(ch) <= 1;
                    end if;
                    mon_prev(ch) <= lvl;
                end if;
            end loop;
        end if;
    end process;

    -- Counts the pulses on the event outputs since the last clear
    evt_mon_proc : process(clk)
        variable p_lvl : std_logic;
        variable f_lvl : std_logic;
    begin
        if rising_edge(clk) then
            p_lvl := to_X01(evt_period);
            f_lvl := to_X01(evt_fault);
            if evt_mon_clear = '1' then
                evt_period_starts <= 0;
                evt_period_highs  <= 0;
                evt_fault_starts  <= 0;
                evt_fault_highs   <= 0;
                evt_period_prev   <= p_lvl;
                evt_fault_prev    <= f_lvl;
            else
                if p_lvl = '1' then
                    evt_period_highs <= evt_period_highs + 1;
                    if evt_period_prev /= '1' then
                        evt_period_starts <= evt_period_starts + 1;
                    end if;
                end if;
                if f_lvl = '1' then
                    evt_fault_highs <= evt_fault_highs + 1;
                    if evt_fault_prev /= '1' then
                        evt_fault_starts <= evt_fault_starts + 1;
                    end if;
                end if;
                evt_period_prev <= p_lvl;
                evt_fault_prev  <= f_lvl;
            end if;
        end if;
    end process;

    -- === Device under test ===
    -- PWM peripheral
    dut : component PWM
        port map (
            clk          => clk,
            resetn       => resetn,
            irq_fault    => irq_fault,
            irq_evt      => irq_evt,
            pwm_out      => pwm_out,
            ClkMem       => ClkMem,
            EnMemPeriph  => pbus.en_mem,
            WEn          => pbus.wen,
            MABPart      => pbus.addr_periph,
            wdata        => pbus.write_data,
            rdata_out    => rdata_out,
            evt_period   => evt_period,
            evt_fault    => evt_fault,
            task_flttrig => task_flttrig
        );

    -- === Test sequence ===
    -- Runs all test groups
    stim_proc : process
        variable rdw   : std_logic_vector(31 downto 0);
        variable sw    : std_logic_vector(31 downto 0);
        variable ok    : boolean;
        variable ok2   : boolean;
        variable e_a   : natural;
        variable e_b   : natural;
        variable e_c   : natural;
        variable e_d   : natural;
        variable lvl_a : std_logic;
        variable lvl_b : std_logic;
        variable lvl_c : std_logic;
        variable lvl_d : std_logic;
        variable hi    : natural;
        variable lo    : natural;

        -- Resets the peripheral with an idle bus
        procedure reset_bus is
        begin
            pbus <= PERIPH_BUS_IDLE;
            reset_pulse(resetn, PERIOD);
        end procedure;

        -- Clears status flags; the read lets the clear pulse finish
        procedure w1c(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, PWM_SLOT_SR, mask);
            bus_read (clk, pbus, rdata_out, PWM_SLOT_CR, r);
        end procedure;

        -- Waits for a period event, with a limit
        procedure wait_for_evt_period_high(
            guard : natural;
            ok    : out boolean) is
            variable g : natural := 0;
        begin
            ok := false;
            loop
                wait until clk = '1';
                if to_X01(evt_period) = '1' then
                    ok := true;
                    exit;
                end if;
                g := g + 1;
                exit when g > guard;
            end loop;
        end procedure;

        -- Writes period and duties; they take effect at the next period boundary
        procedure stage_waveform(
            per  : natural;
            dty0 : natural;
            dty1 : natural) is
        begin
            bus_write(clk, pbus, PWM_SLOT_PER,  std_logic_vector(to_unsigned(per,  32)));
            bus_write(clk, pbus, PWM_SLOT_DTY0, std_logic_vector(to_unsigned(dty0, 32)));
            bus_write(clk, pbus, PWM_SLOT_DTY1, std_logic_vector(to_unsigned(dty1, 32)));
        end procedure;

        -- Waits for the next rising edge of a channel, with a limit
        procedure sync_rising(
            ch : natural range 0 to 1;
            ok : out boolean) is
            variable e   : natural;
            variable lvl : std_logic;
            variable tries : natural := 0;
        begin
            ok := false;
            loop
                pwm_wait_transition(clk, pwm_out, ch, e, lvl, ok2);
                if not ok2 then
                    exit;
                end if;
                if lvl = '1' then
                    ok := true;
                    exit;
                end if;
                tries := tries + 1;
                exit when tries > 4;
            end loop;
        end procedure;

        -- Measures the next high and low time of a channel
        procedure measure_cycle(
            ch     : natural range 0 to 1;
            hi_len : out natural;
            lo_len : out natural;
            ok     : out boolean) is
            variable e   : natural;
            variable lvl : std_logic;
            variable ok1 : boolean;
            variable ok3 : boolean;
        begin
            sync_rising(ch, ok1);
            if not ok1 then
                hi_len := 0;
                lo_len := 0;
                ok := false;
                return;
            end if;
            pwm_wait_transition(clk, pwm_out, ch, hi_len, lvl, ok2);
            pwm_wait_transition(clk, pwm_out, ch, lo_len, lvl, ok3);
            ok := ok1 and ok2 and ok3;
        end procedure;

        -- Checks that a channel holds its level for a number of cycles
        procedure expect_constant(
            ch      : natural range 0 to 1;
            window  : natural;
            lvl_out : out std_logic;
            ok      : out boolean) is
            variable lvl0 : std_logic;
        begin
            lvl0 := to_X01(pwm_out(ch));
            ok := true;
            for i in 1 to window loop
                wait until clk = '1';
                if to_X01(pwm_out(ch)) /= lvl0 then
                    ok := false;
                end if;
            end loop;
            lvl_out := lvl0;
        end procedure;

        -- Sets both status flags, then stops the engine so that they do not set again
        procedure arm_and_freeze(
            fltie : std_logic;
            pevie : std_logic) is
            variable ok_local : boolean;
        begin
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', pevie, fltie, '1', '0', "0000"));
            pwm_wait_flag(clk, pbus, rdata_out, PWM_SR_PEVF, '1', ok_local);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', pevie, fltie, '1', '1', "0000"));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', pevie, fltie, '1', '0', "0000"));
            pwm_wait_flag(clk, pbus, rdata_out, PWM_SR_FLTF, '1', ok_local);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('0', '0', '0', pevie, fltie, '1', '0', "0000"));
            wait for 2 * PERIOD;
        end procedure;

        -- Group G0: reset values
        procedure test_reset_values is
        begin
            report "=== GROUP G0: reset defaults ===" severity note;
            bus_read(clk, pbus, rdata_out, PWM_SLOT_CR, rdw);
            sb.check_slv("G0: CR resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_PER, rdw);
            sb.check_slv("G0: PER resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_DTY0, rdw);
            sb.check_slv("G0: DTY0 resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_DTY1, rdw);
            sb.check_slv("G0: DTY1 resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_DTY2, rdw);
            sb.check_slv("G0: DTY2 (reserved) reads 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_DTY3, rdw);
            sb.check_slv("G0: DTY3 (reserved) reads 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_POL, rdw);
            sb.check_slv("G0: POL resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_DT, rdw);
            sb.check_slv("G0: DT (reserved) reads 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_slv("G0: SR resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, 9, rdw);
            sb.check_slv("G0: slot 9 reads 0", rdw, x"00000000");
            sb.check_bit("G0: pwm_out(0) = 0 (safe/low) out of reset", to_X01(pwm_out(0)), '0');
            sb.check_bit("G0: pwm_out(1) = 0 (safe/low) out of reset", to_X01(pwm_out(1)), '0');
            sb.check_bit("G0: irq_fault = 0 out of reset", to_X01(irq_fault), '0');
            sb.check_bit("G0: irq_evt = 0 out of reset", to_X01(irq_evt), '0');
        end procedure;

        -- Group G-LANE: byte lanes of the control and polarity registers, engine off
        procedure test_byte_lanes is
        begin
            report "=== GROUP G-LANE: byte lanes ===" severity note;
            bus_write_lanes(clk, pbus, PWM_SLOT_CR, "1110", x"000F1186");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_CR, rdw);
            sb.check_slv(
                "G-LANE: a lane-0 CR write moves only the enables and PEVIE",
                rdw,
                x"00000086");
            bus_write_lanes(clk, pbus, PWM_SLOT_CR, "1101", x"000F1186");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_CR, rdw);
            sb.check_slv(
                "G-LANE: a lane-1 CR write adds FLTIE and FLTEN only",
                rdw,
                x"00001186");
            bus_write_lanes(clk, pbus, PWM_SLOT_CR, "1011", x"000F1186");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_CR, rdw);
            sb.check_slv("G-LANE: a lane-2 CR write adds PSC only", rdw, x"000F1186");
            bus_write_lanes(clk, pbus, PWM_SLOT_CR, "0111", x"00000000");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_CR, rdw);
            sb.check_slv(
                "G-LANE: CR ignores lane 3, which holds no stored bit",
                rdw,
                x"000F1186");

            bus_write_lanes(clk, pbus, PWM_SLOT_POL, "1110", x"00000033");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_POL, rdw);
            sb.check_slv(
                "G-LANE: a lane-0 POL write moves POL0/POL1 and SAFE0/SAFE1",
                rdw,
                x"00000033");
            bus_write_lanes(clk, pbus, PWM_SLOT_POL, "1101", x"0000FF00");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_POL, rdw);
            sb.check_slv(
                "G-LANE: POL ignores lane 1, which holds no stored bit",
                rdw,
                x"00000033");

            -- The fault trigger is in lane 1, so a write of the other lanes must not fire it
            bus_write_lanes(clk, pbus, PWM_SLOT_CR, "0010", x"000F5186");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_slv("G-LANE: FLTTRIG needs lane 1", rdw, x"00000000");

            -- Leave the peripheral disabled
            bus_write(clk, pbus, PWM_SLOT_CR, x"00000000");
            bus_write(clk, pbus, PWM_SLOT_POL, x"00000000");
        end procedure;

        -- Group G1: basic waveform, with a reset before each setting
        procedure test_waveform is
        begin
            report "=== GROUP G1: basic PWM shape (measured) ===" severity note;

            -- No prescaling
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G1a: CH0 measured (rising/falling/rising all observed)", ok);
            sb.check_true("G1a: CH0 measured duty = DTY0*2^PSC = 4", hi = 4);
            sb.check_true("G1a: CH0 measured period = (PER+1)*2^PSC = 16", hi + lo = 16);
            measure_cycle(1, hi, lo, ok);
            sb.check_true("G1a: CH1 measured (rising/falling/rising all observed)", ok);
            sb.check_true("G1a: CH1 measured duty = DTY1*2^PSC = 8", hi = 8);
            sb.check_true("G1a: CH1 measured period = (PER+1)*2^PSC = 16", hi + lo = 16);

            -- Prescaled clock: the times double
            reset_bus;
            stage_waveform(7, 3, 5);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0001"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G1b: CH0 measured (PSC=1)", ok);
            sb.check_true("G1b: CH0 measured duty = DTY0*2^PSC = 6", hi = 6);
            sb.check_true("G1b: CH0 measured period = (PER+1)*2^PSC = 16", hi + lo = 16);
            measure_cycle(1, hi, lo, ok);
            sb.check_true("G1b: CH1 measured (PSC=1)", ok);
            sb.check_true("G1b: CH1 measured duty = DTY1*2^PSC = 10", hi = 10);
            sb.check_true("G1b: CH1 measured period = (PER+1)*2^PSC = 16", hi + lo = 16);
        end procedure;

        -- Group G2: buffered updates while the engine runs, without a glitch
        procedure test_buffered_updates is
        begin
            report "=== GROUP G2: buffered-update glitch-freedom ===" severity note;
            reset_bus;
            stage_waveform(31, 12, 16);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G2 setup: CH0 settled to the baseline shape", ok and hi = 12 and hi + lo = 32);

            -- Duty change in mid-period; nothing may come between the write and the waits
            pulse_high(clk, mon_clear);
            sync_rising(0, ok);
            sb.check_true("G2a: synced to a CH0 period boundary", ok);
            bus_write(clk, pbus, PWM_SLOT_DTY0, x"00000018");

            -- The write takes one cycle, so the measured time is one short of the old duty
            pwm_wait_transition(clk, pwm_out, 0, e_a, lvl_a, ok);
            sb.check_true("G2a: (a) interval straddling the write observed", ok);
            sb.check_bit("G2a: (a) it is a falling edge", lvl_a, '0');
            sb.check_true(
                "G2a: (a) straddling interval = OLD duty EXACTLY (write captured at " & "cnt=1, so 1+e = 12, no runt)",
                1 + e_a = 12);

            -- The old period runs to its end
            pwm_wait_transition(clk, pwm_out, 0, e_b, lvl_b, ok);
            sb.check_true("G2a: boundary-rising edge observed", ok);
            sb.check_bit("G2a: it is a rising edge", lvl_b, '1');
            sb.check_true("G2a: old period length UNCHANGED up to this boundary (low = PERIOD-OLD_DTY = 20)",
                          e_b = 20);

            -- The new duty starts at the boundary
            pwm_wait_transition(clk, pwm_out, 0, e_c, lvl_c, ok);
            sb.check_true("G2a: post-boundary falling edge observed", ok);
            sb.check_bit("G2a: it is a falling edge", lvl_c, '0');
            sb.check_true("G2a: (b) first interval reflecting NEW duty begins at the boundary (=24, not before)",
                          e_c = 24);

            -- The period itself is unchanged
            pwm_wait_transition(clk, pwm_out, 0, e_d, lvl_d, ok);
            sb.check_true("G2a: settled-period rising edge observed", ok);
            sb.check_true("G2a: settled low = PERIOD-NEW_DTY = 8 (period itself unaffected)", e_d = 8);

            -- No short pulse
            sb.check_true("G2a: glitch monitor CH0 min-high floor (no runt, expect>=11-2)",
                          mon_min_high(0) >= 11 - MON_FLOOR_SLOP);
            sb.check_true("G2a: glitch monitor CH0 min-low floor (no runt, expect>=8-2)",
                          mon_min_low(0) >= 8 - MON_FLOOR_SLOP);

            -- The update flag stays set until the boundary takes the new duty
            sync_rising(0, ok);
            sb.check_true("G2a-prime: synced to a CH0 period boundary", ok);
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, sw);
            sb.check_bit("G2a-prime: UPDF clear with no pending write", to_X01(sw(PWM_SR_UPDF)), '0');
            bus_write(clk, pbus, PWM_SLOT_DTY0, x"00000012");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, sw);
            sb.check_bit("G2a-prime: UPDF set immediately after the buffered write", to_X01(sw(PWM_SR_UPDF)), '1');
            pwm_wait_updf_clear(clk, pbus, rdata_out, ok);
            sb.check_true("G2a-prime: (c) UPDF clears once the boundary absorbs the write (bounded poll)", ok);

            -- Period change in mid-period; nothing may come between the write and the waits
            reset_bus;
            stage_waveform(31, 12, 16);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G2b setup: CH0 settled to the baseline shape", ok and hi = 12 and hi + lo = 32);

            pulse_high(clk, mon_clear);
            sync_rising(0, ok);
            sb.check_true("G2b: synced to a CH0 period boundary", ok);
            bus_write(clk, pbus, PWM_SLOT_PER, x"0000002F");

            -- The duty is unchanged
            pwm_wait_transition(clk, pwm_out, 0, e_a, lvl_a, ok);
            sb.check_true("G2b: straddling falling edge observed", ok);
            sb.check_true(
                "G2b: duty UNCHANGED by a PER-only write (write captured at cnt=1, " & "so 1+e = DTY0 = 12)",
                1 + e_a = 12);

            -- The old period runs to its end
            pwm_wait_transition(clk, pwm_out, 0, e_b, lvl_b, ok);
            sb.check_true("G2b: boundary-rising edge observed", ok);
            sb.check_true("G2b: OLD period (32) still governs this boundary (low = 32-12 = 20)", e_b = 20);

            -- The duty is still unchanged
            pwm_wait_transition(clk, pwm_out, 0, e_c, lvl_c, ok);
            sb.check_true("G2b: post-boundary falling edge observed", ok);
            sb.check_true("G2b: duty still 12 (untouched)", e_c = 12);

            -- The new period is in force
            pwm_wait_transition(clk, pwm_out, 0, e_d, lvl_d, ok);
            sb.check_true("G2b: settled-period rising edge observed", ok);
            sb.check_true("G2b: new period now governs (low = NEW_PERIOD-DTY0 = 48-12 = 36)", e_d = 36);

            -- No short pulse
            sb.check_true("G2b: glitch monitor CH0 min-high floor (no runt, expect>=11-2)",
                          mon_min_high(0) >= 11 - MON_FLOOR_SLOP);
            sb.check_true("G2b: glitch monitor CH0 min-low floor (no runt, expect>=20-2)",
                          mon_min_low(0) >= 20 - MON_FLOOR_SLOP);

            -- The update flag stays set until the boundary takes the new period
            sync_rising(0, ok);
            sb.check_true("G2b-prime: synced to a CH0 period boundary", ok);
            bus_write(clk, pbus, PWM_SLOT_PER, x"00000037");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, sw);
            sb.check_bit("G2b-prime: UPDF set immediately after the buffered PER write", to_X01(sw(PWM_SR_UPDF)), '1');
            pwm_wait_updf_clear(clk, pbus, rdata_out, ok);
            sb.check_true("G2b-prime: UPDF clears once the boundary absorbs the PER write (bounded poll)", ok);
        end procedure;

        -- Group G3: polarity; only channel 0 is inverted
        procedure test_polarity is
        begin
            report "=== GROUP G3: polarity ===" severity note;
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_POL, pwm_mk_pol('1', '0', '0', '0'));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));

            measure_cycle(0, hi, lo, ok);
            sb.check_true("G3: CH0 (POL0=1) measured", ok);
            sb.check_true("G3: CH0 physical HIGH run = PERIOD-DTY0 = 12 (inactive level, pol=1)", hi = 12);
            sb.check_true("G3: CH0 physical LOW run = DTY0 = 4 (active-tick count UNCHANGED vs G1a's hi=4)",
                          lo = 4);
            sb.check_true("G3: CH0 period unaffected by polarity", hi + lo = 16);

            measure_cycle(1, hi, lo, ok);
            sb.check_true("G3: CH1 (POL1=0, unchanged) measured", ok);
            sb.check_true("G3: CH1 duty unaffected (=DTY1=8)", hi = 8);
            sb.check_true("G3: CH1 period unaffected (=16)", hi + lo = 16);
        end procedure;

        -- Group G4: corner cases
        procedure test_corner_cases is
        begin
            report "=== GROUP G4: corner cases (D10) ===" severity note;

            -- Zero duty is always inactive, a duty above the period always active
            reset_bus;
            stage_waveform(15, 0, 20);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));

            -- Skip the first update of the engine
            wait for 20 * PERIOD;

            expect_constant(0, 40, lvl_a, ok);
            sb.check_true("G4a: CH0 (duty=0) never transitions over 40 clks (constant)", ok);
            sb.check_bit("G4a: CH0 (duty=0) constant level = pol0 = 0 (inactive)", lvl_a, '0');

            expect_constant(1, 40, lvl_b, ok);
            sb.check_true("G4a: CH1 (duty>=PER+1) never transitions over 40 clks (constant)", ok);
            sb.check_bit("G4a: CH1 (duty>=PER+1) constant level = 1 (active)", lvl_b, '1');

            -- Zero period: every tick is a boundary
            reset_bus;
            stage_waveform(0, 0, 1);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '1', '0', '0', '0', "0000"));

            expect_constant(0, 30, lvl_a, ok);
            sb.check_true("G4b: CH0 (period=0, duty=0) constant over 30 clks", ok);
            sb.check_bit("G4b: CH0 constant level = 0", lvl_a, '0');
            expect_constant(1, 30, lvl_b, ok);
            sb.check_true("G4b: CH1 (period=0, duty>=1) constant over 30 clks", ok);
            sb.check_bit("G4b: CH1 constant level = 1", lvl_b, '1');

            -- The period flag sets again at once after each clear
            pwm_wait_flag(clk, pbus, rdata_out, PWM_SR_PEVF, '1', ok);
            sb.check_true("G4b: PEVF sets (bounded wait, period=0 fires every psc_tick)", ok);
            w1c(x"00000002");
            pwm_wait_flag(clk, pbus, rdata_out, PWM_SR_PEVF, '1', ok);
            sb.check_true("G4b: PEVF re-fires almost immediately (recurring, every tick)", ok);
            w1c(x"00000002");
        end procedure;

        -- Group G5: safe levels, chosen opposite to the inactive levels
        procedure test_safe_levels is
        begin
            report "=== GROUP G5: enable/disable safe level (D11 absolute) ===" severity note;
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_POL, pwm_mk_pol('0', '1', '1', '0'));

            -- Channel 0 disabled: safe level, while channel 1 runs on
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '0', '1', '0', '0', '0', '0', "0000"));
            expect_constant(0, 30, lvl_a, ok);
            sb.check_true("G5a: CH0 (CH0EN=0) constant safe over 30 clks", ok);
            sb.check_bit("G5a: CH0 forced to SAFE0=1 (absolute, differs from derived pol0=0)", lvl_a, '1');
            measure_cycle(1, hi, lo, ok);
            sb.check_true("G5a: CH1 (CH1EN=1) unaffected, still running", ok);
            sb.check_true("G5a: CH1 physical HIGH = PERIOD-DTY1 = 8 (pol1=1 inverted)", hi = 8);
            sb.check_true("G5a: CH1 physical LOW = DTY1 = 8", lo = 8);

            -- Channel 0 enabled again
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G5b: CH0EN=1 -> CH0 resumes running (measured)", ok);
            sb.check_true("G5b: CH0 duty = DTY0 = 4 (pol0=0)", hi = 4);

            -- Engine off: both channels at their safe level
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('0', '1', '1', '0', '0', '0', '0', "0000"));
            expect_constant(0, 20, lvl_a, ok);
            sb.check_true("G5c: CH0 (PWMEN=0) constant safe", ok);
            sb.check_bit("G5c: CH0 = SAFE0 = 1", lvl_a, '1');
            expect_constant(1, 20, lvl_b, ok);
            sb.check_true("G5c: CH1 (PWMEN=0) constant safe", ok);
            sb.check_bit("G5c: CH1 = SAFE1 = 0", lvl_b, '0');

            -- New safe levels act at once, as they are not buffered
            bus_write(clk, pbus, PWM_SLOT_POL, pwm_mk_pol('0', '1', '0', '1'));
            expect_constant(0, 20, lvl_a, ok);
            sb.check_true("G5d: CH0 tracks reprogrammed SAFE0 (still PWMEN=0)", ok);
            sb.check_bit("G5d: CH0 now = SAFE0 = 0", lvl_a, '0');
            expect_constant(1, 20, lvl_b, ok);
            sb.check_true("G5d: CH1 tracks reprogrammed SAFE1", ok);
            sb.check_bit("G5d: CH1 now = SAFE1 = 1", lvl_b, '1');
        end procedure;

        -- Group G6: fault
        procedure test_fault is
        begin
            report "=== GROUP G6: fault ===" severity note;
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_POL, pwm_mk_pol('0', '0', '1', '0'));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '1', '1', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G6 setup: CH0 running baseline before fault", ok and hi = 4);

            -- Software fault: set the trigger bit, then restore the register
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '1', '1', '1', "0000"));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '1', '1', '0', "0000"));

            pwm_wait_flag(clk, pbus, rdata_out, PWM_SR_FLTF, '1', ok);
            sb.check_true("G6a: FLTF sets after FLTTRIG (FLTEN=1)", ok);
            sb.check_bit("G6a: pwm_out(0) forced to SAFE0=1 (same-cycle override, D12)", to_X01(pwm_out(0)), '1');
            sb.check_bit("G6a: pwm_out(1) forced to SAFE1=0", to_X01(pwm_out(1)), '0');
            wait for 2 * PERIOD;
            sb.check_bit("G6a: irq_fault asserted (FLTF & FLTIE)", to_X01(irq_fault), '1');

            -- After the clear the output follows the counter, which never stopped
            w1c(x"00000001");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit("G6b: FLTF cleared after W1C", to_X01(rdw(PWM_SR_FLTF)), '0');
            wait for 2 * PERIOD;
            sb.check_bit("G6b: irq_fault dropped after FLTF W1C", to_X01(irq_fault), '0');
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G6b: CH0 resumes tracking the running comparator (measured)", ok);
            sb.check_true("G6b: CH0 duty back to DTY0=4 (phase-continuous, counter never stopped)", hi = 4);

            -- With faults disabled the trigger is ignored
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '1', '0', '0', "0000"));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '1', '0', '1', "0000"));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '1', '0', '0', "0000"));
            pwm_wait_flag(clk, pbus, rdata_out, PWM_SR_FLTF, '1', ok);
            sb.check_true("G6c: FLTEN=0 -> FLTTRIG ignored (FLTF never sets, bounded wait)", not ok);
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G6c: CH0 still running normally (no safe force)", ok);
            sb.check_true("G6c: CH0 duty still DTY0=4", hi = 4);
        end procedure;

        -- Group G7: period event; the period must be long against the bus accesses
        procedure test_period_event is
        begin
            report "=== GROUP G7: period event ===" severity note;
            reset_bus;
            stage_waveform(31, 10, 16);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '1', '0', '0', '0', "0000"));
            sync_rising(0, ok);
            sb.check_true("G7 setup: synced to a CH0 boundary", ok);
            w1c(x"00000002");

            -- Synchronize again each time, because the bus accesses take time
            for i in 0 to 2 loop
                sync_rising(0, ok);
                sb.check_true("G7: re-synced to a CH0 boundary", ok);
                pwm_wait_transition(clk, pwm_out, 0, e_a, lvl_a, ok);
                sb.check_true("G7: falling edge observed", ok);
                pwm_wait_transition(clk, pwm_out, 0, e_b, lvl_b, ok);
                sb.check_true("G7: boundary rising edge observed", ok);
                sb.check_true("G7: cadence matches measured period ((PER+1)*2^PSC = 32)", e_a + e_b = 32);
                bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
                sb.check_bit("G7: PEVF set at this boundary", to_X01(rdw(PWM_SR_PEVF)), '1');
                if i = 0 then
                    wait for 2 * PERIOD;
                    sb.check_bit("G7: irq_evt asserted (PEVF & PEVIE)", to_X01(irq_evt), '1');
                end if;
                w1c(x"00000002");
            end loop;

            -- Stop the engine first, or the next period sets the flag again
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('0', '1', '1', '1', '0', '0', '0', "0000"));
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_evt dropped after the last W1C (engine frozen, no re-arm)", to_X01(irq_evt), '0');

            -- The flag sets without its interrupt enable, the interrupt does not
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            pwm_wait_flag(clk, pbus, rdata_out, PWM_SR_PEVF, '1', ok);
            sb.check_true("G7: PEVF still sets with PEVIE=0 (flag independent of IE)", ok);
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_evt suppressed by PEVIE=0", to_X01(irq_evt), '0');
            w1c(x"00000002");

            -- Clearing the flag leaves the waveform unchanged
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G7: CH0 shape unaffected by PEVF clears (measured)", ok);
            sb.check_true("G7: CH0 duty still DTY0=10", hi = 10);
            sb.check_true("G7: CH0 period still 32", hi + lo = 32);
        end procedure;

        -- Group G8: interrupt enables and flags
        procedure test_interrupts is
        begin
            report "=== GROUP G8: combined-IRQ demux/masking ===" severity note;
            reset_bus;
            stage_waveform(7, 3, 4);

            -- Both flags pending: both interrupts
            arm_and_freeze('1', '1');
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit("G8a: FLTF pending", to_X01(rdw(PWM_SR_FLTF)), '1');
            sb.check_bit("G8a: PEVF pending", to_X01(rdw(PWM_SR_PEVF)), '1');
            sb.check_bit("G8a: irq_fault high with FLTF & FLTIE", to_X01(irq_fault), '1');
            sb.check_bit("G8a: irq_evt high with PEVF & PEVIE", to_X01(irq_evt), '1');

            -- Each clear drops only its own interrupt
            w1c(x"00000001");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit("G8b: FLTF cleared, PEVF still pending", to_X01(rdw(PWM_SR_PEVF)), '1');
            sb.check_bit("G8b: irq_fault dropped", to_X01(irq_fault), '0');
            sb.check_bit("G8b: irq_evt still high (PEVF & PEVIE)", to_X01(irq_evt), '1');
            w1c(x"00000002");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_slv("G8b: SR fully clear", rdw(3 downto 0), "0000");
            sb.check_bit("G8b: irq_evt dropped once both cleared", to_X01(irq_evt), '0');

            -- Fault interrupt masked
            arm_and_freeze('0', '1');
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit("G8c: FLTF pending", to_X01(rdw(PWM_SR_FLTF)), '1');
            sb.check_bit("G8c: PEVF pending", to_X01(rdw(PWM_SR_PEVF)), '1');
            sb.check_bit("G8c: irq_fault masked (FLTIE=0) despite FLTF=1", to_X01(irq_fault), '0');
            sb.check_bit("G8c: irq_evt = PEVF & PEVIE = 1", to_X01(irq_evt), '1');
            w1c(x"00000003");

            -- Period interrupt masked
            arm_and_freeze('1', '0');
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit("G8d: FLTF pending", to_X01(rdw(PWM_SR_FLTF)), '1');
            sb.check_bit("G8d: PEVF pending", to_X01(rdw(PWM_SR_PEVF)), '1');
            sb.check_bit("G8d: irq_fault = FLTF & FLTIE = 1", to_X01(irq_fault), '1');
            sb.check_bit("G8d: irq_evt masked (PEVIE=0) despite PEVF=1", to_X01(irq_evt), '0');
            w1c(x"00000003");
        end procedure;

        -- Group G-EV: event outputs and fault task input
        procedure test_events is
        begin
            report "=== GROUP G-EV: EVFAB taps (evt_period/evt_fault/task_flttrig) ===" severity note;

            -- Period events; wait for the one that comes when the engine starts
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            wait_for_evt_period_high(PWM_POLL_GUARD, ok);
            sb.check_true("G-EV a0: evt_period pulses at PWMEN-enable (D10 degenerate first boundary, bounded wait)", ok);

            -- Two full periods
            pulse_high(clk, evt_mon_clear);
            wait_rising(clk, 32);
            wait_falling(clk);
            sb.check_true("G-EV a1: evt_period pulses exactly 2 times over 2 full periods", evt_period_starts = 2);
            sb.check_true("G-EV a2: every evt_period pulse is exactly one clk wide (highs = starts)",
                          evt_period_highs = evt_period_starts);

            -- No period event with the engine off
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('0', '1', '1', '0', '0', '0', '0', "0000"));
            pulse_high(clk, evt_mon_clear);
            wait_rising(clk, 40);
            wait_falling(clk);
            sb.check_true("G-EV a3: evt_period never pulses while PWMEN=0 (bounded 40-clk window)",
                          evt_period_starts = 0 and evt_period_highs = 0);

            -- A software fault gives one fault event
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '1', '0', "0000"));
            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '1', '1', "0000"));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '1', '0', "0000"));
            wait_rising(clk, 8);
            wait_falling(clk);
            sb.check_true("G-EV b1: evt_fault pulses exactly once for a register FLTTRIG write (FLTEN=1)",
                          evt_fault_starts = 1);
            sb.check_true("G-EV b2: that evt_fault pulse is exactly one clk wide", evt_fault_highs = 1);
            w1c(x"00000001");

            -- None with faults disabled
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            pulse_high(clk, evt_mon_clear);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '1', "0000"));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            wait_rising(clk, 8);
            wait_falling(clk);
            sb.check_true("G-EV b3: evt_fault never pulses from a register FLTTRIG write while FLTEN=0",
                          evt_fault_starts = 0 and evt_fault_highs = 0);

            -- A fault task pulse acts like a software fault
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_POL, pwm_mk_pol('0', '0', '1', '0'));
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '1', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G-EV c0: CH0 baseline running before the task pulse", ok and hi = 4);

            pulse_high(clk, evt_mon_clear);
            pulse_high(clk, task_flttrig);
            wait_rising(clk, 4);
            wait_falling(clk);
            sb.check_true("G-EV c1: evt_fault pulses exactly once for a task_flttrig pulse (FLTEN=1)",
                          evt_fault_starts = 1);
            sb.check_true("G-EV c2: that evt_fault pulse is exactly one clk wide", evt_fault_highs = 1);

            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit(
                "G-EV c3: FLTF reads 1 after the task_flttrig pulse (trips exactly like a " & "register FLTTRIG)",
                to_X01(rdw(PWM_SR_FLTF)),
                '1');
            sb.check_bit("G-EV c4: pwm_out(0) forced to SAFE0=1", to_X01(pwm_out(0)), '1');
            sb.check_bit("G-EV c5: pwm_out(1) forced to SAFE1=0", to_X01(pwm_out(1)), '0');

            -- The clear lets the output run again
            w1c(x"00000001");
            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit("G-EV c6: FLTF cleared after W1C", to_X01(rdw(PWM_SR_FLTF)), '0');
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G-EV c7: CH0 resumes tracking the running comparator after W1C (measured)",
                          ok and hi = 4);

            -- A fault task pulse does nothing with faults disabled
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G-EV d0: CH0 baseline running before the inert task pulse", ok and hi = 4);

            pulse_high(clk, evt_mon_clear);
            pulse_high(clk, task_flttrig);
            wait_rising(clk, 4);
            wait_falling(clk);
            sb.check_true("G-EV d1: evt_fault never pulses from task_flttrig while FLTEN=0",
                          evt_fault_starts = 0 and evt_fault_highs = 0);

            bus_read(clk, pbus, rdata_out, PWM_SLOT_SR, rdw);
            sb.check_bit(
                "G-EV d2: FLTF stays 0 (a task pulse with FLTEN=0 does nothing)",
                to_X01(rdw(PWM_SR_FLTF)),
                '0');
            measure_cycle(0, hi, lo, ok);
            sb.check_true("G-EV d3: CH0 output unaffected by the inert task pulse (still running, duty=4)",
                          ok and hi = 4);
        end procedure;

        -- Group G-NEG: negative control, one check that must fail
        procedure negative_control is
        begin
            report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
            reset_bus;
            stage_waveform(15, 4, 8);
            bus_write(clk, pbus, PWM_SLOT_CR, pwm_mk_cr('1', '1', '1', '0', '0', '0', '0', "0000"));
            measure_cycle(0, hi, lo, ok);
            sb.check_true("NEGATIVE CONTROL: wrong expected CH0 duty (must FAIL)", ok and hi = 4 + 1);
        end procedure;

    begin
        -- === Tests ===
        -- Reset
        reset_bus;

        test_reset_values;
        test_byte_lanes;
        test_waveform;
        test_buffered_updates;
        test_polarity;
        test_corner_cases;
        test_safe_levels;
        test_fault;
        test_period_event;
        test_interrupts;
        test_events;
        negative_control;

        -- Verdict: exactly one failure is expected
        wait for 1 us;
        sb.finish("PWM_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process stim_proc;

end architecture sim;
