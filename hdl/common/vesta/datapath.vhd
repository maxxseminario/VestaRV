-- VestaRV: core datapath
-- Register file, immediate extender, ALU, load/store formatting, AMO/CAS staging registers and optional Zfinx units.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity datapath is
    generic (
        isa          : isa_t;
        TRACE_ENABLE : boolean := false
    );
    port (
        clk             : in  std_logic;
        resetn          : in  std_logic;

        -- PC and decoded controls
        pc              : in  std_logic_vector(XLEN-1 downto 0);
        pc_plus_4       : in  std_logic_vector(XLEN-1 downto 0);
        result_Src      : in  std_logic_vector(2 downto 0);
        pc_src          : in  std_logic;
        ALU_src         : in  std_logic;
        reg_write       : in  std_logic;
        jalr            : in  std_logic;
        imm_src         : in  std_logic_vector(2 downto 0);
        funct3          : in  std_logic_vector(2 downto 0);
        mask            : in  std_logic_vector(1 downto 0);
        alu_control     : in  std_logic_vector(6 downto 0);
        div_start       : in  std_logic;
        div_dispatch    : in  std_logic;

        -- Atomic and compare-and-swap steps
        amo_phase       : in  std_logic_vector(2 downto 0);
        cas_op          : in  std_logic;

        -- Register overrides from the Zcm sequencer
        zcm_rs_addr     : in  std_logic_vector(4 downto 0) := "00000";
        zcm_rs_sel      : in  std_logic := '0';
        zcm_rd_addr     : in  std_logic_vector(4 downto 0) := "00000";
        zcm_rd_sel      : in  std_logic := '0';
        zcm_move_sel    : in  std_logic := '0';
        zcm_loadwb_sel  : in  std_logic := '0';

        -- Instruction and memory data
        instr           : in  std_logic_vector(ILEN-1 downto 0);
        read_data       : in  std_logic_vector(XLEN-1 downto 0);
        write_data      : out std_logic_vector(XLEN-1 downto 0);

        -- Results and status
        Zero            : out std_logic;
        pc_target       : out std_logic_vector(XLEN-1 downto 0);
        ALU_result      : out std_logic_vector(XLEN-1 downto 0);
        ALU_result_base : out std_logic_vector(XLEN-1 downto 0);
        rs1_value       : out std_logic_vector(XLEN-1 downto 0);
        mem_addr        : out std_logic_vector(XLEN-1 downto 0);
        amo_addr_low    : out std_logic_vector(1 downto 0);
        cas_match       : out std_logic;
        alu_done        : out std_logic;

        -- Stack pointer side channel
        sp_in           : in  std_logic_vector(XLEN-1 downto 0);
        sp_out          : out std_logic_vector(XLEN-1 downto 0);
        sp_write_en     : in  std_logic;

        -- CSR data
        csr_valid       : in  std_logic;
        csr_rdata       : in  std_logic_vector(XLEN-1 downto 0);
        csr_wdata       : out std_logic_vector(XLEN-1 downto 0);

        -- Floating point
        fp_op_latch     : in  std_logic := '0';
        fp_fetch3       : in  std_logic := '0';
        fpu_start       : in  std_logic := '0';
        frm_value       : in  std_logic_vector(2 downto 0) := "000";
        fpu_done        : out std_logic;
        fp_flags        : out std_logic_vector(4 downto 0);

        -- Writeback report for the tracer
        trc_rd_addr     : out std_logic_vector(4 downto 0);
        trc_rd_data     : out std_logic_vector(XLEN-1 downto 0);

        -- Register a0, brought out of the core
        a0              : out std_logic_vector(XLEN-1 downto 0)
    );
end entity datapath;

architecture struct of datapath is
    -- === Component declarations ===
    -- Component, not entity, instantiation: some file lists omit the FPU files, which would stop analysis.
    component fpu
        port (
            clk       : in  std_logic;
            resetn    : in  std_logic;
            fpu_start : in  std_logic;
            fp_op     : in  std_logic_vector(3 downto 0);
            rm        : in  std_logic_vector(2 downto 0);
            fp_a      : in  std_logic_vector(31 downto 0);
            fp_b      : in  std_logic_vector(31 downto 0);
            fp_c      : in  std_logic_vector(31 downto 0);
            fpu_done  : out std_logic;
            fp_result : out std_logic_vector(31 downto 0);
            fp_flags  : out std_logic_vector(4 downto 0)
        );
    end component;

    -- Single-cycle floating-point unit
    component fpu_simple
        port (
            fp_s_op     : in  std_logic_vector(3 downto 0);
            fp_s_a      : in  std_logic_vector(31 downto 0);
            fp_s_b      : in  std_logic_vector(31 downto 0);
            fp_s_result : out std_logic_vector(31 downto 0);
            fp_s_flags  : out std_logic_vector(4 downto 0)
        );
    end component;

    -- === Signal declarations ===
    -- Operands, results and register addresses
    signal src_a              : std_logic_vector(XLEN-1 downto 0);
    signal write_data_reg_val : std_logic_vector(XLEN-1 downto 0);
    signal rf_a1_addr         : std_logic_vector(4 downto 0);
    signal rf_a2_addr         : std_logic_vector(4 downto 0);
    signal rf_a3_addr         : std_logic_vector(4 downto 0);
    signal imm_ext            : std_logic_vector(XLEN-1 downto 0);
    signal ALU_A              : std_logic_vector(XLEN-1 downto 0);
    signal ALU_B              : std_logic_vector(XLEN-1 downto 0);
    signal extended_data      : std_logic_vector(XLEN-1 downto 0);
    signal Result             : std_logic_vector(XLEN-1 downto 0);
    signal PC_targetbase      : std_logic_vector(XLEN-1 downto 0);
    signal pc_target_sum      : std_logic_vector(XLEN-1 downto 0);
    signal br_a               : std_logic_vector(XLEN-1 downto 0);
    signal br_b               : std_logic_vector(XLEN-1 downto 0);

    -- AMO staging registers
    signal amo_addr_reg       : std_logic_vector(XLEN-1 downto 0);
    signal amo_read_data_reg  : std_logic_vector(XLEN-1 downto 0);
    signal amo_rs2_reg        : std_logic_vector(XLEN-1 downto 0);
    signal amo_cmp_reg        : std_logic_vector(XLEN-1 downto 0);
    signal rd_amo             : std_logic_vector(XLEN-1 downto 0);
    signal cas_match_reg      : std_logic;

    -- Floating-point operands and results
    signal fp_rs1_reg         : std_logic_vector(31 downto 0);
    signal fp_rs2_reg         : std_logic_vector(31 downto 0);
    signal fp_rs3_reg         : std_logic_vector(31 downto 0);
    signal fp_result_mc       : std_logic_vector(31 downto 0);
    signal fp_s_result        : std_logic_vector(31 downto 0);
    signal fp_flags_mc        : std_logic_vector(4 downto 0);
    signal fp_s_flags         : std_logic_vector(4 downto 0);

    -- === Functions ===
    -- Sign-extends a byte or halfword AMO operand; word operands pass through.
    function amo_sext(
        x     : std_logic_vector(31 downto 0);
        width : std_logic_vector(2 downto 0)) return std_logic_vector is
    begin
        case width is
            when AMO_WIDTH_B => return std_logic_vector(resize(signed(x(7 downto 0)), 32));
            when AMO_WIDTH_H => return std_logic_vector(resize(signed(x(15 downto 0)), 32));
            when others      => return x;
        end case;
    end function;
begin
    -- === Atomic staging ===
    -- Operands are latched before the rd writeback, so an rd that aliases rs1 or rs2 cannot corrupt the AMO.
    gen_amo: if isa.atomics generate
        amo_reg_proc: process(clk, resetn)
        begin
            if resetn = '0' then
                amo_addr_reg      <= (others => '0');
                amo_read_data_reg <= (others => '0');
                amo_rs2_reg       <= (others => '0');
                amo_cmp_reg       <= (others => '0');
                cas_match_reg     <= '0';
            elsif rising_edge(clk) then
                -- Capture the address, the old value and the operand
                if amo_phase = "001" then
                    amo_addr_reg      <= src_a;
                    amo_read_data_reg <= read_data;
                    amo_rs2_reg       <= write_data_reg_val;
                end if;

                -- Capture the compare value
                if amo_phase = "110" and cas_op = '1' then
                    amo_cmp_reg <= write_data_reg_val;
                end if;

                -- Compare it with the old value
                if amo_phase = "010" and cas_op = '1' then
                    cas_match_reg <= bool2sl(rd_amo = amo_sext(amo_cmp_reg, funct3));
                end if;
                rd_amo <= Result;
            end if;
        end process;
    end generate;

    -- Tie-off without atomics
    gen_amo_off: if not isa.atomics generate
        amo_addr_reg      <= (others => '0');
        amo_read_data_reg <= (others => '0');
        amo_rs2_reg       <= (others => '0');
        amo_cmp_reg       <= (others => '0');
        rd_amo            <= (others => '0');
        cas_match_reg     <= '0';
    end generate;

    -- Low address bits and compare result for the core
    amo_addr_low <= amo_addr_reg(1 downto 0);
    cas_match    <= cas_match_reg;

    -- === Register file ===
    -- Register addresses, with the special overrides
    rf_a1_addr <= zcm_rs_addr when zcm_rs_sel = '1' else instr(19 downto 15);
    rf_a2_addr <= instr(31 downto 27) when isa.zfinx and fp_fetch3 = '1' else
                  instr(11 downto 7)  when cas_op = '1' and amo_phase(2 downto 1) = "11" else
                  instr(24 downto 20);
    rf_a3_addr <= zcm_rd_addr when zcm_rd_sel = '1' else instr(11 downto 7);

    -- Architectural registers
    rf: entity work.regfile
        port map (
            clk      => clk,
            resetn   => resetn,
            we3      => reg_write,
            a1       => rf_a1_addr,
            a2       => rf_a2_addr,
            a3       => rf_a3_addr,
            wd3      => Result,
            rd1      => src_a,
            rd2      => write_data_reg_val,
            sp_in    => sp_in,
            sp_out   => sp_out,
            sp_write => sp_write_en,
            a0       => a0
        );

    -- LR/SC compares this instead of ALU_result, which would close a combinational loop in SC_CHECK.
    rs1_value <= src_a;

    -- Address of a load, a store or an AMO write; an adder of its own keeps the ALU out of the half-cycle address path.
    -- Bit 0 of amo_phase comes late, and phase 010 needs no address.
    mem_addr <= amo_addr_reg when amo_phase(2 downto 1) = "01" else
                std_logic_vector(unsigned(src_a) + unsigned(imm_ext));

    -- Branch compare, straight from the registers; inverted sign bits make the unsigned compare a signed one
    br_a <= (src_a(XLEN-1) xor not funct3(1)) & src_a(XLEN-2 downto 0);
    br_b <= (write_data_reg_val(XLEN-1) xor not funct3(1)) & write_data_reg_val(XLEN-2 downto 0);
    Zero <= bool2sl(src_a = write_data_reg_val) when funct3(2) = '0' else
            not bool2sl(unsigned(br_a) < unsigned(br_b));

    -- CSR operand: the immediate field or rs1
    csr_wdata <= (XLEN-1 downto 5 => '0') & instr(19 downto 15) when csr_valid = '1' and funct3(2) = '1' else src_a;

    -- === Branch target and immediate ===
    -- Jump and branch target; jalr clears the lowest bit
    PC_targetbase <= src_a when jalr = '1' else pc;
    pc_target_sum <= std_logic_vector(unsigned(PC_targetbase) + unsigned(imm_ext));
    pc_target     <= pc_target_sum(XLEN-1 downto 1) & (pc_target_sum(0) and not jalr);

    -- Writeback report for the tracer
    gen_trc: if TRACE_ENABLE generate
        trc_rd_addr <= rf_a3_addr;
        trc_rd_data <= Result;
    end generate;
    gen_trc_off: if not TRACE_ENABLE generate
        trc_rd_addr <= (others => '0');
        trc_rd_data <= (others => '0');
    end generate;

    -- Immediate extractor
    ext: entity work.extend
        port map (
            instr   => instr(31 downto 7),
            imm_src => imm_src,
            imm_ext => imm_ext
        );

    -- === ALU ===
    -- First operand, from the staging registers during an AMO
    ALU_A <= rd_amo       when amo_phase = "010" else
             amo_addr_reg when amo_phase = "011" else
             src_a;

    -- Second operand, or the result code of a store-conditional
    ALU_B <= amo_sext(amo_rs2_reg, funct3) when amo_phase = "010" else
             (0 => '1', others => '0')     when amo_phase = "100" else
             (others => '0')               when amo_phase = "101" else
             imm_ext                       when ALU_src = '1' else
             write_data_reg_val;

    -- Main ALU
    mainalu: entity work.alu
        generic map (isa => isa)
        port map (
            resetn          => resetn,
            clk             => clk,
            a               => ALU_A,
            b               => ALU_B,
            alu_control     => alu_control,
            bs              => instr(31 downto 30),
            div_start       => div_start,
            div_dispatch    => div_dispatch,
            ALU_result      => ALU_result,
            ALU_result_base => ALU_result_base,
            alu_done        => alu_done
        );

    -- === Writeback and memory data ===
    -- Value written to rd
    Result <= src_a         when zcm_move_sel = '1' else
              read_data     when zcm_loadwb_sel = '1' else
              ALU_result    when result_Src = "000" else
              extended_data when result_Src = "001" else
              pc_plus_4     when result_Src = "010" else
              pc_target     when result_Src = "011" else
              csr_rdata     when result_Src = "100" else
              fp_s_result   when result_Src = RSRC_FP_SINGLE else
              fp_result_mc  when result_Src = RSRC_FP_MULTI else
              (others => '0');

    -- Aligns and extends load data
    loadextender: entity work.loadext
        port map (
            clk           => clk,
            funct3        => funct3,
            mask          => mask,
            read_data     => read_data,
            extended_data => extended_data
        );

    -- Copies store data to every lane
    storeextender: entity work.store_ext
        port map (
            funct3        => funct3,
            read_data     => write_data_reg_val,
            extended_data => write_data
        );

    -- === Floating point ===
    -- Zfinx units and their decode
    gen_fpu: if isa.zfinx generate
        signal opcode  : std_logic_vector(6 downto 0);
        signal fn7     : std_logic_vector(6 downto 0);
        signal fn3     : std_logic_vector(2 downto 0);
        signal is_opfp : boolean;
        signal is_wu   : boolean;
        signal fp_op   : std_logic_vector(3 downto 0);
        signal fp_s_op : std_logic_vector(3 downto 0);
        signal eff_rm  : std_logic_vector(2 downto 0);
    begin
        -- Instruction fields
        opcode  <= instr(6 downto 0);
        fn7     <= instr(31 downto 25);
        fn3     <= instr(14 downto 12);
        is_opfp <= opcode = OPFP_OPCODE;
        is_wu   <= instr(24 downto 20) = FP_RS2_WU;

        -- A dynamic rounding mode comes from frm
        eff_rm  <= frm_value when fn3 = FRM_DYN else fn3;

        -- Operation for the multi-cycle unit
        fp_op <= FPOP_FSUB      when is_opfp and fn7 = FSUB_FN7 else
                 FPOP_FMUL      when is_opfp and fn7 = FMUL_FN7 else
                 FPOP_FDIV      when is_opfp and fn7 = FDIV_FN7 else
                 FPOP_FSQRT     when is_opfp and fn7 = FSQRT_FN7 else
                 FPOP_FCVT_W_S  when is_opfp and fn7 = FCVTW_FN7 and instr(24 downto 20) = FP_RS2_W else
                 FPOP_FCVT_WU_S when is_opfp and fn7 = FCVTW_FN7 and is_wu else
                 FPOP_FCVT_S_W  when is_opfp and fn7 = FCVTS_FN7 and instr(24 downto 20) = FP_RS2_W else
                 FPOP_FCVT_S_WU when is_opfp and fn7 = FCVTS_FN7 and is_wu else
                 FPOP_FMADD     when opcode = FMADD_OPCODE else
                 FPOP_FMSUB     when opcode = FMSUB_OPCODE else
                 FPOP_FNMSUB    when opcode = FNMSUB_OPCODE else
                 FPOP_FNMADD    when opcode = FNMADD_OPCODE else
                 FPOP_FADD;

        -- Operation for the single-cycle unit
        fp_s_op <= FPSOP_FSGNJN when fn7 = FSGNJ_FN7 and fn3 = "001" else
                   FPSOP_FSGNJX when fn7 = FSGNJ_FN7 and fn3 = "010" else
                   FPSOP_FMIN   when fn7 = FMINMAX_FN7 and fn3 = "000" else
                   FPSOP_FMAX   when fn7 = FMINMAX_FN7 and fn3 = "001" else
                   FPSOP_FLE    when fn7 = FCMP_FN7 and fn3 = "000" else
                   FPSOP_FLT    when fn7 = FCMP_FN7 and fn3 = "001" else
                   FPSOP_FEQ    when fn7 = FCMP_FN7 and fn3 = "010" else
                   FPSOP_FCLASS when fn7 = FCLASS_FN7 and fn3 = "001" else
                   FPSOP_FSGNJ;

        -- Holds the operands for the multi-cycle unit
        fp_lat_proc: process(clk, resetn)
        begin
            if resetn = '0' then
                fp_rs1_reg <= (others => '0');
                fp_rs2_reg <= (others => '0');
                fp_rs3_reg <= (others => '0');
            elsif rising_edge(clk) then
                if fp_op_latch = '1' then
                    fp_rs1_reg <= src_a;
                    fp_rs2_reg <= write_data_reg_val;
                end if;
                if fp_fetch3 = '1' then
                    fp_rs3_reg <= write_data_reg_val;
                end if;
            end if;
        end process;

        -- Multi-cycle unit
        fpu_i: fpu
            port map (
                clk       => clk,
                resetn    => resetn,
                fpu_start => fpu_start,
                fp_op     => fp_op,
                rm        => eff_rm,
                fp_a      => fp_rs1_reg,
                fp_b      => fp_rs2_reg,
                fp_c      => fp_rs3_reg,
                fpu_done  => fpu_done,
                fp_result => fp_result_mc,
                fp_flags  => fp_flags_mc
            );

        -- Single-cycle unit
        fpu_s_i: fpu_simple
            port map (
                fp_s_op     => fp_s_op,
                fp_s_a      => src_a,
                fp_s_b      => write_data_reg_val,
                fp_s_result => fp_s_result,
                fp_s_flags  => fp_s_flags
            );
    end generate;

    -- Tie-off without Zfinx
    gen_no_fpu: if not isa.zfinx generate
        fp_rs1_reg   <= (others => '0');
        fp_rs2_reg   <= (others => '0');
        fp_rs3_reg   <= (others => '0');
        fp_result_mc <= (others => '0');
        fp_s_result  <= (others => '0');
        fp_flags_mc  <= (others => '0');
        fp_s_flags   <= (others => '0');
        fpu_done     <= '0';
    end generate;

    -- Flags of the unit that gives the result
    fp_flags <= fp_s_flags when result_Src = RSRC_FP_SINGLE else fp_flags_mc;
end architecture struct;
