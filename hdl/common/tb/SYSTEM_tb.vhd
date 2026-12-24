-- VestaRV: SYSTEM testbench
-- Checks the registers, CRC16 engine, watchdog, resets and clock outputs of the SYSTEM peripheral

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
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
    constant CRC_B1_FROM_FFFF   : std_logic_vector(15 downto 0) := x"9985";
    constant CRC_77_FROM_FF00   : std_logic_vector(15 downto 0) := x"E3C9";
    constant CRC_123456_FROM_FFFF : std_logic_vector(15 downto 0) := x"BD38";

    -- Width and count of the watchdog clear pulses, whose width matters to the watchdog clock
    signal clr_mon_arm : std_logic := '0';
    signal clr_if      : std_logic;
    signal clr_wdt     : std_logic;
    signal clr_if_w    : time    := 0 ns;
    signal clr_wdt_w   : time    := 0 ns;
    signal clr_if_n    : natural := 0;
    signal clr_wdt_n   : natural := 0;

begin

    -- === Monitors ===
    -- Clear levels inside the block
    clr_if  <= << signal dut.clr_wdt_if : std_logic >>;
    clr_wdt <= << signal dut.clr_wdt : std_logic >>;

    -- Measures the width of the flag clear
    clr_if_mon : process
        variable t0 : time := 0 ns;
    begin
        wait on clr_if;
        if to_X01(clr_if) = '1' then
            t0 := now;
        elsif t0 > 0 ns then
            if clr_mon_arm = '1' then
                clr_if_w <= now - t0;
                clr_if_n <= clr_if_n + 1;
            end if;
            t0 := 0 ns;
        end if;
    end process;

    -- Measures the width of the counter clear
    clr_wdt_mon : process
        variable t0 : time := 0 ns;
    begin
        wait on clr_wdt;
        if to_X01(clr_wdt) = '1' then
            t0 := now;
        elsif t0 > 0 ns then
            if clr_mon_arm = '1' then
                clr_wdt_w <= now - t0;
                clr_wdt_n <= clr_wdt_n + 1;
            end if;
            t0 := 0 ns;
        end if;
    end process;

    -- === Clocks ===
    -- Reference clock and oscillators, which must run during reset
    clk         <= not clk         after PERIOD / 2;
    clk_lfxt_in <= not clk_lfxt_in after 160 ns;
    clk_dco0_in <= not clk_dco0_in after 70 ns;
    clk_dco1_in <= not clk_dco1_in after 90 ns;

    -- Bus clock, free-running as in the chip because the clear pulses are generated on it
    clk_mem <= clk;

    -- Edge counters
    process(mclk_out)     begin if rising_edge(mclk_out)     then cnt_mclk  <= cnt_mclk  + 1; end if; end process;
    process(smclk_out)    begin if rising_edge(smclk_out)    then cnt_smclk <= cnt_smclk + 1; end if; end process;
    process(clk_hfxt_out) begin if rising_edge(clk_hfxt_out) then cnt_hfxt  <= cnt_hfxt  + 1; end if; end process;
    process(clk_lfxt_out) begin if rising_edge(clk_lfxt_out) then cnt_lfxt  <= cnt_lfxt  + 1; end if; end process;
    process(clk)          begin if rising_edge(clk)          then cnt_ref   <= cnt_ref   + 1; end if; end process;
    process(resetn_sys)   begin if falling_edge(resetn_sys) then cnt_sys_reset <= cnt_sys_reset + 1; end if; end process;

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
    stim_proc : process
        variable rdw : std_logic_vector(31 downto 0);
        variable crc : std_logic_vector(15 downto 0);
        variable v1  : natural;
        variable v2  : natural;
        variable r1  : natural;
        variable r2  : natural;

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
    begin
        -- === Tests ===
        -- Reset, with the clocks running so that the clock multiplexers settle
        resetn_por <= '0';
        pbus <= PERIPH_BUS_IDLE;
        wait for 10 * PERIOD;
        resetn_por <= '1';
        wait for 10 * PERIOD;

        -- GROUP 1: reset defaults
        report "=== GROUP 1: reset & defaults ===" severity note;

        sb.check_bit("resetn_sys deasserted after reset", resetn_sys, '1');

        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_CR, rdw);
        sb.check_slv("SYS_CLK_CR resets to 0", rdw(8 downto 0), (8 downto 0 => '0'));
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_DIV_CR, rdw);
        sb.check_slv("SYS_CLK_DIV_CR resets to 0", rdw(5 downto 0), (5 downto 0 => '0'));
        bus_read(clk, pbus, read_data, RegSlotSYS_BLOCK_PWR, rdw);
        sb.check_slv("SYS_BLOCK_PWR resets to 0", rdw(6 downto 0), "0000000");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("SYS_WDT_CR resets to 0", rdw(7 downto 0), x"00");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_slv("SYS_WDT_SR resets to 0", rdw(1 downto 0), "00");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        sb.check_slv("SYS_WDT_VAL resets to 0 (wdt off)", rdw(23 downto 0), (23 downto 0 => '0'));
        bus_read(clk, pbus, read_data, RegSlotDCO0_BIAS, rdw);
        sb.check_slv("SYS DCO0_BIAS reg = default 0x800", rdw(11 downto 0), x"800");
        bus_read(clk, pbus, read_data, RegSlotDCO1_BIAS, rdw);
        sb.check_slv("SYS DCO1_BIAS reg = default 0x800", rdw(11 downto 0), x"800");

        -- Outputs that follow the register reset values
        sb.check_slv("DCO0_BIAS pad = default 0x800", DCO0_BIAS, x"800");
        sb.check_slv("DCO1_BIAS pad = default 0x800", DCO1_BIAS, x"800");
        sb.check_slv("PGEN_mem = 0 at reset (all on)", PGEN_mem, "0000000");
        sb.check_bit("irq_sys_wdt low at reset (wdt_ie=0)", irq_sys_wdt, '0');

        -- GROUP 2: register access and pad routing
        report "=== GROUP 2: register R/W ===" severity note;

        -- CLK_CR, with the mclk source unchanged so that the clock survives
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"000001FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_CR, rdw);
        sb.check_slv("SYS_CLK_CR 9-bit readback", rdw(8 downto 0), '1' & x"FC");
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");

        -- CLK_DIV_CR
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"0000002A");
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_DIV_CR, rdw);
        sb.check_slv("SYS_CLK_DIV_CR 6-bit readback", rdw(5 downto 0), "101010");
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000000");

        -- BLOCK_PWR drives the memory power gates
        bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000005");
        bus_read(clk, pbus, read_data, RegSlotSYS_BLOCK_PWR, rdw);
        sb.check_slv("SYS_BLOCK_PWR readback", rdw(6 downto 0), "0000101");
        sb.check_slv("PGEN_mem tracks BLOCK_PWR", PGEN_mem, "0000101");
        bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000078");
        bus_read(clk, pbus, read_data, RegSlotSYS_BLOCK_PWR, rdw);
        sb.check_slv("SYS_BLOCK_PWR shbank readback", rdw(6 downto 0), "1111000");
        sb.check_slv("PGEN_mem tracks shbank off bits", PGEN_mem, "1111000");
        bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000000");
        sb.check_slv("PGEN_mem back to 0", PGEN_mem, "0000000");

        -- DCO bias registers and enables
        bus_write(clk, pbus, RegSlotDCO0_BIAS, x"00000ABC");
        bus_read(clk, pbus, read_data, RegSlotDCO0_BIAS, rdw);
        sb.check_slv("DCO0_BIAS 12-bit readback", rdw(11 downto 0), x"ABC");
        sb.check_slv("DCO0_BIAS pad tracks reg", DCO0_BIAS, x"ABC");
        bus_write(clk, pbus, RegSlotDCO1_BIAS, x"00000DEF");
        bus_read(clk, pbus, read_data, RegSlotDCO1_BIAS, rdw);
        sb.check_slv("DCO1_BIAS 12-bit readback", rdw(11 downto 0), x"DEF");
        sb.check_slv("DCO1_BIAS pad tracks reg", DCO1_BIAS, x"DEF");

        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000180");
        sb.check_bit("en_dco0_out set when dco0_on", en_dco0_out, '1');
        sb.check_bit("en_dco1_out set when dco1_on", en_dco1_out, '1');
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");
        sb.check_bit("en_dco0_out clears", en_dco0_out, '0');
        sb.check_bit("en_dco1_out clears", en_dco1_out, '0');

        -- GROUP 2b: byte lanes and implemented bits
        report "=== GROUP 2b: byte lanes and implemented bits ===" severity note;

        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");
        bus_write_lanes(RegSlotSYS_CLK_CR, "1110", x"000001FF");
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_CR, rdw);
        sb.check_slv("CLK_CR lane 0 alone moves bits 7:0", rdw(8 downto 0), '0' & x"FF");
        bus_write_lanes(RegSlotSYS_CLK_CR, "1101", x"000001FF");
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_CR, rdw);
        sb.check_slv("CLK_CR lane 1 alone moves bit 8", rdw(8 downto 0), '1' & x"FF");
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_CR, rdw);
        sb.check_slv("CLK_CR drops the write above bit 8", rdw, x"000001FF");
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");

        bus_write(clk, pbus, RegSlotDCO0_BIAS, x"00000000");
        bus_write_lanes(RegSlotDCO0_BIAS, "1110", x"00000FFF");
        bus_read(clk, pbus, read_data, RegSlotDCO0_BIAS, rdw);
        sb.check_slv("DCO0_BIAS lane 0 alone moves bits 7:0", rdw(11 downto 0), x"0FF");
        sb.check_slv("DCO0_BIAS pad follows the lane write", DCO0_BIAS, x"0FF");
        bus_write_lanes(RegSlotDCO0_BIAS, "1101", x"00000FFF");
        bus_read(clk, pbus, read_data, RegSlotDCO0_BIAS, rdw);
        sb.check_slv("DCO0_BIAS lane 1 alone moves bits 11:8", rdw(11 downto 0), x"FFF");
        bus_write(clk, pbus, RegSlotDCO0_BIAS, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, RegSlotDCO0_BIAS, rdw);
        sb.check_slv("DCO0_BIAS drops the write above bit 11", rdw, x"00000FFF");
        bus_write(clk, pbus, RegSlotDCO0_BIAS, (31 downto 12 => '0') & DCO0_BIAS_DEFAULT);
        bus_write(clk, pbus, RegSlotDCO1_BIAS, (31 downto 12 => '0') & DCO1_BIAS_DEFAULT);

        -- GROUP 3: reserved slots read zero and ignore writes
        report "=== GROUP 3: retired IRQ register slots ===" severity note;

        bus_write(clk, pbus, 5, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, 5, rdw);
        sb.check_slv("retired slot 5 reads 0 and ignores writes", rdw, x"00000000");
        bus_write(clk, pbus, 11, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, 11, rdw);
        sb.check_slv("retired slot 11 reads 0 and ignores writes", rdw, x"00000000");

        -- GROUP 4: CRC16 engine, where a write to CRC_STATE sets the seed
        report "=== GROUP 4: CRC16 ===" severity note;

        -- (b) The default seed, checked first because no seed has been written yet
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000B1");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "no seed write since reset: the chain starts from 0xFFFF",
            rdw(15 downto 0),
            CRC_B1_FROM_FFFF);

        -- (a) A different seed is used
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FF00");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000077");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a 0xFF00 seed is what the next byte folds against",
            rdw(15 downto 0),
            CRC_77_FROM_FF00);
        sb.check_true("... and not the 0xFFFF chain the old RTL forced",
                      rdw(15 downto 0) /= crc16_byte(x"77", x"FFFF"));

        -- A lane write changes one byte of the seed
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00000000");
        bus_write_lanes(RegSlotSYS_CRC_STATE, "1101", x"0000AA00");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000077");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a lane-1 seed write loads the high byte and seeds with it",
            rdw(15 downto 0),
            crc16_byte(x"77", x"AA00"));

        -- Three bytes from the default seed
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");
        crc := x"FFFF";
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000012");
        crc := crc16_byte(x"12", crc);
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000034");
        crc := crc16_byte(x"34", crc);
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000056");
        crc := crc16_byte(x"56", crc);
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv("CRC16 over {12,34,56} matches model", rdw(15 downto 0), crc);
        sb.check_slv(
            "CRC16 over {12,34,56} matches the Python reference",
            rdw(15 downto 0),
            CRC_123456_FROM_FFFF);

        -- The same message in two parts, with the state saved and reloaded between them
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000012");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000034");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        crc := rdw(15 downto 0);
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000EE");
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, (31 downto 16 => '0') & crc);
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000056");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a partial state reloaded mid-message resumes the chain",
            rdw(15 downto 0),
            CRC_123456_FROM_FFFF);

        -- (c) A second seed in the middle of a message restarts the chain
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00001D0F");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000A5");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"0000005A");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        crc := rdw(15 downto 0);
        sb.check_true("a mid-stream chain is not already the restarted value",
                      crc /= crc16_byte(x"A5", x"3C5A"));
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00003C5A");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000A5");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a second seed write restarts the chain from the new seed",
            rdw(15 downto 0),
            crc16_byte(x"A5", x"3C5A"));
        sb.check_true("... and carries nothing over from the bytes before it",
                      rdw(15 downto 0) /= crc16_byte(x"A5", crc));

        -- GROUP 5: watchdog timer
        report "=== GROUP 5: watchdog ===" severity note;

        -- (a) A write to WDT_CR is ignored while locked
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("WDT_CR write blocked while locked", rdw(7 downto 0), x"00");

        -- A password write must be a full word with the right value
        bus_write_lanes(RegSlotSYS_WDT_PASS, "1110", WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("a lane-gated password write does not unlock", rdw(7 downto 0), x"00");
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, x"DEADBEEF");
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("a wrong password does not unlock", rdw(7 downto 0), x"00");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_PASS, rdw);
        sb.check_slv("WDT_PASS reads 0", rdw, x"00000000");

        -- (b) Unlock and enable, with the interrupt routed so that a timeout does not reset
        wdt_irq_routed <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("WDT_CR written after unlock", rdw(7 downto 0), x"96");

        -- (c) The counter runs
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v1 := to_integer(unsigned(rdw(23 downto 0)));
        wait for 40 * PERIOD;
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v2 := to_integer(unsigned(rdw(23 downto 0)));
        sb.check_true("WDT counter increments while enabled", v2 > v1);

        -- (d) A timeout sets the flag
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("WDT timeout sets wdt_if (SR bit1)", rdw(1), '1');

        -- (e) Clear the flag, with a write held long enough to meet a watchdog clock edge
        bus_write_hold(clk, pbus, RegSlotSYS_WDT_SR, x"00000002", 3);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("wdt_if cleared via SR write", rdw(1), '0');

        -- (f) Clear the counter with its password
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v1 := to_integer(unsigned(rdw(23 downto 0)));
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_CLR_PASSWD);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v2 := to_integer(unsigned(rdw(23 downto 0)));
        sb.check_true("WDT clear password resets counter", v2 < v1);

        -- Disable the watchdog
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");

        -- GROUP 5b: a routed timeout raises the interrupt instead of a reset
        report "=== GROUP 5b: watchdog IRQ line ===" severity note;

        wdt_irq_routed <= '1';
        sb.check_bit("irq_sys_wdt low before WDT enable", irq_sys_wdt, '0');

        -- Enable with the interrupt on
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");
        sb.check_bit("irq_sys_wdt still low right after enable (no timeout yet)", irq_sys_wdt, '0');

        -- Wait for the timeout
        wait for 60 * PERIOD;
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("WDT timeout sets wdt_if with ie=1 (SR bit1)", rdw(1), '1');
        sb.check_bit("resetn_sys held (routed WDT does not reset)", resetn_sys, '1');
        sb.check_bit("irq_sys_wdt ASSERTS on timeout (wdt_if AND wdt_ie)", irq_sys_wdt, '1');

        -- Clearing the flag drops the interrupt
        bus_write_hold(clk, pbus, RegSlotSYS_WDT_SR, x"00000002", 3);
        sb.check_bit("irq_sys_wdt drops after wdt_if cleared", irq_sys_wdt, '0');

        -- Disable the watchdog
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");
        wdt_irq_routed <= '0';

        -- GROUP 5c: a timeout that no hart takes resets the chip and sets WDTRF
        report "=== GROUP 5c: watchdog reset ===" severity note;

        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("WDTRF clear before the reset case", rdw(0), '0');
        v1 := cnt_sys_reset;

        -- Let the unrouted watchdog time out
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");
        wait for 120 * PERIOD;

        sb.check_true("an unrouted WDT timeout pulses resetn_sys low", cnt_sys_reset > v1);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("... and sets WDTRF (SR bit0)", rdw(0), '1');
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("... and the reset returns WDT_CR to its default", rdw(7 downto 0), x"00");

        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("a written 1 clears WDTRF", rdw(0), '0');

        -- With the interrupt off, a timeout resets the chip even when routed
        v1 := cnt_sys_reset;
        wdt_irq_routed <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000094");
        wait for 120 * PERIOD;

        sb.check_true("an IE=0 WDT timeout pulses resetn_sys low", cnt_sys_reset > v1);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("... and sets WDTRF (SR bit0)", rdw(0), '1');
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("... and the reset returns WDT_CR to its default", rdw(7 downto 0), x"00");

        -- Disable the watchdog, so that a failure here does not disturb the next group
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");
        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");
        wdt_irq_routed <= '0';

        -- GROUP 5d: a single-cycle write is enough for every watchdog clear and unlock
        report "=== GROUP 5d: single-cycle select ===" severity note;

        wdt_irq_routed <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");
        wait for 60 * PERIOD;
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("GROUP5d: precondition, the timeout has set wdt_if", rdw(1), '1');

        -- Clear the flag and measure the pulse
        clr_mon_arm <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000002");
        wait for 6 * PERIOD;
        clr_mon_arm <= '0';
        sb.check_true(
            "GROUP5d: the clr_wdt_if monitor is not vacuous, " & integer'image(clr_if_n) & " high phase(s)",
            clr_if_n = 1);
        sb.check_true("GROUP5d: clr_wdt_if is at least two clk_mem periods wide, measured "
                      & integer'image(clr_if_w / 1 ns) & " ns against "
                      & integer'image((2 * PERIOD) / 1 ns) & " ns",
                      clr_if_w >= 2 * PERIOD);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("GROUP5d: a single-cycle SR write retires wdt_if", rdw(1), '0');

        -- Clear the counter and measure the pulse, which feeds an asynchronous reset
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v1 := to_integer(unsigned(rdw(23 downto 0)));
        clr_mon_arm <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_CLR_PASSWD);
        wait for 6 * PERIOD;
        clr_mon_arm <= '0';
        sb.check_true(
            "GROUP5d: the clr_wdt monitor is not vacuous, " & integer'image(clr_wdt_n) & " high phase(s)",
            clr_wdt_n = 1);
        sb.check_true("GROUP5d: clr_wdt is at least two clk_mem periods wide, measured "
                      & integer'image(clr_wdt_w / 1 ns) & " ns against "
                      & integer'image((2 * PERIOD) / 1 ns) & " ns",
                      clr_wdt_w >= 2 * PERIOD);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v2 := to_integer(unsigned(rdw(23 downto 0)));
        sb.check_true("GROUP5d: a single-cycle clear password resets the counter", v2 < v1);

        -- Unlock and disable
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv(
            "GROUP5d: a single-cycle password opens the unlock window " & "(WDT_CR takes the write)",
            rdw(7 downto 0),
            x"00");
        wdt_irq_routed <= '0';

        -- GROUP 6: clock outputs
        report "=== GROUP 6: clocks ===" severity note;

        -- All four outputs toggle
        v1 := cnt_mclk;
        r1 := cnt_smclk;
        v2 := cnt_hfxt;
        r2 := cnt_lfxt;
        wait for 60 * PERIOD;
        sb.check_true("mclk_out toggling",     cnt_mclk  > v1);
        sb.check_true("smclk_out toggling",    cnt_smclk > r1);
        sb.check_true("clk_hfxt_out toggling", cnt_hfxt  > v2);
        sb.check_true("clk_lfxt_out toggling", cnt_lfxt  > r2);

        -- Divide mclk by two
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000001");
        wait for 20 * PERIOD;
        v1 := cnt_mclk;
        r1 := cnt_ref;
        wait for 200 * PERIOD;
        v2 := cnt_mclk - v1;
        r2 := cnt_ref - r1;
        sb.check_true("mclk divide-by-2 halves edge rate", abs(r2 - 2*v2) <= 4);
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000000");

        -- Switch mclk to dco0
        v1 := cnt_mclk;
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000002");
        wait for 60 * PERIOD;
        sb.check_true("mclk still toggles on dco0 source", cnt_mclk > v1);
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");

        -- Verdict
        wait for 1 us;
        sb.report_summary("SYSTEM TB");
        stop;
        wait;
    end process;

end architecture sim;
