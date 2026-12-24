-- VestaRV: NPU binary mode testbench
-- Runs each case from npu_xnor_ files and compares every output
-- With NEGCTRL=1 exactly one check must fail

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.npu_bfm_pkg.all;

entity NPU_xnor_tb is
    generic (
        -- 1 spoils one expected value, so that exactly one check fails
        NEGCTRL : integer := 0
    );
end NPU_xnor_tb;

architecture testbench of NPU_xnor_tb is

    -- === Constants ===
    -- Clock period; a gate-level netlist is timed for this rate
    constant CLK_PERIOD : time := 40 ns;

    -- Limit for the completion poll, above the longest case
    constant THINK_POLL_MAX : natural := 20000;

    -- Lines of the settings file of a case
    constant K      : natural := 0;
    constant N      : natural := 1;
    constant THRESH : natural := 2;
    constant IVSAR  : natural := 3;
    constant WVSAR  : natural := 4;
    constant OVSAR  : natural := 5;


    -- === Signal declarations ===
    -- Clock and reset
    signal Clk    : std_logic := '0';
    signal ResetN : std_logic;

    -- Register port
    signal mmr   : npu_mmr_t := NPU_MMR_IDLE;
    signal mmr_q : std_logic_vector(31 downto 0);

    -- Memory port that the bench drives through the NPU, with its gated clock
    signal sram     : npu_sram_t := NPU_SRAM_IDLE;
    signal sram_en  : std_logic;
    signal sram_clk : std_logic;

    -- Memory port from the NPU to the staging memory
    signal NpuSramA_out    : std_logic_vector(11 downto 0);
    signal NpuSramD_out    : std_logic_vector(31 downto 0);
    signal NpuSramCLK_out  : std_logic;
    signal NpuSramCEN_out  : std_logic;
    signal NpuSramGWEN_out : std_logic;
    signal NpuSramWEN_out  : std_logic_vector(3 downto 0);
    signal sram_q          : std_logic_vector(31 downto 0);

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Device under test ===
    -- NPU with its memory outside, in the number format of the chip
    NPU_INST: entity work.NPU
    generic map (
        X_M_BITS => 0,
        W_M_BITS => 7,
        Y_M_BITS => 7,
        N_BITS   => 24,
        RHO      => 2
    )
    port map (
        Clk             => Clk,
        ResetN          => ResetN,
        MabMmrA         => mmr.a,
        MabMmrD         => mmr.d,
        MabMmrCLK       => Clk,
        MabMmrCEN       => mmr.cen,
        MabMmrWEN       => mmr.wen,
        MabMmrQ         => mmr_q,
        SramQ_in        => sram_q,
        SramA_in        => sram.a,
        SramD_in        => sram.d,
        SramCLK_in      => sram_clk,
        SramCEN_in      => sram.cen,
        SramGWEN_in     => sram.gwen,
        SramWEN_in      => sram.wen,
        NpuSramA_out    => NpuSramA_out,
        NpuSramD_out    => NpuSramD_out,
        NpuSramCLK_out  => NpuSramCLK_out,
        NpuSramCEN_out  => NpuSramCEN_out,
        NpuSramGWEN_out => NpuSramGWEN_out,
        NpuSramWEN_out  => NpuSramWEN_out,
        NpuActive       => open,
        ThinkDoneIrq    => open
    );

    -- Staging memory
    SRAM_INST: entity work.sram1p16k_hvt_pg
    port map (
        A    => NpuSramA_out,
        D    => NpuSramD_out,
        CLK  => NpuSramCLK_out,
        CEN  => NpuSramCEN_out,
        GWEN => NpuSramGWEN_out,
        WEN  => NpuSramWEN_out,
        Q    => sram_q,
        EMA  => "000",
        PGEN => '0',
        RETN => '1'
    );

    -- The memory clock runs only while the bench selects the memory
    sram_en <= not sram.cen;
    SRAM_CLK_CG: entity work.ClkGate
    port map (
        ClkIn  => Clk,
        En     => sram_en,
        ClkOut => sram_clk
    );

    -- Clock and time limit
    clock_gen(Clk, CLK_PERIOD);
    time_limit("NPU XNOR TB", 5 ms);

    -- === Test sequence ===
    -- Runs all cases
    stim_proc: process

        -- Runs one case from its files and compares every output
        procedure run_xnor_case(
            case_name  : string;
            check_no_x : boolean := false;
            corrupt    : boolean := false) is
            constant PREFIX : string := "npu_xnor_" & case_name;
            variable cfg    : npu_cfg_t(0 to 5);
            variable done   : boolean;
            variable spoil  : integer := -1;
        begin
            report "=== case: " & case_name & " ===";
            read_cfg(PREFIX & "_cfg.txt", cfg);

            -- Load the inputs and the weights in one burst
            sram_burst_start(Clk, sram_clk, sram);
            sram.wen <= "0000";
            sram_load_file(sram_clk, sram, PREFIX & "_in.txt", cfg(IVSAR));
            sram_load_file(sram_clk, sram, PREFIX & "_w.txt", cfg(WVSAR));
            sram_burst_stop(sram);

            -- Run the case
            mmr_write_vectors(Clk, mmr, cfg(IVSAR), cfg(WVSAR), cfg(OVSAR));
            mmr_write(Clk, mmr, MmrAddrNPUCFG1, std_logic_vector(to_signed(cfg(THRESH), 32)));
            mmr_write(Clk, mmr, MmrAddrNPUCFG2, std_logic_vector(to_unsigned(cfg(K), 32)));
            mmr_write(
                Clk,
                mmr,
                MmrAddrNPUCR,
                npu_cr(
                    ni_m1 => (cfg(K) + 31) / 32 - 1,
                    nn_m1 => cfg(N) - 1,
                    think => 1,
                    mode  => NPU_MODE_XNOR));
            think_poll(Clk, mmr, mmr_q, THINK_POLL_MAX, done);
            sb.check_true(
                case_name & ": THINK completes within " & integer'image(THINK_POLL_MAX) & "-cycle bound",
                done);

            -- Compare the outputs
            if corrupt then
                spoil := 0;
            end if;
            sram_burst_start(Clk, sram_clk, sram);
            check_outputs(
                sb,
                sram_clk,
                sram,
                sram_q,
                case_name,
                PREFIX & "_exp.txt",
                cfg(OVSAR),
                corrupt    => spoil,
                check_no_x => check_no_x);
            sram_burst_stop(sram);
        end procedure;

        -- Threshold and input count read back
        procedure test_registers is
            variable rd : std_logic_vector(31 downto 0);
        begin
            report "=== NPUCFG1/NPUCFG2 readback ===";
            mmr_write(Clk, mmr, MmrAddrNPUCFG1, std_logic_vector(to_signed(-12345, 32)));
            mmr_read(Clk, mmr, mmr_q, MmrAddrNPUCFG1, rd);
            sb.check_slv(
                "NPUCFG1 readback exact (THRESH write/read)",
                rd,
                std_logic_vector(to_signed(-12345, 32)));

            mmr_write(Clk, mmr, MmrAddrNPUCFG2, std_logic_vector(to_unsigned(4096, 32)));
            mmr_read(Clk, mmr, mmr_q, MmrAddrNPUCFG2, rd);
            sb.check_slv(
                "NPUCFG2 readback (K=4096 exact, full 16-bit write/read)",
                rd,
                std_logic_vector(to_unsigned(4096, 32)));
        end procedure;

    begin
        npu_reset(Clk, ResetN);

        -- Must stay first: it proves defined outputs from a cold start
        run_xnor_case("base", check_no_x => true, corrupt => (NEGCTRL = 1));

        test_registers;
        run_xnor_case("tail40");
        run_xnor_case("tail40_tailalt");
        run_xnor_case("tail33");
        run_xnor_case("tie");
        run_xnor_case("tie_offlattice");
        run_xnor_case("extremes_k1");
        run_xnor_case("extremes_k4096");
        run_xnor_case("extremes_n256");
        run_xnor_case("neuronorder");

        -- Verdict: no failure, or exactly one with the negative control
        wait for 1 us;
        sb.finish("NPU XNOR TB", expected_errors => NEGCTRL);
        wait;
    end process;

end testbench;
