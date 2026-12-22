-- SPI1 blocks of MCU.template.vhd, spliced by python/mcu_vhd.py when peripherals.spi1 is true.

--@SPI1BLOCK:spi1-pad-decls@
    signal cs1_in           : std_logic;
    signal miso1_in, miso1_out, miso1_dir, miso1_ren, miso1_ren_in : std_logic;
    signal mosi1_in, mosi1_out, mosi1_dir, mosi1_ren, mosi1_ren_in : std_logic;
    signal sck1_in, sck1_out, sck1_dir, sck1_ren, sck1_ren_in : std_logic;

--@SPI1BLOCK:spi1-instance@
    spi1: entity work.SPI
        generic map (
            ENABLE_EXTENDED_MEM => false
        )
        port map (
            clk             => smclk,
            mclk            => mclk,
            resetn          => resetn,
            irq_tc          => irq_spi1_tc,
            irq_te          => irq_spi1_te,

            --@GEN:bus:spi1@

            cs_in       => cs1_in,

            sck_in      => sck1_in,
            sck_out     => sck1_out,
            sck_dir     => sck1_dir,
            sck_ren     => sck1_ren,
            sck_ren_in  => sck1_ren_in,

            mosi_in     => mosi1_in,
            mosi_out    => mosi1_out,
            mosi_dir    => mosi1_dir,
            mosi_ren    => mosi1_ren,
            mosi_ren_in => mosi1_ren_in,

            miso_in     => miso1_in,
            miso_out    => miso1_out,
            miso_dir    => miso1_dir,
            miso_ren    => miso1_ren,
            miso_ren_in => miso1_ren_in,

            en_mem_flash    => '1',
            clk_mem_flash   => '1',
            mab             => (others => '1'),
            rdata_flash     => open,
            disable_clk_cpu => open,

            cs_flash_out   => open,
            cs_flash_dir   => open,
            cs_flash_ren   => open
    );
