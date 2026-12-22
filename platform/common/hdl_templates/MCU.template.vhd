library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
library work;
use work.constants.all;
use work.MemoryMap.all;

entity MCU is
    port (
        resetn_in   : in    std_logic;
        resetn_out  : out   std_logic;
        resetn_dir  : out   std_logic;
        resetn_ren  : out   std_logic;

        prt1_in         : in    std_logic_vector(7 downto 0);
        prt1_out        : out   std_logic_vector(7 downto 0);
        prt1_dir        : out   std_logic_vector(7 downto 0);
        prt1_ren        : out   std_logic_vector(7 downto 0);

        prt2_in         : in    std_logic_vector(7 downto 0);
        prt2_out        : out   std_logic_vector(7 downto 0);
        prt2_dir        : out   std_logic_vector(7 downto 0);
        prt2_ren        : out   std_logic_vector(7 downto 0);

        prt3_in         : in    std_logic_vector(7 downto 0);
        prt3_out        : out   std_logic_vector(7 downto 0);
        prt3_dir        : out   std_logic_vector(7 downto 0);
        prt3_ren        : out   std_logic_vector(7 downto 0);

        prt4_in         : in    std_logic_vector(7 downto 0);
        prt4_out        : out   std_logic_vector(7 downto 0);
        prt4_dir        : out   std_logic_vector(7 downto 0);
        prt4_ren        : out   std_logic_vector(7 downto 0);

        prt5_in         : in    std_logic_vector(7 downto 0);
        prt5_out        : out   std_logic_vector(7 downto 0);
        prt5_dir        : out   std_logic_vector(7 downto 0);
        prt5_ren        : out   std_logic_vector(7 downto 0);

        prt6_in         : in    std_logic_vector(7 downto 0);
        prt6_out        : out   std_logic_vector(7 downto 0);
        prt6_dir        : out   std_logic_vector(7 downto 0);
        prt6_ren        : out   std_logic_vector(7 downto 0);

        --@GEN:pinmux-ports@
        --@GEN:a0-ports@
        --@GEN:dmi-ports@
        --@GEN:jtag-ports@
        --@GEN:overlay-ports@
    );
end entity;

architecture behav of MCU is

    signal resetn           : std_logic;
    signal resetn_por       : std_logic;
    signal irq_tielow       : std_logic;
    signal sleep_cpu        : std_logic;
    signal mclk             : std_logic;
    signal smclk            : std_logic;
    signal clk_lfxt         : std_logic;
    signal clk_hfxt         : std_logic;
    signal clk_osc_dco0     : std_logic;
    signal clk_osc_dco1     : std_logic;

    --@GEN:irq-signal-decls@

    --@GEN:irq-gf-decls@

    --@GEN:sh-window-const@
    --@GEN:arb-fabric-decls@
    signal sh_en            : std_logic;
    signal sh_we            : std_logic_vector(3 downto 0);
    signal sh_addr          : std_logic_vector(SH_AW-1 downto 0);
    signal sh_wdata         : std_logic_vector(31 downto 0);
    --@GEN:memslv-decls@
    signal shslv_clint_sel  : std_logic;
    signal shslv_clint_en   : std_logic;
    signal shslv_rd_clint   : std_logic := '0';
    signal sh_rdata_mux     : std_logic_vector(31 downto 0);
    signal clint_rdata      : std_logic_vector(31 downto 0);
    --@GEN:clint-irq-decls@
    signal shslv_uart0_sel  : std_logic;
    signal shslv_uart0_en   : std_logic;
    signal shslv_rd_uart0   : std_logic := '0';
    signal uart0_sh_en_n    : std_logic;
    signal shslv_uart0_en_q : std_logic;
    signal sh_wen_n         : std_logic_vector(3 downto 0);
    signal uart0_sh_rdata   : std_logic_vector(31 downto 0);
    signal shslv_irtr_sel   : std_logic;
    signal shslv_irtr_en    : std_logic;
    signal shslv_rd_irtr    : std_logic := '0';
    signal irtr_rdata       : std_logic_vector(31 downto 0);
    --@GEN:meip-decl@
    signal shslv_pwr_sel    : std_logic;
    signal shslv_pwr_en     : std_logic;
    signal shslv_rd_pwr     : std_logic := '0';
    signal pwr_rdata        : std_logic_vector(31 downto 0);
    --@GEN:pd-decls@
    --@GEN:tile-raw-decls@
    --@GEN:mover-fabric-decls@
    --@GEN:i2c-fabric-decls@
    --@GEN:npu-fabric-decls@
    signal shslv_sys_sel,   shslv_sys_en    : std_logic;
    signal shslv_gpio0_sel, shslv_gpio0_en  : std_logic;
    signal shslv_spi0_sel,  shslv_spi0_en   : std_logic;
    signal shslv_rd_sys     : std_logic := '0';
    signal shslv_rd_gpio0   : std_logic := '0';
    signal shslv_rd_spi0    : std_logic := '0';
    signal sys_sh_en_n      : std_logic;
    signal gpio0_sh_en_n    : std_logic;
    signal spi0_sh_en_n     : std_logic;
    signal shslv_spi0_en_q  : std_logic;
    signal sys_sh_rdata     : std_logic_vector(31 downto 0);
    signal gpio0_sh_rdata   : std_logic_vector(31 downto 0);
    signal spi0_sh_rdata    : std_logic_vector(31 downto 0);
    signal shslv_mtx_sel,   shslv_mtx_en    : std_logic;
    signal shslv_rd_mtx     : std_logic := '0';
    signal mtx_rdata        : std_logic_vector(31 downto 0);

    --@GEN:i3c-decls@
    --@GEN:nfc-decls@
    --@GEN:rtc-decls@
    --@GEN:pwm-decls@
    --@GEN:ow-decls@
    --@GEN:dma-decls@
    --@GEN:trng-decls@
    --@GEN:i2ct-decls@
    --@GEN:evfab-decls@
    --@GEN:pinmux-decls@
    --@GEN:debug-decls@
    --@GEN:slot12-decls@
    --@GEN:overlay-decls@
    --@GEN:sh-master-decl@

    --@GEN:pgen-decls@

    signal mem_en_flash     : std_logic;
    signal clk_mem_flash    : std_logic;
    signal mab_flash        : std_logic_vector(31 downto 0);
    signal flash_dout       : std_logic_vector(31 downto 0);
    signal flash_ext_meming : std_logic;

    --@GEN:npu-mux-decls@

    signal en_dco0          : std_logic;
    signal en_dco1          : std_logic;
    signal DCO0_BIAS        : std_logic_vector(11 downto 0);
    signal DCO1_BIAS        : std_logic_vector(11 downto 0);
    signal reset_dco        : std_logic;

    constant afunc_none             : std_logic_vector(7 downto 0) := (others => '0');

    signal afunc1_af1_out, afunc1_af1_dir, afunc1_af1_ren : std_logic_vector(7 downto 0);
    signal afunc1_af2_out, afunc1_af2_dir, afunc1_af2_ren : std_logic_vector(7 downto 0);
    signal afunc1_af3_out, afunc1_af3_dir, afunc1_af3_ren : std_logic_vector(7 downto 0);
    signal afunc1_af4_out, afunc1_af4_dir, afunc1_af4_ren : std_logic_vector(7 downto 0);
    signal afunc1_af5_out, afunc1_af5_dir, afunc1_af5_ren : std_logic_vector(7 downto 0);
    signal afunc1_af6_out, afunc1_af6_dir, afunc1_af6_ren : std_logic_vector(7 downto 0);
    signal afunc1_af7_out, afunc1_af7_dir, afunc1_af7_ren : std_logic_vector(7 downto 0);
    signal afunc2_af2_out, afunc2_af2_dir, afunc2_af2_ren : std_logic_vector(7 downto 0);
    signal afunc2_af3_out, afunc2_af3_dir, afunc2_af3_ren : std_logic_vector(7 downto 0);
    signal afunc2_af4_out, afunc2_af4_dir, afunc2_af4_ren : std_logic_vector(7 downto 0);
    signal afunc2_af5_out, afunc2_af5_dir, afunc2_af5_ren : std_logic_vector(7 downto 0);
    signal afunc2_af6_out, afunc2_af6_dir, afunc2_af6_ren : std_logic_vector(7 downto 0);
    signal afunc2_af7_out, afunc2_af7_dir, afunc2_af7_ren : std_logic_vector(7 downto 0);
    signal afunc3_af2_out, afunc3_af2_dir, afunc3_af2_ren : std_logic_vector(7 downto 0);
    signal afunc3_af3_out, afunc3_af3_dir, afunc3_af3_ren : std_logic_vector(7 downto 0);
    signal afunc3_af4_out, afunc3_af4_dir, afunc3_af4_ren : std_logic_vector(7 downto 0);
    signal afunc3_af5_out, afunc3_af5_dir, afunc3_af5_ren : std_logic_vector(7 downto 0);
    signal afunc3_af6_out, afunc3_af6_dir, afunc3_af6_ren : std_logic_vector(7 downto 0);
    signal afunc3_af7_out, afunc3_af7_dir, afunc3_af7_ren : std_logic_vector(7 downto 0);
    signal afunc4_af2_out, afunc4_af2_dir, afunc4_af2_ren : std_logic_vector(7 downto 0);
    signal afunc4_af3_out, afunc4_af3_dir, afunc4_af3_ren : std_logic_vector(7 downto 0);
    signal afunc4_af4_out, afunc4_af4_dir, afunc4_af4_ren : std_logic_vector(7 downto 0);
    signal afunc4_af5_out, afunc4_af5_dir, afunc4_af5_ren : std_logic_vector(7 downto 0);
    signal afunc4_af6_out, afunc4_af6_dir, afunc4_af6_ren : std_logic_vector(7 downto 0);
    signal afunc4_af7_out, afunc4_af7_dir, afunc4_af7_ren : std_logic_vector(7 downto 0);
    signal p1_out, p1_dir, p1_ren : std_logic_vector(7 downto 0);
    signal afunc1_out, afunc1_dir, afunc1_ren : std_logic_vector(7 downto 0);
    signal afunc1_all_out, afunc1_all_dir, afunc1_all_ren : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal cs_flash_in, cs_flash_out, cs_flash_dir, cs_flash_ren : std_logic;
    signal miso_flash_in, miso_flash_out, miso_flash_dir, miso_flash_ren, miso_flash_ren_in : std_logic;
    signal mosi_flash_in, mosi_flash_out, mosi_flash_dir, mosi_flash_ren, mosi_flash_ren_in : std_logic;
    signal sck_flash_out, sck_flash_dir, sck_flash_ren, sck_flash_in, sck_flash_ren_in : std_logic;
    signal lfxt_in, lfxt_out, lfxt_dir, lfxt_ren, lfxt_ren_in : std_logic;
    signal hfxt_in, hfxt_out, hfxt_dir, hfxt_ren, hfxt_ren_in : std_logic;
    signal trap_out, trap_dir, trap_ren_in : std_logic;
    signal p2_out, p2_dir, p2_ren : std_logic_vector(7 downto 0);
    signal afunc2_out, afunc2_dir, afunc2_ren : std_logic_vector(7 downto 0);
    signal afunc2_af1_out, afunc2_af1_dir, afunc2_af1_ren : std_logic_vector(7 downto 0);
    signal afunc2_all_out, afunc2_all_dir, afunc2_all_ren : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal p2_afs           : std_logic_vector(23 downto 0);

    --@GEN:spi1-pad-decls@

    signal tx0_out, tx0_dir, tx0_ren, tx0_ren_in : std_logic;
    signal rx0_in, rx0_out, rx0_dir, rx0_ren, rx0_ren_in : std_logic;

    --@GEN:uart1-pad-decls@

    signal p3_out, p3_dir, p3_ren : std_logic_vector(7 downto 0);
    signal afunc3_out, afunc3_dir, afunc3_ren : std_logic_vector(7 downto 0);
    signal afunc3_af1_out, afunc3_af1_dir, afunc3_af1_ren : std_logic_vector(7 downto 0);
    signal afunc3_all_out, afunc3_all_dir, afunc3_all_ren : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal p3_afs           : std_logic_vector(23 downto 0);
    signal t0_cmp0_out, t0_cmp0_dir, t0_cmp0_ren, t0_cmp0_ren_in : std_logic;
    signal t0_cmp1_out, t0_cmp1_dir, t0_cmp1_ren, t0_cmp1_ren_in : std_logic;
    signal t0_cap0_in, t0_cap0_dir, t0_cap0_ren, t0_cap0_ren_in : std_logic;
    signal t0_cap1_in, t0_cap1_dir, t0_cap1_ren, t0_cap1_ren_in, t0_cap1_out : std_logic;

    --@GEN:timer1-pad-decls@

    signal p4_out, p4_dir, p4_ren : std_logic_vector(7 downto 0);
    signal afunc4_out, afunc4_dir, afunc4_ren : std_logic_vector(7 downto 0);
    signal afunc4_af1_out, afunc4_af1_dir, afunc4_af1_ren : std_logic_vector(7 downto 0);
    signal afunc4_all_out, afunc4_all_dir, afunc4_all_ren : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal p4_afs           : std_logic_vector(23 downto 0);
    signal sda0_in, sda0_out, sda0_dir, sda0_ren, sda0_ren_in : std_logic;
    signal scl0_in, scl0_out, scl0_dir, scl0_ren, scl0_ren_in : std_logic;

    --@GEN:i2c1-pad-decls@

    signal dtp0_out, dtp0_dir, dtp0_ren : std_logic;
    signal dtp1_out, dtp1_dir, dtp1_ren : std_logic;
    signal dtp2_out, dtp2_dir, dtp2_ren : std_logic;
    signal dtp3_out, dtp3_dir, dtp3_ren : std_logic;

    --@GEN:gpio4-decls@

    --@GEN:gpio5-decls@

begin

    resetn_out <= '1';
    resetn_dir <= PAD_DIR_INPUT_LEVEL;
    resetn_ren <= PAD_REN_ENABLE_LEVEL;

    lfxt_out <= '1';
    lfxt_dir <= PAD_DIR_INPUT_LEVEL;
    lfxt_ren <= PAD_REN_DISABLE_LEVEL;

    hfxt_out <= '1';
    hfxt_dir <= PAD_DIR_INPUT_LEVEL;
    hfxt_ren <= PAD_REN_DISABLE_LEVEL;

    trap_dir <= PAD_DIR_OUTPUT_LEVEL;

    cs_flash_in <= prt1_in(pnum_gpio0_cs_flash);
    miso_flash_in <= prt1_in(pnum_gpio0_miso);
    mosi_flash_in <= prt1_in(pnum_gpio0_mosi);
    sck_flash_in <= prt1_in(pnum_gpio0_spi_clk);
    sck_flash_ren_in <= p1_ren(pnum_gpio0_spi_clk);
    mosi_flash_ren_in <= p1_ren(pnum_gpio0_mosi);
    miso_flash_ren_in <= p1_ren(pnum_gpio0_miso);
    lfxt_in <= prt1_in(pnum_gpio0_lfxt);
    lfxt_ren_in <= p1_ren(pnum_gpio0_lfxt);
    hfxt_in <= prt1_in(pnum_gpio0_hfxt);
    hfxt_ren_in <= p1_ren(pnum_gpio0_hfxt);
    trap_ren_in <= p1_ren(pnum_gpio0_trap);

    afunc1_out <= (
        7 => p1_out(7),
        pnum_gpio0_trap => trap_out,
        pnum_gpio0_hfxt => hfxt_out,
        pnum_gpio0_lfxt => lfxt_out,
        pnum_gpio0_spi_clk => sck_flash_out,
        pnum_gpio0_mosi => mosi_flash_out,
        pnum_gpio0_miso => miso_flash_out,
        pnum_gpio0_cs_flash => cs_flash_out
    );

    afunc1_dir <= (
        7 => p1_dir(7),
        pnum_gpio0_trap => not trap_dir,
        pnum_gpio0_hfxt => not hfxt_dir,
        pnum_gpio0_lfxt => not lfxt_dir,
        pnum_gpio0_spi_clk => sck_flash_dir,
        pnum_gpio0_mosi => mosi_flash_dir,
        pnum_gpio0_miso => miso_flash_dir,
        pnum_gpio0_cs_flash => cs_flash_dir
    );

    afunc1_ren <= (
        7 => p1_ren(7),
        pnum_gpio0_trap => trap_ren_in,
        pnum_gpio0_hfxt => hfxt_ren,
        pnum_gpio0_lfxt => lfxt_ren,
        pnum_gpio0_spi_clk => sck_flash_ren,
        pnum_gpio0_mosi => mosi_flash_ren,
        pnum_gpio0_miso => miso_flash_ren,
        pnum_gpio0_cs_flash => cs_flash_ren
    );

    --@GEN:gpio0-af-spread@

    --@GEN:spi1-input-taps@

    tx0_ren_in <= p3_ren(pnum_gpio2_af1_tx0)
                  when p3_afs((3 * pnum_gpio2_af1_tx0) + 2 downto 3 * pnum_gpio2_af1_tx0) = "001"
                  else p2_ren(pnum_gpio1_tx0);
    rx0_ren_in <= p4_ren(5)
                  when p4_afs((3 * 5) + 2 downto 3 * 5) = "010"
                  else p3_ren(pnum_gpio2_af1_rx0)
                  when p3_afs((3 * pnum_gpio2_af1_rx0) + 2 downto 3 * pnum_gpio2_af1_rx0) = "001"
                  else p2_ren(pnum_gpio1_rx0);
    rx0_in <= prt4_in(5)
              when p4_afs((3 * 5) + 2 downto 3 * 5) = "010"
              else prt3_in(pnum_gpio2_af1_rx0)
              when p3_afs((3 * pnum_gpio2_af1_rx0) + 2 downto 3 * pnum_gpio2_af1_rx0) = "001"
              else prt2_in(pnum_gpio1_rx0);

    --@GEN:uart1-input-muxes@

    --@GEN:gpio1-primary-planes@

    --@GEN:gpio1-af1-planes@

    --@GEN:gpio1-af-spread@

    --@GEN:gpio2-timer-muxes@

    --@GEN:gpio2-primary-planes@

    --@GEN:gpio2-af1-planes@

    --@GEN:gpio2-af-spread@

    --@GEN:i2c-input-muxes@

    --@GEN:gpio3-primary-planes@

    --@GEN:gpio3-af1-planes@

    --@GEN:gpio3-af-spread@

        --@GEN:irq-comb@

    --@GEN:npu-sleep-comment@
    sleep_cpu <= flash_ext_meming;

    --@GEN:hart0-instance@

    mp_arb0: entity work.mp_arbiter
        --@GEN:arb-generic@
        port map (
            clk    => mclk,
            resetn => resetn,
            req    => arb_req,
            we     => arb_we,
            addr   => arb_addr,
            wdata  => arb_wdata,
            lock   => arb_lock,
            gnt    => arb_gnt,
            done   => arb_done,
            rdata  => arb_rdata,
            s_en    => sh_en,
            s_master => sh_master,
            s_we    => sh_we_raw,
            s_addr  => sh_addr,
            s_wdata => sh_wdata,
            --@GEN:arb-stall@
            s_rdata => sh_rdata_mux
        );

    resv0: entity work.resv_unit
        --@GEN:resv-generic@
        port map (
            clk        => mclk,
            resetn     => resetn,
            lr_sc      => arb_lrsc,
            gnt        => arb_gnt,
            s_en       => sh_en,
            s_we       => sh_we_raw,
            s_addr     => sh_addr,
            s_we_gated => sh_we,
            sc_fail    => arb_scfail,
            resv_valid_o => arb_resvvld
        );

    --@GEN:shslv-banner@
    --@GEN:shslv-subdecode@

    --@GEN:shslv-rd-sel@

    --@GEN:rdata-bridge@

    --@GEN:sh-rdata-mux@

    --@GEN:polarity-shims@

    --@GEN:clint-instance@

    --@GEN:irq-router-instance@

    --@GEN:mutex-instance@
    --@GEN:i3c-instance@
    --@GEN:nfc-instance@
    --@GEN:rtc-instance@
    --@GEN:pwm-instance@
    --@GEN:ow-instance@
    --@GEN:dma-instance@
    --@GEN:trng-instance@
    --@GEN:i2ct-instance@
    --@GEN:evfab-instance@
    --@GEN:pinmux-instance@

    --@GEN:pwr-instance@
    --@GEN:debug-instance@

    --@GEN:slot12-instances@
    --@GEN:overlay-instance@

    --@GEN:tile-rstn@

    --@GEN:iso-clamps@

    --@GEN:shared-ram-banks@

    --@GEN:tile-instances@
    --@GEN:tcm-apertures@

    system0: entity work.SYSTEM
        port map (
            clk_lfxt_in   => lfxt_in,
            clk_hfxt_in   => hfxt_in,
            clk_dco0_in   => clk_osc_dco0,
            clk_dco1_in   => clk_osc_dco1,

            resetn_in      => resetn_in,
            resetn_por     => resetn_por,
            resetn_sys     => resetn,

            irq_sys_wdt   => irq_sys_wdt,
            wdt_irq_routed   => wdt_irq_routed,
            wdt_irq_complete => wdt_irq_complete,

            --@GEN:bus:system0@

            mclk_out      => mclk,
            smclk_out     => smclk,
            clk_lfxt_out  => clk_lfxt,
            clk_hfxt_out  => clk_hfxt,

            en_dco0_out   => en_dco0,
            DCO0_BIAS     => DCO0_BIAS,

            en_dco1_out   => en_dco1,
            DCO1_BIAS     => DCO1_BIAS,

            PGEN_mem      => pgen_mem,
            --@GEN:timer1-clk-req@
            tim0_clk_req  => tim0_clk_req
    );

    gpio0: entity work.GPIO
        generic map (
            num_pins        => 8,
            NUM_AFS         => GPIO_NUM_AFS,
            PadOUTPosLogic  => true,
            PadDIRPosLogic  => false,
            PadRENPosLogic  => false,
            RstValPxOUT     => RstValP1OUT,
            RstValPxDIR     => RstValP1DIR,
            RstValPxSEL     => RstValP1SEL,
            RstValPxREN     => RstValP1REN,
            RstValPxAFS     => RstValP1AFS
        )
        port map (
            resetn           => resetn,
            irq              => irq_gpio0,
            --@GEN:evfab-taps:gpio0@

            --@GEN:bus:gpio0@

            prt_in          => prt1_in,
            prt_out_out     => prt1_out,
            prt_dir_out     => prt1_dir,
            prt_ren_out     => prt1_ren,

            PxOUT_out       => p1_out,
            PxDIR_out       => p1_dir,
            PxREN_out       => p1_ren,
            PxSEL_out       => open,
            PxAFS_out       => open,

            alt_func_out_in => afunc1_all_out,
            alt_func_dir_in => afunc1_all_dir,
            alt_func_ren_in => afunc1_all_ren
    );

    gpio1: entity work.GPIO
        generic map (
            num_pins        => 8,
            NUM_AFS         => GPIO_NUM_AFS,
            PadOUTPosLogic  => true,
            PadDIRPosLogic  => false,
            PadRENPosLogic  => false,
            RstValPxOUT     => RstValP2OUT,
            RstValPxDIR     => RstValP2DIR,
            RstValPxSEL     => RstValP2SEL,
            RstValPxREN     => RstValP2REN,
            RstValPxAFS     => RstValP2AFS
        )
        port map (
            resetn           => resetn,
            irq              => irq_gpio1,

            --@GEN:bus:gpio1@

            prt_in          => prt2_in,
            prt_out_out     => prt2_out,
            prt_dir_out     => prt2_dir,
            prt_ren_out     => prt2_ren,

            PxOUT_out       => p2_out,
            PxDIR_out       => p2_dir,
            PxREN_out       => p2_ren,
            PxSEL_out       => open,
            PxAFS_out       => p2_afs,

            alt_func_out_in => afunc2_all_out,
            alt_func_dir_in => afunc2_all_dir,
            alt_func_ren_in => afunc2_all_ren
    );

    gpio2: entity work.GPIO
        generic map (
            num_pins        => 8,
            NUM_AFS         => GPIO_NUM_AFS,
            PadOUTPosLogic  => true,
            PadDIRPosLogic  => false,
            PadRENPosLogic  => false,
            RstValPxOUT     => RstValP3OUT,
            RstValPxDIR     => RstValP3DIR,
            RstValPxSEL     => RstValP3SEL,
            RstValPxREN     => RstValP3REN,
            RstValPxAFS     => RstValP3AFS
        )
        port map (
            resetn           => resetn,
            irq              => irq_gpio2,

            --@GEN:bus:gpio2@

            prt_in          => prt3_in,
            prt_out_out     => prt3_out,
            prt_dir_out     => prt3_dir,
            prt_ren_out     => prt3_ren,

            PxOUT_out       => p3_out,
            PxDIR_out       => p3_dir,
            PxREN_out       => p3_ren,
            PxSEL_out       => open,
            PxAFS_out       => p3_afs,

            alt_func_out_in => afunc3_all_out,
            alt_func_dir_in => afunc3_all_dir,
            alt_func_ren_in => afunc3_all_ren
    );

    gpio3: entity work.GPIO
        generic map (
            num_pins        => 8,
            NUM_AFS         => GPIO_NUM_AFS,
            PadOUTPosLogic  => true,
            PadDIRPosLogic  => false,
            PadRENPosLogic  => false,
            RstValPxOUT     => RstValP4OUT,
            RstValPxDIR     => RstValP4DIR,
            RstValPxSEL     => RstValP4SEL,
            RstValPxREN     => RstValP4REN,
            RstValPxAFS     => RstValP4AFS
        )
        port map (
            resetn          => resetn,
            irq             => irq_gpio3,

            --@GEN:bus:gpio3@

            prt_in          => prt4_in,
            prt_out_out     => prt4_out,
            prt_dir_out     => prt4_dir,
            prt_ren_out     => prt4_ren,

            PxOUT_out       => p4_out,
            PxDIR_out       => p4_dir,
            PxREN_out       => p4_ren,
            PxSEL_out       => open,
            PxAFS_out       => p4_afs,

            alt_func_out_in => afunc4_all_out,
            alt_func_dir_in => afunc4_all_dir,
            alt_func_ren_in => afunc4_all_ren
    );

    --@GEN:gpio4-instance@

    --@GEN:gpio5-instance@

    spi0: entity work.SPI
        generic map (
            ENABLE_EXTENDED_MEM => true
        )
        port map (
            clk             => smclk,
            mclk            => mclk,
            resetn          => resetn,
            irq_tc          => irq_spi0_tc,
            irq_te          => irq_spi0_te,

            --@GEN:bus:spi0@

            cs_in       => cs_flash_in,

            sck_in      => sck_flash_in,
            sck_out     => sck_flash_out,
            sck_dir     => sck_flash_dir,
            sck_ren     => sck_flash_ren,
            sck_ren_in  => sck_flash_ren_in,

            mosi_in     => mosi_flash_in,
            mosi_out    => mosi_flash_out,
            mosi_dir    => mosi_flash_dir,
            mosi_ren    => mosi_flash_ren,
            mosi_ren_in => mosi_flash_ren_in,

            miso_in     => miso_flash_in,
            miso_out    => miso_flash_out,
            miso_dir    => miso_flash_dir,
            miso_ren    => miso_flash_ren,
            miso_ren_in => miso_flash_ren_in,

            en_mem_flash    => mem_en_flash,
            clk_mem_flash   => clk_mem_flash,
            mab             => mab_flash,
            rdata_flash      => flash_dout,
            disable_clk_cpu => flash_ext_meming,

            cs_flash_out   => cs_flash_out,
            cs_flash_dir   => cs_flash_dir,
            cs_flash_ren   => cs_flash_ren
        );

    --@GEN:spi1-instance@

    uart0: entity work.UART
        port map (
            clk         => smclk,
            resetn       => resetn,

            irq_rc       => irq_uart0_rc,
            irq_te       => irq_uart0_te,
            irq_tc       => irq_uart0_tc,
            --@GEN:evfab-taps:uart0@

            --@GEN:bus:uart0@

            TX_OUT      => tx0_out,
            TX_DIR      => tx0_dir,
            TX_REN      => tx0_ren,

            RX_IN       => rx0_in,
            RX_OUT      => rx0_out,
            RX_DIR      => rx0_dir,
            RX_REN      => rx0_ren
    );

    --@GEN:uart1-instance@

    i2c0: entity work.I2C
        generic map (
            default_SAD => i2c0_default_SAD
        )
        port map
        (
            smclk           => smclk,
            resetn          => resetn,

            irq_str         => irq_i2c0_str,
            irq_spr         => irq_i2c0_spr,
            irq_msts        => irq_i2c0_msts,
            irq_msps        => irq_i2c0_msps,
            irq_marb        => irq_i2c0_marb,
            irq_mtxe        => irq_i2c0_mtxe,
            irq_mnr         => irq_i2c0_mnr,
            irq_mxc         => irq_i2c0_mxc,
            irq_sa          => irq_i2c0_sa,
            irq_stxe        => irq_i2c0_stxe,
            irq_sovf        => irq_i2c0_sovf,
            irq_snr         => irq_i2c0_snr,
            irq_sxc         => irq_i2c0_sxc,

            --@GEN:bus:i2c0@

            SCL_IN          => scl0_in,
            SCL_OUT         => scl0_out,
            SCL_DIR         => scl0_dir,
            SCL_REN_in      => scl0_ren_in,
            SCL_REN         => scl0_ren,

            SDA_IN          => sda0_in,
            SDA_OUT         => sda0_out,
            SDA_DIR         => sda0_dir,
            SDA_REN_in      => sda0_ren_in,
            SDA_REN         => sda0_ren
    );

    --@GEN:i2c1-instance@

    timer0 : entity work.TIMER
        port map (
            mclk         => mclk,
            smclk        => smclk,
            clk_lfxt     => clk_lfxt,
            clk_hfxt     => clk_hfxt,
            resetn       => resetn,

            irq_cap0     => irq_tim0_cap0,
            irq_cap1     => irq_tim0_cap1,
            irq_ovf      => irq_tim0_ovf,
            irq_cmp0     => irq_tim0_cmp0,
            irq_cmp1     => irq_tim0_cmp1,
            irq_cmp2     => irq_tim0_cmp2,
            clk_req      => tim0_clk_req,
            --@GEN:evfab-taps:timer0@

            --@GEN:bus:timer0@

            cmp0_ren_in  => t0_cmp0_ren_in,
            cmp0_out     => t0_cmp0_out,
            cmp0_dir     => t0_cmp0_dir,
            cmp0_ren     => t0_cmp0_ren,

            cmp1_ren_in  => t0_cmp1_ren_in,
            cmp1_out     => t0_cmp1_out,
            cmp1_dir     => t0_cmp1_dir,
            cmp1_ren     => t0_cmp1_ren,

            cap0_ren_in  => t0_cap0_ren_in,
            cap0_ren     => t0_cap0_ren,
            cap0_dir     => t0_cap0_dir,
            cap0_in      => t0_cap0_in,

            cap1_ren_in  => t0_cap1_ren_in,
            cap1_ren     => t0_cap1_ren,
            cap1_dir     => t0_cap1_dir,
            cap1_in      => t0_cap1_in
    );

    --@GEN:timer1-instance@

    --@GEN:npu-instance@

    --@GEN:analog-tie-offs@

    rom0: entity work.rom2k_hvt_pg
        port map (
            Q    => rom_q,
            CLK  => mclk,
            CEN  => rom_cen_n,
            A    => sh_addr(RomMacroAddrBits - 1 downto 0),
            EMA  => "000",
            PGEN => pgen_mem(0)
    );

    assert RomAddrBits = RomMacroAddrBits
        report "MCU: MemoryMap RomSize = " & integer'image(RomSize)
             & " bytes needs a " & integer'image(RomAddrBits)
             & "-bit ROM address, but rom0 is the rom2k_hvt_pg macro, which is "
             & integer'image(2 ** RomMacroAddrBits * 4) & " bytes with a "
             & integer'image(RomMacroAddrBits) & "-bit address. Swap the entity and "
             & "RomMacroAddrBits for a ROM macro of that size, or set memory.romSize = "
             & integer'image(2 ** RomMacroAddrBits * 4) & "."
        severity failure;

    --@GEN:npuram-instance@

    por: entity work.PowerOnResetCheng
        port map
        (
            resetn_in   => resetn_in,
            resetn_out  => resetn_por
    );

    --@GEN:irq-gf-instances@

    IrqGlitchyZeroTieLow: entity work.TieLow
    port map
    (
        Zero    => irq_tielow
    );

    reset_dco <= not resetn_por;
    dco0: entity work.OscillatorCurrentStarved
    port map
    (
        Reset   => reset_dco,
        En      => en_dco0,
        Freq    => DCO0_BIAS,
        ClkOut  => clk_osc_dco0
    );

    dco1: entity work.OscillatorCurrentStarved
    port map
    (
        Reset   => reset_dco,
        En      => en_dco1,
        Freq    => DCO1_BIAS,
        ClkOut  => clk_osc_dco1
    );

end architecture behav;
