-- VestaRV: the core's vectored interrupt controller
-- Picks the highest-priority enabled request (irq_pri = 1 first, then the lowest index) and runs the save, vector and
-- restore handshakes with the core.
-- irq_recursion_en lets a higher-priority source preempt a running ISR; with it low, one ISR runs to completion before
-- any other is admitted.
-- Limit with irq_recursion_en high: isr_ret is a level, so an iret that the core stalls or holds back may count twice.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;

entity irq_handler is
    generic (
        NUM_IRQS   : integer := 32;
        DATA_WIDTH : integer := 32
    );
    port (
        clk              : in  std_logic;
        resetn           : in  std_logic;

        -- Requests, enables and priorities
        irq              : in  std_logic_vector(NUM_IRQS-1 downto 0);
        irq_en           : in  std_logic_vector(NUM_IRQS-1 downto 0);
        irq_pri          : in  std_logic_vector(NUM_IRQS-1 downto 0);
        irq_recursion_en : in  std_logic;

        -- Handshakes with the core
        irq_active       : out std_logic;
        isr_ret          : in  std_logic;
        irq_save         : out std_logic;
        irq_save_ack     : in  std_logic;
        irq_restore      : out std_logic;
        irq_restore_ack  : in  std_logic;
        ivt_jump         : out std_logic;
        ivt_entry        : out std_logic_vector(XLEN-1 downto 0)
    );
end irq_handler;

architecture behavioral of irq_handler is
    -- === Types and signals ===
    -- Handler states
    type irq_state_type is (
        IDLE,
        ISR_TRIGGERED,
        WAIT_SAVE_ACK,
        JUMP_TO_IVT,
        WAIT_EOI,
        CHECK_NESTED,
        IRQ_REST,
        WAIT_RESTORE_ACK,
        DECIDE_NEXT,
        RET_IN_SAVE,
        RET_AGAIN
    );
    signal current_state : irq_state_type;
    signal next_state    : irq_state_type;

    -- An IRQ index of NUM_IRQS means "none".
    signal highest_priority_irq_comb : integer range 0 to NUM_IRQS;
    signal highest_priority_irq_reg  : integer range 0 to NUM_IRQS;
    signal latched_irq               : integer range 0 to NUM_IRQS;
    signal outer_irq                 : integer range 0 to NUM_IRQS;
    signal pending_irqs_comb         : std_logic_vector(NUM_IRQS-1 downto 0);
    signal irqs_in_service           : std_logic_vector(NUM_IRQS-1 downto 0);
    signal irqs_interrupted          : std_logic_vector(NUM_IRQS-1 downto 0);
    signal irq_found                 : std_logic;
    signal irq_found_reg             : std_logic;
    signal context_saved             : std_logic;
    signal context_restored          : std_logic;
    signal single_isr_active         : std_logic;
    signal higher_priority_pending   : std_logic;
    signal nested                    : std_logic;
    signal jump_busy                 : std_logic;
    signal ret_now                   : std_logic;

    -- === Functions ===
    -- Whether one source goes ahead of another
    function has_higher_priority(
        irq_a   : integer;
        irq_b   : integer;
        pri_vec : std_logic_vector) return boolean is
    begin
        if irq_a >= NUM_IRQS or irq_b >= NUM_IRQS then
            return false;
        elsif pri_vec(irq_a) = pri_vec(irq_b) then
            return irq_a < irq_b;
        else
            return pri_vec(irq_a) = '1' and pri_vec(irq_b) = '0';
        end if;
    end function;

    -- The source that goes first, or NUM_IRQS
    function first_irq(
        irqs    : std_logic_vector;
        pri_vec : std_logic_vector) return integer is
        variable first : integer range 0 to NUM_IRQS;
    begin
        first := NUM_IRQS;
        for i in NUM_IRQS-1 downto 0 loop
            if irqs(i) = '1' then
                first := i;
            end if;
        end loop;
        for i in NUM_IRQS-1 downto 0 loop
            if irqs(i) = '1' and pri_vec(i) = '1' then
                first := i;
            end if;
        end loop;
        return first;
    end function;
begin
    -- === Request selection ===
    -- Requests that may be served now
    pending_irqs_comb <= irq and irq_en and not irqs_in_service when irq_recursion_en = '1' else
                         (others => '0') when single_isr_active = '1' else
                         irq and irq_en;

    -- The ISR that the current one interrupted. Each preemption needs a higher priority, so this is the highest one
    -- left in service; irq_pri must not change while ISRs are nested.
    outer_proc: process(irqs_in_service, latched_irq, irq_recursion_en)
    begin
        irqs_interrupted <= (others => '0');
        if irq_recursion_en = '1' then
            for i in 0 to NUM_IRQS-1 loop
                if i /= latched_irq then
                    irqs_interrupted(i) <= irqs_in_service(i);
                end if;
            end loop;
        end if;
    end process;

    outer_irq <= first_irq(irqs_interrupted, irq_pri);
    nested    <= '0' when outer_irq = NUM_IRQS else '1';

    -- While irq_save_ack is high the core still reads ivt_entry, and isr_ret means nothing.
    jump_busy <= irq_recursion_en and irq_save_ack;
    ret_now   <= isr_ret and not jump_busy;

    -- Finds the winning request
    priority_encoder: process(
        pending_irqs_comb,
        irq_pri,
        latched_irq,
        current_state,
        irq_recursion_en)
        variable temp_irq : integer range 0 to NUM_IRQS;
    begin
        temp_irq := first_irq(pending_irqs_comb, irq_pri);
        higher_priority_pending <= '0';

        -- While an ISR runs, only a source that may preempt it is reported.
        if latched_irq < NUM_IRQS and (current_state = WAIT_EOI or current_state = CHECK_NESTED) then
            if irq_recursion_en = '1' and has_higher_priority(temp_irq, latched_irq, irq_pri) then
                higher_priority_pending <= '1';
            else
                temp_irq := NUM_IRQS;
            end if;
        end if;

        highest_priority_irq_comb <= temp_irq;
    end process;

    irq_found <= '0' when highest_priority_irq_comb = NUM_IRQS else '1';

    -- === State machine ===
    -- State, sources in service and handshake flags
    sm_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            current_state <= IDLE;
            highest_priority_irq_reg <= NUM_IRQS;
            latched_irq <= NUM_IRQS;
            irq_found_reg <= '0';
            context_saved <= '0';
            context_restored <= '0';
            irqs_in_service <= (others => '0');
            single_isr_active <= '0';
        elsif rising_edge(clk) then
            highest_priority_irq_reg <= highest_priority_irq_comb;
            irq_found_reg <= irq_found;
            current_state <= next_state;

            case current_state is
                when IDLE =>
                    -- Latch the registered winner, never the live encoder: IDLE leaves on irq_found_reg, and only the
                    -- registered id agrees with it.
                    if next_state = ISR_TRIGGERED then
                        latched_irq <= highest_priority_irq_reg;
                        if highest_priority_irq_reg < NUM_IRQS then
                            irqs_in_service(highest_priority_irq_reg) <= '1';
                        end if;
                        context_saved <= '0';
                        single_isr_active <= '1';
                    end if;

                when ISR_TRIGGERED | WAIT_SAVE_ACK =>
                    if irq_save_ack = '1' then
                        context_saved <= '1';
                    end if;

                -- The running ISR ends, or a higher-priority source preempts it
                when WAIT_EOI | CHECK_NESTED | RET_AGAIN =>
                    context_restored <= '0';
                    if (next_state = IRQ_REST or next_state = WAIT_RESTORE_ACK) and latched_irq < NUM_IRQS then
                        irqs_in_service(latched_irq) <= '0';
                    elsif next_state = ISR_TRIGGERED and highest_priority_irq_reg < NUM_IRQS then
                        latched_irq <= highest_priority_irq_reg;
                        irqs_in_service(highest_priority_irq_reg) <= '1';
                        context_saved <= '0';
                    end if;

                -- The interrupted ISR has ended before the save: the new source goes back to pending
                when RET_IN_SAVE =>
                    if next_state = DECIDE_NEXT then
                        irqs_in_service(latched_irq) <= '0';
                        irqs_in_service(outer_irq) <= '0';
                    end if;

                when IRQ_REST =>
                    context_restored <= '0';

                -- The core has restored its context
                when WAIT_RESTORE_ACK =>
                    if irq_restore_ack = '1' then
                        context_restored <= '1';
                    end if;

                -- Back to the interrupted ISR, if there is one
                when DECIDE_NEXT =>
                    latched_irq <= outer_irq;
                    if nested = '0' then
                        context_saved <= '0';
                        irqs_in_service <= (others => '0');
                        single_isr_active <= '0';
                    end if;

                when others =>
                    null;
            end case;
        end if;
    end process;

    -- Next state
    next_state_logic: process(
        current_state,
        irq_found_reg,
        isr_ret,
        ret_now,
        jump_busy,
        nested,
        irq_save_ack,
        context_saved,
        higher_priority_pending,
        irq_restore_ack,
        irq_recursion_en)
        variable preempt : boolean;
    begin
        preempt := irq_recursion_en = '1' and higher_priority_pending = '1' and irq_found_reg = '1';
        next_state <= current_state;

        case current_state is
            when IDLE =>
                if irq_found_reg = '1' then
                    next_state <= ISR_TRIGGERED;
                end if;

            when ISR_TRIGGERED =>
                if nested = '1' and isr_ret = '1' then
                    next_state <= RET_IN_SAVE;
                elsif irq_save_ack /= '1' and context_saved = '0' then
                    next_state <= WAIT_SAVE_ACK;
                else
                    next_state <= JUMP_TO_IVT;
                end if;

            when WAIT_SAVE_ACK =>
                if irq_save_ack = '1' then
                    next_state <= JUMP_TO_IVT;
                elsif nested = '1' and isr_ret = '1' then
                    next_state <= RET_IN_SAVE;
                end if;

            -- isr_ret was the interrupted ISR's iret, or only its fetch if the core acknowledges the save
            when RET_IN_SAVE =>
                if irq_save_ack = '1' then
                    next_state <= JUMP_TO_IVT;
                elsif irq_restore_ack = '1' then
                    next_state <= DECIDE_NEXT;
                end if;

            when JUMP_TO_IVT =>
                next_state <= WAIT_EOI;

            when CHECK_NESTED =>
                if preempt then
                    next_state <= ISR_TRIGGERED;
                else
                    next_state <= WAIT_EOI;
                end if;

            when WAIT_EOI =>
                if ret_now = '1' then
                    next_state <= IRQ_REST;
                elsif preempt and jump_busy = '0' then
                    next_state <= CHECK_NESTED;
                end if;

            when IRQ_REST =>
                next_state <= WAIT_RESTORE_ACK;

            when WAIT_RESTORE_ACK =>
                if irq_restore_ack = '1' then
                    next_state <= DECIDE_NEXT;
                end if;

            when DECIDE_NEXT =>
                if nested = '0' then
                    next_state <= IDLE;
                elsif isr_ret = '1' then
                    next_state <= RET_AGAIN;
                else
                    next_state <= WAIT_EOI;
                end if;

            -- isr_ret is still high: if it stays, the interrupted ISR returns at once. Its iret has already begun, so
            -- the restore starts here.
            when RET_AGAIN =>
                if isr_ret = '1' then
                    next_state <= WAIT_RESTORE_ACK;
                else
                    next_state <= WAIT_EOI;
                end if;

            when others =>
                next_state <= IDLE;
        end case;
    end process;

    -- === Outputs ===
    -- Save, restore and jump requests to the core
    irq_save <= '1' when (current_state = ISR_TRIGGERED or current_state = WAIT_SAVE_ACK) and
                         context_saved = '0' and not (nested = '1' and isr_ret = '1') else '0';
    irq_restore <= '1' when current_state = IRQ_REST or
                            (current_state = RET_IN_SAVE and irq_save_ack = '0') or
                            (current_state = RET_AGAIN and isr_ret = '1') or
                            (current_state = WAIT_RESTORE_ACK and context_restored = '0') else '0';
    ivt_jump <= '1' when current_state = JUMP_TO_IVT else '0';

    -- Address of the vector table entry
    ivt_entry <= std_logic_vector(to_unsigned(IVT_BASE_ADDR + latched_irq * 4, 32)) when latched_irq < NUM_IRQS else
                 (others => '0');
    irq_active <= '0' when current_state = IDLE else '1';
end behavioral;
