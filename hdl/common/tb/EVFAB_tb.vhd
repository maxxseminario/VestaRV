-- VestaRV: EVFAB testbench
-- Checks the registers of the event fabric and one path from event to task

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.periph_tb_pkg.all;
use work.evfab_regs_pkg.all;

entity EVFAB_tb is
end entity EVFAB_tb;

architecture sim of EVFAB_tb is

    -- === Constants ===
    constant PERIOD : time    := 20 ns;
    constant N_CH   : natural := 8;
    constant N_EV   : natural := 16;
    constant N_TASK : natural := 10;

    -- Event modes, and one pulse event and one toggle event to test
    constant MODE_TGL : std_logic_vector(31 downto 0) := X"00000370";
    constant MODE_LVL : std_logic_vector(31 downto 0) := X"00002000";
    constant EV_P     : natural := 1;
    constant EV_T     : natural := 4;
    constant EV_P_BIT : std_logic_vector(31 downto 0) := (EV_P => '1', others => '0');

    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Fabric inputs and outputs
    signal irq_evfab  : std_logic;
    signal ev_in      : std_logic_vector(N_EV-1 downto 0)   := (others => '0');
    signal gpio0_evin : std_logic_vector(7 downto 0)        := (others => '0');
    signal task_busy  : std_logic_vector(N_TASK-1 downto 0) := (others => '0');
    signal task_pulse : std_logic_vector(N_TASK-1 downto 0);

    -- Task pulses last one clock, so they are collected here
    signal task_seen : std_logic_vector(N_TASK-1 downto 0) := (others => '0');
    signal clr_seen  : std_logic := '0';
    signal wide_seen : std_logic := '0';

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clock and time limit ===
    clock_gen(clk, PERIOD);
    time_limit("EVFAB_TB", 500 us);

    -- === Device under test ===
    dut : entity work.EVFAB
        generic map (
            N_CH        => N_CH,
            N_EV        => N_EV,
            N_TASK      => N_TASK,
            EV_GPIO_IDX => 15,
            EV_MODE_TGL => MODE_TGL,
            EV_MODE_LVL => MODE_LVL,
            VER         => 1
        )
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_evfab   => irq_evfab,
            ClkMem      => clk,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            ev_in       => ev_in,
            gpio0_evin  => gpio0_evin,
            task_busy   => task_busy,
            task_pulse  => task_pulse
        );

    -- === Checkers ===
    -- Records task pulses and flags any longer than one clock
    observer : process(clk)
        variable prev : std_logic_vector(N_TASK-1 downto 0) := (others => '0');
    begin
        if rising_edge(clk) then
            if (prev and task_pulse) /= (prev'range => '0') then
                wide_seen <= '1';
            end if;
            prev := task_pulse;
            if clr_seen = '1' then
                task_seen <= (others => '0');
                wide_seen <= '0';
            else
                task_seen <= task_seen or task_pulse;
            end if;
        end if;
    end process;

    -- === Test sequence ===
    -- One procedure for each test group, called in order at the end
    stim : process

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

        -- Clears the pulse record
        procedure arm_observer is
        begin
            clr_seen <= '1';
            wait_rising(clk, 2);
            clr_seen <= '0';
            wait_rising(clk);
        end procedure;

        -- Clears the channel and event flags
        procedure clear_flags is
        begin
            bus_write(clk, pbus, SLOT_FIRED,  x"000000FF");
            bus_write(clk, pbus, SLOT_EVSTAT, x"0000FFFF");
        end procedure;

        -- Sends one pulse event
        procedure send_pulse is
        begin
            arm_observer;
            pulse_high(clk, ev_in(EV_P));
            wait for 4 * PERIOD;
        end procedure;

        -- Sends one toggle event
        procedure send_toggle(level : in std_logic) is
        begin
            arm_observer;
            wait_falling(clk);
            ev_in(EV_T) <= level;
            wait for 4 * PERIOD;
        end procedure;

        -- Group 1: reset values, capability word and reserved words
        procedure test_reset_values is
        begin
            report "=== GROUP 1: reset, CAP, reserved words ===" severity note;
            check_reg("CR resets to 0", SLOT_CR, x"00000000");
            check_reg("CHEN resets to 0", SLOT_CHEN, x"00000000");
            check_reg("GPIOMASK resets to 0", SLOT_GPIOMASK, x"00000000");
            check_reg("SR resets to 0", SLOT_SR, x"00000000");
            check_reg("CAP is the VER/N_TASK/N_EV/N_CH constant", SLOT_CAP, x"010A1008");
            check_reg("CH0CFG resets to 0", SLOT_CH0CFG, x"00000000");
            bus_write(clk, pbus, 12, x"FFFFFFFF");
            check_reg("a reserved word reads 0 and ignores writes", 12, x"00000000");
            check_reg("CHTRIG is an action slot and reads 0", SLOT_CHTRIG, x"00000000");
            sb.check_bit("irq_evfab is vectorless", irq_evfab, '0');
        end procedure;

        -- Group 2: channel setup word, written whole and only with lane 0
        procedure test_channel_setup is
        begin
            report "=== GROUP 2: CH0CFG, lanes and the ENR mirror ===" severity note;
            bus_write(clk, pbus, SLOT_CH0CFG, x"00000301");
            check_reg("CH0CFG write/readback, ENR clear while the channel is off", SLOT_CH0CFG, x"00000301");
            bus_write(clk, pbus, SLOT_CHEN, x"00000001");
            check_reg("CH0CFG bit 31 mirrors CHEN(0)", SLOT_CH0CFG, x"80000301");
            bus_write_lanes(clk, pbus, SLOT_CH0CFG, "1110", x"00000502");
            check_reg("a LANE 0 write moves TASKSEL at 11:8 as well as EVSEL", SLOT_CH0CFG, x"80000502");
            bus_write_lanes(clk, pbus, SLOT_CH0CFG, "1101", x"00000000");
            check_reg("a write WITHOUT lane 0 changes nothing", SLOT_CH0CFG, x"80000502");
            bus_write(clk, pbus, SLOT_CH0CFG, x"FFFFFFFF");
            check_reg("CH0CFG drops the reserved bits", SLOT_CH0CFG, x"80000F1F");
            bus_write(clk, pbus, SLOT_CHEN, x"00000000");
        end procedure;

        -- Group 3: set and clear aliases of the channel enables
        procedure test_enable_aliases is
        begin
            report "=== GROUP 3: CHENSET / CHENCLR aliases ===" severity note;
            bus_write(clk, pbus, SLOT_CHENSET, x"0000000F");
            check_reg("CHENSET sets the bits a 1 was written to", SLOT_CHEN, x"0000000F");
            check_reg("CHENSET mirrors CHEN", SLOT_CHENSET, x"0000000F");
            bus_write(clk, pbus, SLOT_CHENSET, x"00000000");
            check_reg("a 0 written to CHENSET is a no-op", SLOT_CHEN, x"0000000F");
            bus_write(clk, pbus, SLOT_CHENCLR, x"00000005");
            check_reg("CHENCLR clears the bits a 1 was written to", SLOT_CHEN, x"0000000A");
            check_reg("CHENCLR mirrors CHEN", SLOT_CHENCLR, x"0000000A");
            bus_write_lanes(clk, pbus, SLOT_CHENSET, "1101", x"000000FF");
            check_reg("an alias write without lane 0 changes nothing", SLOT_CHEN, x"0000000A");
            bus_write(clk, pbus, SLOT_CHEN, x"00000000");
        end procedure;

        -- Group 4: one channel on a pulse event, one on a toggle event
        procedure test_events is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 4: mode select through the crossbar ===" severity note;
            bus_write(clk, pbus, SLOT_CH0CFG,     x"00000300" or std_logic_vector(to_unsigned(EV_P, 32)));
            bus_write(clk, pbus, SLOT_CH0CFG + 1, x"00000500" or std_logic_vector(to_unsigned(EV_T, 32)));
            bus_write(clk, pbus, SLOT_CHEN, x"00000003");
            bus_write(clk, pbus, SLOT_CR,   x"00000001");

            -- A pulse event passes straight through
            send_pulse;
            sb.check_bit("P-mode event fires its task", task_seen(3), '1');
            sb.check_bit("and no other task", task_seen(5), '0');
            sb.check_bit("task_pulse is one clk wide", wide_seen, '0');
            check_reg("FIRED records the channel", SLOT_FIRED, x"00000001");
            check_reg("EVSTAT records the event line", SLOT_EVSTAT, EV_P_BIT);
            bus_read(clk, pbus, rdata_out, SLOT_SR, rdw);
            sb.check_bit("SR.FIREDIF is the OR of FIRED", rdw(EVFFIREDIF_LSB), '1');

            -- Clear the flags and allow time for the clear
            clear_flags;
            wait for 6 * PERIOD;
            check_reg("a written 1 retires FIRED", SLOT_FIRED, x"00000000");
            check_reg("a written 1 retires EVSTAT", SLOT_EVSTAT, x"00000000");
            check_reg("SR follows them down", SLOT_SR, x"00000000");

            -- A toggle event fires on every change
            send_toggle('1');
            sb.check_bit("T-mode event fires on the rising flip", task_seen(5), '1');
            send_toggle('0');
            sb.check_bit("T-mode event fires again on the falling flip", task_seen(5), '1');

            -- The global enable stops tasks, but events are still recorded
            clear_flags;
            bus_write(clk, pbus, SLOT_CR, x"00000000");
            wait for 6 * PERIOD;
            send_pulse;
            sb.check_bit("CR.EN = 0 stops the task", task_seen(3), '0');
            check_reg("and stops FIRED", SLOT_FIRED, x"00000000");
            check_reg("but EVSTAT still records, being upstream of the gate", SLOT_EVSTAT, EV_P_BIT);
        end procedure;

        -- Group 5: software triggers, which act on a write and store nothing
        procedure test_software_triggers is
        begin
            report "=== GROUP 5: CHTRIG / EVTRIG injection ===" severity note;
            bus_write(clk, pbus, SLOT_CR, x"00000001");
            clear_flags;
            wait for 6 * PERIOD;

            -- Trigger channel 0
            arm_observer;
            bus_write(clk, pbus, SLOT_CHTRIG, x"00000001");
            wait for 6 * PERIOD;
            sb.check_bit("CHTRIG injects a firing on channel 0's task", task_seen(3), '1');
            sb.check_bit("and on no other task", task_seen(5), '0');
            check_reg("an injected firing is recorded in FIRED", SLOT_FIRED, x"00000001");
            check_reg("and no event line is claimed to have occurred", SLOT_EVSTAT, x"00000000");
            check_reg("CHTRIG still reads 0 with no storage behind it", SLOT_CHTRIG, x"00000000");

            -- Trigger one event
            bus_write(clk, pbus, SLOT_FIRED, x"000000FF");
            wait for 6 * PERIOD;
            arm_observer;
            bus_write(clk, pbus, SLOT_EVTRIG, EV_P_BIT);
            wait for 6 * PERIOD;
            sb.check_bit("EVTRIG injects the event into the crossbar", task_seen(3), '1');
            check_reg("and EVSTAT records it as a real occurrence", SLOT_EVSTAT, EV_P_BIT);
            check_reg("EVTRIG still reads 0 with no storage behind it", SLOT_EVTRIG, x"00000000");
        end procedure;

        -- Group 6: overrun, from a busy task and from two channels on one task
        procedure test_overrun is
        begin
            report "=== GROUP 6: overrun ===" severity note;
            clear_flags;
            wait for 6 * PERIOD;
            check_reg("no overrun so far", SLOT_OVR, x"00000000");

            -- The task of channel 0 is busy
            task_busy(3) <= '1';
            send_pulse;
            task_busy(3) <= '0';
            sb.check_bit("a busy task is still fired", task_seen(3), '1');
            check_reg("OVR records the channel of a busy task", SLOT_OVR, x"00000001");
            check_reg("SR shows the overrun beside the firing", SLOT_SR, x"00000003");
            bus_write(clk, pbus, SLOT_OVR, x"000000FE");
            wait for 6 * PERIOD;
            check_reg("a written 0 keeps OVR", SLOT_OVR, x"00000001");
            bus_write(clk, pbus, SLOT_OVR, x"00000001");
            wait for 6 * PERIOD;
            check_reg("a written 1 retires OVR", SLOT_OVR, x"00000000");
            check_reg("SR follows it down", SLOT_SR, x"00000001");
            send_pulse;
            check_reg("a free task gives no overrun", SLOT_OVR, x"00000000");

            -- Channels 0 and 1 fire the same task at once
            bus_write(clk, pbus, SLOT_CH0CFG + 1, x"00000300" or std_logic_vector(to_unsigned(EV_P, 32)));
            send_pulse;
            check_reg("OVR records both channels that met on one task", SLOT_OVR, x"00000003");
            bus_write(clk, pbus, SLOT_OVR, x"00000002");
            wait for 6 * PERIOD;
            check_reg("each channel is retired on its own", SLOT_OVR, x"00000001");
        end procedure;

    begin
        reset_pulse(resetn, PERIOD, 4, 4);
        test_reset_values;
        test_channel_setup;
        test_enable_aliases;
        test_events;
        test_software_triggers;
        test_overrun;

        wait for 4 * PERIOD;
        sb.finish("EVFAB_TB");
        wait;
    end process stim;

end architecture sim;
