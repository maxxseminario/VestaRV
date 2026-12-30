-- Tests SPI flash execute-in-place reads against the serial_flash model
-- The bench plays the address decoder and drives the flash request itself

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;
use work.skew_pkg.all;

entity SPI_flash_tb is
end entity SPI_flash_tb;

architecture sim of SPI_flash_tb is

    -- === Constants ===
    -- Clock periods: serial clock and system clock, drifting past each other except for the last pair
    type ratio_t is record
        sm : time;
        mc : time;
    end record;
    type ratios_t is array (natural range <>) of ratio_t;
    constant RATIOS : ratios_t := (
        (100.0 ns,  40.0 ns),
        ( 40.0 ns,  41.3 ns),
        ( 41.3 ns,  40.0 ns),
        ( 40.3 ns,  80.0 ns),
        ( 40.3 ns, 160.0 ns),
        ( 40.3 ns, 640.0 ns),
        (640.0 ns,  41.3 ns),
        ( 40.0 ns,  80.0 ns)
    );

    -- === Signal declarations ===
    -- Clock periods in use, set at the start
    signal sm_per  : time := 0 ns;
    signal mc_per  : time := 0 ns;

    -- Clocks and reset
    signal smclk   : std_logic := '0';
    signal mclk    : std_logic := '0';
    signal clk_mem : std_logic := '0';

    -- Starts high, so that its fall loads the flash image
    signal resetn  : std_logic := '1';

    -- Interrupt lines, not checked here
    signal irq_tc : std_logic;
    signal irq_te : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- SPI pads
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

    -- Flash request, driven as the address decoder does; active low
    signal en_mem_flash     : std_logic := '1';
    signal en_clk_mem_flash : std_logic;
    signal clk_mem_flash    : std_logic;
    signal addr             : std_logic_vector(31 downto 0) := (others => '0');
    signal mab              : std_logic_vector(31 downto 0) := (others => '0');
    signal rdata_flash      : std_logic_vector(31 downto 0);
    signal disable_clk_cpu  : std_logic;

    -- Flash chip select from the peripheral
    signal cs_flash_out : std_logic;
    signal cs_flash_dir : std_logic;
    signal cs_flash_ren : std_logic;

    -- Flash model pins
    signal flash_csb   : std_logic;

    -- Chip select of the bench, used only for the wake opcode
    signal tb_flash_csn : std_logic := '1';
    signal flash_miso  : std_logic;
    signal flash_awake : std_logic;
    signal mem_reset   : std_logic;

    -- Expected image: must match the file loaded by the flash model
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
    -- Clocks and time limit
    clock_gen_adjustable(smclk, sm_per);
    clock_gen_adjustable(mclk, mc_per);
    time_limit("SPI FLASH XIP TB", 300 ms);

    -- The bus clock must run freely: status and data cross into it
    clk_mem <= smclk;

    -- The model loads its image on the rising edge of mem_reset
    mem_reset <= not resetn;

    -- Serial data back into the peripheral
    miso_in <= flash_miso;

    -- Either active-low driver selects the flash
    flash_csb <= cs_flash_out and tb_flash_csn;

    -- Flash clock and address, as in the address decoder
    mab <= addr when falling_edge(mclk);
    en_clk_mem_flash <= not en_mem_flash;
    cg_flash : entity work.ClkGate
        port map (
            ClkIn  => not mclk,
            En     => en_clk_mem_flash,
            ClkOut => clk_mem_flash
        );

    -- === Device under test and flash model ===
    -- SPI peripheral with the flash path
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

    -- Flash model
    flash : entity work.serial_flash
        generic map (
            ProgramAddress       => 16#0000#,
            RamSizeBytes         => 16#400#,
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

    -- Each flash command must be the 0Bh read; the model answers 03h in the same way
    opcode_proc : process
        variable opcode : std_logic_vector(7 downto 0);
    begin
        wait until falling_edge(cs_flash_out);
        for i in 1 to 8 loop
            wait until rising_edge(sck_out) or rising_edge(cs_flash_out);
            exit when cs_flash_out = '1';
            opcode := opcode(6 downto 0) & mosi_out;
        end loop;
        if cs_flash_out = '0' then
            sb.check_slv("flash read opcode is 0Bh", opcode, x"0B");
        end if;
    end process;

    -- The chip select has no short high pulse
    cs_high_proc : process
        variable t_rise : time;
    begin
        wait until rising_edge(cs_flash_out);
        t_rise := now;
        wait until falling_edge(cs_flash_out);
        sb.check(now - t_rise >= sm_per, "CS_FLASH high for only " & time'image(now - t_rise));
    end process;

    -- === Test sequence ===
    -- Wakes the flash, sets up the peripheral and reads the image back
    stim_proc : process

        -- Waits until the master is idle, with a limit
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

        -- One read; started tells whether the core stall was seen
        -- The core takes the word one clock after the stall and may ask for the next one at once
        procedure xip_read(
            byte    : in  unsigned(31 downto 0);
            result  : out std_logic_vector(31 downto 0);
            started : out boolean;
            idle    : in  natural := 20) is

            -- Waits for a level of the stall, with a limit
            procedure wait_stall(
                level : in  std_logic;
                seen  : out boolean) is
            begin
                seen := false;
                for i in 0 to 20000 loop
                    wait until rising_edge(mclk);
                    if disable_clk_cpu = level then
                        seen := true;
                        exit;
                    end if;
                end loop;
            end procedure;

            variable ended : boolean;
        begin
            addr         <= std_logic_vector(byte);
            en_mem_flash <= '0';
            wait_stall('1', started);
            wait_stall('0', ended);
            started      := started and ended;
            result       := rdata_flash;
            wait for 0 ns;

            -- Let the peripheral return to idle
            if idle > 0 then
                en_mem_flash <= '1';
                wait for idle * sm_per;
                wait until rising_edge(mclk);
            end if;
        end procedure;

        -- Reads one word of the image and compares it
        procedure check_word(
            tag  : string;
            word : natural) is
            variable rdw     : std_logic_vector(31 downto 0);
            variable started : boolean;
        begin
            xip_read(XIP_BASE + to_unsigned(4 * word, 32), rdw, started);
            sb.check_slv(tag, rdw, IMG(word));
        end procedure;

        -- Drops and raises the reset; the flash loads its image on the fall
        procedure reset_all is
        begin
            wait for 4 * sm_per;
            resetn <= '0';
            wait for 4 * sm_per;
            resetn <= '1';
            wait for 4 * sm_per;
        end procedure;

        -- Group 1: the flash is asleep after reset
        procedure test_asleep is
        begin
            report "=== GROUP 1: pre-wake (deep power-down) ===" severity note;
            sb.check_bit("flash asleep at reset", flash_awake, '0');
        end procedure;

        -- Group 2: wake-up opcode as a normal transfer
        procedure test_wake is
        begin
            report "=== GROUP 2: deep-power-down wake-up ===" severity note;

            -- Eight-bit master with the flash path off
            bus_write(smclk, pbus, RegSlotSPIxCR, x"000000C0");

            -- Send the opcode in a chip-select frame; the wake starts at its end
            tb_flash_csn <= '0';
            wait for 2 * sm_per;
            bus_write(smclk, pbus, RegSlotSPIxTX, x"000000AB");
            wait_master_done;
            wait for 2 * sm_per;
            tb_flash_csn <= '1';

            -- Turn the master off
            bus_write(smclk, pbus, RegSlotSPIxCR, x"00000000");

            -- Wait for the wake-up time
            wait until flash_awake = '1' for 60 us;
            sb.check_bit("flash awake after 0xAB + tRDPD", flash_awake, '1');
        end procedure;

        -- Group 3: flash path setup
        procedure test_enable is
            variable rdw : std_logic_vector(31 downto 0);
        begin
            report "=== GROUP 3: enable XIP ===" severity note;

            -- Offset that maps the window onto flash word 0
            bus_write(smclk, pbus, RegSlotSPIxFOS, FOS_VAL);
            bus_read(smclk, pbus, read_data, RegSlotSPIxFOS, rdw);
            sb.check_slv("SPIxFOS readback", rdw(23 downto 0), FOS_VAL(23 downto 0));

            -- Flash path on, 32-bit words with the received bytes swapped
            bus_write(smclk, pbus, RegSlotSPIxCR, x"000900C8");
            sb.check_bit("no XIP stall while idle", disable_clk_cpu, '0');
        end procedure;

        -- Group 4: read the image
        procedure test_image is
            variable rdw     : std_logic_vector(31 downto 0);
            variable started : boolean;
        begin
            report "=== GROUP 4: XIP reads ===" severity note;
            for i in IMG'range loop
                xip_read(XIP_BASE + to_unsigned(4 * i, 32), rdw, started);
                sb.check_true("XIP stall asserted for word " & integer'image(i), started);
                sb.check_slv("XIP read 0x2000" & integer'image(i) & " == image", rdw, IMG(i));
            end loop;
        end procedure;

        -- Group 5: a second read gives the same word
        procedure test_reread is
        begin
            report "=== GROUP 5: deterministic re-read ===" severity note;
            check_word("XIP re-read word 2 stable", 2);
        end procedure;

        -- Group 6: addresses out of order
        procedure test_out_of_order is
        begin
            report "=== GROUP 6: out-of-order reads ===" severity note;
            check_word("XIP read word 5 (out of order)", 5);
            check_word("XIP read word 3 (out of order)", 3);
            check_word("XIP read word 9 (out of order)", 9);
        end procedure;

        -- Group 7: the core also puts half-word and byte addresses on the bus; each returns its whole word
        procedure test_word_aligned is
            variable rdw     : std_logic_vector(31 downto 0);
            variable started : boolean;
        begin
            report "=== GROUP 7: addresses inside a word ===" severity note;
            for offset in 1 to 3 loop
                xip_read(XIP_BASE + to_unsigned(4 * 3 + offset, 32), rdw, started);
                sb.check_slv("G7 word 3 read at byte " & integer'image(offset), rdw, IMG(3));
                check_word("G7 next word after byte " & integer'image(offset), 4);
                xip_read(XIP_BASE + to_unsigned(4 * 5 + offset, 32), rdw, started);
                sb.check_slv("G7 word 5 in sequence at byte " & integer'image(offset), rdw, IMG(5));
                xip_read(XIP_BASE + to_unsigned(4 * 5 + offset, 32), rdw, started);
                sb.check_slv("G7 word 5 once more at byte " & integer'image(offset), rdw, IMG(5));
            end loop;
        end procedure;

        -- Group 8: reads back to back at several clock ratios
        procedure test_ratios is
            type words_t is array (natural range <>) of natural;
            constant WORDS : words_t := (0, 1, 2, 3, 7, 8, 2, 9, 5, 6, 6, 0);
            variable rdw     : std_logic_vector(31 downto 0);
            variable started : boolean;
            variable bad     : natural;
            variable lost    : natural;
        begin
            report "=== GROUP 8: clock ratios ===" severity note;
            for r in RATIOS'range loop
                sm_per <= RATIOS(r).sm;
                mc_per <= RATIOS(r).mc;
                wait for 100 * sm_per;
                wait until rising_edge(mclk);
                bad  := 0;
                lost := 0;
                for round in 1 to 10 loop
                    -- New delays in the netlist
                    skew_draw <= skew_draw + 1;
                    for w in WORDS'range loop
                        xip_read(XIP_BASE + to_unsigned(4 * WORDS(w), 32), rdw, started, 0);
                        if not started then
                            lost := lost + 1;
                        elsif rdw /= IMG(WORDS(w)) then
                            bad := bad + 1;
                        end if;
                    end loop;
                end loop;
                en_mem_flash <= '1';
                sb.check_true("G8 ratio " & integer'image(r) & " wrong words: " & integer'image(bad), bad = 0);
                sb.check_true("G8 ratio " & integer'image(r) & " reads without end: " & integer'image(lost), lost = 0);
            end loop;
        end procedure;

        -- Group 9: the edges of the two clocks in small steps past each other
        procedure test_edges is
            variable rdw     : std_logic_vector(31 downto 0);
            variable started : boolean;
            variable bad     : natural := 0;
        begin
            report "=== GROUP 9: clock edges close together ===" severity note;
            for n in 0 to 65 loop
                skew_draw <= skew_draw + 1;
                sm_per    <= 0 ns;
                mc_per    <= 0 ns;
                wait for 1 us;
                sm_per <= 40 ns after 1600 ps;
                mc_per <= 80 ns after (n mod 33) * 100 ps;
                wait until rising_edge(mclk);
                for w in n to n + 3 loop
                    xip_read(XIP_BASE + to_unsigned(4 * (w mod 10), 32), rdw, started);
                    if not started or rdw /= IMG(w mod 10) then
                        bad := bad + 1;
                    end if;
                end loop;
                exit when bad > 0;
            end loop;
            sb.check_true("G9 reads wrong or without end: " & integer'image(bad), bad = 0);
        end procedure;

        -- Group 10: the flash path or the master goes off in a read; reads must work again after BUSY = 0
        procedure test_disable is
            type words_t is array (0 to 1) of std_logic_vector(31 downto 0);
            constant CR_OFF : words_t := (x"000100C8", x"00090048");
        begin
            report "=== GROUP 10: disable in a read ===" severity note;
            sm_per <= RATIOS(2).sm;
            mc_per <= RATIOS(2).mc;
            for n in 0 to 31 loop
                skew_draw <= skew_draw + 1;
                wait for 100 * sm_per;
                wait until rising_edge(mclk);
                addr         <= std_logic_vector(XIP_BASE);
                en_mem_flash <= '0';
                wait until rising_edge(mclk) and disable_clk_cpu = '1' for 100 * mc_per;
                en_mem_flash <= '1';
                wait for 5 * n * sm_per;
                bus_write(smclk, pbus, RegSlotSPIxCR, CR_OFF(n mod 2));
                wait_master_done;
                bus_write(smclk, pbus, RegSlotSPIxCR, x"000900C8");
                wait until rising_edge(mclk);

                -- Two reads, so that the request toggle has both values in turn
                check_word("G10 first read after disable " & integer'image(n), 2);
                check_word("G10 second read after disable " & integer'image(n), 3);
            end loop;
        end procedure;

    begin
        sm_per <= RATIOS(0).sm;
        mc_per <= RATIOS(0).mc;
        wait until rising_edge(mclk);
        reset_all;

        test_asleep;
        test_wake;
        test_enable;
        test_image;
        test_reread;
        test_out_of_order;
        test_word_aligned;
        test_ratios;
        test_edges;
        test_disable;

        wait for 1 us;
        sb.finish("SPI FLASH XIP TB");
        wait;
    end process;

end architecture sim;
