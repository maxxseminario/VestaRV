-- VestaRV: NPU testbench
-- Runs a small two-layer network from the staging memory and checks it against a reference
-- Then checks the think-done interrupt and the event-fabric start pulse

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.npu_bfm_pkg.all;

entity NPU_tb is
    generic (
        -- 1 skips the flag clear write, so the interrupt checks must fail
        NEGCTRL : integer := 0
    );
end NPU_tb;

architecture testbench of NPU_tb is

    -- === Constants ===
    -- Clock period
    constant CLK_PERIOD : time := 10 ns;

    -- Test points of the network, and the limit on waiting for a short run
    constant POINTS         : natural := 201;
    constant THINK_POLL_MAX : natural := 4096;

    -- Staging memory: weights of each layer, then outputs of the first layer and of the short runs
    constant W_LAYER1 : natural := 2048;
    constant W_LAYER2 : natural := 2058;
    constant Y_LAYER1 : natural := 256;
    constant Y_IRQ    : natural := 3000;
    constant Y_REF    : natural := 3100;
    constant Y_PULSE  : natural := 3110;
    constant Y_BOTH   : natural := 3120;

    -- Bits of an output word
    constant Y_BITS : natural := 19;


    -- === Signal declarations ===
    -- Clock and reset
    signal Clk    : std_logic := '0';
    signal ResetN : std_logic;

    -- Register port
    signal mmr   : npu_mmr_t := NPU_MMR_IDLE;
    signal mmr_q : std_logic_vector(31 downto 0);

    -- Memory port that the bench drives through the NPU
    signal sram : npu_sram_t := NPU_SRAM_IDLE;

    -- Busy level, think-done interrupt and event-fabric start pulse
    signal NpuActive    : std_logic;
    signal ThinkDoneIrq : std_logic;
    signal task_think   : std_logic := '0';

    -- Memory port from the NPU to the staging memory
    signal NpuSramA_out    : std_logic_vector(11 downto 0);
    signal NpuSramD_out    : std_logic_vector(31 downto 0);
    signal NpuSramCLK_out  : std_logic;
    signal NpuSramCEN_out  : std_logic;
    signal NpuSramGWEN_out : std_logic;
    signal NpuSramWEN_out  : std_logic_vector(3 downto 0);
    signal sram_q          : std_logic_vector(31 downto 0);

    -- Memory clock pulses that end while the clock is high
    signal cut_pulses : natural := 0;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Device under test ===
    -- NPU with its memory outside, in the number format of the entity defaults
    NPU_INST: entity work.NPU
    generic map (
        X_M_BITS => 0,
        W_M_BITS => 3,
        Y_M_BITS => 3,
        N_BITS   => 15,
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
        SramCLK_in      => Clk,
        SramCEN_in      => sram.cen,
        SramGWEN_in     => sram.gwen,
        SramWEN_in      => sram.wen,
        NpuSramA_out    => NpuSramA_out,
        NpuSramD_out    => NpuSramD_out,
        NpuSramCLK_out  => NpuSramCLK_out,
        NpuSramCEN_out  => NpuSramCEN_out,
        NpuSramGWEN_out => NpuSramGWEN_out,
        NpuSramWEN_out  => NpuSramWEN_out,
        NpuActive       => NpuActive,
        ThinkDoneIrq    => ThinkDoneIrq,
        task_think      => task_think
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

    -- Counts memory clock pulses cut by the handover between bus and NPU
    cut_pulse_proc: process(NpuSramCLK_out)
    begin
        if falling_edge(NpuSramCLK_out) and Clk = '1' then
            cut_pulses <= cut_pulses + 1;
        end if;
    end process;

    -- Clock and time limit
    clock_gen(Clk, CLK_PERIOD);
    time_limit("NPU TB", 2 ms);

    -- === Test sequence ===
    -- Runs both layers, then the interrupt and start pulse checks
    stim_proc: process

        -- Runs every test point through one layer
        procedure run_layer(
            ni_m1  : natural;
            nn_m1  : natural;
            aen    : natural;
            ben    : natural;
            wvsar  : natural;
            ivsar  : natural;
            ovsar  : natural) is
        begin
            mmr_write(Clk, mmr, MmrAddrNPUCR, npu_cr(ni_m1, nn_m1, 0, aen, ben));
            mmr_write(Clk, mmr, MmrAddrNPUWVSAR, std_logic_vector(to_unsigned(wvsar, 32)));
            wait_falling(Clk);
            for i in 0 to POINTS - 1 loop
                mmr_write(Clk, mmr, MmrAddrNPUIVSAR, std_logic_vector(to_unsigned(ivsar + i * (ni_m1 + 1), 32)));
                mmr_write(Clk, mmr, MmrAddrNPUOVSAR, std_logic_vector(to_unsigned(ovsar + i * (nn_m1 + 1), 32)));
                mmr_write(Clk, mmr, MmrAddrNPUCR, npu_cr(ni_m1, nn_m1, 1, aen, ben));
                wait_falling(Clk);

                -- The start bit must be seen set before it clears
                mmr.cen <= '0';
                wait_falling(Clk);
                wait until falling_edge(mmr_q(16));
                wait_falling(Clk);
                mmr.cen <= '1';
            end loop;
        end procedure;

        -- Starts a pass-through run of one input and one neuron, and waits for its end
        procedure run_short(
            tag  : string;
            tdie : natural) is
            variable done : boolean;
        begin
            mmr_write(Clk, mmr, MmrAddrNPUCR, npu_cr(think => 1, tdie => tdie));
            think_poll(Clk, mmr, mmr_q, THINK_POLL_MAX, done);
            sb.check_true(tag, done);
        end procedure;

        -- Checks the think-done flag, and the interrupt in the same clock
        procedure check_flag(
            tag  : string;
            flag : std_logic;
            irq  : std_logic) is
            variable rd : std_logic_vector(31 downto 0);
        begin
            mmr_read(Clk, mmr, mmr_q, MmrAddrNPUSR, rd);
            sb.check_bit(tag & ": THINKDONE flag", to_X01(rd(0)), flag);
            sb.check_bit(tag & ": ThinkDoneIrq", to_X01(ThinkDoneIrq), irq);
        end procedure;

        -- Reads the control register for one clock and checks its start bit
        procedure check_start_bit(
            tag : string;
            exp : std_logic) is
        begin
            wait_falling(Clk);
            mmr.a   <= std_logic_vector(to_unsigned(MmrAddrNPUCR, 4));
            mmr.cen <= '0';
            wait_falling(Clk);
            sb.check_bit(tag & ": start bit", to_X01(mmr_q(16)), exp);
            mmr.cen <= '1';
        end procedure;

        -- Loads the inputs and weights and runs both layers
        procedure test_network is
        begin
            report "=== Two-layer network ===";
            sram.cen <= '0';
            sram.wen <= "0000";
            wait_falling(Clk);
            sram_load_file(Clk, sram, "npu_fp_inputs.txt", 0, 16);
            wait_falling(Clk, 5);
            sram_load_file(Clk, sram, "npu_fp_weights.txt", W_LAYER1, 19);
            wait_falling(Clk, 4);
            sram_burst_stop(sram);

            -- One input and five neurons with bias and activation, then five inputs and one neuron
            run_layer(0, 4, 1, 1, W_LAYER1, 0, Y_LAYER1);
            run_layer(4, 0, 0, 0, W_LAYER2, Y_LAYER1, 0);

            -- The memory stays selected from here on, also while the NPU runs
            sram.cen <= '0';
            check_outputs(
                sb,
                Clk,
                sram,
                sram_q,
                "network",
                "npu_expected_fp_outputs.txt",
                0,
                Y_BITS,
                act_name => "npu_actual_fp_outputs.txt");
            wait_falling(Clk, 5);
        end procedure;

        -- The interrupt follows the flag only while it is enabled
        procedure test_irq_enable is
        begin
            report "=== Think-done interrupt (NEGCTRL=" & integer'image(NEGCTRL) & ") ===";
            check_flag("IRQ-a: after the last run, interrupt disabled", '1', '0');

            -- Only byte lane 2 is written; the interrupt is registered, so allow it time
            mmr_write_lanes(Clk, mmr, MmrAddrNPUCR, "1011", npu_cr(tdie => 1));
            wait_rising(Clk, 2);
            sb.check_bit("IRQ-b: ThinkDoneIrq within 2 clocks of the enable", to_X01(ThinkDoneIrq), '1');
        end procedure;

        -- The flag clears when 1 is written, unless the negative control skips that write
        procedure test_flag_clear is
        begin
            mmr_write_lanes(Clk, mmr, MmrAddrNPUSR, "1110", x"00000000");
            check_flag("IRQ-c: after writing 0", '1', '1');

            if NEGCTRL /= 1 then
                mmr_write_lanes(Clk, mmr, MmrAddrNPUSR, "1110", x"00000001");
            else
                report "NEGCTRL=1: the clear write is skipped, so checks below must fail" severity warning;
            end if;
            wait_rising(Clk, 2);
            check_flag("IRQ-c: after writing 1", '0', '0');
        end procedure;

        -- Each run raises the interrupt once
        procedure test_irq_once is
        begin
            mmr_write_vectors(Clk, mmr, 0, W_LAYER1, Y_IRQ);
            run_short("IRQ-d: second run ends in time", 1);

            -- Keep this wait: the interrupt trails the start bit
            wait_rising(Clk, 4);
            sb.check_bit("IRQ-d: ThinkDoneIrq after the second run", to_X01(ThinkDoneIrq), '1');

            -- Once cleared, it stays low without a new run
            mmr_write_lanes(Clk, mmr, MmrAddrNPUSR, "1110", x"00000001");
            wait_rising(Clk, 2);
            sb.check_bit("IRQ-d: ThinkDoneIrq within 2 clocks of the clear", to_X01(ThinkDoneIrq), '0');
            for i in 1 to 50 loop
                wait_rising(Clk);
                sb.check(ThinkDoneIrq = '0', "IRQ-d: ThinkDoneIrq set again without a run, clock " & integer'image(i));
                exit when ThinkDoneIrq /= '0';
            end loop;
        end procedure;

        -- Disabling the interrupt drops it but keeps the flag
        procedure test_irq_disable is
            variable rd : std_logic_vector(31 downto 0);
        begin
            run_short("IRQ-e: third run ends in time", 1);
            wait_rising(Clk, 4);
            sb.check_bit("IRQ-e: ThinkDoneIrq after the third run", to_X01(ThinkDoneIrq), '1');

            mmr_write_lanes(Clk, mmr, MmrAddrNPUCR, "1011", x"00000000");
            wait_rising(Clk, 2);
            sb.check_bit("IRQ-e: ThinkDoneIrq within 2 clocks of the disable", to_X01(ThinkDoneIrq), '0');
            mmr_read(Clk, mmr, mmr_q, MmrAddrNPUSR, rd);
            sb.check_bit("IRQ-e: THINKDONE flag stays set", to_X01(rd(0)), '1');
        end procedure;

        -- A start pulse with the register bus idle starts one run only, as a register write does
        procedure test_start_pulse is
            variable ref_w  : std_logic_vector(31 downto 0);
            variable out_w  : std_logic_vector(31 downto 0);
            variable last_w : std_logic_vector(31 downto 0);
            variable done   : boolean;
        begin
            report "=== Event-fabric start pulse ===";
            mmr_write_vectors(Clk, mmr, 0, W_LAYER1, Y_REF);
            run_short("EVFAB-a: reference run ends in time", 0);
            sram_read_word(Clk, sram, sram_q, Y_REF, ref_w);

            mmr_write(Clk, mmr, MmrAddrNPUOVSAR, std_logic_vector(to_unsigned(Y_PULSE, 32)));
            pulse_high(Clk, task_think);
            check_start_bit("EVFAB-c: after the pulse", '1');
            sb.check_bit("EVFAB-c: NpuActive during the run", to_X01(NpuActive), '1');

            think_poll(Clk, mmr, mmr_q, THINK_POLL_MAX, done);
            sb.check_true("EVFAB-b: run from the pulse ends in time", done);

            -- Give the active flag time to fall
            wait_rising(Clk, 4);
            sb.check_bit("EVFAB-c: NpuActive after the run", to_X01(NpuActive), '0');
            check_start_bit("EVFAB-b: after the run", '0');
            sram_read_word(Clk, sram, sram_q, Y_PULSE, out_w);
            sb.check_slv(
                "EVFAB-b: same output as the reference run",
                out_w(Y_BITS - 1 downto 0),
                ref_w(Y_BITS - 1 downto 0));

            for i in 1 to 5 loop
                wait_rising(Clk, 10);
                check_start_bit("EVFAB-d: no second run, look " & integer'image(i), '0');
            end loop;
            sram_read_word(Clk, sram, sram_q, Y_PULSE, last_w);
            sb.check_slv("EVFAB-d: output is stable", last_w(Y_BITS - 1 downto 0), out_w(Y_BITS - 1 downto 0));
        end procedure;

        -- A register write without start in the same cycle must not block the pulse
        procedure test_pulse_with_write is
            variable done : boolean;
        begin
            mmr_write(Clk, mmr, MmrAddrNPUOVSAR, std_logic_vector(to_unsigned(Y_BOTH, 32)));
            wait_falling(Clk);
            mmr <= (
                cen => '0',
                wen => "0000",
                a   => std_logic_vector(to_unsigned(MmrAddrNPUCR, 4)),
                d   => npu_cr
            );
            task_think <= '1';
            wait_falling(Clk);
            mmr        <= NPU_MMR_IDLE;
            task_think <= '0';

            check_start_bit("EVFAB-e: pulse during a register write", '1');
            think_poll(Clk, mmr, mmr_q, THINK_POLL_MAX, done);
            sb.check_true("EVFAB-e: run ends in time", done);
        end procedure;

    begin
        npu_reset(Clk, ResetN);

        test_network;
        test_irq_enable;
        test_flag_clear;
        test_irq_once;
        test_irq_disable;
        test_start_pulse;
        test_pulse_with_write;
        sb.check(cut_pulses = 0, "RAMCLK: " & integer'image(cut_pulses) & " memory clock pulses cut");

        sb.finish("NPU TB");
        wait;
    end process;

end testbench;
