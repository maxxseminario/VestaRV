-- Boots a program from SPI flash, through the real boot ROM: software/boottest, or the ISA test SPIFMrvc
-- The program puts its verdict on port 4; a trap or no verdict in time is a failure

library ieee;
use ieee.std_logic_1164.all;
use work.MemoryMap.all;

entity flash_boot_tb is
    generic (
        -- Flash image, a path of 29 characters
        FLASH_IMAGE : string := "software/boottest/xxxboot.rcf"
    );
end entity;

architecture sim of flash_boot_tb is
    -- === Signal declarations ===
    -- Clocks and reset
    signal clk_hfxt : std_logic := '0';
    signal clk_lfxt : std_logic := '0';
    signal resetn   : std_logic := '0';

    -- Port 1, its pads, the flash data and load strobe, and the verdict
    signal prt1_in  : std_logic_vector(7 downto 0);
    signal prt1_out : std_logic_vector(7 downto 0);
    signal prt1_dir : std_logic_vector(7 downto 0);
    signal pads     : std_logic_vector(7 downto 0);
    signal miso     : std_logic;
    signal load     : std_logic := '0';
    signal verdict  : std_logic_vector(7 downto 0);
begin
    -- === Clocks and pins ===
    -- 24 MHz and 32.768 kHz crystals
    clk_hfxt <= not clk_hfxt after 20.833 ns;
    clk_lfxt <= not clk_lfxt after 15.259 us;
    resetn   <= '1' after 20 us;

    -- Port 1 pads, low when the chip does not drive them
    pads_gen: for i in pads'range generate
        pads(i) <= prt1_out(i) when prt1_dir(i) = '0' else '0';
    end generate;

    -- Port 1 carries both clocks, the flash data and the boot strap
    pins_proc: process(all)
    begin
        prt1_in <= pads;
        prt1_in(pnum_gpio0_hfxt) <= clk_hfxt;
        prt1_in(pnum_gpio0_lfxt) <= clk_lfxt;
        prt1_in(pnum_gpio0_miso) <= miso;
        prt1_in(pnum_gpio0_boot) <= '1';
    end process;

    -- === Flash model ===
    -- The flash model reads its image on the rising edge
    load <= '1' after 1 us;

    -- Flash with the program
    flash: entity work.serial_flash
        generic map (
            ProgramAddress       => 0,
            RamSizeBytes         => 16#8100#,
            SwapBytesIn32BitWord => false
        )
        port map (
            CSb           => pads(pnum_gpio0_cs_flash),
            SPCLK         => pads(pnum_gpio0_spi_clk),
            MOSI          => pads(pnum_gpio0_mosi),
            MISO          => miso,
            mem_reset     => load,
            awake         => open,
            RAM_FILE_PATH => FLASH_IMAGE
        );

    -- === Device under test ===
    -- MCU that boots from the flash
    dut: entity work.MCU
        port map (
            resetn_in => resetn,
            prt1_in   => prt1_in,
            prt1_out  => prt1_out,
            prt1_dir  => prt1_dir,
            prt2_in   => (others => '1'),
            prt3_in   => (others => '0'),
            prt4_in   => (others => '0'),
            prt5_in   => (others => '0'),
            prt6_in   => (others => '0'),
            prt4_out  => verdict
        );

    -- === Verdict ===
    -- Verdict and watchdog
    verdict_proc: process
    begin
        wait until resetn = '1';
        wait until verdict = x"5A" or verdict(7) = '1' or pads(pnum_gpio0_trap) = '1' for 25 ms;
        assert verdict = x"5A"
            report "flash_boot_tb: verdict " & to_hstring(verdict) & " (5A passes, 80 fails)"
            severity failure;
        report "ALL CHECKS PASSED";
        std.env.finish;
    end process;
end architecture;
