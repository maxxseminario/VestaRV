-- VestaRV: neural-network accelerator
-- Fixed-point MLP, CONV1D and GEMM on one MAC plus binary XNOR-popcount, chosen by NPUCR.MODE, with operands and
-- results in the staging RAM it borrows while THINK is set.
-- MabMmrCLK and Clk must be the same clock: the THINKDONE clear is decoded on Clk. MabMmrCEN and MabMmrWEN are
-- active-low.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.npu_regs_pkg.all;
use work.fixed_float_types.all;
use work.fixed_pkg.all;

entity NPU is
    generic (
        -- Fixed-point formats and sigmoid approximation setting
        X_M_BITS : integer := 0;
        W_M_BITS : integer := 3;
        Y_M_BITS : integer := 3;
        N_BITS   : integer := 15;
        RHO      : integer := 2
    );
    port (
        -- Clock and reset
        Clk             : in  std_logic;
        ResetN          : in  std_logic;

        -- Register bus
        MabMmrA         : in  std_logic_vector(3 downto 0);
        MabMmrD         : in  std_logic_vector(31 downto 0);
        MabMmrCLK       : in  std_logic;
        MabMmrCEN       : in  std_logic;
        MabMmrWEN       : in  std_logic_vector(3 downto 0);
        MabMmrQ         : out std_logic_vector(31 downto 0);

        -- Staging RAM port from the shared bus
        SramQ_in        : in  std_logic_vector(31 downto 0);
        SramA_in        : in  std_logic_vector(11 downto 0);
        SramD_in        : in  std_logic_vector(31 downto 0);
        SramCLK_in      : in  std_logic;
        SramCEN_in      : in  std_logic;
        SramGWEN_in     : in  std_logic;
        SramWEN_in      : in  std_logic_vector(3 downto 0);

        -- Staging RAM port after the NPU mux
        NpuSramA_out    : out std_logic_vector(11 downto 0);
        NpuSramD_out    : out std_logic_vector(31 downto 0);
        NpuSramCLK_out  : out std_logic;
        NpuSramCEN_out  : out std_logic;
        NpuSramGWEN_out : out std_logic;
        NpuSramWEN_out  : out std_logic_vector(3 downto 0);

        -- Busy level and done interrupt
        NpuActive       : out std_logic;
        ThinkDoneIrq    : out std_logic;

        -- Start request from the event fabric
        task_think      : in  std_logic := '0'
    );
end NPU;

architecture behavioral of NPU is
    -- === Constants ===
    -- Operating modes and tanh activation code
    constant MODE_CONV : std_logic_vector(2 downto 0) := "001";
    constant MODE_XNOR : std_logic_vector(2 downto 0) := "010";
    constant MODE_GEMM : std_logic_vector(2 downto 0) := "011";
    constant ACTF_TANH : std_logic_vector(2 downto 0) := "010";

    -- Sign bit of the accumulator word
    constant Y_HI : integer := Y_M_BITS + N_BITS;

    -- === Signal declarations ===
    -- Register file
    signal regs_q   : reg_arr_t;
    signal hw_rd_s  : reg_arr_t;
    signal hw_set_s : reg_arr_t;
    signal hw_clr_s : reg_arr_t;
    signal acc_s    : std_logic_vector(0 to NWORDS-1);

    -- Control register fields
    signal NPUMODE  : std_logic_vector(2 downto 0);
    signal NPUBEN   : std_logic;
    signal NPUAEN   : std_logic;
    signal NPUTHINK : std_logic;
    signal NPUWPK   : std_logic;
    signal NPUXPK   : std_logic;
    signal TDIE     : std_logic;
    signal NPUNI    : unsigned(7 downto 0);
    signal NPUNN    : unsigned(7 downto 0);

    -- Mode configuration and vector start addresses
    signal NPUCFG1  : std_logic_vector(31 downto 0);
    signal NPUCFG2  : std_logic_vector(15 downto 0);
    signal NPUIVSAR : unsigned(11 downto 0);
    signal NPUWVSAR : unsigned(11 downto 0);
    signal NPUOVSAR : unsigned(11 downto 0);

    -- Completion flag and interrupt
    signal THINKDONE     : std_logic;
    signal ThinkDoneIrqQ : std_logic;

    -- NPU side of the staging RAM port
    signal NpuSramA    : std_logic_vector(11 downto 0);
    signal NpuSramD    : std_logic_vector(31 downto 0);
    signal NpuSramCLK  : std_logic;
    signal NpuSramCEN  : std_logic;
    signal NpuSramGWEN : std_logic;
    signal NpuSramWEN  : std_logic_vector(3 downto 0);

    -- Clock gating and RAM ownership
    signal NpuClk    : std_logic;
    signal NpuClkEn  : std_logic;
    signal MacClk    : std_logic;
    signal MacClkEn  : std_logic;
    signal SramClkEn : std_logic;
    signal NpuMuxSel : std_logic;

    -- Main state machine
    type npu_state_type is (
        NPU_BEGIN,
        NPU_GET_INPUT,
        NPU_GET_WEIGHT,
        NPU_MAC,
        NPU_SET_OUTPUT,
        NPU_FINISH
    );
    signal NpuState : npu_state_type;

    -- MAC operands and results
    signal CurrX       : std_logic_vector(X_M_BITS + N_BITS downto 0);
    signal x_unpacked  : std_logic_vector(X_M_BITS + N_BITS downto 0);
    signal CurrW       : std_logic_vector(W_M_BITS + N_BITS downto 0);
    signal w_unpacked  : std_logic_vector(W_M_BITS + N_BITS downto 0);
    signal MacOut      : std_logic_vector(Y_HI downto 0);
    signal AccOutLtchd : std_logic_vector(Y_HI downto 0);

    -- Sequencing flags
    signal BiasDone   : std_logic;
    signal NpuDone    : std_logic;
    signal MemReady   : std_logic;
    signal AccResetN  : std_logic;
    signal NeuronDone : std_logic;

    -- Operand indexes, offsets and addresses
    signal CurrXIndex  : unsigned(7 downto 0);
    signal CurrYIndex  : unsigned(7 downto 0);
    signal CurrWOff    : unsigned(12 downto 0);
    signal filter_base : unsigned(12 downto 0);
    signal CurrXOff    : unsigned(11 downto 0);
    signal CurrXAddr   : unsigned(11 downto 0);
    signal CurrWAddr   : unsigned(11 downto 0);
    signal CurrYAddr   : unsigned(11 downto 0);

    -- Packed operand halves
    signal w_half : std_logic_vector(15 downto 0);
    signal x_half : std_logic_vector(15 downto 0);

    -- Settings latched at the start of a run
    signal mode_run  : std_logic_vector(2 downto 0);
    signal actf_run  : std_logic_vector(2 downto 0);
    signal wpack_run : std_logic;
    signal xpack_run : std_logic;
    signal S_run     : unsigned(3 downto 0);
    signal D_run     : unsigned(3 downto 0);

    -- CONV1D loop counters and offsets
    signal L_run      : unsigned(15 downto 0);
    signal Lout_run   : unsigned(15 downto 0);
    signal conv_j     : unsigned(15 downto 0);
    signal Cin_m1_run : unsigned(2 downto 0);
    signal conv_c     : unsigned(2 downto 0);
    signal kD         : unsigned(11 downto 0);
    signal cL         : unsigned(11 downto 0);
    signal jS         : unsigned(11 downto 0);
    signal conv_yptr  : unsigned(11 downto 0);

    -- GEMM loop counters and offsets
    signal M_m1_run  : unsigned(7 downto 0);
    signal gemm_m    : unsigned(7 downto 0);
    signal mK        : unsigned(11 downto 0);
    signal gemm_yptr : unsigned(11 downto 0);

    -- Binary XNOR-popcount datapath
    signal xnor_aw       : std_logic_vector(31 downto 0);
    signal xnor_ww       : std_logic_vector(31 downto 0);
    signal xnor_masked   : std_logic_vector(31 downto 0);
    signal last_mask_run : std_logic_vector(31 downto 0);
    signal thresh_run    : std_logic_vector(31 downto 0);
    signal xnor_outword  : std_logic_vector(31 downto 0);
    signal xnor_fireword : std_logic_vector(31 downto 0);
    signal K_run         : unsigned(12 downto 0);
    signal pop_acc       : unsigned(12 downto 0);
    signal xnor_pop6     : unsigned(5 downto 0);
    signal xnor_total    : unsigned(13 downto 0);
    signal xnor_value    : signed(31 downto 0);

    -- Activation function datapath
    signal Decision  : std_logic_vector(N_BITS downto 0);
    signal sig_in    : std_logic_vector(Y_HI downto 0);
    signal tanh_pre  : std_logic_vector(Y_HI downto 0);
    signal tanh_q    : signed(N_BITS + 2 downto 0);
    signal clamp_q   : signed(N_BITS downto 0);
    signal acc_word  : std_logic_vector(31 downto 0);
    signal relu_word : std_logic_vector(31 downto 0);
    signal act_out   : std_logic_vector(31 downto 0);

    -- === Functions ===
    -- Counts the set bits of a word
    function popcount32(v : std_logic_vector(31 downto 0)) return unsigned is
        variable a : unsigned(5 downto 0) := (others => '0');
    begin
        for i in v'range loop
            if v(i) = '1' then
                a := a + 1;
            end if;
        end loop;
        return a;
    end popcount32;

    -- Masks the unused bits of the last binary word
    function tail_mask(kmod : std_logic_vector(4 downto 0)) return std_logic_vector is
        variable m : std_logic_vector(31 downto 0);
        variable n : natural range 0 to 31;
    begin
        n := to_integer(unsigned(kmod));
        for i in m'range loop
            m(i) := bool2sl(n = 0 or i < n);
        end loop;
        return m;
    end tail_mask;

    -- Clamps a negative shift amount to zero
    function nonneg(x : integer) return natural is
    begin
        if x < 0 then
            return 0;
        end if;
        return x;
    end nonneg;

    -- packed operands, two per RAM word: Q0.15 inputs and Q3.12 weights
    constant XPK_N_BITS : integer := 15;
    constant WPK_M_BITS : integer := 3;
    constant WPK_N_BITS : integer := 12;
    constant X_PK_SHIFT : natural := nonneg(N_BITS - XPK_N_BITS);
    constant W_PK_SHIFT : natural := nonneg(N_BITS - WPK_N_BITS);
    constant X_PACK_EN  : std_logic := bool2sl(N_BITS >= XPK_N_BITS and X_M_BITS + N_BITS + 1 >= 16);
    constant W_PACK_EN  : std_logic := bool2sl(N_BITS >= WPK_N_BITS and W_M_BITS >= WPK_M_BITS
                                               and W_M_BITS + N_BITS + 1 >= 16);

begin

    -- === Staging RAM handover ===
    -- Gives the RAM port to the NPU during a run
    NpuSramA_out    <= SramA_in    when NpuMuxSel = '0' else NpuSramA;
    NpuSramD_out    <= SramD_in    when NpuMuxSel = '0' else NpuSramD;
    NpuSramCLK_out  <= SramCLK_in  when NpuMuxSel = '0' else NpuSramCLK;
    NpuSramCEN_out  <= SramCEN_in  when NpuMuxSel = '0' else NpuSramCEN;
    NpuSramGWEN_out <= SramGWEN_in when NpuMuxSel = '0' else NpuSramGWEN;
    NpuSramWEN_out  <= SramWEN_in  when NpuMuxSel = '0' else NpuSramWEN;

    -- Switches the RAM mux one clock after THINK
    NPU_MUXSEL_REG: process(Clk, ResetN)
    begin
        if ResetN = '0' then
            NpuMuxSel <= '0';
        elsif rising_edge(Clk) then
            NpuMuxSel <= NPUTHINK;
        end if;
    end process;

    NpuActive <= NPUTHINK or NpuMuxSel;

    -- === Clock gates ===
    -- State machine clock
    NPU_CLK_CG: entity work.ClkGate
        port map (
            ClkIn  => Clk,
            En     => NpuClkEn,
            ClkOut => NpuClk
        );

    -- MAC clock
    MAC_CLK_CG: entity work.ClkGate
        port map (
            ClkIn  => Clk,
            En     => MacClkEn,
            ClkOut => MacClk
        );

    -- Staging RAM clock
    SRAM_CLK_CG: entity work.ClkGate
        port map (
            ClkIn  => Clk,
            En     => SramClkEn,
            ClkOut => NpuSramCLK
        );

    -- === Arithmetic units ===
    -- Multiply-accumulate unit
    NPU_FPMAC: entity work.FPMac
        generic map (
            A_M_BITS   => X_M_BITS,
            B_M_BITS   => W_M_BITS,
            ACC_M_BITS => Y_M_BITS,
            N_BITS     => N_BITS
        )
        port map (
            Clk    => MacClk,
            ResetN => AccResetN,
            A      => CurrX,
            B      => CurrW,
            Y      => MacOut
        );

    -- Sigmoid approximation
    NPU_FPSIGMOID: entity work.FPSigmoid
        generic map (
            X_M_BITS  => Y_M_BITS,
            XY_N_BITS => N_BITS,
            RHO       => RHO
        )
        port map (
            X => sig_in,
            Y => Decision
        );

    -- === Completion flag ===
    -- Sets THINKDONE at the end of a run and clears it by software
    THINKDONE_SEQ: process(Clk, ResetN)
    begin
        if ResetN = '0' then
            THINKDONE     <= '0';
            ThinkDoneIrqQ <= '0';
        elsif rising_edge(Clk) then
            -- completion wins over a same-cycle software clear
            if NpuDone = '1' then
                THINKDONE <= '1';
            elsif acc_s(MmrAddrNPUSR) = '1' and MabMmrWEN(0) = '0' and MabMmrD(NPUTHINKDONE_LSB) = '1' then
                THINKDONE <= '0';
            end if;
            ThinkDoneIrqQ <= THINKDONE and TDIE;
        end if;
    end process THINKDONE_SEQ;
    ThinkDoneIrq <= ThinkDoneIrqQ;

    -- === Main state machine ===
    -- Fetches operands, accumulates and writes each result
    NPU_FSM_SEQ: process(NpuClk, ResetN)
    begin
        if ResetN = '0' then
            NpuState      <= NPU_BEGIN;
            MemReady      <= '0';
            NpuDone       <= '0';
            BiasDone      <= '0';
            AccResetN     <= '0';
            CurrWOff      <= (others => '0');
            CurrXIndex    <= (others => '0');
            CurrYIndex    <= (others => '0');
            mode_run      <= (others => '0');
            actf_run      <= (others => '0');
            wpack_run     <= '0';
            xpack_run     <= '0';
            S_run         <= (others => '0');
            D_run         <= (others => '0');
            L_run         <= (others => '0');
            Cin_m1_run    <= (others => '0');
            Lout_run      <= (others => '0');
            conv_c        <= (others => '0');
            conv_j        <= (others => '0');
            kD            <= (others => '0');
            cL            <= (others => '0');
            jS            <= (others => '0');
            conv_yptr     <= (others => '0');
            filter_base   <= (others => '0');
            xnor_aw       <= (others => '0');
            xnor_ww       <= (others => '0');
            thresh_run    <= (others => '0');
            K_run         <= (others => '0');
            last_mask_run <= (others => '0');
            pop_acc       <= (others => '0');
            xnor_outword  <= (others => '0');
            M_m1_run      <= (others => '0');
            gemm_m        <= (others => '0');
            mK            <= (others => '0');
            gemm_yptr     <= (others => '0');
        elsif rising_edge(NpuClk) then
            case NpuState is
                -- Latch the settings and clear the counters
                when NPU_BEGIN =>
                    MemReady      <= '0';
                    NpuDone       <= '0';
                    BiasDone      <= '0';
                    AccResetN     <= '0';
                    CurrXIndex    <= (others => '0');
                    CurrYIndex    <= (others => '0');
                    CurrWOff      <= (others => '0');
                    mode_run      <= NPUMODE;
                    actf_run      <= regs_q(MmrAddrNPUCR)(NPUACTF_MSB downto NPUACTF_LSB);
                    wpack_run     <= NPUWPK and W_PACK_EN;
                    xpack_run     <= NPUXPK and X_PACK_EN;
                    if NPUMODE = MODE_XNOR then
                        wpack_run <= '0';
                        xpack_run <= '0';
                    end if;
                    S_run         <= unsigned(NPUCFG1(3 downto 0));
                    D_run         <= unsigned(NPUCFG1(7 downto 4));
                    L_run         <= unsigned(NPUCFG1(23 downto 8));
                    Cin_m1_run    <= unsigned(NPUCFG1(26 downto 24));
                    Lout_run      <= unsigned(NPUCFG2);
                    conv_c        <= (others => '0');
                    conv_j        <= (others => '0');
                    kD            <= (others => '0');
                    cL            <= (others => '0');
                    jS            <= (others => '0');
                    conv_yptr     <= NPUOVSAR;
                    filter_base   <= (others => '0');
                    thresh_run    <= NPUCFG1;
                    K_run         <= unsigned(NPUCFG2(12 downto 0));
                    last_mask_run <= tail_mask(NPUCFG2(4 downto 0));
                    pop_acc       <= (others => '0');
                    M_m1_run      <= unsigned(NPUCFG1(7 downto 0));
                    gemm_m        <= (others => '0');
                    mK            <= (others => '0');
                    gemm_yptr     <= NPUOVSAR;
                    if NPUMODE = MODE_CONV and unsigned(NPUCFG2) = 0 then
                        NpuState <= NPU_FINISH;
                    else
                        NpuState <= NPU_GET_WEIGHT;
                    end if;

                -- Read a weight, or the bias when enabled
                when NPU_GET_WEIGHT =>
                    MemReady <= not MemReady;
                    if MemReady = '1' then
                        AccResetN <= '1';
                        xnor_ww   <= SramQ_in;
                        if wpack_run = '1' then
                            CurrW <= w_unpacked;
                        else
                            CurrW <= SramQ_in(W_M_BITS + N_BITS downto 0);
                        end if;
                        if NPUBEN = '1' and BiasDone = '0' then
                            CurrX    <= to_slv(to_sfixed(1, X_M_BITS, -N_BITS));
                            NpuState <= NPU_MAC;
                        else
                            NpuState <= NPU_GET_INPUT;
                        end if;
                    end if;

                -- Read an input
                when NPU_GET_INPUT =>
                    MemReady <= not MemReady;
                    if MemReady = '1' then
                        xnor_aw  <= SramQ_in;
                        NpuState <= NPU_MAC;
                        if xpack_run = '1' then
                            CurrX <= x_unpacked;
                        else
                            CurrX <= SramQ_in(X_M_BITS + N_BITS downto 0);
                        end if;
                    end if;

                -- Accumulate and move to the next operand
                when NPU_MAC =>
                    MemReady <= NeuronDone;
                    if NeuronDone = '1' then
                        AccOutLtchd <= MacOut;
                        NpuState    <= NPU_SET_OUTPUT;
                    else
                        NpuState <= NPU_GET_WEIGHT;
                    end if;
                    if mode_run = MODE_XNOR then
                        pop_acc <= pop_acc + xnor_pop6;
                        if NeuronDone = '1' then
                            xnor_outword <= xnor_fireword;
                        end if;
                    end if;
                    if NPUBEN = '1' and BiasDone = '0' then
                        BiasDone <= '1';
                    else
                        CurrXIndex <= CurrXIndex + 1;
                        if mode_run = MODE_CONV then
                            kD <= kD + D_run;
                            if CurrXIndex = NPUNI then
                                CurrXIndex <= (others => '0');
                                kD         <= (others => '0');
                                if conv_c /= Cin_m1_run then
                                    conv_c <= conv_c + 1;
                                    cL     <= cL + L_run(11 downto 0);
                                end if;
                            end if;
                        end if;
                    end if;
                    CurrWOff <= CurrWOff + 1;

                -- Write the result and move to the next neuron
                when NPU_SET_OUTPUT =>
                    NpuState   <= NPU_GET_WEIGHT;
                    CurrYIndex <= CurrYIndex + 1;
                    if mode_run = MODE_CONV then
                        conv_yptr <= conv_yptr + 1;
                        conv_c    <= (others => '0');
                        cL        <= (others => '0');
                        if conv_j /= Lout_run - 1 then
                            conv_j     <= conv_j + 1;
                            jS         <= jS + S_run;
                            CurrWOff   <= filter_base;
                            CurrYIndex <= CurrYIndex;
                        else
                            conv_j      <= (others => '0');
                            jS          <= (others => '0');
                            filter_base <= CurrWOff;
                            if CurrYIndex = NPUNN then
                                NpuState <= NPU_FINISH;
                            end if;
                        end if;
                    elsif mode_run = MODE_GEMM then
                        gemm_yptr <= gemm_yptr + 1;
                        if CurrYIndex = NPUNN then
                            CurrYIndex <= (others => '0');
                            if gemm_m = M_m1_run then
                                NpuState <= NPU_FINISH;
                            else
                                gemm_m   <= gemm_m + 1;
                                mK       <= mK + NPUNI + 1;
                                CurrWOff <= (others => '0');
                            end if;
                        end if;
                    elsif CurrYIndex = NPUNN then
                        NpuState <= NPU_FINISH;
                    end if;
                    BiasDone   <= '0';
                    CurrXIndex <= (others => '0');
                    pop_acc    <= (others => '0');
                    AccResetN  <= '0';
                    MemReady   <= '0';

                -- Report completion
                when NPU_FINISH =>
                    NpuDone <= not NpuDone;
                    if NpuDone = '1' then
                        NpuState <= NPU_BEGIN;
                    end if;
            end case;
        end if;
    end process NPU_FSM_SEQ;

    -- the RAM enable moves on the falling edge so that its gated clock has a clean setup
    NPU_RAM_SEQ: process(NpuClk, ResetN)
    begin
        if ResetN = '0' then
            NpuSramCEN <= '1';
        elsif falling_edge(NpuClk) then
            case NpuState is
                when NPU_GET_WEIGHT | NPU_GET_INPUT => NpuSramCEN <= MemReady;
                when NPU_SET_OUTPUT                 => NpuSramCEN <= not MemReady;
                when others                         => NpuSramCEN <= '1';
            end case;
        end if;
    end process NPU_RAM_SEQ;

    -- === RAM and clock control ===
    -- Clock gate enables
    NpuClkEn    <= NPUTHINK or NpuDone;
    MacClkEn    <= '1' when NpuState = NPU_MAC and mode_run /= MODE_XNOR else '0';
    SramClkEn   <= '1' when NpuSramCEN = '0' else '0';

    -- RAM write controls and address select
    NpuSramGWEN <= '0' when NpuState = NPU_SET_OUTPUT else '1';
    NpuSramWEN  <= (others => '0') when NpuState = NPU_SET_OUTPUT else (others => '1');
    with NpuState select
        NpuSramA <= std_logic_vector(CurrWAddr) when NPU_GET_WEIGHT,
                    std_logic_vector(CurrXAddr) when NPU_GET_INPUT,
                    std_logic_vector(CurrYAddr) when NPU_SET_OUTPUT,
                    (others => '-') when others;

    -- === Address generation ===
    -- Input offset and address for each mode
    CurrXOff  <= cL + jS + kD when mode_run = MODE_CONV else
                 mK + CurrXIndex when mode_run = MODE_GEMM else
                 resize(CurrXIndex, 12);
    CurrXAddr <= NPUIVSAR + CurrXOff(11 downto 1) when xpack_run = '1' else
                 NPUIVSAR + CurrXOff;

    -- Weight and output addresses
    CurrWAddr <= NPUWVSAR + CurrWOff(12 downto 1) when wpack_run = '1' else
                 NPUWVSAR + CurrWOff(11 downto 0);
    CurrYAddr <= conv_yptr when mode_run = MODE_CONV else
                 gemm_yptr when mode_run = MODE_GEMM else
                 NPUOVSAR + CurrYIndex;

    -- Picks and scales packed operands
    w_half     <= SramQ_in(31 downto 16) when wpack_run = '1' and CurrWOff(0) = '1' else SramQ_in(15 downto 0);
    x_half     <= SramQ_in(31 downto 16) when xpack_run = '1' and CurrXOff(0) = '1' else SramQ_in(15 downto 0);
    w_unpacked <= std_logic_vector(shift_left(resize(signed(w_half), W_M_BITS + N_BITS + 1), W_PK_SHIFT));
    x_unpacked <= std_logic_vector(shift_left(resize(signed(x_half), X_M_BITS + N_BITS + 1), X_PK_SHIFT));

    -- Last operand of the current neuron
    NeuronDone <= '1' when CurrXIndex = NPUNI and (BiasDone = '1' or NPUBEN = '0')
                           and (mode_run /= MODE_CONV or conv_c = Cin_m1_run) else '0';

    -- === Activation functions ===
    acc_word <= (31 downto Y_HI + 1 => '0') & AccOutLtchd;

    -- tanh(x) = 2 * sigmoid(2x) - 1, with 2x saturated
    tanh_pre <= AccOutLtchd(Y_HI - 1 downto 0) & '0' when AccOutLtchd(Y_HI) = AccOutLtchd(Y_HI - 1) else
                '0' & (Y_HI - 1 downto 0 => '1') when AccOutLtchd(Y_HI) = '0' else
                '1' & (Y_HI - 1 downto 0 => '0');
    sig_in   <= tanh_pre when actf_run = ACTF_TANH else AccOutLtchd;
    tanh_q   <= signed('0' & Decision & '0') - to_signed(2**N_BITS, N_BITS + 3);

    -- ReLU and hard clamp
    relu_word <= acc_word when AccOutLtchd(Y_HI) = '0' else (others => '0');
    clamp_q   <= to_signed(2**N_BITS - 1, N_BITS + 1)
                 when AccOutLtchd(Y_HI) = '0' and unsigned(AccOutLtchd(Y_HI - 1 downto N_BITS)) /= 0 else
                 to_signed(-(2**N_BITS), N_BITS + 1)
                 when AccOutLtchd(Y_HI) = '1' and unsigned(not AccOutLtchd(Y_HI - 1 downto N_BITS)) /= 0 else
                 signed(AccOutLtchd(N_BITS downto 0));

    -- Selects the activation result
    with actf_run select
        act_out <= relu_word                             when "001",
                   std_logic_vector(resize(tanh_q, 32))  when "010",
                   std_logic_vector(resize(clamp_q, 32)) when "011",
                   (31 downto N_BITS + 1 => '0') & Decision(N_BITS - 1 downto 0) & '0' when "100",
                   (31 downto N_BITS + 1 => '0') & Decision when others;

    -- Selects the word written to the RAM
    NpuSramD <= xnor_outword when mode_run = MODE_XNOR else
                acc_word when NPUAEN = '0' else
                act_out;

    -- === Binary XNOR-popcount ===
    -- Counts matching bits and compares the sum with the threshold
    xnor_masked   <= (xnor_aw xnor xnor_ww) and last_mask_run when CurrXIndex = NPUNI else
                     xnor_aw xnor xnor_ww;
    xnor_pop6     <= popcount32(xnor_masked);
    xnor_total    <= resize(pop_acc, 14) + xnor_pop6;
    xnor_value    <= signed(resize(xnor_total & '0', 32)) - signed(resize(K_run, 32));
    xnor_fireword <= x"01000000" when xnor_value >= signed(thresh_run) else x"FF000000";

    -- === Registers ===
    -- Control register fields
    NPUXPK   <= regs_q(MmrAddrNPUCR)(NPUXPK_LSB);
    NPUWPK   <= regs_q(MmrAddrNPUCR)(NPUWPK_LSB);
    TDIE     <= regs_q(MmrAddrNPUCR)(NPUTDIE_LSB);
    NPUBEN   <= regs_q(MmrAddrNPUCR)(NPUBEN_LSB);
    NPUAEN   <= regs_q(MmrAddrNPUCR)(NPUAEN_LSB);
    NPUTHINK <= regs_q(MmrAddrNPUCR)(NPUTHINK_LSB);
    NPUMODE  <= regs_q(MmrAddrNPUCR)(NPUMODE_MSB downto NPUMODE_LSB);
    NPUNI    <= unsigned(regs_q(MmrAddrNPUCR)(NPUNI_MSB downto NPUNI_LSB));
    NPUNN    <= unsigned(regs_q(MmrAddrNPUCR)(NPUNN_MSB downto NPUNN_LSB));

    -- Mode configuration and vector start addresses
    NPUCFG1  <= regs_q(MmrAddrNPUCFG1)(NPUCFG1_MSB downto NPUCFG1_LSB);
    NPUCFG2  <= regs_q(MmrAddrNPUCFG2)(NPUCFG2_MSB downto NPUCFG2_LSB);
    NPUIVSAR <= unsigned(regs_q(MmrAddrNPUIVSAR)(NPUIVSAR_MSB downto NPUIVSAR_LSB));
    NPUWVSAR <= unsigned(regs_q(MmrAddrNPUWVSAR)(NPUWVSAR_MSB downto NPUWVSAR_LSB));
    NPUOVSAR <= unsigned(regs_q(MmrAddrNPUOVSAR)(NPUOVSAR_MSB downto NPUOVSAR_LSB));

    -- Hardware status for register reads
    hw_rd_s <= (
        MmrAddrNPUSR => (NPUTHINKDONE_LSB => THINKDONE, others => '0'),
        others       => (others => '0')
    );

    -- Hardware start and end of a run
    hw_set_s <= (
        MmrAddrNPUCR => (NPUTHINK_LSB => task_think, others => '0'),
        others       => (others => '0')
    );
    hw_clr_s <= (
        MmrAddrNPUCR => (NPUTHINK_LSB => NpuDone,    others => '0'),
        others       => (others => '0')
    );

    -- Register file
    u_regs: entity work.periph_regs
        generic map (
            NWORDS          => NWORDS,
            RSTVAL          => RSTVAL,
            IMPL            => IMPL,
            W1C             => W1C,
            WOSET           => WOSET,
            WOT             => WOT,
            PULSE           => PULSE,
            RCLR            => RCLR,
            HWOWN           => HWOWN,
            STROBE_HOLD     => false,
            REGISTERED_READ => false
        )
        port map (
            ClkMem      => MabMmrCLK,
            resetn      => ResetN,
            EnMemPeriph => MabMmrCEN,
            WEn         => MabMmrWEN,
            MABPart     => "00" & MabMmrA,
            wdata       => MabMmrD,
            rdata_out   => MabMmrQ,
            regs        => regs_q,
            hw_rd       => hw_rd_s,
            hw_set      => hw_set_s,
            hw_clr      => hw_clr_s,
            acc_hit     => acc_s
        );

end behavioral;
