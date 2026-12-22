-- VestaRV: the RV32 core
-- Multi-cycle FSM, unified instruction/data bus, optional M/A/C/Zb, privileged and debug extensions.
-- read_data doubles as the instruction during decode, so no combinational mux may be keyed off an address decode of it.
library IEEE;
use IEEE.std_logic_1164.all;
use work.constants.all;
use work.MemoryMap.all;
use IEEE.NUMERIC_STD.all;

entity vesta is
    generic (
        PC_RST_VAL : std_logic_vector(XLEN-1 downto 0) := (others => '0');
        NUM_IRQS   : natural := 16;

        ENABLE_MUL        : boolean := true;
        ENABLE_DIV        : boolean := true;
        ENABLE_ATOMICS    : boolean := true;
        ENABLE_COMPRESSED : boolean := true;
        ENABLE_BITMANIP   : boolean := true;
        ENABLE_IF_AHEAD   : boolean := false;
        ENABLE_ZICOND     : boolean := false;
        ENABLE_ZCB        : boolean := false;
        ENABLE_ZIMOP      : boolean := false;
        ENABLE_ZIHINT     : boolean := false;
        ENABLE_ZIHPM      : boolean := false;
        ENABLE_ZAWRS      : boolean := false;
        ENABLE_ZABHA      : boolean := false;
        ENABLE_ZACAS      : boolean := false;
        ENABLE_ZICBOZ     : boolean := false;
        ENABLE_ZCMP       : boolean := false;
        ENABLE_ZCMT       : boolean := false;
        ENABLE_ZBKB       : boolean := false;
        ENABLE_ZBKC       : boolean := false;
        ENABLE_ZBKX       : boolean := false;
        ENABLE_ZKN        : boolean := false;
        ENABLE_ZFINX      : boolean := false;
        ENABLE_TRAPCSR    : boolean := false;
        ENABLE_UMODE      : boolean := false;
        ENABLE_PMP        : boolean := false;
        PMP_ENTRIES       : integer := 16;
        ENABLE_DEBUG      : boolean := false;
        DEBUG_ENTRY_ADDR  : std_logic_vector(XLEN-1 downto 0) := x"00010780";
        TRACE_ENABLE      : boolean := false;
        TRACE_FILE        : string  := "vesta_trace"
    );
    port (
        clk        : in  std_logic;
        resetn     : in  std_logic;
        sleep      : in  std_logic;
        clk_cpu    : out std_logic;

        hart_id    : in  std_logic_vector(XLEN-1 downto 0) := (others => '0');

        data_addr  : out std_logic_vector(XLEN-1 downto 0);
        wen        : out std_logic_vector(XLEN_BYTES-1 downto 0);
        write_data : out std_logic_vector(XLEN-1 downto 0);
        read_data  : in  std_logic_vector(XLEN-1 downto 0);
        mask       : in  std_logic_vector(1 downto 0);
        mem_ready  : in  std_logic := '1';

        lr_sc_bus   : out std_logic_vector(1 downto 0);
        sc_fail_ext : in  std_logic := '0';

        resv_valid_ext : in  std_logic := '1';

        amo_lock    : out std_logic;

        irq_vector   : in  std_logic_vector(NUM_IRQS-1 downto 0);
        irq_priority : in  std_logic_vector(NUM_IRQS-1 downto 0);
        irq_en       : in  std_logic_vector(NUM_IRQS-1 downto 0);
        irq_recursion_en : in std_logic;
        isr_ret      : out std_logic;

        dbg_haltreq      : in  std_logic := '0';
        dbg_resethaltreq : in  std_logic := '0';
        dbg_halted       : out std_logic;

        trap_flag      : out std_logic;

        a0           : out std_logic_vector(XLEN-1 downto 0)
    );
end entity;

architecture struct of vesta is
    constant isa : isa_t := (
        mul        => ENABLE_MUL,
        div        => ENABLE_DIV,
        atomics    => ENABLE_ATOMICS,
        compressed => ENABLE_COMPRESSED,
        bitmanip   => ENABLE_BITMANIP,
        zicond     => ENABLE_ZICOND,
        zcb        => ENABLE_ZCB,
        zimop      => ENABLE_ZIMOP,
        zihint     => ENABLE_ZIHINT,
        zihpm      => ENABLE_ZIHPM,
        zawrs      => ENABLE_ZAWRS,
        zabha      => ENABLE_ZABHA,
        zacas      => ENABLE_ZACAS,
        zicboz     => ENABLE_ZICBOZ,
        zcmp       => ENABLE_ZCMP,
        zcmt       => ENABLE_ZCMT,
        zbkb       => ENABLE_ZBKB,
        zbkc       => ENABLE_ZBKC,
        zbkx       => ENABLE_ZBKX,
        zkn        => ENABLE_ZKN,
        zfinx      => ENABLE_ZFINX,
        trapcsr    => ENABLE_TRAPCSR,
        umode      => ENABLE_UMODE,
        pmp        => ENABLE_PMP,
        debug      => ENABLE_DEBUG
    );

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

    -- vesta_tracer mirrors this order positionally: append new states at the tail, never insert or reorder.
    type cpu_state is (
        INITIALIZE, SLEEPING, EXECUTE, MEMORY_WAIT, DIV_WAIT, DIV_DONE,
        FPU_FETCH3, FPU_WAIT, FPU_DONE,
        IRQ_SV, IRQ_REST, IRQ_JUMP, TRAP_STATE,
        MTRAP_SV, MTRAP_JUMP, MTRAP_RET,
        AMO_READ, AMO_WRITEBACK, AMO_COMPUTE, AMO_WRITE, AMO_COMPLETE,
        LR_READ, SC_CHECK, FENCE_WAIT, PAUSE_WAIT, WRS_WAIT,
        CBOZ_WRITE, CBOZ_GAP,
        ZCM_PUSH_ST, ZCM_PUSH_GAP, ZCM_POP_LD, ZCM_POP_WB, ZCM_A0Z, ZCM_SP_COMMIT,
        ZCM_RET, ZCM_MV1, ZCM_MV2, ZCM_JT_LD, ZCM_JT_WB,
        DBG_SV, DBG_JUMP, DBG_RET
    );
    signal current_state, next_state : cpu_state;

    -- Commits a state may make; verification/formal parses the tables, so keep one row per line.
    signal ci_rd_commit, ci_sp_commit, ci_pc_advance : std_logic;
    signal ci_st_lanes : std_logic_vector(3 downto 0);

    type commit_perm_t is array (cpu_state) of std_logic;
    type lanes_perm_t  is array (cpu_state) of std_logic_vector(3 downto 0);

    constant rd_commit_allowed : commit_perm_t := (
        EXECUTE       => '1',
        INITIALIZE    => '1',
        MEMORY_WAIT   => '1',
        DIV_DONE      => '1',
        FPU_DONE      => '1',
        AMO_WRITEBACK => '1',
        LR_READ       => '1',
        SC_CHECK      => '1',
        ZCM_POP_WB    => '1',
        ZCM_A0Z       => '1',
        ZCM_MV1       => '1',
        ZCM_MV2       => '1',
        ZCM_JT_WB     => '1',
        others        => '0');

    constant sp_commit_allowed : commit_perm_t := (
        IRQ_SV        => '1',
        IRQ_REST      => '1',
        ZCM_SP_COMMIT => '1',
        others        => '0');

    constant st_commit_allowed : lanes_perm_t := (
        EXECUTE       => "1111",
        INITIALIZE    => "1111",
        AMO_WRITE     => "1111",
        SC_CHECK      => "1111",
        CBOZ_WRITE    => "1111",
        ZCM_PUSH_ST   => "1111",
        IRQ_SV        => "1111",
        others        => "0000");

    signal pc, pc_next, pc_next_trad, pc_next_reg, pc_next_trad_reg : std_logic_vector(XLEN-1 downto 0);
    signal pc_plus_2, pc_plus_4, pc_link, pc_target                 : std_logic_vector(XLEN-1 downto 0);
    signal pc_en, pc_src : std_logic;

    signal instr, instr_curr, instr_curr_prev, instr_decomp, instr_to_decomp : std_logic_vector(ILEN-1 downto 0);
    signal instr_lower_half : std_logic_vector(15 downto 0);
    signal opcode           : std_logic_vector(6 downto 0);
    signal funct3           : std_logic_vector(2 downto 0);

    signal quadrant_upper, quadrant_lower : std_logic_vector(1 downto 0);
    signal repeat_if, repeat_if_req, clr_repeat_if, ltch_lh_inst : std_logic;
    signal if_ahead, if_ahead_req         : std_logic;
    signal fetch_addr, if_ahead_addr      : std_logic_vector(XLEN-1 downto 0);
    signal split_ready, fetch_bubble, instr_is_32 : std_logic;
    signal is_compressed : std_logic;

    signal ALU_src, jalr, Zero, trap            : std_logic;
    signal result_src, dp_result_src, imm_src   : std_logic_vector(2 downto 0);
    signal alu_control, alu_control_dp          : std_logic_vector(6 downto 0);
    signal wen_controller                       : std_logic_vector(XLEN_BYTES-1 downto 0);
    signal st_lanes_dec                         : std_logic;
    signal mem_access_controller, mem_access_instr : std_logic;
    signal reg_write_ctrl, reg_write_dp         : std_logic;
    signal ALU_result, ALU_result_base, rs1_value, write_data_dp : std_logic_vector(XLEN-1 downto 0);
    signal alu_done, is_div_op, div_start, div_dispatch : std_logic;

    signal is_fp_singlecycle, is_fp_multicycle, is_fp_fma    : std_logic;
    signal fpu_start, fpu_done_sig, fp_op_latch, fp_fetch3   : std_logic;
    signal frm_value    : std_logic_vector(2 downto 0);
    signal frm_valid    : std_logic;
    signal fp_flags     : std_logic_vector(4 downto 0);
    signal fp_flags_we  : std_logic;

    signal sp_write_data, stack_pointer : std_logic_vector(XLEN-1 downto 0);
    signal sp_write_en  : std_logic;

    signal irq_save, irq_save_raw, irq_save_ack : std_logic;
    signal irq_restore, irq_restore_ack, irq_active           : std_logic;
    signal ivt_entry    : std_logic_vector(XLEN-1 downto 0);
    signal irq_en_eff   : std_logic_vector(NUM_IRQS-1 downto 0);
    signal stall_r      : std_logic := '0';

    signal en_clk_cpu, sleep_rq, wake_rq, sleep_cpu : std_logic;
    signal wfi_op, wfi_slept, wfi_enter, std_wfi_pend, std_wfi_wake : std_logic;

    constant WRS_TIMEOUT_CYCLES : integer := 1024;
    signal wrs_op, wrs_sto, wrs_is_sto             : std_logic;
    signal wrs_int_pending, wrs_timeout, wrs_wake  : std_logic;
    signal wrs_cnt      : integer range 0 to WRS_TIMEOUT_CYCLES;

    signal fence_op, pause_hint : std_logic;
    signal pause_cnt    : natural range 0 to 1023 := 0;

    signal amo_op, lr_op, sc_op : std_logic;
    signal amo_phase    : std_logic_vector(2 downto 0);
    signal amo_write_data, amo_write_data_steered : std_logic_vector(XLEN-1 downto 0);
    signal amo_wen      : std_logic_vector(XLEN_BYTES-1 downto 0);
    signal amo_addr_low : std_logic_vector(1 downto 0);
    signal cas_op, cas_match_reg : std_logic;
    signal reservation_valid     : std_logic;
    signal reservation_addr      : std_logic_vector(XLEN-1 downto 0);
    signal sc_local_ok           : std_logic;

    signal cboz_op      : std_logic;
    signal cboz_base, cboz_zero_addr : std_logic_vector(31 downto 0);
    signal cboz_idx     : integer range 0 to CBOZ_WORDS-1;

    constant ENABLE_ZCM : boolean := ENABLE_ZCMP or ENABLE_ZCMT;
    signal zcm_op       : std_logic;
    signal zcm_subop_r  : std_logic_vector(2 downto 0);
    signal zcm_i16_r    : std_logic_vector(15 downto 0);
    signal zcm_idx      : integer range 0 to 12;
    signal zcm_rlist    : std_logic_vector(3 downto 0);
    signal zcm_index    : std_logic_vector(7 downto 0);
    signal zcm_nregs_val    : integer range 1 to 13;
    signal zcm_stackadj_val : integer range 0 to 112;
    signal zcm_sp0, zcm_high_addr, zcm_mem_addr, zcm_final_sp, zcm_jt_addr, jvt_value : std_logic_vector(31 downto 0);
    signal zcm_is_push, zcm_is_popfam, zcm_is_popret, zcm_is_popretz, zcm_is_mvsa, zcm_is_mva : std_logic;
    signal zcm_reg_idx, zcm_rs_addr, zcm_rd_addr : std_logic_vector(4 downto 0);
    signal zcm_jt_link, zcm_rs_sel, zcm_rd_sel, zcm_move_sel, zcm_loadwb_sel : std_logic;

    signal csr_addr     : std_logic_vector(11 downto 0);
    signal csr_rdata, csr_wdata : std_logic_vector(XLEN-1 downto 0);
    signal csr_op       : std_logic_vector(2 downto 0);
    signal csr_valid, csr_valid_eff, csr_rs1_zero, rs2_zero : std_logic;

    signal retire_now, retire_wfi_armed, inst_retired : std_logic;
    signal hpm_ev_stall, hpm_ev_sleep, hpm_ev_trap    : std_logic;

    signal ecall_op, ebreak_op, mret_op                 : std_logic;
    signal trap_irq_msip, trap_irq_mtip, trap_irq_meip  : std_logic;
    signal trap_mtvec_value, trap_mepc_value            : std_logic_vector(XLEN-1 downto 0);
    signal trap_mstatus_mie, trap_legacy_mode           : std_logic;
    signal trap_mie_bits    : std_logic_vector(2 downto 0);
    signal trap_priv_mode, trap_status_tw               : std_logic;
    signal trap_mcounteren  : std_logic_vector(4 downto 0);
    signal std_mode, std_irq_take                       : std_logic;
    signal mtrap_disp_int, mtrap_cause_int              : std_logic;
    signal mtrap_disp_code, mtrap_cause_code            : std_logic_vector(3 downto 0);
    signal mtrap_disp_val, mtrap_val_r                  : std_logic_vector(XLEN-1 downto 0);
    signal trap_pc_val, trap_cause_val, trap_value_val  : std_logic_vector(XLEN-1 downto 0);
    signal mtrap_sv_lvl, mtrap_sv_d, mtrap_ret_lvl, mtrap_ret_d : std_logic;
    signal trap_entry_we_sig, mret_we_sig               : std_logic;
    signal trap_entry_seq, dec_squash, dec_dispatch, isr_ret_eff : std_logic;
    constant MTRAP_RSVD27   : std_logic_vector(26 downto 0) := (others => '0');

    signal debug_mode, dcsr_ebreakm, dcsr_ebreaku, dcsr_step, dret_op : std_logic;
    signal dbg_halt_take, dbg_step_take, dbg_ebreak_take, dbg_exc_take : std_logic;
    signal dbg_req_mask, dbg_haltreq_eff, dbg_rsthalt_r, dbg_rst_armed, dbg_step_armed : std_logic;
    signal dbg_disp_cause, dbg_cause_r  : std_logic_vector(2 downto 0);
    signal dbg_dpc_value, dbg_pc_val    : std_logic_vector(XLEN-1 downto 0);
    signal dbg_sv_lvl, dbg_sv_d, dbg_ret_lvl, dbg_ret_d : std_logic;
    signal dbg_entry_we_sig, dbg_ret_we_sig             : std_logic;

    signal pmp_cfg_flat_sig     : std_logic_vector(127 downto 0);
    signal pmp_addr_flat_sig    : std_logic_vector(479 downto 0);
    signal eff_data_priv_m, mret_priv_m, pmp_f_priv     : std_logic;
    signal pmp_f_grant, pmp_f_deny, pmp_f_deny_r        : std_logic;
    signal pmp_if_squash, pmp_if_park                   : std_logic;
    signal pmp_f_addr_r, pmp_d_addr                     : std_logic_vector(XLEN-1 downto 0);
    signal pmp_d_grant, pmp_d_rd, pmp_d_wr, pmp_d_active, pmp_d_st_class : std_logic;
    signal pmp_d_deny, mis_d_fault, d_fault             : std_logic;

    signal trc_rd_addr      : std_logic_vector(4 downto 0);
    signal csr_commit_we    : std_logic;
    signal trc_rd_data, csr_commit_val, mstatus_value, fflags_value : std_logic_vector(XLEN-1 downto 0);

    function holds_instr(s : cpu_state) return boolean is
    begin
        case s is
            when MEMORY_WAIT | DIV_WAIT | DIV_DONE | FPU_FETCH3 | FPU_WAIT | SLEEPING |
                 MTRAP_SV | MTRAP_JUMP | MTRAP_RET | IRQ_REST |
                 AMO_READ | AMO_WRITEBACK | AMO_COMPUTE | AMO_WRITE | AMO_COMPLETE | LR_READ | SC_CHECK |
                 CBOZ_WRITE | CBOZ_GAP |
                 ZCM_PUSH_ST | ZCM_PUSH_GAP | ZCM_POP_LD | ZCM_POP_WB | ZCM_A0Z | ZCM_SP_COMMIT |
                 ZCM_RET | ZCM_MV1 | ZCM_MV2 | ZCM_JT_LD | ZCM_JT_WB =>
                return true;
            when others =>
                return false;
        end case;
    end function;

    function zcm_reg_at(p : integer) return std_logic_vector is
    begin
        case p is
            when 0      => return "00001";
            when 1      => return "01000";
            when 2      => return "01001";
            when others => return std_logic_vector(to_unsigned(15 + p, 5));
        end case;
    end function;

    function zcm_sreg_x(s : std_logic_vector(2 downto 0)) return std_logic_vector is
        variable si : integer;
    begin
        si := to_integer(unsigned(s));
        if si < 2 then
            return std_logic_vector(to_unsigned(8 + si, 5));
        else
            return std_logic_vector(to_unsigned(16 + si, 5));
        end if;
    end function;

    function zcm_nregs(rlist : std_logic_vector(3 downto 0)) return integer is
        variable r : integer;
    begin
        r := to_integer(unsigned(rlist));
        if r = 15 then
            return 13;
        elsif r < 4 then
            return 1;
        else
            return r - 3;
        end if;
    end function;

    function zcm_stackadj(rlist : std_logic_vector(3 downto 0);
                          spimm : std_logic_vector(1 downto 0)) return integer is
        variable r, base : integer;
    begin
        r := to_integer(unsigned(rlist));
        if r <= 7 then
            base := 16;
        elsif r <= 11 then
            base := 32;
        elsif r <= 14 then
            base := 48;
        else
            base := 64;
        end if;
        return base + to_integer(unsigned(spimm)) * 16;
    end function;
begin
    instr  <= read_data;
    opcode <= instr_curr(6 downto 0);
    funct3 <= instr_curr(14 downto 12);

    -- A bus stall outranks everything; every wake source needs its own ungate or the hart sleeps forever.
    en_clk_cpu <= '0' when mem_ready = '0' else
                  '1' when irq_active = '1' or std_irq_take = '1' or std_wfi_wake = '1' or dbg_halt_take = '1' else
                  '0' when sleep = '1' or current_state = SLEEPING else
                  '1';

    cg_clk_cpu: entity work.ClkGate
        port map (
            ClkIn  => clk,
            En     => en_clk_cpu,
            ClkOut => clk_cpu
        );

    retire_now <= '1' when dec_dispatch = '1'
                           and trap = '0' and ecall_op = '0' and ebreak_op = '0' and mret_op = '0' and d_fault = '0'
                           and (next_state = EXECUTE or next_state = IRQ_SV or next_state = MTRAP_SV or
                                next_state = FENCE_WAIT or next_state = DBG_SV) else
                  '1' when current_state = SLEEPING and next_state /= SLEEPING and retire_wfi_armed = '1' else
                  '1' when current_state = PAUSE_WAIT and pause_cnt = 0 else
                  '1' when current_state = WRS_WAIT and wrs_wake = '1' else
                  '1' when current_state = MEMORY_WAIT or current_state = DIV_DONE or current_state = FPU_DONE or
                           current_state = LR_READ or current_state = SC_CHECK or current_state = AMO_WRITE or
                           current_state = MTRAP_RET or current_state = DBG_RET or
                           current_state = ZCM_RET or current_state = ZCM_JT_WB else
                  '0';
    inst_retired <= retire_now and en_clk_cpu;

    retire_wfi_arm_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            retire_wfi_armed <= '0';
        elsif rising_edge(clk_cpu) then
            if current_state = EXECUTE and next_state = SLEEPING then
                retire_wfi_armed <= '1';
            elsif current_state = SLEEPING and next_state /= SLEEPING then
                retire_wfi_armed <= '0';
            end if;
        end if;
    end process;

    reservation_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            reservation_valid <= '0';
            reservation_addr <= (others => '0');
            amo_write_data <= (others => '0');
        elsif rising_edge(clk_cpu) then
            if current_state = LR_READ then
                reservation_valid <= '1';
                reservation_addr <= rs1_value;
            elsif current_state = SC_CHECK or current_state = IRQ_SV or current_state = MTRAP_SV then
                reservation_valid <= '0';
            end if;

            if current_state = AMO_COMPUTE then
                amo_write_data <= ALU_result;
            end if;
        end if;
    end process;

    sc_local_ok <= '1' when reservation_valid = '1' and reservation_addr = rs1_value else '0';

    cboz_seq_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            cboz_base <= (others => '0');
            cboz_idx <= 0;
        elsif rising_edge(clk_cpu) then
            if current_state = EXECUTE and next_state = CBOZ_WRITE then
                cboz_base <= std_logic_vector(unsigned(rs1_value) and not to_unsigned(CBOZ_BLOCK_SIZE - 1, 32));
                cboz_idx <= 0;
            elsif current_state = CBOZ_GAP and cboz_idx /= CBOZ_WORDS - 1 then
                cboz_idx <= cboz_idx + 1;
            end if;
        end if;
    end process;

    gen_zcm_seq: if ENABLE_ZCM generate
        zcm_seq_proc: process(clk_cpu, resetn)
        begin
            if resetn = '0' then
                zcm_subop_r <= (others => '0');
                zcm_i16_r <= (others => '0');
                zcm_sp0 <= (others => '0');
                zcm_idx <= 0;
            elsif rising_edge(clk_cpu) then
                if current_state = EXECUTE and (next_state = ZCM_PUSH_ST or next_state = ZCM_POP_LD or
                                                next_state = ZCM_MV1 or next_state = ZCM_JT_LD) then
                    zcm_subop_r <= funct3;
                    zcm_i16_r <= instr_curr(31 downto 16);
                    zcm_sp0 <= stack_pointer;
                    zcm_idx <= 0;
                elsif (current_state = ZCM_PUSH_GAP or current_state = ZCM_POP_WB) and zcm_idx /= zcm_nregs_val - 1 then
                    zcm_idx <= zcm_idx + 1;
                end if;
            end if;
        end process;
    end generate;
    gen_zcm_seq_off: if not ENABLE_ZCM generate
        zcm_subop_r <= (others => '0');
        zcm_i16_r   <= (others => '0');
        zcm_sp0     <= (others => '0');
        zcm_idx     <= 0;
    end generate;

    zcm_rlist <= zcm_i16_r(7 downto 4);
    zcm_index <= zcm_i16_r(9 downto 2);
    zcm_nregs_val    <= zcm_nregs(zcm_rlist);
    zcm_stackadj_val <= zcm_stackadj(zcm_rlist, zcm_i16_r(3 downto 2));
    zcm_is_push    <= '1' when zcm_subop_r = ZCM_SUB_PUSH else '0';
    zcm_is_popretz <= '1' when zcm_subop_r = ZCM_SUB_POPRETZ else '0';
    zcm_is_popret  <= '1' when zcm_subop_r = ZCM_SUB_POPRET or zcm_subop_r = ZCM_SUB_POPRETZ else '0';
    zcm_is_popfam  <= '1' when zcm_subop_r = ZCM_SUB_POP or zcm_is_popret = '1' else '0';
    zcm_is_mvsa    <= '1' when zcm_subop_r = ZCM_SUB_MVSA01 else '0';
    zcm_is_mva     <= '1' when zcm_subop_r = ZCM_SUB_MVA01S else '0';
    zcm_reg_idx    <= zcm_reg_at(zcm_idx);

    zcm_high_addr <= std_logic_vector(unsigned(zcm_sp0) + to_unsigned(zcm_stackadj_val, 32)) when zcm_is_popfam = '1' else
                     zcm_sp0;
    zcm_mem_addr  <= std_logic_vector(unsigned(zcm_high_addr) - to_unsigned(4 * (zcm_nregs_val - zcm_idx), 32));
    zcm_final_sp  <= std_logic_vector(unsigned(zcm_sp0) - to_unsigned(zcm_stackadj_val, 32)) when zcm_is_push = '1' else
                     std_logic_vector(unsigned(zcm_sp0) + to_unsigned(zcm_stackadj_val, 32));
    zcm_jt_link   <= '1' when unsigned(zcm_index) >= 32 else '0';
    zcm_jt_addr   <= std_logic_vector(unsigned(jvt_value) + to_unsigned(to_integer(unsigned(zcm_index)) * 4, 32));

    zcm_rs_sel <= '1' when ENABLE_ZCM and (current_state = ZCM_PUSH_ST or current_state = ZCM_RET or
                                           current_state = ZCM_A0Z or current_state = ZCM_MV1 or
                                           current_state = ZCM_MV2) else '0';
    zcm_rs_addr <= zcm_reg_idx                       when current_state = ZCM_PUSH_ST else
                   "00001"                           when current_state = ZCM_RET else
                   "01010"                           when current_state = ZCM_MV1 and zcm_is_mvsa = '1' else
                   zcm_sreg_x(zcm_i16_r(9 downto 7)) when current_state = ZCM_MV1 and zcm_is_mva = '1' else
                   "01011"                           when current_state = ZCM_MV2 and zcm_is_mvsa = '1' else
                   zcm_sreg_x(zcm_i16_r(4 downto 2)) when current_state = ZCM_MV2 and zcm_is_mva = '1' else
                   "00000";
    zcm_rd_sel <= '1' when ENABLE_ZCM and (current_state = ZCM_POP_WB or current_state = ZCM_A0Z or
                                           current_state = ZCM_MV1 or current_state = ZCM_MV2 or
                                           current_state = ZCM_JT_WB) else '0';
    zcm_rd_addr <= zcm_reg_idx                       when current_state = ZCM_POP_WB else
                   "01010"                           when current_state = ZCM_A0Z else
                   "00001"                           when current_state = ZCM_JT_WB else
                   zcm_sreg_x(zcm_i16_r(9 downto 7)) when current_state = ZCM_MV1 and zcm_is_mvsa = '1' else
                   "01010"                           when current_state = ZCM_MV1 and zcm_is_mva = '1' else
                   zcm_sreg_x(zcm_i16_r(4 downto 2)) when current_state = ZCM_MV2 and zcm_is_mvsa = '1' else
                   "01011"                           when current_state = ZCM_MV2 and zcm_is_mva = '1' else
                   "00000";
    zcm_move_sel   <= '1' when ENABLE_ZCM and (current_state = ZCM_A0Z or current_state = ZCM_MV1 or
                                               current_state = ZCM_MV2) else '0';
    zcm_loadwb_sel <= '1' when ENABLE_ZCM and current_state = ZCM_POP_WB else '0';
    dp_result_src  <= "010" when ENABLE_ZCMT and current_state = ZCM_JT_WB else result_src;

    fp_op_latch <= '1' when current_state = EXECUTE and (is_fp_multicycle = '1' or is_fp_fma = '1') and fetch_bubble = '0' else '0';
    fp_fetch3   <= '1' when current_state = FPU_FETCH3 else '0';
    fpu_start   <= '1' when current_state = FPU_WAIT else '0';
    fp_flags_we <= '1' when current_state = FPU_DONE or (dec_dispatch = '1' and is_fp_singlecycle = '1' and trap = '0') else '0';

    state_reg: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            current_state <= EXECUTE;
            repeat_if <= '0';
            if_ahead <= '0';
            pc <= PC_RST_VAL;
            instr_lower_half <= (others => '0');
            pc_next_reg <= PC_RST_VAL;
            pc_next_trad_reg <= PC_RST_VAL;
            irq_restore_ack <= '0';
        elsif rising_edge(clk_cpu) then
            current_state <= next_state;
            pc_next_reg <= pc_next;
            pc_next_trad_reg <= pc_next_trad;
            irq_restore_ack <= irq_restore;

            if pc_en = '1' then
                pc <= pc_next;
            end if;

            if repeat_if_req = '1' then
                repeat_if <= '1';
            elsif clr_repeat_if = '1' then
                repeat_if <= '0';
            end if;

            if ltch_lh_inst = '1' or if_ahead_req = '1' then
                instr_lower_half <= instr(31 downto 16);
            end if;

            if not (current_state = MEMORY_WAIT and next_state = EXECUTE) then
                if_ahead <= if_ahead_req;
            end if;
        end if;
    end process;

    pause_cnt_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            pause_cnt <= 0;
        elsif rising_edge(clk_cpu) then
            if not ENABLE_ZIHINT then
                pause_cnt <= 0;
            elsif next_state = PAUSE_WAIT and current_state /= PAUSE_WAIT then
                pause_cnt <= PAUSE_WINDOW_CYCLES - 1;
            elsif current_state = PAUSE_WAIT and pause_cnt /= 0 then
                pause_cnt <= pause_cnt - 1;
            end if;
        end if;
    end process;

    state_reg_fe: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            instr_curr_prev <= nop;
        elsif rising_edge(clk_cpu) then
            instr_curr_prev <= instr_curr;
        end if;
    end process;

    quadrant_upper <= instr(17 downto 16);
    quadrant_lower <= instr(1 downto 0);
    split_ready    <= repeat_if or if_ahead;
    fetch_bubble   <= '1' when pc(1) = '1' and quadrant_upper = "11" and split_ready = '0' else '0';
    instr_is_32    <= '1' when (pc(1) = '1' and split_ready = '1') or (pc(1) = '0' and quadrant_lower = "11") else '0';

    pc_plus_2 <= std_logic_vector(unsigned(pc) + 2);
    pc_plus_4 <= std_logic_vector(unsigned(pc) + 4);
    pc_link   <= pc_plus_2 when (current_state = EXECUTE and fetch_bubble = '0' and instr_is_32 = '0')
                                or current_state = ZCM_JT_WB else
                 pc_plus_4;

    if_ahead_req <= '1' when ENABLE_IF_AHEAD and ENABLE_COMPRESSED
                             and dec_dispatch = '1' and d_fault = '0' and pc_src = '0'
                             and (next_state = MEMORY_WAIT or (next_state = EXECUTE and pc_en = '1'))
                             and quadrant_upper = "11"
                             and instr_is_32 = pc(1) else
                    '0';

    if_ahead_addr <= pc_plus_4 when pc(1) = '0' else std_logic_vector(unsigned(pc) + 6);
    fetch_addr    <= if_ahead_addr when if_ahead_req = '1' or (current_state = MEMORY_WAIT and if_ahead = '1') else
                     pc_next;

    instr_to_decomp <= instr(15 downto 0) & instr_lower_half when current_state = EXECUTE and pc(1) = '1' and split_ready = '1' else
                       x"0000" & instr(31 downto 16) when current_state = EXECUTE and pc(1) = '1' and is_compressed = '1' else
                       instr;

    -- verification/formal/run_core_commit.py deletes the FPU_DONE line as a mutant: keep it verbatim.
    instr_curr <= nop when resetn = '0' or current_state = INITIALIZE else
                  instr when current_state = IRQ_SV else
                  instr when current_state = EXECUTE and pc(1) = '0' and quadrant_lower = "11" else
                  instr_curr_prev when current_state = EXECUTE and fetch_bubble = '1' else
                  instr_curr_prev when (current_state = FPU_DONE) else
                  instr_curr_prev when holds_instr(current_state) else
                  instr_decomp;

    pc_next_trad <= PC_RST_VAL when resetn = '0' or current_state = INITIALIZE else
                    pc_plus_2 when current_state = EXECUTE and fetch_bubble = '1' else
                    pc_target when pc_src = '1' and (current_state = EXECUTE or
                                                     (current_state = IRQ_SV and instr_is_32 = '1')) else
                    pc_plus_4 when pc_src = '0' and current_state = EXECUTE and instr_is_32 = '1' else
                    pc_plus_2 when pc_src = '0' and current_state = EXECUTE else
                    pc_next_trad_reg;

    with current_state select pc_next <=
        ivt_entry        when IRQ_JUMP,
        DEBUG_ENTRY_ADDR when DBG_SV | DBG_JUMP,
        dbg_dpc_value    when DBG_RET,
        trap_mtvec_value when MTRAP_JUMP,
        trap_mepc_value  when MTRAP_RET,
        read_data        when IRQ_REST | ZCM_JT_WB,
        rs1_value        when ZCM_RET,
        pc_next_reg      when MTRAP_SV | SLEEPING | IRQ_SV | AMO_READ | AMO_WRITEBACK | AMO_COMPUTE | AMO_WRITE |
                              LR_READ | SC_CHECK,
        pc_next_trad     when others;

    cboz_zero_addr <= std_logic_vector(unsigned(cboz_base) + to_unsigned(cboz_idx * 4, 32));

    -- The tile requests on the address alone, so a denied or locally failed access must drop out of this mux.
    -- ALU_result_base excludes the multiplier: this is a half-cycle path.
    data_addr <= cboz_zero_addr when current_state = CBOZ_WRITE and d_fault = '0' else
                 zcm_mem_addr when (current_state = ZCM_PUSH_ST or current_state = ZCM_POP_LD) and d_fault = '0' else
                 zcm_jt_addr when current_state = ZCM_JT_LD and d_fault = '0' else
                 rs1_value when (current_state = SC_CHECK and sc_local_ok = '1') or current_state = LR_READ or
                                (current_state = EXECUTE and (amo_op = '1' or lr_op = '1') and mem_access_instr = '1') else
                 ALU_result_base when mem_access_instr = '1' or current_state = AMO_READ or current_state = AMO_WRITE else
                 std_logic_vector(unsigned(stack_pointer) - 4) when current_state = IRQ_SV else
                 stack_pointer when next_state = IRQ_REST else
                 PC_RST_VAL when pmp_if_park = '1' else
                 fetch_addr;

    cas_op <= '1' when ENABLE_ZACAS and opcode = AMO_OPCODE and instr_curr(31 downto 27) = CAS_FN5 else '0';

    amo_write_data_steered <= amo_write_data(7 downto 0) & amo_write_data(7 downto 0) &
                              amo_write_data(7 downto 0) & amo_write_data(7 downto 0) when funct3 = "000" else
                              amo_write_data(15 downto 0) & amo_write_data(15 downto 0) when funct3 = "001" else
                              amo_write_data;

    amo_wen <= "1111" when cas_op = '1' and cas_match_reg = '0' else
               "1110" when funct3 = "000" and amo_addr_low = "00" else
               "1101" when funct3 = "000" and amo_addr_low = "01" else
               "1011" when funct3 = "000" and amo_addr_low = "10" else
               "0111" when funct3 = "000" and amo_addr_low = "11" else
               "1100" when funct3 = "001" and amo_addr_low(1) = '0' else
               "0011" when funct3 = "001" and amo_addr_low(1) = '1' else
               "0000";

    with current_state select write_data <=
        pc_next                when IRQ_SV,
        amo_write_data_steered when AMO_WRITE,
        (others => '0')        when CBOZ_WRITE,
        rs1_value              when ZCM_PUSH_ST,
        write_data_dp          when others;

    amo_phase <= "001" when current_state = AMO_READ or current_state = LR_READ else
                 "110" when current_state = AMO_WRITEBACK else
                 "010" when current_state = AMO_COMPUTE else
                 "011" when current_state = AMO_WRITE else
                 "101" when current_state = SC_CHECK and sc_local_ok = '1' and sc_fail_ext = '0' else
                 "100" when current_state = SC_CHECK else
                 "000";

    lr_sc_bus <= "01" when current_state = EXECUTE and lr_op = '1' and d_fault = '0' else
                 "10" when current_state = SC_CHECK and sc_local_ok = '1' else
                 "00";

    amo_lock <= '1' when (current_state = EXECUTE and amo_op = '1' and mem_access_instr = '1') or
                         current_state = AMO_READ or current_state = AMO_WRITEBACK or
                         current_state = AMO_COMPUTE or current_state = AMO_WRITE else
                '0';

    std_mode     <= '1' when ENABLE_TRAPCSR and trap_legacy_mode = '0' else '0';
    std_wfi_pend <= '1' when (trap_irq_meip = '1' and trap_mie_bits(2) = '1') or
                             (trap_irq_msip = '1' and trap_mie_bits(0) = '1') or
                             (trap_irq_mtip = '1' and trap_mie_bits(1) = '1') else '0';
    std_wfi_wake <= '1' when ENABLE_TRAPCSR and wfi_slept = '1' and std_wfi_pend = '1' else '0';
    std_irq_take <= '1' when std_mode = '1' and dbg_exc_take = '0' and stall_r = '0' and
                             trap_mstatus_mie = '1' and std_wfi_pend = '1' else '0';
    irq_en_eff   <= irq_en when std_mode = '0' and dbg_exc_take = '0' else (others => '0');

    -- The priority here must mirror the FSM's arm order, or a trap reports the wrong cause.
    mtrap_disp_int <= '0' when pmp_if_squash = '1' or d_fault = '1' else
                      '0' when current_state = EXECUTE and ((not ENABLE_COMPRESSED and pc(1) = '1') or
                                                            trap = '1' or ecall_op = '1' or ebreak_op = '1') else
                      '1';
    mtrap_disp_code <= x"1" when pmp_if_squash = '1' else
                       x"0" when current_state = EXECUTE and not ENABLE_COMPRESSED and pc(1) = '1' else
                       x"2" when current_state = EXECUTE and trap = '1' else
                       x"8" when current_state = EXECUTE and ecall_op = '1' and trap_priv_mode = '0' else
                       x"B" when current_state = EXECUTE and ecall_op = '1' else
                       x"3" when current_state = EXECUTE and ebreak_op = '1' else
                       x"6" when mis_d_fault = '1' and pmp_d_st_class = '1' else
                       x"4" when mis_d_fault = '1' else
                       x"7" when pmp_d_deny = '1' and pmp_d_st_class = '1' else
                       x"5" when pmp_d_deny = '1' else
                       x"B" when trap_irq_meip = '1' and trap_mie_bits(2) = '1' else
                       x"3" when trap_irq_msip = '1' and trap_mie_bits(0) = '1' else
                       x"7";

    mtrap_cause_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            mtrap_cause_int <= '0';
            mtrap_cause_code <= (others => '0');
        elsif rising_edge(clk_cpu) then
            if next_state = MTRAP_SV then
                mtrap_cause_int <= mtrap_disp_int;
                mtrap_cause_code <= mtrap_disp_code;
            end if;
        end if;
    end process;

    trap_pc_val    <= pc_next_reg when mtrap_cause_int = '1' else pc;
    trap_cause_val <= mtrap_cause_int & MTRAP_RSVD27 & mtrap_cause_code;
    trap_value_val <= (others => '0') when mtrap_cause_int = '1' else
                      instr_curr_prev when mtrap_cause_code = x"2" else
                      pc when mtrap_cause_code = x"0" else
                      mtrap_val_r when ENABLE_TRAPCSR and
                                       (mtrap_cause_code = x"1" or mtrap_cause_code = x"4" or mtrap_cause_code = x"5" or
                                        mtrap_cause_code = x"6" or mtrap_cause_code = x"7") else
                      (others => '0');

    -- csr_unit runs on the free-running clk: its strobes must be one-shots, however long clk_cpu is gated in the state.
    mtrap_sv_lvl  <= '1' when current_state = MTRAP_SV else '0';
    mtrap_ret_lvl <= '1' when current_state = MTRAP_RET else '0';

    gen_trapcsr_wb: if ENABLE_TRAPCSR generate
        mtrap_we_proc: process(clk, resetn)
        begin
            if resetn = '0' then
                mtrap_sv_d <= '0';
                mtrap_ret_d <= '0';
            elsif rising_edge(clk) then
                mtrap_sv_d <= mtrap_sv_lvl;
                mtrap_ret_d <= mtrap_ret_lvl;
            end if;
        end process;
        trap_entry_we_sig <= mtrap_sv_lvl and not mtrap_sv_d;
        mret_we_sig       <= mtrap_ret_lvl and not mtrap_ret_d;
    end generate;

    gen_trapcsr_wb_off: if not ENABLE_TRAPCSR generate
        mtrap_sv_d        <= '0';
        mtrap_ret_d       <= '0';
        trap_entry_we_sig <= '0';
        mret_we_sig       <= '0';
    end generate;

    assert not (ENABLE_DEBUG and not ENABLE_TRAPCSR)
        report "vesta: ENABLE_DEBUG requires ENABLE_TRAPCSR (ebreak and the "
             & "SYSTEM PRIV arm do not decode without it)"
        severity failure;

    -- No asynchronous divert mid-stall: it would move data_addr under an outstanding shared request, whose ack then never matches.
    stall_mask: process(clk, resetn)
    begin
        if resetn = '0' then
            stall_r <= '0';
        elsif rising_edge(clk) then
            stall_r <= not mem_ready;
        end if;
    end process;
    irq_save        <= irq_save_raw and not stall_r;
    dbg_haltreq_eff <= dbg_haltreq and not dbg_req_mask and not stall_r;

    dbg_halted    <= debug_mode;
    dbg_halt_take <= '1' when ENABLE_DEBUG and debug_mode = '0' and
                              (dbg_haltreq_eff = '1' or dbg_rsthalt_r = '1' or dbg_step_armed = '1') else '0';
    dbg_step_take <= '1' when ENABLE_DEBUG and debug_mode = '0' and dbg_step_armed = '1' else '0';
    dbg_exc_take  <= '1' when ENABLE_DEBUG and debug_mode = '1' else '0';
    dbg_ebreak_take <= '1' when ENABLE_DEBUG and (debug_mode = '1' or dcsr_ebreakm = '1' or
                                                  (ENABLE_UMODE and trap_priv_mode = '0' and dcsr_ebreaku = '1')) else '0';

    dbg_disp_cause <= "001" when current_state = EXECUTE and ebreak_op = '1' and dbg_ebreak_take = '1' else
                      "101" when dbg_rsthalt_r = '1' else
                      "100" when dbg_haltreq_eff = '0' and dbg_step_take = '1' else
                      "011";
    dbg_pc_val  <= pc when dbg_cause_r = "001" else pc_next_reg;
    dbg_sv_lvl  <= '1' when current_state = DBG_SV else '0';
    dbg_ret_lvl <= '1' when current_state = DBG_RET else '0';

    gen_debug: if ENABLE_DEBUG generate
        dbg_cause_proc: process(clk_cpu, resetn)
        begin
            if resetn = '0' then
                dbg_cause_r <= (others => '0');
            elsif rising_edge(clk_cpu) then
                if next_state = DBG_SV then
                    dbg_cause_r <= dbg_disp_cause;
                end if;
            end if;
        end process;

        dbg_we_proc: process(clk, resetn)
        begin
            if resetn = '0' then
                dbg_sv_d <= '0';
                dbg_ret_d <= '0';
            elsif rising_edge(clk) then
                dbg_sv_d <= dbg_sv_lvl;
                dbg_ret_d <= dbg_ret_lvl;
            end if;
        end process;
        dbg_entry_we_sig <= dbg_sv_lvl and not dbg_sv_d;
        dbg_ret_we_sig   <= dbg_ret_lvl and not dbg_ret_d;

        dbg_reqmask_proc: process(clk, resetn)
        begin
            if resetn = '0' then
                dbg_req_mask <= '0';
            elsif rising_edge(clk) then
                if dbg_haltreq = '0' then
                    dbg_req_mask <= '0';
                elsif dbg_entry_we_sig = '1' then
                    dbg_req_mask <= '1';
                end if;
            end if;
        end process;

        dbg_rsthalt_proc: process(clk, resetn)
        begin
            if resetn = '0' then
                dbg_rsthalt_r <= '0';
                dbg_rst_armed <= '1';
            elsif rising_edge(clk) then
                if dbg_rst_armed = '1' then
                    dbg_rsthalt_r <= dbg_resethaltreq;
                    dbg_rst_armed <= '0';
                elsif dbg_entry_we_sig = '1' then
                    dbg_rsthalt_r <= '0';
                end if;
            end if;
        end process;

        dbg_step_proc: process(clk_cpu, resetn)
        begin
            if resetn = '0' then
                dbg_step_armed <= '0';
            elsif rising_edge(clk_cpu) then
                if current_state = DBG_RET then
                    dbg_step_armed <= dcsr_step;
                elsif next_state = DBG_SV then
                    dbg_step_armed <= '0';
                end if;
            end if;
        end process;
    end generate;

    gen_debug_off: if not ENABLE_DEBUG generate
        dbg_sv_d         <= '0';
        dbg_ret_d        <= '0';
        dbg_entry_we_sig <= '0';
        dbg_ret_we_sig   <= '0';
        dbg_rsthalt_r    <= '0';
        dbg_rst_armed    <= '0';
        dbg_step_armed   <= '0';
        dbg_cause_r      <= (others => '0');
        dbg_req_mask     <= '0';
    end generate;

    trap_entry_seq <= '1' when ENABLE_TRAPCSR and (current_state = MTRAP_SV or current_state = MTRAP_JUMP) else '0';
    pmp_if_squash  <= '1' when ENABLE_PMP and current_state = EXECUTE and pmp_f_deny_r = '1' else '0';
    dec_squash     <= trap_entry_seq or pmp_if_squash;
    dec_dispatch   <= '1' when current_state = EXECUTE and dec_squash = '0' and fetch_bubble = '0' and
                               (ENABLE_COMPRESSED or pc(1) = '0') else '0';
    csr_valid_eff  <= csr_valid and dec_dispatch and en_clk_cpu;
    isr_ret_eff    <= isr_ret and not dec_squash;

    -- pmp_d_addr mirrors the data_addr mux, and st_lanes_dec restates wen_controller /= "1111":
    -- reading either real net here would close a combinational loop through d_fault.
    pmp_d_addr <= cboz_zero_addr when current_state = CBOZ_WRITE else
                  zcm_mem_addr when current_state = ZCM_PUSH_ST or current_state = ZCM_POP_LD else
                  zcm_jt_addr when current_state = ZCM_JT_LD else
                  rs1_value when current_state = EXECUTE and (amo_op = '1' or sc_op = '1' or lr_op = '1') else
                  ALU_result_base;
    st_lanes_dec <= '1' when (opcode = S_OPCODE and (funct3 = "000" or funct3 = "001" or funct3 = "010")) or
                             (opcode = AMO_OPCODE and (sc_op = '1' or amo_op = '1')) else '0';

    pmp_d_rd <= '1' when current_state = EXECUTE and (lr_op = '1' or sc_op = '1' or amo_op = '1' or
                                                      (mem_access_controller = '1' and st_lanes_dec = '0' and isr_ret = '0')) else
                '1' when current_state = ZCM_POP_LD or current_state = ZCM_JT_LD else
                '0';
    pmp_d_st_class <= '1' when current_state = EXECUTE and (sc_op = '1' or amo_op = '1' or
                                                            (mem_access_controller = '1' and st_lanes_dec = '1')) else
                      '1' when current_state = CBOZ_WRITE or current_state = ZCM_PUSH_ST else
                      '0';
    pmp_d_wr     <= '1' when pmp_d_st_class = '1' or (current_state = EXECUTE and lr_op = '1') else '0';
    pmp_d_active <= pmp_d_rd or pmp_d_wr;
    pmp_d_deny   <= '1' when ENABLE_PMP and pmp_d_active = '1' and pmp_d_grant = '0' else '0';
    mis_d_fault  <= '1' when ENABLE_TRAPCSR and pmp_d_active = '1' and
                             ((current_state = EXECUTE and funct3(1 downto 0) = "01" and pmp_d_addr(0) = '1') or
                              ((current_state /= EXECUTE or funct3(1 downto 0) = "10") and pmp_d_addr(1 downto 0) /= "00")) else '0';
    d_fault <= pmp_d_deny or mis_d_fault;

    pmp_f_priv  <= mret_priv_m when current_state = MTRAP_RET else trap_priv_mode;
    pmp_f_deny  <= '1' when ENABLE_PMP and pmp_f_grant = '0' else '0';
    pmp_if_park <= '1' when ENABLE_PMP and (pmp_f_deny = '1' or pmp_if_squash = '1' or
                                            (current_state = MTRAP_SV and mtrap_cause_int = '0' and mtrap_cause_code = x"1")) else '0';

    mtrap_disp_val <= pmp_f_addr_r when current_state = EXECUTE and pmp_f_deny_r = '1' else pmp_d_addr;

    gen_pmp: if ENABLE_PMP generate
        pmp_inst: pmp_unit
            generic map (
                ENABLE_PMP  => ENABLE_PMP,
                PMP_ENTRIES => PMP_ENTRIES
            )
            port map (
                pmp_cfg_flat  => pmp_cfg_flat_sig,
                pmp_addr_flat => pmp_addr_flat_sig,
                f_addr        => fetch_addr,
                f_priv_m      => pmp_f_priv,
                f_grant       => pmp_f_grant,
                d_addr        => pmp_d_addr,
                d_priv_m      => eff_data_priv_m,
                d_read        => pmp_d_rd,
                d_write       => pmp_d_wr,
                d_grant       => pmp_d_grant
            );

        pmp_ifetch_proc: process(clk_cpu, resetn)
        begin
            if resetn = '0' then
                pmp_f_deny_r <= '0';
                pmp_f_addr_r <= (others => '0');
            elsif rising_edge(clk_cpu) then
                pmp_f_deny_r <= pmp_f_deny;
                pmp_f_addr_r <= fetch_addr;
            end if;
        end process;
    end generate;

    gen_mtval: if ENABLE_TRAPCSR generate
        mtval_proc: process(clk_cpu, resetn)
        begin
            if resetn = '0' then
                mtrap_val_r <= (others => '0');
            elsif rising_edge(clk_cpu) then
                if next_state = MTRAP_SV then
                    mtrap_val_r <= mtrap_disp_val;
                end if;
            end if;
        end process;
    end generate;

    gen_mtval_off: if not ENABLE_TRAPCSR generate
        mtrap_val_r <= (others => '0');
    end generate;

    gen_pmp_off: if not ENABLE_PMP generate
        pmp_f_grant  <= '1';
        pmp_d_grant  <= '1';
        pmp_f_deny_r <= '0';
        pmp_f_addr_r <= (others => '0');
    end generate;

    wfi_slept_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            wfi_slept <= '0';
        elsif rising_edge(clk_cpu) then
            if wfi_enter = '1' then
                wfi_slept <= '1';
            elsif current_state = SLEEPING and next_state /= SLEEPING then
                wfi_slept <= '0';
            end if;
        end if;
    end process;

    -- The commit tail reads the ci_* signals this process drives: they must stay in the list, or a state commits stale intent.
    next_state_logic: process(resetn, current_state, pc, split_ready, fetch_bubble, instr_is_32,
                              trap, ecall_op, ebreak_op, mret_op, dret_op, d_fault, pmp_f_deny_r,
                              sleep_rq, wfi_op, wrs_op, lr_op, sc_op, amo_op, cboz_op, zcm_op, fence_op, pause_hint,
                              mem_access_controller, is_div_op, is_fp_fma, is_fp_multicycle, isr_ret, funct3,
                              reg_write_ctrl, wen_controller, amo_wen,
                              std_mode, std_irq_take, irq_save, debug_mode, dbg_halt_take, dbg_ebreak_take, dbg_exc_take,
                              resv_valid_ext, sc_local_ok, sleep_cpu, std_wfi_wake, wrs_wake, pause_cnt,
                              alu_done, fpu_done_sig, stack_pointer, cboz_idx, zcm_idx, zcm_nregs_val,
                              zcm_is_popret, zcm_is_popretz, zcm_jt_link, zcm_final_sp,
                              ci_rd_commit, ci_sp_commit, ci_st_lanes, ci_pc_advance)
        variable fault_state, divert_state : cpu_state;
        variable divert, may_divert        : boolean;
    begin
        if dbg_exc_take = '1' then
            fault_state := DBG_JUMP;
        elsif std_mode = '1' then
            fault_state := MTRAP_SV;
        else
            fault_state := TRAP_STATE;
        end if;

        divert := true;
        if dbg_halt_take = '1' then
            divert_state := DBG_SV;
        elsif irq_save = '1' then
            divert_state := IRQ_SV;
        else
            divert_state := MTRAP_SV;
            divert := std_irq_take = '1';
        end if;
        may_divert := false;

        next_state <= EXECUTE;
        mem_access_instr <= '0';
        repeat_if_req <= '0';
        clr_repeat_if <= '0';
        ltch_lh_inst <= '0';
        div_start <= '0';
        irq_save_ack <= '0';
        trap_flag <= '0';
        wfi_enter <= '0';
        sp_write_data <= stack_pointer;
        ci_rd_commit <= '0';
        ci_sp_commit <= '0';
        ci_st_lanes <= "0000";
        ci_pc_advance <= '0';

        if resetn = '0' then
            next_state <= INITIALIZE;
            is_compressed <= '0';
            reg_write_dp <= '0';
            sp_write_en <= '0';
            wen <= wen_controller;
            pc_en <= '1';
        else
            if not ENABLE_PMP then
                is_compressed <= '0';
            end if;

            case current_state is
                when INITIALIZE =>
                    is_compressed <= '0';
                    ci_rd_commit <= reg_write_ctrl;
                    ci_st_lanes <= not wen_controller;
                    ci_pc_advance <= '1';

                when EXECUTE =>
                    if ENABLE_PMP and pmp_f_deny_r = '1' then
                        clr_repeat_if <= '1';
                        next_state <= fault_state;
                    elsif not ENABLE_COMPRESSED and pc(1) = '1' then
                        next_state <= fault_state;
                    elsif fetch_bubble = '1' then
                        is_compressed <= '0';
                        ltch_lh_inst <= '1';
                        repeat_if_req <= '1';
                    else
                        is_compressed <= not instr_is_32;
                        clr_repeat_if <= pc(1) and split_ready;

                        if trap = '1' then
                            next_state <= fault_state;
                            if fault_state = TRAP_STATE then
                                ci_rd_commit <= reg_write_ctrl;
                                ci_st_lanes <= not wen_controller;
                            end if;
                        elsif ebreak_op = '1' and dbg_ebreak_take = '1' then
                            if debug_mode = '1' then
                                next_state <= DBG_JUMP;
                            else
                                next_state <= DBG_SV;
                            end if;
                        elsif ecall_op = '1' or ebreak_op = '1' then
                            next_state <= fault_state;
                        elsif dret_op = '1' then
                            next_state <= DBG_RET;
                        elsif mret_op = '1' then
                            if std_mode = '1' then
                                next_state <= MTRAP_RET;
                            else
                                next_state <= TRAP_STATE;
                            end if;
                        elsif d_fault = '1' then
                            next_state <= fault_state;
                        elsif zcm_op = '1' then
                            case funct3 is
                                when ZCM_SUB_TABJUMP                 => next_state <= ZCM_JT_LD;
                                when ZCM_SUB_PUSH                    => next_state <= ZCM_PUSH_ST;
                                when ZCM_SUB_MVSA01 | ZCM_SUB_MVA01S => next_state <= ZCM_MV1;
                                when others                          => next_state <= ZCM_POP_LD;
                            end case;
                        elsif sleep_rq = '1' or wfi_op = '1' then
                            next_state <= SLEEPING;
                            wfi_enter <= not sleep_rq;
                            ci_rd_commit <= reg_write_ctrl;
                            ci_st_lanes <= not wen_controller;
                        elsif wrs_op = '1' then
                            ci_rd_commit <= reg_write_ctrl;
                            ci_st_lanes <= not wen_controller;
                            if resv_valid_ext = '1' then
                                next_state <= WRS_WAIT;
                            else
                                ci_pc_advance <= '1';
                            end if;
                        elsif lr_op = '1' then
                            mem_access_instr <= '1';
                            next_state <= LR_READ;
                            ci_st_lanes <= not wen_controller;
                        elsif sc_op = '1' then
                            next_state <= SC_CHECK;
                        elsif amo_op = '1' then
                            mem_access_instr <= '1';
                            next_state <= AMO_READ;
                        elsif cboz_op = '1' then
                            next_state <= CBOZ_WRITE;
                        elsif fence_op = '1' then
                            ci_rd_commit <= reg_write_ctrl;
                            ci_st_lanes <= not wen_controller;
                            if ENABLE_ZIHINT and pause_hint = '1' and PAUSE_WINDOW_CYCLES > 0 then
                                next_state <= PAUSE_WAIT;
                            else
                                next_state <= FENCE_WAIT;
                                ci_pc_advance <= '1';
                            end if;
                        elsif mem_access_controller = '1' then
                            mem_access_instr <= not isr_ret;
                            next_state <= MEMORY_WAIT;
                            ci_st_lanes <= not wen_controller;
                        elsif is_div_op = '1' then
                            next_state <= DIV_WAIT;
                            ci_st_lanes <= not wen_controller;
                        elsif is_fp_fma = '1' then
                            next_state <= FPU_FETCH3;
                            ci_st_lanes <= not wen_controller;
                        elsif is_fp_multicycle = '1' then
                            next_state <= FPU_WAIT;
                            ci_st_lanes <= not wen_controller;
                        else
                            ci_rd_commit <= reg_write_ctrl;
                            ci_st_lanes <= not wen_controller;
                            ci_pc_advance <= '1';
                            may_divert := true;
                        end if;
                    end if;

                when AMO_READ =>
                    mem_access_instr <= '1';
                    next_state <= AMO_WRITEBACK;

                when AMO_WRITEBACK =>
                    ci_rd_commit <= '1';
                    next_state <= AMO_COMPUTE;

                when AMO_COMPUTE =>
                    next_state <= AMO_WRITE;

                when AMO_WRITE =>
                    mem_access_instr <= '1';
                    ci_st_lanes <= not amo_wen;
                    ci_pc_advance <= '1';
                    next_state <= AMO_COMPLETE;
                    may_divert := true;

                when LR_READ =>
                    mem_access_instr <= '1';
                    ci_rd_commit <= '1';
                    ci_pc_advance <= '1';
                    next_state <= AMO_COMPLETE;
                    may_divert := true;

                when SC_CHECK =>
                    mem_access_instr <= sc_local_ok;
                    ci_st_lanes <= (others => sc_local_ok);
                    ci_rd_commit <= '1';
                    ci_pc_advance <= '1';
                    next_state <= AMO_COMPLETE;
                    may_divert := true;

                when AMO_COMPLETE =>
                    ci_pc_advance <= '1';
                    may_divert := true;

                when CBOZ_WRITE =>
                    if d_fault = '1' then
                        next_state <= fault_state;
                    else
                        mem_access_instr <= '1';
                        ci_st_lanes <= "1111";
                        next_state <= CBOZ_GAP;
                    end if;

                when CBOZ_GAP =>
                    if cboz_idx = CBOZ_WORDS - 1 then
                        next_state <= MEMORY_WAIT;
                    else
                        next_state <= CBOZ_WRITE;
                    end if;

                when ZCM_PUSH_ST =>
                    if d_fault = '1' then
                        next_state <= fault_state;
                    else
                        mem_access_instr <= '1';
                        ci_st_lanes <= "1111";
                        next_state <= ZCM_PUSH_GAP;
                    end if;

                when ZCM_PUSH_GAP =>
                    if zcm_idx = zcm_nregs_val - 1 then
                        next_state <= ZCM_SP_COMMIT;
                    else
                        next_state <= ZCM_PUSH_ST;
                    end if;

                when ZCM_POP_LD =>
                    if d_fault = '1' then
                        next_state <= fault_state;
                    else
                        mem_access_instr <= '1';
                        next_state <= ZCM_POP_WB;
                    end if;

                when ZCM_POP_WB =>
                    ci_rd_commit <= '1';
                    if zcm_idx /= zcm_nregs_val - 1 then
                        next_state <= ZCM_POP_LD;
                    elsif zcm_is_popretz = '1' then
                        next_state <= ZCM_A0Z;
                    else
                        next_state <= ZCM_SP_COMMIT;
                    end if;

                when ZCM_A0Z =>
                    ci_rd_commit <= '1';
                    next_state <= ZCM_SP_COMMIT;

                when ZCM_SP_COMMIT =>
                    ci_sp_commit <= '1';
                    sp_write_data <= zcm_final_sp;
                    if zcm_is_popret = '1' then
                        next_state <= ZCM_RET;
                    else
                        next_state <= MEMORY_WAIT;
                    end if;

                when ZCM_MV1 =>
                    ci_rd_commit <= '1';
                    next_state <= ZCM_MV2;

                when ZCM_MV2 =>
                    ci_rd_commit <= '1';
                    next_state <= MEMORY_WAIT;

                when ZCM_JT_LD =>
                    if d_fault = '1' then
                        next_state <= fault_state;
                    else
                        mem_access_instr <= '1';
                        next_state <= ZCM_JT_WB;
                    end if;

                when ZCM_JT_WB =>
                    ci_rd_commit <= zcm_jt_link;
                    ci_pc_advance <= '1';

                when PAUSE_WAIT =>
                    if pause_cnt = 0 then
                        ci_pc_advance <= '1';
                    else
                        next_state <= PAUSE_WAIT;
                    end if;

                when MEMORY_WAIT =>
                    ci_rd_commit <= reg_write_ctrl;
                    if isr_ret = '1' then
                        next_state <= IRQ_REST;
                    else
                        ci_pc_advance <= '1';
                    end if;
                    may_divert := true;

                when DIV_WAIT =>
                    if alu_done = '1' then
                        next_state <= DIV_DONE;
                    else
                        next_state <= DIV_WAIT;
                        div_start <= '1';
                    end if;

                when FPU_FETCH3 =>
                    next_state <= FPU_WAIT;

                when FPU_WAIT =>
                    if fpu_done_sig = '1' then
                        next_state <= FPU_DONE;
                    else
                        next_state <= FPU_WAIT;
                    end if;

                when DIV_DONE | FPU_DONE =>
                    ci_rd_commit <= reg_write_ctrl;
                    ci_pc_advance <= '1';
                    may_divert := true;

                when IRQ_SV =>
                    ci_st_lanes <= "1111";
                    ci_sp_commit <= '1';
                    sp_write_data <= std_logic_vector(unsigned(stack_pointer) - 4);
                    next_state <= IRQ_JUMP;

                when IRQ_JUMP =>
                    irq_save_ack <= '1';
                    ci_pc_advance <= '1';

                when MTRAP_SV =>
                    next_state <= MTRAP_JUMP;

                when IRQ_REST =>
                    may_divert := true;
                    if not divert then
                        ci_sp_commit <= '1';
                        sp_write_data <= std_logic_vector(unsigned(stack_pointer) + 4);
                        if sleep_cpu = '1' then
                            next_state <= SLEEPING;
                        else
                            ci_pc_advance <= '1';
                        end if;
                    end if;

                when SLEEPING =>
                    if std_wfi_wake = '1' then
                        ci_pc_advance <= '1';
                    else
                        next_state <= SLEEPING;
                    end if;
                    may_divert := true;

                when WRS_WAIT =>
                    if wrs_wake = '1' then
                        ci_pc_advance <= '1';
                    else
                        next_state <= WRS_WAIT;
                    end if;

                when TRAP_STATE =>
                    trap_flag <= '1';
                    if dbg_halt_take = '1' then
                        next_state <= DBG_SV;
                    else
                        next_state <= TRAP_STATE;
                    end if;

                -- ZCM_RET, FENCE_WAIT, MTRAP_JUMP, MTRAP_RET, DBG_*: load the new PC and fetch from it. Also recovers a corrupted encoding.
                when others =>
                    ci_pc_advance <= '1';
            end case;

            if may_divert and divert then
                next_state <= divert_state;
                ci_pc_advance <= '0';
            end if;

            reg_write_dp <= ci_rd_commit and rd_commit_allowed(current_state);
            sp_write_en <= ci_sp_commit and sp_commit_allowed(current_state);
            wen <= not (ci_st_lanes and st_commit_allowed(current_state));
            pc_en <= ci_pc_advance;
        end if;
    end process;

    s3_perm_assert_proc: process(clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            assert not (resetn = '1' and ci_rd_commit = '1' and rd_commit_allowed(current_state) = '0')
                report "S3 PERM: rd commit DECLARED but NOT PERMITTED in state " & cpu_state'image(current_state)
                severity error;
            assert not (resetn = '1' and ci_sp_commit = '1' and sp_commit_allowed(current_state) = '0')
                report "S3 PERM: sp commit DECLARED but NOT PERMITTED in state " & cpu_state'image(current_state)
                severity error;
            assert not (resetn = '1' and (ci_st_lanes and not st_commit_allowed(current_state)) /= "0000")
                report "S3 PERM: store lanes DECLARED but NOT PERMITTED in state " & cpu_state'image(current_state)
                severity error;
        end if;
    end process;

    process(clk, resetn)
    begin
        if resetn = '0' then
            sleep_cpu <= '0';
        elsif rising_edge(clk) then
            if dec_dispatch = '1' then
                if wake_rq = '1' then
                    sleep_cpu <= '0';
                elsif sleep_rq = '1' then
                    sleep_cpu <= '1';
                end if;
            end if;
        end if;
    end process;

    wrs_int_pending <= '1' when irq_vector /= (irq_vector'range => '0') else '0';
    wrs_timeout     <= '1' when wrs_is_sto = '1' and wrs_cnt = WRS_TIMEOUT_CYCLES else '0';
    wrs_wake        <= '1' when resv_valid_ext = '0' or wrs_int_pending = '1' or wrs_timeout = '1' else '0';

    wrs_timeout_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            wrs_cnt <= 0;
            wrs_is_sto <= '0';
        elsif rising_edge(clk_cpu) then
            if current_state /= WRS_WAIT then
                wrs_cnt <= 0;
                wrs_is_sto <= wrs_sto;
            elsif wrs_cnt /= WRS_TIMEOUT_CYCLES then
                wrs_cnt <= wrs_cnt + 1;
            end if;
        end if;
    end process;

    controller_inst: entity work.controller
        generic map (isa => isa)
        port map (
            resetn           => resetn,
            op               => opcode,
            funct3           => funct3,
            funct7           => instr_curr(31 downto 25),
            imm12            => instr_curr(31 downto 20),
            mask             => mask,
            Zero             => Zero,
            result_src       => result_src,
            wen              => wen_controller,
            pc_src           => pc_src,
            ALU_src          => ALU_src,
            div_op           => is_div_op,
            reg_write        => reg_write_ctrl,
            jump             => open,
            jalr             => jalr,
            imm_src          => imm_src,
            alu_control      => alu_control,
            isr_ret          => isr_ret,
            sleep_rq         => sleep_rq,
            wake_rq          => wake_rq,
            ecall_op         => ecall_op,
            ebreak_op        => ebreak_op,
            mret_op          => mret_op,
            wfi_op           => wfi_op,
            dret_op          => dret_op,
            debug_mode       => debug_mode,
            priv_m           => trap_priv_mode,
            status_tw        => trap_status_tw,
            mcounteren_bits  => trap_mcounteren,
            csr_rs1_zero     => csr_rs1_zero,
            rs2_zero         => rs2_zero,
            wrs_op           => wrs_op,
            wrs_sto          => wrs_sto,
            mem_access_instr => mem_access_controller,
            trap             => trap,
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
            frm_valid         => frm_valid
        );

    div_dispatch   <= '1' when current_state = EXECUTE and next_state = DIV_WAIT else '0';
    alu_control_dp <= "0001011" when current_state = AMO_READ or current_state = AMO_WRITE else
                      "0001010" when current_state = SC_CHECK else
                      alu_control;

    datapath_inst: entity work.datapath
        generic map (
            isa          => isa,
            TRACE_ENABLE => TRACE_ENABLE
        )
        port map (
            clk         => clk_cpu,
            resetn      => resetn,
            pc          => pc,
            pc_plus_4   => pc_link,
            result_src  => dp_result_src,
            pc_src      => pc_src,
            ALU_src     => ALU_src,
            reg_write   => reg_write_dp,
            jalr        => jalr,
            imm_src     => imm_src,
            funct3      => funct3,
            mask        => mask,
            alu_control => alu_control_dp,
            div_start   => div_start,
            div_dispatch => div_dispatch,
            amo_phase   => amo_phase,
            cas_op      => cas_op,
            zcm_rs_addr    => zcm_rs_addr,
            zcm_rs_sel     => zcm_rs_sel,
            zcm_rd_addr    => zcm_rd_addr,
            zcm_rd_sel     => zcm_rd_sel,
            zcm_move_sel   => zcm_move_sel,
            zcm_loadwb_sel => zcm_loadwb_sel,
            Zero        => Zero,
            pc_target   => pc_target,
            instr       => instr_curr,
            ALU_result  => ALU_result,
            ALU_result_base => ALU_result_base,
            rs1_value   => rs1_value,
            amo_addr_low => amo_addr_low,
            cas_match   => cas_match_reg,
            alu_done    => alu_done,
            write_data  => write_data_dp,
            read_data   => read_data,
            sp_in       => sp_write_data,
            sp_out      => stack_pointer,
            sp_write_en => sp_write_en,
            csr_valid   => csr_valid,
            csr_rdata   => csr_rdata,
            csr_wdata   => csr_wdata,
            fp_op_latch => fp_op_latch,
            fp_fetch3   => fp_fetch3,
            fpu_start   => fpu_start,
            frm_value   => frm_value,
            fpu_done    => fpu_done_sig,
            fp_flags    => fp_flags,
            trc_rd_addr => trc_rd_addr,
            trc_rd_data => trc_rd_data,
            a0          => a0
        );

    irq_handler_inst: entity work.irq_handler
        generic map (
            NUM_IRQS   => NUM_IRQS,
            DATA_WIDTH => XLEN
        )
        port map (
            clk             => clk,
            resetn          => resetn,
            irq             => irq_vector,
            irq_en          => irq_en_eff,
            irq_pri         => irq_priority,
            irq_recursion_en => irq_recursion_en,
            irq_active      => irq_active,
            isr_ret         => isr_ret_eff,
            irq_save        => irq_save_raw,
            irq_save_ack    => irq_save_ack,
            irq_restore     => irq_restore,
            irq_restore_ack => irq_restore_ack,
            ivt_jump        => open,
            ivt_entry       => ivt_entry
        );

    gen_cdec: if ENABLE_COMPRESSED generate
        c_dec_inst: entity work.c_dec
            generic map (isa => isa)
            port map (
                resetn        => resetn,
                instr_in      => instr_to_decomp,
                instr_out     => instr_decomp,
                is_compressed => open
            );
    end generate;

    gen_no_cdec: if not ENABLE_COMPRESSED generate
        instr_decomp <= (others => '0');
    end generate;

    csr_addr     <= instr_curr(31 downto 20);
    csr_rs1_zero <= '1' when instr_curr(19 downto 15) = "00000" else '0';
    rs2_zero     <= '1' when instr_curr(24 downto 20) = "00000" else '0';

    hpm_ev_stall <= not mem_ready;
    hpm_ev_sleep <= '1' when current_state = SLEEPING or sleep = '1' else '0';
    hpm_ev_trap  <= '1' when current_state = IRQ_SV or current_state = TRAP_STATE or current_state = MTRAP_SV else '0';

    gen_mip_taps: if NUM_IRQS > IRQB_EXT_MEIP generate
        trap_irq_msip <= irq_vector(IRQB_CLINT_MSIP);
        trap_irq_mtip <= irq_vector(IRQB_CLINT_MTIP);
        trap_irq_meip <= irq_vector(IRQB_EXT_MEIP);
    end generate;
    gen_mip_taps_none: if NUM_IRQS <= IRQB_EXT_MEIP generate
        trap_irq_msip <= '0';
        trap_irq_mtip <= '0';
        trap_irq_meip <= '0';
    end generate;

    csr_unit_inst : entity work.csr_unit
        generic map (
            isa          => isa,
            PMP_ENTRIES  => PMP_ENTRIES,
            TRACE_ENABLE => TRACE_ENABLE
        )
        port map (
            clk            => clk,
            resetn         => resetn,
            hart_id        => hart_id,
            jvt_value      => jvt_value,
            fp_flags_we    => fp_flags_we,
            fp_flags_val   => fp_flags,
            frm_value      => frm_value,
            frm_valid      => frm_valid,
            csr_addr       => csr_addr,
            csr_write_data => csr_wdata,
            csr_op         => csr_op,
            csr_valid      => csr_valid_eff,
            csr_read_data  => csr_rdata,
            inst_retired   => inst_retired,
            ev_bus_stall   => hpm_ev_stall,
            ev_sleep       => hpm_ev_sleep,
            ev_trap_entry  => hpm_ev_trap,

            irq_msip       => trap_irq_msip,
            irq_mtip       => trap_irq_mtip,
            irq_meip       => trap_irq_meip,
            trap_entry_we  => trap_entry_we_sig,
            trap_pc        => trap_pc_val,
            trap_cause     => trap_cause_val,
            trap_value     => trap_value_val,
            mret_we        => mret_we_sig,
            mtvec_value    => trap_mtvec_value,
            mepc_value     => trap_mepc_value,
            mstatus_mie    => trap_mstatus_mie,
            mie_bits       => trap_mie_bits,
            legacy_mode    => trap_legacy_mode,

            priv_mode      => trap_priv_mode,
            status_tw      => trap_status_tw,
            mcounteren_bits => trap_mcounteren,

            csr_rs1_zero   => csr_rs1_zero,
            data_priv_m    => eff_data_priv_m,
            mret_priv_m    => mret_priv_m,

            dbg_entry_we   => dbg_entry_we_sig,
            dbg_pc         => dbg_pc_val,
            dbg_cause      => dbg_cause_r,
            dbg_ret_we     => dbg_ret_we_sig,
            debug_mode     => debug_mode,
            dcsr_ebreakm   => dcsr_ebreakm,
            dcsr_ebreaku   => dcsr_ebreaku,
            dcsr_step      => dcsr_step,
            dpc_value      => dbg_dpc_value,

            pmp_cfg_flat   => pmp_cfg_flat_sig,
            pmp_addr_flat  => pmp_addr_flat_sig,

            csr_commit_we  => csr_commit_we,
            csr_commit_val => csr_commit_val,
            mstatus_value  => mstatus_value,
            fflags_value   => fflags_value
        );

    gen_trace: if TRACE_ENABLE generate
        signal trc_state      : natural range 0 to 63;
        signal trc_next_state : natural range 0 to 63;
    begin
        trc_state      <= cpu_state'pos(current_state);
        trc_next_state <= cpu_state'pos(next_state);

        tracer_inst: vesta_tracer
            generic map (
                TRACE_FILE        => TRACE_FILE,
                ENABLE_PMP        => ENABLE_PMP,
                ENABLE_COMPRESSED => ENABLE_COMPRESSED,
                STATE_COUNT       => cpu_state'pos(cpu_state'high) + 1
            )
            port map (
                clk_cpu          => clk_cpu,
                resetn           => resetn,
                hart_id          => hart_id,
                state            => trc_state,
                next_state       => trc_next_state,
                pc               => pc,
                instr            => instr,
                instr_curr       => instr_curr,
                instr_lower_half => instr_lower_half,
                quadrant_upper   => quadrant_upper,
                quadrant_lower   => quadrant_lower,
                repeat_if        => split_ready,
                reg_write        => reg_write_dp,
                rd_addr          => trc_rd_addr,
                rd_data          => trc_rd_data,
                sp_write_en      => sp_write_en,
                sp_write_data    => sp_write_data,
                stack_pointer    => stack_pointer,
                data_addr        => data_addr,
                wen              => wen,
                write_data       => write_data,
                mem_access_instr => mem_access_instr,
                funct3           => funct3,
                sc_fail_ext      => sc_fail_ext,
                csr_addr         => csr_addr,
                csr_commit_we    => csr_commit_we,
                csr_commit_val   => csr_commit_val,
                mstatus_value    => mstatus_value,
                fflags_value     => fflags_value,
                fp_flags_we      => fp_flags_we,
                fp_flags_val     => fp_flags,
                trap             => trap,
                ecall_op         => ecall_op,
                ebreak_op        => ebreak_op,
                mret_op          => mret_op,
                isr_ret          => isr_ret,
                pmp_f_deny_r     => pmp_f_deny_r,
                d_fault          => d_fault,
                trap_pc_val      => trap_pc_val,
                trap_cause_val   => trap_cause_val,
                trap_value_val   => trap_value_val,
                mtrap_disp_int   => mtrap_disp_int,
                mtrap_disp_code  => mtrap_disp_code,
                ivt_entry        => ivt_entry
            );
    end generate;

    f4_assert_proc: process(clk_cpu)
    begin
        if rising_edge(clk_cpu) then
            assert not (current_state = MEMORY_WAIT and reg_write_dp = '1'
                        and opcode /= I_LOAD_OPCODE)
                report "F4 ASSERT: reg_write_dp asserted in MEMORY_WAIT for a non-LOAD encoding"
                severity error;
            assert not (current_state = DIV_DONE and reg_write_dp = '1'
                        and is_div_op = '0')
                report "F4 ASSERT: reg_write_dp asserted in DIV_DONE for a non-DIV encoding"
                severity error;
            assert not (current_state = FPU_DONE and reg_write_dp = '1'
                        and is_fp_multicycle = '0' and is_fp_fma = '0')
                report "F4 ASSERT: reg_write_dp asserted in FPU_DONE for a non-multicycle-FP encoding"
                severity error;
            assert not (current_state = EXECUTE and fetch_bubble = '0' and instr_is_32 = '0'
                        and (lr_op = '1' or sc_op = '1' or amo_op = '1' or cboz_op = '1'
                             or fence_op = '1' or wfi_op = '1' or wrs_op = '1'
                             or is_fp_singlecycle = '1' or is_fp_multicycle = '1'
                             or is_fp_fma = '1'))
                report "F4 ASSERT: c_dec emitted a sequencer/FP encoding -- shapes B/C have no arm for it"
                severity error;
            assert not (resetn = '1' and current_state = EXECUTE and if_ahead = '1' and pc(1) = '0')
                report "IF-AHEAD ASSERT: if_ahead set at a word-aligned pc in EXECUTE"
                severity error;
            assert not (resetn = '1' and alu_control_dp(6 downto 2) = "00011"
                        and (opcode = B_OPCODE or mem_access_instr = '1'
                             or current_state = AMO_READ or current_state = AMO_WRITE))
                report "COLD ASSERT: a multiply ALU code is live in a branch or an ALU-addressed memory cycle"
                severity error;
            assert not (resetn = '1' and ALU_result /= ALU_result_base
                        and (mem_access_instr = '1' or current_state = AMO_READ or current_state = AMO_WRITE))
                report "COLD ASSERT: ALU_result differs from ALU_result_base in an ALU-addressed memory cycle"
                severity error;
            assert not (resetn = '1' and ((st_lanes_dec = '1') /= (wen_controller /= "1111")))
                report "COLD ASSERT: st_lanes_dec disagrees with wen_controller /= 1111"
                severity error;
            assert not (resetn = '1' and if_ahead = '1' and repeat_if = '1')
                report "IF-AHEAD ASSERT: if_ahead and repeat_if both set"
                severity error;
            assert not (resetn = '1' and if_ahead = '1'
                        and current_state /= EXECUTE and current_state /= MEMORY_WAIT)
                report "IF-AHEAD ASSERT: if_ahead alive outside EXECUTE and MEMORY_WAIT"
                severity error;
        end if;
    end process;
end architecture;
