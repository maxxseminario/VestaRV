-- VestaRV: core control unit
-- Wraps maindec and branch_valid.
library IEEE;
use IEEE.std_logic_1164.all;
use work.constants.all;

entity controller is
    generic (
        isa : isa_t
    );
    port(
        resetn           : in  std_logic;

        -- Instruction fields and address offset
        op               : in  std_logic_vector(6 downto 0);
        funct3           : in  std_logic_vector(2 downto 0);
        funct7           : in  std_logic_vector(6 downto 0);
        imm12            : in  std_logic_vector(11 downto 0);
        mask             : in  std_logic_vector(1 downto 0);

        -- ALU zero flag
        Zero             : in  std_logic;

        -- Datapath and memory controls
        result_src       : out std_logic_vector(2 downto 0);
        WEN              : out std_logic_vector(XLEN_BYTES-1 downto 0);
        pc_src           : out std_logic;
        ALU_src          : out std_logic;
        div_op           : out std_logic;
        reg_write        : out std_logic;
        jump             : out std_logic;
        jalr             : out std_logic;
        imm_src          : out std_logic_vector(2 downto 0);
        alu_control      : out std_logic_vector(6 downto 0);
        mem_access_instr : out std_logic;

        -- Sleep, wait and interrupt return
        sleep_rq         : out std_logic;
        wake_rq          : out std_logic;
        wrs_op           : out std_logic;
        wrs_sto          : out std_logic;
        isr_ret          : out std_logic;

        -- Privileged instructions
        ecall_op         : out std_logic;
        ebreak_op        : out std_logic;
        mret_op          : out std_logic;
        wfi_op           : out std_logic;
        dret_op          : out std_logic;

        debug_mode       : in  std_logic := '0';

        -- Privilege state
        priv_m           : in  std_logic := '1';
        status_tw        : in  std_logic := '0';
        mcounteren_bits  : in  std_logic_vector(4 downto 0) := "00000";

        csr_rs1_zero     : in  std_logic := '1';

        rs2_zero         : in  std_logic := '0';

        -- Atomic, fence and sequenced operations
        amo_op           : out std_logic;
        lr_op            : out std_logic;
        sc_op            : out std_logic;
        fence_op         : out std_logic;
        cboz_op          : out std_logic;
        zcm_op           : out std_logic;
        pause_hint       : out std_logic;

        -- CSR access
        csr_op           : out STD_LOGIC_VECTOR(2 downto 0);
        csr_valid        : out std_logic;

        -- Floating point
        is_fp_singlecycle : out std_logic;
        is_fp_multicycle  : out std_logic;
        is_fp_fma         : out std_logic;
        frm_valid         : in  std_logic := '1';

        -- Illegal instruction
        trap             : out std_logic
    );
end controller;

architecture struct of controller is
    -- === Signal declarations ===
    signal branch         : std_logic;
    signal brnch_cond_met : std_logic;

begin

    -- === Decoders ===
    -- Main instruction decoder
    md: entity work.maindec
        generic map (isa => isa)
        port map(
            resetn           => resetn,
            op               => op,
            funct3           => funct3,
            funct7           => funct7,
            mask             => mask,
            imm12            => imm12,

            result_src       => result_src,
            WEN              => WEN,
            branch           => branch,
            ALU_src          => ALU_src,
            div_op           => div_op,
            reg_write        => reg_write,
            jump             => jump,
            jalr             => jalr,
            imm_src          => imm_src,
            alu_control      => alu_control,
            mem_access_instr => mem_access_instr,

            isr_ret          => isr_ret,
            sleep_rq         => sleep_rq,
            wake_rq          => wake_rq,
            ecall_op         => ecall_op,
            ebreak_op        => ebreak_op,
            mret_op          => mret_op,
            wfi_op           => wfi_op,
            dret_op          => dret_op,
            debug_mode       => debug_mode,
            priv_m           => priv_m,
            status_tw        => status_tw,
            mcounteren_bits  => mcounteren_bits,
            csr_rs1_zero     => csr_rs1_zero,
            rs2_zero         => rs2_zero,
            wrs_op           => wrs_op,
            wrs_sto          => wrs_sto,

            amo_op           => amo_op,
            lr_op            => lr_op,
            sc_op            => sc_op,
            fence_op         => fence_op,
            cboz_op          => cboz_op,
            zcm_op           => zcm_op,
            pause_hint       => pause_hint,

            csr_op           => csr_op,
            csr_valid        => csr_valid,

            is_fp_singlecycle => is_fp_singlecycle,
            is_fp_multicycle  => is_fp_multicycle,
            is_fp_fma         => is_fp_fma,
            frm_valid         => frm_valid,

            trap             => trap
        );

    -- Branch condition
    bval: entity work.branch_valid
        port map(
            Zero           => Zero,
            funct3         => funct3,
            brnch_cond_met => brnch_cond_met
        );

    -- Leave the sequential path on a taken branch or any jump
    pc_src <= (branch and brnch_cond_met) or jump;

end struct;
