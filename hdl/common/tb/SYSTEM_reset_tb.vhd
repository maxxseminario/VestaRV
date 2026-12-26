-- VestaRV: system reset testbench
-- Resets SYSTEM by the pad, a watchdog timeout and a register write, with every MCLK divider
-- The reset must assert at once, and release on a rising edge one full cycle before any flop leaves it

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity SYSTEM_reset_tb is
    generic (
        SEED : positive := 1
    );
end entity SYSTEM_reset_tb;

architecture sim of SYSTEM_reset_tb is

    -- === Constants and signals ===
    -- HFXT period, which is the MCLK period during and after a reset
    constant PERIOD : time := 40 ns;

    -- Clocks; HFXT can stop
    signal clk_hfxt : std_logic := '0';
    signal clk_lfxt : std_logic := '0';
    signal clk_on   : boolean := true;
    signal mclk     : std_logic;

    -- Resets
    signal resetn_por : std_logic := '0';
    signal resetn     : std_logic;

    -- Register bus, clocked by MCLK as in the chip
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- What the monitors saw: resets and releases, times, MCLK edges during the reset
    signal falls     : natural := 0;
    signal releases  : natural := 0;
    signal t_edge    : time := 0 ns;
    signal t_release : time := 0 ns;
    signal on_edge   : boolean := false;
    signal low_edges : natural := 0;

    -- Time from the release to the first edge that a flop on MCLK takes
    signal first_cycle : time := 0 ns;
    signal started     : boolean := false;

    -- Shortest MCLK phase since the release
    signal min_phase : time := 1 ms;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and time limit ===
    -- HFXT, which stops low
    hfxt_proc: process
    begin
        if not clk_on then
            wait until clk_on;
        end if;
        wait for PERIOD / 2;
        clk_hfxt <= '1';
        wait for PERIOD / 2;
        clk_hfxt <= '0';
    end process;

    clock_gen(clk_lfxt, 900 ns);
    time_limit("SYSTEM_RESET_TB", 20 ms);

    -- === Device under test ===
    -- SYSTEM peripheral
    dut: entity work.SYSTEM
        port map (
            clk_lfxt_in  => clk_lfxt,
            clk_hfxt_in  => clk_hfxt,
            clk_dco0_in  => '0',
            clk_dco1_in  => '0',
            resetn_in    => '1',
            resetn_por   => resetn_por,
            resetn_sys   => resetn,
            irq_sys_wdt  => open,
            clk_mem      => mclk,
            en_mem       => pbus.en_mem,
            wen          => pbus.wen,
            addr_periph  => pbus.addr_periph,
            write_data   => pbus.write_data,
            read_data    => read_data,
            mclk_out     => mclk,
            smclk_out    => open,
            clk_lfxt_out => open,
            clk_hfxt_out => open,
            en_dco0_out  => open,
            DCO0_BIAS    => open,
            en_dco1_out  => open,
            DCO1_BIAS    => open,
            PGEN_mem     => open
        );

    -- === Monitors ===
    -- Counts the resets and checks each release against MCLK
    release_proc: process (resetn, mclk)
    begin
        if rising_edge(mclk) then
            t_edge <= now;
            if resetn = '0' then
                low_edges <= low_edges + 1;
            end if;
        end if;
        if falling_edge(resetn) then
            falls     <= falls + 1;
            low_edges <= 0;
        end if;
        if rising_edge(resetn) then
            releases  <= releases + 1;
            t_release <= now;
            on_edge   <= mclk = '1' and (t_edge = now or mclk'event);
        end if;
    end process;

    -- A flop on MCLK with the system reset
    flop_proc: process (resetn, mclk)
    begin
        if resetn = '0' then
            started <= false;
        elsif rising_edge(mclk) then
            if not started then
                first_cycle <= now - t_release;
            end if;
            started <= true;
        end if;
    end process;

    -- Shortest phase of MCLK outside reset
    phase_proc: process (resetn, mclk)
        variable last : time := 0 ns;
    begin
        if resetn /= '1' then
            min_phase <= 1 ms;
        elsif mclk'event and now - last < min_phase then
            min_phase <= now - last;
        end if;
        if mclk'event then
            last := now;
        end if;
    end process;

    -- === Test sequence ===
    -- Every kind of reset with every divider
    stim_proc: process
        variable rand : random_gen;
        variable f0   : integer;
        variable r0   : natural;

        -- Notes the counts before a reset
        procedure mark is
        begin
            f0 := falls;
            r0 := releases;
        end procedure;

        -- Reads a register and checks its low bits
        procedure check_reg(
            tag  : string;
            slot : natural;
            exp  : std_logic_vector) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(mclk, pbus, read_data, slot, got);
            sb.check_slv(tag, got(exp'length - 1 downto 0), exp);
        end procedure;

        -- Checks one reset after its release
        procedure check_release(
            tag : string;
            wdt : std_logic) is
        begin
            if releases = r0 then
                wait until releases /= r0 for 20 * PERIOD;
            end if;
            wait for 4 * PERIOD + 1 ns;
            sb.check_true(tag & ": one reset and one release", falls = f0 + 1 and releases = r0 + 1);
            sb.check_true(tag & ": released on a rising edge of MCLK", on_edge);
            sb.check_true(tag & ": MCLK runs for two edges in reset", low_edges >= 2);
            sb.check_true(tag & ": first cycle is " & time'image(first_cycle), first_cycle = PERIOD);
            sb.check_true(tag & ": no short MCLK phase, shortest " & time'image(min_phase), min_phase = PERIOD / 2);

            -- The registers are at their reset values and the bus works
            check_reg(tag & ": divider cleared", RegSlotSYS_CLK_DIV_CR, "000000");
            check_reg(tag & ": watchdog off", RegSlotSYS_WDT_CR, x"00");
            check_reg(tag & ": watchdog reset flag", RegSlotSYS_WDT_SR, (0 downto 0 => wdt));
            bus_write(mclk, pbus, RegSlotSYS_WDT_SR, x"00000001");
            bus_write(mclk, pbus, RegSlotSYS_BLOCK_PWR, x"00000005");
            check_reg(tag & ": register write", RegSlotSYS_BLOCK_PWR, "0000101");
        end procedure;

        -- Sets both dividers and waits for the change
        procedure set_divider(div : natural) is
        begin
            bus_write(mclk, pbus, RegSlotSYS_CLK_DIV_CR, std_logic_vector(to_unsigned(9 * div, 32)));
            wait for 8 * PERIOD * 2 ** div;
        end procedure;

        -- Writes the watchdog control register
        procedure write_wdt_cr(data : std_logic_vector(31 downto 0)) is
        begin
            bus_write(mclk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
            bus_write(mclk, pbus, RegSlotSYS_WDT_CR, data);
        end procedure;

        -- First reset, released at a random phase
        procedure test_power_on is
        begin
            wait for 10 * PERIOD + rand.int(1, 40000) * 1 ps;
            sb.check_bit("power on: held", resetn, '0');
            mark;
            f0         := falls - 1;  -- the reset is on already
            resetn_por <= '1';
            check_release("power on", '0');
        end procedure;

        -- Pad reset at a random time, during a write
        procedure test_pad(div : natural) is
            constant TAG : string := "pad reset, divider " & integer'image(div);
        begin
            set_divider(div);
            mark;
            wait until falling_edge(mclk);
            pbus <= ('0', "0000", std_logic_vector(to_unsigned(RegSlotSYS_CLK_DIV_CR, 6)), x"0000003F");
            wait for rand.int(1, 40000 * 2 ** div) * 1 ps;
            resetn_por <= '0';
            wait for 1 ps;
            sb.check_bit(TAG & ": asserts at once", resetn, '0');
            pbus <= PERIPH_BUS_IDLE;
            wait for 3 * PERIOD + rand.int(1, 40000) * 1 ps;
            sb.check_bit(TAG & ": held", resetn, '0');
            resetn_por <= '1';
            wait for PERIOD;
            sb.check_bit(TAG & ": still held one cycle after the pad", resetn, '0');
            check_release(TAG, '0');
        end procedure;

        -- Watchdog timeout that no hart takes, with accesses on the bus
        procedure test_watchdog(div : natural) is
            constant TAG : string := "watchdog reset, divider " & integer'image(div);
        begin
            set_divider(div);
            mark;
            write_wdt_cr(x"00000094");
            for i in 1 to 200 loop
                exit when falls /= f0;
                bus_write(mclk, pbus, RegSlotSYS_CRC_DATA, x"00000055");
            end loop;
            check_release(TAG, '1');
        end procedure;

        -- Reset by the control register, which clears its own request
        procedure test_register(div : natural) is
            constant TAG : string := "register reset, divider " & integer'image(div);
        begin
            set_divider(div);
            mark;
            write_wdt_cr(std_logic_vector(to_unsigned(2 ** SYSWDTHWRST_LSB, 32)));
            check_release(TAG, '0');
        end procedure;

        -- Pad reset while HFXT stands still
        procedure test_stopped_clock is
        begin
            mark;
            clk_on <= false;
            wait for 4 * PERIOD;
            resetn_por <= '0';
            wait for 1 ps;
            sb.check_bit("stopped clock: asserts at once", resetn, '0');
            wait for 5 * PERIOD;
            resetn_por <= '1';
            wait for 20 * PERIOD;
            sb.check_bit("stopped clock: held until the clock runs", resetn, '0');
            clk_on <= true;
            check_release("stopped clock", '0');
        end procedure;

    begin
        rand.seed(SEED, 7);
        test_power_on;
        for div in 0 to 7 loop
            for i in 1 to 4 loop
                test_pad(div);
            end loop;
            test_watchdog(div);
            test_register(div);
        end loop;
        test_stopped_clock;

        -- Verdict
        sb.finish("SYSTEM_RESET_TB");
        wait;
    end process;

end architecture sim;
