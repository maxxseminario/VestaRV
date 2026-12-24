-- VestaRV: nested vectored interrupts on the bare core
-- Random interrupts, bus stalls and sleeps with small programs, checked against a model of the running ISRs

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
library std;
use std.env.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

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
    subtype word is std_logic_vector(31 downto 0);
    type ram_t is array (0 to RAM_WORDS-1) of word;
    type int_arr is array (natural range <>) of integer;

    -- === Program ===
    -- Instructions of the program
    function lui(rd : natural; imm : natural) return word is
    begin
        return std_logic_vector(to_unsigned(imm, 20)) & std_logic_vector(to_unsigned(rd, 5)) & U_LUI_OPCODE;
    end function;

    function addi(rd : natural; rs1 : natural; imm : integer) return word is
    begin
        return std_logic_vector(to_signed(imm, 12)) & std_logic_vector(to_unsigned(rs1, 5)) & "000" &
               std_logic_vector(to_unsigned(rd, 5)) & "0010011";
    end function;

    function lw(rd : natural; rs1 : natural; imm : natural) return word is
    begin
        return std_logic_vector(to_unsigned(imm, 12)) & std_logic_vector(to_unsigned(rs1, 5)) & "010" &
               std_logic_vector(to_unsigned(rd, 5)) & "0000011";
    end function;

    function sw(rs2 : natural; rs1 : natural; imm : natural) return word is
        variable i : std_logic_vector(11 downto 0);
    begin
        i := std_logic_vector(to_unsigned(imm, 12));
        return i(11 downto 5) & std_logic_vector(to_unsigned(rs2, 5)) & std_logic_vector(to_unsigned(rs1, 5)) &
               "010" & i(4 downto 0) & "0100011";
    end function;

    function beqz(rs1 : natural; offset : integer) return word is
        variable i : std_logic_vector(12 downto 0);
    begin
        i := std_logic_vector(to_signed(offset, 13));
        return i(12) & i(10 downto 5) & "00000" & std_logic_vector(to_unsigned(rs1, 5)) & "000" &
               i(4 downto 1) & i(11) & "1100011";
    end function;

    function j(offset : integer) return word is
        variable i : std_logic_vector(20 downto 0);
    begin
        i := std_logic_vector(to_signed(offset, 21));
        return i(20) & i(10 downto 1) & i(11) & i(19 downto 12) & "00000" & "1101111";
    end function;

    constant IRET_INSTR  : word := IRET_FN7 & "0000000000" & IRET_FN3 & "00000" & CUSTOM_OPCODE;
    constant SLEEP_INSTR : word := SLEEP_FN7 & "0000000000" & SLP_FN3 & "00000" & CUSTOM_OPCODE;
    constant WAKE_INSTR  : word := WAKE_FN7 & "0000000000" & SLP_FN3 & "00000" & CUSTOM_OPCODE;

    -- Vectors, one ISR for each source and a main program that sleeps now and then
    function program return ram_t is
        variable m : ram_t := (others => (others => '0'));
        variable a : natural;
        variable r : natural;
    begin
        for i in 0 to N-1 loop
            m(i)      := j(ISR_BASE - RAM_BASE + i * (ISR_SIZE - 4));
            a         := (ISR_BASE - RAM_BASE + i * ISR_SIZE) / 4;
            r         := 16 + i;
            m(a)      := sw(0, 8, PORT_ENTER + 4 * i);
            m(a + 1)  := lw(r, 8, PORT_LOOPS);
            m(a + 2)  := beqz(r, 12);
            m(a + 3)  := addi(r, r, -1);
            m(a + 4)  := j(-8);
            m(a + 5)  := lw(r, 8, PORT_WAKE);
            m(a + 6)  := beqz(r, 8);
            m(a + 7)  := WAKE_INSTR;
            m(a + 8)  := sw(0, 8, PORT_EXIT + 4 * i);
            m(a + 9)  := IRET_INSTR;
        end loop;
        a        := (MAIN_BASE - RAM_BASE) / 4;
        m(a)     := lui(2, 9);
        m(a + 1) := lui(8, PORT_PAGE);
        m(a + 2) := sw(0, 8, PORT_MAIN);
        m(a + 3) := lw(6, 8, PORT_NAP);
        m(a + 4) := beqz(6, -8);
        m(a + 5) := sw(0, 8, PORT_SLEEP);
        m(a + 6) := SLEEP_INSTR;
        m(a + 7) := j(-20);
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
    signal data_addr        : word;
    signal wen              : std_logic_vector(3 downto 0);
    signal write_data       : word;
    signal read_data        : word := (others => '0');
    signal mem_ready        : std_logic := '1';
    signal irq              : vec := (others => '0');
    signal irq_pri          : vec := (others => '0');
    signal irq_recursion_en : std_logic := '1';

    -- Test controls
    signal set_irq : vec := (others => '0');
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

    -- Clock
    clk <= not clk after CLK_PERIOD / 2;

    -- === Memory, ports and checks ===
    -- Serves the bus with random stalls, and follows the ISRs by their stores to the ports
    bus_proc: process(clk, resetn)
        variable s1     : positive := SEED;
        variable s2     : positive := 77;
        variable r      : real;
        variable ram    : ram_t;
        variable offset : natural;
        variable i      : natural;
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

        -- True with probability p
        impure function chance(p : real) return boolean is
        begin
            uniform(s1, s2, r);
            return r < p;
        end function;

        -- Reports the first failure of a round
        procedure expect(
            tag  : string;
            cond : boolean) is
        begin
            if not cond and not bad then
                sb.check_true(tag & " at " & time'image(now), false);
                bad := true;
            end if;
        end procedure;
    begin
        if resetn = '0' then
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
        elsif rising_edge(clk) then
            -- Requests: levels that the ISR clears on entry
            req := irq or set_irq;
            for k in vec'range loop
                if chance(p_irq) then
                    req(k) := '1';
                end if;
            end loop;
            seen := seen or irq;

            if mem_ready = '1' then
                offset := to_integer(unsigned(data_addr(11 downto 0)));
                i      := (offset / 4) mod N;

                if data_addr(31 downto 12) /= std_logic_vector(to_unsigned(PORT_PAGE, 20)) then
                    -- Program and stack
                    offset := (to_integer(unsigned(data_addr(15 downto 0))) / 4) mod RAM_WORDS;
                    for b in 0 to 3 loop
                        if wen(b) = '0' then
                            ram(offset)(8 * b + 7 downto 8 * b) := write_data(8 * b + 7 downto 8 * b);
                        end if;
                    end loop;
                    read_data <= ram(offset);
                elsif wen = "1111" then
                    -- Random choices of the program
                    read_data <= (others => '0');
                    case offset is
                        when PORT_LOOPS =>
                            if chance(0.6) then
                                uniform(s1, s2, r);
                                read_data <= std_logic_vector(to_unsigned(integer(r * 20.0), 32));
                            end if;
                        when PORT_WAKE =>
                            if chance(p_wake) then
                                read_data <= x"00000001";
                                woken := true;
                            end if;
                        when PORT_NAP =>
                            if chance(p_nap) then
                                read_data <= x"00000001";
                            end if;
                        when others =>
                            expect("only the ports are read", false);
                    end case;
                elsif offset < PORT_EXIT then
                    -- An ISR starts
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
                elsif offset < PORT_MAIN then
                    -- An ISR is about to return
                    expect("the innermost ISR returns", d > 0 and id(d) = i);
                    busy := 0;
                    if d > 0 then
                        d := d - 1;
                    end if;
                else
                    -- The main program goes on
                    expect("the main program runs only when no ISR does", d = 0);
                    expect("the main program sleeps until an ISR wakes it", not napped or woken);
                    napped := offset = PORT_SLEEP;
                    woken  := false;
                    if napped then
                        n_nap <= n_nap + 1;
                    end if;
                    n_main <= n_main + 1;
                end if;

                -- A source that may run now does not wait long, and an ISR ends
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
            end if;

            irq       <= req;
            depth     <= d;
            top       <= id(d);
            failed    <= bad;
            mem_ready <= '1';
            if chance(p_stall) then
                mem_ready <= '0';
            end if;
            if d > max_depth then
                max_depth <= d;
            end if;
        end if;
    end process;

    -- === Test sequence ===
    -- Four groups of random rounds
    stim: process
        variable s1     : positive := SEED;
        variable s2     : positive := 55;
        variable r      : real;
        variable before : natural;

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
            if not failed and quiet /= 60 then
                sb.check_true(tag & ": all ISRs have returned", false);
            end if;
        end procedure;

        -- Runs random rounds with the given features
        procedure group_of(
            tag   : string;
            rec   : std_logic;
            stall : boolean;
            nap   : boolean) is
            variable seen_main : natural;
        begin
            before := sb.errors;
            for k in 1 to ROUNDS loop
                exit when sb.errors - before > 2;
                resetn <= '0';
                wait for 2 * CLK_PERIOD;
                wait until falling_edge(clk);
                irq_recursion_en <= rec;
                uniform(s1, s2, r);
                irq_pri <= vec(to_unsigned(integer(r * 255.0), N));
                uniform(s1, s2, r);
                p_irq   <= 0.002 + 0.02 * r ** 2;
                p_wake  <= 0.3;
                p_stall <= 0.0;
                p_nap   <= 0.0;
                if stall then
                    uniform(s1, s2, r);
                    p_stall <= 0.8 * r;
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
                    set_irq <= vec(to_unsigned(2 ** i, N));
                    tick(1);
                    set_irq <= (others => '0');
                    settle(tag);
                end loop;

                -- A wake lets the main program go on
                p_nap     <= 0.0;
                p_wake    <= 1.0;
                set_irq   <= vec(to_unsigned(1, N));
                tick(1);
                set_irq   <= (others => '0');
                settle(tag);
                seen_main := n_main;
                tick(50);
                if not failed and n_main = seen_main then
                    sb.check_true(tag & ": the main program goes on after a wake", false);
                end if;
            end loop;
            report "vesta_nested_irq_tb: " & tag & ": " & integer'image(sb.errors - before) & " failed";
        end procedure;
    begin
        group_of("G1 nested, bus stalls", '1', true, false);
        group_of("G2 nested, main program sleeps", '1', false, true);
        group_of("G3 nested, bus stalls and sleep", '1', true, true);
        sb.check_true("the ISRs nested deeply", max_depth >= 5);
        group_of("G4 not nested, bus stalls and sleep", '0', true, true);
        sb.check_true("the main program slept", n_nap > ROUNDS);

        sb.report_summary("VESTA NESTED IRQ TB");
        stop;
        wait;
    end process;
end architecture;
