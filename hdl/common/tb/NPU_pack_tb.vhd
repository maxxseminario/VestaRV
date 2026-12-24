-- VestaRV: NPU packed-operand testbench
-- Runs each case with unpacked and with packed operands and compares the outputs bit by bit
-- Test data is exact in both formats; with NEGCTRL=1 exactly one check must fail

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.npu_bfm_pkg.all;

entity NPU_pack_tb is
    generic (
        -- 1 spoils one packed weight, so that exactly one check fails
        NEGCTRL : integer := 0
    );
end NPU_pack_tb;

architecture testbench of NPU_pack_tb is

    -- === Constants ===
    -- Clock period; a gate-level netlist is timed for this rate
    constant CLK_PERIOD : time := 40 ns;

    -- Scale from a packed value to the datapath format, which has 24 fraction bits
    constant XPK_SCALE : integer := 2**(24 - 15);
    constant WPK_SCALE : integer := 2**(24 - 12);

    -- Staging memory layout: unpacked and packed copies, then both output vectors
    constant IX_U   : natural := 0;
    constant IX_P   : natural := 256;
    constant IW_U   : natural := 512;
    constant IW_P   : natural := 1536;
    constant OY_REF : natural := 2048;
    constant OY_DUT : natural := 2304;

    -- Configuration registers of the modes that ignore them
    constant ZERO : std_logic_vector(31 downto 0) := (others => '0');

    -- Limit on waiting for a run to finish
    constant THINK_POLL_MAX : natural := 200000;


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
    time_limit("NPU PACK TB", 20 ms);

    -- === Test sequence ===
    -- Runs all cases
    stim_proc: process
        type int_array is array (natural range <>) of integer;
        type word_array is array (natural range <>) of std_logic_vector(31 downto 0);

        -- Test operands as signed integers, the same for all cases
        variable xs   : int_array(0 to 63);
        variable ws   : int_array(0 to 63);
        variable lfsr : std_logic_vector(31 downto 0) := x"ACE1BEEF";

        -- Signed decimal text, needed because outputs can be negative
        function simg(v : std_logic_vector) return string is
        begin
            if is_x(v) then
                return "X";
            end if;
            return integer'image(to_integer(signed(v)));
        end function;

        -- Random operand, never near zero so that every weight affects its output
        -- A shift register, because a multiply would overflow an integer
        procedure rand_operand(result : out integer) is
            variable m : integer;
        begin
            for i in 1 to 16 loop
                lfsr := lfsr(30 downto 0) & (lfsr(31) xor lfsr(21) xor lfsr(1) xor lfsr(0));
            end loop;
            m := to_integer(unsigned(lfsr(13 downto 0)));
            if m < 2048 then
                m := m + 2048;
            end if;
            if lfsr(20) = '1' then
                m := -m;
            end if;
            result := m;
        end procedure;

        -- Programs one run, starts it and waits for the end
        procedure run_think(
            tag   : string;
            cr    : std_logic_vector(31 downto 0);
            cfg1  : std_logic_vector(31 downto 0);
            cfg2  : std_logic_vector(31 downto 0);
            ivsar : natural;
            wvsar : natural;
            ovsar : natural) is
            variable done : boolean;
        begin
            mmr_write_vectors(Clk, mmr, ivsar, wvsar, ovsar);
            mmr_write(Clk, mmr, MmrAddrNPUCFG1, cfg1);
            mmr_write(Clk, mmr, MmrAddrNPUCFG2, cfg2);
            mmr_write(Clk, mmr, MmrAddrNPUCR, cr);
            think_poll(Clk, mmr, mmr_q, THINK_POLL_MAX, done);
            sb.check_true(
                tag & ": THINK completes within " & integer'image(THINK_POLL_MAX) & "-cycle bound",
                done);
        end procedure;

        -- Stores n operands twice in an open burst: one in each word, then two in each word
        -- A spoil of 0 or more changes that operand in the packed copy only
        procedure store_operands(
            values : int_array;
            n      : natural;
            scale  : integer;
            addr_u : natural;
            addr_p : natural;
            spoil  : integer := -1) is
            variable halves : std_logic_vector(31 downto 0);
        begin
            for i in 0 to n - 1 loop
                sram_write_word(sram_clk, sram, addr_u + i, std_logic_vector(to_signed(values(i) * scale, 32)));
            end loop;
            for i in 0 to (n + 1) / 2 - 1 loop
                halves := (others => '0');
                halves(15 downto 0) := std_logic_vector(to_signed(values(2 * i), 16));
                if 2 * i + 1 < n then
                    halves(31 downto 16) := std_logic_vector(to_signed(values(2 * i + 1), 16));
                end if;
                if spoil >= 0 and spoil / 2 = i then
                    halves(16 * (spoil mod 2) + 12) := not halves(16 * (spoil mod 2) + 12);
                end if;
                sram_write_word(sram_clk, sram, addr_p + i, halves);
            end loop;
        end procedure;

        -- Runs one case both ways and compares
        -- The reference must not be all zero, so an idle NPU cannot pass
        procedure run_case(
            case_name : string;
            ni_m1     : natural;
            nn_m1     : natural;
            nx        : natural;
            nw        : natural;
            nout      : natural;
            mode      : natural := NPU_MODE_MLP;
            ben       : natural := 0;
            aen       : natural := 0;
            actf      : natural := 0;
            cfg1      : std_logic_vector(31 downto 0) := ZERO;
            cfg2      : std_logic_vector(31 downto 0) := ZERO;
            wpk       : natural := 1;
            xpk       : natural := 1;
            spoil     : integer := -1) is
            variable ref_w   : std_logic_vector(31 downto 0);
            variable dut_w   : std_logic_vector(31 downto 0);
            variable nonzero : boolean := false;
            variable iv      : natural := IX_U;
            variable wv      : natural := IW_U;
        begin
            report "=== case: " & case_name & "  (WPK=" & integer'image(wpk) & " XPK=" & integer'image(xpk) & ") ===";

            sram_burst_start(Clk, sram_clk, sram);
            sram.wen <= "0000";
            store_operands(xs, nx, XPK_SCALE, IX_U, IX_P);
            store_operands(ws, nw, WPK_SCALE, IW_U, IW_P, spoil);
            sram_burst_stop(sram);

            -- Reference run with unpacked operands
            run_think(
                case_name & "/ref",
                npu_cr(ni_m1, nn_m1, 1, aen, ben, 0, mode, actf),
                cfg1,
                cfg2,
                IX_U,
                IW_U,
                OY_REF);

            -- Same run with packed operands
            if xpk = 1 then
                iv := IX_P;
            end if;
            if wpk = 1 then
                wv := IW_P;
            end if;
            run_think(
                case_name & "/pack",
                npu_cr(ni_m1, nn_m1, 1, aen, ben, 0, mode, actf, wpk, xpk),
                cfg1,
                cfg2,
                iv,
                wv,
                OY_DUT);

            -- Compare the two runs word by word
            sram_burst_start(Clk, sram_clk, sram);
            for i in 0 to nout - 1 loop
                sram_read_word(sram_clk, sram, sram_q, OY_REF + i, ref_w);
                sram_read_word(sram_clk, sram, sram_q, OY_DUT + i, dut_w);
                nonzero := nonzero or ref_w /= ZERO;
                sb.check_true(
                    case_name & ": output " & integer'image(i) & " packed == unpacked (ref=" & simg(ref_w) &
                        ", pack=" & simg(dut_w) & ")",
                    dut_w = ref_w);
            end loop;
            sram_burst_stop(sram);
            sb.check_true(case_name & ": reference output vector is not identically zero", nonzero);
        end procedure;

        -- Packing bits read back and the start bit stays in place
        procedure test_readback is
            variable rd : std_logic_vector(31 downto 0);
        begin
            report "=== NPUCR readback ===";
            mmr_write(Clk, mmr, MmrAddrNPUCR, npu_cr(16#5A#, 16#3C#, wpk => 1, xpk => 1));
            mmr_read(Clk, mmr, mmr_q, MmrAddrNPUCR, rd);
            sb.check_bit("NPUCR.NPUWPK (26) reads back set", to_X01(rd(26)), '1');
            sb.check_bit("NPUCR.NPUXPK (27) reads back set", to_X01(rd(27)), '1');
            sb.check_slv("NPUCR bits 31:28 still read 0", rd(31 downto 28), "0000");
            sb.check_bit("NPUCR.NPUTHINK (16) reads 0 with no THINK pending", to_X01(rd(16)), '0');
            sb.check_slv("NPUCR.NPUNI/NPUNN survive the widened lane-3 write", rd(15 downto 0), x"5A3C");
            mmr_write(Clk, mmr, MmrAddrNPUCR, npu_cr);
            mmr_read(Clk, mmr, mmr_q, MmrAddrNPUCR, rd);
            sb.check_slv("NPUCR pack bits clear again", rd(27 downto 26), "00");
        end procedure;

        -- Fully connected layer
        procedure test_mlp is
            variable spoil : integer := -1;
        begin
            -- The negative control changes one weight, which belongs to one neuron only
            if NEGCTRL = 1 then
                spoil := 0;
            end if;

            -- Odd input count, so neurons cross packed words
            run_case("mlp_xpk", 6, 4, 7, 35, 5, wpk => 0);
            run_case("mlp_wpk", 6, 4, 7, 35, 5, xpk => 0, spoil => spoil);
            run_case("mlp_both", 6, 4, 7, 35, 5);

            -- With bias, so that weight blocks start in either half of a word
            run_case("mlp_ben", 3, 2, 4, 15, 3, ben => 1);

            -- With the sigmoid, then with the rectifier
            run_case("mlp_aen_sig", 6, 4, 7, 35, 5, aen => 1);
            run_case("mlp_aen_relu", 6, 4, 7, 35, 5, aen => 1, actf => 1);
        end procedure;

        -- Matrix multiply with an odd row length
        procedure test_gemm is
        begin
            run_case("gemm_odd_k", 2, 1, 9, 6, 6, mode => NPU_MODE_GEMM, cfg1 => x"00000002");
        end procedure;

        -- Convolution with bias, where each filter block has an odd length
        procedure test_conv is
        begin
            run_case(
                "conv_c2",
                2,
                1,
                16,
                14,
                12,
                mode => NPU_MODE_CONV,
                ben  => 1,
                cfg1 => x"01000811",
                cfg2 => x"00000006");
        end procedure;

        -- The binary mode must ignore both packing bits
        -- The last neuron matches no input bit, so reading a wrong word changes its decision
        procedure test_xnor is
            constant INPUTS  : word_array := (x"A5A5F0F0", x"000000C3");
            constant WEIGHTS : word_array := (
                x"A5A50F0F",
                x"0000003C",
                x"FFFFFFFF",
                x"000000FF",
                x"00000000",
                x"00000000",
                x"5A5A0F0F",
                x"0000003C"
            );
            constant BITS  : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(40, 32));
            variable ref_w : std_logic_vector(31 downto 0);
            variable dut_w : std_logic_vector(31 downto 0);
        begin
            report "=== case: xnor_bits_inert ===";
            sram_burst_start(Clk, sram_clk, sram);
            sram.wen <= "0000";
            for i in INPUTS'range loop
                sram_write_word(sram_clk, sram, IX_U + i, INPUTS(i));
            end loop;
            for i in WEIGHTS'range loop
                sram_write_word(sram_clk, sram, IW_U + i, WEIGHTS(i));
            end loop;
            sram_burst_stop(sram);

            -- Zero threshold
            run_think(
                "xnor/bits-clear",
                npu_cr(1, 3, 1, mode => NPU_MODE_XNOR),
                ZERO,
                BITS,
                IX_U,
                IW_U,
                OY_REF);
            run_think(
                "xnor/bits-set",
                npu_cr(1, 3, 1, mode => NPU_MODE_XNOR, wpk => 1, xpk => 1),
                ZERO,
                BITS,
                IX_U,
                IW_U,
                OY_DUT);

            sram_burst_start(Clk, sram_clk, sram);
            for i in 0 to 3 loop
                sram_read_word(sram_clk, sram, sram_q, OY_REF + i, ref_w);
                sram_read_word(sram_clk, sram, sram_q, OY_DUT + i, dut_w);
                sb.check_true(
                    "xnor_bits_inert: output " & integer'image(i) & " unaffected by NPUWPK/NPUXPK (clear=" &
                        simg(ref_w) & ", set=" & simg(dut_w) & ")",
                    dut_w = ref_w);
                sb.check_true(
                    "xnor_bits_inert: output " & integer'image(i) & " is a +-1.0 decision word",
                    ref_w = x"01000000" or ref_w = x"FF000000");
            end loop;
            sram_burst_stop(sram);
        end procedure;

    begin
        for i in xs'range loop
            rand_operand(xs(i));
        end loop;
        for i in ws'range loop
            rand_operand(ws(i));
        end loop;
        npu_reset(Clk, ResetN);

        test_readback;
        test_mlp;
        test_gemm;
        test_conv;
        test_xnor;

        -- Verdict: no failure, or exactly one with the negative control
        wait for 1 us;
        sb.finish("NPU PACK TB", expected_errors => NEGCTRL);
        wait;
    end process;

end testbench;
