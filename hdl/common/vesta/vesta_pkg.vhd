-- VestaRV: state type and optional components of the core
library IEEE;
use IEEE.std_logic_1164.all;
use work.constants.all;

package vesta_pkg is
    -- === State type ===
    -- vesta_tracer mirrors this order positionally: append new states at the tail, never insert or reorder.
    type cpu_state is (
        INITIALIZE,
        SLEEPING,
        EXECUTE,
        MEMORY_WAIT,
        DIV_WAIT,
        DIV_DONE,
        FPU_FETCH3,
        FPU_WAIT,
        FPU_DONE,
        IRQ_SV,
        IRQ_REST,
        IRQ_JUMP,
        TRAP_STATE,
        MTRAP_SV,
        MTRAP_JUMP,
        MTRAP_RET,
        AMO_READ,
        AMO_WRITEBACK,
        AMO_COMPUTE,
        AMO_WRITE,
        AMO_COMPLETE,
        LR_READ,
        SC_CHECK,
        FENCE_WAIT,
        PAUSE_WAIT,
        WRS_WAIT,
        CBOZ_WRITE,
        CBOZ_GAP,
        ZCM_PUSH_ST,
        ZCM_PUSH_GAP,
        ZCM_POP_LD,
        ZCM_POP_WB,
        ZCM_A0Z,
        ZCM_SP_COMMIT,
        ZCM_RET,
        ZCM_MV1,
        ZCM_MV2,
        ZCM_JT_LD,
        ZCM_JT_WB,
        DBG_SV,
        DBG_JUMP,
        DBG_RET
    );

    -- === Components ===
    -- Component, not entity, instantiation: some file lists omit these units, which would stop analysis.
    component pmp_unit
        generic (
            ENABLE_PMP  : boolean := false;
            PMP_ENTRIES : integer := 16
        );
        port (
            pmp_cfg_flat  : in  std_logic_vector(127 downto 0);
            pmp_addr_flat : in  std_logic_vector(479 downto 0);
            f_addr        : in  std_logic_vector(31 downto 0);
            f_priv_m      : in  std_logic;
            f_grant       : out std_logic;
            d_addr        : in  std_logic_vector(31 downto 0);
            d_priv_m      : in  std_logic;
            d_read        : in  std_logic;
            d_write       : in  std_logic;
            d_grant       : out std_logic
        );
    end component;

    -- Retire-event tracer
    component vesta_tracer
        generic (
            TRACE_FILE        : string  := "vesta_trace";
            ENABLE_PMP        : boolean := false;
            ENABLE_COMPRESSED : boolean := true;
            TRAPSTORE_LIMIT   : natural := 8;
            STATE_COUNT       : natural := 0
        );
        port (
            clk_cpu          : in std_logic;
            resetn           : in std_logic;
            hart_id          : in std_logic_vector(XLEN-1 downto 0);
            state            : in natural;
            next_state       : in natural;
            pc               : in std_logic_vector(XLEN-1 downto 0);
            instr            : in std_logic_vector(ILEN-1 downto 0);
            instr_curr       : in std_logic_vector(ILEN-1 downto 0);
            instr_lower_half : in std_logic_vector(15 downto 0);
            quadrant_upper   : in std_logic_vector(1 downto 0);
            quadrant_lower   : in std_logic_vector(1 downto 0);
            repeat_if        : in std_logic;
            reg_write        : in std_logic;
            rd_addr          : in std_logic_vector(4 downto 0);
            rd_data          : in std_logic_vector(XLEN-1 downto 0);
            sp_write_en      : in std_logic;
            sp_write_data    : in std_logic_vector(XLEN-1 downto 0);
            stack_pointer    : in std_logic_vector(XLEN-1 downto 0);
            data_addr        : in std_logic_vector(XLEN-1 downto 0);
            wen              : in std_logic_vector(XLEN_BYTES-1 downto 0);
            write_data       : in std_logic_vector(XLEN-1 downto 0);
            mem_access_instr : in std_logic;
            funct3           : in std_logic_vector(2 downto 0);
            sc_fail_ext      : in std_logic := '0';
            csr_addr         : in std_logic_vector(11 downto 0);
            csr_commit_we    : in std_logic;
            csr_commit_val   : in std_logic_vector(XLEN-1 downto 0);
            mstatus_value    : in std_logic_vector(XLEN-1 downto 0);
            fflags_value     : in std_logic_vector(XLEN-1 downto 0);
            fp_flags_we      : in std_logic := '0';
            fp_flags_val     : in std_logic_vector(4 downto 0) := (others => '0');
            trap             : in std_logic;
            ecall_op         : in std_logic;
            ebreak_op        : in std_logic;
            mret_op          : in std_logic;
            isr_ret          : in std_logic;
            pmp_f_deny_r     : in std_logic;
            d_fault          : in std_logic;
            trap_pc_val      : in std_logic_vector(XLEN-1 downto 0);
            trap_cause_val   : in std_logic_vector(XLEN-1 downto 0);
            trap_value_val   : in std_logic_vector(XLEN-1 downto 0);
            mtrap_disp_int   : in std_logic;
            mtrap_disp_code  : in std_logic_vector(3 downto 0);
            ivt_entry        : in std_logic_vector(XLEN-1 downto 0)
        );
    end component;
end package;
