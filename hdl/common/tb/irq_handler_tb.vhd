-- VestaRV: interrupt handler testbench
-- Checks priority, nesting and return handshakes against a small core model with random programs

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity irq_handler_tb is
    generic (
        -- Random seed and number of random rounds
        SEED   : positive := 1;
        ROUNDS : positive := 300
    );
end entity;

architecture sim of irq_handler_tb is
    -- === Constants and types ===
    -- Number of sources and clock period
    constant N          : positive := 8;
    constant CLK_PERIOD : time := 10 ns;

    -- Longest wait of a source that may run, in unstalled core cycles
    constant MAX_WAIT   : positive := 40;

    subtype vec is std_logic_vector(N-1 downto 0);

    -- Core states, as in vesta
    type core_state is (EXECUTE, FENCE_WAIT, MEMORY_WAIT, IRQ_REST, IRQ_SV, IRQ_JUMP);

    -- BUSY cannot be interrupted at its end, FENCE has a wait state that can
    type instr_type is (PLAIN, BUSY, FENCE, IRET);
    type int_arr is array (natural range <>) of integer;

    -- === Signal declarations ===
    -- Handler ports
    signal clk              : std_logic := '0';
    signal resetn           : std_logic := '0';
    signal irq              : vec := (others => '0');
    signal irq_en           : vec := (others => '1');
    signal irq_pri          : vec := (others => '1');
    signal irq_recursion_en : std_logic := '1';
    signal irq_active       : std_logic := '0';
    signal isr_ret          : std_logic := '0';
    signal isr_ret_done     : std_logic := '0';
    signal irq_nested       : std_logic := '0';
    signal irq_save         : std_logic := '0';
    signal irq_save_ack     : std_logic := '0';
    signal irq_restore      : std_logic := '0';
    signal irq_restore_ack  : std_logic := '0';
    signal ivt_jump         : std_logic;
    signal ivt_entry        : std_logic_vector(XLEN-1 downto 0);

    -- Test controls
    signal set_irq  : vec := (others => '0');
    signal drop_irq : vec := (others => '0');
    signal hold     : boolean := true;
    signal n_ret    : natural := 0;
    signal p_irq    : real := 0.0;
    signal p_drop   : real := 0.0;
    signal p_stall  : real := 0.0;

    -- Core model state and counters
    signal state     : core_state := EXECUTE;
    signal depth     : natural := 0;
    signal top       : integer := N;
    signal n_entry   : natural := 0;
    signal n_iret    : natural := 0;
    signal n_plain   : natural := 0;
    signal n_restore : natural := 0;
    signal n_jump    : natural := 0;
    signal entry_id  : integer := N;
    signal jump_id   : integer := N;
    signal max_depth : natural := 0;

    -- Check counter
    shared variable sb : scoreboard;

    -- Whether source a goes ahead of b; N is the main program
    function outranks(
        a   : integer;
        b   : integer;
        pri : vec) return boolean is
    begin
        if b = N then
            return true;
        elsif pri(a) = pri(b) then
            return a < b;
        else
            return pri(a) = '1';
        end if;
    end function;
begin
    -- === Device under test ===
    -- Interrupt handler
    dut: entity work.irq_handler
        generic map (
            NUM_IRQS   => N,
            DATA_WIDTH => XLEN
        )
        port map (
            clk              => clk,
            resetn           => resetn,
            irq              => irq,
            irq_en           => irq_en,
            irq_pri          => irq_pri,
            irq_recursion_en => irq_recursion_en,
            irq_active       => irq_active,
            isr_ret          => isr_ret,
            isr_ret_done     => isr_ret_done,
            irq_nested       => irq_nested,
            irq_save         => irq_save,
            irq_save_ack     => irq_save_ack,
            irq_restore      => irq_restore,
            irq_restore_ack  => irq_restore_ack,
            ivt_jump         => ivt_jump,
            ivt_entry        => ivt_entry
        );

    -- Clock
    clock_gen(clk, CLK_PERIOD);

    -- === Core model and checks ===
    -- Runs a random program with the timing of vesta, and checks every handshake
    core: process
        variable rand   : random_gen;
        variable st     : core_state;
        variable instr  : instr_type;

        -- Running ISRs, innermost last; entry 0 is the main program
        variable id     : int_arr(0 to N) := (others => N);
        variable left   : int_arr(0 to N) := (others => 0);
        variable d      : natural := 0;
        variable seen   : vec;
        variable waits  : int_arr(0 to N-1);
        variable done   : natural;
        variable req    : vec;

        -- Low while the core stalls
        variable go     : boolean;

        -- Draws the next instruction of the running program
        procedure draw is
        begin
            if d > 0 and hold and done /= n_ret then
                done := n_ret;
                instr := IRET;
            elsif d > 0 and not hold and left(d) = 0 then
                instr := IRET;
            elsif rand.frac < 0.5 then
                instr := PLAIN;
            elsif rand.frac < 0.5 then
                instr := BUSY;
            else
                instr := FENCE;
            end if;
            left(d) := maximum(left(d) - 1, 0);
        end procedure;

        -- Requests: levels that the ISR clears on entry, or that go away by themselves
        procedure draw_requests is
        begin
            req := irq or set_irq;
            for i in vec'range loop
                if rand.frac < p_irq then
                    req(i) := '1';
                end if;
                if drop_irq(i) = '1' or rand.frac < p_drop then
                    req(i) := '0';
                end if;
            end loop;
            seen := seen or (irq and irq_en);
        end procedure;

        -- Goes to the save of the context if the handler asks for it
        procedure execute_or_save is
        begin
            st := EXECUTE;
            if irq_save = '1' then
                st := IRQ_SV;
            end if;
        end procedure;

        -- The running ISR returns
        procedure leave_isr is
        begin
            if irq_recursion_en = '0' then
                sb.check(irq_nested = '0', "no return is nested without recursion");
                n_plain <= n_plain + 1;
            elsif irq_save = '0' then
                sb.check(irq_nested = to_sl(d > 1), "irq_nested tells an inner return from the last");
            end if;
            d      := d - 1;
            n_iret <= n_iret + 1;
            draw;
        end procedure;

        -- An ISR starts at the vector
        procedure enter_isr is
            constant new_id : integer := (to_integer(unsigned(ivt_entry)) - IVT_BASE_ADDR) / 4;
        begin
            sb.check(
                new_id >= 0 and new_id < N and ivt_entry(1 downto 0) = "00",
                "the vector is an entry of the table");
            if new_id < 0 or new_id >= N then
                sb.finish("IRQ_HANDLER_TB");
            end if;
            sb.check(seen(new_id) = '1', "the source was requested");
            sb.check(outranks(new_id, id(d), irq_pri), "only a higher priority preempts");
            sb.check(d = 0 or irq_recursion_en = '1', "no ISR is interrupted without recursion");
            for i in 1 to d loop
                sb.check(id(i) /= new_id, "the source is not running already");
            end loop;
            seen(new_id)  := '0';
            waits(new_id) := 0;
            req(new_id)   := '0';
            if d < N then
                d := d + 1;
            end if;
            id(d)   := new_id;
            left(d) := 0;
            if rand.frac < 0.8 then
                left(d) := integer(rand.frac * 25.0);
            end if;
            n_entry  <= n_entry + 1;
            entry_id <= new_id;
            draw;
        end procedure;

        -- One unstalled clock of the core
        procedure step is
        begin
            irq_restore_ack <= irq_restore;
            case st is
                when EXECUTE =>
                    case instr is
                        when PLAIN =>
                            draw;
                            execute_or_save;
                        when BUSY =>
                            draw;
                        when FENCE =>
                            draw;
                            st := FENCE_WAIT;
                        when IRET =>
                            st := MEMORY_WAIT;
                    end case;
                when FENCE_WAIT =>
                    execute_or_save;
                when MEMORY_WAIT =>
                    st := IRQ_REST;
                when IRQ_REST =>
                    leave_isr;
                    execute_or_save;
                when IRQ_SV =>
                    st := IRQ_JUMP;
                when IRQ_JUMP =>
                    enter_isr;
                    st := EXECUTE;
            end case;
        end procedure;

        -- A source that may run now does not wait long
        procedure check_waits is
            variable late : boolean := false;
        begin
            for i in vec'range loop
                if irq(i) = '1' and irq_en(i) = '1' and
                   (id(d) = N or (irq_recursion_en = '1' and outranks(i, id(d), irq_pri))) then
                    waits(i) := waits(i) + 1;
                    late := late or waits(i) = MAX_WAIT * N;
                else
                    waits(i) := 0;
                end if;
            end loop;
            sb.check(not late, "a source that may run is taken");
        end procedure;

        -- Reset
        procedure clear is
        begin
            st     := EXECUTE;
            instr  := PLAIN;
            d      := 0;
            done   := 0;
            seen   := (others => '0');
            waits  := (others => 0);
            go     := true;
            irq             <= (others => '0');
            irq_save_ack    <= '0';
            irq_restore_ack <= '0';
            isr_ret         <= '0';
            isr_ret_done    <= '0';
        end procedure;
    begin
        rand.seed(SEED, 77);
        loop
            if resetn = '0' then
                clear;
            elsif rising_edge(clk) then
                draw_requests;

                -- Handshakes of the handler
                if irq_restore = '1' and irq_restore_ack = '1' then
                    n_restore <= n_restore + 1;
                end if;
                if ivt_jump = '1' then
                    n_jump  <= n_jump + 1;
                    jump_id <= (to_integer(unsigned(ivt_entry)) - IVT_BASE_ADDR) / 4;
                end if;

                -- Any state may stall
                if go then
                    step;
                    check_waits;
                end if;
                sb.check(n_restore <= n_plain + 1, "no return handshake without an iret");

                -- The last clock of an iret, however long it took
                go := not (rand.frac < p_stall);
                isr_ret_done <= to_sl(st = IRQ_REST and go);

                -- After the store of the save, the bus may still show the word fetched before it
                irq_save_ack <= to_sl(st = IRQ_JUMP);
                isr_ret      <= '0';
                if instr = IRET and (st /= IRQ_JUMP or rand.frac < 0.5) then
                    isr_ret <= '1';
                end if;

                irq       <= req;
                state     <= st;
                depth     <= d;
                top       <= id(d);
                max_depth <= maximum(max_depth, d);
            end if;
            wait on clk, resetn;
        end loop;
    end process;

    -- === Test sequence ===
    -- Runs three groups by hand, then random programs, then one more group by hand
    stim: process
        variable rand : random_gen;

        -- Requests the sources in v for one clock; the core model keeps them until taken
        procedure request(v : vec) is
        begin
            set_irq <= v;
            wait_falling(clk);
            set_irq <= (others => '0');
        end procedure;

        -- Lets the running ISR return
        procedure ret is
        begin
            n_ret <= n_ret + 1;
            wait_falling(clk);
        end procedure;

        -- Waits until ISR i runs at depth d
        procedure runs(
            tag : string;
            i   : integer;
            d   : natural) is
        begin
            for k in 1 to 100 loop
                exit when depth = d and top = i;
                wait_falling(clk);
            end loop;
            wait_falling(clk, 30);
            sb.check_true(tag, depth = d and top = i);
        end procedure;

        -- Everything has returned, and every source still works
        procedure all_free(tag : string) is
            variable quiet : boolean := false;
        begin
            hold   <= false;
            p_irq  <= 0.0;
            p_drop <= 0.0;
            for k in 1 to 20000 loop
                wait_falling(clk);
                quiet := irq = vec'(others => '0') and depth = 0 and irq_active = '0';
                exit when quiet;
            end loop;
            sb.check_true(tag & ": the handler is idle after the last return", quiet);
            sb.check_true(tag & ": one iret for each ISR", n_iret = n_entry);
            sb.check_true(tag & ": one return handshake for each ISR without recursion, none with it",
                          n_restore = n_plain);
            sb.check_true(tag & ": one jump for each ISR", n_jump = n_entry and jump_id = entry_id);
            for i in vec'range loop
                p_stall <= 0.0;
                request(vec(to_unsigned(2 ** i, N)));
                for k in 1 to 200 loop
                    exit when depth = 1;
                    wait_falling(clk);
                end loop;
                sb.check(entry_id = i and depth = 1, tag & ": source " & integer'image(i) & " is still served");
                for k in 1 to 200 loop
                    exit when depth = 0 and irq_active = '0';
                    wait_falling(clk);
                end loop;
            end loop;
        end procedure;

        -- Resets with all sources enabled, with or without recursion
        procedure restart(rec : std_logic) is
        begin
            wait_falling(clk);
            resetn  <= '0';
            hold    <= true;
            n_ret   <= 0;
            p_irq   <= 0.0;
            p_drop  <= 0.0;
            p_stall <= 0.0;
            irq_en  <= (others => '1');
            irq_recursion_en <= rec;
            wait_falling(clk, 2);
            resetn <= '1';
            wait_falling(clk, 5);
        end procedure;

        -- Group 1: two levels, with one source pending behind the return
        procedure test_two_levels is
        begin
            irq_pri <= x"80";
            restart('1');
            request(x"20");
            runs("G1: source 5 runs", 5, 1);
            request(x"40");
            runs("G1: a lower source waits", 5, 1);
            request(x"08");
            runs("G1: source 3 preempts 5", 3, 2);
            request(x"10");
            runs("G1: source 4 waits for 3", 3, 2);
            ret;
            runs("G1: source 4 preempts 5 after the return of 3", 4, 2);
            ret;
            runs("G1: back in 5", 5, 1);
            request(x"08");
            runs("G1: source 3 preempts 5 again", 3, 2);
            ret;
            runs("G1: back in 5 again", 5, 1);
            ret;
            runs("G1: source 6 follows", 6, 1);
            ret;
            runs("G1: all have returned", N, 0);
            all_free("G1");
        end procedure;

        -- Group 2: three levels, the last by its priority bit
        procedure test_three_levels is
        begin
            restart('1');
            request(x"20");
            runs("G2: source 5 runs", 5, 1);
            request(x"04");
            runs("G2: source 2 preempts 5", 2, 2);
            request(x"80");
            runs("G2: source 7 preempts 2", 7, 3);
            request(x"01");
            runs("G2: source 0 waits for 7", 7, 3);
            drop_irq <= x"01";
            wait_falling(clk);
            drop_irq <= x"00";
            ret;
            runs("G2: back in 2", 2, 2);
            request(x"08");
            runs("G2: source 3 waits for 2", 2, 2);
            ret;
            runs("G2: source 3 preempts 5", 3, 2);
            ret;
            runs("G2: back in 5", 5, 1);
            ret;
            runs("G2: all have returned", N, 0);
            all_free("G2");
        end procedure;

        -- Group 3: without recursion one ISR completes before the next
        procedure test_no_recursion is
        begin
            restart('0');
            request(x"20");
            runs("G3: source 5 runs", 5, 1);
            request(x"81");
            runs("G3: sources 0 and 7 wait", 5, 1);
            ret;
            runs("G3: source 7 follows", 7, 1);
            ret;
            runs("G3: source 0 follows", 0, 1);
            ret;
            runs("G3: all have returned", N, 0);
            all_free("G3");
        end procedure;

        -- Group 4: random programs
        procedure test_random is
            variable pri : vec;
            variable r   : real;
        begin
            for k in 1 to ROUNDS loop
                exit when sb.errors > 20;
                pri := vec(to_unsigned(integer(rand.frac * 255.0), N));
                restart(to_sl(k mod 4 /= 0));
                irq_pri <= pri;
                irq_en  <= not vec(to_unsigned(integer(rand.frac * 255.0), N)) or
                           not vec(to_unsigned(k * 37 mod 256, N));
                p_irq   <= 0.05 * rand.frac ** 2;
                r := rand.frac;
                if r < 0.3 then
                    p_drop <= 0.1 * r;
                end if;
                r := rand.frac;
                if r > 0.4 then
                    p_stall <= r - 0.3;
                end if;
                hold <= false;
                wait_falling(clk, 1000);

                -- Stop the requests, and drop those that are not enabled
                p_irq    <= 0.0;
                drop_irq <= not irq_en;
                wait_falling(clk, 2);
                drop_irq <= (others => '0');
                irq_en   <= (others => '1');
                all_free("G4 round " & integer'image(k));
            end loop;
            sb.check_true("G4: the run nested deeply", max_depth >= 5);
        end procedure;

        -- Group 5: without recursion, a request that goes away in the last clock of an ISR is not taken
        procedure test_withdrawn is
        begin
            restart('0');
            request(x"20");
            runs("G5: source 5 runs", 5, 1);
            request(x"DF");
            n_ret <= n_ret + 1;

            -- The handler ends in the clock after the return handshake
            wait until irq_restore = '0';
            drop_irq <= x"FF";
            wait_falling(clk, 2);
            sb.check_true("G5: the handler has ended the ISR", irq_active = '0');
            drop_irq <= x"00";
            runs("G5: no other source runs", N, 0);
            all_free("G5");
        end procedure;
    begin
        rand.seed(SEED, 55);
        test_two_levels;
        test_three_levels;
        test_no_recursion;
        test_random;
        test_withdrawn;

        -- Negative control: this check must fail, to prove that the scoreboard can
        sb.check_true("NEGATIVE CONTROL: no ISR ran (must FAIL)", n_entry = 0);
        sb.finish("IRQ_HANDLER_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process;
end architecture;
