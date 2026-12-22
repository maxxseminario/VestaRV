-- I2C1 blocks of MCU.template.vhd, spliced by python/mcu_vhd.py when peripherals.i2c1 is true.

--@I2C1BLOCK:i2c1-pad-decls@
    signal sda1_in, sda1_out, sda1_dir, sda1_ren, sda1_ren_in : std_logic;
    signal scl1_in, scl1_out, scl1_dir, scl1_ren, scl1_ren_in : std_logic;

--@I2C1BLOCK:i2c1-instance@
    i2c1: entity work.I2C
        generic map (
            default_SAD => i2c1_default_SAD
        )
        port map
        (
            smclk           => smclk,
            resetn          => resetn,

            irq_str         => irq_i2c1_str,
            irq_spr         => irq_i2c1_spr,
            irq_msts        => irq_i2c1_msts,
            irq_msps        => irq_i2c1_msps,
            irq_marb        => irq_i2c1_marb,
            irq_mtxe        => irq_i2c1_mtxe,
            irq_mnr         => irq_i2c1_mnr,
            irq_mxc         => irq_i2c1_mxc,
            irq_sa          => irq_i2c1_sa,
            irq_stxe        => irq_i2c1_stxe,
            irq_sovf        => irq_i2c1_sovf,
            irq_snr         => irq_i2c1_snr,
            irq_sxc         => irq_i2c1_sxc,

            --@GEN:bus:i2c1@

            SCL_IN          => scl1_in,
            SCL_OUT         => scl1_out,
            SCL_DIR         => scl1_dir,
            SCL_REN_in      => scl1_ren_in,
            SCL_REN         => scl1_ren,

            SDA_IN          => sda1_in,
            SDA_OUT         => sda1_out,
            SDA_DIR         => sda1_dir,
            SDA_REN_in      => sda1_ren_in,
            SDA_REN         => sda1_ren
    );
