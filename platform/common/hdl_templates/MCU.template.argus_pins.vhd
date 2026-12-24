-- Pins and alternate functions of the Argus MCU.vhd, spliced by python/mcu_vhd.py. The Argus output
-- is frozen; every other chip has them in pin_functions.vhd, written by python/pin_functions_vhd.py.

--@ARGUSPINS:pin-decls@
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

    signal cs1_in           : std_logic;
    signal miso1_in, miso1_out, miso1_dir, miso1_ren, miso1_ren_in : std_logic;
    signal mosi1_in, mosi1_out, mosi1_dir, mosi1_ren, mosi1_ren_in : std_logic;
    signal sck1_in, sck1_out, sck1_dir, sck1_ren, sck1_ren_in : std_logic;

    signal tx0_out, tx0_dir, tx0_ren, tx0_ren_in : std_logic;
    signal rx0_in, rx0_out, rx0_dir, rx0_ren, rx0_ren_in : std_logic;

    signal tx1_out, tx1_dir, tx1_ren, tx1_ren_in : std_logic;
    signal rx1_in, rx1_out, rx1_dir, rx1_ren, rx1_ren_in : std_logic;

    signal p3_out, p3_dir, p3_ren : std_logic_vector(7 downto 0);
    signal afunc3_out, afunc3_dir, afunc3_ren : std_logic_vector(7 downto 0);
    signal afunc3_af1_out, afunc3_af1_dir, afunc3_af1_ren : std_logic_vector(7 downto 0);
    signal afunc3_all_out, afunc3_all_dir, afunc3_all_ren : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal p3_afs           : std_logic_vector(23 downto 0);
    signal t0_cmp0_out, t0_cmp0_dir, t0_cmp0_ren, t0_cmp0_ren_in : std_logic;
    signal t0_cmp1_out, t0_cmp1_dir, t0_cmp1_ren, t0_cmp1_ren_in : std_logic;
    signal t0_cap0_in, t0_cap0_dir, t0_cap0_ren, t0_cap0_ren_in : std_logic;
    signal t0_cap1_in, t0_cap1_dir, t0_cap1_ren, t0_cap1_ren_in, t0_cap1_out : std_logic;

    signal t1_cmp0_out, t1_cmp0_dir, t1_cmp0_ren, t1_cmp0_ren_in : std_logic;
    signal t1_cmp1_out, t1_cmp1_dir, t1_cmp1_ren, t1_cmp1_ren_in : std_logic;
    signal t1_cap0_in, t1_cap0_dir, t1_cap0_ren, t1_cap0_ren_in : std_logic;
    signal t1_cap1_in, t1_cap1_dir, t1_cap1_ren, t1_cap1_ren_in, t1_cap1_out : std_logic;

    signal p4_out, p4_dir, p4_ren : std_logic_vector(7 downto 0);
    signal afunc4_out, afunc4_dir, afunc4_ren : std_logic_vector(7 downto 0);
    signal afunc4_af1_out, afunc4_af1_dir, afunc4_af1_ren : std_logic_vector(7 downto 0);
    signal afunc4_all_out, afunc4_all_dir, afunc4_all_ren : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal p4_afs           : std_logic_vector(23 downto 0);
    signal sda0_in, sda0_out, sda0_dir, sda0_ren, sda0_ren_in : std_logic;
    signal scl0_in, scl0_out, scl0_dir, scl0_ren, scl0_ren_in : std_logic;

    signal sda1_in, sda1_out, sda1_dir, sda1_ren, sda1_ren_in : std_logic;
    signal scl1_in, scl1_out, scl1_dir, scl1_ren, scl1_ren_in : std_logic;

    signal dtp0_out, dtp0_dir, dtp0_ren : std_logic;
    signal dtp1_out, dtp1_dir, dtp1_ren : std_logic;
    signal dtp2_out, dtp2_dir, dtp2_ren : std_logic;
    signal dtp3_out, dtp3_dir, dtp3_ren : std_logic;

--@ARGUSPINS:gpio4-pin-decls@
    signal p5_out, p5_dir, p5_ren : std_logic_vector(7 downto 0);
    signal p5_afs           : std_logic_vector(23 downto 0);
    signal afunc5_out, afunc5_dir, afunc5_ren : std_logic_vector(7 downto 0);
    signal afunc5_af1_out, afunc5_af1_dir, afunc5_af1_ren : std_logic_vector(7 downto 0);
    signal afunc5_all_out   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal afunc5_all_dir   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal afunc5_all_ren   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);

--@ARGUSPINS:gpio5-pin-decls@
    signal p6_out, p6_dir, p6_ren : std_logic_vector(7 downto 0);
    signal p6_afs           : std_logic_vector(23 downto 0);
    signal afunc6_out, afunc6_dir, afunc6_ren : std_logic_vector(7 downto 0);
    signal afunc6_af1_out, afunc6_af1_dir, afunc6_af1_ren : std_logic_vector(7 downto 0);
    signal afunc6_all_out   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal afunc6_all_dir   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal afunc6_all_ren   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);
    signal nfc0_rf_clk, nfc0_rf_rx, nfc0_field_detect : std_logic;

--@ARGUSPINS:nfc-pin-decls@
    signal nfc0_rf_txmod, nfc0_rf_tx_en, nfc0_afe_en : std_logic;

--@ARGUSPINS:pins@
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

    afunc1_af1_out <= (mosi1_out, sck1_out, t1_cmp1_out, t1_cmp0_out,
                      t0_cmp1_out, t0_cmp0_out, tx1_out, tx0_out);
    afunc1_af1_dir <= (mosi1_dir, sck1_dir, t1_cmp1_dir, t1_cmp0_dir,
                      t0_cmp1_dir, t0_cmp0_dir, tx1_dir, tx0_dir);
    afunc1_af1_ren <= (mosi1_ren, sck1_ren, t1_cmp1_ren, t1_cmp0_ren,
                      t0_cmp1_ren, t0_cmp0_ren, tx1_ren, tx0_ren);
    afunc1_af2_out <= (tx0_out, mosi1_out, sck1_out, t1_cmp1_out,
                      t1_cmp0_out, t0_cmp1_out, t0_cmp0_out, tx1_out);
    afunc1_af2_dir <= (tx0_dir, mosi1_dir, sck1_dir, t1_cmp1_dir,
                      t1_cmp0_dir, t0_cmp1_dir, t0_cmp0_dir, tx1_dir);
    afunc1_af2_ren <= (tx0_ren, mosi1_ren, sck1_ren, t1_cmp1_ren,
                      t1_cmp0_ren, t0_cmp1_ren, t0_cmp0_ren, tx1_ren);
    afunc1_af3_out <= (tx1_out, tx0_out, mosi1_out, sck1_out,
                      t1_cmp1_out, t1_cmp0_out, t0_cmp1_out, t0_cmp0_out);
    afunc1_af3_dir <= (tx1_dir, tx0_dir, mosi1_dir, sck1_dir,
                      t1_cmp1_dir, t1_cmp0_dir, t0_cmp1_dir, t0_cmp0_dir);
    afunc1_af3_ren <= (tx1_ren, tx0_ren, mosi1_ren, sck1_ren,
                      t1_cmp1_ren, t1_cmp0_ren, t0_cmp1_ren, t0_cmp0_ren);
    afunc1_af4_out <= (t0_cmp0_out, tx1_out, tx0_out, mosi1_out,
                      sck1_out, t1_cmp1_out, t1_cmp0_out, t0_cmp1_out);
    afunc1_af4_dir <= (t0_cmp0_dir, tx1_dir, tx0_dir, mosi1_dir,
                      sck1_dir, t1_cmp1_dir, t1_cmp0_dir, t0_cmp1_dir);
    afunc1_af4_ren <= (t0_cmp0_ren, tx1_ren, tx0_ren, mosi1_ren,
                      sck1_ren, t1_cmp1_ren, t1_cmp0_ren, t0_cmp1_ren);
    afunc1_af5_out <= (t0_cmp1_out, t0_cmp0_out, tx1_out, tx0_out,
                      mosi1_out, sck1_out, t1_cmp1_out, t1_cmp0_out);
    afunc1_af5_dir <= (t0_cmp1_dir, t0_cmp0_dir, tx1_dir, tx0_dir,
                      mosi1_dir, sck1_dir, t1_cmp1_dir, t1_cmp0_dir);
    afunc1_af5_ren <= (t0_cmp1_ren, t0_cmp0_ren, tx1_ren, tx0_ren,
                      mosi1_ren, sck1_ren, t1_cmp1_ren, t1_cmp0_ren);
    afunc1_af6_out <= (t1_cmp0_out, t0_cmp1_out, t0_cmp0_out, tx1_out,
                      tx0_out, mosi1_out, sck1_out, t1_cmp1_out);
    afunc1_af6_dir <= (t1_cmp0_dir, t0_cmp1_dir, t0_cmp0_dir, tx1_dir,
                      tx0_dir, mosi1_dir, sck1_dir, t1_cmp1_dir);
    afunc1_af6_ren <= (t1_cmp0_ren, t0_cmp1_ren, t0_cmp0_ren, tx1_ren,
                      tx0_ren, mosi1_ren, sck1_ren, t1_cmp1_ren);
    afunc1_af7_out <= (t1_cmp1_out, t1_cmp0_out, t0_cmp1_out, t0_cmp0_out,
                      tx1_out, tx0_out, mosi1_out, sck1_out);
    afunc1_af7_dir <= (t1_cmp1_dir, t1_cmp0_dir, t0_cmp1_dir, t0_cmp0_dir,
                      tx1_dir, tx0_dir, mosi1_dir, sck1_dir);
    afunc1_af7_ren <= (t1_cmp1_ren, t1_cmp0_ren, t0_cmp1_ren, t0_cmp0_ren,
                      tx1_ren, tx0_ren, mosi1_ren, sck1_ren);
    afunc1_all_out <= afunc1_af7_out & afunc1_af6_out & afunc1_af5_out & afunc1_af4_out & afunc1_af3_out &
                      afunc1_af2_out & afunc1_af1_out & afunc1_out;
    afunc1_all_dir <= afunc1_af7_dir & afunc1_af6_dir & afunc1_af5_dir & afunc1_af4_dir & afunc1_af3_dir &
                      afunc1_af2_dir & afunc1_af1_dir & afunc1_dir;
    afunc1_all_ren <= afunc1_af7_ren & afunc1_af6_ren & afunc1_af5_ren & afunc1_af4_ren & afunc1_af3_ren &
                      afunc1_af2_ren & afunc1_af1_ren & afunc1_ren;

    cs1_in   <= prt2_in(pnum_gpio1_cs1);
    miso1_in <= prt4_in(6)
                when p4_afs((3 * 6) + 2 downto 3 * 6) = "111"
                else prt2_in(pnum_gpio1_miso1);
    mosi1_in <= prt2_in(pnum_gpio1_mosi1);
    sck1_in  <= prt2_in(pnum_gpio1_sck1);
    sck1_ren_in <= p2_ren(pnum_gpio1_sck1);
    mosi1_ren_in <= p2_ren(pnum_gpio1_mosi1);
    miso1_ren_in <= p4_ren(6)
                    when p4_afs((3 * 6) + 2 downto 3 * 6) = "111"
                    else p2_ren(pnum_gpio1_miso1);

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

    tx1_ren_in <= p3_ren(pnum_gpio2_af1_tx1)
                  when p3_afs((3 * pnum_gpio2_af1_tx1) + 2 downto 3 * pnum_gpio2_af1_tx1) = "001"
                  else p2_ren(pnum_gpio1_tx1);
    rx1_ren_in <= p3_ren(pnum_gpio2_af1_rx1)
                  when p3_afs((3 * pnum_gpio2_af1_rx1) + 2 downto 3 * pnum_gpio2_af1_rx1) = "001"
                  else p2_ren(pnum_gpio1_rx1);
    rx1_in <= prt3_in(pnum_gpio2_af1_rx1)
              when p3_afs((3 * pnum_gpio2_af1_rx1) + 2 downto 3 * pnum_gpio2_af1_rx1) = "001"
              else prt2_in(pnum_gpio1_rx1);

    afunc2_out <= (
        pnum_gpio1_rx1 => rx1_out,
        pnum_gpio1_tx1 => tx1_out,
        pnum_gpio1_rx0 => rx0_out,
        pnum_gpio1_tx0 => tx0_out,
        pnum_gpio1_sck1 => sck1_out,
        pnum_gpio1_mosi1 => mosi1_out,
        pnum_gpio1_miso1 => miso1_out,
        0 => p2_out(0)
    );
    afunc2_dir <= (
        pnum_gpio1_rx1 => rx1_dir,
        pnum_gpio1_tx1 => tx1_dir,
        pnum_gpio1_rx0 => rx0_dir,
        pnum_gpio1_tx0 => tx0_dir,
        pnum_gpio1_sck1 => sck1_dir,
        pnum_gpio1_mosi1 => mosi1_dir,
        pnum_gpio1_miso1 => miso1_dir,
        0 => p2_dir(0)
    );
    afunc2_ren <= (
        pnum_gpio1_rx1 => rx1_ren,
        pnum_gpio1_tx1 => tx1_ren,
        pnum_gpio1_rx0 => rx0_ren,
        pnum_gpio1_tx0 => tx0_ren,
        pnum_gpio1_sck1 => sck1_ren,
        pnum_gpio1_mosi1 => mosi1_ren,
        pnum_gpio1_miso1 => miso1_ren,
        0 => p2_ren(0)
    );

    afunc2_af1_out <= (
        pnum_gpio1_af1_scl0 => scl0_out,
        pnum_gpio1_af1_sda0 => sda0_out,
        pnum_gpio1_af1_scl1 => scl1_out,
        pnum_gpio1_af1_sda1 => sda1_out,
        pnum_gpio1_af1_t1_cmp1 => t1_cmp1_out,
        pnum_gpio1_af1_t1_cmp0 => t1_cmp0_out,
        pnum_gpio1_af1_t0_cmp1 => t0_cmp1_out,
        pnum_gpio1_af1_t0_cmp0 => t0_cmp0_out
    );
    afunc2_af1_dir <= (
        pnum_gpio1_af1_scl0 => scl0_dir,
        pnum_gpio1_af1_sda0 => sda0_dir,
        pnum_gpio1_af1_scl1 => scl1_dir,
        pnum_gpio1_af1_sda1 => sda1_dir,
        pnum_gpio1_af1_t1_cmp1 => t1_cmp1_dir,
        pnum_gpio1_af1_t1_cmp0 => t1_cmp0_dir,
        pnum_gpio1_af1_t0_cmp1 => t0_cmp1_dir,
        pnum_gpio1_af1_t0_cmp0 => t0_cmp0_dir
    );
    afunc2_af1_ren <= (
        pnum_gpio1_af1_scl0 => scl0_ren,
        pnum_gpio1_af1_sda0 => sda0_ren,
        pnum_gpio1_af1_scl1 => scl1_ren,
        pnum_gpio1_af1_sda1 => sda1_ren,
        pnum_gpio1_af1_t1_cmp1 => t1_cmp1_ren,
        pnum_gpio1_af1_t1_cmp0 => t1_cmp0_ren,
        pnum_gpio1_af1_t0_cmp1 => t0_cmp1_ren,
        pnum_gpio1_af1_t0_cmp0 => t0_cmp0_ren
    );

    afunc2_af2_out <= (mosi1_out, tx0_out, t1_cmp1_out, sck1_out,
                      mosi1_out, t1_cmp1_out, t0_cmp0_out, tx1_out);
    afunc2_af2_dir <= (mosi1_dir, tx0_dir, t1_cmp1_dir, sck1_dir,
                      mosi1_dir, t1_cmp1_dir, t0_cmp0_dir, tx1_dir);
    afunc2_af2_ren <= (mosi1_ren, tx0_ren, t1_cmp1_ren, sck1_ren,
                      mosi1_ren, t1_cmp1_ren, t0_cmp0_ren, tx1_ren);
    afunc2_af3_out <= (tx0_out, t0_cmp0_out, sck1_out, mosi1_out,
                      tx0_out, sck1_out, t1_cmp0_out, t0_cmp1_out);
    afunc2_af3_dir <= (tx0_dir, t0_cmp0_dir, sck1_dir, mosi1_dir,
                      tx0_dir, sck1_dir, t1_cmp0_dir, t0_cmp1_dir);
    afunc2_af3_ren <= (tx0_ren, t0_cmp0_ren, sck1_ren, mosi1_ren,
                      tx0_ren, sck1_ren, t1_cmp0_ren, t0_cmp1_ren);
    afunc2_af4_out <= (tx1_out, t0_cmp1_out, mosi1_out, tx1_out,
                      tx1_out, tx0_out, t1_cmp1_out, t1_cmp0_out);
    afunc2_af4_dir <= (tx1_dir, t0_cmp1_dir, mosi1_dir, tx1_dir,
                      tx1_dir, tx0_dir, t1_cmp1_dir, t1_cmp0_dir);
    afunc2_af4_ren <= (tx1_ren, t0_cmp1_ren, mosi1_ren, tx1_ren,
                      tx1_ren, tx0_ren, t1_cmp1_ren, t1_cmp0_ren);
    afunc2_af5_out <= (t0_cmp0_out, t1_cmp0_out, tx0_out, t0_cmp0_out,
                      t0_cmp0_out, tx1_out, sck1_out, t1_cmp1_out);
    afunc2_af5_dir <= (t0_cmp0_dir, t1_cmp0_dir, tx0_dir, t0_cmp0_dir,
                      t0_cmp0_dir, tx1_dir, sck1_dir, t1_cmp1_dir);
    afunc2_af5_ren <= (t0_cmp0_ren, t1_cmp0_ren, tx0_ren, t0_cmp0_ren,
                      t0_cmp0_ren, tx1_ren, sck1_ren, t1_cmp1_ren);
    afunc2_af6_out <= (t0_cmp1_out, t1_cmp1_out, tx1_out, t0_cmp1_out,
                      t0_cmp1_out, t0_cmp0_out, mosi1_out, sck1_out);
    afunc2_af6_dir <= (t0_cmp1_dir, t1_cmp1_dir, tx1_dir, t0_cmp1_dir,
                      t0_cmp1_dir, t0_cmp0_dir, mosi1_dir, sck1_dir);
    afunc2_af6_ren <= (t0_cmp1_ren, t1_cmp1_ren, tx1_ren, t0_cmp1_ren,
                      t0_cmp1_ren, t0_cmp0_ren, mosi1_ren, sck1_ren);
    afunc2_af7_out <= (t1_cmp0_out, sck1_out, t0_cmp0_out, t1_cmp0_out,
                      t1_cmp0_out, t0_cmp1_out, tx0_out, mosi1_out);
    afunc2_af7_dir <= (t1_cmp0_dir, sck1_dir, t0_cmp0_dir, t1_cmp0_dir,
                      t1_cmp0_dir, t0_cmp1_dir, tx0_dir, mosi1_dir);
    afunc2_af7_ren <= (t1_cmp0_ren, sck1_ren, t0_cmp0_ren, t1_cmp0_ren,
                      t1_cmp0_ren, t0_cmp1_ren, tx0_ren, mosi1_ren);
    afunc2_all_out <= afunc2_af7_out & afunc2_af6_out & afunc2_af5_out & afunc2_af4_out & afunc2_af3_out &
                      afunc2_af2_out & afunc2_af1_out & afunc2_out;
    afunc2_all_dir <= afunc2_af7_dir & afunc2_af6_dir & afunc2_af5_dir & afunc2_af4_dir & afunc2_af3_dir &
                      afunc2_af2_dir & afunc2_af1_dir & afunc2_dir;
    afunc2_all_ren <= afunc2_af7_ren & afunc2_af6_ren & afunc2_af5_ren & afunc2_af4_ren & afunc2_af3_ren &
                      afunc2_af2_ren & afunc2_af1_ren & afunc2_ren;

    t0_cmp0_ren_in  <= p2_ren(pnum_gpio1_af1_t0_cmp0)
                       when p2_afs((3 * pnum_gpio1_af1_t0_cmp0) + 2 downto 3 * pnum_gpio1_af1_t0_cmp0) = "001"
                       else p4_ren(pnum_gpio3_af1_t0_cmp0)
                       when p4_afs((3 * pnum_gpio3_af1_t0_cmp0) + 2 downto 3 * pnum_gpio3_af1_t0_cmp0) = "001"
                       else p3_ren(pnum_gpio2_t0_cmp0);
    t0_cmp1_ren_in  <= p2_ren(pnum_gpio1_af1_t0_cmp1)
                       when p2_afs((3 * pnum_gpio1_af1_t0_cmp1) + 2 downto 3 * pnum_gpio1_af1_t0_cmp1) = "001"
                       else p4_ren(pnum_gpio3_af1_t0_cmp1)
                       when p4_afs((3 * pnum_gpio3_af1_t0_cmp1) + 2 downto 3 * pnum_gpio3_af1_t0_cmp1) = "001"
                       else p3_ren(pnum_gpio2_t0_cmp1);
    t1_cmp0_ren_in  <= p2_ren(pnum_gpio1_af1_t1_cmp0)
                       when p2_afs((3 * pnum_gpio1_af1_t1_cmp0) + 2 downto 3 * pnum_gpio1_af1_t1_cmp0) = "001"
                       else p4_ren(pnum_gpio3_af1_t1_cmp0)
                       when p4_afs((3 * pnum_gpio3_af1_t1_cmp0) + 2 downto 3 * pnum_gpio3_af1_t1_cmp0) = "001"
                       else p3_ren(pnum_gpio2_t1_cmp0);
    t1_cmp1_ren_in  <= p2_ren(pnum_gpio1_af1_t1_cmp1)
                       when p2_afs((3 * pnum_gpio1_af1_t1_cmp1) + 2 downto 3 * pnum_gpio1_af1_t1_cmp1) = "001"
                       else p4_ren(pnum_gpio3_af1_t1_cmp1)
                       when p4_afs((3 * pnum_gpio3_af1_t1_cmp1) + 2 downto 3 * pnum_gpio3_af1_t1_cmp1) = "001"
                       else p3_ren(pnum_gpio2_t1_cmp1);

    t0_cap0_in      <= prt4_in(pnum_gpio3_af1_t0_cap0)
                       when p4_afs((3 * pnum_gpio3_af1_t0_cap0) + 2 downto 3 * pnum_gpio3_af1_t0_cap0) = "001"
                       else prt3_in(pnum_gpio2_t0_cap0);
    t0_cap1_in      <= prt4_in(pnum_gpio3_af1_t0_cap1)
                       when p4_afs((3 * pnum_gpio3_af1_t0_cap1) + 2 downto 3 * pnum_gpio3_af1_t0_cap1) = "001"
                       else prt3_in(pnum_gpio2_t0_cap1);
    t1_cap0_in      <= prt4_in(pnum_gpio3_af1_t1_cap0)
                       when p4_afs((3 * pnum_gpio3_af1_t1_cap0) + 2 downto 3 * pnum_gpio3_af1_t1_cap0) = "001"
                       else prt3_in(pnum_gpio2_t1_cap0);
    t1_cap1_in      <= prt4_in(pnum_gpio3_af1_t1_cap1)
                       when p4_afs((3 * pnum_gpio3_af1_t1_cap1) + 2 downto 3 * pnum_gpio3_af1_t1_cap1) = "001"
                       else prt3_in(pnum_gpio2_t1_cap1);
    t0_cap0_ren_in  <= p4_ren(pnum_gpio3_af1_t0_cap0)
                       when p4_afs((3 * pnum_gpio3_af1_t0_cap0) + 2 downto 3 * pnum_gpio3_af1_t0_cap0) = "001"
                       else p3_ren(pnum_gpio2_t0_cap0);
    t1_cap0_ren_in  <= p4_ren(pnum_gpio3_af1_t1_cap0)
                       when p4_afs((3 * pnum_gpio3_af1_t1_cap0) + 2 downto 3 * pnum_gpio3_af1_t1_cap0) = "001"
                       else p3_ren(pnum_gpio2_t1_cap0);
    t0_cap1_ren_in  <= p4_ren(pnum_gpio3_af1_t0_cap1)
                       when p4_afs((3 * pnum_gpio3_af1_t0_cap1) + 2 downto 3 * pnum_gpio3_af1_t0_cap1) = "001"
                       else p3_ren(pnum_gpio2_t0_cap1);
    t1_cap1_ren_in  <= p4_ren(pnum_gpio3_af1_t1_cap1)
                       when p4_afs((3 * pnum_gpio3_af1_t1_cap1) + 2 downto 3 * pnum_gpio3_af1_t1_cap1) = "001"
                       else p3_ren(pnum_gpio2_t1_cap1);

    afunc3_out <= (
        pnum_gpio2_t1_cap1 => t1_cap1_out,
        pnum_gpio2_t1_cap0 => p3_out(pnum_gpio2_t1_cap0),
        pnum_gpio2_t1_cmp1 => t1_cmp1_out,
        pnum_gpio2_t1_cmp0 => t1_cmp0_out,
        pnum_gpio2_t0_cap1 => t0_cap1_out,
        pnum_gpio2_t0_cap0 => p3_out(pnum_gpio2_t0_cap0),
        pnum_gpio2_t0_cmp1 => t0_cmp1_out,
        pnum_gpio2_t0_cmp0 => t0_cmp0_out
    );
    afunc3_dir <= (
        pnum_gpio2_t1_cap1 => t1_cap1_dir,
        pnum_gpio2_t1_cap0 => t1_cap0_dir,
        pnum_gpio2_t1_cmp1 => t1_cmp1_dir,
        pnum_gpio2_t1_cmp0 => t1_cmp0_dir,
        pnum_gpio2_t0_cap1 => t0_cap1_dir,
        pnum_gpio2_t0_cap0 => t0_cap0_dir,
        pnum_gpio2_t0_cmp1 => t0_cmp1_dir,
        pnum_gpio2_t0_cmp0 => t0_cmp0_dir
    );
    afunc3_ren <= (
        pnum_gpio2_t1_cap1 => t1_cap1_ren,
        pnum_gpio2_t1_cap0 => t1_cap0_ren,
        pnum_gpio2_t1_cmp1 => t1_cmp1_ren,
        pnum_gpio2_t1_cmp0 => t1_cmp0_ren,
        pnum_gpio2_t0_cap1 => t0_cap1_ren,
        pnum_gpio2_t0_cap0 => t0_cap0_ren,
        pnum_gpio2_t0_cmp1 => t0_cmp1_ren,
        pnum_gpio2_t0_cmp0 => t0_cmp0_ren
    );

    afunc3_af1_out <= (
        pnum_gpio2_af1_scl0 => scl0_out,
        pnum_gpio2_af1_sda0 => sda0_out,
        pnum_gpio2_af1_rx0  => rx0_out,
        pnum_gpio2_af1_tx0  => tx0_out,
        pnum_gpio2_af1_scl1 => scl1_out,
        pnum_gpio2_af1_sda1 => sda1_out,
        pnum_gpio2_af1_rx1  => rx1_out,
        pnum_gpio2_af1_tx1  => tx1_out
    );
    afunc3_af1_dir <= (
        pnum_gpio2_af1_scl0 => scl0_dir,
        pnum_gpio2_af1_sda0 => sda0_dir,
        pnum_gpio2_af1_rx0  => rx0_dir,
        pnum_gpio2_af1_tx0  => tx0_dir,
        pnum_gpio2_af1_scl1 => scl1_dir,
        pnum_gpio2_af1_sda1 => sda1_dir,
        pnum_gpio2_af1_rx1  => rx1_dir,
        pnum_gpio2_af1_tx1  => tx1_dir
    );
    afunc3_af1_ren <= (
        pnum_gpio2_af1_scl0 => scl0_ren,
        pnum_gpio2_af1_sda0 => sda0_ren,
        pnum_gpio2_af1_rx0  => rx0_ren,
        pnum_gpio2_af1_tx0  => tx0_ren,
        pnum_gpio2_af1_scl1 => scl1_ren,
        pnum_gpio2_af1_sda1 => sda1_ren,
        pnum_gpio2_af1_rx1  => rx1_ren,
        pnum_gpio2_af1_tx1  => tx1_ren
    );

    afunc3_af2_out <= (mosi1_out, sck1_out, tx0_out, t0_cmp1_out,
                      t0_cmp1_out, t0_cmp0_out, t1_cmp0_out, sck1_out);
    afunc3_af2_dir <= (mosi1_dir, sck1_dir, tx0_dir, t0_cmp1_dir,
                      t0_cmp1_dir, t0_cmp0_dir, t1_cmp0_dir, sck1_dir);
    afunc3_af2_ren <= (mosi1_ren, sck1_ren, tx0_ren, t0_cmp1_ren,
                      t0_cmp1_ren, t0_cmp0_ren, t1_cmp0_ren, sck1_ren);
    afunc3_af3_out <= (tx0_out, mosi1_out, tx1_out, t1_cmp1_out,
                      t1_cmp0_out, t0_cmp1_out, t1_cmp1_out, mosi1_out);
    afunc3_af3_dir <= (tx0_dir, mosi1_dir, tx1_dir, t1_cmp1_dir,
                      t1_cmp0_dir, t0_cmp1_dir, t1_cmp1_dir, mosi1_dir);
    afunc3_af3_ren <= (tx0_ren, mosi1_ren, tx1_ren, t1_cmp1_ren,
                      t1_cmp0_ren, t0_cmp1_ren, t1_cmp1_ren, mosi1_ren);
    afunc3_af4_out <= (tx1_out, tx0_out, t0_cmp0_out, sck1_out,
                      t1_cmp1_out, t1_cmp0_out, sck1_out, tx0_out);
    afunc3_af4_dir <= (tx1_dir, tx0_dir, t0_cmp0_dir, sck1_dir,
                      t1_cmp1_dir, t1_cmp0_dir, sck1_dir, tx0_dir);
    afunc3_af4_ren <= (tx1_ren, tx0_ren, t0_cmp0_ren, sck1_ren,
                      t1_cmp1_ren, t1_cmp0_ren, sck1_ren, tx0_ren);
    afunc3_af5_out <= (t0_cmp0_out, tx1_out, t0_cmp1_out, mosi1_out,
                      sck1_out, t1_cmp1_out, mosi1_out, t0_cmp1_out);
    afunc3_af5_dir <= (t0_cmp0_dir, tx1_dir, t0_cmp1_dir, mosi1_dir,
                      sck1_dir, t1_cmp1_dir, mosi1_dir, t0_cmp1_dir);
    afunc3_af5_ren <= (t0_cmp0_ren, tx1_ren, t0_cmp1_ren, mosi1_ren,
                      sck1_ren, t1_cmp1_ren, mosi1_ren, t0_cmp1_ren);
    afunc3_af6_out <= (t0_cmp1_out, t0_cmp0_out, t1_cmp0_out, tx1_out,
                      mosi1_out, sck1_out, tx0_out, t1_cmp0_out);
    afunc3_af6_dir <= (t0_cmp1_dir, t0_cmp0_dir, t1_cmp0_dir, tx1_dir,
                      mosi1_dir, sck1_dir, tx0_dir, t1_cmp0_dir);
    afunc3_af6_ren <= (t0_cmp1_ren, t0_cmp0_ren, t1_cmp0_ren, tx1_ren,
                      mosi1_ren, sck1_ren, tx0_ren, t1_cmp0_ren);
    afunc3_af7_out <= (t1_cmp0_out, t0_cmp1_out, sck1_out, t0_cmp0_out,
                      tx0_out, mosi1_out, tx1_out, t1_cmp1_out);
    afunc3_af7_dir <= (t1_cmp0_dir, t0_cmp1_dir, sck1_dir, t0_cmp0_dir,
                      tx0_dir, mosi1_dir, tx1_dir, t1_cmp1_dir);
    afunc3_af7_ren <= (t1_cmp0_ren, t0_cmp1_ren, sck1_ren, t0_cmp0_ren,
                      tx0_ren, mosi1_ren, tx1_ren, t1_cmp1_ren);
    afunc3_all_out <= afunc3_af7_out & afunc3_af6_out & afunc3_af5_out & afunc3_af4_out & afunc3_af3_out &
                      afunc3_af2_out & afunc3_af1_out & afunc3_out;
    afunc3_all_dir <= afunc3_af7_dir & afunc3_af6_dir & afunc3_af5_dir & afunc3_af4_dir & afunc3_af3_dir &
                      afunc3_af2_dir & afunc3_af1_dir & afunc3_dir;
    afunc3_all_ren <= afunc3_af7_ren & afunc3_af6_ren & afunc3_af5_ren & afunc3_af4_ren & afunc3_af3_ren &
                      afunc3_af2_ren & afunc3_af1_ren & afunc3_ren;

    sda0_ren_in <= p3_ren(pnum_gpio2_af1_sda0)
                   when p3_afs((3 * pnum_gpio2_af1_sda0) + 2 downto 3 * pnum_gpio2_af1_sda0) = "001"
                   else p2_ren(pnum_gpio1_af1_sda0)
                   when p2_afs((3 * pnum_gpio1_af1_sda0) + 2 downto 3 * pnum_gpio1_af1_sda0) = "001"
                   else p4_ren(pnum_gpio3_sda0);
    scl0_ren_in <= p3_ren(pnum_gpio2_af1_scl0)
                   when p3_afs((3 * pnum_gpio2_af1_scl0) + 2 downto 3 * pnum_gpio2_af1_scl0) = "001"
                   else p2_ren(pnum_gpio1_af1_scl0)
                   when p2_afs((3 * pnum_gpio1_af1_scl0) + 2 downto 3 * pnum_gpio1_af1_scl0) = "001"
                   else p4_ren(pnum_gpio3_scl0);
    sda1_ren_in <= p2_ren(pnum_gpio1_af1_sda1)
                   when p2_afs((3 * pnum_gpio1_af1_sda1) + 2 downto 3 * pnum_gpio1_af1_sda1) = "001"
                   else p3_ren(pnum_gpio2_af1_sda1)
                   when p3_afs((3 * pnum_gpio2_af1_sda1) + 2 downto 3 * pnum_gpio2_af1_sda1) = "001"
                   else p4_ren(pnum_gpio3_sda1);
    scl1_ren_in <= p2_ren(pnum_gpio1_af1_scl1)
                   when p2_afs((3 * pnum_gpio1_af1_scl1) + 2 downto 3 * pnum_gpio1_af1_scl1) = "001"
                   else p3_ren(pnum_gpio2_af1_scl1)
                   when p3_afs((3 * pnum_gpio2_af1_scl1) + 2 downto 3 * pnum_gpio2_af1_scl1) = "001"
                   else p4_ren(pnum_gpio3_scl1);

    sda0_in <= prt3_in(pnum_gpio2_af1_sda0)
               when p3_afs((3 * pnum_gpio2_af1_sda0) + 2 downto 3 * pnum_gpio2_af1_sda0) = "001"
               else prt2_in(pnum_gpio1_af1_sda0)
               when p2_afs((3 * pnum_gpio1_af1_sda0) + 2 downto 3 * pnum_gpio1_af1_sda0) = "001"
               else prt4_in(pnum_gpio3_sda0);
    scl0_in <= prt3_in(pnum_gpio2_af1_scl0)
               when p3_afs((3 * pnum_gpio2_af1_scl0) + 2 downto 3 * pnum_gpio2_af1_scl0) = "001"
               else prt2_in(pnum_gpio1_af1_scl0)
               when p2_afs((3 * pnum_gpio1_af1_scl0) + 2 downto 3 * pnum_gpio1_af1_scl0) = "001"
               else prt4_in(pnum_gpio3_scl0);
    sda1_in <= prt2_in(pnum_gpio1_af1_sda1)
               when p2_afs((3 * pnum_gpio1_af1_sda1) + 2 downto 3 * pnum_gpio1_af1_sda1) = "001"
               else prt3_in(pnum_gpio2_af1_sda1)
               when p3_afs((3 * pnum_gpio2_af1_sda1) + 2 downto 3 * pnum_gpio2_af1_sda1) = "001"
               else prt4_in(pnum_gpio3_sda1);
    scl1_in <= prt2_in(pnum_gpio1_af1_scl1)
               when p2_afs((3 * pnum_gpio1_af1_scl1) + 2 downto 3 * pnum_gpio1_af1_scl1) = "001"
               else prt3_in(pnum_gpio2_af1_scl1)
               when p3_afs((3 * pnum_gpio2_af1_scl1) + 2 downto 3 * pnum_gpio2_af1_scl1) = "001"
               else prt4_in(pnum_gpio3_scl1);

    afunc4_out <= (
        pnum_gpio3_dtp3     => dtp3_out,
        pnum_gpio3_dtp2     => dtp2_out,
        pnum_gpio3_dtp1     => dtp1_out,
        pnum_gpio3_dtp0     => dtp0_out,
        pnum_gpio3_scl1     => scl1_out,
        pnum_gpio3_sda1     => sda1_out,
        pnum_gpio3_scl0     => scl0_out,
        pnum_gpio3_sda0     => sda0_out
    );
    afunc4_dir <= (
        pnum_gpio3_dtp3 => dtp3_dir,
        pnum_gpio3_dtp2 => dtp2_dir,
        pnum_gpio3_dtp1 => dtp1_dir,
        pnum_gpio3_dtp0 => dtp0_dir,
        pnum_gpio3_scl1 => scl1_dir,
        pnum_gpio3_sda1 => sda1_dir,
        pnum_gpio3_scl0 => scl0_dir,
        pnum_gpio3_sda0 => sda0_dir
    );
    afunc4_ren <= (
        pnum_gpio3_dtp3 => dtp3_ren,
        pnum_gpio3_dtp2 => dtp2_ren,
        pnum_gpio3_dtp1 => dtp1_ren,
        pnum_gpio3_dtp0 => dtp0_ren,
        pnum_gpio3_scl1 => scl1_ren,
        pnum_gpio3_sda1 => sda1_ren,
        pnum_gpio3_scl0 => scl0_ren,
        pnum_gpio3_sda0 => sda0_ren
    );

    afunc4_af1_out <= (
        pnum_gpio3_af1_t1_cmp1 => t1_cmp1_out,
        pnum_gpio3_af1_t1_cmp0 => t1_cmp0_out,
        pnum_gpio3_af1_t0_cmp1 => t0_cmp1_out,
        pnum_gpio3_af1_t0_cmp0 => t0_cmp0_out,
        pnum_gpio3_af1_t1_cap1 => '0',
        pnum_gpio3_af1_t1_cap0 => '0',
        pnum_gpio3_af1_t0_cap1 => '0',
        pnum_gpio3_af1_t0_cap0 => '0'
    );
    afunc4_af1_dir <= (
        pnum_gpio3_af1_t1_cmp1 => t1_cmp1_dir,
        pnum_gpio3_af1_t1_cmp0 => t1_cmp0_dir,
        pnum_gpio3_af1_t0_cmp1 => t0_cmp1_dir,
        pnum_gpio3_af1_t0_cmp0 => t0_cmp0_dir,
        pnum_gpio3_af1_t1_cap1 => t1_cap1_dir,
        pnum_gpio3_af1_t1_cap0 => t1_cap0_dir,
        pnum_gpio3_af1_t0_cap1 => t0_cap1_dir,
        pnum_gpio3_af1_t0_cap0 => t0_cap0_dir
    );
    afunc4_af1_ren <= (
        pnum_gpio3_af1_t1_cmp1 => t1_cmp1_ren,
        pnum_gpio3_af1_t1_cmp0 => t1_cmp0_ren,
        pnum_gpio3_af1_t0_cmp1 => t0_cmp1_ren,
        pnum_gpio3_af1_t0_cmp0 => t0_cmp0_ren,
        pnum_gpio3_af1_t1_cap1 => t1_cap1_ren,
        pnum_gpio3_af1_t1_cap0 => t1_cap0_ren,
        pnum_gpio3_af1_t0_cap1 => t0_cap1_ren,
        pnum_gpio3_af1_t0_cap0 => t0_cap0_ren
    );

    afunc4_af2_out <= (t0_cmp1_out, t0_cmp0_out, rx0_out, tx0_out,
                      t0_cmp1_out, t0_cmp0_out, tx1_out, tx0_out);
    afunc4_af2_dir <= (t0_cmp1_dir, t0_cmp0_dir, rx0_dir, tx0_dir,
                      t0_cmp1_dir, t0_cmp0_dir, tx1_dir, tx0_dir);
    afunc4_af2_ren <= (t0_cmp1_ren, t0_cmp0_ren, rx0_ren, tx0_ren,
                      t0_cmp1_ren, t0_cmp0_ren, tx1_ren, tx0_ren);
    afunc4_af3_out <= (t1_cmp0_out, t0_cmp1_out, t0_cmp0_out, tx1_out,
                      t1_cmp0_out, t0_cmp1_out, t0_cmp0_out, tx1_out);
    afunc4_af3_dir <= (t1_cmp0_dir, t0_cmp1_dir, t0_cmp0_dir, tx1_dir,
                      t1_cmp0_dir, t0_cmp1_dir, t0_cmp0_dir, tx1_dir);
    afunc4_af3_ren <= (t1_cmp0_ren, t0_cmp1_ren, t0_cmp0_ren, tx1_ren,
                      t1_cmp0_ren, t0_cmp1_ren, t0_cmp0_ren, tx1_ren);
    afunc4_af4_out <= (sck1_out, t1_cmp1_out, t1_cmp0_out, t0_cmp1_out,
                      t1_cmp1_out, t1_cmp0_out, t0_cmp1_out, t0_cmp0_out);
    afunc4_af4_dir <= (sck1_dir, t1_cmp1_dir, t1_cmp0_dir, t0_cmp1_dir,
                      t1_cmp1_dir, t1_cmp0_dir, t0_cmp1_dir, t0_cmp0_dir);
    afunc4_af4_ren <= (sck1_ren, t1_cmp1_ren, t1_cmp0_ren, t0_cmp1_ren,
                      t1_cmp1_ren, t1_cmp0_ren, t0_cmp1_ren, t0_cmp0_ren);
    afunc4_af5_out <= (mosi1_out, sck1_out, t1_cmp1_out, t1_cmp0_out,
                      sck1_out, t1_cmp1_out, t1_cmp0_out, t0_cmp1_out);
    afunc4_af5_dir <= (mosi1_dir, sck1_dir, t1_cmp1_dir, t1_cmp0_dir,
                      sck1_dir, t1_cmp1_dir, t1_cmp0_dir, t0_cmp1_dir);
    afunc4_af5_ren <= (mosi1_ren, sck1_ren, t1_cmp1_ren, t1_cmp0_ren,
                      sck1_ren, t1_cmp1_ren, t1_cmp0_ren, t0_cmp1_ren);
    afunc4_af6_out <= (tx0_out, mosi1_out, sck1_out, t1_cmp1_out,
                      mosi1_out, sck1_out, t1_cmp1_out, t1_cmp0_out);
    afunc4_af6_dir <= (tx0_dir, mosi1_dir, sck1_dir, t1_cmp1_dir,
                      mosi1_dir, sck1_dir, t1_cmp1_dir, t1_cmp0_dir);
    afunc4_af6_ren <= (tx0_ren, mosi1_ren, sck1_ren, t1_cmp1_ren,
                      mosi1_ren, sck1_ren, t1_cmp1_ren, t1_cmp0_ren);
    afunc4_af7_out <= (tx1_out, miso1_out, mosi1_out, sck1_out,
                      tx0_out, mosi1_out, sck1_out, t1_cmp1_out);
    afunc4_af7_dir <= (tx1_dir, miso1_dir, mosi1_dir, sck1_dir,
                      tx0_dir, mosi1_dir, sck1_dir, t1_cmp1_dir);
    afunc4_af7_ren <= (tx1_ren, miso1_ren, mosi1_ren, sck1_ren,
                      tx0_ren, mosi1_ren, sck1_ren, t1_cmp1_ren);
    afunc4_all_out <= afunc4_af7_out & afunc4_af6_out & afunc4_af5_out & afunc4_af4_out & afunc4_af3_out &
                      afunc4_af2_out & afunc4_af1_out & afunc4_out;
    afunc4_all_dir <= afunc4_af7_dir & afunc4_af6_dir & afunc4_af5_dir & afunc4_af4_dir & afunc4_af3_dir &
                      afunc4_af2_dir & afunc4_af1_dir & afunc4_dir;
    afunc4_all_ren <= afunc4_af7_ren & afunc4_af6_ren & afunc4_af5_ren & afunc4_af4_ren & afunc4_af3_ren &
                      afunc4_af2_ren & afunc4_af1_ren & afunc4_ren;

--@ARGUSPINS:gpio4-planes@
    afunc5_out <= p5_out;
    afunc5_dir <= p5_dir;
    afunc5_ren <= p5_ren;
    afunc5_af1_out <= afunc_none;
    afunc5_af1_dir <= afunc_none;
    afunc5_af1_ren <= afunc_none;
    afunc5_all_out <= afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc5_af1_out &
                      afunc5_out;
    afunc5_all_dir <= afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc5_af1_dir &
                      afunc5_dir;
    afunc5_all_ren <= afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc5_af1_ren &
                      afunc5_ren;

--@ARGUSPINS:gpio5-planes@
    afunc6_out <= p6_out;
    afunc6_dir <= p6_dir;
    afunc6_ren <= p6_ren;
    afunc6_af1_out <= (
        7 => '0',
        6 => '0',
        5 => nfc0_afe_en,
        4 => nfc0_rf_tx_en,
        3 => nfc0_rf_txmod,
        2 => '0',
        1 => '0',
        0 => '0'
    );
    afunc6_af1_dir <= (
        7 => '0',
        6 => '0',
        5 => '1',
        4 => '1',
        3 => '1',
        2 => '0',
        1 => '0',
        0 => '0'
    );
    afunc6_af1_ren <= p6_ren;
    afunc6_all_out <= afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc6_af1_out &
                      afunc6_out;
    afunc6_all_dir <= afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc6_af1_dir &
                      afunc6_dir;
    afunc6_all_ren <= afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc_none & afunc6_af1_ren &
                      afunc6_ren;
    nfc0_rf_clk       <= prt6_in(0) when p6_afs((3 * 0) + 2 downto 3 * 0) = "001" else '0';
    nfc0_rf_rx        <= prt6_in(1) when p6_afs((3 * 1) + 2 downto 3 * 1) = "001" else '1';
    nfc0_field_detect <= prt6_in(2) when p6_afs((3 * 2) + 2 downto 3 * 2) = "001" else '0';

--@ARGUSPINS:analog-tie-offs@
    t0_cap1_out <= '0';
    t1_cap1_out <= '0';
    dtp0_out <= '0';  dtp0_dir <= '0';  dtp0_ren <= '0';
    dtp1_out <= '0';  dtp1_dir <= '0';  dtp1_ren <= '0';
    dtp2_out <= '0';  dtp2_dir <= '0';  dtp2_ren <= '0';
    dtp3_out <= '0';  dtp3_dir <= '0';  dtp3_ren <= '0';
