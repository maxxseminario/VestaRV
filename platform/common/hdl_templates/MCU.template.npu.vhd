-- NPU blocks of MCU.template.vhd, spliced by python/mcu_vhd.py when peripherals.npu is true.

--@NPUBLOCK:npu-fabric-decls@
    signal shslv_npu_sel,   shslv_npu_en    : std_logic;
    signal shslv_rd_npu     : std_logic := '0';
    signal npu_sh_en_n      : std_logic;
    signal npu_sh_rdata_c   : std_logic_vector(31 downto 0);
    signal npu_sh_rdata     : std_logic_vector(31 downto 0) := (others => '0');

--@NPUBLOCK:npu-mux-decls@
    signal npu0_mux_ram_a   : std_logic_vector(11 downto 0);
    signal npu0_mux_ram_d   : std_logic_vector(31 downto 0);
    signal npu0_mux_ram_cen : std_logic;
    signal npu0_mux_ram_gwen: std_logic;
    signal npu0_mux_wen     : std_logic_vector(3 downto 0);
    signal npu0_mux_ram_clk : std_logic;
    signal npu0_active      : std_logic;

--@NPUBLOCK:npu-sleep-comment@
    -- npu0_active does not sleep any hart; software must not touch 0xC000-0xFFFF while NPUCR bit 16 is set.
--@NPUBLOCK:npu-instance@
    npu0: entity work.NPU
        generic map(
            X_M_BITS => 0,
            W_M_BITS => 7,
            Y_M_BITS => 7,
            N_BITS   => 24,
            RHO      => 2
        )
        port map (
            clk         => mclk,
            resetn      => resetn,

            --@GEN:bus:npu0@

            SramQ_in      => npuram_q,
            SramA_in      => sh_addr(11 downto 0),
            SramD_in      => sh_wdata,
            SramCLK_in    => mclk,
            SramCEN_in    => npuram_cen_n,
            SramGWEN_in   => shmem_gwen_n,
            SramWEN_in    => sh_wen_n,

            NpuSramA_out    => npu0_mux_ram_a,
            NpuSramD_out    => npu0_mux_ram_d,
            NpuSramCLK_out  => npu0_mux_ram_clk,
            NpuSramCEN_out  => npu0_mux_ram_cen,
            NpuSramGWEN_out => npu0_mux_ram_gwen,
            NpuSramWEN_out  => npu0_mux_wen,

            NpuActive       => npu0_active,
            --@GEN:evfab-taps:npu0@
            ThinkDoneIrq    => irq_npu0_td
    );

--@NPUBLOCK:npuram-instance@
    npuram0: entity work.sram1p16k_hvt_pg
        port map (
            Q     => npuram_q,
            CLK   => npu0_mux_ram_clk,
            CEN   => npu0_mux_ram_cen,
            WEN   => npu0_mux_wen,
            A     => npu0_mux_ram_a,
            D     => npu0_mux_ram_d,
            EMA   => "000",
            GWEN  => npu0_mux_ram_gwen,
            RETN  => '1',
            PGEN  => pgen_mem(2)
    );
