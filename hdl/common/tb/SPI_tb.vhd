-- VestaRV: SPI testbench
-- standalone self-checking testbench for the SPI peripheral in its base configuration (ENABLE_EXTENDED_MEM = false), with the flash-side ports tied off inactive.
-- Coverage: register read/write, master transfers at 8/16/32 bits checked by MISO-driven-from-MOSI loopback, MSB-first and LSB-first ordering, CPOL idle level, busy/TC/TE flags with their interrupt lines and clear paths, a basic slave-mode receive, a 32-bit slave receive at an asynchronous SCK ratio, and a 32-bit slave TRANSMIT graded on the MISO bits an external master would latch.
-- GROUPS 1 to 11 all pass on the sck_slave-clocked slave and on the oversampled one alike, at the SCK rates this file now drives: the extended bench was run green on the pin-clocked RTL first, and GROUP 11's expected MISO stream is that run's recording.
-- Support packages: periph_tb_pkg (scoreboard and register-bus BFM) and spi_bfm_pkg (external-master byte driver).
-- One free-running smclk drives both the SPI core and the register bus.
-- clk_mem must FREE-RUN here, as it does in the integration: MCU.vhd wires every peripheral's ClkMem to the ungated mclk, and SR and RX are carried into that domain by work.sync chains a gated clock would starve. The gated form this bench used until 2026-09-15 advanced clk_mem once per access and is not a shape the chip ever presents.
-- Bus contract: en_mem and the per-lane wen are active-low, SR and RX return a clk_mem copy captured by periph_regs' read register on the rising clk_mem edge of the access, and reading RX also clears the transmit-complete flag.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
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

    constant PERIOD   : time := 100 ns;     -- smclk period
    /* Slave SCK phase time. The BFM spends three phases per bit (set MOSI, SCK
       high, SCK low), so one SCK period is 3 * SCK_*, and the phase between the
       leading and the trailing edge -- the window in which the slave must have
       launched MISO -- is one SCK_*.

       Both were shorter until 2026-09-15 (250 ns and 137 ns, the latter 1.4
       smclk periods per phase). The oversampled slave needs four peripheral
       clock periods in that window, so they are now 450 ns and 417 ns, which
       are 4.5 and 4.2. The change is stimulus only: the unchanged RTL was run
       green at these SCK rates before the sampler moved.

       SCK_ASY still shares no common factor with the smclk period, so the
       sck_slave edges walk through every phase of smclk over one word instead
       of repeating one alignment. */
    constant SCK_HALF : time := 450 ns;     -- slave-drive SCK phase, 4.5 smclk periods
    constant SCK_ASY  : time := 417 ns;     -- asynchronous slave-drive SCK phase, 4.17 smclk periods

    -- === Signal declarations ===
    -- clocks / reset
    signal smclk    : std_logic := '0';
    signal clk_mem  : std_logic := '0';
    signal resetn   : std_logic := '0';
    signal mem_per     : time      := 0 ns;   -- clk_mem period, 0 for smclk itself
    signal clk_mem_alt : std_logic := '0';
    signal sck_edges   : natural   := 0;
    signal gap_min     : time      := 2 * PERIOD;
    signal sck_start   : time      := 0 ns;   -- first SCK edge after a pause of gap_min
    signal sck_last    : time      := 0 ns;
    signal mosi_bits   : std_logic_vector(15 downto 0);

    -- interrupts
    signal irq_tc, irq_te : std_logic;

    -- register bus (BFM record + observed read_data)
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- SPI pins
    signal cs_in    : std_logic := '1';
    signal sck_out, sck_dir, sck_ren : std_logic;
    signal sck_ren_in : std_logic := '0';
    signal mosi_out, mosi_dir, mosi_ren : std_logic;
    signal mosi_ren_in : std_logic := '0';
    signal miso_in  : std_logic := '0';
    signal miso_out, miso_dir, miso_ren : std_logic;
    signal miso_ren_in : std_logic := '0';

    -- TB-as-external-master lines into the DUT slave port (sck_in / mosi_in)
    signal spie : spi_ext_master_t := SPI_EXT_MASTER_IDLE;

    -- loopback control: when '1', MISO mirrors MOSI (master talks to itself)
    signal mloop    : std_logic := '0';
    signal miso_drv : std_logic := '0';

    -- flash ports (tied off; ENABLE_EXTENDED_MEM=false)
    signal rdata_flash     : word;
    signal disable_clk_cpu : std_logic;
    signal cs_flash_out, cs_flash_dir, cs_flash_ren : std_logic;

    -- GROUP 10: sticky record of SPITEIF (through irq_te, i.e. the flag ANDed with SPITEIE) while the monitor is armed. TEIF is a register and stays set once set, so a mid-word set would still be visible on a later bus read; the monitor catches WHEN it set, which a bus read cannot.
    signal teif_mon_en  : std_logic := '0';
    signal teif_mon_hit : std_logic := '0';

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and monitors ===
    -- Peripheral clock
    smclk   <= not smclk after PERIOD / 2;

    -- Armed only across the middle of a slave word; irq_te there means SPITEIF set while
    -- the word was still shifting, which is the failure the sck_slave-domain s_gap exists
    -- to prevent.
    teif_mon : process(smclk)
    begin
        if rising_edge(smclk) then
            if teif_mon_en = '0' then
                teif_mon_hit <= '0';
            elsif irq_te = '1' then
                teif_mon_hit <= '1';
            end if;
        end if;
    end process teif_mon;

    -- Register-bus clock free-runs, as mclk does at the MCU.
    clk_mem <= smclk when mem_per = 0 ns else clk_mem_alt;

    -- Bus clock with its own period, used by the clock sweeps
    alt_clk : process
    begin
        wait until mem_per /= 0 ns;
        while mem_per /= 0 ns loop
            clk_mem_alt <= not clk_mem_alt;
            wait for mem_per / 2;
        end loop;
        clk_mem_alt <= '0';
    end process alt_clk;

    -- Counts the edges of the SCK output
    sck_edges <= sck_edges + 1 when sck_out'event;

    -- Notes when a frame starts and collects the bits sent
    start_mon : process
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

    -- MISO loopback for master tests
    miso_in <= mosi_out when mloop = '1' else miso_drv;

    -- === Device under test ===
    -- DUT in base configuration; the flash-side ports are held inactive
    dut : entity work.SPI
        -- PCLK_HZ / SCK_SLAVE_MAX_HZ are this bench's own numbers. clk is 10 MHz
        -- here, and the tightest MISO launch window any group drives is SCK_ASY,
        -- 417 ns, which is the half period of a 1.2 MHz SCK with an even duty.
        -- The ratio is therefore 8.3 against the minimum of 8, so the elaboration
        -- assert is graded at the limit rather than with slack.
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
    -- Directed stimulus: nine check groups, then the scoreboard verdict
    stim_proc : process
        variable rdw : std_logic_vector(31 downto 0);

        -- GROUP 10 payloads: dense bit patterns, so a word taken one carry early or one
        -- bit misaligned reads back wrong rather than by luck the same.
        type slave_word_arr is array (0 to 1) of std_logic_vector(31 downto 0);
        constant SLAVE_WORDS : slave_word_arr := (x"C3A55A3C", x"0F7E81F0");
        variable sword : std_logic_vector(31 downto 0);

        -- GROUP 11: the word the slave transmits, and the 32 MISO bits an external
        -- master latches for it. SLAVE_TX_MISO is a RECORDING of the pin-clocked
        -- slave at this SCK rate, not a derivation. It comes out equal to the
        -- transmit word because the shift register's reload branch has priority
        -- over its shift branch while the slave counter reads zero, so bit 0 is
        -- held through the first bit period and bit k is presented in period k.
        -- That priority is load-bearing and the oversampled rewrite keeps it.
        constant SLAVE_TX_WORD : std_logic_vector(31 downto 0) := x"5AC33C5A";
        constant SLAVE_TX_MISO : std_logic_vector(31 downto 0) := x"5AC33C5A";
        variable misobit   : std_logic;
        variable miso_seen : std_logic_vector(31 downto 0) := (others => '0');

        variable checks : natural := 0;
        variable ok     : boolean;
        variable frame  : time;
        variable step   : time;
        variable limit  : time;
        variable edges  : natural;
        variable t_wr   : time;
        constant BR_C   : int_arr := (0, 1, 6);
        type div_arr is array (natural range <>) of int_arr(0 to 1);
        constant DIV_C  : div_arr := (
            (6, 0),
            (0, 6),
            (255, 0),
            (0, 40)
        );  -- old and new divider

        -- Only a failure prints, so a sweep stays readable.
        procedure swept(
            ok   : boolean;
            k,
            i,
            d    : integer;
            what : string) is
        begin
            checks := checks + 1;
            if not ok then
                sb.check_true(
                    "ratio " & integer'image(k) & " divider " & integer'image(i) & " step " & integer'image(d)
                        & ": " & what,
                    false);
            end if;
        end procedure;

        -- MCLK from 8 times faster to 64 times slower than SMCLK, never a whole ratio, so the phases drift.
        procedure set_ratio(k : natural) is
        begin
            mem_per <= (PERIOD / 8) * 2 ** k + 200 ps;
            wait for 10 * PERIOD;
            step := maximum(PERIOD, mem_per) / 3;
        end procedure;

        -- Read SR on every clk_mem edge from the one after the access just made until BUSY reads 0.
        procedure hold_sr_until_idle(ok : out boolean) is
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

        -- One frame in loopback, not swept: it takes the baud counter to the divider just written.
        procedure warm_up(
            k,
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

        -- Poll the status register until the master clears BUSY (bounded).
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

        -- Write with only SOME byte lanes enabled. periph_tb_pkg.bus_write always
        -- drives all four, so it cannot grade a lane at all; this is the same
        -- access shape with WEn under the caller's control.
        procedure bus_write_lanes(
            slot  : in natural;
            lanes : in std_logic_vector(3 downto 0);
            data  : in std_logic_vector(31 downto 0)) is
        begin
            wait until smclk = '0';
            pbus.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
            pbus.write_data  <= data;
            pbus.wen         <= lanes;
            pbus.en_mem      <= '0';
            wait until smclk = '1';
            wait until smclk = '0';
            pbus.en_mem <= '1';
            pbus.wen    <= (others => '1');
        end procedure;

        -- One 8-bit master transfer in loopback, to arm SPITCIF / SPITEIF.
        procedure arm_flags(d : in std_logic_vector(7 downto 0)) is
        begin
            bus_write(smclk, pbus, RegSlotSPIxTX, x"000000" & d);
            wait_master_done;
        end procedure;

        -- One SCK period driving a single bit into the slave port, the same shape
        -- spi_ext_send_byte uses. GROUP 10 needs bit granularity because it has to stop
        -- one bit short of the word boundary, where SPITEIF is allowed to set.
        procedure spi_ext_send_bit(
            signal e : inout spi_ext_master_t;
            b        : in    std_logic;
            half     : in    time) is
        begin
            e.mosi <= b;
            wait for half;
            e.sck  <= '1';
            wait for half;   -- leading edge (slave shifts out)
            e.sck  <= '0';
            wait for half;   -- trailing edge (slave samples MOSI)
        end procedure;

        -- The same bit, with the MISO sample a real master would take. The slave
        -- launches MISO from the LEADING edge and the master reads it at the
        -- TRAILING edge, so q is what an external master would latch and the check
        -- on it is a check on the launch latency: exactly what oversampling costs.
        procedure spi_ext_xfer_bit(
            signal e    : inout spi_ext_master_t;
            b           : in    std_logic;
            half        : in    time;
            signal miso : in    std_logic;
            q           : out   std_logic) is
        begin
            e.mosi <= b;
            wait for half;
            e.sck  <= '1';
            wait for half;   -- leading edge (slave shifts out)
            q := miso;                      -- the master samples at the trailing edge
            e.sck  <= '0';
            wait for half;   -- trailing edge (slave samples MOSI)
        end procedure;

    begin
        -- === Tests ===
        -- Reset
        resetn <= '0';
        pbus   <= PERIPH_BUS_IDLE;
        spie   <= SPI_EXT_MASTER_IDLE;
        cs_in  <= '1';
        mloop  <= '0';
        wait for 4 * PERIOD;
        wait for 1 ns;
        resetn <= '1';
        wait for 4 * PERIOD;

        -- GROUP 1: reset / defaults / pad directions
        report "=== GROUP 1: reset & defaults ===" severity note;

        bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
        sb.check_slv("CR resets to 0", rdw(19 downto 0), (19 downto 0 => '0'));
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_slv("SR resets to 0", rdw(2 downto 0), "000");
        bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
        sb.check_slv("TX resets to 0", rdw, x"00000000");

        sb.check_bit("master drives SCK dir", sck_dir, '1');   -- spi_mode=0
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

        -- GROUP 2: control register read/write
        report "=== GROUP 2: control register ===" severity note;

        bus_write(smclk, pbus, RegSlotSPIxCR, x"000ABCDE");
        bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
        sb.check_slv("CR 20-bit readback", rdw(19 downto 0), x"ABCDE");
        sb.check_slv("CR upper bits read 0", rdw(31 downto 20), x"000");
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");

        -- GROUP 3: master 8-bit transfer (loopback)
        report "=== GROUP 3: master 8-bit ===" severity note;

        mloop <= '1';
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000080");   -- en, master, 8-bit, mode0, LSB, br=0
        sb.check_bit("SCK idles low (CPOL=0)", sck_out, '0');

        bus_write(smclk, pbus, RegSlotSPIxTX, x"000000A5");   -- start transfer of 0xA5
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

        -- GROUP 4: master 16-bit and 32-bit transfers (loopback)
        report "=== GROUP 4: master 16/32-bit ===" severity note;

        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000084");   -- 16-bit
        bus_write(smclk, pbus, RegSlotSPIxTX, x"00001234");
        wait_master_done;
        bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
        sb.check_slv("RX == TX 16-bit (0x1234)", rdw(15 downto 0), x"1234");

        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000088");   -- 32-bit
        bus_write(smclk, pbus, RegSlotSPIxTX, x"DEADBEEF");
        wait_master_done;
        bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
        sb.check_slv("RX == TX 32-bit (0xDEADBEEF)", rdw, x"DEADBEEF");

        -- GROUP 5: MSB-first ordering (loopback should still echo)
        report "=== GROUP 5: MSB-first ===" severity note;

        bus_write(smclk, pbus, RegSlotSPIxCR, x"000000C0");   -- en, master, 8-bit, MSB-first
        bus_write(smclk, pbus, RegSlotSPIxTX, x"0000005A");
        wait_master_done;
        bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
        sb.check_slv("RX == TX MSB-first (0x5A)", rdw(7 downto 0), x"5A");

        -- GROUP 6: CPOL idle level
        report "=== GROUP 6: CPOL ===" severity note;

        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000082");   -- en, master, CPOL=1
        wait for 4 * PERIOD;
        sb.check_bit("SCK idles high (CPOL=1)", sck_out, '1');
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000080");   -- back to CPOL=0
        wait for 4 * PERIOD;
        sb.check_bit("SCK idles low (CPOL=0)", sck_out, '0');

        -- GROUP 7: interrupt lines + flag clearing
        report "=== GROUP 7: interrupts ===" severity note;

        bus_write(smclk, pbus, RegSlotSPIxCR, x"000000B0");   -- en, master, 8-bit, TCIE+TEIE
        bus_write(smclk, pbus, RegSlotSPIxTX, x"00000077");
        wait_master_done;
        sb.check_bit("irq_tc asserted (TCIF & TCIE)", irq_tc, '1');
        sb.check_bit("irq_te asserted (TEIF & TEIE)", irq_te, '1');

        bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw); -- reading RX clears TC flag
        sb.check_bit("irq_tc cleared by RX read", irq_tc, '0');

        bus_write(smclk, pbus, RegSlotSPIxSR, x"00000001");   -- write bit0 clears TE flag
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("TX-empty flag cleared", rdw(0), '0');
        sb.check_bit("irq_te cleared", irq_te, '0');

        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
        mloop <= '0';

        -- GROUP 8: slave-mode receive
        report "=== GROUP 8: slave receive ===" severity note;

        cs_in <= '1';
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00040080");   -- en, slave, 8-bit, mode0, LSB
        sb.check_bit("MISO dir input while deselected", miso_dir, '0');

        cs_in <= '0';                                    -- select slave
        wait for PERIOD;
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("slave busy while CS low", rdw(2), '1');
        sb.check_bit("MISO driven while selected", miso_dir, '1');

        spi_ext_send_byte(spie, x"3C", SCK_HALF);
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("slave TX-complete flag set", rdw(1), '1');
        bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
        sb.check_slv("slave received 0x3C", rdw(7 downto 0), x"3C");

        cs_in <= '1';                                    -- deselect
        wait for PERIOD;
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("slave not busy while CS high", rdw(2), '0');
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");

        -- GROUP 9: byte lanes, unimplemented bits and the access side effects.
        -- Added 2026-09-11 (R12d) BEFORE the periph_regs migration: bus_write
        -- drives all four lanes, so nothing here had ever graded a lane; nothing
        -- had written a 1 into a bit a register does not implement; nothing had
        -- touched SPIxFOS, which SPI1 must ignore; and the SPITCIF clear had only
        -- ever been exercised by a READ of SPIxRX, not by a write, although the
        -- decode retires it on ANY access to that slot.
        report "=== GROUP 9: lanes, unimplemented bits, access side effects ===" severity note;

        mloop <= '1';
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000080");   -- en, master, 8-bit, mode0, LSB

        -- SPIxTX is the only 32-bit-wide store here; grade every lane on it.
        arm_flags(x"00");
        bus_write(smclk, pbus, RegSlotSPIxTX, x"00000000");
        wait_master_done;
        bus_write_lanes(RegSlotSPIxTX, "1110", x"FFFFFF11");
        wait_master_done;
        bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
        sb.check_slv("TX lane 0 alone moves bits 7:0", rdw, x"00000011");
        bus_write_lanes(RegSlotSPIxTX, "1011", x"FF22FFFF");
        wait_master_done;
        bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
        sb.check_slv("TX lane 2 alone moves bits 23:16", rdw, x"00220011");
        bus_write_lanes(RegSlotSPIxTX, "0111", x"33FFFFFF");
        wait_master_done;
        bus_read(smclk, pbus, read_data, RegSlotSPIxTX, rdw);
        sb.check_slv("TX lane 3 alone moves bits 31:24", rdw, x"33220011");

        -- Writing SPIxRX retires SPITCIF exactly as reading it does.
        arm_flags(x"6B");
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("TC flag set before the RX write", rdw(1), '1');
        bus_write(smclk, pbus, RegSlotSPIxRX, x"00000000");
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("a WRITE to RX clears the TC flag too", rdw(1), '0');
        bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
        sb.check_slv("RX is read-only: the write stored nothing", rdw(7 downto 0), x"6B");

        -- The SPIxSR write-1-to-clear arm is lane-0 qualified, and SPIBUSY ignores writes.
        arm_flags(x"7C");
        bus_write_lanes(RegSlotSPIxSR, "1101", x"00000002");
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("SR write without lane 0 does not clear TC", rdw(1), '1');
        bus_write_lanes(RegSlotSPIxSR, "1110", x"00000004");
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("writing SPIBUSY is inert", rdw(1), '1');
        bus_write_lanes(RegSlotSPIxSR, "1110", x"00000003");
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("SR lane-0 write clears TC", rdw(1), '0');
        sb.check_bit("SR lane-0 write clears TE", rdw(0), '0');

        -- Leave the peripheral disabled
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");
        mloop <= '0';

        -- SPIxCR byte lanes and the bits above SPIFEN.
        bus_write_lanes(RegSlotSPIxCR, "1110", x"FFFFFF5A");
        bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
        sb.check_slv("CR lane 0 alone moves bits 7:0", rdw, x"0000005A");
        bus_write_lanes(RegSlotSPIxCR, "1101", x"FFFFA5FF");
        bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
        sb.check_slv("CR lane 1 alone moves bits 15:8", rdw, x"0000A55A");
        bus_write_lanes(RegSlotSPIxCR, "1011", x"FFFDFFFF");
        bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
        sb.check_slv("CR lane 2 moves only bits 19:16", rdw, x"000DA55A");
        bus_write_lanes(RegSlotSPIxCR, "0111", x"FFFFFFFF");
        bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
        sb.check_slv("CR lane 3 holds no CR bit", rdw, x"000DA55A");
        bus_write(smclk, pbus, RegSlotSPIxCR, x"FFFFFFFF");
        bus_read(smclk, pbus, read_data, RegSlotSPIxCR, rdw);
        sb.check_slv("CR implements exactly bits 19:0", rdw, x"000FFFFF");
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");

        -- SPIxFOS exists on SPI0 only; this DUT is ENABLE_EXTENDED_MEM = false.
        bus_read(smclk, pbus, read_data, RegSlotSPIxFOS, rdw);
        sb.check_slv("FOS reads 0 without extended memory", rdw, x"00000000");
        bus_write(smclk, pbus, RegSlotSPIxFOS, x"00ABCDEF");
        bus_read(smclk, pbus, read_data, RegSlotSPIxFOS, rdw);
        sb.check_slv("FOS still reads 0 after a write", rdw, x"00000000");

        -- A slot past the register set reads 0.
        bus_read(smclk, pbus, read_data, 17, rdw);
        sb.check_slv("an unmapped slot reads 0", rdw, x"00000000");

        /* GROUP 10: 32-bit slave transfers at an asynchronous SCK ratio, grading that
           SPITEIF never sets mid-word.
           SPITEIF means "the transmit shift register may be refilled", and the hardware
           condition for that is the inter-transfer gap. Until W10 the gap was read on
           clk as the combinational zero decode of s_counter, a six-bit BINARY counter
           clocked by the external SCK pad. At a carry the falling bits can reach the
           decode before the rising one (000111 -> 001000 passes through 000000), so a
           clk edge inside that window set the flag in the middle of a word and firmware
           refilled SPIxTX a word early (W5b-2). 8-bit mode never carries; 16-bit mode
           carries once per word and 32-bit twice, so 32-bit is the case to drive.
           The gap is now a flop in the sck_slave domain carried through work.sync, so
           what clk samples is one bit that changes only on an SCK edge.
           SCK_ASY shares no factor with the smclk period, so the 32 sample edges land at
           32 different phases of smclk and the second word starts a further 23 ns off.
           The monitor is armed from one bit into the word to one bit short of its end;
           both the 8 and the 16 and the 24 carries fall inside that window. */
        report "=== GROUP 10: slave 32-bit, async SCK, TEIF never mid-word ===" severity note;

        cs_in <= '1';
        spie  <= SPI_EXT_MASTER_IDLE;
        wait for PERIOD;
        -- en, slave, 32-bit, mode0, LSB-first, TEIE so irq_te mirrors SPITEIF
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00040098");
        cs_in <= '0';
        wait for PERIOD;

        for w in 0 to 1 loop
            sword := SLAVE_WORDS(w);

            -- Bit 0 first: it takes the slave counter off zero, so the gap flag drops
            -- and SPITEIF can be cleared without immediately setting again.
            spi_ext_send_bit(spie, sword(0), SCK_ASY);
            bus_write(smclk, pbus, RegSlotSPIxSR, x"00000001");   -- W1C SPITEIF
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit(
                "GROUP10 word " & integer'image(w) & ": TEIF cleared one bit into the word",
                rdw(0),
                '0');
            sb.check_bit(
                "GROUP10 word " & integer'image(w) & ": irq_te low one bit into the word",
                irq_te,
                '0');

            teif_mon_en <= '1';
            wait until smclk = '1';
            wait until smclk = '0';
            for b in 1 to 30 loop
                spi_ext_send_bit(spie, sword(b), SCK_ASY);
            end loop;
            wait until smclk = '1';
            sb.check_bit(
                "GROUP10 word " & integer'image(w) & ": TEIF never set across bits 1 to 30, carries at 8, 16 and 24",
                teif_mon_hit,
                '0');
            teif_mon_en <= '0';
            wait until smclk = '0';

            -- The last bit closes the word: the gap opens and SPITEIF is due.
            spi_ext_send_bit(spie, sword(31), SCK_ASY);
            wait for 8 * PERIOD;
            bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
            sb.check_bit(
                "GROUP10 word " & integer'image(w) & ": TEIF set at the end of the word",
                rdw(0),
                '1');
            sb.check_bit(
                "GROUP10 word " & integer'image(w) & ": TCIF set at the end of the word",
                rdw(1),
                '1');
            bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
            sb.check_slv(
                "GROUP10 word " & integer'image(w) & ": slave received the word",
                rdw,
                sword);
            bus_write(smclk, pbus, RegSlotSPIxSR, x"00000003");   -- retire TEIF and TCIF
            wait for 23 ns;                                       -- shift the next word's phase
        end loop;

        cs_in <= '1';
        wait for PERIOD;
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");

        /* GROUP 11: slave TRANSMIT at the asynchronous SCK ratio.
           Nothing in this bench graded MISO before, and MISO is the half of the
           slave that oversampling puts at risk: the shift register is launched
           from the SCK leading edge and the master reads it at the trailing
           edge, so the slave has one SCK phase to get the bit out. A pin-clocked
           slave launches at the edge; an oversampled one launches two
           synchroniser edges and one edge-decode edge later, which is what fixes
           the maximum slave SCK at an eighth of the peripheral clock rather than
           the quarter the receive path alone would allow.
           The expected MISO stream is the ORACLE: it was recorded from the
           pin-clocked slave at this SCK rate before the sampler moved, and the
           oversampled slave must reproduce it bit for bit. Both words are dense,
           so one bit of slip reads back wrong rather than by luck the same. */
        report "=== GROUP 11: slave transmit, MISO launched from the SCK edge ===" severity note;

        cs_in <= '1';
        spie  <= SPI_EXT_MASTER_IDLE;
        wait for PERIOD;
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00040098");   -- en, slave, 32-bit, mode0, LSB
        bus_write(smclk, pbus, RegSlotSPIxTX, SLAVE_TX_WORD);
        cs_in <= '0';
        wait for PERIOD;

        -- Send one word while recording MISO
        sword := SLAVE_WORDS(0);
        for b in 0 to 31 loop
            spi_ext_xfer_bit(spie, sword(b), SCK_ASY, miso_out, misobit);
            miso_seen(b) := misobit;
        end loop;
        wait for 8 * PERIOD;

        sb.check_slv(
            "GROUP11: MISO stream matches the transmit word",
            miso_seen,
            SLAVE_TX_MISO);
        bus_read(smclk, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("GROUP11: TCIF set at the end of the word", rdw(1), '1');
        -- RX last: any access to that slot retires SPITCIF.
        bus_read(smclk, pbus, read_data, RegSlotSPIxRX, rdw);
        sb.check_slv("GROUP11: the same transfer still receives the word", rdw, sword);

        cs_in <= '1';
        wait for PERIOD;
        bus_write(smclk, pbus, RegSlotSPIxSR, x"00000003");
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");

        -- GROUP 12: BUSY reads 1 from a TX write to the end of its frame, wherever the write lands around the end of the
        -- frame before.
        report "=== GROUP 12: a TX write on every cycle around the end of a frame ===" severity note;
        cs_in <= '1';
        mloop <= '1';
        for k in 0 to 9 loop
            set_ratio(k);
            for i in BR_C'range loop
                bus_write(
                    clk_mem,
                    pbus,
                    RegSlotSPIxCR,
                    x"00000080" or std_logic_vector(to_unsigned(BR_C(i) * 2 ** SPIBR_LSB, 32)));
                frame := 18 * (BR_C(i) + 1) * PERIOD;   -- 16 SCK edges, the launch and the return to idle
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
        sb.check_true("GROUP12: " & integer'image(checks) & " swept checks", checks > 0);

        -- GROUP 15: with SPICPHA set and no divider, SCK starts at the baud edge that takes the word.
        report "=== GROUP 15: a TX write reaches the framer after two SMCLK edges ===" severity note;
        checks := 0;
        for k in 0 to 9 loop
            set_ratio(k);
            bus_write(clk_mem, pbus, RegSlotSPIxCR, x"00000080" or std_logic_vector(to_unsigned(2 ** SPICPHA_LSB, 32)));
            frame := 18 * PERIOD;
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

        sb.check_true("GROUP15: " & integer'image(checks) & " swept checks", checks > 0);

        -- GROUP 16: two words around a change of the divider, the second one written as the manual says. The first frame
        -- still waits for the old baud count.
        report "=== GROUP 16: the first two frames after a divider change ===" severity note;
        checks := 0;
        for k in 0 to 9 loop
            set_ratio(k);
            for i in DIV_C'range loop
                for m in 0 to 1 loop                                   -- after SPITEIF, after SPIBUSY = 0
                    bus_write(
                        clk_mem,
                        pbus,
                        RegSlotSPIxCR,
                        x"00000080" or std_logic_vector(to_unsigned(DIV_C(i)(0) * 2 ** SPIBR_LSB, 32)));
                    frame := 18 * (maximum(DIV_C(i)(0), DIV_C(i)(1)) + 1) * PERIOD;
                    warm_up(k, i);
                    bus_write(
                        clk_mem,
                        pbus,
                        RegSlotSPIxCR,
                        x"00000080" or std_logic_vector(to_unsigned(DIV_C(i)(1) * 2 ** SPIBR_LSB, 32)));
                    bus_write(clk_mem, pbus, RegSlotSPIxSR, x"00000003");
                    gap_min <= 2 * (DIV_C(i)(1) + 1) * PERIOD;
                    edges := sck_edges;
                    bus_write(clk_mem, pbus, RegSlotSPIxTX, x"000000A5");
                    if m = 0 then
                        limit := now + 4 * frame + 30 * step;
                        loop
                            bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, rdw);
                            exit when rdw(0) = '1' or now > limit;
                            swept(rdw(2) = '1' or sck_edges >= edges + 16, k, i, m, "BUSY has no gap in the first frame");
                        end loop;
                        swept(rdw(0) = '1', k, i, m, "SPITEIF comes");
                    else
                        hold_sr_until_idle(ok);
                        swept(ok and sck_edges = edges + 16, k, i, m, "BUSY covers the first frame");
                    end if;
                    bus_write(clk_mem, pbus, RegSlotSPIxTX, x"0000003C");
                    hold_sr_until_idle(ok);
                    swept(ok and sck_edges = edges + 32, k, i, m, "BUSY covers the second frame");
                    swept(mosi_bits = x"3CA5", k, i, m, "both words are sent once and in order");
                    if m = 0 and mem_per <= PERIOD then
                        swept(
                            sck_last - sck_start = 31 * (DIV_C(i)(1) + 1) * PERIOD,
                            k,
                            i,
                            m,
                            "two queued frames have no gap, SCK runs for " & time'image(sck_last - sck_start));
                    end if;
                    wait for 2 * frame + 8 * step;
                    swept(sck_edges = edges + 32, k, i, m, "no third frame");
                end loop;
            end loop;
        end loop;
        sb.check_true("GROUP16: " & integer'image(checks) & " swept checks", checks > 0);

        -- GROUP 13: each word written right after SPITEIF goes out, at any divider.
        report "=== GROUP 13: a TX write right after SPITEIF ===" severity note;
        checks := 0;
        for k in 0 to 9 loop
            set_ratio(k);
            for i in BR_C'range loop
                bus_write(
                    clk_mem,
                    pbus,
                    RegSlotSPIxCR,
                    x"00000080" or std_logic_vector(to_unsigned(BR_C(i) * 2 ** SPIBR_LSB, 32)));
                frame := 18 * (BR_C(i) + 1) * PERIOD;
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
        sb.check_true("GROUP13: " & integer'image(checks) & " swept checks", checks > 0);

        -- GROUP 14: an RX read around the end of the second of two frames in a row. It clears SPITCIF, so the flag must
        -- be left at 1 exactly when the read returned the first frame.
        report "=== GROUP 14: an RX read on every cycle around the end of a frame ===" severity note;
        checks := 0;
        bus_write(clk_mem, pbus, RegSlotSPIxSR, x"00000003");
        for m in 0 to 1 loop            -- master, slave
            for k in 0 to 5 loop
                set_ratio(k);
                bus_write(clk_mem, pbus, RegSlotSPIxCR, x"00000000");
                cs_in <= not bool2sl(m = 1);
                bus_write(
                    clk_mem,
                    pbus,
                    RegSlotSPIxCR,
                    x"00000F80" or std_logic_vector(to_unsigned(m * 2 ** SPISM_LSB, 32)));
                frame := 16 * 16 * PERIOD;
                for d in -4 to 24 loop
                    if m = 0 then
                        edges := sck_edges + 32;
                        bus_write(clk_mem, pbus, RegSlotSPIxTX, x"000000A5");
                        wait for frame / 4;
                        bus_write(clk_mem, pbus, RegSlotSPIxTX, x"0000003C");
                        wait until sck_edges = edges;
                    else
                        spi_ext_send_byte(spie, x"A5", SCK_HALF);
                        for b in 0 to 6 loop
                            spi_ext_send_bit(spie, not bool2sl(b = 0 or b = 1 or b = 6), SCK_HALF);
                        end loop;
                        spie.mosi <= '0';
                        wait for SCK_HALF;
                        spie.sck  <= '1';
                        wait for SCK_HALF;
                        spie.sck  <= '0';
                    end if;
                    if d > 0 then
                        wait for d * step;
                    end if;
                    bus_read(clk_mem, pbus, read_data, RegSlotSPIxRX, rdw);
                    swept(rdw = x"000000A5" or rdw = x"0000003C", k, m, d, "a whole frame is read");
                    wait for 8 * PERIOD + 12 * step;
                    bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, sword);
                    swept((sword(1) = '1') = (rdw = x"000000A5"), k, m, d, "SPITCIF against the frame read");
                    bus_read(clk_mem, pbus, read_data, RegSlotSPIxRX, rdw);
                    swept(rdw = x"0000003C", k, m, d, "the second frame is read");
                    wait for 12 * step;
                    bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, sword);
                    swept(sword(1) = '0', k, m, d, "reading it clears SPITCIF");
                end loop;
            end loop;
        end loop;
        sb.check_true("GROUP14: " & integer'image(checks) & " swept checks", checks > 0);
        spi_ext_send_byte(spie, x"A5", SCK_HALF);
        wait for 12 * step;
        bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("GROUP14: SPITCIF is set", rdw(1), '1');
        bus_write(clk_mem, pbus, RegSlotSPIxCR, x"00000080");
        bus_read(clk_mem, pbus, read_data, RegSlotSPIxSR, rdw);
        sb.check_bit("GROUP14: a change of SPISM clears SPITCIF", rdw(1), '0');
        cs_in <= '1';

        mem_per <= 0 ns;
        mloop   <= '0';
        wait for 10 * PERIOD;

        -- Final verdict
        wait for 1 us;
        sb.report_summary("SPI TB");
        stop;
        wait;
    end process;

end architecture sim;
