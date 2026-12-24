-- VestaRV: NPU activation testbench
-- Runs each activation function on cases read from files and compares the outputs
-- With NEGCTRL=1 exactly one check must fail

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.npu_bfm_pkg.all;

entity NPU_actf_tb is
    generic (
        -- 1 spoils one expected value, so that exactly one check fails
        NEGCTRL : integer := 0
    );
end NPU_actf_tb;

architecture testbench of NPU_actf_tb is

    -- === Constants ===
    -- Clock period; a gate-level netlist is timed for this rate
    constant CLK_PERIOD : time := 40 ns;

    -- Limit on waiting for a run to finish
    constant THINK_POLL_MAX : natural := 500;

    -- Lines of the settings file of a case
    constant NI    : natural := 0;
    constant NN    : natural := 1;
    constant BEN   : natural := 2;
    constant AEN   : natural := 3;
    constant ACTF  : natural := 4;
    constant IVSAR : natural := 5;
    constant WVSAR : natural := 6;
    constant OVSAR : natural := 7;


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
    time_limit("NPU ACTF TB", 1 ms);

    -- === Test sequence ===
    -- Runs all cases
    stim_proc: process

        -- Runs one case from its files and compares every output
        procedure run_actf_case(
            case_name  : string;
            check_no_x : boolean := false;
            corrupt    : boolean := false;
            force_actf : integer := -1) is
            constant PREFIX : string := "npu_actf_" & case_name;
            variable cfg    : npu_cfg_t(0 to 7);
            variable func   : natural;
            variable done   : boolean;
            variable spoil  : integer := -1;
        begin
            report "=== case: " & case_name & " ===";
            read_cfg(PREFIX & "_cfg.txt", cfg);

            -- Activation of the case, unless the caller gives another
            func := cfg(ACTF);
            if force_actf >= 0 then
                func := force_actf;
            end if;

            -- Load the inputs and the weights in one burst
            sram_burst_start(Clk, sram_clk, sram);
            sram.wen <= "0000";
            sram_load_file(sram_clk, sram, PREFIX & "_in.txt", cfg(IVSAR));
            sram_load_file(sram_clk, sram, PREFIX & "_w.txt", cfg(WVSAR));
            sram_burst_stop(sram);

            -- Run the case
            mmr_write_vectors(Clk, mmr, cfg(IVSAR), cfg(WVSAR), cfg(OVSAR));
            mmr_write(
                Clk,
                mmr,
                MmrAddrNPUCR,
                npu_cr(
                    ni_m1 => cfg(NI),
                    nn_m1 => cfg(NN),
                    think => 1,
                    aen   => cfg(AEN),
                    ben   => cfg(BEN),
                    actf  => func));
            think_poll(Clk, mmr, mmr_q, THINK_POLL_MAX, done);
            sb.check_true(
                case_name & ": THINK completes within " & integer'image(THINK_POLL_MAX) & "-cycle bound",
                done);

            -- Compare the outputs
            if corrupt then
                spoil := (cfg(NN) + 1) / 2;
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

        -- The activation field reads back, without starting a run
        procedure test_actf_readback is
            variable rd : std_logic_vector(31 downto 0);
        begin
            report "=== NPUCR ACTF-field readback ===";
            mmr_write(Clk, mmr, MmrAddrNPUCR, npu_cr(actf => 6));
            mmr_read(Clk, mmr, mmr_q, MmrAddrNPUCR, rd);
            sb.check_slv("NPUCR ACTF field readback (bits 25:23, THINK=0 no launch)", rd(25 downto 23), "110");
        end procedure;

        -- Reserved codes must act as the sigmoid
        procedure test_reserved_codes is
        begin
            run_actf_case("reserved");
            run_actf_case("reserved", force_actf => 7);
        end procedure;

        -- With activation off, the code must not matter
        procedure test_activation_off is
        begin
            for code in 0 to 4 loop
                run_actf_case("aen0", force_actf => code);
            end loop;
        end procedure;

    begin
        npu_reset(Clk, ResetN);

        -- Must stay first: checks that nothing undefined leaves the NPU after reset
        run_actf_case("sigregress", check_no_x => true);

        test_actf_readback;
        run_actf_case("relu");
        run_actf_case("tanh");
        run_actf_case("clamp");
        run_actf_case("expa");
        test_reserved_codes;
        test_activation_off;
        run_actf_case("tanh", corrupt => (NEGCTRL = 1));

        -- Verdict: no failure, or exactly one with the negative control
        wait for 1 us;
        sb.finish("NPU ACTF TB", expected_errors => NEGCTRL);
        wait;
    end process;

end testbench;
