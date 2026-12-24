-- VestaRV: interrupt handler testbench
-- Checks priority, nesting and return handshakes against a small core model with random programs

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
library std;
use std.env.all;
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
    signal finish   : natural := 0;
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
    signal served    : vec := (others => '0');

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
    clk <= not clk after CLK_PERIOD / 2;

    -- === Core model and checks ===
    -- Runs a random program with the timing of vesta, and checks every handshake
    core: process(clk, resetn)
        variable s1        : positive := SEED;
        variable s2        : positive := 77;
        variable r         : real;
        variable st        : core_state;
        variable instr     : instr_type;

        -- Running ISRs, innermost last; entry 0 is the main program
        variable id        : int_arr(0 to N) := (others => N);
        variable left      : int_arr(0 to N) := (others => 0);
        variable d         : natural := 0;
        variable seen      : vec;
        variable waits     : int_arr(0 to N-1);
        variable new_id    : integer;
        variable done      : natural;
        variable req       : vec;
        variable late      : boolean;
        variable go        : boolean;

        -- True with probability p
        impure function chance(p : real) return boolean is
        begin
            uniform(s1, s2, r);
            return r < p;
        end function;

        -- Reports failures only
        procedure expect(
            tag  : string;
            cond : boolean) is
        begin
            if not cond then
                sb.check_true(tag & " at " & time'image(now), false);
            end if;
        end procedure;

        -- Draws the next instruction of the running program
        procedure draw is
        begin
            if d > 0 and hold and done /= finish then
                done := finish;
                instr := IRET;
            elsif d > 0 and not hold and left(d) = 0 then
                instr := IRET;
            elsif chance(0.5) then
                instr := PLAIN;
            elsif chance(0.5) then
                instr := BUSY;
            else
                instr := FENCE;
            end if;
            left(d) := maximum(left(d) - 1, 0);
        end procedure;
    begin
        if resetn = '0' then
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
        elsif rising_edge(clk) then
            -- Requests: levels that the ISR clears on entry, or that go away by themselves
            req := irq or set_irq;
            for i in vec'range loop
                if chance(p_irq) then
                    req(i) := '1';
                end if;
                if drop_irq(i) = '1' or chance(p_drop) then
                    req(i) := '0';
                end if;
            end loop;
            seen := seen or (irq and irq_en);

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
                irq_restore_ack <= irq_restore;
                case st is
                    when EXECUTE =>
                        case instr is
                            when PLAIN =>
                                draw;
                                if irq_save = '1' then
                                    st := IRQ_SV;
                                end if;
                            when BUSY =>
                                draw;
                            when FENCE =>
                                draw;
                                st := FENCE_WAIT;
                            when IRET =>
                                st := MEMORY_WAIT;
                        end case;
                    when FENCE_WAIT =>
                        st := EXECUTE;
                        if irq_save = '1' then
                            st := IRQ_SV;
                        end if;
                    when MEMORY_WAIT =>
                        st := IRQ_REST;
                    when IRQ_REST =>
                        if irq_recursion_en = '0' then
                            expect("no return is nested without recursion", irq_nested = '0');
                            n_plain <= n_plain + 1;
                        elsif irq_save = '0' then
                            expect("irq_nested tells an inner return from the last", (irq_nested = '1') = (d > 1));
                        end if;
                        d      := d - 1;
                        n_iret <= n_iret + 1;
                        draw;
                        st := EXECUTE;
                        if irq_save = '1' then
                            st := IRQ_SV;
                        end if;
                    when IRQ_SV =>
                        st := IRQ_JUMP;

                    -- An ISR starts at the vector
                    when IRQ_JUMP =>
                        new_id := (to_integer(unsigned(ivt_entry)) - IVT_BASE_ADDR) / 4;
                        expect("the vector is an entry of the table",
                               new_id >= 0 and new_id < N and ivt_entry(1 downto 0) = "00");
                        if new_id < 0 or new_id >= N then
                            sb.report_summary("IRQ_HANDLER TB");
                            stop;
                        end if;
                        expect("the source was requested", seen(new_id) = '1');
                        expect("only a higher priority preempts", outranks(new_id, id(d), irq_pri));
                        expect("no ISR is interrupted without recursion", d = 0 or irq_recursion_en = '1');
                        for i in 1 to d loop
                            expect("the source is not running already", id(i) /= new_id);
                        end loop;
                        seen(new_id)  := '0';
                        waits(new_id) := 0;
                        req(new_id)   := '0';
                        if d < N then
                            d := d + 1;
                        end if;
                        id(d)   := new_id;
                        left(d) := 0;
                        if chance(0.8) then
                            uniform(s1, s2, r);
                            left(d) := integer(r * 25.0);
                        end if;
                        n_entry        <= n_entry + 1;
                        entry_id       <= new_id;
                        served(new_id) <= '1';
                        draw;
                        st := EXECUTE;
                end case;

                -- A source that may run now does not wait long
                late := false;
                for i in vec'range loop
                    if irq(i) = '1' and irq_en(i) = '1' and
                       (id(d) = N or (irq_recursion_en = '1' and outranks(i, id(d), irq_pri))) then
                        waits(i) := waits(i) + 1;
                        late := late or waits(i) = MAX_WAIT * N;
                    else
                        waits(i) := 0;
                    end if;
                end loop;
                expect("a source that may run is taken", not late);
            end if;

            -- A return handshake belongs to an iret that has begun
            expect("no return handshake without an iret", n_restore <= n_plain + 1);

            -- The last clock of an iret, however long it took
            go := not chance(p_stall);
            isr_ret_done <= '0';
            if st = IRQ_REST and go then
                isr_ret_done <= '1';
            end if;

            irq     <= req;
            state   <= st;
            depth   <= d;
            top     <= id(d);
            isr_ret <= '0';
            irq_save_ack <= '0';
            if d > max_depth then
                max_depth <= d;
            end if;
            if st = IRQ_JUMP then
                irq_save_ack <= '1';
            end if;

            -- After the store of the save, the bus may still show the word fetched before it
            if instr = IRET and (st /= IRQ_JUMP or chance(0.5)) then
                isr_ret <= '1';
            end if;
        end if;
    end process;

    -- === Test sequence ===
    -- Runs three groups by hand, then random programs
    stim: process
        variable s1 : positive := SEED;
        variable s2 : positive := 55;
        variable r  : real;

        -- Waits some clock cycles
        procedure tick(count : natural) is
        begin
            for i in 1 to count loop
                wait until falling_edge(clk);
            end loop;
        end procedure;

        -- Requests the sources in v for one clock; the core model keeps them until taken
        procedure request(v : vec) is
        begin
            set_irq <= v;
            tick(1);
            set_irq <= (others => '0');
        end procedure;

        -- Lets the running ISR return
        procedure ret is
        begin
            finish <= finish + 1;
            tick(1);
        end procedure;

        -- Waits until ISR i runs at depth d
        procedure runs(
            tag : string;
            i   : integer;
            d   : natural) is
        begin
            for k in 1 to 100 loop
                exit when depth = d and top = i;
                tick(1);
            end loop;
            tick(30);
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
                tick(1);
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
                    tick(1);
                end loop;
                if entry_id /= i or depth /= 1 then
                    sb.check_true(tag & ": source " & integer'image(i) & " is still served", false);
                end if;
                for k in 1 to 200 loop
                    exit when depth = 0 and irq_active = '0';
                    tick(1);
                end loop;
            end loop;
        end procedure;

        -- Resets with all sources enabled, with or without recursion
        procedure restart(rec : std_logic) is
        begin
            tick(1);
            resetn  <= '0';
            hold    <= true;
            finish  <= 0;
            p_irq   <= 0.0;
            p_drop  <= 0.0;
            p_stall <= 0.0;
            irq_en  <= (others => '1');
            irq_recursion_en <= rec;
            tick(2);
            resetn <= '1';
            tick(5);
        end procedure;
    begin
        -- GROUP 1: two levels, with one source pending behind the return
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

        -- GROUP 2: three levels, the last by its priority bit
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
        tick(1);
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

        -- GROUP 3: without recursion one ISR completes before the next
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

        -- GROUP 4: random programs
        for k in 1 to ROUNDS loop
            exit when sb.errors > 20;
            uniform(s1, s2, r);
            if k mod 4 = 0 then
                restart('0');
            else
                restart('1');
            end if;
            irq_pri <= vec(to_unsigned(integer(r * 255.0), N));
            uniform(s1, s2, r);
            irq_en  <= not vec(to_unsigned(integer(r * 255.0), N)) or not vec(to_unsigned(k * 37 mod 256, N));
            uniform(s1, s2, r);
            p_irq   <= 0.05 * r ** 2;
            uniform(s1, s2, r);
            p_drop  <= 0.0;
            if r < 0.3 then
                p_drop <= 0.1 * r;
            end if;
            uniform(s1, s2, r);
            if r > 0.4 then
                p_stall <= r - 0.3;
            end if;
            hold    <= false;
            tick(1000);
            p_irq   <= 0.0;
            drop_irq <= not irq_en;
            tick(2);
            drop_irq <= (others => '0');
            irq_en   <= (others => '1');
            all_free("G4 round " & integer'image(k));
        end loop;
        sb.check_true("G4: the run nested deeply", max_depth >= 5);

        -- Negative control: this check must fail, to prove that the scoreboard can
        sb.check_true("NEGATIVE CONTROL: no ISR ran (must FAIL)", n_entry = 0);

        -- Verdict: exactly one error, from the negative control
        sb.report_summary("IRQ_HANDLER TB");
        if sb.errors = 1 then
            report "IRQ_HANDLER_TB PASS (1 expected negative-control failure)" severity note;
        else
            report "IRQ_HANDLER_TB FAIL (expected exactly 1 failure [negative control], got " &
                   integer'image(sb.errors) & ")" severity warning;
        end if;
        stop;
        wait;
    end process;
end architecture;
