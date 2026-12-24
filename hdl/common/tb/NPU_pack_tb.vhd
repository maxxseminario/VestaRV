-- VestaRV: NPU packed-operand testbench
-- Runs each case with unpacked and with packed operands and compares the outputs bit by bit
-- Test data is exact in both formats; with NEGCTRL=1 exactly one check must fail

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.standard.all;
use std.textio.all;
use std.env.all;
library work;
use work.periph_tb_pkg.all;

entity NPU_pack_tb is
	generic (
		NEGCTRL : integer := 0
	);
end NPU_pack_tb;

architecture testbench of NPU_pack_tb is
	-- === Constants ===
	-- Clock rate that the gate netlist also meets
	constant CLK_FREQ   : integer 	:= 25e6;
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
	constant MmrAddrNPUCFG1		: natural	:= 5;
	constant MmrAddrNPUCFG2		: natural	:= 6;

	-- Fixed point formats of the chip NPU
	constant X_M_BITS					: integer := 0;
	constant W_M_BITS					: integer := 7;
	constant Y_M_BITS					: integer := 7;
	constant N_BITS						: integer := 24;
	constant RHO						: integer := 2;

	-- Scale from a packed value to the datapath format
	constant XPK_SCALE					: integer := 2**(N_BITS - 15);
	constant WPK_SCALE					: integer := 2**(N_BITS - 12);

	-- Staging RAM layout: unpacked and packed copies, then both output vectors
	constant IX_U		: natural := 0;
	constant IX_P		: natural := 256;
	constant IW_U		: natural := 512;
	constant IW_P		: natural := 1536;
	constant OY_REF		: natural := 2048;
	constant OY_DUT		: natural := 2304;

	-- Limit on waiting for a run to finish
	constant THINK_POLL_MAX				: natural := 200000;

	-- === Signal declarations ===
	-- NPU registers and status
	signal Clk			: std_logic;
	signal ResetN		: std_logic;
	signal MabMmrA		: std_logic_vector(3 downto 0)
							:= (others => '0');
	signal MabMmrD		: std_logic_vector(31 downto 0)
							:= (others => '0');
	signal MabMmrCLK	: std_logic;
	signal MabMmrCEN	: std_logic := MEM_DEASSERT;
	signal MabMmrWEN	: std_logic_vector(3 downto 0)
							:= (others => MEM_DEASSERT);
	signal MabMmrQ		: std_logic_vector(31 downto 0);
	signal NpuSramQ		: std_logic_vector(31 downto 0);
	signal NpuActive	: std_logic;
	signal ThinkDoneIrq	: std_logic;

	-- SRAM port of the NPU
	signal NpuSramA_out	: std_logic_vector(11 downto 0);
	signal NpuSramD_out	: std_logic_vector(31 downto 0);
	signal NpuSramCLK_out	: std_logic;
	signal NpuSramCEN_out	: std_logic;
	signal NpuSramGWEN_out	: std_logic;
	signal NpuSramWEN_out	: std_logic_vector(3 downto 0);

	-- SRAM port driven by this bench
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
	-- === Device under test ===

	-- NPU under test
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

	-- Gated SRAM clock
	SRAM_CLK_CG: entity work.ClkGate
	port map(
		ClkIn	=> Clk,
		En		=> SramClkEn,
		ClkOut	=> MabSramCLK
	);

	-- Staging RAM of the NPU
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

	-- SRAM clock runs only while the bench selects the RAM
	SramClkEn <= '1' when (MabSramCEN = MEM_ASSERT) else '0';
	MabSramQ  <= NpuSramQ;

	-- Main clock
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
		type int_array is array (natural range <>) of integer;

		variable rd			: std_logic_vector(31 downto 0);

		-- Test operands as signed integers
		variable xs			: int_array(0 to 63);
		variable ws			: int_array(0 to 63);
		variable lfsr		: std_logic_vector(31 downto 0) := x"ACE1BEEF";

		-- Signed decimal image, needed because outputs can be negative
		function simg(v : std_logic_vector) return string is
		begin
			for i in v'range loop
				if (v(i) /= '0') and (v(i) /= '1') then
					return "X";
				end if;
			end loop;
			return integer'image(to_integer(signed(v)));
		end function;

		-- Integer flag to a bit
		function to_sl(v : integer) return std_logic is
		begin
            if v = 0 then
                return '0';
            else
                return '1';
            end if;
		end function;

		-- Advance the random generator
		-- Not a multiply, which would overflow INTEGER
		procedure step_lfsr(variable r : inout std_logic_vector(31 downto 0)) is
			variable fb : std_logic;
		begin
			for i in 1 to 16 loop
				fb := r(31) xor r(21) xor r(1) xor r(0);
				r  := r(30 downto 0) & fb;
			end loop;
		end procedure;

		-- Random operand, never near zero so that every weight affects its output
		procedure rand_operand(
            variable r : inout std_logic_vector(31 downto 0);
            result     : out   integer) is
			variable m : integer;
		begin
			step_lfsr(r);
			m := to_integer(unsigned(r(13 downto 0)));
			if m < 2048 then
				m := m + 2048;
			end if;
			if r(20) = '1' then
				m := -m;
			end if;
			result := m;
		end procedure;

		-- Write one register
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

		-- Read one register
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

		-- Open an SRAM burst
		-- The SRAM clock runs only while the chip enable is low, so wait on the main clock first
		procedure sram_burst_start is
		begin
			wait until falling_edge(Clk);
			MabSramCEN <= MEM_ASSERT;
			wait until falling_edge(MabSramCLK);
		end procedure;

		-- Close an SRAM burst
		procedure sram_burst_stop is
		begin
			MabSramWEN <= (others => MEM_DEASSERT);
			MabSramCEN <= MEM_DEASSERT;
		end procedure;

		-- Write one word in an open burst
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

		-- Read one word in an open burst
		procedure sram_read_word(
            addr   : natural;
            result : out std_logic_vector(31 downto 0)) is
		begin
			MabSramA <= std_logic_vector(to_unsigned(addr, 12));
			wait until falling_edge(MabSramCLK);
			wait until falling_edge(MabSramCLK);
			result := MabSramQ;
		end procedure;

		-- Build a control register word, highest field first
		function cr_word(
            mode  : integer;
            ben   : integer;
            aen   : integer;
            actf  : integer;
            think : integer;
            wpk   : integer;
            xpk   : integer;
            ni_m1 : integer;
            nn_m1 : integer)
			return std_logic_vector is
		begin
			return "0000" &
			       -- Input and weight packing
			       to_sl(xpk) &
			       to_sl(wpk) &
			       -- Activation function and mode
			       std_logic_vector(to_unsigned(actf, 3)) &
			       std_logic_vector(to_unsigned(mode, 3)) &
			       -- Interrupt enable, bias, activation and start
			       '0' &
			       to_sl(ben) &
			       to_sl(aen) &
			       to_sl(think) &
			       -- Input and neuron counts
			       std_logic_vector(to_unsigned(ni_m1, 8)) &
			       std_logic_vector(to_unsigned(nn_m1, 8));
		end function;

		-- Wait for the start bit to clear, with a limit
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

		-- Program one run, start it and wait for the end
		procedure run_think(
            tag   : string;
            mode  : integer;
            ben   : integer;
            aen   : integer;
            actf  : integer;
            wpk   : integer;
            xpk   : integer;
            ni_m1 : integer;
            nn_m1 : integer;
            cfg1  : std_logic_vector(31 downto 0);
            cfg2  : std_logic_vector(31 downto 0);
            ivsar : natural;
            wvsar : natural;
            ovsar : natural) is
			variable poll_ok : boolean;
		begin
			mmr_write(MmrAddrNPUIVSAR, (31 downto 12 => '0') & std_logic_vector(to_unsigned(ivsar, 12)));
			mmr_write(MmrAddrNPUWVSAR, (31 downto 12 => '0') & std_logic_vector(to_unsigned(wvsar, 12)));
			mmr_write(MmrAddrNPUOVSAR, (31 downto 12 => '0') & std_logic_vector(to_unsigned(ovsar, 12)));
			mmr_write(MmrAddrNPUCFG1, cfg1);
			mmr_write(MmrAddrNPUCFG2, cfg2);
			mmr_write(MmrAddrNPUCR, cr_word(mode, ben, aen, actf, 1, wpk, xpk, ni_m1, nn_m1));
			think_poll(THINK_POLL_MAX, poll_ok);
			sb.check_true(
                tag & ": THINK completes within " & integer'image(THINK_POLL_MAX) & "-cycle bound",
                poll_ok);
		end procedure;

		-- Store inputs and weights in both layouts
		-- A corrupt_w of 0 or more changes that weight in the packed copy only
		procedure stage_operands(
            nx        : natural;
            nw        : natural;
            corrupt_w : integer) is
			variable lo : std_logic_vector(15 downto 0);
			variable hi : std_logic_vector(15 downto 0);
			variable h  : std_logic_vector(15 downto 0);
		begin
			sram_burst_start;
			MabSramWEN <= (others => MEM_ASSERT);

			-- Inputs, unpacked then packed
			for i in 0 to nx - 1 loop
				sram_write_word(IX_U + i, std_logic_vector(to_signed(xs(i) * XPK_SCALE, 32)));
			end loop;
			for i in 0 to ((nx + 1) / 2) - 1 loop
				lo := std_logic_vector(to_signed(xs(2*i), 16));
				if (2*i + 1) < nx then
					hi := std_logic_vector(to_signed(xs(2*i + 1), 16));
				else
					hi := (others => '0');
				end if;
				sram_write_word(IX_P + i, hi & lo);
			end loop;

			-- Weights, unpacked then packed
			for j in 0 to nw - 1 loop
				sram_write_word(IW_U + j, std_logic_vector(to_signed(ws(j) * WPK_SCALE, 32)));
			end loop;
			for j in 0 to ((nw + 1) / 2) - 1 loop
				lo := std_logic_vector(to_signed(ws(2*j), 16));
				if (2*j + 1) < nw then
					hi := std_logic_vector(to_signed(ws(2*j + 1), 16));
				else
					hi := (others => '0');
				end if;

				-- Negative control
				if corrupt_w >= 0 then
					if corrupt_w = 2*j then
                        h := lo;
                        h(12) := not h(12);
                        lo := h;
					elsif corrupt_w = (2*j + 1) then
                        h := hi;
                        h(12) := not h(12);
                        hi := h;
					end if;
				end if;
				sram_write_word(IW_P + j, hi & lo);
			end loop;
			sram_burst_stop;
		end procedure;

		-- Run one case both ways and compare
		-- The reference must not be all zero, so an idle NPU cannot pass
		procedure run_case(
            case_name : string;
            mode      : integer;
            ben       : integer;
            aen       : integer;
            actf      : integer;
            ni_m1     : integer;
            nn_m1     : integer;
            cfg1      : std_logic_vector(31 downto 0);
            cfg2      : std_logic_vector(31 downto 0);
            nx        : natural;
            nw        : natural;
            nout      : natural;
            use_wpk   : integer;
            use_xpk   : integer;
            corrupt_w : integer := -1) is
			variable ref_w       : std_logic_vector(31 downto 0);
			variable dut_w       : std_logic_vector(31 downto 0);
			variable any_nonzero : boolean := false;
			variable iv          : natural;
			variable wv          : natural;
		begin
			report "[NPU_PACK_TB] === case: " & case_name &
			       "  (WPK=" & integer'image(use_wpk) &
			       " XPK=" & integer'image(use_xpk) & ") ===" severity note;

			stage_operands(nx, nw, corrupt_w);

			-- Reference run with unpacked operands
			run_think(
                case_name & "/ref",
                mode,
                ben,
                aen,
                actf,
                0,
                0,
                ni_m1,
                nn_m1,
                cfg1,
                cfg2,
                IX_U,
                IW_U,
                OY_REF);

			-- Same run with packed operands
            if use_xpk = 1 then
                iv := IX_P;
            else
                iv := IX_U;
            end if;
            if use_wpk = 1 then
                wv := IW_P;
            else
                wv := IW_U;
            end if;
			run_think(
                case_name & "/pack",
                mode,
                ben,
                aen,
                actf,
                use_wpk,
                use_xpk,
                ni_m1,
                nn_m1,
                cfg1,
                cfg2,
                iv,
                wv,
                OY_DUT);

			-- Compare the two runs word by word
			sram_burst_start;
			for i in 0 to nout - 1 loop
				sram_read_word(OY_REF + i, ref_w);
				sram_read_word(OY_DUT + i, dut_w);
				if ref_w /= x"00000000" then
					any_nonzero := true;
				end if;
				sb.check_true(case_name & ": output " & integer'image(i) &
				              " packed == unpacked (ref=" & simg(ref_w) &
				              ", pack=" & simg(dut_w) & ")",
				              dut_w = ref_w);
			end loop;
			sram_burst_stop;
			sb.check_true(case_name & ": reference output vector is not identically zero",
			              any_nonzero);
		end procedure;

		variable cfg1_v      : std_logic_vector(31 downto 0);
		variable cfg2_v      : std_logic_vector(31 downto 0);
		variable ref_w       : std_logic_vector(31 downto 0);
		variable dut_w       : std_logic_vector(31 downto 0);
		variable corrupt_idx : integer := -1;
	begin
		-- Reset the NPU
		report "[NPU_PACK_TB] Starting NPU packed-operand testbench (NEGCTRL=" &
		       integer'image(NEGCTRL) & ")..." severity note;
		ResetN <= '0';
		wait for 1 us;
		wait until falling_edge(Clk);
		ResetN <= '1';
		MabSramPGEN <= '0';
		wait for 1 us;
		report "[NPU_PACK_TB] Reset complete." severity note;

		-- The negative control changes one weight, which belongs to one neuron only
		if NEGCTRL = 1 then
			corrupt_idx := 0;
		else
			corrupt_idx := -1;
		end if;

		-- One set of operands for all cases
		for i in xs'range loop
			rand_operand(lfsr, xs(i));
		end loop;
		for j in ws'range loop
			rand_operand(lfsr, ws(j));
		end loop;

		-- === Tests ===
		-- Packing bits read back and the start bit stays in place
		report "[NPU_PACK_TB] === NPUCR readback ===" severity note;
		mmr_write(MmrAddrNPUCR, cr_word(0, 0, 0, 0, 0, 1, 1, 16#5A#, 16#3C#));
		mmr_read(MmrAddrNPUCR, rd);
		sb.check_bit("NPUCR.NPUWPK (26) reads back set", to_X01(rd(26)), '1');
		sb.check_bit("NPUCR.NPUXPK (27) reads back set", to_X01(rd(27)), '1');
		sb.check_slv("NPUCR bits 31:28 still read 0", rd(31 downto 28), "0000");
		sb.check_bit("NPUCR.NPUTHINK (16) reads 0 with no THINK pending", to_X01(rd(16)), '0');
		sb.check_slv(
            "NPUCR.NPUNI/NPUNN survive the widened lane-3 write",
            rd(15 downto 0),
            x"5A3C");
		mmr_write(MmrAddrNPUCR, cr_word(0, 0, 0, 0, 0, 0, 0, 0, 0));
		mmr_read(MmrAddrNPUCR, rd);
		sb.check_slv("NPUCR pack bits clear again", rd(27 downto 26), "00");

		-- Fully connected, odd input count, so neurons cross packed words
		cfg1_v := (others => '0');
		cfg2_v := (others => '0');
		run_case("mlp_xpk", 0, 0, 0, 0, 6, 4, cfg1_v, cfg2_v, 7, 35, 5, 0, 1);
		run_case(
            "mlp_wpk",
            0,
            0,
            0,
            0,
            6,
            4,
            cfg1_v,
            cfg2_v,
            7,
            35,
            5,
            1,
            0,
            corrupt_w => corrupt_idx);
		run_case("mlp_both", 0, 0, 0, 0, 6, 4, cfg1_v, cfg2_v, 7, 35, 5, 1, 1);

		-- With bias, so that weight blocks start in either half of a word
		run_case("mlp_ben", 0, 1, 0, 0, 3, 2, cfg1_v, cfg2_v, 4, 15, 3, 1, 1);

		-- With the sigmoid activation
		run_case("mlp_aen_sig", 0, 0, 1, 0, 6, 4, cfg1_v, cfg2_v, 7, 35, 5, 1, 1);

		-- With the ReLU activation
		run_case("mlp_aen_relu", 0, 0, 1, 1, 6, 4, cfg1_v, cfg2_v, 7, 35, 5, 1, 1);

		-- Matrix multiply with an odd row length
		cfg1_v := std_logic_vector(to_unsigned(2, 32));
		cfg2_v := (others => '0');
		run_case("gemm_odd_k", 3, 0, 0, 0, 2, 1, cfg1_v, cfg2_v, 9, 6, 6, 1, 1);

		-- Convolution with bias, where each filter block has an odd length
		cfg1_v := std_logic_vector(to_unsigned(1, 8)) &
		          std_logic_vector(to_unsigned(8, 16)) &
		          x"1" &
		          x"1";
		cfg2_v := std_logic_vector(to_unsigned(6, 32));
		run_case("conv_c2", 1, 1, 0, 0, 2, 1, cfg1_v, cfg2_v, 16, 14, 12, 1, 1);

		-- The binary mode must ignore both packing bits
		report "[NPU_PACK_TB] === case: xnor_bits_inert ===" severity note;
		sram_burst_start;
		MabSramWEN <= (others => MEM_ASSERT);
		sram_write_word(IX_U + 0, x"A5A5F0F0");
		sram_write_word(IX_U + 1, x"000000C3");
		sram_write_word(IW_U + 0, x"A5A50F0F");
		sram_write_word(IW_U + 1, x"0000003C");
		sram_write_word(IW_U + 2, x"FFFFFFFF");
		sram_write_word(IW_U + 3, x"000000FF");
		sram_write_word(IW_U + 4, x"00000000");
		sram_write_word(IW_U + 5, x"00000000");
		sram_burst_stop;

		-- Zero threshold
		cfg1_v := (others => '0');
		cfg2_v := std_logic_vector(to_unsigned(40, 32));
		run_think(
            "xnor/bits-clear",
            2,
            0,
            0,
            0,
            0,
            0,
            1,
            2,
            cfg1_v,
            cfg2_v,
            IX_U,
            IW_U,
            OY_REF);
		run_think(
            "xnor/bits-set",
            2,
            0,
            0,
            0,
            1,
            1,
            1,
            2,
            cfg1_v,
            cfg2_v,
            IX_U,
            IW_U,
            OY_DUT);
		sram_burst_start;
		for i in 0 to 2 loop
			sram_read_word(OY_REF + i, ref_w);
			sram_read_word(OY_DUT + i, dut_w);
			sb.check_true(
                "xnor_bits_inert: output " & integer'image(i) &
                    " unaffected by NPUWPK/NPUXPK (clear=" & simg(ref_w) &
                    ", set=" & simg(dut_w) & ")",
                dut_w = ref_w);
			sb.check_true("xnor_bits_inert: output " & integer'image(i) &
			              " is a +-1.0 decision word",
			              (ref_w = x"01000000") or (ref_w = x"FF000000"));
		end loop;
		sram_burst_stop;

		-- === Verdict ===
		wait for 1 us;
		report "[NPU_PACK_TB] All groups complete (" & integer'image(sb.errors) &
		       " check(s) failed)." severity note;

		if NEGCTRL = 0 then
			if sb.errors = 0 then
				report LF & LF &
					"    ##################################################" & LF &
					"    ##                                              ##" & LF &
					"    ##   NPU PACK TB:  ALL CHECKS PASSED             ##" & LF &
					"    ##                                              ##" & LF &
					"    ##################################################" & LF
					severity note;
			else
				report LF & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
					"    !!   NPU PACK TB FAIL: " & integer'image(sb.errors) &
					       " CHECK(S) FAILED" & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
					severity warning;
			end if;
		else
			-- The changed weight must fail exactly one check
			if sb.errors = 1 then
				report LF & LF &
					"    ##################################################" & LF &
					"    ##   NPU PACK TB NEGCTRL-PASS (exactly 1 expected fail)" & LF &
					"    ##################################################" & LF
					severity note;
			else
				report LF & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
					"    !!   NPU PACK TB NEGCTRL-FAIL: expected EXACTLY 1 failure, got " &
					       integer'image(sb.errors) & LF &
					"    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
					severity warning;
			end if;
		end if;

		stop;
		wait;
	end process SIM_PROCESS;
end testbench;
