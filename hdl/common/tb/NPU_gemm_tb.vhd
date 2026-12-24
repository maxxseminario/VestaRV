-- Test of the matrix-multiply mode of the NPU, with its staging memory
-- Loads each case from npu_gemm_ files, runs it and compares every output
-- The generics must match the chip, because the golden files are encoded for it

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.standard.all;
use std.textio.all;
use std.env.all;
library work;
use work.periph_tb_pkg.all;

entity NPU_gemm_tb is
	generic (
		-- Set to 1 to corrupt one expected value, so that exactly one check fails
		NEGCTRL : integer := 0
	);
end NPU_gemm_tb;

architecture testbench of NPU_gemm_tb is
	-- === Constants ===
	-- Clock period; a gate-level netlist is timed for this rate
	constant CLK_FREQ   : integer 	:= 25e6;
	constant CLK_PERIOD : time		:= 1 sec / CLK_FREQ;
	constant CLK_DELAY	: time 		:= CLK_PERIOD/2;

	-- Memory port levels
	constant MEM_ASSERT			: std_logic	:= '0';
	constant MEM_DEASSERT		: std_logic	:= '1';

	-- Register addresses; offset 7 has no storage
	constant MmrAddrNPUCR		: natural	:= 0;
	constant MmrAddrNPUIVSAR	: natural	:= 1;
	constant MmrAddrNPUWVSAR	: natural	:= 2;
	constant MmrAddrNPUOVSAR	: natural	:= 3;
	constant MmrAddrNPUSR		: natural	:= 4;
	constant MmrAddrNPUCFG1		: natural	:= 5;
	constant MmrAddrNPUCFG2		: natural	:= 6;
	constant MmrAddrNPUCFG3		: natural	:= 7;

	-- Number format of the chip, not the defaults of the entity
	constant X_M_BITS					: integer := 0;
    constant W_M_BITS					: integer := 7;
    constant Y_M_BITS					: integer := 7;
	constant N_BITS						: integer := 24;
	constant RHO						: integer := 2;

	-- Limit for the completion poll, above the longest case
	constant THINK_POLL_MAX				: natural := 260000;

    -- === Signal declarations ===
    -- Clock, register port and memory port of the NPU
    signal Clk			: std_logic;
    signal ResetN		: std_logic;
	signal  MabMmrA		: std_logic_vector(3 downto 0)
							:= (others => '0');
    signal MabMmrD		: std_logic_vector(31 downto 0)
								:= (others => '0');
    signal MabMmrCLK	: std_logic;
    signal MabMmrCEN	: std_logic := MEM_DEASSERT;
    signal MabMmrWEN	: std_logic_vector(3 downto 0)
							:= (others => MEM_DEASSERT);
    signal MabMmrQ		: std_logic_vector(31 downto 0);
    signal NpuSramA		: std_logic_vector(11 downto 0);
    signal NpuSramD		: std_logic_vector(31 downto 0);
    signal NpuSramCLK	: std_logic;
    signal NpuSramCEN	: std_logic;
    signal NpuSramGWEN	: std_logic;
    signal NpuSramWEN	: std_logic_vector(3 downto 0);
    signal NpuSramQ		: std_logic_vector(31 downto 0);
    signal NpuActive	: std_logic;
    signal ThinkDoneIrq	: std_logic;

	-- Memory port from the NPU to the staging memory
	signal NpuSramA_out	: std_logic_vector(11 downto 0);
    signal NpuSramD_out	: std_logic_vector(31 downto 0);
    signal NpuSramCLK_out	: std_logic;
    signal NpuSramCEN_out	: std_logic;
    signal NpuSramGWEN_out	: std_logic;
    signal NpuSramWEN_out	: std_logic_vector(3 downto 0);

    -- Memory port that the bench drives through the NPU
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
    signal SramClkEn	: std_logic;

	-- Pass and fail counts
	shared variable sb : scoreboard;

begin
    -- === Devices under test and clocks ===
    -- NPU, with its memory outside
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

        MabMmrA		=> MabMmrA,
        MabMmrD		=> MabMmrD,
        MabMmrCLK	=> MabMmrCLK,
        MabMmrCEN	=> MabMmrCEN,
        MabMmrWEN	=> MabMmrWEN,
        MabMmrQ		=> MabMmrQ,

		SramQ_in	=> NpuSramQ,
		SramA_in 	=> MabSramA,
		SramD_in 	=> MabSramD,
		SramCLK_in 	=> MabSramCLK,
		SramCEN_in 	=> MabSramCEN,
		SramGWEN_in => MabSramGWEN,
		SramWEN_in 	=> MabSramWEN,

        NpuSramA_out	=> NpuSramA_out,
        NpuSramD_out	=> NpuSramD_out,
        NpuSramCLK_out	=> NpuSramCLK_out,
        NpuSramCEN_out	=> NpuSramCEN_out,
        NpuSramGWEN_out	=> NpuSramGWEN_out,
        NpuSramWEN_out	=> NpuSramWEN_out,

        NpuActive    => NpuActive,
        ThinkDoneIrq => ThinkDoneIrq
    );

    -- Clock gate of the bench memory port
    SRAM_CLK_CG: entity work.ClkGate
    port map(
        ClkIn	=> Clk,
        En		=> SramClkEn,
        ClkOut	=> MabSramCLK
    );

    -- Staging memory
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

    -- The memory clock runs only while the bench selects the memory
    SramClkEn <= '1' when (MabSramCEN = MEM_ASSERT) else '0';
    MabSramQ  <= NpuSramQ;

	-- Free-running clock
	CLK_PROCESS: process
	begin
		Clk	<= '0';
		wait for CLK_DELAY;
		Clk	<= '1';
		wait for CLK_DELAY;
	end process CLK_PROCESS;
	MabMmrCLK	<= Clk;

	-- === Test sequence ===
	-- Runs all cases
	SIM_PROCESS: process
		variable rd			: std_logic_vector(31 downto 0);
		variable ln			: line;
		variable ival		: integer;

		-- True when a vector holds an undefined bit
		function has_x(v : std_logic_vector) return boolean is
		begin
			for i in v'range loop
				if (v(i) = 'X') or (v(i) = 'U') or (v(i) = 'Z') or
				   (v(i) = 'W') or (v(i) = '-') then
					return true;
				end if;
			end loop;
			return false;
		end function;

		-- Integer 0 or 1 to std_logic
		function to_sl(v : integer) return std_logic is
		begin
            if v = 0 then
                return '0';
            else
                return '1';
            end if;
		end function;

		-- Writes a register
		procedure mmr_write(
            addr : natural;
            data : std_logic_vector(31 downto 0)) is
		begin
			wait until falling_edge(MabMmrCLK);
			MabMmrA   <= std_logic_vector(to_unsigned(addr, 4));
			MabMmrD   <= data;
			MabMmrWEN <= (others => MEM_ASSERT);
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN <= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			MabMmrCEN <= MEM_DEASSERT;
			MabMmrWEN <= (others => MEM_DEASSERT);
		end procedure;

		-- Reads a register
		procedure mmr_read(
            addr   : natural;
            result : out std_logic_vector(31 downto 0)) is
		begin
			wait until falling_edge(MabMmrCLK);
			MabMmrA   <= std_logic_vector(to_unsigned(addr, 4));
			MabMmrCEN <= MEM_ASSERT;
			wait until falling_edge(MabMmrCLK);
			wait until falling_edge(MabMmrCLK);
			result := MabMmrQ;
			MabMmrCEN <= MEM_DEASSERT;
		end procedure;

		-- Opens a burst; select on the free clock first, as the gated clock stands still until then
		procedure sram_burst_start is
		begin
			wait until falling_edge(Clk);
			MabSramCEN <= MEM_ASSERT;
			wait until falling_edge(MabSramCLK);
		end procedure;

		-- Ends a burst
		procedure sram_burst_stop is
		begin
			MabSramWEN <= (others => MEM_DEASSERT);
			MabSramCEN <= MEM_DEASSERT;
		end procedure;

		-- Writes one word in an open burst
		procedure sram_write_word(
            addr : natural;
            data : std_logic_vector(31 downto 0)) is
		begin
			MabSramA <= std_logic_vector(to_unsigned(addr, 12));
			MabSramD <= data;
			wait until falling_edge(MabSramCLK);
			MabSramGWEN <= MEM_ASSERT;
			wait until falling_edge(MabSramCLK);
			MabSramGWEN <= MEM_DEASSERT;
		end procedure;

		-- Reads one word in an open burst
		procedure sram_read_word(
            addr   : natural;
            result : out std_logic_vector(31 downto 0)) is
		begin
			MabSramA <= std_logic_vector(to_unsigned(addr, 12));
			wait until falling_edge(MabSramCLK);
			wait until falling_edge(MabSramCLK);
			result := MabSramQ;
		end procedure;

		-- Programs the addresses and sizes of a case and starts it
		procedure think_start(
            m     : integer;
            k     : integer;
            n     : integer;
            ben   : integer;
            aen   : integer;
            actf  : integer;
            ivsar : integer;
            wvsar : integer;
            ovsar : integer) is
			variable cfg1 : std_logic_vector(31 downto 0);
			variable cr   : std_logic_vector(31 downto 0);
		begin
			mmr_write(MmrAddrNPUIVSAR, (31 downto 12 => '0') & std_logic_vector(to_unsigned(ivsar, 12)));
			mmr_write(MmrAddrNPUWVSAR, (31 downto 12 => '0') & std_logic_vector(to_unsigned(wvsar, 12)));
			mmr_write(MmrAddrNPUOVSAR, (31 downto 12 => '0') & std_logic_vector(to_unsigned(ovsar, 12)));

			cfg1 := std_logic_vector(to_unsigned(0, 24)) &
			        std_logic_vector(to_unsigned(m - 1, 8));
			mmr_write(MmrAddrNPUCFG1, cfg1);

			-- Activation, mode, bias and activation enables, start bit, and sizes minus one
			cr := std_logic_vector(to_unsigned(0, 6)) &
			      std_logic_vector(to_unsigned(actf, 3)) &
			      "011" &
			      '0' &
			      to_sl(ben) &
			      to_sl(aen) &
			      '1' &
			      std_logic_vector(to_unsigned(k - 1, 8)) &
			      std_logic_vector(to_unsigned(n - 1, 8));
			mmr_write(MmrAddrNPUCR, cr);
		end procedure;

		-- Polls the start bit until it clears, with a limit
		procedure think_poll(
            bound : natural;
            ok    : out boolean) is
			variable i : natural := 0;
		begin
			ok := false;
			MabMmrCEN <= MEM_ASSERT;
			MabMmrA   <= std_logic_vector(to_unsigned(MmrAddrNPUCR, 4));
			wait until falling_edge(MabMmrCLK);
			while i < bound loop
				if to_X01(MabMmrQ(16)) = '0' then
					ok := true;
					exit;
				end if;
				wait until falling_edge(MabMmrCLK);
				i := i + 1;
			end loop;
			MabMmrCEN <= MEM_DEASSERT;
		end procedure;

		-- Runs one case; options corrupt a value, check for undefined bits, or change the activation
		procedure run_gemm_case(
            case_name     : string;
            check_no_x    : boolean := false;
            corrupt_mid   : boolean := false;
            force_actf    : integer := -1;
            exp_file_name : string := "") is
			file cfg_f : text;
			file in_f  : text;
			file w_f   : text;
			file exp_f : text;
			file act_f : text;
			variable m_v      : integer;
			variable k_v      : integer;
			variable n_v      : integer;
			variable ben_v    : integer;
			variable aen_v    : integer;
			variable actf_v   : integer;
			variable actf_use : integer;
			variable ivsar_v  : integer;
			variable wvsar_v  : integer;
			variable ovsar_v  : integer;
			variable addr     : integer;
			variable exp_val  : integer;
			variable act_val  : integer;
			variable outc     : integer;
			variable mid_idx  : integer;
			variable poll_ok  : boolean;
			variable act_ln   : line;
		begin
			report "[NPU_GEMM_TB] === case: " & case_name & " ===" severity note;

			-- Read the case settings
			file_open(cfg_f, "npu_gemm_" & case_name & "_cfg.txt", read_mode);
            readline(cfg_f, ln);
            read(ln, m_v);
            readline(cfg_f, ln);
            read(ln, k_v);
            readline(cfg_f, ln);
            read(ln, n_v);
            readline(cfg_f, ln);
            read(ln, ben_v);
            readline(cfg_f, ln);
            read(ln, aen_v);
            readline(cfg_f, ln);
            read(ln, actf_v);
            readline(cfg_f, ln);
            read(ln, ivsar_v);
            readline(cfg_f, ln);
            read(ln, wvsar_v);
            readline(cfg_f, ln);
            read(ln, ovsar_v);
			file_close(cfg_f);

			-- Activation function, and the index of the value that can be corrupted
			if force_actf >= 0 then
				actf_use := force_actf;
			else
				actf_use := actf_v;
			end if;

			mid_idx := (m_v * n_v) / 2;

			report "  M=" & integer'image(m_v) & " K=" & integer'image(k_v) &
			       " N=" & integer'image(n_v) & " BEN=" & integer'image(ben_v) &
			       " AEN=" & integer'image(aen_v) & " ACTF=" & integer'image(actf_use) &
			       " IVSAR=" & integer'image(ivsar_v) & " WVSAR=" & integer'image(wvsar_v) &
			       " OVSAR=" & integer'image(ovsar_v) severity note;

			-- Load the inputs by rows and the weights by columns in one burst
			sram_burst_start;
			MabSramWEN <= (others => MEM_ASSERT);

			file_open(in_f, "npu_gemm_" & case_name & "_in.txt", read_mode);
			addr := ivsar_v;
			while not endfile(in_f) loop
				readline(in_f, ln);
				read(ln, ival);
				sram_write_word(addr, std_logic_vector(to_signed(ival, 32)));
				addr := addr + 1;
			end loop;
			file_close(in_f);

			file_open(w_f, "npu_gemm_" & case_name & "_w.txt", read_mode);
			addr := wvsar_v;
			while not endfile(w_f) loop
				readline(w_f, ln);
				read(ln, ival);
				sram_write_word(addr, std_logic_vector(to_signed(ival, 32)));
				addr := addr + 1;
			end loop;
			file_close(w_f);
			sram_burst_stop;

			-- Run the case and wait for it to finish
			think_start(m_v, k_v, n_v, ben_v, aen_v, actf_use, ivsar_v, wvsar_v, ovsar_v);
			think_poll(THINK_POLL_MAX, poll_ok);
			sb.check_true(
                case_name & ": THINK completes within " & integer'image(THINK_POLL_MAX) & "-cycle bound",
                poll_ok);

			-- Compare the outputs by rows, and write the actual values to a file
			if exp_file_name'length > 0 then
				file_open(exp_f, exp_file_name, read_mode);
			else
				file_open(exp_f, "npu_gemm_" & case_name & "_exp.txt", read_mode);
			end if;
			file_open(act_f, "npu_gemm_" & case_name & "_act.txt", write_mode);
			outc := 0;
			sram_burst_start;
			while not endfile(exp_f) loop
				readline(exp_f, ln);
				read(ln, exp_val);
				if corrupt_mid and (outc = mid_idx) then
					report "  NEGCTRL=1: deliberately corrupting expected output " &
					       integer'image(outc) & " (" & integer'image(exp_val) &
					       " -> " & integer'image(exp_val + 1) &
					       ") -- the comparison below MUST fail." severity warning;
					exp_val := exp_val + 1;
				end if;
				sram_read_word(ovsar_v + outc, rd);
				act_val := to_integer(signed(rd));
				write(act_ln, act_val);
				writeline(act_f, act_ln);
				if check_no_x then
					sb.check_true(
                        case_name & ": output " & integer'image(outc) & " fully defined (no X/U/Z/W/-)",
                        not has_x(rd));
				end if;
				sb.check_true(case_name & ": output " & integer'image(outc) &
				              " match (exp=" & integer'image(exp_val) &
				              ", act=" & integer'image(act_val) & ")",
				              act_val = exp_val);
				outc := outc + 1;
			end loop;
			sram_burst_stop;
			file_close(exp_f);
			file_close(act_f);
			report "  compared " & integer'image(outc) & " output(s)." severity note;
		end procedure;

	begin
		-- === Tests ===
		-- Reset
		report "[NPU_GEMM_TB] Starting NPU GEMM testbench (NEGCTRL=" &
		       integer'image(NEGCTRL) & ")..." severity note;
		ResetN <= '0';
		wait for 1 us;
		wait until falling_edge(Clk);
		ResetN <= '1';
		MabSramPGEN <= '0';
		wait for 1 us;
		report "[NPU_GEMM_TB] Reset complete." severity note;

		-- Must stay first: it proves defined outputs from a cold start
		run_gemm_case("base", check_no_x => true);

		-- Register readback; offsets without storage read 0
		report "[NPU_GEMM_TB] === NPUCFG1/reserved-offset readback ===" severity note;
		mmr_write(MmrAddrNPUCFG1, std_logic_vector(to_signed(-12345, 32)));
		mmr_read(MmrAddrNPUCFG1, rd);
		sb.check_slv(
            "NPUCFG1 readback exact (full 32-bit write/read)",
            rd,
            std_logic_vector(to_signed(-12345, 32)));

		mmr_write(MmrAddrNPUCFG3, x"FFFFFFFF");
		mmr_read(MmrAddrNPUCFG3, rd);
		sb.check_slv("offset 7 (NPUCFG3, no storage) reads 0", rd, x"00000000");

		mmr_write(8, x"FFFFFFFF");
		mmr_read(8, rd);
		sb.check_slv("offset 8 (reserved) reads 0", rd, x"00000000");

		-- Other cases; the negative control corrupts a value in the middle of one
		run_gemm_case("asym", corrupt_mid => (NEGCTRL = 1));
		run_gemm_case("sat");
		run_gemm_case("degen_m1");
		run_gemm_case("degen_n1");
		run_gemm_case("degen_k1");
		run_gemm_case("degen_111");
		run_gemm_case("maxfit");

		-- The same data with the sigmoid and then with the rectifier
		run_gemm_case("aen");
		run_gemm_case("aen", force_actf => 1, exp_file_name => "npu_gemm_aen_relu_exp.txt");

		-- Verdict
		wait for 1 us;
		report "[NPU_GEMM_TB] All groups complete (" & integer'image(sb.errors) &
		       " check(s) failed)." severity note;

		-- Clean run: no failure allowed
		if NEGCTRL = 0 then
			if sb.errors = 0 then
				report LF & LF &
					"    ##################################################" & LF &
					"    ##                                              ##" & LF &
					"    ##   NPU GEMM TB:  ALL CHECKS PASSED             ##" & LF &
					"    ##                                              ##" & LF &
					"    ##################################################" & LF
					severity note;
			else
				report LF & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
					"    !!                                              !!" & LF &
					"    !!   NPU GEMM TB FAIL: " & integer'image(sb.errors) &
					       " CHECK(S) FAILED" & LF &
					"    !!                                              !!" & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
					severity warning;
			end if;
		else
			-- Negative control: exactly one failure
			if sb.errors = 1 then
				report LF & LF &
					"    ##################################################" & LF &
					"    ##                                              ##" & LF &
					"    ##   NPU GEMM TB NEGCTRL-PASS (exactly 1 expected fail)" & LF &
					"    ##                                              ##" & LF &
					"    ##################################################" & LF
					severity note;
			else
				report LF & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
					"    !!                                              !!" & LF &
					"    !!   NPU GEMM TB NEGCTRL-FAIL: expected EXACTLY 1 failure, got " &
					       integer'image(sb.errors) & LF &
					"    !!                                              !!" & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
					severity warning;
			end if;
		end if;

		stop;
		wait;
	end process SIM_PROCESS;
end testbench;
