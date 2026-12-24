-- VestaRV: main instruction decoder
-- Produces the control word for every instruction; encodings of a disabled extension trap as illegal.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity maindec is
    generic (
        isa : isa_t
    );
    port (
        resetn            : in  std_logic;

        -- Instruction fields and address offset
        op                : in  std_logic_vector(6 downto 0);
        funct3            : in  std_logic_vector(2 downto 0);
        funct7            : in  std_logic_vector(6 downto 0);
        mask              : in  std_logic_vector(1 downto 0);
        imm12             : in  std_logic_vector(11 downto 0);

        -- Datapath and memory controls
        result_src        : out std_logic_vector(2 downto 0);
        WEN               : out std_logic_vector(XLEN_BYTES-1 downto 0);
        branch            : out std_logic;
        ALU_src           : out std_logic;
        div_op            : out std_logic;
        reg_write         : out std_logic;
        jump              : out std_logic;
        jalr              : out std_logic;
        imm_src           : out std_logic_vector(2 downto 0);
        alu_control       : out std_logic_vector(6 downto 0);
        mem_access_instr  : out std_logic;

        -- Interrupt return, sleep and privileged instructions
        isr_ret           : out std_logic;
        sleep_rq          : out std_logic;
        wake_rq           : out std_logic;
        ecall_op          : out std_logic;
        ebreak_op         : out std_logic;
        mret_op           : out std_logic;
        wfi_op            : out std_logic;
        dret_op           : out std_logic;

        -- Privilege state and register-field checks
        debug_mode        : in  std_logic := '0';
        priv_m            : in  std_logic := '1';
        status_tw         : in  std_logic := '0';
        mcounteren_bits   : in  std_logic_vector(4 downto 0) := "00000";
        csr_rs1_zero      : in  std_logic := '1';
        rs2_zero          : in  std_logic := '0';

        -- Wait, atomic, fence and sequenced operations
        wrs_op            : out std_logic;
        wrs_sto           : out std_logic;
        amo_op            : out std_logic;
        lr_op             : out std_logic;
        sc_op             : out std_logic;
        fence_op          : out std_logic;
        cboz_op           : out std_logic;
        zcm_op            : out std_logic;
        pause_hint        : out std_logic;

        -- CSR access
        csr_op            : out std_logic_vector(2 downto 0);
        csr_valid         : out std_logic;

        -- Floating point
        is_fp_singlecycle : out std_logic;
        is_fp_multicycle  : out std_logic;
        is_fp_fma         : out std_logic;
        frm_valid         : in  std_logic := '1';

        -- Illegal instruction
        trap              : out std_logic
    );
end entity maindec;

architecture behave of maindec is
    -- === Constants ===
    -- funct7 of the base instructions
    constant BASE_FN7 : std_logic_vector(6 downto 0) := "0000000";
    constant ALT_FN7  : std_logic_vector(6 downto 0) := "0100000";

    -- === Signal declarations ===
    -- Instruction classes and fields
    signal is_r      : boolean;
    signal is_i      : boolean;
    signal is_amo    : boolean;
    signal is_system : boolean;
    signal r_fn      : std_logic_vector(9 downto 0);
    signal funct5    : std_logic_vector(4 downto 0);

    -- Instructions of the extensions
    signal is_mul_div     : boolean;
    signal is_csr_instr   : boolean;
    signal is_zimop       : boolean;
    signal is_wrs_instr   : boolean;
    signal is_aes         : boolean;
    signal is_sha256      : boolean;
    signal is_sha512      : boolean;
    signal is_std_amo_fn5 : boolean;
    signal is_custom_load : boolean;
    signal fp_rm_ok       : boolean;
    signal is_fp_single   : boolean;
    signal is_fp_arith_mc : boolean;
    signal is_fp_fma_op   : boolean;

    -- CSR access checks and legality
    signal u_gate         : boolean;
    signal csr_addr_valid : boolean;
    signal ucnt_denied    : boolean;
    signal u_csr_denied   : boolean;
    signal csr_ro_denied  : boolean;
    signal dbg_csr_denied : boolean;
    signal r_legal        : boolean;
    signal i_legal        : boolean;
    signal valid_opcode   : boolean;
    signal valid_funct    : boolean;

    -- === Functions ===
    -- Inclusive address-range test
    function in_range(
        x  : std_logic_vector(11 downto 0);
        lo : std_logic_vector(11 downto 0);
        hi : std_logic_vector(11 downto 0)) return boolean is
    begin
        return unsigned(x) >= unsigned(lo) and unsigned(x) <= unsigned(hi);
    end function;
begin
    -- === Instruction classes ===
    -- Opcode classes and joined function fields
    is_r      <= op = R_OPCODE;
    is_i      <= op = I_ARITH_OPCODE;
    is_amo    <= isa.atomics and op = AMO_OPCODE;
    is_system <= op = SYSTEM_OPCODE;
    r_fn      <= funct7 & funct3;
    funct5    <= funct7(6 downto 2);

    -- Extension and custom instructions
    is_mul_div     <= (isa.mul or isa.div) and is_r and funct7 = MULT_FN7;
    is_custom_load <= op = CUSTOM_OPCODE and funct3 = "000" and funct7 = "0000000";
    is_csr_instr   <= is_system and (funct3 = CSRRW_FN3  or funct3 = CSRRS_FN3  or funct3 = CSRRC_FN3 or
                                     funct3 = CSRRWI_FN3 or funct3 = CSRRSI_FN3 or funct3 = CSRRCI_FN3);
    is_wrs_instr   <= isa.zawrs and isa.atomics and is_system and funct3 = "000" and
                      (imm12 = WRS_NTO_IMM12 or imm12 = WRS_STO_IMM12);
    is_zimop       <= isa.zimop and is_system and funct3 = MOP_FN3 and
                      funct7(6) = '1' and funct7(4 downto 3) = "00" and
                      (funct7(0) = '1' or imm12(4 downto 2) = "111");
    is_aes         <= isa.zkn and is_r and funct3 = AES_FN3 and
                      (funct7(4 downto 0) = AES32ESI_FN5 or funct7(4 downto 0) = AES32ESMI_FN5 or
                       funct7(4 downto 0) = AES32DSI_FN5 or funct7(4 downto 0) = AES32DSMI_FN5);
    is_sha256      <= isa.zkn and is_i and funct3 = SHA256_FN3 and
                      (imm12 = SHA256SUM0_IMM12 or imm12 = SHA256SUM1_IMM12 or
                       imm12 = SHA256SIG0_IMM12 or imm12 = SHA256SIG1_IMM12);
    is_sha512      <= isa.zkn and is_r and funct3 = SHA512_FN3 and
                      (funct7 = SHA512SUM0R_FN7 or funct7 = SHA512SUM1R_FN7 or
                       funct7 = SHA512SIG0L_FN7 or funct7 = SHA512SIG1L_FN7 or
                       funct7 = SHA512SIG0H_FN7 or funct7 = SHA512SIG1H_FN7);

    -- Standard AMO operations
    is_std_amo_fn5 <= funct5 = AMOADD_FN5 or funct5 = AMOSWAP_FN5 or funct5 = AMOXOR_FN5 or
                      funct5 = AMOAND_FN5 or funct5 = AMOOR_FN5   or funct5 = AMOMIN_FN5 or
                      funct5 = AMOMAX_FN5 or funct5 = AMOMINU_FN5 or funct5 = AMOMAXU_FN5;

    -- === CSR access checks ===
    -- time/timeh are deliberately absent: no time source is wired to the core.
    csr_addr_valid <=
        imm12 = CSR_MHARTID       or imm12 = CSR_MISA       or
        imm12 = CSR_MVENDORID     or imm12 = CSR_MARCHID    or
        imm12 = CSR_MIMPID        or imm12 = CSR_MCONFIGPTR or
        imm12 = CSR_MCYCLE        or imm12 = CSR_MINSTRET   or
        imm12 = CSR_MCYCLEH       or imm12 = CSR_MINSTRETH  or
        imm12 = CSR_CYCLE         or imm12 = CSR_INSTRET    or
        imm12 = CSR_CYCLEH        or imm12 = CSR_INSTRETH   or
        imm12 = CSR_MCOUNTINHIBIT or imm12 = CSR_MCOUNTEREN or
        in_range(imm12, CSR_MHPMCOUNTER3, x"B1F") or in_range(imm12, CSR_MHPMCOUNTER3H, x"B9F") or
        in_range(imm12, CSR_HPMCOUNTER3, x"C1F")  or in_range(imm12, CSR_HPMCOUNTER3H, x"C9F")  or
        in_range(imm12, CSR_MHPMEVENT3, x"33F")   or
        (isa.zcmt and imm12 = CSR_JVT) or
        (isa.zfinx and (imm12 = CSR_FFLAGS or imm12 = CSR_FRM or imm12 = CSR_FCSR)) or
        (isa.trapcsr and (imm12 = CSR_MSTATUS or imm12 = CSR_MSTATUSH or imm12 = CSR_MTVEC    or
                          imm12 = CSR_MIE     or imm12 = CSR_MIP      or imm12 = CSR_MSCRATCH or
                          imm12 = CSR_MEPC    or imm12 = CSR_MCAUSE   or imm12 = CSR_MTVAL    or
                          imm12 = CSR_MTRAPCTL)) or
        (isa.debug and in_range(imm12, CSR_DCSR, CSR_DSCRATCH1)) or
        (isa.pmp and (in_range(imm12, CSR_PMPCFG0, CSR_PMPCFG3) or
                      in_range(imm12, CSR_PMPADDR0, CSR_PMPADDR15)));

    -- Running in user mode
    u_gate <= isa.umode and priv_m = '0';

    -- Counters that user mode may not read
    ucnt_denied <=
        ((imm12 = CSR_CYCLE       or imm12 = CSR_CYCLEH)       and mcounteren_bits(0) = '0') or
        ((imm12 = CSR_INSTRET     or imm12 = CSR_INSTRETH)     and mcounteren_bits(2) = '0') or
        ((imm12 = CSR_HPMCOUNTER3 or imm12 = CSR_HPMCOUNTER3H) and mcounteren_bits(3) = '0') or
        ((imm12 = CSR_HPMCOUNTER4 or imm12 = CSR_HPMCOUNTER4H) and mcounteren_bits(4) = '0') or
        in_range(imm12, x"C05", x"C1F") or in_range(imm12, x"C85", x"C9F");

    -- Reasons to refuse a CSR access
    u_csr_denied   <= u_gate and (imm12(9 downto 8) /= "00" or ucnt_denied);
    csr_ro_denied  <= imm12(11 downto 10) = "11" and (funct3(1 downto 0) = "01" or csr_rs1_zero = '0');
    dbg_csr_denied <= imm12(11 downto 4) = x"7B" and debug_mode = '0';

    -- csr_valid is csr_unit's write enable: every denial must drop it, or a trapping CSR write still commits.
    csr_valid <= bool2sl(is_csr_instr and csr_addr_valid and
                         not (u_csr_denied or csr_ro_denied or dbg_csr_denied));
    csr_op    <= funct3 when is_csr_instr else "000";

    -- === Operation strobes ===
    -- amo_op must never be high for an illegal encoding: the trap does not block the memory write.
    lr_op  <= bool2sl(is_amo and funct3 = AMO_WIDTH_W and funct5 = LR_FN5);
    sc_op  <= bool2sl(is_amo and funct3 = AMO_WIDTH_W and funct5 = SC_FN5);
    amo_op <= bool2sl(is_amo and (is_std_amo_fn5 or (isa.zacas and funct5 = CAS_FN5)) and
                      (funct3 = AMO_WIDTH_W or
                       (isa.zabha and (funct3 = AMO_WIDTH_B or funct3 = AMO_WIDTH_H))));

    -- Fence, hint, cache-block, Zcm and wait operations
    fence_op   <= bool2sl(op = FENCE_OPCODE and funct3 = FENCE_FN3);
    pause_hint <= bool2sl(isa.zihint and op = FENCE_OPCODE and funct3 = FENCE_FN3 and imm12 = PAUSE_IMM12);
    cboz_op    <= bool2sl(isa.zicboz and op = FENCE_OPCODE and funct3 = CBO_FN3 and imm12 = CBOZ_IMM12);
    zcm_op     <= bool2sl((isa.zcmp or isa.zcmt) and op = ZCM_SENTINEL_OP);
    wrs_op     <= bool2sl(is_wrs_instr);
    wrs_sto    <= bool2sl(is_wrs_instr and imm12 = WRS_STO_IMM12);

    -- These act independently of the trap, so each carries its own privilege qualifier.
    isr_ret   <= bool2sl(op = CUSTOM_OPCODE and funct3 = IRET_FN3 and funct7 = IRET_FN7 and not u_gate);
    sleep_rq  <= bool2sl(op = CUSTOM_OPCODE and funct3 = SLP_FN3 and funct7 = SLEEP_FN7 and not u_gate);
    wake_rq   <= bool2sl(op = CUSTOM_OPCODE and funct3 = SLP_FN3 and funct7 = WAKE_FN7 and not u_gate);
    ecall_op  <= bool2sl(isa.trapcsr and is_system and funct3 = PRIV_FN3 and imm12 = ECALL_IMM12);
    ebreak_op <= bool2sl(isa.trapcsr and is_system and funct3 = PRIV_FN3 and imm12 = EBREAK_IMM12);
    mret_op   <= bool2sl(isa.trapcsr and is_system and funct3 = PRIV_FN3 and imm12 = MRET_IMM12 and not u_gate);
    wfi_op    <= bool2sl(isa.trapcsr and is_system and funct3 = PRIV_FN3 and imm12 = WFI_IMM12 and
                         not (u_gate and status_tw = '1'));
    dret_op   <= bool2sl(isa.debug and is_system and funct3 = PRIV_FN3 and imm12 = DRET_IMM12 and
                         debug_mode = '1');

    -- Floating-point operations, by the unit that runs them
    fp_rm_ok       <= unsigned(funct3) <= 4 or (funct3 = FRM_DYN and frm_valid = '1');
    is_fp_single   <= isa.zfinx and op = OPFP_OPCODE and
                      ((funct7 = FSGNJ_FN7   and (funct3 = "000" or funct3 = "001" or funct3 = "010")) or
                       (funct7 = FMINMAX_FN7 and (funct3 = "000" or funct3 = "001")) or
                       (funct7 = FCMP_FN7    and (funct3 = "000" or funct3 = "001" or funct3 = "010")) or
                       (funct7 = FCLASS_FN7  and funct3 = "001" and imm12(4 downto 0) = "00000"));
    is_fp_arith_mc <= isa.zfinx and op = OPFP_OPCODE and fp_rm_ok and
                      (funct7 = FADD_FN7 or funct7 = FSUB_FN7 or funct7 = FMUL_FN7 or funct7 = FDIV_FN7 or
                       (funct7 = FSQRT_FN7 and imm12(4 downto 0) = FP_RS2_W) or
                       ((funct7 = FCVTW_FN7 or funct7 = FCVTS_FN7) and
                        (imm12(4 downto 0) = FP_RS2_W or imm12(4 downto 0) = FP_RS2_WU)));
    is_fp_fma_op   <= isa.zfinx and fp_rm_ok and funct7(1 downto 0) = "00" and
                      (op = FMADD_OPCODE or op = FMSUB_OPCODE or op = FNMSUB_OPCODE or op = FNMADD_OPCODE);

    is_fp_singlecycle <= bool2sl(is_fp_single);
    is_fp_multicycle  <= bool2sl(is_fp_arith_mc);
    is_fp_fma         <= bool2sl(is_fp_fma_op);

    -- === Legality ===
    -- Opcodes that this configuration supports
    valid_opcode <=
        op = I_LOAD_OPCODE  or op = S_OPCODE      or op = R_OPCODE       or op = B_OPCODE     or
        op = I_ARITH_OPCODE or op = J_OPCODE      or op = U_AUIPC_OPCODE or op = U_LUI_OPCODE or
        op = I_JALR_OPCODE  or op = CUSTOM_OPCODE or op = FENCE_OPCODE   or is_system         or is_amo or
        ((isa.zcmp or isa.zcmt) and op = ZCM_SENTINEL_OP) or
        (isa.zfinx and (op = OPFP_OPCODE   or op = FMADD_OPCODE or op = FMSUB_OPCODE or
                        op = FNMSUB_OPCODE or op = FNMADD_OPCODE));

    -- zext.h is pack with rs2 = x0, so it needs rs2_zero or it would admit the whole pack space.
    r_legal <=
        funct7 = BASE_FN7 or r_fn = ALT_FN7 & ADD_FN3 or r_fn = ALT_FN7 & SRL_FN3 or is_aes or is_sha512 or
        (isa.mul and funct7 = MULT_FN7 and funct3(2) = '0') or
        (isa.div and funct7 = MULT_FN7 and funct3(2) = '1') or
        (isa.bitmanip and
         (r_fn = ZBA_FN7 & SH1ADD_FN3 or r_fn = ZBA_FN7 & SH2ADD_FN3 or r_fn = ZBA_FN7 & SH3ADD_FN3 or
          (funct7 = MIN_FN7 and funct3(2) = '1') or r_fn = CLMULR_FN7 & CLMULR_FN3 or
          r_fn = BCLR_FN7 & "001" or r_fn = BEXT_FN7 & "101" or
          r_fn = BINV_FN7 & "001" or r_fn = BSET_FN7 & "001" or
          (r_fn = ZEXT_FN7 & "100" and rs2_zero = '1'))) or
        ((isa.bitmanip or isa.zbkb) and
         ((funct7 = ANDN_FN7 and funct3(2) = '1') or r_fn = ROL_FN7 & "001" or r_fn = ROR_FN7 & "101")) or
        ((isa.bitmanip or isa.zbkc) and (r_fn = CLMUL_FN7 & CLMUL_FN3 or r_fn = CLMULH_FN7 & CLMULH_FN3)) or
        (isa.zicond and (r_fn = ZICOND_FN7 & CZERO_EQZ_FN3 or r_fn = ZICOND_FN7 & CZERO_NEZ_FN3)) or
        (isa.zbkb and (r_fn = PACK_FN7 & PACK_FN3 or r_fn = PACK_FN7 & PACKH_FN3)) or
        (isa.zbkx and (r_fn = XPERM_FN7 & XPERM8_FN3 or r_fn = XPERM_FN7 & XPERM4_FN3));

    -- Exact matches only: shamt[5] (funct7(0)) is reserved on RV32 and must trap.
    i_legal <=
        (funct3 /= SLL_FN3 and funct3 /= SRL_FN3) or is_sha256 or
        funct7 = BASE_FN7 or (funct3 = SRL_FN3 and funct7 = ALT_FN7) or
        (isa.bitmanip and funct3 = "001" and
         (imm12 = CLZ_IMM12    or imm12 = CTZ_IMM12  or imm12 = CPOP_IMM12 or imm12 = SEXT_B_IMM12 or
          imm12 = SEXT_H_IMM12 or funct7 = BCLRI_FN7 or funct7 = BINVI_FN7 or funct7 = BSETI_FN7)) or
        (isa.bitmanip and funct3 = "101" and (imm12 = ORC_B_IMM12 or funct7 = BEXTI_FN7)) or
        ((isa.bitmanip or isa.zbkb) and funct3 = "101" and (imm12 = REV8_IMM12 or funct7 = RORI_FN7)) or
        (isa.zbkb and ((funct3 = "001" and imm12 = ZIP_IMM12) or
                       (funct3 = "101" and (imm12 = BREV8_IMM12 or imm12 = UNZIP_IMM12))));

    -- Function fields that are legal for each opcode
    with op select
        valid_funct <=
            r_legal                                                             when R_OPCODE,
            i_legal                                                             when I_ARITH_OPCODE,
            funct3 = "000" or funct3 = "001" or funct3 = "010"                  when S_OPCODE,
            funct3 /= "010" and funct3 /= "011"                                 when B_OPCODE,
            funct3 = "000"                                                      when I_JALR_OPCODE,
            (isr_ret or sleep_rq or wake_rq) = '1'                              when CUSTOM_OPCODE,
            funct3 = FENCE_FN3 or funct3 = FENCE_I_FN3 or cboz_op = '1'         when FENCE_OPCODE,
            is_zimop or is_wrs_instr or
                (csr_valid or ecall_op or ebreak_op or mret_op or wfi_op) = '1' or
                (isa.trapcsr and dret_op = '1')                                 when SYSTEM_OPCODE,
            (lr_op or sc_op or amo_op) = '1'                                    when AMO_OPCODE,
            is_fp_single or is_fp_arith_mc                                      when OPFP_OPCODE,
            is_fp_fma_op                                                        when FMADD_OPCODE | FMSUB_OPCODE |
                                                                                     FNMSUB_OPCODE | FNMADD_OPCODE,
            true                                                                when others;

    -- Trap on anything illegal
    trap <= bool2sl(not (valid_opcode and valid_funct));

    -- === Control outputs ===
    -- Instructions that write rd
    reg_write <= bool2sl(op = I_LOAD_OPCODE  or is_r              or is_i                or op = J_OPCODE or
                         op = U_AUIPC_OPCODE or op = U_LUI_OPCODE or op = I_JALR_OPCODE  or is_amo        or
                         is_zimop            or is_csr_instr      or
                         is_fp_single        or is_fp_arith_mc    or is_fp_fma_op);

    -- Immediate format
    with op select
        imm_src <= "001" when S_OPCODE,
                   "010" when B_OPCODE,
                   "011" when J_OPCODE,
                   "100" when U_AUIPC_OPCODE | U_LUI_OPCODE,
                   "000" when others;

    -- Second ALU operand: immediate or register
    ALU_src <= '1' when op = I_LOAD_OPCODE or op = S_OPCODE or is_i or op = U_LUI_OPCODE else
               '-' when op = U_AUIPC_OPCODE or op = I_JALR_OPCODE else
               '1' when is_csr_instr and funct3(2) = '1' else
               '0';

    -- Byte enables of a store, active low
    WEN <= "1110" when op = S_OPCODE and funct3 = "000" and mask = "00" else
           "1101" when op = S_OPCODE and funct3 = "000" and mask = "01" else
           "1011" when op = S_OPCODE and funct3 = "000" and mask = "10" else
           "0111" when op = S_OPCODE and funct3 = "000" and mask = "11" else
           "1100" when op = S_OPCODE and funct3 = "001" and mask(1) = '0' else
           "0011" when op = S_OPCODE and funct3 = "001" and mask(1) = '1' else
           "0000" when op = S_OPCODE and funct3 = "010" else
           "0000" when sc_op = '1' or amo_op = '1' else
           "1111";

    -- Source of the value written to rd
    result_src <= "000"          when op = S_OPCODE or is_r or op = B_OPCODE or is_i or
                                      op = U_LUI_OPCODE or sc_op = '1' else
                  "010"          when op = J_OPCODE or op = I_JALR_OPCODE else
                  "011"          when op = U_AUIPC_OPCODE else
                  "101"          when is_zimop else
                  "100"          when is_csr_instr else
                  RSRC_FP_SINGLE when is_fp_single else
                  RSRC_FP_MULTI  when is_fp_arith_mc or is_fp_fma_op else
                  "001";

    -- Branch, jump, memory and divide flags
    branch           <= bool2sl(op = B_OPCODE);
    jump             <= bool2sl(op = J_OPCODE or op = I_JALR_OPCODE);
    jalr             <= bool2sl(op = I_JALR_OPCODE);
    mem_access_instr <= bool2sl(op = I_LOAD_OPCODE or op = S_OPCODE or is_amo or is_custom_load);
    div_op           <= bool2sl(isa.div and is_r and funct7 = MULT_FN7 and funct3(2) = '1');

    -- === ALU operation ===
    -- Order matters: pack precedes zext.h, and the exact encodings precede the base rows.
    alu_control <=
        "0011000" when is_r and r_fn = ZBA_FN7 & SH1ADD_FN3 else
        "0011001" when is_r and r_fn = ZBA_FN7 & SH2ADD_FN3 else
        "0011010" when is_r and r_fn = ZBA_FN7 & SH3ADD_FN3 else
        "0110101" when is_r and r_fn = PACK_FN7 & PACK_FN3 and isa.zbkb else
        "0110110" when is_r and r_fn = PACK_FN7 & PACKH_FN3 and isa.zbkb else
        "0111010" when is_r and r_fn = XPERM_FN7 & XPERM8_FN3 and isa.zbkx else
        "0111011" when is_r and r_fn = XPERM_FN7 & XPERM4_FN3 and isa.zbkx else
        "0011011" when is_r and r_fn = ANDN_FN7 & "111" else
        "0011100" when is_r and r_fn = ORN_FN7 & "110" else
        "0011101" when is_r and r_fn = XNOR_FN7 & "100" else
        "0011110" when is_r and r_fn = MIN_FN7 & "100" else
        "0011111" when is_r and r_fn = MIN_FN7 & "101" else
        "0100000" when is_r and r_fn = MIN_FN7 & "110" else
        "0100001" when is_r and r_fn = MIN_FN7 & "111" else
        "0100010" when is_r and r_fn = ROL_FN7 & "001" else
        "0100011" when is_r and r_fn = ROR_FN7 & "101" else
        "0101001" when is_r and r_fn = ZEXT_FN7 & "100" else
        "0101100" when is_r and r_fn = BCLR_FN7 & "001" else
        "0101101" when is_r and r_fn = BEXT_FN7 & "101" else
        "0101110" when is_r and r_fn = BINV_FN7 & "001" else
        "0101111" when is_r and r_fn = BSET_FN7 & "001" else
        "0110000" when is_r and r_fn = CLMUL_FN7 & CLMUL_FN3 else
        "0110001" when is_r and r_fn = CLMULH_FN7 & CLMULH_FN3 else
        "0110010" when is_r and r_fn = CLMULR_FN7 & CLMULR_FN3 else
        "0110011" when is_r and r_fn = ZICOND_FN7 & CZERO_EQZ_FN3 else
        "0110100" when is_r and r_fn = ZICOND_FN7 & CZERO_NEZ_FN3 else

        -- Cryptography
        "0111100" when is_aes and funct7(4 downto 0) = AES32ESI_FN5 else
        "0111101" when is_aes and funct7(4 downto 0) = AES32ESMI_FN5 else
        "0111110" when is_aes and funct7(4 downto 0) = AES32DSI_FN5 else
        "0111111" when is_aes and funct7(4 downto 0) = AES32DSMI_FN5 else
        "1000100" when is_sha512 and funct7 = SHA512SIG0L_FN7 else
        "1000101" when is_sha512 and funct7 = SHA512SIG0H_FN7 else
        "1000110" when is_sha512 and funct7 = SHA512SIG1L_FN7 else
        "1000111" when is_sha512 and funct7 = SHA512SIG1H_FN7 else
        "1001000" when is_sha512 and funct7 = SHA512SUM0R_FN7 else
        "1001001" when is_sha512 and funct7 = SHA512SUM1R_FN7 else

        -- Multiply and divide
        "0001100" when is_mul_div and funct3 = MUL_FN3 else
        "0001101" when is_mul_div and funct3 = MULH_FN3 else
        "0001111" when is_mul_div and funct3 = MULHSU_FN3 else
        "0001110" when is_mul_div and funct3 = MULHU_FN3 else
        "0010000" when is_mul_div and funct3 = DIV_FN3 else
        "0010001" when is_mul_div and funct3 = DIVU_FN3 else
        "0010010" when is_mul_div and funct3 = REM_FN3 else
        "0010011" when is_mul_div and funct3 = REMU_FN3 else
        "0000001" when is_r and funct3 = ADD_FN3 and funct7(5) = '1' else

        -- Immediate forms of the extensions
        "0110111" when is_i and funct3 = "101" and imm12 = BREV8_IMM12 and isa.zbkb else
        "0111000" when is_i and funct3 = "001" and imm12 = ZIP_IMM12 and isa.zbkb else
        "0111001" when is_i and funct3 = "101" and imm12 = UNZIP_IMM12 and isa.zbkb else
        "0100011" when is_i and funct3 = "101" and funct7 = RORI_FN7 else
        "0100100" when is_i and funct3 = "001" and imm12 = CLZ_IMM12 else
        "0100101" when is_i and funct3 = "001" and imm12 = CTZ_IMM12 else
        "0100110" when is_i and funct3 = "001" and imm12 = CPOP_IMM12 else
        "0100111" when is_i and funct3 = "001" and imm12 = SEXT_B_IMM12 else
        "0101000" when is_i and funct3 = "001" and imm12 = SEXT_H_IMM12 else
        "0101010" when is_i and funct3 = "101" and imm12 = ORC_B_IMM12 else
        "0101011" when is_i and funct3 = "101" and imm12 = REV8_IMM12 else
        "1000000" when is_sha256 and imm12 = SHA256SIG0_IMM12 else
        "1000001" when is_sha256 and imm12 = SHA256SIG1_IMM12 else
        "1000010" when is_sha256 and imm12 = SHA256SUM0_IMM12 else
        "1000011" when is_sha256 and imm12 = SHA256SUM1_IMM12 else
        "0101100" when is_i and funct3 = "001" and funct7 = BCLRI_FN7 else
        "0101101" when is_i and funct3 = "101" and funct7 = BEXTI_FN7 else
        "0101110" when is_i and funct3 = "001" and funct7 = BINVI_FN7 else
        "0101111" when is_i and funct3 = "001" and funct7 = BSETI_FN7 else

        -- Base shifts, compares and logic
        "0000110" when (is_r or is_i) and funct3 = SLL_FN3 else
        "0000101" when (is_r or is_i) and funct3 = SLT_FN3 else
        "0001001" when (is_r or is_i) and funct3 = SLTU_FN3 else
        "0000100" when (is_r or is_i) and funct3 = XOR_FN3 else
        "0001000" when (is_r or is_i) and funct3 = SRL_FN3 and funct7(5) = '1' else
        "0000111" when (is_r or is_i) and funct3 = SRL_FN3 else
        "0000011" when (is_r or is_i) and funct3 = OR_FN3 else
        "0000010" when (is_r or is_i) and funct3 = AND_FN3 else

        -- Atomics
        "0000100" when op = AMO_OPCODE and funct5 = AMOXOR_FN5 else
        "0000010" when op = AMO_OPCODE and funct5 = AMOAND_FN5 else
        "0000011" when op = AMO_OPCODE and funct5 = AMOOR_FN5 else
        "0001010" when op = AMO_OPCODE and funct5 = AMOSWAP_FN5 else
        "0010100" when op = AMO_OPCODE and funct5 = AMOMIN_FN5 else
        "0010101" when op = AMO_OPCODE and funct5 = AMOMAX_FN5 else
        "0010110" when op = AMO_OPCODE and funct5 = AMOMINU_FN5 else
        "0010111" when op = AMO_OPCODE and funct5 = AMOMAXU_FN5 else
        "0001010" when op = AMO_OPCODE and funct5 = CAS_FN5 and isa.zacas else

        -- Branch comparisons and lui
        "0000001" when op = B_OPCODE and funct3(2 downto 1) = BEQ_TOP_FN3 else
        "0000101" when op = B_OPCODE and funct3(2 downto 1) = BCOMP_TOP_FN3 else
        "0001001" when op = B_OPCODE and funct3(2 downto 1) = BCOMPU_TOP_FN3 else
        "0001010" when op = U_LUI_OPCODE else
        "0000000";
end behave;
