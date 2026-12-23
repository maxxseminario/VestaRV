-- VestaRV: SPI flash XIP testbench
-- self-checking testbench for the SPI peripheral's extended-memory (flash XIP) path, SPI.vhd built with ENABLE_EXTENDED_MEM = true against the AT45DB021E behavioral model in tb/serial_flash.vhd, on the usual periph_tb_pkg scoreboard and register-bus BFM (en_mem and wen active-low, free-running clk_mem as at the MCU).
-- No core is present: the bench plays the tile's adddec, driving en_mem_flash, clk_mem_flash and mab and consuming rdata_flash and disable_clk_cpu exactly as adddec.vhd does for a data_addr in the flash window; the flash image ../rcf/spiflash_xiptest_a.rcf holds 32 binary chars per line, one 32-bit word MSB-first, word i being the expected XIP read at 0x20000+4*i.
-- Coverage: the deep-power-down wake handshake (a CS-framed 0xAB resume issued as a normal 8-bit transfer with spi_fen = 0, plus 35 us of tRDPD), the XIP read FSM (CS low, opcode 0x0B, 24-bit address of mab(23:0) plus SPIxFOS, dummy byte, 32-bit word), SPIxFOS = 0xFE0000 mapping XIP address 0x20000+4*i onto flash word i in the 24-bit adder, the SPIxCR rx-swap MSB-first 32-bit alignment back to a little-endian word, and the disable_clk_cpu core stall.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity SPI_flash_tb is
end entity SPI_flash_tb;

architecture sim of SPI_flash_tb is

    -- === Constants ===
    -- Clock periods
    constant SM_PERIOD : time := 100 ns;    -- smclk period, clocking the SPI core and its baud generator.
    constant MC_PERIOD : time :=  40 ns;    -- mclk period, clocking the flash-clear synchronizer.

    -- === Signal declarations ===
    -- Clocks and reset.
    signal smclk   : std_logic := '0';
    signal mclk    : std_logic := '0';
    signal clk_mem : std_logic := '0';
    signal resetn  : std_logic := '1';      -- Starts HIGH so the falling edge in the stimulus gives serial_flash a clean mem_reset.

    -- Interrupt lines, observed but not central here.
    signal irq_tc, irq_te : std_logic;

    -- Register bus: BFM record and the observed read_data.
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- SPI pad signals: each direction bundle as the peripheral presents it.
    signal cs_in    : std_logic := '1';
    signal sck_out, sck_dir, sck_ren : std_logic;
    signal sck_ren_in : std_logic := '0';
    signal mosi_out, mosi_dir, mosi_ren : std_logic;
    signal mosi_ren_in : std_logic := '0';
    signal miso_in  : std_logic := '0';
    signal miso_out, miso_dir, miso_ren : std_logic;
    signal miso_ren_in : std_logic := '0';

    -- SPI-flash XIP request interface, driven here exactly as adddec would drive it.
    signal en_mem_flash     : std_logic := '1';   -- Active-low request.
    signal en_clk_mem_flash : std_logic;
    signal clk_mem_flash    : std_logic;
    signal mab              : std_logic_vector(31 downto 0) := (others => '0');
    signal rdata_flash      : std_logic_vector(31 downto 0);
    signal disable_clk_cpu  : std_logic;

    -- SPI-flash chip select, driven by the XIP FSM.
    signal cs_flash_out, cs_flash_dir, cs_flash_ren : std_logic;

    -- Flash model pins.
    signal flash_csb   : std_logic;
    signal tb_flash_csn : std_logic := '1';   -- TB-driven CS, used only to frame the wake opcode.
    signal flash_miso  : std_logic;
    signal flash_awake : std_logic;
    signal mem_reset   : std_logic;

    -- Expected image, a mirror of the .rcf: word i is the content at XIP address 0x20000+4*i.
    type img_t is array (natural range <>) of std_logic_vector(31 downto 0);
    constant IMG : img_t := (
        0 => x"03020100",
        1 => x"07060504",
        2 => x"DEADBEEF",
        3 => x"CAFEBABE",
        4 => x"A5A5A5A5",
        5 => x"5A5A5A5A",
        6 => x"FFFF0000",
        7 => x"0000FFFF",
        8 => x"12345678",
        9 => x"9ABCDEF0"
    );

    -- Start of the flash window and the matching flash offset
    constant XIP_BASE : unsigned(31 downto 0) := x"00020000";
    constant FOS_VAL  : std_logic_vector(31 downto 0) := x"00FE0000";

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and flash wiring ===
    -- Clock and reset infrastructure.
    smclk   <= not smclk after SM_PERIOD / 2;
    mclk    <= not mclk  after MC_PERIOD / 2;
    -- clk_mem FREE-RUNS, as mclk does at the MCU: SPIxSR and SPIxRX are carried into that domain by work.sync chains a gated clock would starve (Z1, 2026-09-15).
    -- UNPROVEN: no bazel target builds this bench, so the change is by inspection against SPI_tb, which was re-run against the unchanged RTL under a free-running clock before the RTL moved.
    clk_mem <= smclk;

    -- serial_flash reloads its image on the RISING edge of mem_reset, so resetn starts high and drops in the stimulus to give a clean edge while the DUT is in reset.
    mem_reset <= not resetn;

    -- Flash SCK and MOSI come from the SPI master, and MISO goes back into the core.
    miso_in <= flash_miso;

    -- Flash CS is a wired-AND of the two active-low drivers: during the wake frame (spi_fen=0) the FSM parks cs_flash_out high and the tb frames the 0xAB with tb_flash_csn, and during XIP the tb releases and cs_flash_out owns the pin.
    flash_csb <= cs_flash_out and tb_flash_csn;

    -- clk_mem_flash mirrors adddec.vhd: a glitch-free gate off the inverted smclk, enabled while a flash request is asserted.
    en_clk_mem_flash <= '1' when en_mem_flash = '0' else '0';
    cg_flash : entity work.ClkGate
        port map (
            ClkIn  => not smclk,
            En     => en_clk_mem_flash,
            ClkOut => clk_mem_flash
        );

    -- === Device under test and flash model ===
    -- DUT: the SPI peripheral with the extended-memory flash XIP path compiled in.
    dut : entity work.SPI
        generic map ( ENABLE_EXTENDED_MEM => true )
        port map (
            clk             => smclk,
            mclk            => mclk,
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
            sck_in          => '0',
            sck_out         => sck_out,
            sck_dir         => sck_dir,
            sck_ren         => sck_ren,
            sck_ren_in      => sck_ren_in,
            mosi_in         => '0',
            mosi_out        => mosi_out,
            mosi_dir        => mosi_dir,
            mosi_ren        => mosi_ren,
            mosi_ren_in     => mosi_ren_in,
            miso_in         => miso_in,
            miso_out        => miso_out,
            miso_dir        => miso_dir,
            miso_ren        => miso_ren,
            miso_ren_in     => miso_ren_in,
            en_mem_flash    => en_mem_flash,
            clk_mem_flash   => clk_mem_flash,
            mab             => mab,
            rdata_flash     => rdata_flash,
            disable_clk_cpu => disable_clk_cpu,
            cs_flash_out    => cs_flash_out,
            cs_flash_dir    => cs_flash_dir,
            cs_flash_ren    => cs_flash_ren
        );

    -- AT45DB021E behavioral flash model, loaded from the .rcf image at reset.
    flash : entity work.serial_flash
        generic map (
            ProgramAddress       => 16#0000#,
            RamSizeBytes         => 16#400#,     -- 256 words.
            SwapBytesIn32BitWord => false
        )
        port map (
            CSb           => flash_csb,
            SPCLK         => sck_out,
            MOSI          => mosi_out,
            MISO          => flash_miso,
            mem_reset     => mem_reset,
            awake         => flash_awake,
            RAM_FILE_PATH => "../rcf/spiflash_xiptest_a.rcf"
        );

    -- === Test sequence ===
    -- Stimulus: reset, wake the flash, configure XIP, then read the image back.
    stim_proc : process
        variable rdw : std_logic_vector(31 downto 0);

        -- Poll the master status register until BUSY clears (bounded).
        procedure wait_master_done is
            variable s : std_logic_vector(31 downto 0);
            variable guard : natural := 0;
        begin
            loop
                bus_read(smclk, pbus, read_data, RegSlotSPIxSR, s);
                exit when s(2) = '0';
                guard := guard + 1;
                exit when guard > 500;
            end loop;
        end procedure;

        -- One XIP read: present a flash address the way adddec does, wait for the stall to assert then release, sample the word, and report in started whether the stall ever asserted.
        procedure xip_read(
            addr    : in  unsigned(31 downto 0);
            result  : out std_logic_vector(31 downto 0);
            started : out boolean) is
            variable guard : natural := 0;
        begin
            mab          <= std_logic_vector(addr);
            en_mem_flash <= '0';
            -- Wait, bounded, until the XIP engine asserts the core stall.
            guard := 0;
            started := false;
            loop
                wait until rising_edge(mclk);
                if disable_clk_cpu = '1' then
                    started := true;
                    exit;
                end if;
                guard := guard + 1;
                exit when guard > 200000;
            end loop;
            -- Wait until the word has been clocked in and the stall releases.
            guard := 0;
            loop
                wait until rising_edge(mclk);
                exit when disable_clk_cpu = '0';
                guard := guard + 1;
                exit when guard > 200000;
            end loop;
            result := rdata_flash;
            en_mem_flash <= '1';
            wait for 20 * SM_PERIOD;   -- Let the FSM settle back to CS-high idle.
        end procedure;

        variable started : boolean;
    begin
        -- === Tests ===
        -- Reset: dropping resetn low triggers the flash image load.
        resetn       <= '1';
        pbus         <= PERIPH_BUS_IDLE;
        en_mem_flash <= '1';
        tb_flash_csn <= '1';
        cs_in        <= '1';
        wait for 4 * SM_PERIOD;
        resetn <= '0';                 -- Assert reset and load the flash image.
        wait for 4 * SM_PERIOD;
        resetn <= '1';
        wait for 4 * SM_PERIOD;

        -- GROUP 1: the flash boots ASLEEP, so an XIP read before the wake returns no data.
        report "=== GROUP 1: pre-wake (deep power-down) ===" severity note;
        sb.check_bit("flash asleep at reset", flash_awake, '0');

        -- GROUP 2: wake-up handshake, a CS-framed 0xAB sent as a normal transfer.
        report "=== GROUP 2: deep-power-down wake-up ===" severity note;

        -- Normal 8-bit master, MSB-first, mode 0, with spi_fen = 0.
        bus_write(smclk, pbus, RegSlotSPIxCR, x"000000C0");
        tb_flash_csn <= '0';                              -- Frame the opcode.
        wait for 2 * SM_PERIOD;
        bus_write(smclk, pbus, RegSlotSPIxTX, x"000000AB"); -- Resume opcode.
        wait_master_done;
        wait for 2 * SM_PERIOD;
        tb_flash_csn <= '1';                              -- The CS rising edge is what makes the wake take effect.
        bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000"); -- Park the SPI master.

        -- tRDPD: the model asserts awake 35 us after the CS rising edge.
        wait until flash_awake = '1' for 60 us;
        sb.check_bit("flash awake after 0xAB + tRDPD", flash_awake, '1');

        -- GROUP 3: configure the XIP engine.
        report "=== GROUP 3: enable XIP ===" severity note;

        -- Program SPIxFOS so that XIP address 0x20000 lands on flash word 0.
        bus_write(smclk, pbus, RegSlotSPIxFOS, FOS_VAL);
        bus_read(smclk, pbus, read_data, RegSlotSPIxFOS, rdw);
        sb.check_slv("SPIxFOS readback", rdw(23 downto 0), FOS_VAL(23 downto 0));

        -- CR: spi_fen(19)=1, rx_swap(16)=1, en(7)=1, msb(6)=1, dl(3:2) selects 32-bit, master, mode 0; this alignment turns the MISO byte stream back into the stored little-endian word.
        bus_write(smclk, pbus, RegSlotSPIxCR, x"000900C8");
        sb.check_bit("no XIP stall while idle", disable_clk_cpu, '0');

        -- GROUP 4: XIP reads across the known image.
        report "=== GROUP 4: XIP reads ===" severity note;

        for i in IMG'range loop
            xip_read(XIP_BASE + to_unsigned(4 * i, 32), rdw, started);
            sb.check_true("XIP stall asserted for word " & integer'image(i), started);
            sb.check_slv("XIP read 0x2000" & integer'image(i) & " == image", rdw, IMG(i));
        end loop;

        -- GROUP 5: re-reading word 2 must return the same value, so the read is deterministic.
        report "=== GROUP 5: deterministic re-read ===" severity note;
        xip_read(XIP_BASE + to_unsigned(8, 32), rdw, started);
        sb.check_slv("XIP re-read word 2 stable", rdw, IMG(2));

        -- GROUP 6: out-of-order addresses, proving each access re-issues its own opcode and address.
        report "=== GROUP 6: out-of-order reads ===" severity note;
        xip_read(XIP_BASE + to_unsigned(4 * 5, 32), rdw, started);
        sb.check_slv("XIP read word 5 (out of order)", rdw, IMG(5));
        xip_read(XIP_BASE + to_unsigned(4 * 3, 32), rdw, started);
        sb.check_slv("XIP read word 3 (out of order)", rdw, IMG(3));
        xip_read(XIP_BASE + to_unsigned(4 * 9, 32), rdw, started);
        sb.check_slv("XIP read word 9 (out of order)", rdw, IMG(9));

        -- Final verdict: settle, print the scoreboard summary, then stop.
        wait for 1 us;
        sb.report_summary("SPI FLASH XIP TB");
        stop;
        wait;
    end process;

end architecture sim;
