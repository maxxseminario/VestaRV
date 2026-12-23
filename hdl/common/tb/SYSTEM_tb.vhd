-- VestaRV: SYSTEM testbench
-- self-checking testbench for the SYSTEM clock/reset/WDT/CRC controller, built on tb/periph_tb_pkg.vhd (scoreboard, register-bus BFM, crc16_byte).
-- SYSTEM generates its own synchronous reset (resetn_sys) from clk_hfxt_in via mclk, so clk_hfxt_in must run from t=0 and the register bus is only exercised once resetn_sys has deasserted.
-- Coverage: reset defaults, register R/W and pad routing (PGEN_mem, DCO bias/en), reserved IRQ slots, CRC16, watchdog and its interrupt line, clock activity/divider/source mux.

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
    constant PERIOD : time := 100 ns;   -- reference clock (hfxt + memory bus)

    -- reference / oscillator clocks
    signal clk          : std_logic := '0';   -- reference (drives hfxt + bus)
    signal clk_lfxt_in  : std_logic := '0';
    signal clk_dco0_in  : std_logic := '0';
    signal clk_dco1_in  : std_logic := '0';

    -- resets / misc inputs
    signal resetn_in    : std_logic := '1';
    signal resetn_por   : std_logic := '0';
    signal resetn_sys   : std_logic;

    -- WDT level output plus the router "source-0 routed" hook; wdt_irq_complete stays at its port default '0'.
    signal irq_sys_wdt      : std_logic;
    signal wdt_irq_routed   : std_logic := '0';

    -- register bus: BFM record, observed read_data, gated clk_mem.
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal clk_mem   : std_logic := '0';
    signal read_data : std_logic_vector(31 downto 0);

    -- clock outputs
    signal mclk_out, smclk_out, clk_lfxt_out, clk_hfxt_out : std_logic;

    -- DCO / power outputs
    signal en_dco0_out, en_dco1_out : std_logic;
    signal DCO0_BIAS, DCO1_BIAS     : std_logic_vector(11 downto 0);
    signal PGEN_mem                 : std_logic_vector(6 downto 0);  -- bits 6:3 are shbank0-3.

    -- edge counters for clock-output activity checks
    signal cnt_mclk  : natural := 0;
    signal cnt_smclk : natural := 0;
    signal cnt_hfxt  : natural := 0;
    signal cnt_lfxt  : natural := 0;
    signal cnt_ref   : natural := 0;

    -- Counts resetn_sys assertions, so a reset narrower than a bus access is still graded.
    signal cnt_sys_reset : natural := 0;

    -- Pass and fail counts
    shared variable sb : scoreboard;

    /* ---- independent CRC16 reference values --------------------------------
       CRC16-CDMA2000 as hdl/myshkin/commune/CRC16.vhd implements it: the LFSR is
       seeded `(CrcOld(15 downto 8) xor DataIn) & CrcOld(7 downto 0)` (CRC16.vhd:30)
       and takes eight shift-and-conditional-xor steps against POLYNOMIAL
       (CRC16.vhd:32-38), with POLYNOMIAL = 0xC857 bound at SYSTEM.vhd:555. MSB
       first, no input or output reflection, no final xor.

       These three are computed in PYTHON from that description, not by
       crc16_byte below, so the seed checks are not the bench proving the bench:

           def crc16_byte(b, crc, poly=0xC857):
               lfsr = ((((crc >> 8) ^ b) & 0xFF) << 8) | (crc & 0xFF)
               for _ in range(8):
                   lfsr = ((lfsr << 1) & 0xFFFF) ^ (poly if lfsr & 0x8000 else 0)
               return lfsr
           crc16_byte(0xB1, 0xFFFF)                       -> 0x9985
           crc16_byte(0x77, 0xFF00)                       -> 0xE3C9
           reduce(crc16_byte, [0x12,0x34,0x56], 0xFFFF)   -> 0xBD38          */
    constant CRC_B1_FROM_FFFF   : std_logic_vector(15 downto 0) := x"9985";
    constant CRC_77_FROM_FF00   : std_logic_vector(15 downto 0) := x"E3C9";
    constant CRC_123456_FROM_FFFF : std_logic_vector(15 downto 0) := x"BD38";

    /* ---- GROUP 5d: WIDTH monitors on the two WDT clear levels ------------
       The defect these measure is a WIDTH, not a value, so the bench measures the
       width. A held strobe out of periph_regs is retired asynchronously on deselect,
       so it lasts only as long as the fabric holds the select; the MCU's select is
       one mclk cycle and self-clears on the edge the slave captures. An event
       simulator resolves the resulting race in delta cycles and can show the clear
       landing anyway, which is exactly why a value check is not the oracle here.
       Both monitors reach into the DUT through VHDL-2008 external names. */
    signal clr_mon_arm : std_logic := '0';
    signal clr_if, clr_wdt     : std_logic;
    signal clr_if_w, clr_wdt_w : time    := 0 ns;   -- last high phase seen while armed
    signal clr_if_n, clr_wdt_n : natural := 0;      -- high phases seen while armed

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
    -- Reference clock and oscillators, all free-running from t=0.
    clk         <= not clk         after PERIOD / 2;
    clk_lfxt_in <= not clk_lfxt_in after 160 ns;   -- slow crystal
    clk_dco0_in <= not clk_dco0_in after 70 ns;
    clk_dco1_in <= not clk_dco1_in after 90 ns;

    -- Memory-bus clock. It FREE-RUNS, as mclk does at the MCU: SYSTEM's clk_mem port
    -- is wired to the ungated mclk there, and the widened W1C clear levels are
    -- generated on it, so a clock gated to one edge per access would not exercise
    -- the shape the chip presents.
    clk_mem <= clk;

    -- Edge counters, one per clock output, used by the clock-activity checks.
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
            -- wdt_irq_complete is left at its port default '0'.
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
    -- Single stimulus thread: releases reset, then walks the numbered check groups in order.
    stim_proc : process
        variable rdw        : std_logic_vector(31 downto 0);
        variable crc        : std_logic_vector(15 downto 0);
        variable v1, v2, r1, r2 : natural;

        -- periph_tb_pkg.bus_write always asserts all four lanes, so it cannot
        -- express a byte lane, and SYSTEM has one register (WDT_PASS) that
        -- accepts NOTHING ELSE.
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
        -- Hold resetn_por low while the clock primes the glitch-free muxes, then release and let resetn_sys propagate.
        resetn_por <= '0';
        pbus <= PERIPH_BUS_IDLE;
        wait for 10 * PERIOD;
        resetn_por <= '1';
        wait for 10 * PERIOD;

        -- GROUP 1: reset and defaults.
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

        -- Outputs driven straight from the reset values of their registers.
        sb.check_slv("DCO0_BIAS pad = default 0x800", DCO0_BIAS, x"800");
        sb.check_slv("DCO1_BIAS pad = default 0x800", DCO1_BIAS, x"800");
        sb.check_slv("PGEN_mem = 0 at reset (all on)", PGEN_mem, "0000000");
        sb.check_bit("irq_sys_wdt low at reset (wdt_ie=0)", irq_sys_wdt, '0');

        -- GROUP 2: register read/write and pad routing.
        report "=== GROUP 2: register R/W ===" severity note;

        -- CLK_CR: keep mclk_sel(1:0)=00 so the reference clock survives.
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"000001FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_CR, rdw);
        sb.check_slv("SYS_CLK_CR 9-bit readback", rdw(8 downto 0), '1' & x"FC");
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");

        -- CLK_DIV_CR: 6-bit readback, then restore the reset value.
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"0000002A");
        bus_read(clk, pbus, read_data, RegSlotSYS_CLK_DIV_CR, rdw);
        sb.check_slv("SYS_CLK_DIV_CR 6-bit readback", rdw(5 downto 0), "101010");
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000000");

        -- BLOCK_PWR drives PGEN_mem (rom_off, ram_off and the four shared-bank off bits).
        bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000005");        -- ram_off=10, rom_off=1
        bus_read(clk, pbus, read_data, RegSlotSYS_BLOCK_PWR, rdw);
        sb.check_slv("SYS_BLOCK_PWR readback", rdw(6 downto 0), "0000101");
        sb.check_slv("PGEN_mem tracks BLOCK_PWR", PGEN_mem, "0000101");
        bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000078");        -- shb_off = 1111
        bus_read(clk, pbus, read_data, RegSlotSYS_BLOCK_PWR, rdw);
        sb.check_slv("SYS_BLOCK_PWR shbank readback", rdw(6 downto 0), "1111000");
        sb.check_slv("PGEN_mem tracks shbank off bits", PGEN_mem, "1111000");
        bus_write(clk, pbus, RegSlotSYS_BLOCK_PWR, x"00000000");
        sb.check_slv("PGEN_mem back to 0", PGEN_mem, "0000000");

        -- DCO bias registers, and the dco_on bits that drive en_dco*_out.
        bus_write(clk, pbus, RegSlotDCO0_BIAS, x"00000ABC");
        bus_read(clk, pbus, read_data, RegSlotDCO0_BIAS, rdw);
        sb.check_slv("DCO0_BIAS 12-bit readback", rdw(11 downto 0), x"ABC");
        sb.check_slv("DCO0_BIAS pad tracks reg", DCO0_BIAS, x"ABC");
        bus_write(clk, pbus, RegSlotDCO1_BIAS, x"00000DEF");
        bus_read(clk, pbus, read_data, RegSlotDCO1_BIAS, rdw);
        sb.check_slv("DCO1_BIAS 12-bit readback", rdw(11 downto 0), x"DEF");
        sb.check_slv("DCO1_BIAS pad tracks reg", DCO1_BIAS, x"DEF");

        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000180");           -- dco0_on(7)+dco1_on(8)
        sb.check_bit("en_dco0_out set when dco0_on", en_dco0_out, '1');
        sb.check_bit("en_dco1_out set when dco1_on", en_dco1_out, '1');
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");
        sb.check_bit("en_dco0_out clears", en_dco0_out, '0');
        sb.check_bit("en_dco1_out clears", en_dco1_out, '0');

        -- GROUP 2b: byte lanes and the implemented-bit mask. Added before the
        -- periph_regs migration (report R12e): no lane was exercised anywhere in
        -- this bench, and no write outside a register's implemented bits.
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

        -- GROUP 3: slots 5-11 are reserved gaps, reads return 0 and writes are ignored; slot 5 stands in for the block.
        report "=== GROUP 3: retired IRQ register slots ===" severity note;

        bus_write(clk, pbus, 5, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, 5, rdw);
        sb.check_slv("retired slot 5 reads 0 and ignores writes", rdw, x"00000000");
        bus_write(clk, pbus, 11, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, 11, rdw);
        sb.check_slv("retired slot 11 reads 0 and ignores writes", rdw, x"00000000");

        -- GROUP 4: CRC16 engine.
        -- CRCSTATE is a SEED register: a value written to it is what the next
        -- CRCDATA byte folds against, and reading it returns the running result.
        -- Until 2026-09-11 the RTL overwrote the seed with 0xFFFF on that very
        -- byte, so only a 0xFFFF seed ever reached the engine and no partial CRC
        -- could be resumed. These checks are the defect's negative: (a) an
        -- arbitrary seed is used, (b) the no-seed default is still 0xFFFF,
        -- (c) a second seed mid-stream restarts.
        report "=== GROUP 4: CRC16 ===" severity note;

        -- (b) FIRST, because it is the only point in the run at which no CRCSTATE
        -- write has yet happened: reset must behave exactly like a 0xFFFF seed,
        -- and must NOT fold in the reset CRCDATA byte of 0x00.
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000B1");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "no seed write since reset: the chain starts from 0xFFFF",
            rdw(15 downto 0),
            CRC_B1_FROM_FFFF);

        -- (a) a seed other than 0xFFFF reaches the engine.
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FF00");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000077");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a 0xFF00 seed is what the next byte folds against",
            rdw(15 downto 0),
            CRC_77_FROM_FF00);
        -- the negative control: the discarded-seed RTL returned this instead.
        sb.check_true("... and not the 0xFFFF chain the old RTL forced",
                      rdw(15 downto 0) /= crc16_byte(x"77", x"FFFF"));

        -- A lane-gated seed write loads only its own byte and still arms the seed.
        -- crc_prev is left at 0x0000 by the full-word write, so the lane-1 write
        -- makes it exactly 0xAA00.
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00000000");
        bus_write_lanes(RegSlotSYS_CRC_STATE, "1101", x"0000AA00");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000077");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a lane-1 seed write loads the high byte and seeds with it",
            rdw(15 downto 0),
            crc16_byte(x"77", x"AA00"));

        -- The running chain from the documented 0xFFFF seed, against the Python value.
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");        -- initial value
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

        -- What the seed is FOR: the same message CRC'd in two chunks, the partial
        -- state saved and reloaded between them, gives the unsplit answer.
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000012");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000034");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        crc := rdw(15 downto 0);                                   -- save the partial state
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"0000FFFF");   -- an unrelated chain between the chunks
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000EE");
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, (31 downto 16 => '0') & crc);   -- reload
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"00000056");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a partial state reloaded mid-message resumes the chain",
            rdw(15 downto 0),
            CRC_123456_FROM_FFFF);

        -- (c) a second seed write mid-stream restarts: the result depends on the
        -- new seed and on nothing before it.
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00001D0F");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000A5");
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"0000005A");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        crc := rdw(15 downto 0);
        sb.check_true("a mid-stream chain is not already the restarted value",
                      crc /= crc16_byte(x"A5", x"3C5A"));
        bus_write(clk, pbus, RegSlotSYS_CRC_STATE, x"00003C5A");   -- restart mid-stream
        bus_write(clk, pbus, RegSlotSYS_CRC_DATA, x"000000A5");
        bus_read(clk, pbus, read_data, RegSlotSYS_CRC_STATE, rdw);
        sb.check_slv(
            "a second seed write restarts the chain from the new seed",
            rdw(15 downto 0),
            crc16_byte(x"A5", x"3C5A"));
        sb.check_true("... and carries nothing over from the bytes before it",
                      rdw(15 downto 0) /= crc16_byte(x"A5", crc));

        -- GROUP 5: watchdog timer.
        report "=== GROUP 5: watchdog ===" severity note;

        -- (a) WDT_CR write is password-locked, so a bare write is ignored.
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("WDT_CR write blocked while locked", rdw(7 downto 0), x"00");

        -- The password slot takes FULL-WORD writes only: a lane-gated write of
        -- the right value must not open the window.
        bus_write_lanes(RegSlotSYS_WDT_PASS, "1110", WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("a lane-gated password write does not unlock", rdw(7 downto 0), x"00");
        -- and a full-word write of the WRONG value does not either.
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, x"DEADBEEF");
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"000000FC");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("a wrong password does not unlock", rdw(7 downto 0), x"00");
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_PASS, rdw);
        sb.check_slv("WDT_PASS reads 0", rdw, x"00000000");

        -- (b) Unlock, then write WDT_CR within the 64-cycle window.
        -- cdiv=5 watches WDT_VAL(5), which rises at count 32 and re-rises only every 64 counts, wide enough to see the flag set then cleared.
        -- Routed with ie=1 is the one configuration in which a timeout does not reset.
        wdt_irq_routed <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");           -- wdt_en=1, cdiv=5, ie=1
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("WDT_CR written after unlock", rdw(7 downto 0), x"96");

        -- (c) The counter runs while the WDT is enabled.
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v1 := to_integer(unsigned(rdw(23 downto 0)));
        wait for 40 * PERIOD;
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v2 := to_integer(unsigned(rdw(23 downto 0)));
        sb.check_true("WDT counter increments while enabled", v2 > v1);

        -- (d) Timeout sets wdt_if (SR bit 1) once WDT_VAL(5) has risen, i.e. count above 32.
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("WDT timeout sets wdt_if (SR bit1)", rdw(1), '1');

        -- (e) Clear the interrupt flag by writing SR bit 1, held so the clear pulse overlaps a WDT-clock edge.
        bus_write_hold(clk, pbus, RegSlotSYS_WDT_SR, x"00000002", 3);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("wdt_if cleared via SR write", rdw(1), '0');

        -- (f) Clear the counter with the WDT clear password.
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v1 := to_integer(unsigned(rdw(23 downto 0)));
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_CLR_PASSWD);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_VAL, rdw);
        v2 := to_integer(unsigned(rdw(23 downto 0)));
        sb.check_true("WDT clear password resets counter", v2 < v1);

        -- Disable the WDT again, unlocking first.
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");

        -- GROUP 5b: watchdog interrupt line, irq_sys_wdt = wdt_if AND wdt_ie.
        -- With ie=1 and the router asserting wdt_irq_routed, a timeout must raise the level instead of resetting: resetn_wdt holds high while the IRQ is routed and not yet completed.
        report "=== GROUP 5b: watchdog IRQ line ===" severity note;

        wdt_irq_routed <= '1';                       -- The router has source 0 routed.
        sb.check_bit("irq_sys_wdt low before WDT enable", irq_sys_wdt, '0');

        -- Enable the WDT with interrupts on: en=1, cdiv=5, ie=1, i.e. 0x96.
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");
        sb.check_bit("irq_sys_wdt still low right after enable (no timeout yet)", irq_sys_wdt, '0');

        -- Let WDT_VAL(5) rise (count above 32) so wdt_if sets with no reset, since the IRQ is routed and has no EOI yet.
        wait for 60 * PERIOD;
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("WDT timeout sets wdt_if with ie=1 (SR bit1)", rdw(1), '1');
        sb.check_bit("resetn_sys held (routed WDT does not reset)", resetn_sys, '1');
        sb.check_bit("irq_sys_wdt ASSERTS on timeout (wdt_if AND wdt_ie)", irq_sys_wdt, '1');

        -- Clearing wdt_if by an SR write-1 drops the interrupt line.
        bus_write_hold(clk, pbus, RegSlotSYS_WDT_SR, x"00000002", 3);
        sb.check_bit("irq_sys_wdt drops after wdt_if cleared", irq_sys_wdt, '0');

        -- Disable the WDT and un-route its source.
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");
        wdt_irq_routed <= '0';

        -- GROUP 5c: watchdog RESET path and WDTRF.
        -- Enabled, interrupt enabled, routed to no hart: the timeout has nowhere to go.
        -- resetn_sys must pulse low and WDTRF must be standing afterwards, having
        -- survived the reset it records. Added 2026-09-14 (Y2) as the oracle for moving
        -- the flag off the resetn_wdt edge and onto mclk.
        report "=== GROUP 5c: watchdog reset ===" severity note;

        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");   -- retire any standing WDTRF
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("WDTRF clear before the reset case", rdw(0), '0');
        v1 := cnt_sys_reset;

        -- Let the unrouted watchdog time out
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");   -- en=1, cdiv=5, ie=1, unrouted
        wait for 120 * PERIOD;                                  -- past WDT_VAL(5) and the reset

        sb.check_true("an unrouted WDT timeout pulses resetn_sys low", cnt_sys_reset > v1);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("... and sets WDTRF (SR bit0)", rdw(0), '1');
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("... and the reset returns WDT_CR to its default", rdw(7 downto 0), x"00");

        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");   -- W1C retires it
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("a written 1 clears WDTRF", rdw(0), '0');

        -- Enabled with the interrupt OFF: the boot ROM's backstop. The route must not matter.
        v1 := cnt_sys_reset;
        wdt_irq_routed <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000094");   -- en=1, cdiv=5, ie=0
        wait for 120 * PERIOD;                                  -- past WDT_VAL(5) and the reset

        sb.check_true("an IE=0 WDT timeout pulses resetn_sys low", cnt_sys_reset > v1);
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("... and sets WDTRF (SR bit0)", rdw(0), '1');
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv("... and the reset returns WDT_CR to its default", rdw(7 downto 0), x"00");

        -- Disable for the failing case too, so one miss does not cascade into GROUP 5d.
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");
        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000001");   -- W1C retires it
        wdt_irq_routed <= '0';

        /* GROUP 5d: a MINIMUM-WIDTH select must land every WDT side effect.
           periph_regs runs with STROBE_HOLD = true here, and a held strobe is retired
           ASYNCHRONOUSLY while en_mem is high, so it is only as wide as the fabric holds
           the select. The MCU's arbiter drives a one-mclk select that self-clears on the
           very edge the slave captures, so the strobe rises and falls on the same edge
           and a consumer clocked elsewhere never samples it. clr_wdt_if is exactly such a
           consumer: it is read SYNCHRONOUSLY on clk_wdt. GROUP 5 (e) works around it with
           bus_write_hold and three cycles, which no chip-level access provides.
           Every access below is a plain single-cycle bus_write. */
        report "=== GROUP 5d: single-cycle select ===" severity note;

        wdt_irq_routed <= '1';                                  -- no reset: this group needs the chip up
        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000096");   -- en=1, cdiv=5, ie=1
        wait for 60 * PERIOD;                                   -- past WDT_VAL(5)
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_SR, rdw);
        sb.check_bit("GROUP5d: precondition, the timeout has set wdt_if", rdw(1), '1');

        clr_mon_arm <= '1';
        bus_write(clk, pbus, RegSlotSYS_WDT_SR, x"00000002");   -- ONE-cycle W1C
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

        -- The counter clear is a level into an ASYNCHRONOUS reset on clk_wdt, and the
        -- unlock a level into an asynchronous load of unlock_timer: neither can be caught
        -- by a simulator, which has no runt, but both are the same width and are pinned
        -- here so the widened level is not narrowed again by accident.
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

        bus_write(clk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
        bus_write(clk, pbus, RegSlotSYS_WDT_CR, x"00000000");   -- disable, inside the window
        bus_read(clk, pbus, read_data, RegSlotSYS_WDT_CR, rdw);
        sb.check_slv(
            "GROUP5d: a single-cycle password opens the unlock window " & "(WDT_CR takes the write)",
            rdw(7 downto 0),
            x"00");
        wdt_irq_routed <= '0';

        -- GROUP 6: clock tree activity.
        report "=== GROUP 6: clocks ===" severity note;

        -- All four clock outputs should be toggling at the reset defaults.
        v1 := cnt_mclk;
        r1 := cnt_smclk;
        v2 := cnt_hfxt;
        r2 := cnt_lfxt;
        wait for 60 * PERIOD;
        sb.check_true("mclk_out toggling",     cnt_mclk  > v1);
        sb.check_true("smclk_out toggling",    cnt_smclk > r1);
        sb.check_true("clk_hfxt_out toggling", cnt_hfxt  > v2);
        sb.check_true("clk_lfxt_out toggling", cnt_lfxt  > r2);

        -- mclk divide-by-2 (mclk_div = CLK_DIV_CR(2:0) = 001): mclk edges over a window should be about half the reference edges over the same window.
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000001");
        wait for 20 * PERIOD;                                 -- Let the divider settle.
        v1 := cnt_mclk;
        r1 := cnt_ref;
        wait for 200 * PERIOD;
        v2 := cnt_mclk - v1;
        r2 := cnt_ref - r1;
        sb.check_true("mclk divide-by-2 halves edge rate", abs(r2 - 2*v2) <= 4);
        bus_write(clk, pbus, RegSlotSYS_CLK_DIV_CR, x"00000000");

        -- Switch the mclk source to dco0 (mclk_sel=10) and confirm it keeps ticking.
        v1 := cnt_mclk;
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000002");           -- mclk_sel = dco0
        wait for 60 * PERIOD;
        sb.check_true("mclk still toggles on dco0 source", cnt_mclk > v1);
        bus_write(clk, pbus, RegSlotSYS_CLK_CR, x"00000000");           -- Back to hfxt.

        -- Final verdict: settle, print the scoreboard summary, then stop.
        wait for 1 us;
        sb.report_summary("SYSTEM TB");
        stop;
        wait;
    end process;

end architecture sim;
