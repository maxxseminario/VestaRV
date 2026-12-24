-- VestaRV: NPU testbench
-- Runs a small two-layer network with a staging SRAM and checks it against a reference
-- Then checks the think-done interrupt and the event-fabric start pulse

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.standard.all;
use std.textio.all;
use std.env.all;
library work;

-- Fixed point library
use work.fixed_float_types.all;
use work.fixed_pkg.all;

entity NPU_tb is
	generic (
		-- 1 skips the flag clear write, so the interrupt checks must fail
		NEGCTRL : integer := 0
	);
end NPU_tb;

architecture testbench of NPU_tb is
    -- === Constants ===
    -- Clock
    constant CLK_FREQ   : integer 	:= 100e6;
    constant CLK_PERIOD : time		:= 1 sec / CLK_FREQ;
	constant CLK_DELAY	: time 		:= CLK_PERIOD/2;

	-- Active-low memory strobes
	constant MEM_ASSERT			: std_logic	:= '0';
	constant MEM_DEASSERT		: std_logic	:= '1';

	-- Register addresses
	constant MmrAddrNPUCR		: natural	:= 0;
	constant MmrAddrNPUIVSAR	: natural	:= 1;
	constant MmrAddrNPUWVSAR	: natural	:= 2;
	constant MmrAddrNPUOVSAR	: natural	:= 3;
	constant MmrAddrNPUSR		: natural	:= 4;

	-- Fixed point formats of the NPU
	constant X_M_BITS					: integer := 0;
    constant W_M_BITS					: integer := 3;
    constant Y_M_BITS					: integer := 3;
	constant N_BITS						: integer := 15;
	constant RHO						: integer := 2;

    -- === Signal declarations ===
    -- Clock and reset
    signal Clk			: std_logic;
    signal ResetN		: std_logic;

    -- Register bus from the MCU
	signal  MabMmrA		: std_logic_vector(3 downto 0)
							:= (others => '0');
    signal MabMmrD		: std_logic_vector(31 downto 0)
								:= (others => '0');
    signal MabMmrCLK	: std_logic;
    signal MabMmrCEN	: std_logic := MEM_DEASSERT;
    signal MabMmrWEN	: std_logic_vector(3 downto 0)
							:= (others => MEM_DEASSERT);
    signal MabMmrQ		: std_logic_vector(31 downto 0);

    -- SRAM port of the NPU
    signal NpuSramA		: std_logic_vector(11 downto 0);
    signal NpuSramD		: std_logic_vector(31 downto 0);
    signal NpuSramCLK	: std_logic;
    signal NpuSramCEN	: std_logic;
    signal NpuSramGWEN	: std_logic;
    signal NpuSramWEN	: std_logic_vector(3 downto 0);
    signal NpuSramQ		: std_logic_vector(31 downto 0);

    -- Status and think-done interrupt
    signal NpuActive	: std_logic;
    signal ThinkDoneIrq	: std_logic;

    -- Event-fabric start pulse
    signal task_think	: std_logic := '0';

	-- SRAM port after the NPU mux
	signal NpuSramA_out	: std_logic_vector(11 downto 0);
    signal NpuSramD_out	: std_logic_vector(31 downto 0);
    signal NpuSramCLK_out	: std_logic;
    signal NpuSramCEN_out	: std_logic;
    signal NpuSramGWEN_out	: std_logic;
    signal NpuSramWEN_out	: std_logic_vector(3 downto 0);

    -- MCU side of the SRAM, driven by this bench
    signal MabSramA		: std_logic_vector(11 downto 0)
							:= (others => '0');
    signal MabSramD		: std_logic_vector(31 downto 0)
							:= (others => '0');
    signal MabSramCLK	: std_logic;
    signal MabSramCEN	: std_logic := MEM_DEASSERT;
    signal MabSramGWEN	: std_logic := MEM_DEASSERT;
    signal MabSramWEN	: std_logic_vector(3 downto 0)
							:= (others => MEM_DEASSERT);
    signal MabSramPGEN	: std_logic := '0';
    signal MabSramQ		: std_logic_vector(31 downto 0);

    -- Leftover arbitrated SRAM signals
    signal SramA		: std_logic_vector(11 downto 0);
    signal SramD		: std_logic_vector(31 downto 0);
    signal SramCLK		: std_logic;
    signal SramCEN		: std_logic;
    signal SramGWEN		: std_logic;
    signal SramWEN		: std_logic_vector(3 downto 0);
    signal SramQ		: std_logic_vector(31 downto 0);
    signal SramClkEn	: std_logic;

begin
    -- === Device under test ===
    -- NPU with its SRAM outside
    NPU_INST: entity work.NPU
    generic map(
        X_M_BITS	=> X_M_BITS,
        W_M_BITS	=> W_M_BITS,
        Y_M_BITS	=> Y_M_BITS,
        N_BITS		=> N_BITS,
        RHO			=> RHO
    )
    port map(
        Clk			=> Clk,
        ResetN		=> ResetN,

		-- Register bus
        MabMmrA		=> MabMmrA,
        MabMmrD		=> MabMmrD,
        MabMmrCLK	=> MabMmrCLK,
        MabMmrCEN	=> MabMmrCEN,
        MabMmrWEN	=> MabMmrWEN,
        MabMmrQ		=> MabMmrQ,

		-- SRAM signals from the MCU
		SramQ_in	=> NpuSramQ,
		SramA_in 	=> MabSramA,
		SramD_in 	=> MabSramD,
		SramCLK_in 	=> MabSramCLK,
		SramCEN_in 	=> MabSramCEN,
		SramGWEN_in => MabSramGWEN,
		SramWEN_in 	=> MabSramWEN,

		-- SRAM side
        NpuSramA_out	=> NpuSramA_out,
        NpuSramD_out	=> NpuSramD_out,
        NpuSramCLK_out	=> NpuSramCLK_out,
        NpuSramCEN_out	=> NpuSramCEN_out,
        NpuSramGWEN_out	=> NpuSramGWEN_out,
        NpuSramWEN_out	=> NpuSramWEN_out,

		-- Status
        NpuActive	=> NpuActive,
        ThinkDoneIrq	=> ThinkDoneIrq,
        task_think	=> task_think
    );

    -- === SRAM ===
    -- Gated SRAM clock
    SRAM_CLK_CG: entity work.ClkGate
    port map(
        ClkIn	=> Clk,
        En		=> SramClkEn,
        ClkOut	=> SramCLK
    );

    -- Staging SRAM
    SRAM_INST: entity work.sram1p16k_hvt_pg
    port map(
        A		=> NpuSramA_out,
        D		=> NpuSramD_out,
        CLK		=> NpuSramCLK_out,
        CEN		=> NpuSramCEN_out,
        GWEN	=> NpuSramGWEN_out,
        WEN		=> NpuSramWEN_out,
        Q		=> NpuSramQ,
        EMA		=> "000",
        PGEN	=> MabSramPGEN,
        RETN	=> '1'
    );

    -- Clock enable of the SRAM
    SramClkEn <= '1' when (SramCEN = MEM_ASSERT) else '0';

    -- Read data back to the MCU side
    MabSramQ <= NpuSramQ;

	-- === Clocks ===
	-- Main clock
	CLK_PROCESS: process
	begin
		Clk	<= '0';
		wait for CLK_DELAY;
		Clk	<= '1';
		wait for CLK_DELAY;
	end process CLK_PROCESS;

	-- Both MCU-side clocks run from the main clock
	MabMmrCLK	<= Clk;
	MabSramCLK	<= Clk;

	-- === Test sequence ===
	-- Loads the SRAM, runs both layers, then checks outputs, interrupt and start pulse
	SIM_PROCESS: process
		-- Test vector files, which must be in the simulation directory
		file x_file				: text open read_mode is "npu_fp_inputs.txt";
		variable x_file_line	: line;
		file w_file				: text open read_mode is "npu_fp_weights.txt";
		variable w_file_line	: line;
		file y_exp_file			: text open read_mode is "npu_expected_fp_outputs.txt";
		variable y_exp_file_line: line;
		file y_out_file			: text open write_mode is "npu_actual_fp_outputs.txt";
		variable y_out_file_line: line;

		-- File and address variables
		variable data			: integer;
		variable ram_address	: integer := 0;
		variable weight_count	: integer := 0;

		-- Loop limits and error count
		constant layer_loop	: integer 	:= 201;
		variable x_address		: integer 	:= 0;
		variable y_address		: integer 	:= 256;
		variable error_count	: integer 	:= 0;

		-- Interrupt checks
		variable irq_error_count	: integer	:= 0;
		variable think_poll_i		: integer	:= 0;
		constant THINK_POLL_MAX		: integer	:= 4096;

		-- Start pulse checks
		variable evfab_error_count	: integer	:= 0;
		variable evfab_poll_i		: integer	:= 0;
		variable reg_launch_val		: integer	:= 0;
		variable task_launch_val	: integer	:= 0;
		variable task_launch_val2	: integer	:= 0;
	begin
		-- Reset the NPU
		report "[NPU_TB] Starting NPU testbench simulation..." severity note;
		ResetN		<= '0';
		wait for 1 us;
		wait until falling_edge(Clk);
		ResetN		<= '1';
		MabSramPGEN	<= '0';
		wait for 1 us;
		report "[NPU_TB] Reset complete." severity note;

		-- Load the network inputs
		report "[NPU_TB] Loading inputs to SRAM..." severity note;
		MabSramCEN	<= MEM_ASSERT;
		MabSramWEN	<= (others => MEM_ASSERT);
		wait until falling_edge(MabSramCLK);
		LOAD_X_LOOP: loop
			exit when endfile(x_file);
			readline(x_file, x_file_line);
			read(x_file_line, data);
			MabSramA	<= std_logic_vector(to_unsigned(ram_address, MabSramA'length));
			MabSramD	<= (31 downto (X_M_BITS+N_BITS+1) => '0') &
							std_logic_vector(to_signed(data, 16));
			wait until falling_edge(MabSramCLK);
			MabSramGWEN	<= MEM_ASSERT;
			wait until falling_edge(MabSramCLK);
			MabSramGWEN	<= MEM_DEASSERT;
			ram_address	:= ram_address + 1;
			if (ram_address mod 25 = 0) then
				report "[NPU_TB] Inputs loaded: " & integer'image(ram_address) & " (SRAM addr " & integer'image(ram_address - 1) & ")." severity note;
			end if;
		end loop LOAD_X_LOOP;
		file_close(x_file);
		report "[NPU_TB] Inputs loaded to SRAM." severity note;
		wait for (5*clk_period);

		-- Load the weights
		report "[NPU_TB] Loading weights to SRAM..." severity note;
		ram_address	:= 2048;
		wait until falling_edge(MabSramCLK);
		LOAD_W_LOOP: loop
			exit when endfile(w_file);
			readline(w_file, w_file_line);
			read(w_file_line, data);
			MabSramA	<= std_logic_vector(to_unsigned(ram_address, MabSramA'length));
			MabSramD	<= (31 downto (W_M_BITS+N_BITS+1) => '0') &
							std_logic_vector(to_signed(data, 19));
			wait until falling_edge(MabSramCLK);
			MabSramGWEN	<= MEM_ASSERT;
			wait until falling_edge(MabSramCLK);
			MabSramGWEN	<= MEM_DEASSERT;
			ram_address	:= ram_address + 1;
			weight_count := weight_count + 1;
			report "[NPU_TB] Weight " & integer'image(weight_count) & " loaded (value=" & integer'image(data) & ", SRAM addr " & integer'image(ram_address - 1) & ")." severity note;
		end loop LOAD_W_LOOP;
		file_close(w_file);
		report "[NPU_TB] Weights loaded to SRAM. Total weights: " & integer'image(weight_count) & "." severity note;
		wait for (5*clk_period);
		MabSramWEN	<= (others => MEM_DEASSERT);
		MabSramCEN	<= MEM_DEASSERT;

		-- === First layer ===
		-- Bias and activation on, one input, five neurons
		report "[NPU_TB] Configuring MMRs for Layer 1..." severity note;
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrWEN	<= (others => MEM_ASSERT);
		MabMmrD		<=	(31 downto 19 => '0') 					&
				   		'1'										&
						'1'										&
						'0'										&
						std_logic_vector(to_unsigned(0, 8))		&
						std_logic_vector(to_unsigned(4, 8));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Weight start address
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUWVSAR, MabMmrA'length));
		MabMmrD		<= 	(31 downto 12 => '0') 					&
						std_logic_vector(to_unsigned(2048, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;
		wait until falling_edge(MabMmrCLK);

		-- Run every test point through the first layer
		report "[NPU_TB] Starting Layer 1 inference loop (" & integer'image(layer_loop) & " points)..." severity note;
		LAYER_1_LOOP: for i in 1 to layer_loop loop
			report "[NPU_TB] Layer 1: Point " & integer'image(i) & "/" & integer'image(layer_loop) & " - configuring MMRs." severity note;

			-- Input start address
			wait until falling_edge(MabMmrCLK);
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUIVSAR, MabMmrA'length));
			MabMmrWEN	<= (others => MEM_ASSERT);
			MabMmrD		<= 	(31 downto 12 => '0') 					&
							std_logic_vector(to_unsigned(x_address, 12));
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_DEASSERT;

			-- Output start address
			wait until falling_edge(MabMmrCLK);
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUOVSAR, MabMmrA'length));
			MabMmrD		<= 	(31 downto 12 => '0') 					&
							std_logic_vector(to_unsigned(y_address, 12));
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_DEASSERT;

			-- Start the run
			wait until falling_edge(MabMmrCLK);
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
			MabMmrD		<=	(31 downto 19 => '0') 					&
							'1'										&
							'1'										&
							'1'										&
							std_logic_vector(to_unsigned(0, 8))		&
							std_logic_vector(to_unsigned(4, 8));
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrWEN	<= (others => MEM_DEASSERT);
			MabMmrCEN	<= MEM_DEASSERT;
			wait until falling_edge(MabMmrCLK);
			report "[NPU_TB] Layer 1: Point " & integer'image(i) & "/" & integer'image(layer_loop) & " - NPU activated, waiting for completion..." severity note;

			-- Wait until the start bit clears
			MabMmrCEN	<= MEM_ASSERT;
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
			wait until falling_edge(MabMmrCLK);
			wait until falling_edge(MabMmrQ(16));
			MabMmrCEN	<= MEM_DEASSERT;
			wait until falling_edge(MabMmrCLK);
			report "[NPU_TB] Layer 1: Point " & integer'image(i) & "/" & integer'image(layer_loop) & " - complete." severity note;

			-- Next test point
			x_address	:= x_address + 1;
			y_address	:= y_address + 5;
		end loop LAYER_1_LOOP;
		report "[NPU_TB] Layer 1 complete." severity note;

		-- === Second layer ===
		-- Bias and activation off, five inputs, one neuron
		report "[NPU_TB] Configuring MMRs for Layer 2..." severity note;
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrWEN	<= (others => MEM_ASSERT);
		MabMmrD		<=	(31 downto 19 => '0') 					&
				   		'0'										&
						'0'										&
						'0'										&
						std_logic_vector(to_unsigned(4, 8))		&
						std_logic_vector(to_unsigned(0, 8));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Weight start address
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUWVSAR, MabMmrA'length));
		MabMmrD		<= 	(31 downto 12 => '0') 					&
						std_logic_vector(to_unsigned(2058, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;
		wait until falling_edge(MabMmrCLK);

		-- Run every test point through the second layer
		report "[NPU_TB] Starting Layer 2 inference loop (" & integer'image(layer_loop) & " points)..." severity note;
		x_address	:= 256;
		y_address	:= 0;
		LAYER_2_LOOP: for i in 1 to layer_loop loop
			report "[NPU_TB] Layer 2: Point " & integer'image(i) & "/" & integer'image(layer_loop) & " - configuring MMRs." severity note;

			-- Input start address
			wait until falling_edge(MabMmrCLK);
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUIVSAR, MabMmrA'length));
			MabMmrWEN	<= (others => MEM_ASSERT);
			MabMmrD		<= 	(31 downto 12 => '0') 					&
							std_logic_vector(to_unsigned(x_address, 12));
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_DEASSERT;

			-- Output start address
			wait until falling_edge(MabMmrCLK);
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUOVSAR, MabMmrA'length));
			MabMmrD		<= 	(31 downto 12 => '0') 					&
							std_logic_vector(to_unsigned(y_address, 12));
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_DEASSERT;

			-- Start the run
			wait until falling_edge(MabMmrCLK);
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
			MabMmrD		<=	(31 downto 19 => '0') 					&
							'0'										&
							'0'										&
							'1'										&
							std_logic_vector(to_unsigned(4, 8))		&
							std_logic_vector(to_unsigned(0, 8));
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrWEN	<= (others => MEM_DEASSERT);
			MabMmrCEN	<= MEM_DEASSERT;
			wait until falling_edge(MabMmrCLK);
			report "[NPU_TB] Layer 2: Point " & integer'image(i) & "/" & integer'image(layer_loop) & " - NPU activated, waiting for completion..." severity note;

			-- Wait until the start bit clears
			MabMmrCEN	<= MEM_ASSERT;
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
			wait until falling_edge(MabMmrCLK);
			wait until falling_edge(MabMmrQ(16));
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN	<= MEM_DEASSERT;
			report "[NPU_TB] Layer 2: Point " & integer'image(i) & "/" & integer'image(layer_loop) & " - complete." severity note;

			-- Next test point
			x_address	:= x_address + 5;
			y_address	:= y_address + 1;
		end loop LAYER_2_LOOP;
		report "[NPU_TB] Layer 2 complete." severity note;

		-- === Output check ===
		-- Read the outputs and compare them with the reference
		report "[NPU_TB] Extracting output values from SRAM..." severity note;
		MabSramCEN	<= MEM_ASSERT;
		ram_address	:= 0;
		GET_Y_LOOP: for i in 1 to layer_loop loop
			wait until falling_edge(MabSramCLK);
			MabSramA	<= std_logic_vector(to_unsigned(ram_address, MabSramA'length));
			wait until falling_edge(MabSramCLK);
			readline(y_exp_file, y_exp_file_line);
			read(y_exp_file_line, data);

			-- Count mismatches so that the whole vector is compared
			if (data /= to_integer(signed(MabSramQ((Y_M_BITS + N_BITS) downto 0)))) then
				error_count := error_count + 1;
				report "FAIL: point " & integer'image(i) & " output mismatch (Y_HW = "
						& integer'image(to_integer(signed(MabSramQ((Y_M_BITS + N_BITS) downto 0)))) & ", Y_SW = " & integer'image(data) & ")"
						severity warning;
			end if;
			write(y_out_file_line, to_integer(signed(MabSramQ((Y_M_BITS + N_BITS) downto 0))), left, 18);
			writeline(y_out_file, y_out_file_line);
			ram_address	:= ram_address + 1;
			if (i mod 25 = 0) or (i = layer_loop) then
				report "[NPU_TB] Outputs extracted: " & integer'image(i) & "/" & integer'image(layer_loop) & "." severity note;
			end if;
		end loop GET_Y_LOOP;
		wait until falling_edge(MabSramCLK);
		file_close(y_out_file);
		file_close(y_exp_file);
		wait for (5*clk_period);

		-- === Think-done interrupt ===
		report "[NPU_TB] Starting NPU IRQ test phase (NEGCTRL=" & integer'image(NEGCTRL) & ")..." severity note;

		-- Flag is set by the last run, but the interrupt is still disabled
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUSR, MabMmrA'length));
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		wait until falling_edge(MabMmrCLK);
		if to_X01(MabMmrQ(0)) /= '1' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-a): NPUSR.THINKDONE expected 1 after the Layer-2 THINK completions, read '"
					& std_logic'image(to_X01(MabMmrQ(0))) & "'" severity warning;
		end if;
		if to_X01(ThinkDoneIrq) /= '0' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-a): ThinkDoneIrq expected 0 (TDIE=0 gates it off), read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;
		MabMmrCEN	<= MEM_DEASSERT;
		report "[NPU_TB] IRQ-a: THINKDONE=1 / ThinkDoneIrq=0 (TDIE=0) OK." severity note;

		-- Enable the interrupt and write the shared byte lane back unchanged
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrD		<= (31 downto 20 => '0')	&
						'1'						&
						'0'						&
						'0'						&
						'0'						&
						(15 downto 0 => '0');
		MabMmrWEN	<= (
            2      => MEM_ASSERT,
            others => MEM_DEASSERT
        );
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Interrupt level is registered, so allow it time
		for k in 1 to 2 loop
			wait until rising_edge(Clk);
		end loop;
		if to_X01(ThinkDoneIrq) /= '1' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-b): ThinkDoneIrq expected 1 within 2 Clk of TDIE=1 (THINKDONE already 1), read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;
		report "[NPU_TB] IRQ-b: TDIE=1 -> ThinkDoneIrq=1 within 2 Clk OK." severity note;

		-- Writing 0 to the flag must change nothing
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUSR, MabMmrA'length));
		MabMmrD		<= (31 downto 1 => '0') & '0';
		MabMmrWEN	<= (
            0      => MEM_ASSERT,
            others => MEM_DEASSERT
        );
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUSR, MabMmrA'length));
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		wait until falling_edge(MabMmrCLK);
		if to_X01(MabMmrQ(0)) /= '1' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-c): NPUSR.THINKDONE expected to STAY 1 after a write-0 (W1C ignores 0), read '"
					& std_logic'image(to_X01(MabMmrQ(0))) & "'" severity warning;
		end if;
		if to_X01(ThinkDoneIrq) /= '1' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-c): ThinkDoneIrq expected to STAY 1 after a write-0 to NPUSR, read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;
		MabMmrCEN	<= MEM_DEASSERT;
		report "[NPU_TB] IRQ-c(write-0): flag/IRQ unaffected OK." severity note;

		-- Writing 1 must clear flag and interrupt, unless the negative control is on
		if (NEGCTRL /= 1) then
			wait until falling_edge(MabMmrCLK);
			MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUSR, MabMmrA'length));
			MabMmrD		<= (31 downto 1 => '0') & '1';
			MabMmrWEN	<= (
                0      => MEM_ASSERT,
                others => MEM_DEASSERT
            );
			MabMmrCEN	<= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrWEN	<= (others => MEM_DEASSERT);
			MabMmrCEN	<= MEM_DEASSERT;
		else
			report "[NPU_TB] NEGCTRL=1: deliberately SKIPPING the W1C clear write (IRQ-c) -- flag/IRQ must stay asserted and the checks below must FAIL." severity warning;
		end if;
		for k in 1 to 2 loop
			wait until rising_edge(Clk);
		end loop;
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUSR, MabMmrA'length));
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		wait until falling_edge(MabMmrCLK);
		if to_X01(MabMmrQ(0)) /= '0' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-c): NPUSR.THINKDONE expected 0 after the W1C write, read '"
					& std_logic'image(to_X01(MabMmrQ(0))) & "'" severity warning;
		end if;
		if to_X01(ThinkDoneIrq) /= '0' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-c): ThinkDoneIrq expected 0 within 2 Clk of the W1C write, read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;
		MabMmrCEN	<= MEM_DEASSERT;
		report "[NPU_TB] IRQ-c(W1C write-1): flag/IRQ cleared check complete." severity note;

		-- A short pass-through run must raise the interrupt again
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUIVSAR, MabMmrA'length));
		MabMmrWEN	<= (others => MEM_ASSERT);
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(0, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Weight vector start address
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUWVSAR, MabMmrA'length));
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(2048, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Output vector start address
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUOVSAR, MabMmrA'length));
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(3000, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Start one input and one neuron, interrupt still enabled
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrD		<=	(31 downto 20 => '0')					&
						'1'										&
						'0'										&
						'0'										&
						'1'										&
						std_logic_vector(to_unsigned(0, 8))		&
						std_logic_vector(to_unsigned(0, 8));
		MabMmrWEN	<= (others => MEM_ASSERT);
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Bounded wait for the end of the run
		think_poll_i := 0;
		MabMmrCEN	<= MEM_ASSERT;
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		wait until falling_edge(MabMmrCLK);
		while (to_X01(MabMmrQ(16)) = '1') and (think_poll_i < THINK_POLL_MAX) loop
			wait until falling_edge(MabMmrCLK);
			think_poll_i := think_poll_i + 1;
		end loop;
		MabMmrCEN	<= MEM_DEASSERT;
		if think_poll_i >= THINK_POLL_MAX then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-d): 2nd THINK did not complete within " & integer'image(THINK_POLL_MAX) &
					" bounded poll cycles" severity warning;
		end if;

		-- Keep this wait: the interrupt level trails the start bit
		for k in 1 to 4 loop
			wait until rising_edge(Clk);
		end loop;
		if to_X01(ThinkDoneIrq) /= '1' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-d): ThinkDoneIrq expected 1 after the 2nd THINK completed (TDIE still 1), read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;
		report "[NPU_TB] IRQ-d: 2nd THINK fired ThinkDoneIrq again OK." severity note;

		-- Clear the flag, then the interrupt must stay low without a new run
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUSR, MabMmrA'length));
		MabMmrD		<= (31 downto 1 => '0') & '1';
		MabMmrWEN	<= (
            0      => MEM_ASSERT,
            others => MEM_DEASSERT
        );
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;
		for k in 1 to 2 loop
			wait until rising_edge(Clk);
		end loop;
		if to_X01(ThinkDoneIrq) /= '0' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-d): ThinkDoneIrq expected 0 within 2 Clk of the W1C clear, read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;
		for k in 1 to 50 loop
			wait until rising_edge(Clk);
			if to_X01(ThinkDoneIrq) /= '0' then
				irq_error_count := irq_error_count + 1;
				report "FAIL(IRQ-d): ThinkDoneIrq re-asserted at cycle " & integer'image(k) &
						" with no new THINK -- IRQ must fire exactly once per THINK" severity warning;
				exit;
			end if;
		end loop;
		report "[NPU_TB] IRQ-d: once-per-THINK property holds (50 Clk quiet check) OK." severity note;

		-- Another short run sets flag and interrupt again
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrD		<=	(31 downto 20 => '0')					&
						'1'										&
						'0'										&
						'0'										&
						'1'										&
						std_logic_vector(to_unsigned(0, 8))		&
						std_logic_vector(to_unsigned(0, 8));
		MabMmrWEN	<= (others => MEM_ASSERT);
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Bounded wait for the end of the run
		think_poll_i := 0;
		MabMmrCEN	<= MEM_ASSERT;
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		wait until falling_edge(MabMmrCLK);
		while (to_X01(MabMmrQ(16)) = '1') and (think_poll_i < THINK_POLL_MAX) loop
			wait until falling_edge(MabMmrCLK);
			think_poll_i := think_poll_i + 1;
		end loop;
		MabMmrCEN	<= MEM_DEASSERT;
		if think_poll_i >= THINK_POLL_MAX then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-e): 3rd THINK did not complete within " & integer'image(THINK_POLL_MAX) &
					" bounded poll cycles" severity warning;
		end if;

		-- Allow for the delay of the interrupt level
		for k in 1 to 4 loop
			wait until rising_edge(Clk);
		end loop;
		if to_X01(ThinkDoneIrq) /= '1' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-e): ThinkDoneIrq expected 1 after the 3rd THINK completed, read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;

		-- Disabling the interrupt drops the level but must keep the flag
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrD		<= (31 downto 20 => '0') & '0' & '0' & '0' & '0' & (15 downto 0 => '0');
		MabMmrWEN	<= (
            2      => MEM_ASSERT,
            others => MEM_DEASSERT
        );
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;
		for k in 1 to 2 loop
			wait until rising_edge(Clk);
		end loop;
		if to_X01(ThinkDoneIrq) /= '0' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-e): ThinkDoneIrq expected 0 within 2 Clk of clearing TDIE, read '"
					& std_logic'image(to_X01(ThinkDoneIrq)) & "'" severity warning;
		end if;
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUSR, MabMmrA'length));
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		wait until falling_edge(MabMmrCLK);
		if to_X01(MabMmrQ(0)) /= '1' then
			irq_error_count := irq_error_count + 1;
			report "FAIL(IRQ-e): NPUSR.THINKDONE expected to STAY 1 after clearing TDIE (flag is TDIE-independent), read '"
					& std_logic'image(to_X01(MabMmrQ(0))) & "'" severity warning;
		end if;
		MabMmrCEN	<= MEM_DEASSERT;
		report "[NPU_TB] IRQ-e: clearing TDIE drops ThinkDoneIrq while THINKDONE stays 1 (IE gating way 2) OK." severity note;

		report "[NPU_TB] NPU IRQ test phase complete (" & integer'image(irq_error_count) & " check(s) failed)." severity note;

		-- Verdict of the interrupt checks
		if irq_error_count = 0 then
			report LF & LF &
				"    ##################################################" & LF &
				"    ##                                              ##" & LF &
				"    ##       NPU IRQ TESTS PASSED                   ##" & LF &
				"    ##                                              ##" & LF &
				"    ##################################################" & LF
				severity note;
		else
			report LF & LF &
				"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
				"    !!                                              !!" & LF &
				"    !!    NPU IRQ TESTS FAILED: " & integer'image(irq_error_count) &
					   " CHECK(S) FAILED" & LF &
				"    !!                                              !!" & LF &
				"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
				severity warning;
		end if;
		error_count := error_count + irq_error_count;

		-- === Event-fabric start pulse ===
		report "[NPU_TB] Starting EVFAB task_think test phase..." severity note;

		-- Reference: start a pass-through run by register write
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUIVSAR, MabMmrA'length));
		MabMmrWEN	<= (others => MEM_ASSERT);
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(0, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Weight start address
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUWVSAR, MabMmrA'length));
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(2048, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Output start address
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUOVSAR, MabMmrA'length));
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(3100, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Start by register write
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrD		<=	(31 downto 20 => '0')					&
						'0'										&
						'0'										&
						'0'										&
						'1'										&
						std_logic_vector(to_unsigned(0, 8))		&
						std_logic_vector(to_unsigned(0, 8));
		MabMmrWEN	<= (others => MEM_ASSERT);
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Bounded wait for the end of the run
		evfab_poll_i := 0;
		MabMmrCEN	<= MEM_ASSERT;
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		wait until falling_edge(MabMmrCLK);
		while (to_X01(MabMmrQ(16)) = '1') and (evfab_poll_i < THINK_POLL_MAX) loop
			wait until falling_edge(MabMmrCLK);
			evfab_poll_i := evfab_poll_i + 1;
		end loop;
		MabMmrCEN	<= MEM_DEASSERT;
		if evfab_poll_i >= THINK_POLL_MAX then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-a): register-launched reference THINK did not complete within " &
					integer'image(THINK_POLL_MAX) & " bounded poll cycles" severity warning;
		end if;

		-- Read the reference output
		MabSramCEN	<= MEM_ASSERT;
		wait until falling_edge(MabSramCLK);
		MabSramA	<= std_logic_vector(to_unsigned(3100, MabSramA'length));
		wait until falling_edge(MabSramCLK);
		reg_launch_val := to_integer(signed(MabSramQ((Y_M_BITS + N_BITS) downto 0)));
		report "[NPU_TB] EVFAB-a: register-launched reference value = " & integer'image(reg_launch_val) & "." severity note;

		-- New output address, then start the same run with the pulse
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUOVSAR, MabMmrA'length));
		MabMmrWEN	<= (others => MEM_ASSERT);
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(3110, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;

		-- Pulse with the register bus idle
		wait until falling_edge(MabMmrCLK);
		task_think	<= '1';
		wait until falling_edge(MabMmrCLK);
		task_think	<= '0';
		report "[NPU_TB] EVFAB-b: task_think pulsed for one MabMmrCLK (CEN deasserted throughout)." severity note;

		-- Start bit and active flag must both be set
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		if to_X01(MabMmrQ(16)) /= '1' then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-c): NPUCR bit 16 expected 1 shortly after the task_think pulse (task-started THINK running), read '"
					& std_logic'image(to_X01(MabMmrQ(16))) & "'" severity warning;
		end if;
		if to_X01(NpuActive) /= '1' then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-c): NpuActive expected 1 while the task-started THINK is running, read '"
					& std_logic'image(to_X01(NpuActive)) & "'" severity warning;
		end if;
		MabMmrCEN	<= MEM_DEASSERT;
		report "[NPU_TB] EVFAB-c: NPUCR.16=1 / NpuActive=1 during the task-started THINK OK." severity note;

		-- Bounded wait for the end of the run
		evfab_poll_i := 0;
		MabMmrCEN	<= MEM_ASSERT;
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		wait until falling_edge(MabMmrCLK);
		while (to_X01(MabMmrQ(16)) = '1') and (evfab_poll_i < THINK_POLL_MAX) loop
			wait until falling_edge(MabMmrCLK);
			evfab_poll_i := evfab_poll_i + 1;
		end loop;
		MabMmrCEN	<= MEM_DEASSERT;
		if evfab_poll_i >= THINK_POLL_MAX then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-b): task-started THINK did not complete within " &
					integer'image(THINK_POLL_MAX) & " bounded poll cycles" severity warning;
		end if;

		-- Give the active flag time to fall
		for k in 1 to 4 loop
			wait until rising_edge(Clk);
		end loop;
		if to_X01(NpuActive) /= '0' then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-c): NpuActive expected 0 after the task-started THINK completed, read '"
					& std_logic'image(to_X01(NpuActive)) & "'" severity warning;
		end if;
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		if to_X01(MabMmrQ(16)) /= '0' then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-b): NPUCR bit 16 expected 0 after the task-started THINK completed (trailing clear), read '"
					& std_logic'image(to_X01(MabMmrQ(16))) & "'" severity warning;
		end if;
		MabMmrCEN	<= MEM_DEASSERT;

		-- Output must match the register-started reference
		MabSramCEN	<= MEM_ASSERT;
		wait until falling_edge(MabSramCLK);
		MabSramA	<= std_logic_vector(to_unsigned(3110, MabSramA'length));
		wait until falling_edge(MabSramCLK);
		task_launch_val := to_integer(signed(MabSramQ((Y_M_BITS + N_BITS) downto 0)));
		if task_launch_val /= reg_launch_val then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-b): task-launched THINK output mismatch (task = " &
					integer'image(task_launch_val) & ", register-launched reference = " &
					integer'image(reg_launch_val) & ")" severity warning;
		end if;
		report "[NPU_TB] EVFAB-b: task-launched value = " & integer'image(task_launch_val) &
				" (register-launched reference = " & integer'image(reg_launch_val) & ") OK." severity note;

		-- The pulse must start only one run and leave the output stable
		for k in 1 to 50 loop
			wait until rising_edge(Clk);
			if (k mod 10) = 0 then
				wait until falling_edge(MabMmrCLK);
				MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
				MabMmrCEN	<= MEM_ASSERT;
				wait until falling_edge(MabMmrCLK);
				if to_X01(MabMmrQ(16)) /= '0' then
					evfab_error_count := evfab_error_count + 1;
					report "FAIL(EVFAB-d): NPUCR bit 16 re-asserted at quiet-check " & integer'image(k) &
							" -- the task_think pulse must be consumed exactly once" severity warning;
				end if;
				MabMmrCEN	<= MEM_DEASSERT;
			end if;
		end loop;
		MabSramCEN	<= MEM_ASSERT;
		wait until falling_edge(MabSramCLK);
		MabSramA	<= std_logic_vector(to_unsigned(3110, MabSramA'length));
		wait until falling_edge(MabSramCLK);
		task_launch_val2 := to_integer(signed(MabSramQ((Y_M_BITS + N_BITS) downto 0)));
		if task_launch_val2 /= task_launch_val then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-d): task-launched output changed after the pulse-only quiet check (was " &
					integer'image(task_launch_val) & ", now " & integer'image(task_launch_val2) & ")" severity warning;
		end if;
		report "[NPU_TB] EVFAB-d: pulse consumed exactly once (50 Clk quiet check), output stable OK." severity note;

		-- A register write without start in the same cycle must not block the pulse
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUOVSAR, MabMmrA'length));
		MabMmrWEN	<= (others => MEM_ASSERT);
		MabMmrD		<= (31 downto 12 => '0') & std_logic_vector(to_unsigned(3120, 12));
		wait until falling_edge(MabMmrCLK);
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;

		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));

		-- This write leaves the start bit low
		MabMmrD		<=	(31 downto 20 => '0')					&
						'0'										&
						'0'										&
						'0'										&
						'0'										&
						std_logic_vector(to_unsigned(0, 8))		&
						std_logic_vector(to_unsigned(0, 8));
		MabMmrWEN	<= (others => MEM_ASSERT);
		MabMmrCEN	<= MEM_ASSERT;
		task_think	<= '1';
		wait until falling_edge(MabMmrCLK);
		MabMmrWEN	<= (others => MEM_DEASSERT);
		MabMmrCEN	<= MEM_DEASSERT;
		task_think	<= '0';

		-- The run must have started
		wait until falling_edge(MabMmrCLK);
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		MabMmrCEN	<= MEM_ASSERT;
		wait until falling_edge(MabMmrCLK);
		if to_X01(MabMmrQ(16)) /= '1' then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-e): NPUCR bit 16 expected 1 after a coincident register-write(bit16=0)+task_think pulse (task must win), read '"
					& std_logic'image(to_X01(MabMmrQ(16))) & "'" severity warning;
		end if;
		MabMmrCEN	<= MEM_DEASSERT;
		report "[NPU_TB] EVFAB-e: coincident NPUCR write (bit16=0) + task_think pulse still started a THINK OK." severity note;

		-- Let this run finish
		evfab_poll_i := 0;
		MabMmrCEN	<= MEM_ASSERT;
		MabMmrA		<= std_logic_vector(to_unsigned(MmrAddrNPUCR, MabMmrA'length));
		wait until falling_edge(MabMmrCLK);
		while (to_X01(MabMmrQ(16)) = '1') and (evfab_poll_i < THINK_POLL_MAX) loop
			wait until falling_edge(MabMmrCLK);
			evfab_poll_i := evfab_poll_i + 1;
		end loop;
		MabMmrCEN	<= MEM_DEASSERT;
		if evfab_poll_i >= THINK_POLL_MAX then
			evfab_error_count := evfab_error_count + 1;
			report "FAIL(EVFAB-e): coincident-launched THINK did not complete within " &
					integer'image(THINK_POLL_MAX) & " bounded poll cycles" severity warning;
		end if;

		report "[NPU_TB] EVFAB task_think test phase complete (" & integer'image(evfab_error_count) & " check(s) failed)." severity note;

		-- Verdict of the start pulse checks
		if evfab_error_count = 0 then
			report LF & LF &
				"    ##################################################" & LF &
				"    ##                                              ##" & LF &
				"    ##       NPU EVFAB TASK_THINK TESTS PASSED      ##" & LF &
				"    ##                                              ##" & LF &
				"    ##################################################" & LF
				severity note;
		else
			report LF & LF &
				"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
				"    !!                                              !!" & LF &
				"    !!    NPU EVFAB TASK_THINK TESTS FAILED: " & integer'image(evfab_error_count) &
					   " CHECK(S) FAILED" & LF &
				"    !!                                              !!" & LF &
				"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
				severity warning;
		end if;
		error_count := error_count + evfab_error_count;

		-- Final verdict
		if error_count = 0 then
			report LF & LF &
				"    ##################################################" & LF &
				"    ##                                              ##" & LF &
				"    ##         NPU TB:  ALL CHECKS PASSED           ##" & LF &
				"    ##                                              ##" & LF &
				"    ##################################################" & LF
				severity note;
		else
			report LF & LF &
				"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
				"    !!                                              !!" & LF &
				"    !!    NPU TB:  " & integer'image(error_count) &
					   " CHECK(S) FAILED" & LF &
				"    !!                                              !!" & LF &
				"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
				severity warning;
		end if;

		stop;
		wait;
	end process SIM_PROCESS;
end testbench;
