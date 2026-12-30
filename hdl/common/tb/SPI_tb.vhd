-- VestaRV: SPI testbench
-- Tests registers, master and slave transfers, flags and interrupts
-- The bus clock must never stop, as on the chip, because status crosses into it

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;
use work.spi_bfm_pkg.all;

entity SPI_tb is
end entity SPI_tb;

architecture sim of SPI_tb is

    -- === Types and constants ===
    -- List of sweep settings
    type int_arr is array (natural range <>) of natural;

    -- Peripheral clock period
    constant PERIOD : time := 100 ns;

    -- SCK phase in slave mode, over four peripheral clocks; SCK_ASY drifts against the clock
    constant SCK_HALF : time := 450 ns;
    constant SCK_ASY  : time := 417 ns;

    -- === Signal declarations ===
    -- Clocks and reset; mem_per is the bus clock period, or zero to use smclk
    signal smclk       : std_logic := '0';
    signal clk_mem     : std_logic := '0';
    signal resetn      : std_logic := '0';
    signal mem_per     : time      := 0 ns;
    signal clk_mem_alt : std_logic := '0';

    -- SCK edge count, the first edge after a pause of gap_min, the last edge, and the bits sent
    signal sck_edges : natural := 0;
    signal gap_min   : time    := 2 * PERIOD;
    signal sck_start : time    := 0 ns;
    signal sck_last  : time    := 0 ns;
    signal mosi_bits : std_logic_vector(15 downto 0);

    -- Bits sent, taken at the falling edges, and the shortest time between two SCK edges while it is watched
    signal mosi_fall : std_logic_vector(15 downto 0);
    signal short_en  : std_logic := '0';
    signal sck_short : time      := time'high;

    -- Interrupts
    signal irq_tc : std_logic;
    signal irq_te : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- SPI pins
    signal cs_in       : std_logic := '1';
    signal sck_out     : std_logic;
    signal sck_dir     : std_logic;
    signal sck_ren     : std_logic;
    signal sck_ren_in  : std_logic := '0';
    signal mosi_out    : std_logic;
    signal mosi_dir    : std_logic;
    signal mosi_ren    : std_logic;
    signal mosi_ren_in : std_logic := '0';
    signal miso_in     : std_logic := '0';
    signal miso_out    : std_logic;
    signal miso_dir    : std_logic;
    signal miso_ren    : std_logic;
    signal miso_ren_in : std_logic := '0';

    -- Lines driven by the bench as an external master
    signal spie : spi_ext_master_t := SPI_EXT_MASTER_IDLE;

    -- Loopback: when high, MISO follows MOSI
    signal mloop    : std_logic := '0';
    signal miso_drv : std_logic := '0';

    -- Flash ports, not used
    signal rdata_flash     : word;
    signal disable_clk_cpu : std_logic;
    signal cs_flash_out    : std_logic;
    signal cs_flash_dir    : std_logic;
    signal cs_flash_ren    : std_logic;

    -- Monitor that notes whether the TX-empty flag ever sets while it is armed
    signal teif_mon_en  : std_logic := '0';
    signal teif_mon_hit : std_logic := '0';

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks, time limit and monitors ===
    time_limit("SPI_TB", 300 ms);

    -- Peripheral clock
    smclk   <= not smclk after PERIOD / 2;

    -- Catches a TX-empty flag that sets in the middle of a slave word
    teif_mon_proc : process(smclk)
    begin
        if rising_edge(smclk) then
            if teif_mon_en = '0' then
                teif_mon_hit <= '0';
            elsif irq_te = '1' then
                teif_mon_hit <= '1';
            end if;
        end if;
    end process teif_mon_proc;

    -- Register-bus clock
    clk_mem <= smclk when mem_per = 0 ns else clk_mem_alt;
    clock_gen_adjustable(clk_mem_alt, mem_per);

    -- Counts the edges of the SCK output
    sck_edges <= sck_edges + 1 when sck_out'event;

    -- Notes when a frame starts and collects the bits sent
    start_mon_proc : process
        variable last : time := 0 ns;
    begin
        wait on sck_out;
        if now - last > gap_min then
            sck_start <= now;
        end if;
        last     := now;
        sck_last <= now;
        if sck_out = '1' then
            mosi_bits <= mosi_out & mosi_bits(15 downto 1);
        end if;
    end process;

    -- Collects the bits at the falling edges and the shortest SCK phase
    short_mon_proc : process(sck_out, short_en)
        variable last : time := 0 ns;
    begin
        if short_en = '0' then
            sck_short <= time'high;
        elsif sck_out'event then
            sck_short <= minimum(sck_short, now - last);
        end if;
        if sck_out'event then
            last := now;
            if sck_out = '0' then
                mosi_fall <= mosi_out & mosi_fall(15 downto 1);
            end if;
        end if;
    end process;

    -- MISO loopback for master tests
    miso_in <= mosi_out when mloop = '1' else miso_drv;

    -- === Device under test ===
    -- SPI without extended memory
    dut : entity work.SPI
        -- Clock figures of this bench, close to the fastest slave SCK allowed
        generic map (
            ENABLE_EXTENDED_MEM => false,
            PCLK_HZ             => 10000000,
            SCK_SLAVE_MAX_HZ    => 1200000
        )
        port map (
            clk             => smclk,
            mclk            => '0',
            resetn          => resetn,
            irq_tc          => irq_tc,
            irq_te          => irq_te,
            clk_mem         => clk_mem,
            en_mem          => pbus.en_mem,
            wen             => pbus.wen,
            write_data      => pbus.write_data,
            read_data       => read_data,
            addr_periph     => pbus.addr_periph,
            cs_in           => cs_in,
            sck_in          => spie.sck,
            sck_out         => sck_out,
            sck_dir         => sck_dir,
            sck_ren         => sck_ren,
            sck_ren_in      => sck_ren_in,
            mosi_in         => spie.mosi,
            mosi_out        => mosi_out,
            mosi_dir        => mosi_dir,
            mosi_ren        => mosi_ren,
            mosi_ren_in     => mosi_ren_in,
            miso_in         => miso_in,
            miso_out        => miso_out,
            miso_dir        => miso_dir,
            miso_ren        => miso_ren,
            miso_ren_in     => miso_ren_in,
            en_mem_flash    => '1',
            clk_mem_flash   => '0',
            mab             => (others => '0'),
            rdata_flash     => rdata_flash,
            disable_clk_cpu => disable_clk_cpu,
            cs_flash_out    => cs_flash_out,
            cs_flash_dir    => cs_flash_dir,
            cs_flash_ren    => cs_flash_ren
        );

    -- === Test sequence ===
    -- Main test
    stim_proc : process
        variable rdw : std_logic_vector(31 downto 0);

        -- Received words with mixed bits, so that a slip by one bit shows
        type slave_word_arr is array (0 to 1) of std_logic_vector(31 downto 0);
        constant SLAVE_WORDS : slave_word_arr := (x"C3A55A3C", x"0F7E81F0");

        -- Clock dividers, frame length, time step, SCK edges and first check of the sweeps
        constant BR_C    : int_arr := (0, 1, 6);
        variable ok      : boolean;
        variable frame   : time;
        variable step    : time;
        variable edges   : natural;
        variable checks0 : natural;

        -- Checks one step of a sweep and prints only a failure
        procedure swept(
            ok   : boolean;
            k    : integer;
            i    : integer;
            d    : integer;
            what : string) is
        begin
            sb.check(
                ok,
                "ratio " & integer'image(k) & " divider " & integer'image(i) & " step " & integer'image(d)
                    & ": " & what);
        end procedure;

        -- Checks that a sweep has made checks
        procedure check_sweep_ran(tag : in string) is
        begin
            sb.check_true(
                tag & ": " & integer'image(sb.checks - checks0) & " swept checks",
                sb.checks > checks0);
        end procedure;

        -- Control word of an enabled master with a clock divider
        function master_cr(br : natural) return std_logic_vector is
        begin
            return x"00000080" or std_logic_vector(to_unsigned(br * 2 ** SPIBR_LSB, 32));
        end function;

        -- Sets the length of a frame, with its launch and return to idle
        procedure set_frame(br : in natural) is
        begin
            frame := 18 * (br + 1) * PERIOD;
        end procedure;

        -- Sets the bus clock from faster to slower than smclk, never a whole ratio
        procedure set_ratio(k : natural) is
        begin
            mem_per <= (PERIOD / 8) * 2 ** k + 200 ps;
            wait for 10 * PERIOD;
            step := maximum(PERIOD, mem_per) / 3;
        end procedure;

        -- Reads SR on every bus clock until BUSY is 0
        procedure hold_sr_until_idle(ok : out boolean) is
            variable limit : time;
        begin
            pbus.addr_periph <= std_logic_vector(to_unsigned(RegSlotSPIxSR, 6));
            pbus.en_mem      <= '0';
            ok    := false;
            limit := now + 4 * frame + 30 * step;
            while now < limit loop
                wait until clk_mem = '1';
                wait until clk_mem = '0';
                if read_data(2) = '0' then
                    ok := true;
                    exit;
                end if;
            end loop;
            pbus.en_mem <= '1';
        end procedure;

        -- One loopback frame, which brings the baud counter to the new divider
        procedure warm_up(
            k : natural;
            i : natural) is
            variable d  : std_logic_vector(31 downto 0);
            variable ok : boolean;
        begin
            bus_write(clk_mem, pbus, RegSlotSPIxTX, x"0000005B");
            frame := 2 * frame + 600 * PERIOD;
            hold_sr_until_idle(ok);
            frame := (frame - 600 * PERIOD) / 2;
            wait for frame + 8 * step;
            bus_read(clk_mem, pbus, read_data, RegSlotSPIxRX, d);
            swept(ok and d = x"0000005B", k, i, 0, "the warm-up frame reads back");
        end procedure;

        -- Waits until the master is no longer busy
        procedure wait_master_done is
            variable s : std_logic_vector(31 downto 0);
            variable guard : natural := 0;
        begin
            loop
                bus_read(smclk, pbus, read_data, RegSlotSPIxSR, s);
                exit when s(2) = '0';
                guard := guard + 1;
                exit when guard > 200;
            end loop;
        end procedure;

        -- One master transfer in loopback, to set the flags
        procedure arm_flags(d : in std_logic_vector(7 downto 0)) is
        begin
            bus_write(smclk, pbus, RegSlotSPIxTX, x"000000" & d);
            wait_master_done;
        end procedure;

        -- Group 1: reset values and pad directions
        procedure test_reset_values is
        begin
            report "=== GROUP 1: reset & defaults ===" severity note;
            bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
            sb.check_slv("CR resets to 0", rdw(19 downto 0), (19 downto 0 => '0'));
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_slv("SR resets to 0", rdw(2 downto 0), "000");
            bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
            sb.check_slv("TX resets to 0", rdw, x"00000000");

            sb.check_bit("master drives SCK dir", sck_dir, '1');
            sb.check_bit("master drives MOSI dir", mosi_dir, '1');
            sb.check_bit("MISO tri-stated (master)", miso_dir, '0');
            sb.check_bit("irq_tc low at reset", irq_tc, '0');
            sb.check_bit("irq_te low at reset", irq_te, '0');

            sck_ren_in <= '1';
            mosi_ren_in <= '1';
            miso_ren_in <= '1';
            wait for 1 ns;
            sb.check_bit("sck_ren passthrough",  sck_ren,  '1');
            sb.check_bit("mosi_ren passthrough", mosi_ren, '1');
            sb.check_bit("miso_ren passthrough", miso_ren, '1');
            sck_ren_in <= '0';
            mosi_ren_in <= '0';
            miso_ren_in <= '0';
        end procedure;

        -- Group 2: control register
        procedure test_control_register is
        begin
            report "=== GROUP 2: control register ===" severity note;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"000ABCDE");
            bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
            sb.check_slv("CR 20-bit readback", rdw(19 downto 0), x"ABCDE");
            sb.check_slv("CR upper bits read 0", rdw(31 downto 20), x"000");
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
        end procedure;

        -- Group 3: 8-bit master transfer in loopback
        procedure test_master_byte is
        begin
            report "=== GROUP 3: master 8-bit ===" severity note;
            mloop <= '1';
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000080");
            sb.check_bit("SCK idles low (CPOL=0)", sck_out, '0');

            bus_write(smclk, pbus, RegSlotSPIxTX, x"000000A5");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("busy asserted during transfer", rdw(2), '1');

            wait_master_done;
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("TX-complete flag set",  rdw(1), '1');
            sb.check_bit("TX-empty flag set",     rdw(0), '1');
            sb.check_bit("busy cleared at end",   rdw(2), '0');
            bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
            sb.check_slv("TX readback 0xA5", rdw(7 downto 0), x"A5");
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv("RX == TX via loopback (0xA5)", rdw(7 downto 0), x"A5");
        end procedure;

        -- Group 4: 16-bit and 32-bit master transfers in loopback
        procedure test_master_words is
        begin
            report "=== GROUP 4: master 16/32-bit ===" severity note;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000084");
            bus_write(smclk, pbus, RegSlotSPIxTX, x"00001234");
            wait_master_done;
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv("RX == TX 16-bit (0x1234)", rdw(15 downto 0), x"1234");

            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000088");
            bus_write(smclk, pbus, RegSlotSPIxTX, x"DEADBEEF");
            wait_master_done;
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv("RX == TX 32-bit (0xDEADBEEF)", rdw, x"DEADBEEF");
        end procedure;

        -- Group 5: MSB first
        procedure test_msb_first is
        begin
            report "=== GROUP 5: MSB-first ===" severity note;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"000000C0");
            bus_write(smclk, pbus, RegSlotSPIxTX, x"0000005A");
            wait_master_done;
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv("RX == TX MSB-first (0x5A)", rdw(7 downto 0), x"5A");
        end procedure;

        -- Group 6: SCK idle level
        procedure test_clock_polarity is
        begin
            report "=== GROUP 6: CPOL ===" severity note;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000082");
            wait for 4 * PERIOD;
            sb.check_bit("SCK idles high (CPOL=1)", sck_out, '1');
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000080");
            wait for 4 * PERIOD;
            sb.check_bit("SCK idles low (CPOL=0)", sck_out, '0');
        end procedure;

        -- Group 7: interrupts and how their flags clear
        procedure test_interrupts is
        begin
            report "=== GROUP 7: interrupts ===" severity note;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"000000B0");
            bus_write(smclk, pbus, RegSlotSPIxTX, x"00000077");
            wait_master_done;
            sb.check_bit("irq_tc asserted (TCIF & TCIE)", irq_tc, '1');
            sb.check_bit("irq_te asserted (TEIF & TEIE)", irq_te, '1');

            -- Reading RX clears the TC flag
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_bit("irq_tc cleared by RX read", irq_tc, '0');

            -- A write that ends before the clock edge does not clear the TE flag
            bus_write_glitch(smclk, pbus, RegSlotSPIxSR, x"00000001", PERIOD / 4);
            wait for 4 * PERIOD;
            sb.check_bit("a write glitch does not clear the TX-empty flag", irq_te, '1');

            -- Writing a 1 clears the TE flag
            bus_write(smclk, pbus, RegSlotSPIxSR, x"00000001");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("TX-empty flag cleared", rdw(0), '0');
            sb.check_bit("irq_te cleared", irq_te, '0');

            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
            mloop <= '0';
        end procedure;

        -- Group 8: slave receive
        procedure test_slave_receive is
        begin
            report "=== GROUP 8: slave receive ===" severity note;
            cs_in <= '1';
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00040080");
            sb.check_bit("MISO dir input while deselected", miso_dir, '0');

            cs_in <= '0';
            wait for PERIOD;
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("slave busy while CS low", rdw(2), '1');
            sb.check_bit("MISO driven while selected", miso_dir, '1');

            spi_ext_send_byte(spie, x"3C", SCK_HALF);
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("slave TX-complete flag set", rdw(1), '1');
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv("slave received 0x3C", rdw(7 downto 0), x"3C");

            cs_in <= '1';
            wait for PERIOD;
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("slave not busy while CS high", rdw(2), '0');
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
        end procedure;

        -- Group 9: TX byte lanes and side effects of an access
        procedure test_access_effects is
        begin
            report "=== GROUP 9: lanes, unimplemented bits, access side effects ===" severity note;
            mloop <= '1';
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000080");

            -- TX byte lanes
            arm_flags(x"00");
            bus_write(smclk, pbus, RegSlotSPIxTX, x"00000000");
            wait_master_done;
            bus_write_lanes(smclk, pbus, RegSlotSPIxTX, "1110", x"FFFFFF11");
            wait_master_done;
            bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
            sb.check_slv("TX lane 0 alone moves bits 7:0", rdw, x"00000011");
            bus_write_lanes(smclk, pbus, RegSlotSPIxTX, "1011", x"FF22FFFF");
            wait_master_done;
            bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
            sb.check_slv("TX lane 2 alone moves bits 23:16", rdw, x"00220011");
            bus_write_lanes(smclk, pbus, RegSlotSPIxTX, "0111", x"33FFFFFF");
            wait_master_done;
            bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
            sb.check_slv("TX lane 3 alone moves bits 31:24", rdw, x"33220011");

            -- A write to RX clears the TC flag, as a read does
            arm_flags(x"6B");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("TC flag set before the RX write", rdw(1), '1');
            bus_write(smclk, pbus, RegSlotSPIxRX, x"00000000");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("a WRITE to RX clears the TC flag too", rdw(1), '0');
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv("RX is read-only: the write stored nothing", rdw(7 downto 0), x"6B");

            -- Flags clear only through byte lane 0, and BUSY ignores writes
            arm_flags(x"7C");
            bus_write_lanes(smclk, pbus, RegSlotSPIxSR, "1101", x"00000002");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("SR write without lane 0 does not clear TC", rdw(1), '1');
            bus_write_lanes(smclk, pbus, RegSlotSPIxSR, "1110", x"00000004");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("writing SPIBUSY is inert", rdw(1), '1');
            bus_write_lanes(smclk, pbus, RegSlotSPIxSR, "1110", x"00000003");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("SR lane-0 write clears TC", rdw(1), '0');
            sb.check_bit("SR lane-0 write clears TE", rdw(0), '0');

            -- Leave the peripheral disabled
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
            mloop <= '0';
        end procedure;

        -- Group 9: control register lanes and unused registers
        procedure test_control_lanes is
        begin
            bus_write_lanes(smclk, pbus, RegSlotSPIxCR, "1110", x"FFFFFF5A");
            bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
            sb.check_slv("CR lane 0 alone moves bits 7:0", rdw, x"0000005A");
            bus_write_lanes(smclk, pbus, RegSlotSPIxCR, "1101", x"FFFFA5FF");
            bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
            sb.check_slv("CR lane 1 alone moves bits 15:8", rdw, x"0000A55A");
            bus_write_lanes(smclk, pbus, RegSlotSPIxCR, "1011", x"FFFDFFFF");
            bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
            sb.check_slv("CR lane 2 moves only bits 19:16", rdw, x"000DA55A");
            bus_write_lanes(smclk, pbus, RegSlotSPIxCR, "0111", x"FFFFFFFF");
            bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
            sb.check_slv("CR lane 3 holds no CR bit", rdw, x"000DA55A");
            bus_write(smclk, pbus, RegSlotSPIxCR, x"FFFFFFFF");
            bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
            sb.check_slv("CR implements exactly bits 19:0", rdw, x"000FFFFF");
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");

            -- The flash offset register does not exist without extended memory
            bus_read(smclk, pbus, read_data, RegSlotSPIxFOS, rdw);
            sb.check_slv("FOS reads 0 without extended memory", rdw, x"00000000");
            bus_write(smclk, pbus, RegSlotSPIxFOS, x"00ABCDEF");
            bus_read(smclk, pbus, read_data, RegSlotSPIxFOS, rdw);
            sb.check_slv("FOS still reads 0 after a write", rdw, x"00000000");

            -- An unused slot reads 0
            bus_read(smclk, pbus, read_data, 17, rdw);
            sb.check_slv("an unmapped slot reads 0", rdw, x"00000000");
        end procedure;

        -- Selects the peripheral as 32-bit slave, with the TX-empty interrupt on to show the flag
        procedure select_slave is
        begin
            cs_in <= '1';
            spie  <= SPI_EXT_MASTER_IDLE;
            wait for PERIOD;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00040098");
        end procedure;

        -- Sends a word to the slave and checks its flags before, during and after it
        procedure check_slave_word(
            w    : in natural;
            word : in std_logic_vector(31 downto 0)) is
            constant TAG : string := "GROUP10 word " & integer'image(w);
        begin
            -- The first bit ends the gap between words, so the flag can be cleared
            spi_ext_send_bit(spie, word(0), SCK_ASY);
            sb.check_bit(TAG & ": irq_te still high one bit into the word", irq_te, '1');
            bus_write_glitch(smclk, pbus, RegSlotSPIxSR, x"00000001", PERIOD / 4);
            wait for 1 ns;
            sb.check_bit(TAG & ": a write glitch does not clear TEIF", irq_te, '1');
            bus_write(smclk, pbus, RegSlotSPIxSR, x"00000001");
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit(TAG & ": TEIF cleared one bit into the word", rdw(0), '0');
            sb.check_bit(TAG & ": irq_te low one bit into the word", irq_te, '0');

            -- The monitor is armed from the second bit to one bit before the end
            teif_mon_en <= '1';
            wait until smclk = '1';
            wait until smclk = '0';
            for b in 1 to 30 loop
                spi_ext_send_bit(spie, word(b), SCK_ASY);
            end loop;
            wait until smclk = '1';
            sb.check_bit(
                TAG & ": TEIF never set across bits 1 to 30, carries at 8, 16 and 24",
                teif_mon_hit,
                '0');
            teif_mon_en <= '0';
            wait until smclk = '0';

            -- The last bit ends the word, so the flag must set
            spi_ext_send_bit(spie, word(31), SCK_ASY);
            wait for 8 * PERIOD;
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit(TAG & ": TEIF set at the end of the word", rdw(0), '1');
            sb.check_bit(TAG & ": TCIF set at the end of the word", rdw(1), '1');
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv(TAG & ": slave received the word", rdw, word);
        end procedure;

        -- Group 10: the TX-empty flag never sets in the middle of a 32-bit slave word
        procedure test_slave_word_flags is
        begin
            report "=== GROUP 10: slave 32-bit, async SCK, TEIF never mid-word ===" severity note;
            select_slave;
            cs_in <= '0';
            wait for PERIOD;
            for w in SLAVE_WORDS'range loop
                check_slave_word(w, SLAVE_WORDS(w));

                -- Clear both flags and shift the phase of the next word
                bus_write(smclk, pbus, RegSlotSPIxSR, x"00000003");
                wait for 23 ns;
            end loop;
            cs_in <= '1';
            wait for PERIOD;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
        end procedure;

        -- Group 11: slave transmit, with each MISO bit ready by the trailing edge
        procedure test_slave_transmit is
            constant TX_WORD   : std_logic_vector(31 downto 0) := x"5AC33C5A";
            variable miso_bit  : std_logic;
            variable miso_seen : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 11: slave transmit, MISO launched from the SCK edge ===" severity note;
            select_slave;
            bus_write(smclk, pbus, RegSlotSPIxTX, TX_WORD);
            cs_in <= '0';
            wait for PERIOD;

            -- Send one word while recording MISO
            for b in 0 to 31 loop
                spi_ext_xfer_bit(spie, SLAVE_WORDS(0)(b), SCK_ASY, miso_out, miso_bit);
                miso_seen(b) := miso_bit;
            end loop;
            wait for 8 * PERIOD;
            sb.check_slv("GROUP11: MISO stream matches the transmit word", miso_seen, TX_WORD);
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("GROUP11: TCIF set at the end of the word", rdw(1), '1');

            -- RX last, because reading it clears the TC flag
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv("GROUP11: the same transfer still receives the word", rdw, SLAVE_WORDS(0));

            cs_in <= '1';
            wait for PERIOD;
            bus_write(smclk, pbus, RegSlotSPIxSR, x"00000003");
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
        end procedure;

        -- Group 12: BUSY covers each frame, for TX writes around the end of the last one
        procedure test_write_at_frame_end is
        begin
            report "=== GROUP 12: a TX write on every cycle around the end of a frame ===" severity note;
            checks0 := sb.checks;
            cs_in   <= '1';
            mloop   <= '1';
            for k in 0 to 9 loop
                set_ratio(k);
                for i in BR_C'range loop
                    bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(BR_C(i)));
                    set_frame(BR_C(i));
                    warm_up(k, i);
                    for d in -12 to 12 loop
                        edges := sck_edges;
                        bus_write(clk_mem, pbus, RegSlotSPIxTX, x"000000A5");
                        if frame + d * step > 0 ns then
                            wait for frame + d * step;
                        end if;
                        bus_write(clk_mem, pbus, RegSlotSPIxTX, x"0000003C");
                        hold_sr_until_idle(ok);
                        swept(ok, k, i, d, "BUSY ends");
                        swept(sck_edges = edges + 32, k, i, d, "both frames have run when BUSY reads 0");
                        wait for 2 * frame + 8 * step;
                        swept(sck_edges = edges + 32, k, i, d, "two writes send two frames");
                    end loop;
                end loop;
            end loop;
            check_sweep_ran("GROUP12");
        end procedure;

        -- Group 13: with CPHA set and no divider, SCK starts as soon as the word is taken
        procedure test_launch_delay is
            constant CPHA_BIT : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(2 ** SPICPHA_LSB, 32));
            variable t_wr     : time;
        begin
            report "=== GROUP 13: a TX write reaches the framer after two SMCLK edges ===" severity note;
            checks0 := sb.checks;
            for k in 0 to 9 loop
                set_ratio(k);
                bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(0) or CPHA_BIT);
                set_frame(0);
                warm_up(k, 0);
                for d in 1 to 10 loop
                    wait for 4 * PERIOD;
                    bus_write(clk_mem, pbus, RegSlotSPIxTX, x"000000A5");
                    t_wr := now - mem_per / 2;
                    hold_sr_until_idle(ok);
                    swept(
                        sck_start - t_wr > PERIOD and sck_start - t_wr < 3 * PERIOD,
                        k,
                        0,
                        d,
                        "the first SCK edge comes after two SMCLK edges, not " & time'image(sck_start - t_wr));
                end loop;
            end loop;
            check_sweep_ran("GROUP13");
        end procedure;

        -- Two frames across a divider change, written after the TX-empty flag or after BUSY clears
        procedure change_divider(
            k          : in natural;
            i          : in natural;
            br_old     : in natural;
            br_new     : in natural;
            after_busy : in boolean) is
            constant M     : natural := boolean'pos(after_busy);
            variable limit : time;
        begin
            bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(br_old));
            set_frame(maximum(br_old, br_new));
            warm_up(k, i);
            bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(br_new));
            bus_write(clk_mem, pbus, RegSlotSPIxSR, x"00000003");
            gap_min <= 2 * (br_new + 1) * PERIOD;
            edges   := sck_edges;

            -- First frame
            bus_write(clk_mem, pbus, RegSlotSPIxTX, x"000000A5");
            if after_busy then
                hold_sr_until_idle(ok);
                swept(ok and sck_edges = edges + 16, k, i, M, "BUSY covers the first frame");
            else
                limit := now + 4 * frame + 30 * step;
                loop
                    bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, rdw);
                    exit when rdw(0) = '1' or now > limit;
                    swept(rdw(2) = '1' or sck_edges >= edges + 16, k, i, M, "BUSY has no gap in the first frame");
                end loop;
                swept(rdw(0) = '1', k, i, M, "SPITEIF comes");
            end if;

            -- Second frame
            bus_write(clk_mem, pbus, RegSlotSPIxTX, x"0000003C");
            hold_sr_until_idle(ok);
            swept(ok and sck_edges = edges + 32, k, i, M, "BUSY covers the second frame");
            swept(mosi_bits = x"3CA5", k, i, M, "both words are sent once and in order");
            if not after_busy and mem_per <= PERIOD then
                swept(
                    sck_last - sck_start = 31 * (br_new + 1) * PERIOD,
                    k,
                    i,
                    M,
                    "two queued frames have no gap, SCK runs for " & time'image(sck_last - sck_start));
            end if;
            wait for 2 * frame + 8 * step;
            swept(sck_edges = edges + 32, k, i, M, "no third frame");
        end procedure;

        -- Group 14: two frames after a divider change; the first still waits for the old count
        procedure test_divider_change is
            constant BR_OLD : int_arr := (6, 0, 255, 0);
            constant BR_NEW : int_arr := (0, 6, 0, 40);
        begin
            report "=== GROUP 14: the first two frames after a divider change ===" severity note;
            checks0 := sb.checks;
            for k in 0 to 9 loop
                set_ratio(k);
                for i in BR_OLD'range loop
                    change_divider(k, i, BR_OLD(i), BR_NEW(i), after_busy => false);
                    change_divider(k, i, BR_OLD(i), BR_NEW(i), after_busy => true);
                end loop;
            end loop;
            check_sweep_ran("GROUP14");
        end procedure;

        -- Group 15: a word written right after the TX-empty flag is always sent
        procedure test_write_after_empty is
            variable limit : time;
        begin
            report "=== GROUP 15: a TX write right after SPITEIF ===" severity note;
            checks0 := sb.checks;
            for k in 0 to 9 loop
                set_ratio(k);
                for i in BR_C'range loop
                    bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(BR_C(i)));
                    set_frame(BR_C(i));
                    edges := sck_edges;
                    for d in 1 to 4 loop
                        bus_write(clk_mem, pbus, RegSlotSPIxSR, x"00000001");
                        bus_write(clk_mem, pbus, RegSlotSPIxTX, std_logic_vector(to_unsigned(16#50# + d, 32)));
                        limit := now + 4 * frame + 30 * step;
                        loop
                            bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, rdw);
                            exit when rdw(0) = '1' or now > limit;
                        end loop;
                        swept(rdw(0) = '1', k, i, d, "SPITEIF comes");
                    end loop;
                    hold_sr_until_idle(ok);
                    wait for 2 * frame + 8 * step;
                    swept(sck_edges = edges + 64, k, i, 0, "every word is sent");
                end loop;
            end loop;
            check_sweep_ran("GROUP15");
        end procedure;

        -- Two frames as master, up to the last SCK edge
        procedure master_two_frames is
        begin
            edges := sck_edges + 32;
            bus_write(clk_mem, pbus, RegSlotSPIxTX, x"000000A5");
            wait for frame / 4;
            bus_write(clk_mem, pbus, RegSlotSPIxTX, x"0000003C");
            wait until sck_edges = edges;
        end procedure;

        -- The same two frames as slave
        procedure slave_two_frames is
            constant LAST : std_logic_vector(7 downto 0) := x"3C";
        begin
            spi_ext_send_byte(spie, x"A5", SCK_HALF);
            for b in 0 to 6 loop
                spi_ext_send_bit(spie, LAST(b), SCK_HALF);
            end loop;
            spie.mosi <= LAST(7);
            wait for SCK_HALF;
            spie.sck <= '1';
            wait for SCK_HALF;
            spie.sck <= '0';
        end procedure;

        -- Group 16: RX reads around the end of a frame; the TC flag must match the frame read
        procedure test_read_at_frame_end is
            constant SLAVE_CR : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(2 ** SPISM_LSB, 32));
            variable sr       : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 16: an RX read on every cycle around the end of a frame ===" severity note;
            checks0 := sb.checks;
            bus_write(clk_mem, pbus, RegSlotSPIxSR, x"00000003");

            -- Master, then slave
            for m in 0 to 1 loop
                for k in 0 to 5 loop
                    set_ratio(k);
                    bus_write(clk_mem, pbus, RegSlotSPIxCR, x"00000000");
                    if m = 0 then
                        cs_in <= '1';
                        bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(15));
                    else
                        cs_in <= '0';
                        bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(15) or SLAVE_CR);
                    end if;
                    frame := 16 * 16 * PERIOD;
                    for d in -4 to 24 loop
                        if m = 0 then
                            master_two_frames;
                        else
                            slave_two_frames;
                        end if;
                        if d > 0 then
                            wait for d * step;
                        end if;
                        bus_read(clk_mem, pbus, read_data, RegSlotSPIxRX, rdw);
                        swept(rdw = x"000000A5" or rdw = x"0000003C", k, m, d, "a whole frame is read");
                        wait for 8 * PERIOD + 12 * step;
                        bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, sr);
                        swept((sr(1) = '1') = (rdw = x"000000A5"), k, m, d, "SPITCIF against the frame read");
                        bus_read(clk_mem, pbus, read_data, RegSlotSPIxRX, rdw);
                        swept(rdw = x"0000003C", k, m, d, "the second frame is read");
                        wait for 12 * step;
                        bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, sr);
                        swept(sr(1) = '0', k, m, d, "reading it clears SPITCIF");
                    end loop;
                end loop;
            end loop;
            check_sweep_ran("GROUP16");

            -- Leaving slave mode clears the flag
            spi_ext_send_byte(spie, x"A5", SCK_HALF);
            wait for 12 * step;
            bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("GROUP16: SPITCIF is set", rdw(1), '1');
            bus_write(clk_mem, pbus, RegSlotSPIxCR, x"00000080");
            bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit("GROUP16: a change of SPISM clears SPITCIF", rdw(1), '0');
            cs_in <= '1';
        end procedure;

        -- Group 19: BUSY has no gap at a launch, with the bus clock moved over the falling smclk edge in small steps
        procedure test_busy_at_launch is
            constant SLIDE : time := 100 ps;
        begin
            report "=== GROUP 19: BUSY while a frame starts ===" severity note;
            checks0 := sb.checks;
            step    := PERIOD / 3;
            for i in BR_C'range loop
                set_frame(BR_C(i));
                for d in 0 to 40 loop
                    -- Both changes of the clock are made while smclk is low
                    wait until smclk = '0';
                    mem_per <= 0 ns;
                    wait for 2 * PERIOD + d * SLIDE;
                    mem_per <= PERIOD;
                    bus_write(clk_mem, pbus, RegSlotSPIxCR, master_cr(BR_C(i)));
                    wait for 10 * PERIOD;
                    edges := sck_edges;
                    bus_write(clk_mem, pbus, RegSlotSPIxTX, x"000000A5");
                    hold_sr_until_idle(ok);
                    swept(ok and sck_edges = edges + 16, 0, i, d, "BUSY covers the start of the frame");
                    wait for 2 * frame;
                end loop;
            end loop;
            check_sweep_ran("GROUP19");
        end procedure;

        -- Checks one word that the slave exchanged in group 17
        procedure check_polarity_word(
            p    : in natural;
            w    : in natural;
            miso : in std_logic_vector(31 downto 0);
            sent : in std_logic_vector(31 downto 0)) is
            constant TAG : string := "GROUP17 CPOL " & integer'image(p) & " word " & integer'image(w);
        begin
            sb.check_slv(TAG & ": MISO carries the transmit word", miso, sent);
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit(TAG & ": TCIF set at the end of the word", rdw(1), '1');
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv(TAG & ": slave received the word", rdw, SLAVE_WORDS(w));
        end procedure;

        -- Group 17: slave with both idle levels of SCK; a slave supports only CPHA = 1
        procedure test_slave_clock_polarity is
            constant TX_WORD   : std_logic_vector(31 downto 0) := x"5AC33C5A";
            constant CPHA_BIT  : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(2 ** SPICPHA_LSB, 32));
            constant CPOL_BIT  : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(2 ** SPICPOL_LSB, 32));
            variable cpol      : std_logic;
            variable cr        : std_logic_vector(31 downto 0);
            variable miso_bit  : std_logic;
            variable miso_seen : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 17: slave with CPOL 0 and 1, CPHA 1 ===" severity note;
            for p in 0 to 1 loop
                -- Bring SCK to its idle level, then select the slave with 32-bit words
                cpol     := '0' when p = 0 else '1';
                cr       := x"00040088" or CPHA_BIT;
                if cpol = '1' then
                    cr := cr or CPOL_BIT;
                end if;
                spie.sck <= cpol;
                wait for 8 * PERIOD;
                bus_write(smclk, pbus, RegSlotSPIxCR, cr);
                bus_write(smclk, pbus, RegSlotSPIxSR, x"00000003");
                bus_write(smclk, pbus, RegSlotSPIxTX, TX_WORD);
                cs_in <= '0';
                wait for 8 * PERIOD;

                -- Two words, so that the bit count must also come back to its start
                for w in SLAVE_WORDS'range loop
                    for b in 0 to 31 loop
                        spi_ext_cpha1_bit(spie, cpol, SLAVE_WORDS(w)(b), SCK_ASY, miso_out, miso_bit);
                        miso_seen(b) := miso_bit;
                    end loop;
                    wait for 8 * PERIOD;
                    check_polarity_word(p, w, miso_seen, TX_WORD);
                end loop;
                cs_in <= '1';
                wait for 8 * PERIOD;
            end loop;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
            spie <= SPI_EXT_MASTER_IDLE;
        end procedure;

        -- Checks the SCK edges and the bits of a master in one mode, from the edge count before the transfer
        procedure check_master_clock(
            tag    : in string;
            mode   : in natural;
            edges0 : in natural;
            bits   : in std_logic_vector) is
            variable seen : std_logic_vector(15 downto 0);
        begin
            seen := mosi_bits when mode = 0 or mode = 3 else mosi_fall;
            sb.check_true(
                tag & ": " & integer'image(sck_edges - edges0) & " SCK edges",
                sck_edges - edges0 = 2 * bits'length);
            sb.check_true(tag & ": shortest SCK phase " & time'image(sck_short), sck_short > PERIOD / 2);
            sb.check_slv(tag & ": MOSI at the sampling edges", seen(15 downto 16 - bits'length), bits);
        end procedure;

        -- Group 18: SCK of the master in all four modes
        procedure test_master_clock_modes is
            constant SLOW : natural := 7;
            variable cr   : std_logic_vector(31 downto 0);
            variable cpol : std_logic;
        begin
            report "=== GROUP 18: master SCK with CPOL and CPHA 0 and 1 ===" severity note;
            -- The word that the slave had waiting goes out first
            bus_write(smclk, pbus, RegSlotSPIxCR, master_cr(0));
            wait for 80 * PERIOD;
            for mode in 0 to 3 loop
                -- Two words back to back
                cr   := master_cr(0) or std_logic_vector(to_unsigned(mode, 32));
                cpol := cr(SPICPOL_LSB);
                bus_write(smclk, pbus, RegSlotSPIxCR, cr);
                wait for 4 * PERIOD;
                sb.check_bit("GROUP18 mode " & integer'image(mode) & ": SCK idle level", sck_out, cpol);
                edges    := sck_edges;
                short_en <= '1';
                bus_write(smclk, pbus, RegSlotSPIxTX, x"000000A6");
                wait for 10 * PERIOD;
                bus_write(smclk, pbus, RegSlotSPIxTX, x"00000035");
                wait for 50 * PERIOD;
                check_master_clock("GROUP18 mode " & integer'image(mode) & " two words", mode, edges, x"35A6");
                sb.check_bit("GROUP18 mode " & integer'image(mode) & ": SCK idle at the end", sck_out, cpol);
                short_en <= '0';

                -- Disabled in the first SCK phase, with a second word waiting
                cr := master_cr(SLOW) or std_logic_vector(to_unsigned(mode, 32));
                bus_write(smclk, pbus, RegSlotSPIxCR, cr);
                bus_write(smclk, pbus, RegSlotSPIxTX, x"000000FF");
                wait on sck_out for 40 * PERIOD;
                wait for (SLOW + 2) * PERIOD;
                bus_write(smclk, pbus, RegSlotSPIxTX, x"000000C5");
                wait until sck_out = not cpol for 40 * PERIOD;
                bus_write(smclk, pbus, RegSlotSPIxCR, cr and not x"00000080");
                wait for PERIOD;
                sb.check_bit("GROUP18 mode " & integer'image(mode) & ": SCK idle when disabled", sck_out, cpol);

                -- The waiting word goes out after the next enable
                edges    := sck_edges;
                short_en <= '1';
                bus_write(smclk, pbus, RegSlotSPIxCR, cr);
                wait for 20 * (SLOW + 1) * PERIOD;
                check_master_clock("GROUP18 mode " & integer'image(mode) & " after a disable", mode, edges, x"C5");
                short_en <= '0';
            end loop;
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
        end procedure;

    begin
        -- Reset
        pbus  <= PERIPH_BUS_IDLE;
        spie  <= SPI_EXT_MASTER_IDLE;
        cs_in <= '1';
        mloop <= '0';
        reset_pulse(resetn, PERIOD, 4, 4);

        -- Tests; most need the settings that the one before leaves
        test_reset_values;
        test_control_register;
        test_master_byte;
        test_master_words;
        test_msb_first;
        test_clock_polarity;
        test_interrupts;
        test_slave_receive;
        test_access_effects;
        test_control_lanes;
        test_slave_word_flags;
        test_slave_transmit;

        -- Sweeps over many ratios of the bus clock and smclk
        test_write_at_frame_end;
        test_launch_delay;
        test_divider_change;
        test_write_after_empty;
        test_read_at_frame_end;
        test_busy_at_launch;

        -- Back to one clock
        mem_per <= 0 ns;
        mloop   <= '0';
        wait for 10 * PERIOD;
        test_slave_clock_polarity;
        test_master_clock_modes;

        -- Final verdict
        wait for 1 us;
        sb.finish("SPI_TB");
        wait;
    end process;

end architecture sim;
