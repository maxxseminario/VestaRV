-- VestaRV: NPU CONV1D testbench
-- Runs convolution cases from files made by verification/npu/gen_conv_vectors.py
-- With NEGCTRL=1 exactly one check must fail

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.npu_bfm_pkg.all;

entity NPU_conv_tb is
    generic (
        -- 1 spoils one expected value, so that exactly one check fails
        NEGCTRL : integer := 0
    );
end NPU_conv_tb;

architecture testbench of NPU_conv_tb is

    -- === Constants ===
    -- Clock period; a gate-level netlist is timed for this rate
    constant CLK_PERIOD : time := 40 ns;

    -- Longest wait for a case to finish, in clocks
    constant THINK_POLL_MAX : natural := 100000;

    -- Lines of the settings file of a case
    constant K     : natural := 0;
    constant CIN   : natural := 1;
    constant COUT  : natural := 2;
    constant LOUT  : natural := 3;
    constant S     : natural := 4;
    constant D     : natural := 5;
    constant BEN   : natural := 6;
    constant AEN   : natural := 7;
    constant ACTF  : natural := 8;
    constant IVSAR : natural := 9;
    constant WVSAR : natural := 10;
    constant OVSAR : natural := 11;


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
    time_limit("NPU CONV TB", 10 ms);

    -- === Test sequence ===
    -- Runs all cases
    stim_proc: process

        -- Starts one convolution
        procedure think_start(
            cfg  : npu_cfg_t;
            func : natural) is
            variable l_in : natural;
        begin
            mmr_write_vectors(Clk, mmr, cfg(IVSAR), cfg(WVSAR), cfg(OVSAR));

            -- Input length for a convolution without padding, as in the vector generator
            l_in := cfg(D) * (cfg(K) - 1) + 1 + (cfg(LOUT) - 1) * cfg(S);
            mmr_write(
                Clk,
                mmr,
                MmrAddrNPUCFG1,
                std_logic_vector(to_unsigned(cfg(CIN) - 1, 8)) &
                    std_logic_vector(to_unsigned(l_in, 16)) &
                    std_logic_vector(to_unsigned(cfg(D), 4)) &
                    std_logic_vector(to_unsigned(cfg(S), 4)));
            mmr_write(Clk, mmr, MmrAddrNPUCFG2, std_logic_vector(to_unsigned(cfg(LOUT), 32)));
            mmr_write(
                Clk,
                mmr,
                MmrAddrNPUCR,
                npu_cr(
                    ni_m1 => cfg(K) - 1,
                    nn_m1 => cfg(COUT) - 1,
                    think => 1,
                    aen   => cfg(AEN),
                    ben   => cfg(BEN),
                    mode  => NPU_MODE_CONV,
                    actf  => func));
        end procedure;

        -- Polls the start bit like think_poll and notes any write to the staging memory
        procedure think_watch(
            bound : natural;
            ok    : out boolean;
            wrote : out boolean) is
        begin
            ok      := false;
            wrote   := false;
            mmr.cen <= '0';
            mmr.a   <= std_logic_vector(to_unsigned(MmrAddrNPUCR, 4));
            wait_falling(Clk);
            for i in 1 to bound loop
                if to_X01(NpuSramGWEN_out) = '0' then
                    wrote := true;
                end if;
                if to_X01(mmr_q(16)) = '0' then
                    ok := true;
                    exit;
                end if;
                wait_falling(Clk);
            end loop;
            mmr.cen <= '1';
        end procedure;

        -- Runs one case from its files and compares every output
        -- force_actf and exp_name replace the activation and the expected file
        procedure run_conv_case(
            case_name  : string;
            check_no_x : boolean := false;
            corrupt    : boolean := false;
            force_actf : integer := -1;
            exp_name   : string  := "_exp.txt") is
            constant PREFIX : string := "npu_conv_" & case_name;
            variable cfg    : npu_cfg_t(0 to 11);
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
            think_start(cfg, func);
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
                PREFIX & exp_name,
                cfg(OVSAR),
                corrupt    => spoil,
                check_no_x => check_no_x);
            sram_burst_stop(sram);
        end procedure;

        -- No outputs asked for: done at once, with no memory writes
        procedure test_no_outputs is
            constant CASE_NAME : string := "degen_l0";
            variable cfg       : npu_cfg_t(0 to 11);
            variable done      : boolean;
            variable wrote     : boolean;
        begin
            report "=== case: " & CASE_NAME & " ===";
            read_cfg("npu_conv_" & CASE_NAME & "_cfg.txt", cfg);
            think_start(cfg, cfg(ACTF));
            think_watch(200, done, wrote);
            sb.check_true(CASE_NAME & ": Lout=0 completes within bound", done);
            sb.check_true(CASE_NAME & ": Lout=0 issues zero staging-RAM writes", not wrote);
        end procedure;

        -- Configuration registers and reserved offsets read back
        procedure test_registers is
            procedure check_reg(
                tag  : string;
                addr : natural;
                data : std_logic_vector(31 downto 0);
                exp  : std_logic_vector(31 downto 0)) is
                variable rd : std_logic_vector(31 downto 0);
            begin
                mmr_write(Clk, mmr, addr, data);
                mmr_read(Clk, mmr, mmr_q, addr, rd);
                sb.check_slv(tag, rd, exp);
            end procedure;
        begin
            report "=== NPUCFG1/NPUCFG2/reserved-offset readback ===";
            check_reg("NPUCFG1 readback exact (full 32-bit write/read)", MmrAddrNPUCFG1, x"0604D295", x"0604D295");
            check_reg(
                "NPUCFG2 readback (lower 16 stored, upper 16 read 0)",
                MmrAddrNPUCFG2,
                x"ABCD1234",
                x"00001234");
            check_reg("offset 7 (NPUCFG3, no storage) reads 0", MmrAddrNPUCFG3, x"FFFFFFFF", x"00000000");
            check_reg("offset 8 (reserved) reads 0", 8, x"FFFFFFFF", x"00000000");
            check_reg("offset 15 (reserved) reads 0", 15, x"FFFFFFFF", x"00000000");
        end procedure;

        -- Same data with the sigmoid, then with the rectifier
        procedure test_activation is
        begin
            run_conv_case("aen");
            run_conv_case("aen", force_actf => 1, exp_name => "_relu_exp.txt");
        end procedure;

    begin
        npu_reset(Clk, ResetN);

        -- Must stay first, so that undefined registers would show
        run_conv_case("base", check_no_x => true, corrupt => (NEGCTRL = 1));

        test_registers;
        run_conv_case("asym");
        run_conv_case("stride_s2");
        run_conv_case("stride_s4");
        run_conv_case("dil_d2");
        run_conv_case("dil_d4");
        run_conv_case("dil_d8");
        run_conv_case("stride_dil");
        run_conv_case("ben");
        test_activation;
        run_conv_case("sat");
        run_conv_case("multi");
        run_conv_case("degen_l1");
        test_no_outputs;

        -- Verdict: no failure, or exactly one with the negative control
        wait for 1 us;
        sb.finish("NPU CONV TB", expected_errors => NEGCTRL);
        wait;
    end process;

end testbench;
