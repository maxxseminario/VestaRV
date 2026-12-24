-- UART1 blocks of MCU.template.vhd, spliced by python/mcu_vhd.py when peripherals.uart1 is true.

--@UART1BLOCK:uart1-instance@
    uart1: entity work.UART
        port map (
            clk         => smclk,
            resetn       => resetn,

            irq_rc       => irq_uart1_rc,
            irq_te       => irq_uart1_te,
            irq_tc       => irq_uart1_tc,

            --@GEN:bus:uart1@

            TX_OUT      => tx1_out,
            TX_DIR      => tx1_dir,
            TX_REN      => tx1_ren,

            RX_IN       => rx1_in,
            RX_OUT      => rx1_out,
            RX_DIR      => rx1_dir,
            RX_REN      => rx1_ren
    );
