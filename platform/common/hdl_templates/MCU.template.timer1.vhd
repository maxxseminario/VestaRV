-- TIMER1 blocks of MCU.template.vhd, spliced by python/mcu_vhd.py when peripherals.timer1 is true.

--@TIMER1BLOCK:timer1-pad-decls@
    signal t1_cmp0_out, t1_cmp0_dir, t1_cmp0_ren, t1_cmp0_ren_in : std_logic;
    signal t1_cmp1_out, t1_cmp1_dir, t1_cmp1_ren, t1_cmp1_ren_in : std_logic;
    signal t1_cap0_in, t1_cap0_dir, t1_cap0_ren, t1_cap0_ren_in : std_logic;
    signal t1_cap1_in, t1_cap1_dir, t1_cap1_ren, t1_cap1_ren_in, t1_cap1_out : std_logic;

--@TIMER1BLOCK:timer1-instance@
    timer1 : entity work.TIMER
        port map (
            mclk         => mclk,
            smclk        => smclk,
            clk_lfxt     => clk_lfxt,
            clk_hfxt     => clk_hfxt,
            resetn       => resetn,

            irq_cap0     => irq_tim1_cap0,
            irq_cap1     => irq_tim1_cap1,
            irq_ovf      => irq_tim1_ovf,
            irq_cmp0     => irq_tim1_cmp0,
            irq_cmp1     => irq_tim1_cmp1,
            irq_cmp2     => irq_tim1_cmp2,
            clk_req      => tim1_clk_req,
            --@GEN:evfab-taps:timer1@

            --@GEN:bus:timer1@

            cmp0_ren_in  => t1_cmp0_ren_in,
            cmp0_out     => t1_cmp0_out,
            cmp0_dir     => t1_cmp0_dir,
            cmp0_ren     => t1_cmp0_ren,

            cmp1_ren_in  => t1_cmp1_ren_in,
            cmp1_out     => t1_cmp1_out,
            cmp1_dir     => t1_cmp1_dir,
            cmp1_ren     => t1_cmp1_ren,

            cap0_ren_in  => t1_cap0_ren_in,
            cap0_ren     => t1_cap0_ren,
            cap0_dir     => t1_cap0_dir,
            cap0_in      => t1_cap0_in,

            cap1_ren_in  => t1_cap1_ren_in,
            cap1_ren     => t1_cap1_ren,
            cap1_dir     => t1_cap1_dir,
            cap1_in      => t1_cap1_in
    );
