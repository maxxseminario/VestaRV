-- Shared constants package: core widths, instruction and CSR encodings, watchdog passwords, subtypes and helpers.
-- Only XLEN = 32 is implemented: the SoC fabric is a fixed 32-bit bus.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package constants is
    -- === Core widths and passwords ===
    -- Register, instruction and shift widths
    constant XLEN       : natural := 32;
    constant ILEN       : natural := 32;
    constant XLEN_BYTES : natural := XLEN / 8;
    constant SHAMT_W    : natural := 5;

    -- Watchdog passwords
    constant WDT_UNLCK_PASSWD : std_logic_vector(31 downto 0) := x"5f3759df";
    constant WDT_CLR_PASSWD   : std_logic_vector(31 downto 0) := x"A0C8A620";

    -- === Types ===
    -- Short names for common types
    subtype sl      is std_logic;
    subtype slv     is std_logic_vector;
    subtype word    is slv(31 downto 0);
    subtype byte    is slv(7 downto 0);
    type word_array is array (natural range <>) of word;

    -- Core feature switches: vesta fills this from its ENABLE_* generics and hands it down.
    type isa_t is record
        mul        : boolean;
        div        : boolean;
        atomics    : boolean;
        compressed : boolean;
        bitmanip   : boolean;
        zicond     : boolean;
        zcb        : boolean;
        zimop      : boolean;
        zihint     : boolean;
        zihpm      : boolean;
        zawrs      : boolean;
        zabha      : boolean;
        zacas      : boolean;
        zicboz     : boolean;
        zcmp       : boolean;
        zcmt       : boolean;
        zbkb       : boolean;
        zbkc       : boolean;
        zbkx       : boolean;
        zkn        : boolean;
        zfinx      : boolean;
        trapcsr    : boolean;
        umode      : boolean;
        pmp        : boolean;
        debug      : boolean;
    end record;

    -- === Common values ===
    -- Common words
    constant cafebabe : std_logic_vector(31 downto 0) := x"CAFEBABE";
    constant four     : std_logic_vector(31 downto 0) := x"00000004";
    constant nop      : std_logic_vector(31 downto 0) := x"00000013";

    -- Default DCO bias codes
    constant DCO0_BIAS_DEFAULT : std_logic_vector(11 downto 0) := "100000000000";
    constant DCO1_BIAS_DEFAULT : std_logic_vector(11 downto 0) := "100000000000";

    -- === Instruction encodings ===
    -- Opcodes
    constant R_OPCODE       : std_logic_vector(6 downto 0) := "0110011";
    constant I_LOAD_OPCODE  : std_logic_vector(6 downto 0) := "0000011";
    constant I_ARITH_OPCODE : std_logic_vector(6 downto 0) := "0010011";
    constant I_JALR_OPCODE  : std_logic_vector(6 downto 0) := "1100111";
    constant S_OPCODE       : std_logic_vector(6 downto 0) := "0100011";
    constant B_OPCODE       : std_logic_vector(6 downto 0) := "1100011";
    constant J_OPCODE       : std_logic_vector(6 downto 0) := "1101111";
    constant U_AUIPC_OPCODE : std_logic_vector(6 downto 0) := "0010111";
    constant U_LUI_OPCODE   : std_logic_vector(6 downto 0) := "0110111";
    constant SYSTEM_OPCODE  : std_logic_vector(6 downto 0) := "1110011";
    constant FENCE_OPCODE   : std_logic_vector(6 downto 0) := "0001111";
    constant CUSTOM_OPCODE  : std_logic_vector(6 downto 0) := "0001011";
    constant AMO_OPCODE     : std_logic_vector(6 downto 0) := "0101111";

    -- Integer, sleep, branch and fence functions
    constant ADD_FN3        : std_logic_vector(2 downto 0) := "000";
    constant SLL_FN3        : std_logic_vector(2 downto 0) := "001";
    constant SLT_FN3        : std_logic_vector(2 downto 0) := "010";
    constant SLTU_FN3       : std_logic_vector(2 downto 0) := "011";
    constant XOR_FN3        : std_logic_vector(2 downto 0) := "100";
    constant SRL_FN3        : std_logic_vector(2 downto 0) := "101";
    constant OR_FN3         : std_logic_vector(2 downto 0) := "110";
    constant AND_FN3        : std_logic_vector(2 downto 0) := "111";
    constant IRET_FN3       : std_logic_vector(2 downto 0) := "000";
    constant SLP_FN3        : std_logic_vector(2 downto 0) := "001";
    constant BEQ_TOP_FN3    : std_logic_vector(1 downto 0) := "00";
    constant BCOMP_TOP_FN3  : std_logic_vector(1 downto 0) := "10";
    constant BCOMPU_TOP_FN3 : std_logic_vector(1 downto 0) := "11";
    constant FENCE_FN3      : std_logic_vector(2 downto 0) := "000";
    constant FENCE_I_FN3    : std_logic_vector(2 downto 0) := "001";

    -- Pause hint
    constant PAUSE_IMM12 : std_logic_vector(11 downto 0) := "000000010000";

    -- Length of a pause
    constant PAUSE_WINDOW_CYCLES : natural := 16;

    -- Interrupt return, sleep and wake
    constant IRET_FN7  : std_logic_vector(6 downto 0) := "0000000";
    constant SLEEP_FN7 : std_logic_vector(6 downto 0) := "0000000";
    constant WAKE_FN7  : std_logic_vector(6 downto 0) := "0000001";

    -- Multiply and divide
    constant MULT_FN7   : std_logic_vector(6 downto 0) := "0000001";
    constant MUL_FN3    : std_logic_vector(2 downto 0) := "000";
    constant MULH_FN3   : std_logic_vector(2 downto 0) := "001";
    constant MULHSU_FN3 : std_logic_vector(2 downto 0) := "010";
    constant MULHU_FN3  : std_logic_vector(2 downto 0) := "011";
    constant DIV_FN3    : std_logic_vector(2 downto 0) := "100";
    constant DIVU_FN3   : std_logic_vector(2 downto 0) := "101";
    constant REM_FN3    : std_logic_vector(2 downto 0) := "110";
    constant REMU_FN3   : std_logic_vector(2 downto 0) := "111";

    -- Width of an atomic access
    constant AMO_WIDTH_W : std_logic_vector(2 downto 0) := "010";
    constant AMO_WIDTH_B : std_logic_vector(2 downto 0) := "000";
    constant AMO_WIDTH_H : std_logic_vector(2 downto 0) := "001";

    -- Atomic operations
    constant LR_FN5      : std_logic_vector(4 downto 0) := "00010";
    constant SC_FN5      : std_logic_vector(4 downto 0) := "00011";
    constant AMOSWAP_FN5 : std_logic_vector(4 downto 0) := "00001";
    constant AMOADD_FN5  : std_logic_vector(4 downto 0) := "00000";
    constant AMOXOR_FN5  : std_logic_vector(4 downto 0) := "00100";
    constant AMOAND_FN5  : std_logic_vector(4 downto 0) := "01100";
    constant AMOOR_FN5   : std_logic_vector(4 downto 0) := "01000";
    constant AMOMIN_FN5  : std_logic_vector(4 downto 0) := "10000";
    constant AMOMAX_FN5  : std_logic_vector(4 downto 0) := "10100";
    constant AMOMINU_FN5 : std_logic_vector(4 downto 0) := "11000";
    constant AMOMAXU_FN5 : std_logic_vector(4 downto 0) := "11100";
    constant CAS_FN5     : std_logic_vector(4 downto 0) := "00101";

    -- Wait on reservation set
    constant WRS_NTO_IMM12 : std_logic_vector(11 downto 0) := x"00D";
    constant WRS_STO_IMM12 : std_logic_vector(11 downto 0) := x"01D";

    -- Cache block zero
    constant CBO_FN3         : std_logic_vector(2 downto 0)  := "010";
    constant CBOZ_IMM12      : std_logic_vector(11 downto 0) := x"004";
    constant CBOZ_BLOCK_SIZE : natural                       := 64;
    constant CBOZ_WORDS      : natural                       := CBOZ_BLOCK_SIZE / 4;

    -- Compressed push, pop, move and table jump
    constant ZCM_SENTINEL_OP : std_logic_vector(6 downto 0) := "0101010";
    constant ZCM_SUB_PUSH    : std_logic_vector(2 downto 0) := "000";
    constant ZCM_SUB_POP     : std_logic_vector(2 downto 0) := "001";
    constant ZCM_SUB_POPRET  : std_logic_vector(2 downto 0) := "010";
    constant ZCM_SUB_POPRETZ : std_logic_vector(2 downto 0) := "011";
    constant ZCM_SUB_MVSA01  : std_logic_vector(2 downto 0) := "100";
    constant ZCM_SUB_MVA01S  : std_logic_vector(2 downto 0) := "101";
    constant ZCM_SUB_TABJUMP : std_logic_vector(2 downto 0) := "110";

    -- Address generation (Zba)
    constant ZBA_FN7    : std_logic_vector(6 downto 0) := "0010000";
    constant SH1ADD_FN3 : std_logic_vector(2 downto 0) := "010";
    constant SH2ADD_FN3 : std_logic_vector(2 downto 0) := "100";
    constant SH3ADD_FN3 : std_logic_vector(2 downto 0) := "110";

    -- Basic bit manipulation (Zbb)
    constant ANDN_FN7 : std_logic_vector(6 downto 0) := "0100000";
    constant ORN_FN7  : std_logic_vector(6 downto 0) := "0100000";
    constant XNOR_FN7 : std_logic_vector(6 downto 0) := "0100000";
    constant MIN_FN7  : std_logic_vector(6 downto 0) := "0000101";
    constant ROL_FN7  : std_logic_vector(6 downto 0) := "0110000";
    constant ROR_FN7  : std_logic_vector(6 downto 0) := "0110000";
    constant ZEXT_FN7 : std_logic_vector(6 downto 0) := "0000100";

    -- Basic bit manipulation, immediate and unary forms
    constant RORI_FN7     : std_logic_vector(6 downto 0)  := "0110000";
    constant SEXT_B_IMM12 : std_logic_vector(11 downto 0) := "011000000100";
    constant SEXT_H_IMM12 : std_logic_vector(11 downto 0) := "011000000101";
    constant CLZ_IMM12    : std_logic_vector(11 downto 0) := "011000000000";
    constant CTZ_IMM12    : std_logic_vector(11 downto 0) := "011000000001";
    constant CPOP_IMM12   : std_logic_vector(11 downto 0) := "011000000010";
    constant ORC_B_IMM12  : std_logic_vector(11 downto 0) := "001010000111";
    constant REV8_IMM12   : std_logic_vector(11 downto 0) := "011010011000";

    -- Single-bit operations (Zbs)
    constant BCLR_FN7 : std_logic_vector(6 downto 0) := "0100100";
    constant BEXT_FN7 : std_logic_vector(6 downto 0) := "0100100";
    constant BINV_FN7 : std_logic_vector(6 downto 0) := "0110100";
    constant BSET_FN7 : std_logic_vector(6 downto 0) := "0010100";

    -- Single-bit operations, immediate forms
    constant BCLRI_FN7 : std_logic_vector(6 downto 0) := "0100100";
    constant BEXTI_FN7 : std_logic_vector(6 downto 0) := "0100100";
    constant BINVI_FN7 : std_logic_vector(6 downto 0) := "0110100";
    constant BSETI_FN7 : std_logic_vector(6 downto 0) := "0010100";

    -- Carry-less multiply (Zbc)
    constant CLMUL_FN7  : std_logic_vector(6 downto 0) := "0000101";
    constant CLMULH_FN7 : std_logic_vector(6 downto 0) := "0000101";
    constant CLMULR_FN7 : std_logic_vector(6 downto 0) := "0000101";
    constant CLMUL_FN3  : std_logic_vector(2 downto 0) := "001";
    constant CLMULH_FN3 : std_logic_vector(2 downto 0) := "011";
    constant CLMULR_FN3 : std_logic_vector(2 downto 0) := "010";

    -- Bit manipulation for cryptography (Zbkb, Zbkx)
    constant PACK_FN7    : std_logic_vector(6 downto 0)  := "0000100";
    constant PACK_FN3    : std_logic_vector(2 downto 0)  := "100";
    constant PACKH_FN3   : std_logic_vector(2 downto 0)  := "111";
    constant BREV8_IMM12 : std_logic_vector(11 downto 0) := "011010000111";
    constant ZIP_IMM12   : std_logic_vector(11 downto 0) := "000010001111";
    constant UNZIP_IMM12 : std_logic_vector(11 downto 0) := "000010001111";
    constant XPERM_FN7   : std_logic_vector(6 downto 0)  := "0010100";
    constant XPERM8_FN3  : std_logic_vector(2 downto 0)  := "100";
    constant XPERM4_FN3  : std_logic_vector(2 downto 0)  := "010";

    -- Conditional zero (Zicond)
    constant ZICOND_FN7    : std_logic_vector(6 downto 0) := "0000111";
    constant CZERO_EQZ_FN3 : std_logic_vector(2 downto 0) := "101";
    constant CZERO_NEZ_FN3 : std_logic_vector(2 downto 0) := "111";

    -- AES and SHA-256
    constant AES_FN3          : std_logic_vector(2 downto 0)  := "000";
    constant AES32ESI_FN5     : std_logic_vector(4 downto 0)  := "10001";
    constant AES32ESMI_FN5    : std_logic_vector(4 downto 0)  := "10011";
    constant AES32DSI_FN5     : std_logic_vector(4 downto 0)  := "10101";
    constant AES32DSMI_FN5    : std_logic_vector(4 downto 0)  := "10111";
    constant SHA256_FN3       : std_logic_vector(2 downto 0)  := "001";
    constant SHA256_FN7       : std_logic_vector(6 downto 0)  := "0001000";
    constant SHA256SUM0_IMM12 : std_logic_vector(11 downto 0) := "000100000000";
    constant SHA256SUM1_IMM12 : std_logic_vector(11 downto 0) := "000100000001";
    constant SHA256SIG0_IMM12 : std_logic_vector(11 downto 0) := "000100000010";
    constant SHA256SIG1_IMM12 : std_logic_vector(11 downto 0) := "000100000011";

    -- SHA-512
    constant SHA512_FN3      : std_logic_vector(2 downto 0) := "000";
    constant SHA512SUM0R_FN7 : std_logic_vector(6 downto 0) := "0101000";
    constant SHA512SUM1R_FN7 : std_logic_vector(6 downto 0) := "0101001";
    constant SHA512SIG0L_FN7 : std_logic_vector(6 downto 0) := "0101010";
    constant SHA512SIG1L_FN7 : std_logic_vector(6 downto 0) := "0101011";
    constant SHA512SIG0H_FN7 : std_logic_vector(6 downto 0) := "0101110";
    constant SHA512SIG1H_FN7 : std_logic_vector(6 downto 0) := "0101111";

    -- CSR access
    constant CSRRW_FN3  : std_logic_vector(2 downto 0) := "001";
    constant CSRRS_FN3  : std_logic_vector(2 downto 0) := "010";
    constant CSRRC_FN3  : std_logic_vector(2 downto 0) := "011";
    constant CSRRWI_FN3 : std_logic_vector(2 downto 0) := "101";
    constant CSRRSI_FN3 : std_logic_vector(2 downto 0) := "110";
    constant CSRRCI_FN3 : std_logic_vector(2 downto 0) := "111";

    -- May-be operations (Zimop)
    constant MOP_FN3 : std_logic_vector(2 downto 0) := "100";

    -- === CSR addresses ===
    -- Machine information and counters
    constant CSR_MHARTID    : std_logic_vector(11 downto 0) := x"F14";
    constant CSR_MVENDORID  : std_logic_vector(11 downto 0) := x"F11";
    constant CSR_MARCHID    : std_logic_vector(11 downto 0) := x"F12";
    constant CSR_MIMPID     : std_logic_vector(11 downto 0) := x"F13";
    constant CSR_MCONFIGPTR : std_logic_vector(11 downto 0) := x"F15";
    constant CSR_MISA       : std_logic_vector(11 downto 0) := x"301";
    constant CSR_MCYCLE     : std_logic_vector(11 downto 0) := x"B00";
    constant CSR_MINSTRET   : std_logic_vector(11 downto 0) := x"B02";
    constant CSR_MCYCLEH    : std_logic_vector(11 downto 0) := x"B80";
    constant CSR_MINSTRETH  : std_logic_vector(11 downto 0) := x"B82";

    -- User-mode counters
    constant CSR_CYCLE    : std_logic_vector(11 downto 0) := x"C00";
    constant CSR_INSTRET  : std_logic_vector(11 downto 0) := x"C02";
    constant CSR_CYCLEH   : std_logic_vector(11 downto 0) := x"C80";
    constant CSR_INSTRETH : std_logic_vector(11 downto 0) := x"C82";

    -- Performance counters and counter control
    constant CSR_MCOUNTINHIBIT : std_logic_vector(11 downto 0) := x"320";
    constant CSR_MCOUNTEREN    : std_logic_vector(11 downto 0) := x"306";
    constant CSR_MHPMEVENT3    : std_logic_vector(11 downto 0) := x"323";
    constant CSR_MHPMEVENT4    : std_logic_vector(11 downto 0) := x"324";
    constant CSR_MHPMCOUNTER3  : std_logic_vector(11 downto 0) := x"B03";
    constant CSR_MHPMCOUNTER4  : std_logic_vector(11 downto 0) := x"B04";
    constant CSR_MHPMCOUNTER3H : std_logic_vector(11 downto 0) := x"B83";
    constant CSR_MHPMCOUNTER4H : std_logic_vector(11 downto 0) := x"B84";
    constant CSR_HPMCOUNTER3   : std_logic_vector(11 downto 0) := x"C03";
    constant CSR_HPMCOUNTER4   : std_logic_vector(11 downto 0) := x"C04";
    constant CSR_HPMCOUNTER3H  : std_logic_vector(11 downto 0) := x"C83";
    constant CSR_HPMCOUNTER4H  : std_logic_vector(11 downto 0) := x"C84";

    -- Table jump base
    constant CSR_JVT : std_logic_vector(11 downto 0) := x"017";

    -- Machine trap handling
    constant CSR_MSTATUS  : std_logic_vector(11 downto 0) := x"300";
    constant CSR_MSTATUSH : std_logic_vector(11 downto 0) := x"310";
    constant CSR_MTVEC    : std_logic_vector(11 downto 0) := x"305";
    constant CSR_MIE      : std_logic_vector(11 downto 0) := x"304";
    constant CSR_MIP      : std_logic_vector(11 downto 0) := x"344";
    constant CSR_MSCRATCH : std_logic_vector(11 downto 0) := x"340";
    constant CSR_MEPC     : std_logic_vector(11 downto 0) := x"341";
    constant CSR_MCAUSE   : std_logic_vector(11 downto 0) := x"342";
    constant CSR_MTVAL    : std_logic_vector(11 downto 0) := x"343";
    constant CSR_MTRAPCTL : std_logic_vector(11 downto 0) := x"7C0";

    -- Debug mode
    constant CSR_DCSR      : std_logic_vector(11 downto 0) := x"7B0";
    constant CSR_DPC       : std_logic_vector(11 downto 0) := x"7B1";
    constant CSR_DSCRATCH0 : std_logic_vector(11 downto 0) := x"7B2";
    constant CSR_DSCRATCH1 : std_logic_vector(11 downto 0) := x"7B3";

    -- Physical memory protection
    constant CSR_PMPCFG0   : std_logic_vector(11 downto 0) := x"3A0";
    constant CSR_PMPCFG1   : std_logic_vector(11 downto 0) := x"3A1";
    constant CSR_PMPCFG2   : std_logic_vector(11 downto 0) := x"3A2";
    constant CSR_PMPCFG3   : std_logic_vector(11 downto 0) := x"3A3";
    constant CSR_PMPADDR0  : std_logic_vector(11 downto 0) := x"3B0";
    constant CSR_PMPADDR1  : std_logic_vector(11 downto 0) := x"3B1";
    constant CSR_PMPADDR2  : std_logic_vector(11 downto 0) := x"3B2";
    constant CSR_PMPADDR3  : std_logic_vector(11 downto 0) := x"3B3";
    constant CSR_PMPADDR4  : std_logic_vector(11 downto 0) := x"3B4";
    constant CSR_PMPADDR5  : std_logic_vector(11 downto 0) := x"3B5";
    constant CSR_PMPADDR6  : std_logic_vector(11 downto 0) := x"3B6";
    constant CSR_PMPADDR7  : std_logic_vector(11 downto 0) := x"3B7";
    constant CSR_PMPADDR8  : std_logic_vector(11 downto 0) := x"3B8";
    constant CSR_PMPADDR9  : std_logic_vector(11 downto 0) := x"3B9";
    constant CSR_PMPADDR10 : std_logic_vector(11 downto 0) := x"3BA";
    constant CSR_PMPADDR11 : std_logic_vector(11 downto 0) := x"3BB";
    constant CSR_PMPADDR12 : std_logic_vector(11 downto 0) := x"3BC";
    constant CSR_PMPADDR13 : std_logic_vector(11 downto 0) := x"3BD";
    constant CSR_PMPADDR14 : std_logic_vector(11 downto 0) := x"3BE";
    constant CSR_PMPADDR15 : std_logic_vector(11 downto 0) := x"3BF";

    -- Address match modes of the memory protection
    constant PMP_A_TOR   : std_logic_vector(1 downto 0) := "01";
    constant PMP_A_NA4   : std_logic_vector(1 downto 0) := "10";
    constant PMP_A_NAPOT : std_logic_vector(1 downto 0) := "11";

    -- Privileged instructions
    constant PRIV_FN3     : std_logic_vector(2 downto 0)  := "000";
    constant ECALL_IMM12  : std_logic_vector(11 downto 0) := x"000";
    constant EBREAK_IMM12 : std_logic_vector(11 downto 0) := x"001";
    constant MRET_IMM12   : std_logic_vector(11 downto 0) := x"302";
    constant WFI_IMM12    : std_logic_vector(11 downto 0) := x"105";
    constant DRET_IMM12   : std_logic_vector(11 downto 0) := x"7B2";

    -- Floating-point status
    constant CSR_FFLAGS : std_logic_vector(11 downto 0) := x"001";
    constant CSR_FRM    : std_logic_vector(11 downto 0) := x"002";
    constant CSR_FCSR   : std_logic_vector(11 downto 0) := x"003";

    -- === Floating-point encodings ===
    -- Opcodes
    constant OPFP_OPCODE   : std_logic_vector(6 downto 0) := "1010011";
    constant FMADD_OPCODE  : std_logic_vector(6 downto 0) := "1000011";
    constant FMSUB_OPCODE  : std_logic_vector(6 downto 0) := "1000111";
    constant FNMSUB_OPCODE : std_logic_vector(6 downto 0) := "1001011";
    constant FNMADD_OPCODE : std_logic_vector(6 downto 0) := "1001111";

    -- Operations
    constant FADD_FN7    : std_logic_vector(6 downto 0) := "0000000";
    constant FSUB_FN7    : std_logic_vector(6 downto 0) := "0000100";
    constant FMUL_FN7    : std_logic_vector(6 downto 0) := "0001000";
    constant FDIV_FN7    : std_logic_vector(6 downto 0) := "0001100";
    constant FSQRT_FN7   : std_logic_vector(6 downto 0) := "0101100";
    constant FSGNJ_FN7   : std_logic_vector(6 downto 0) := "0010000";
    constant FMINMAX_FN7 : std_logic_vector(6 downto 0) := "0010100";
    constant FCMP_FN7    : std_logic_vector(6 downto 0) := "1010000";
    constant FCVTW_FN7   : std_logic_vector(6 downto 0) := "1100000";
    constant FCVTS_FN7   : std_logic_vector(6 downto 0) := "1101000";
    constant FCLASS_FN7  : std_logic_vector(6 downto 0) := "1110000";

    -- Signed or unsigned integer conversion
    constant FP_RS2_W  : std_logic_vector(4 downto 0) := "00000";
    constant FP_RS2_WU : std_logic_vector(4 downto 0) := "00001";

    -- Dynamic rounding mode
    constant FRM_DYN : std_logic_vector(2 downto 0) := "111";

    -- Internal codes of the multicycle operations
    constant FPOP_FADD      : std_logic_vector(3 downto 0) := "0000";
    constant FPOP_FSUB      : std_logic_vector(3 downto 0) := "0001";
    constant FPOP_FMUL      : std_logic_vector(3 downto 0) := "0010";
    constant FPOP_FDIV      : std_logic_vector(3 downto 0) := "0011";
    constant FPOP_FSQRT     : std_logic_vector(3 downto 0) := "0100";
    constant FPOP_FMADD     : std_logic_vector(3 downto 0) := "0101";
    constant FPOP_FMSUB     : std_logic_vector(3 downto 0) := "0110";
    constant FPOP_FNMSUB    : std_logic_vector(3 downto 0) := "0111";
    constant FPOP_FNMADD    : std_logic_vector(3 downto 0) := "1000";
    constant FPOP_FCVT_W_S  : std_logic_vector(3 downto 0) := "1001";
    constant FPOP_FCVT_WU_S : std_logic_vector(3 downto 0) := "1010";
    constant FPOP_FCVT_S_W  : std_logic_vector(3 downto 0) := "1011";
    constant FPOP_FCVT_S_WU : std_logic_vector(3 downto 0) := "1100";

    -- Internal codes of the single-cycle operations
    constant FPSOP_FSGNJ  : std_logic_vector(3 downto 0) := "0000";
    constant FPSOP_FSGNJN : std_logic_vector(3 downto 0) := "0001";
    constant FPSOP_FSGNJX : std_logic_vector(3 downto 0) := "0010";
    constant FPSOP_FEQ    : std_logic_vector(3 downto 0) := "0011";
    constant FPSOP_FLT    : std_logic_vector(3 downto 0) := "0100";
    constant FPSOP_FLE    : std_logic_vector(3 downto 0) := "0101";
    constant FPSOP_FMIN   : std_logic_vector(3 downto 0) := "0110";
    constant FPSOP_FMAX   : std_logic_vector(3 downto 0) := "0111";
    constant FPSOP_FCLASS : std_logic_vector(3 downto 0) := "1000";

    -- Result select for floating-point results
    constant RSRC_FP_SINGLE : std_logic_vector(2 downto 0) := "110";
    constant RSRC_FP_MULTI  : std_logic_vector(2 downto 0) := "111";

    -- === Peripheral and pad levels ===
    -- Default I2C slave addresses
    constant i2c0_default_SAD : std_logic_vector(6 downto 0) := "1111001";
    constant i2c1_default_SAD : std_logic_vector(6 downto 0) := "0100011";

    -- Memory enable levels
    constant mem_assert   : std_logic := '0';
    constant mem_deassert : std_logic := '1';

    -- Pad direction and pull levels
    constant PAD_DIR_INPUT_LEVEL   : std_logic := '1';
    constant PAD_DIR_OUTPUT_LEVEL  : std_logic := '0';
    constant PAD_REN_ENABLE_LEVEL  : std_logic := '0';
    constant PAD_REN_DISABLE_LEVEL : std_logic := '1';

    -- === Function declarations ===
    function ceil_log2(value : positive) return natural;
    function int2slv(
        x        : integer;
        num_bits : integer) return std_logic_vector;
    function uint2slv(
        x        : integer;
        num_bits : integer) return std_logic_vector;
    function slv2int(x : slv) return integer;
    function slv2uint(x : slv) return integer;
    function bool2sl(x : boolean) return sl;
    function or_reduct(x : slv) return sl;
    function and_reduct(x : slv) return sl;
    function reverse_slv_order(x : slv) return slv;
    function pad(v : slv) return word;
    function odd_parity(v : slv) return sl;
    function count_ones(v : slv) return integer;
    function bit_run(
        hi : integer;
        lo : integer) return word;
    function zero_table(rows : natural) return word_array;
end constants;

package body constants is
    -- === Function bodies ===
    -- Number of bits that can count the given values
    function ceil_log2(value : positive) return natural is
        variable result : natural := 0;
    begin
        while value > 2**result loop
            result := result + 1;
        end loop;
        return result;
    end function ceil_log2;

    -- Signed integer to vector
    function int2slv(
        x        : integer;
        num_bits : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_signed(x, num_bits));
    end int2slv;

    -- Unsigned integer to vector
    function uint2slv(
        x        : integer;
        num_bits : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(x, num_bits));
    end uint2slv;

    -- Vector to signed integer
    function slv2int(x : slv) return integer is
    begin
        return to_integer(signed(x));
    end slv2int;

    -- Vector to unsigned integer
    function slv2uint(x : slv) return integer is
    begin
        return to_integer(unsigned(x));
    end slv2uint;

    -- Boolean to bit
    function bool2sl(x : boolean) return sl is
    begin
        if x then
            return '1';
        end if;
        return '0';
    end bool2sl;

    -- OR of all bits
    function or_reduct(x : slv) return sl is
        variable ret_val : sl := '0';
    begin
        for i in x'range loop
            ret_val := ret_val or x(i);
        end loop;
        return ret_val;
    end or_reduct;

    -- AND of all bits
    function and_reduct(x : slv) return sl is
        variable ret_val : sl := '1';
    begin
        for i in x'range loop
            ret_val := ret_val and x(i);
        end loop;
        return ret_val;
    end and_reduct;

    -- Reverses the bit order
    function reverse_slv_order(x : slv) return slv is
        variable result : slv(x'high downto x'low);
    begin
        for index in x'high downto x'low loop
            result(index) := x(x'high - index);
        end loop;
        return result;
    end reverse_slv_order;

    -- Extends a vector to a word with zeros
    function pad(v : slv) return word is
    begin
        return slv(resize(unsigned(v), 32));
    end pad;

    -- Odd parity bit
    function odd_parity(v : slv) return sl is
        variable p : sl := '1';
    begin
        for i in v'range loop
            p := p xor v(i);
        end loop;
        return p;
    end odd_parity;

    -- Number of ones
    function count_ones(v : slv) return integer is
        variable count : integer := 0;
    begin
        for i in v'range loop
            if v(i) = '1' then
                count := count + 1;
            end if;
        end loop;
        return count;
    end count_ones;

    -- Bits hi downto lo; zero when the range is empty.
    function bit_run(
        hi : integer;
        lo : integer) return word is
        variable r : word := (others => '0');
    begin
        for b in 0 to 31 loop
            if b >= lo and b <= hi then
                r(b) := '1';
            end if;
        end loop;
        return r;
    end bit_run;

    -- Table of zero words
    function zero_table(rows : natural) return word_array is
        variable r : word_array(0 to rows - 1) := (others => (others => '0'));
    begin
        return r;
    end zero_table;
end constants;
