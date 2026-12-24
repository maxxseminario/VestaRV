-- VestaRV: next state of the core
-- vesta.vhd holds the state register, and decides there what EXECUTE does (exec_next).
library IEEE;
use IEEE.std_logic_1164.all;
use work.vesta_pkg.all;

entity fsm_unit is
    port (
        resetn         : in  std_logic;
        current_state  : in  cpu_state;

        -- What EXECUTE decided
        exec_next      : in  cpu_state;
        exec_advance   : in  std_logic;
        exec_divert    : in  std_logic;

        -- Faults, and diversion to an interrupt or halt
        d_fault        : in  std_logic;
        fault_state    : in  cpu_state;
        divert         : in  std_logic;
        divert_state   : in  cpu_state;
        dbg_halt_take  : in  std_logic;

        -- Interrupt return and sleep
        isr_ret        : in  std_logic;
        irq_nested     : in  std_logic;
        sleep_cpu      : in  std_logic;
        std_wfi_wake   : in  std_logic;

        -- Ends of the multi-cycle operations
        alu_done       : in  std_logic;
        fpu_done_sig   : in  std_logic;
        pause_done     : in  std_logic;
        wrs_wake       : in  std_logic;
        cboz_last      : in  std_logic;
        zcm_last       : in  std_logic;
        zcm_is_popret  : in  std_logic;
        zcm_is_popretz : in  std_logic;

        -- Next state, and whether the PC moves on
        next_state     : out cpu_state;
        pc_en          : out std_logic
    );
end entity fsm_unit;

architecture behave of fsm_unit is
begin
    -- === Next state ===
    -- Next state, PC advance and diversion to an interrupt or halt
    next_state_logic: process(all)
        variable may_divert : boolean;

        -- Leaves for s with the PC held; without it, a state fetches from the next PC.
        procedure step_to(s : cpu_state) is
        begin
            next_state <= s;
            pc_en      <= '0';
        end procedure;
    begin
        next_state <= EXECUTE;
        pc_en      <= '1';
        may_divert := false;

        case current_state is
            when EXECUTE =>
                next_state <= exec_next;
                pc_en      <= exec_advance;
                may_divert := exec_divert = '1';

            -- Sleep, loads and stores
            when SLEEPING =>
                if std_wfi_wake = '0' then step_to(SLEEPING); end if;
                may_divert := true;
            when MEMORY_WAIT =>
                -- An iret finishes in IRQ_REST: a divert here would resume behind it.
                if isr_ret = '1' then step_to(IRQ_REST); end if;
                may_divert := isr_ret = '0';

            -- Divide and floating point
            when DIV_WAIT =>
                if alu_done = '1' then
                    step_to(DIV_DONE);
                else
                    step_to(DIV_WAIT);
                end if;
            when FPU_FETCH3 =>
                step_to(FPU_WAIT);
            when FPU_WAIT =>
                if fpu_done_sig = '1' then
                    step_to(FPU_DONE);
                else
                    step_to(FPU_WAIT);
                end if;
            when DIV_DONE | FPU_DONE | AMO_COMPLETE =>
                may_divert := true;

            -- Interrupts and traps
            when IRQ_SV =>
                step_to(IRQ_JUMP);
            when IRQ_REST =>
                -- Only the outermost return may go back to sleep
                if sleep_cpu = '1' and irq_nested = '0' then step_to(SLEEPING); end if;
                may_divert := true;
            when TRAP_STATE =>
                if dbg_halt_take = '1' then
                    step_to(DBG_SV);
                else
                    step_to(TRAP_STATE);
                end if;
            when MTRAP_SV =>
                step_to(MTRAP_JUMP);
            -- An instruction that these lead to may lead back here without another chance to divert.
            when MTRAP_JUMP | MTRAP_RET | ZCM_JT_WB | FENCE_WAIT =>
                may_divert := true;

            -- Atomics
            when AMO_READ      => step_to(AMO_WRITEBACK);
            when AMO_WRITEBACK => step_to(AMO_COMPUTE);
            when AMO_COMPUTE   => step_to(AMO_WRITE);
            when AMO_WRITE | LR_READ | SC_CHECK =>
                next_state <= AMO_COMPLETE;
                may_divert := true;

            -- Pause and reservation waits
            when PAUSE_WAIT =>
                if pause_done = '0' then step_to(PAUSE_WAIT); end if;
            when WRS_WAIT =>
                if wrs_wake = '0' then step_to(WRS_WAIT); end if;

            -- Cache-block zero
            when CBOZ_WRITE => step_to(CBOZ_GAP);
            when CBOZ_GAP =>
                if cboz_last = '1' then
                    step_to(MEMORY_WAIT);
                else
                    step_to(CBOZ_WRITE);
                end if;

            -- Zcm sequences
            when ZCM_PUSH_ST => step_to(ZCM_PUSH_GAP);
            when ZCM_PUSH_GAP =>
                if zcm_last = '1' then
                    step_to(ZCM_SP_COMMIT);
                else
                    step_to(ZCM_PUSH_ST);
                end if;
            when ZCM_POP_LD => step_to(ZCM_POP_WB);
            when ZCM_POP_WB =>
                if zcm_last = '0' then
                    step_to(ZCM_POP_LD);
                elsif zcm_is_popretz = '1' then
                    step_to(ZCM_A0Z);
                else
                    step_to(ZCM_SP_COMMIT);
                end if;
            when ZCM_A0Z => step_to(ZCM_SP_COMMIT);
            when ZCM_SP_COMMIT =>
                if zcm_is_popret = '1' then
                    step_to(ZCM_RET);
                else
                    step_to(MEMORY_WAIT);
                end if;
            when ZCM_MV1   => step_to(ZCM_MV2);
            when ZCM_MV2   => step_to(MEMORY_WAIT);
            when ZCM_JT_LD => step_to(ZCM_JT_WB);

            -- The remaining states load a new PC and fetch from it, as does a corrupted encoding.
            when others => null;
        end case;

        -- Outside EXECUTE, only the CBOZ and ZCM memory states can raise d_fault.
        if d_fault = '1' and current_state /= EXECUTE then
            step_to(fault_state);
        end if;

        -- A pending interrupt or halt takes over
        if may_divert and divert = '1' then
            step_to(divert_state);
        end if;
        if resetn = '0' then
            next_state <= INITIALIZE;
        end if;
    end process;
end architecture behave;