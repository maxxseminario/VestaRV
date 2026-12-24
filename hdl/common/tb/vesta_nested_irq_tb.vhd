-- VestaRV: nested vectored interrupts on the bare core
-- Random interrupts, bus stalls and sleeps with small programs, checked against a model of the running ISRs

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;
use work.prog_tb_pkg.all;

entity vesta_nested_irq_tb is
    generic (
        -- Random seed and number of rounds in each group
        SEED   : positive := 1;
        ROUNDS : positive := 25
    );
end entity;

architecture sim of vesta_nested_irq_tb is
    -- === Constants and types ===
    -- Number of sources and clock period
    constant N          : positive := 8;
    constant CLK_PERIOD : time := 10 ns;

    -- Longest wait of a source that may run, and longest ISR, in unstalled cycles
    constant MAX_WAIT   : positive := 60;
    constant MAX_ISR    : positive := 200;

    -- Program addresses
    constant RAM_BASE   : natural := IVT_BASE_ADDR;
    constant ISR_BASE   : natural := RAM_BASE + 16#100#;
    constant ISR_SIZE   : natural := 16#40#;
    constant MAIN_BASE  : natural := RAM_BASE + 16#400#;
    constant RAM_WORDS  : natural := 1024;

    -- Bench ports, as offsets from the port page
    constant PORT_PAGE  : natural := 16#F#;
    constant PORT_ENTER : natural := 16#000#;
    constant PORT_EXIT  : natural := 16#080#;
    constant PORT_MAIN  : natural := 16#100#;
    constant PORT_SLEEP : natural := 16#104#;
    constant PORT_LOOPS : natural := 16#200#;
    constant PORT_WAKE  : natural := 16#204#;
    constant PORT_NAP   : natural := 16#208#;

    subtype vec is std_logic_vector(N-1 downto 0);
    type ram_t is array (0 to RAM_WORDS-1) of word_t;
    type int_arr is array (natural range <>) of integer;

    -- === Program ===
    -- Custom instructions
    constant IRET_INSTR  : word_t := IRET_FN7 & "0000000000" & IRET_FN3 & "00000" & CUSTOM_OPCODE;
    constant SLEEP_INSTR : word_t := SLEEP_FN7 & "0000000000" & SLP_FN3 & "00000" & CUSTOM_OPCODE;
    constant WAKE_INSTR  : word_t := WAKE_FN7 & "0000000000" & SLP_FN3 & "00000" & CUSTOM_OPCODE;

    -- Vectors, one ISR for each source and a main program that sleeps now and then
    function program return ram_t is
        variable m : ram_t := (others => (others => '0'));
        variable a : natural;
        variable r : natural;
    begin
        for i in 0 to N-1 loop
            m(i)      := jump(ISR_BASE - RAM_BASE + i * (ISR_SIZE - 4));
            a         := (ISR_BASE - RAM_BASE + i * ISR_SIZE) / 4;
            r         := 16 + i;
            m(a)      := sw(0, 8, PORT_ENTER + 4 * i);
            m(a + 1)  := lw(r, 8, PORT_LOOPS);
            m(a + 2)  := branch(0, r, 0, 12);
            m(a + 3)  := addi(r, r, -1);
            m(a + 4)  := jump(-8);
            m(a + 5)  := lw(r, 8, PORT_WAKE);
            m(a + 6)  := branch(0, r, 0, 8);
            m(a + 7)  := WAKE_INSTR;
            m(a + 8)  := sw(0, 8, PORT_EXIT + 4 * i);
            m(a + 9)  := IRET_INSTR;
        end loop;
        a        := (MAIN_BASE - RAM_BASE) / 4;
        m(a)     := lui(2, 9);
        m(a + 1) := lui(8, PORT_PAGE);
        m(a + 2) := sw(0, 8, PORT_MAIN);
        m(a + 3) := lw(6, 8, PORT_NAP);
        m(a + 4) := branch(0, 6, 0, -8);
        m(a + 5) := sw(0, 8, PORT_SLEEP);
        m(a + 6) := SLEEP_INSTR;
        m(a + 7) := jump(-20);
        return m;
    end function;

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

    -- === Signal declarations ===
    -- Core ports
    signal clk              : std_logic := '0';
    signal resetn           : std_logic := '0';
    signal data_addr        : word_t;
    signal wen              : std_logic_vector(3 downto 0);
    signal write_data       : word_t;
    signal read_data        : word_t := (others => '0');
    signal mem_ready        : std_logic := '1';
    signal irq              : vec := (others => '0');
    signal irq_pri          : vec := (others => '0');
    signal irq_recursion_en : std_logic := '1';

    -- Test controls
    signal set_irq  : vec := (others => '0');
    signal drop_irq : vec := (others => '0');
    signal p_irq   : real := 0.0;
    signal p_stall : real := 0.0;
    signal p_nap   : real := 0.0;
    signal p_wake  : real := 0.0;

    -- Model state for the test sequence
    signal depth     : natural := 0;
    signal top       : integer := N;
    signal failed    : boolean := false;
    signal n_main    : natural := 0;
    signal n_nap     : natural := 0;
    signal n_isr     : natural := 0;

    -- Return handshake inside the core
    signal irq_restore : std_logic;

    -- Deepest nesting so far
    signal max_depth : natural := 0;

    -- Check counter
    shared variable sb : scoreboard;
begin
    -- === Device under test ===
    -- Bare core that starts in the main program
    dut: entity work.vesta
        generic map (
            PC_RST_VAL => std_logic_vector(to_unsigned(MAIN_BASE, XLEN)),
            NUM_IRQS   => N
        )
        port map (
            clk              => clk,
            resetn           => resetn,
            sleep            => '0',
            clk_cpu          => open,
            data_addr        => data_addr,
            wen              => wen,
            write_data       => write_data,
            read_data        => read_data,
            mask             => data_addr(1 downto 0),
            mem_ready        => mem_ready,
            lr_sc_bus        => open,
            amo_lock         => open,
            irq_vector       => irq,
            irq_priority     => irq_pri,
            irq_en           => (others => '1'),
            irq_recursion_en => irq_recursion_en,
            isr_ret          => open,
            dbg_halted       => open,
            trap_flag        => open,
            a0               => open
        );

    irq_restore <= << signal .vesta_nested_irq_tb.dut.irq_restore : std_logic >>;

    -- Clock
    clock_gen(clk, CLK_PERIOD);

    -- === Memory, ports and checks ===
    -- Serves the bus with random stalls, and follows the ISRs by their stores to the ports
    bus_proc: process
        variable rand   : random_gen;
        variable ram    : ram_t;
        variable req    : vec;

        -- Running ISRs, innermost last; entry 0 is the main program
        variable id     : int_arr(0 to N) := (others => N);
        variable d      : natural := 0;
        variable seen   : vec;
        variable waits  : int_arr(0 to N-1);
        variable busy   : natural;
        variable napped : boolean;
        variable woken  : boolean;
        variable bad    : boolean;

        -- One check; only the first failure of a round counts
        procedure expect(
            tag  : string;
            cond : boolean) is
        begin
            sb.check(cond or bad, tag);
            bad := bad or not cond;
        end procedure;

        -- Program and stack
        procedure access_memory is
            constant i : natural := (to_integer(unsigned(data_addr(15 downto 0))) / 4) mod RAM_WORDS;
        begin
            for b in 0 to 3 loop
                if wen(b) = '0' then
                    ram(i)(8 * b + 7 downto 8 * b) := write_data(8 * b + 7 downto 8 * b);
                end if;
            end loop;
            read_data <= ram(i);
        end procedure;

        -- Random choices of the program
        procedure read_port(offset : natural) is
        begin
            read_data <= (others => '0');
            case offset is
                when PORT_LOOPS =>
                    if rand.frac < 0.6 then
                        read_data <= u(integer(rand.frac * 20.0), 32);
                    end if;
                when PORT_WAKE =>
                    if rand.frac < p_wake then
                        read_data <= x"00000001";
                        woken := true;
                    end if;
                when PORT_NAP =>
                    if rand.frac < p_nap then
                        read_data <= x"00000001";
                    end if;
                when others =>
                    expect("only the ports are read", false);
            end case;
        end procedure;

        -- ISR i starts
        procedure enter_isr(i : natural) is
        begin
            expect("the source was requested", seen(i) = '1');
            expect("only a higher priority preempts", outranks(i, id(d), irq_pri));
            expect("no ISR is interrupted without recursion", d = 0 or irq_recursion_en = '1');
            for k in 1 to d loop
                expect("the source is not running already", id(k) /= i);
            end loop;
            seen(i)  := '0';
            req(i)   := '0';
            waits(i) := 0;
            busy     := 0;
            if d < N then
                d := d + 1;
            end if;
            id(d) := i;
            n_isr <= n_isr + 1;
        end procedure;

        -- ISR i is about to return
        procedure leave_isr(i : natural) is
        begin
            expect("the innermost ISR returns", d > 0 and id(d) = i);
            busy := 0;
            if d > 0 then
                d := d - 1;
            end if;
        end procedure;

        -- The main program goes on, or is about to sleep
        procedure run_main(sleeps : boolean) is
        begin
            expect("the main program runs only when no ISR does", d = 0);
            expect("the main program sleeps until an ISR wakes it", not napped or woken);
            napped := sleeps;
            woken  := false;
            if napped then
                n_nap <= n_nap + 1;
            end if;
            n_main <= n_main + 1;
        end procedure;

        -- A source that may run now does not wait long, and an ISR ends
        procedure check_progress is
        begin
            for k in vec'range loop
                if irq(k) = '1' and req(k) = '1' and
                   (d = 0 or (irq_recursion_en = '1' and outranks(k, id(d), irq_pri))) then
                    waits(k) := waits(k) + 1;
                else
                    waits(k) := 0;
                end if;
                expect("a source that may run is taken", waits(k) < MAX_WAIT);
            end loop;
            busy := busy + 1;
            expect("the running ISR goes on", d = 0 or busy < MAX_ISR);
        end procedure;

        -- One bus access
        procedure serve is
            constant offset : natural := to_integer(unsigned(data_addr(11 downto 0)));
            constant i      : natural := (offset / 4) mod N;
        begin
            if data_addr(31 downto 12) /= u(PORT_PAGE, 20) then
                access_memory;
            elsif wen = "1111" then
                read_port(offset);
            elsif offset < PORT_EXIT then
                enter_isr(i);
            elsif offset < PORT_MAIN then
                leave_isr(i);
            else
                run_main(sleeps => offset = PORT_SLEEP);
            end if;
        end procedure;

        -- Start of a round
        procedure clear is
        begin
            ram       := program;
            d         := 0;
            seen      := (others => '0');
            waits     := (others => 0);
            busy      := 0;
            napped    := false;
            woken     := false;
            bad       := false;
            irq       <= (others => '0');
            mem_ready <= '1';
            read_data <= ram((MAIN_BASE - RAM_BASE) / 4);
            depth     <= 0;
            top       <= N;
            failed    <= false;
            n_main    <= 0;
        end procedure;
    begin
        rand.seed(SEED, 77);
        loop
            if resetn = '0' then
                clear;
            elsif rising_edge(clk) then
                -- Requests: levels that the ISR clears on entry, or that the test withdraws
                req := (irq or set_irq) and not drop_irq;
                for k in vec'range loop
                    if rand.frac < p_irq then
                        req(k) := '1';
                    end if;
                end loop;
                seen := seen or irq;

                if mem_ready = '1' then
                    serve;
                    check_progress;
                end if;

                irq       <= req;
                depth     <= d;
                top       <= id(d);
                failed    <= bad;
                mem_ready <= not to_sl(rand.frac < p_stall);
                max_depth <= maximum(max_depth, d);
            end if;
            wait on clk, resetn;
        end loop;
    end process;

    -- === Test sequence ===
    -- Four groups of random rounds, and one by hand
    stim: process
        variable rand : random_gen;

        -- Waits some clock cycles, or until a check fails
        procedure tick(count : natural) is
        begin
            for k in 1 to count loop
                exit when failed;
                wait until falling_edge(clk);
            end loop;
        end procedure;

        -- Waits until every ISR has returned
        procedure settle(tag : string) is
            variable quiet : natural := 0;
        begin
            for k in 1 to 20000 loop
                exit when quiet = 60 or failed;
                tick(1);
                quiet := quiet + 1;
                if irq /= vec'(others => '0') or depth /= 0 then
                    quiet := 0;
                end if;
            end loop;
            sb.check(failed or quiet = 60, tag & ": all ISRs have returned");
        end procedure;

        -- Runs random rounds with the given features
        procedure group_of(
            tag   : string;
            rec   : std_logic;
            stall : boolean;
            nap   : boolean) is
            constant before    : natural := sb.errors;
            variable seen_main : natural;
        begin
            for k in 1 to ROUNDS loop
                exit when sb.errors - before > 2;
                resetn <= '0';
                wait for 2 * CLK_PERIOD;
                wait until falling_edge(clk);
                irq_recursion_en <= rec;
                irq_pri <= u(integer(rand.frac * 255.0), N);
                p_irq   <= 0.002 + 0.02 * rand.frac ** 2;
                p_wake  <= 0.3;
                p_stall <= 0.0;
                p_nap   <= 0.0;
                if stall then
                    p_stall <= 0.8 * rand.frac;
                end if;
                if nap then
                    p_nap <= 0.3;
                end if;
                wait until falling_edge(clk);
                resetn <= '1';
                tick(6000);

                -- Everything returns, and every source still works
                p_irq   <= 0.0;
                p_stall <= 0.0;
                settle(tag);
                for i in vec'range loop
                    exit when failed;
                    set_irq <= u(2 ** i, N);
                    tick(1);
                    set_irq <= (others => '0');
                    settle(tag);
                end loop;

                -- A wake lets the main program go on
                p_nap     <= 0.0;
                p_wake    <= 1.0;
                set_irq   <= u(1, N);
                tick(1);
                set_irq   <= (others => '0');
                settle(tag);
                seen_main := n_main;
                tick(50);
                sb.check(failed or n_main > seen_main, tag & ": the main program goes on after a wake");
            end loop;
            report "vesta_nested_irq_tb: " & tag & ": " & integer'image(sb.errors - before) & " failed";
        end procedure;

        -- Without recursion, a request that goes away in the last clock of an ISR is not taken
        procedure test_withdrawn is
            variable before : natural;
        begin
            p_irq   <= 0.0;
            p_stall <= 0.0;
            p_nap   <= 0.0;
            for i in vec'range loop
                before  := n_isr;
                set_irq <= u(2 ** i, N);
                tick(1);
                set_irq <= (others => '0');
                wait until depth = 1 for 100 * CLK_PERIOD;
                tick(1);
                set_irq <= not u(2 ** i, N);
                tick(1);
                set_irq <= (others => '0');

                -- The handler ends in the clock after the return handshake
                wait until irq_restore = '0' for MAX_ISR * CLK_PERIOD;
                drop_irq <= (others => '1');
                tick(2);
                drop_irq <= (others => '0');
                settle("G5 not nested, withdrawn requests");
                sb.check(n_isr = before + 1, "G5: only source " & integer'image(i) & " runs");
            end loop;
        end procedure;
    begin
        rand.seed(SEED, 55);
        group_of("G1 nested, bus stalls", '1', true, false);
        group_of("G2 nested, main program sleeps", '1', false, true);
        group_of("G3 nested, bus stalls and sleep", '1', true, true);
        sb.check_true("the ISRs nested deeply", max_depth >= 5);
        group_of("G4 not nested, bus stalls and sleep", '0', true, true);
        sb.check_true("the main program slept", n_nap > ROUNDS);
        test_withdrawn;

        sb.finish("VESTA_NESTED_IRQ_TB");
        wait;
    end process;
end architecture;
