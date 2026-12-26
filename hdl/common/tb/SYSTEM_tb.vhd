-- VestaRV: SYSTEM testbench
-- Checks the registers, CRC16 engine, watchdog, resets and clock outputs of the SYSTEM peripheral

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity SYSTEM_tb is
end entity SYSTEM_tb;

architecture sim of SYSTEM_tb is

    -- === Constants and signals ===
    -- Reference clock period
    constant PERIOD : time := 100 ns;

    -- Reference and oscillator clocks
    signal clk          : std_logic := '0';
    signal clk_lfxt_in  : std_logic := '0';
    signal clk_dco0_in  : std_logic := '0';
    signal clk_dco1_in  : std_logic := '0';

    -- Resets
    signal resetn_in    : std_logic := '1';
    signal resetn_por   : std_logic := '0';
    signal resetn_sys   : std_logic;

    -- Watchdog interrupt, and the input that says a hart takes it
    signal irq_sys_wdt      : std_logic;
    signal wdt_irq_routed   : std_logic := '0';

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal clk_mem   : std_logic := '0';
    signal read_data : std_logic_vector(31 downto 0);

    -- Clock outputs
    signal mclk_out     : std_logic;
    signal smclk_out    : std_logic;
    signal clk_lfxt_out : std_logic;
    signal clk_hfxt_out : std_logic;

    -- DCO and power outputs
    signal en_dco0_out : std_logic;
    signal en_dco1_out : std_logic;
    signal DCO0_BIAS   : std_logic_vector(11 downto 0);
    signal DCO1_BIAS   : std_logic_vector(11 downto 0);
    signal PGEN_mem    : std_logic_vector(6 downto 0);

    -- Edge counters for the clock outputs
    signal cnt_mclk  : natural := 0;
    signal cnt_smclk : natural := 0;
    signal cnt_hfxt  : natural := 0;
    signal cnt_lfxt  : natural := 0;
    signal cnt_ref   : natural := 0;

    -- Counts the system resets, so that a short one is not missed
    signal cnt_sys_reset : natural := 0;

    -- Pass and fail counts
    shared variable sb : scoreboard;

    -- CRC16 reference values, computed outside the bench to check crc16_byte as well
    constant CRC_B1_FROM_FFFF     : std_logic_vector(15 downto 0) := x"9985";
    constant CRC_77_FROM_FF00     : std_logic_vector(15 downto 0) := x"E3C9";
    constant CRC_123456_FROM_FFFF : std_logic_vector(15 downto 0) := x"BD38";

    -- Width and count of the watchdog clear pulses, whose width matters to the watchdog clock
    signal clr_mon_arm : std_logic := '0';
    signal clr_if      : std_logic;
    signal clr_wdt     : std_logic;
    signal clr_if_w    : time    := 0 ns;
    signal clr_wdt_w   : time    := 0 ns;
    signal clr_if_n    : natural := 0;
    signal clr_wdt_n   : natural := 0;

    -- === Monitor procedures ===
    -- Counts the rising edges of a clock
    procedure count_rising(
        signal clk_in : in    std_logic;
        signal count  : inout natural) is
    begin
        if rising_edge(clk_in) then
            count <= count + 1;
        end if;
    end procedure;

    -- Measures and counts the high pulses of a signal while armed
    procedure measure_pulse(
        signal level : in    std_logic;
        signal arm   : in    std_logic;
        signal width : out   time;
        signal count : inout natural) is
        variable t0 : time := 0 ns;
    begin
        loop
            wait on level;
            if to_X01(level) = '1' then
                t0 := now;
            elsif t0 > 0 ns then
                if arm = '1' then
                    width <= now - t0;
                    count <= count + 1;
                end if;
                t0 := 0 ns;
            end if;
        end loop;
    end procedure;

begin

    -- === Monitors ===
    -- Clear levels inside the block
    clr_if  <= << signal dut.clr_wdt_if : std_logic >>;
    clr_wdt <= << signal dut.clr_wdt : std_logic >>;

    -- Width and count of both clear pulses
    measure_pulse(clr_if, clr_mon_arm, clr_if_w, clr_if_n);
    measure_pulse(clr_wdt, clr_mon_arm, clr_wdt_w, clr_wdt_n);

    -- === Clocks and time limit ===
    -- Reference clock and oscillators, which must run during reset
    clock_gen(clk, PERIOD);
    clock_gen(clk_lfxt_in, 320 ns);
    clock_gen(clk_dco0_in, 140 ns);
    clock_gen(clk_dco1_in, 180 ns);
    time_limit("SYSTEM_TB", 1 ms);

    -- Bus clock, free-running as in the chip because the clear pulses are generated on it
    clk_mem <= clk;

    -- Edge counters
    count_rising(mclk_out, cnt_mclk);
    count_rising(smclk_out, cnt_smclk);
    count_rising(clk_hfxt_out, cnt_hfxt);
    count_rising(clk_lfxt_out, cnt_lfxt);
    count_rising(clk, cnt_ref);

    -- Counts the system resets
    reset_count_proc : process(resetn_sys)
    begin
        if falling_edge(resetn_sys) then
            cnt_sys_reset <= cnt_sys_reset + 1;
        end if;
    end process;

    -- === Device under test ===
    -- SYSTEM peripheral
    dut : entity work.SYSTEM
        port map (
            clk_lfxt_in    => clk_lfxt_in,
            clk_hfxt_in    => clk,
            clk_dco0_in    => clk_dco0_in,
            clk_dco1_in    => clk_dco1_in,
            resetn_in      => resetn_in,
            resetn_por     => resetn_por,
            resetn_sys     => resetn_sys,
            irq_sys_wdt    => irq_sys_wdt,
            wdt_irq_routed => wdt_irq_routed,
            clk_mem        => clk_mem,
            en_mem         => pbus.en_mem,
            wen            => pbus.wen,
            addr_periph    => pbus.addr_periph,
            write_data     => pbus.write_data,
            read_data      => read_data,
            mclk_out       => mclk_out,
            smclk_out      => smclk_out,
            clk_lfxt_out   => clk_lfxt_out,
            clk_hfxt_out   => clk_hfxt_out,
            en_dco0_out    => en_dco0_out,
            DCO0_BIAS      => DCO0_BIAS,
            en_dco1_out    => en_dco1_out,
            DCO1_BIAS      => DCO1_BIAS,
            PGEN_mem       => PGEN_mem
        );

    -- === Test sequence ===
    -- Runs all test groups
    stim_proc : process

        -- Reads a register and checks its low bits, as many as are expected
        procedure check_reg(
            tag  : string;
            slot : natural;
            exp  : std_logic_vector) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, read_data, slot, got);
            sb.check_slv(tag, got(exp'length - 1 downto 0), exp);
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
            sb.check_bit(tag, got(bit_idx), exp);
        end procedure;

        -- Folds one byte into the CRC
        procedure crc_byte(data : std_logic_vector(7 downto 0)) is
        begin
            bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000" & data);
        end procedure;

        -- Unlocks the watchdog and writes its control register
        procedure write_wdt_cr(data : std_logic_vector(31 downto 0)) is
        begin
            bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
            bus_write(clk, pbus, RegSlotSYS_WDT_CR, data);
        end procedure;

        -- Writes two registers in two consecutive clocks
        procedure write_pair(
            slot_a : natural;
            data_a : std_logic_vector(31 downto 0);
            slot_b : natural;
            data_b : std_logic_vector(31 downto 0)) is
        begin
            wait until clk = '0';
            pbus <= ('0', "0000", std_logic_vector(to_unsigned(slot_a, 6)), data_a);
            wait until clk = '0';
            pbus <= ('0', "0000", std_logic_vector(to_unsigned(slot_b, 6)), data_b);
            wait until clk = '0';
            pbus <= PERIPH_BUS_IDLE;
        end procedure;

        -- Reads the watchdog counter
        procedure read_wdt_count(count : out natural) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, got);
            count := to_integer(unsigned(got(23 downto 0)));
        end procedure;

        -- Checks that a watchdog timeout resets the chip
        procedure check_wdt_reset(
            tag  : string;
            ctrl : std_logic_vector(31 downto 0)) is
            variable resets : natural;
        begin
            resets := cnt_sys_reset;
            write_wdt_cr(ctrl);
            wait for 120 * PERIOD;
            sb.check_true(tag, cnt_sys_reset > resets);
            check_reg_bit("... and sets WDTRF (SR bit0)", RegSlotSYS_WDT_SR, 0, '1');
            check_reg("... and the reset returns WDT_CR to its default", RegSlotSYS_WDT_CR, x"00");
        end procedure;

        -- Opens the pulse monitors for one single-cycle write
        procedure measure_clear(
            slot : natural;
            data : std_logic_vector(31 downto 0)) is
        begin
            clr_mon_arm <= '1';
            bus_write(clk, pbus, slot, data);
            wait for 6 * PERIOD;
            clr_mon_arm <= '0';
        end procedure;

        -- Checks for exactly one clear pulse, at least two bus clocks wide
        procedure check_clear_pulse(
            name   : string;
            pulses : natural;
            width  : time) is
        begin
            sb.check_true(
                "GROUP5d: the " & name & " monitor is not vacuous, " & integer'image(pulses) & " high phase(s)",
                pulses = 1);
            sb.check_true("GROUP5d: " & name & " is at least two clk_mem periods wide, measured "
                          & integer'image(width / 1 ns) & " ns against "
                          & integer'image((2 * PERIOD) / 1 ns) & " ns",
                          width >= 2 * PERIOD);
        end procedure;

        -- Group 1: reset values
        procedure test_reset_values is
        begin
            report "=== GROUP 1: reset & defaults ===" severity note;
            sb.check_bit("resetn_sys deasserted after reset", resetn_sys, '1');

            check_reg("SYS_CLK_CR resets to 0", RegSlotSYS_CLK_CR, (8 downto 0 => '0'));
            check_reg("SYS_CLK_DIV_CR resets to 0", RegSlotSYS_CLK_DIV_CR, (5 downto 0 => '0'));
            check_reg("SYS_BLOCK_PWR resets to 0", RegSlotSYS_BLOCK_PWR, "0000000");
            check_reg("SYS_WDT_CR resets to 0", RegSlotSYS_WDT_CR, x"00");
            check_reg("SYS_WDT_SR resets to 0", RegSlotSYS_WDT_SR, "00");
            check_reg("SYS_WDT_VAL resets to 0 (wdt off)", RegSlotSYS_WDT_VAL, (23 downto 0 => '0'));
            check_reg("SYS DCO0_BIAS reg = default 0x800", RegSlotDCO0_BIAS, x"800");
            check_reg("SYS DCO1_BIAS reg = default 0x800", RegSlotDCO1_BIAS, x"800");

            -- Outputs that follow the register reset values
            sb.check_slv("DCO0_BIAS pad = default 0x800", DCO0_BIAS, x"800");
            sb.check_slv("DCO1_BIAS pad = default 0x800", DCO1_BIAS, x"800");
            sb.check_slv("PGEN_mem = 0 at reset (all on)", PGEN_mem, "0000000");
            sb.check_bit("irq_sys_wdt low at reset (wdt_ie=0)", irq_sys_wdt, '0');
        end procedure;

        -- Group 2: register access and pad routing
        procedure test_registers is
        begin
            report "=== GROUP 2: register R/W ===" severity note;

            -- CLK_CR, with the mclk source unchanged so that the clock survives
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"000001FC");
            check_reg("SYS_CLK_CR 9-bit readback", RegSlotSYS_CLK_CR, '1' & x"FC");
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");

            -- CLK_DIV_CR
            bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"0000002A");
            check_reg("SYS_CLK_DIV_CR 6-bit readback", RegSlotSYS_CLK_DIV_CR, "101010");
            bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000000");

            -- BLOCK_PWR drives the memory power gates
            bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000005");
            check_reg("SYS_BLOCK_PWR readback", RegSlotSYS_BLOCK_PWR, "0000101");
            sb.check_slv("PGEN_mem tracks BLOCK_PWR", PGEN_mem, "0000101");
            bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000078");
            check_reg("SYS_BLOCK_PWR shbank readback", RegSlotSYS_BLOCK_PWR, "1111000");
            sb.check_slv("PGEN_mem tracks shbank off bits", PGEN_mem, "1111000");
            bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000000");
            sb.check_slv("PGEN_mem back to 0", PGEN_mem, "0000000");

            -- DCO bias registers and enables
            bus_write(clk, pbus, RegSlotDCO0_BIAS, x"00000ABC");
            check_reg("DCO0_BIAS 12-bit readback", RegSlotDCO0_BIAS, x"ABC");
            sb.check_slv("DCO0_BIAS pad tracks reg", DCO0_BIAS, x"ABC");
            bus_write(clk, pbus, RegSlotDCO1_BIAS, x"00000DEF");
            check_reg("DCO1_BIAS 12-bit readback", RegSlotDCO1_BIAS, x"DEF");
            sb.check_slv("DCO1_BIAS pad tracks reg", DCO1_BIAS, x"DEF");

            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000180");
            sb.check_bit("en_dco0_out set when dco0_on", en_dco0_out, '1');
            sb.check_bit("en_dco1_out set when dco1_on", en_dco1_out, '1');
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");
            sb.check_bit("en_dco0_out clears", en_dco0_out, '0');
            sb.check_bit("en_dco1_out clears", en_dco1_out, '0');
        end procedure;

        -- Group 2b: byte lanes and implemented bits
        procedure test_byte_lanes is
        begin
            report "=== GROUP 2b: byte lanes and implemented bits ===" severity note;
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");
            bus_write_lanes(clk, pbus, RegSlotSYS_CLK_CR, "1110", x"000001FF");
            check_reg("CLK_CR lane 0 alone moves bits 7:0", RegSlotSYS_CLK_CR, '0' & x"FF");
            bus_write_lanes(clk, pbus, RegSlotSYS_CLK_CR, "1101", x"000001FF");
            check_reg("CLK_CR lane 1 alone moves bit 8", RegSlotSYS_CLK_CR, '1' & x"FF");
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"FFFFFFFF");
            check_reg("CLK_CR drops the write above bit 8", RegSlotSYS_CLK_CR, x"000001FF");
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");

            bus_write(clk, pbus, RegSlotDCO0_BIAS, x"00000000");
            bus_write_lanes(clk, pbus, RegSlotDCO0_BIAS, "1110", x"00000FFF");
            check_reg("DCO0_BIAS lane 0 alone moves bits 7:0", RegSlotDCO0_BIAS, x"0FF");
            sb.check_slv("DCO0_BIAS pad follows the lane write", DCO0_BIAS, x"0FF");
            bus_write_lanes(clk, pbus, RegSlotDCO0_BIAS, "1101", x"00000FFF");
            check_reg("DCO0_BIAS lane 1 alone moves bits 11:8", RegSlotDCO0_BIAS, x"FFF");
            bus_write(clk, pbus, RegSlotDCO0_BIAS, x"FFFFFFFF");
            check_reg("DCO0_BIAS drops the write above bit 11", RegSlotDCO0_BIAS, x"00000FFF");
            bus_write(clk, pbus, RegSlotDCO0_BIAS, (31 downto 12 => '0') & DCO0_BIAS_DEFAULT);
            bus_write(clk, pbus, RegSlotDCO1_BIAS, (31 downto 12 => '0') & DCO1_BIAS_DEFAULT);
        end procedure;

        -- Group 3: reserved slots read zero and ignore writes
        procedure test_reserved_slots is
        begin
            report "=== GROUP 3: retired IRQ register slots ===" severity note;
            bus_write(clk, pbus, 5, x"FFFFFFFF");
            check_reg("retired slot 5 reads 0 and ignores writes", 5, x"00000000");
            bus_write(clk, pbus, 11, x"FFFFFFFF");
            check_reg("retired slot 11 reads 0 and ignores writes", 11, x"00000000");
        end procedure;

        -- Group 4: CRC16 engine, where a write to CRC_STATE sets the seed
        procedure test_crc is
            variable rdw : std_logic_vector(31 downto 0);
            variable crc : std_logic_vector(15 downto 0);
        begin
            report "=== GROUP 4: CRC16 ===" severity note;

            -- The default seed, checked first because no seed has been written yet
            crc_byte(x"B1");
            check_reg(
                "no seed write since reset: the chain starts from 0xFFFF",
                RegSlotSYS_CRC_STATE,
                CRC_B1_FROM_FFFF);

            -- A different seed is used
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FF00");
            crc_byte(x"77");
            bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
            sb.check_slv("a 0xFF00 seed is what the next byte folds against", rdw(15 downto 0), CRC_77_FROM_FF00);
            sb.check_true("... and not the 0xFFFF chain the old RTL forced",
                          rdw(15 downto 0) /= crc16_byte(x"77", x"FFFF"));

            -- A lane write changes one byte of the seed
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00000000");
            bus_write_lanes(clk, pbus, RegSlotSYS_CRC_STATE, "1101", x"0000AA00");
            crc_byte(x"77");
            check_reg(
                "a lane-1 seed write loads the high byte and seeds with it",
                RegSlotSYS_CRC_STATE,
                crc16_byte(x"77", x"AA00"));

            -- Three bytes from the default seed
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");
            crc := x"FFFF";
            crc_byte(x"12");
            crc := crc16_byte(x"12", crc);
            crc_byte(x"34");
            crc := crc16_byte(x"34", crc);
            crc_byte(x"56");
            crc := crc16_byte(x"56", crc);
            bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
            sb.check_slv("CRC16 over {12,34,56} matches model", rdw(15 downto 0), crc);
            sb.check_slv("CRC16 over {12,34,56} matches the Python reference", rdw(15 downto 0), CRC_123456_FROM_FFFF);

            -- The same message in two parts, with the state saved and reloaded between them
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");
            crc_byte(x"12");
            crc_byte(x"34");
            bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
            crc := rdw(15 downto 0);
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");
            crc_byte(x"EE");
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, (31 downto 16 => '0') & crc);
            crc_byte(x"56");
            check_reg(
                "a partial state reloaded mid-message resumes the chain",
                RegSlotSYS_CRC_STATE,
                CRC_123456_FROM_FFFF);

            -- A second seed in the middle of a message restarts the chain
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00001D0F");
            crc_byte(x"A5");
            crc_byte(x"5A");
            bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
            crc := rdw(15 downto 0);
            sb.check_true("a mid-stream chain is not already the restarted value", crc /= crc16_byte(x"A5", x"3C5A"));
            bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00003C5A");
            crc_byte(x"A5");
            bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
            sb.check_slv(
                "a second seed write restarts the chain from the new seed",
                rdw(15 downto 0),
                crc16_byte(x"A5", x"3C5A"));
            sb.check_true("... and carries nothing over from the bytes before it",
                          rdw(15 downto 0) /= crc16_byte(x"A5", crc));
        end procedure;

        -- Group 5: watchdog timer
        procedure test_watchdog is
            variable before : natural;
            variable count  : natural;
        begin
            report "=== GROUP 5: watchdog ===" severity note;

            -- A write to WDT_CR is ignored while locked
            bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
            check_reg("WDT_CR write blocked while locked", RegSlotSYS_WDT_CR, x"00");

            -- A password write must be a full word with the right value
            bus_write_lanes(clk, pbus, RegSlotSYS_WDT_PASS, "1110", WDT_UNLCK_PASSWD);
            bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
            check_reg("a lane-gated password write does not unlock", RegSlotSYS_WDT_CR, x"00");
            bus_write(clk, pbus, RegSlotSYS_WDT_PASS, x"DEADBEEF");
            bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
            check_reg("a wrong password does not unlock", RegSlotSYS_WDT_CR, x"00");
            check_reg("WDT_PASS reads 0", RegSlotSYS_WDT_PASS, x"00000000");
            bus_write_glitch(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD, PERIOD / 4);
            bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
            check_reg("a password glitch between clock edges does not unlock", RegSlotSYS_WDT_CR, x"00");

            -- The control register is open in the clock right after the password, and locks again
            write_pair(RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD, RegSlotSYS_WDT_CR, x"0000003C");
            check_reg("WDT_CR written in the clock after the password", RegSlotSYS_WDT_CR, x"3C");
            wait for 70 * PERIOD;
            bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");
            check_reg("WDT_CR locks again after the unlock time", RegSlotSYS_WDT_CR, x"3C");

            -- Unlock and enable, with the interrupt routed so that a timeout does not reset
            wdt_irq_routed <= '1';
            write_wdt_cr(x"00000096");
            check_reg("WDT_CR written after unlock", RegSlotSYS_WDT_CR, x"96");

            -- The counter runs
            read_wdt_count(before);
            wait for 40 * PERIOD;
            read_wdt_count(count);
            sb.check_true("WDT counter increments while enabled", count > before);

            -- A timeout sets the flag
            check_reg_bit("WDT timeout sets wdt_if (SR bit1)", RegSlotSYS_WDT_SR, 1, '1');

            -- Clear the flag, with a write held long enough to meet a watchdog clock edge
            bus_write_hold(clk, pbus, RegSlotSYS_WDT_SR, x"00000002", 3);
            check_reg_bit("wdt_if cleared via SR write", RegSlotSYS_WDT_SR, 1, '0');

            -- A glitch of the clear password leaves the counter alone
            read_wdt_count(before);
            bus_write_glitch(clk, pbus, RegSlotSYS_WDT_PASS, WDT_CLR_PASSWD, PERIOD / 4);
            read_wdt_count(count);
            sb.check_true("a clear password glitch between clock edges does not reset the counter", count > before);

            -- So does the clear password on the data lines after the clock edge of another password write
            read_wdt_count(before);
            wait until clk = '0';
            pbus <= ('0', "0000", std_logic_vector(to_unsigned(RegSlotSYS_WDT_PASS, 6)), x"DEADBEEF");
            wait until clk = '1';
            wait for PERIOD / 8;
            pbus.write_data <= WDT_CLR_PASSWD;
            wait for PERIOD / 8;
            pbus <= PERIPH_BUS_IDLE;
            read_wdt_count(count);
            sb.check_true("the clear password after a clock edge does not reset the counter", count > before);

            -- Clear the counter with its password
            read_wdt_count(before);
            bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_CLR_PASSWD);
            read_wdt_count(count);
            sb.check_true("WDT clear password resets counter", count < before);

            -- Disable the watchdog
            write_wdt_cr(x"00000000");
        end procedure;

        -- Group 5b: a routed timeout raises the interrupt instead of a reset
        procedure test_wdt_interrupt is
        begin
            report "=== GROUP 5b: watchdog IRQ line ===" severity note;
            wdt_irq_routed <= '1';
            sb.check_bit("irq_sys_wdt low before WDT enable", irq_sys_wdt, '0');

            -- Enable with the interrupt on
            write_wdt_cr(x"00000096");
            sb.check_bit("irq_sys_wdt still low right after enable (no timeout yet)", irq_sys_wdt, '0');

            -- Wait for the timeout
            wait for 60 * PERIOD;
            check_reg_bit("WDT timeout sets wdt_if with ie=1 (SR bit1)", RegSlotSYS_WDT_SR, 1, '1');
            sb.check_bit("resetn_sys held (routed WDT does not reset)", resetn_sys, '1');
            sb.check_bit("irq_sys_wdt ASSERTS on timeout (wdt_if AND wdt_ie)", irq_sys_wdt, '1');

            -- Clearing the flag drops the interrupt
            bus_write_hold(clk, pbus, RegSlotSYS_WDT_SR, x"00000002", 3);
            sb.check_bit("irq_sys_wdt drops after wdt_if cleared", irq_sys_wdt, '0');

            -- Disable the watchdog
            write_wdt_cr(x"00000000");
            wdt_irq_routed <= '0';
        end procedure;

        -- Group 5c: a timeout that no hart takes resets the chip and sets WDTRF
        procedure test_wdt_reset is
        begin
            report "=== GROUP 5c: watchdog reset ===" severity note;
            bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");
            check_reg_bit("WDTRF clear before the reset case", RegSlotSYS_WDT_SR, 0, '0');

            -- Let the unrouted watchdog time out
            check_wdt_reset("an unrouted WDT timeout pulses resetn_sys low", x"00000096");

            bus_write_glitch(clk, pbus, RegSlotSYS_WDT_SR, x"00000001", PERIOD / 4);
            check_reg_bit("a write glitch between clock edges does not clear WDTRF", RegSlotSYS_WDT_SR, 0, '1');

            bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");
            check_reg_bit("a written 1 clears WDTRF", RegSlotSYS_WDT_SR, 0, '0');

            -- With the interrupt off, a timeout resets the chip even when routed
            wdt_irq_routed <= '1';
            check_wdt_reset("an IE=0 WDT timeout pulses resetn_sys low", x"00000094");

            -- Disable the watchdog, so that a failure here does not disturb the next group
            write_wdt_cr(x"00000000");
            bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");
            wdt_irq_routed <= '0';
        end procedure;

        -- Group 5d: a single-cycle write is enough for every watchdog clear and unlock
        procedure test_wdt_single_cycle is
            variable before : natural;
            variable count  : natural;
        begin
            report "=== GROUP 5d: single-cycle select ===" severity note;
            wdt_irq_routed <= '1';
            write_wdt_cr(x"00000096");
            wait for 60 * PERIOD;
            check_reg_bit("GROUP5d: precondition, the timeout has set wdt_if", RegSlotSYS_WDT_SR, 1, '1');

            -- Clear the flag and measure the pulse
            measure_clear(RegSlotSYS_WDT_SR, x"00000002");
            check_clear_pulse("clr_wdt_if", clr_if_n, clr_if_w);
            check_reg_bit("GROUP5d: a single-cycle SR write retires wdt_if", RegSlotSYS_WDT_SR, 1, '0');

            -- Clear the counter and measure the pulse, which feeds an asynchronous reset
            read_wdt_count(before);
            measure_clear(RegSlotSYS_WDT_PASS, WDT_CLR_PASSWD);
            check_clear_pulse("clr_wdt", clr_wdt_n, clr_wdt_w);
            read_wdt_count(count);
            sb.check_true("GROUP5d: a single-cycle clear password resets the counter", count < before);

            -- Unlock and disable
            write_wdt_cr(x"00000000");
            check_reg(
                "GROUP5d: a single-cycle password opens the unlock window (WDT_CR takes the write)",
                RegSlotSYS_WDT_CR,
                x"00");
            wdt_irq_routed <= '0';
        end procedure;

        -- Group 6: clock outputs
        procedure test_clocks is
            variable mclk0  : natural;
            variable smclk0 : natural;
            variable hfxt0  : natural;
            variable lfxt0  : natural;
            variable ref0   : natural;
        begin
            report "=== GROUP 6: clocks ===" severity note;

            -- All four outputs toggle
            mclk0  := cnt_mclk;
            smclk0 := cnt_smclk;
            hfxt0  := cnt_hfxt;
            lfxt0  := cnt_lfxt;
            wait for 60 * PERIOD;
            sb.check_true("mclk_out toggling",     cnt_mclk  > mclk0);
            sb.check_true("smclk_out toggling",    cnt_smclk > smclk0);
            sb.check_true("clk_hfxt_out toggling", cnt_hfxt  > hfxt0);
            sb.check_true("clk_lfxt_out toggling", cnt_lfxt  > lfxt0);

            -- Divide mclk by two
            bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000001");
            wait for 20 * PERIOD;
            mclk0 := cnt_mclk;
            ref0  := cnt_ref;
            wait for 200 * PERIOD;
            sb.check_true("mclk divide-by-2 halves edge rate", abs((cnt_ref - ref0) - 2 * (cnt_mclk - mclk0)) <= 4);
            bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000000");

            -- Switch mclk to dco0
            mclk0 := cnt_mclk;
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000002");
            wait for 60 * PERIOD;
            sb.check_true("mclk still toggles on dco0 source", cnt_mclk > mclk0);
            bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");
        end procedure;

    begin
        -- The clocks run during reset, so that the clock multiplexers settle
        resetn_por <= '0';
        wait for 10 * PERIOD;
        resetn_por <= '1';
        wait for 10 * PERIOD;
        test_reset_values;
        test_registers;
        test_byte_lanes;
        test_reserved_slots;
        test_crc;
        test_watchdog;
        test_wdt_interrupt;
        test_wdt_reset;
        test_wdt_single_cycle;
        test_clocks;

        -- Verdict
        wait for 1 us;
        sb.finish("SYSTEM_TB");
        wait;
    end process;

end architecture sim;