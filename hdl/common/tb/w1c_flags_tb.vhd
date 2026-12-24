-- Random bench for w1c_flags: clock ratios, event and clear rates, and stopped clocks
-- Every event must show once, and a clear must hold until a new event

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

entity w1c_flags_tb is
    generic (
        SEED   : positive := 1;
        COUNT  : positive := 3;
        ROUNDS : positive := 1000
    );
end entity;

architecture tb of w1c_flags_tb is
    -- === Constants and types ===
    -- Number of flags
    constant WIDTH : positive := 4;
    subtype vec is std_logic_vector(WIDTH - 1 downto 0);
    type int_arr is array (0 to WIDTH - 1) of integer;

    -- === Signal declarations ===
    -- Clocks, reset and the ports of the flags
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';
    signal evt    : vec := (others => '0');
    signal clr    : vec := (others => '0');
    signal new_q  : vec := (others => '0');
    signal flags  : vec := (others => '0');

    -- Clock periods, event and clear rates, clock control
    signal t_clk    : time := 10 ns;
    signal t_mem    : time := 10 ns;
    signal p_evt    : real := 0.0;
    signal p_clr    : real := 0.0;
    signal run_clk  : boolean := true;
    signal paused   : boolean := true;
    signal tied     : boolean := false;
    signal stopping : boolean := false;
    signal osc      : std_logic := '0';
    signal mem_osc  : std_logic := '0';
    signal t_phase  : time := 0 ns;
    signal t_stop   : time := 0 ns;
    signal every    : natural := 0;
    signal done     : boolean := false;

    -- Event and arrival counts of each flag
    signal n_evt   : int_arr := (others => 0);
    signal n_new   : int_arr := (others => 0);
    signal n_age   : int_arr := (others => 0);
    signal owed    : vec := (others => '0');
    signal round   : natural := 0;
    signal n_merge : natural := 0;
    signal n_meet  : natural := 0;

    -- Stops the run and prints how to reproduce it
    procedure fail(msg : string) is
    begin
        report "FAIL: " & msg & " round " & integer'image(round) & " SEED " & integer'image(SEED) severity failure;
    end procedure;
begin
    -- === Device under test ===
    -- Flag register between the two clocks
    dut: entity work.w1c_flags
        generic map (
            WIDTH => WIDTH,
            COUNT => COUNT
        )
        port map (
            clk    => clk,
            ClkMem => ClkMem,
            resetn => resetn,
            evt    => evt,
            clr    => clr,
            new_q  => new_q,
            flags  => flags
        );

    -- === Clocks ===
    -- Event clock, which the tests can stop
    clk_gen: process
    begin
        wait for t_clk / 2;
        if done then
            wait;
        end if;
        osc <= not osc;
        clk <= '0';
        if osc = '0' and run_clk and not paused then
            clk <= '1';
        end if;
    end process;

    -- Stops clk for a while after each event
    stop_gen: process
    begin
        paused <= false;
        wait until rising_edge(clk) and stopping and evt(0) = '1';
        paused <= true;
        wait for t_stop;
    end process;

    -- Bus clock, tied to the event clock or free
    ClkMem <= transport osc after t_phase when tied else mem_osc;

    -- Free-running bus clock
    mem_gen: process
    begin
        wait for t_mem / 2;
        if done then
            wait;
        end if;
        mem_osc <= not mem_osc;
    end process;

    -- === Stimulus and checks ===
    -- Random events, or one every few cycles
    evt_gen: process(clk)
        variable s1 : positive := SEED;
        variable s2 : positive := 77;
        variable r  : real;
        variable v  : vec;
        variable n  : natural := 0;
    begin
        if falling_edge(clk) and resetn = '1' and every > 0 then
            n   := (n + 1) mod every;
            evt <= (others => '0');
            if n = 0 then
                evt <= (others => '1');
            end if;
        elsif falling_edge(clk) and resetn = '1' then
            for i in vec'range loop
                uniform(s1, s2, r);
                v(i) := '0';
                if r < p_evt then
                    v(i) := '1';
                end if;
            end loop;
            evt <= v;
        end if;
    end process;

    -- Counts events and arrivals; owed marks an event not yet shown
    count_proc: process(clk, ClkMem)
        variable s1   : positive := SEED;
        variable s2   : positive := 99;
        variable r    : real;
        variable was  : vec := (others => '0');
        variable last : vec := (others => '0');
        variable lim  : integer;
    begin
        if rising_edge(clk) then
            for i in vec'range loop
                if evt(i) = '1' then
                    n_evt(i) <= n_evt(i) + 1;
                    if owed(i) = '1' then
                        n_merge <= n_merge + 1;
                    end if;
                    owed(i)  <= '1';
                    n_age(i) <= 0;
                end if;
            end loop;
        end if;

        -- Arrivals and flags at each bus clock edge
        if rising_edge(ClkMem) then
            for i in vec'range loop
                if clr(i) = '1' and new_q(i) = '1' then
                    n_meet <= n_meet + 1;
                end if;
                if new_q(i) = '1' then
                    n_new(i) <= n_new(i) + 1;
                    if n_new(i) + 1 > n_evt(i) then
                        fail("more arrivals than events");
                    end if;
                    if flags(i) = '0' then
                        fail("an arrival without its flag");
                    end if;
                end if;

                -- The flag of the last cycle, with that cycle's clear applied
                if flags(i) = '1' and was(i) = '0' and new_q(i) = '0' then
                    fail("a flag set without an event");
                end if;
                if flags(i) = '0' and was(i) = '1' then
                    fail("a flag lost without a clear");
                end if;
                was(i) := flags(i) and (new_q(i) or not clr(i));
            end loop;
        end if;
        if rising_edge(ClkMem) then
            -- A pulse between two edges must clear nothing
            clr <= vec'(others => '1') after t_mem / 8, vec'(others => '0') after t_mem / 4;
        end if;
        if falling_edge(ClkMem) then
            -- Latency limit in bus clock edges
            lim := 7 + 3 * (t_clk / t_mem + 1);
            for i in vec'range loop
                if owed(i) = '1' then
                    -- In its first cycle an arrival belongs to an earlier event
                    if new_q(i) = '1' and n_age(i) > 0 then
                        owed(i) <= '0';
                    elsif n_age(i) = 0 or (run_clk and not paused) then
                        n_age(i) <= n_age(i) + 1;
                        if n_age(i) > lim then
                            fail("an event never arrived");
                            owed(i) <= '0';
                        end if;
                    end if;
                end if;

                -- Random clear
                uniform(s1, s2, r);
                clr(i) <= '0';
                if r < p_clr then
                    clr(i) <= '1';
                end if;
            end loop;
        end if;
    end process;

    -- === Test sequence ===
    -- Draws clock ratios and rates for each round
    stim: process
        variable s1      : positive := SEED;
        variable s2      : positive := 55;
        variable r       : real;
        variable edges   : natural;
        variable e0      : integer;
        variable a0      : integer;
        variable ratio   : real;
        variable kind    : natural;
        variable spacing : natural;
        variable stops   : boolean;

        -- Random number in a range
        impure function rnd(
            lo : real;
            hi : real) return real is
        begin
            uniform(s1, s2, r);
            return lo + r * (hi - lo);
        end function;
    begin
        for n in 1 to ROUNDS loop
            -- Random clocks and rates
            round  <= n;
            t_clk  <= 2 ps * integer(1000.0 * exp(rnd(0.0, 4.5)));
            t_mem  <= 2 ps * integer(1000.0 * exp(rnd(0.0, 4.5)));
            p_evt  <= rnd(0.0, 1.0) ** 3;
            p_clr  <= rnd(0.0, 1.0) ** 2;
            resetn <= '1';
            wait for 60 * (t_clk + t_mem);

            -- Quiet: everything arrives, then a clear holds
            p_evt <= 0.0;
            p_clr <= 0.0;
            wait for 10 * (t_clk + t_mem);
            p_clr <= 1.0;
            wait for 3 * t_mem;
            p_clr <= 0.0;
            wait for 10 * (t_clk + t_mem);
            if flags /= vec'(others => '0') then
                fail("a flag came back after its clear");
            end if;

            -- A lone event, after which clk stops
            wait until falling_edge(clk);
            p_evt <= 1.0;
            wait until rising_edge(clk) and evt = vec'(others => '1');
            run_clk <= false;
            p_evt   <= 0.0;
            edges   := 0;
            while flags /= vec'(others => '1') and edges < 20 loop
                wait until falling_edge(ClkMem);
                edges := edges + 1;
            end loop;
            if edges > 3 then
                fail("a lone event took " & integer'image(edges) & " ClkMem edges");
            end if;
            wait for 10 * t_mem;
            run_clk <= true;
            wait until falling_edge(clk);

            -- Regular events at a random clock ratio, with or without a stop
            for n in 1 to 2 loop
                kind    := integer(rnd(-0.49, 2.49));
                spacing := integer(rnd(0.51, 3.49));
                stops   := rnd(0.0, 1.0) < 0.5;
                ratio := exp(rnd(0.0, 4.5));
                case kind is
                    when 0      => t_clk <= 2 ps * integer(500.0 * ratio);
                    when 1      => t_clk <= 1 ns;
                    when others => t_clk <= 2 ps * integer(500.0 / ratio);
                end case;
                t_mem <= 1 ns;
                tied  <= kind = 1;
                case integer(rnd(0.0, 3.0)) is
                    when 0      => t_phase <= 0 ps;
                    when 1      => t_phase <= 1 ps;
                    when 2      => t_phase <= 999 ps;
                    when others => t_phase <= 1 ps * integer(rnd(0.0, 999.0));
                end case;
                wait for 2 ns;
                wait for 10 * (t_clk + t_mem);
                p_clr    <= 1.0;
                stopping <= stops;
                t_stop   <= 1 ps * integer(rnd(4000.0, 9000.0));
                wait until falling_edge(ClkMem);
                wait until falling_edge(ClkMem);
                wait until falling_edge(clk);

                -- Count the events and arrivals of a burst
                e0    := n_evt(0);
                a0    := n_new(0);
                every <= spacing;
                for k in 1 to 4 + integer(rnd(0.0, 20.0)) loop
                    wait until rising_edge(clk) and evt(0) = '1';
                end loop;
                every <= 0;
                if stops then
                    run_clk <= false;
                    wait for 4 * t_mem;
                else
                    wait until falling_edge(clk);
                    wait for 10 * (t_clk + t_mem);
                end if;

                -- Cases in which every event must arrive on its own
                if stops or (kind < 2 and spacing >= 4 - COUNT) then
                    if n_new(0) - a0 /= n_evt(0) - e0 then
                        fail(integer'image(n_evt(0) - e0) & " events, " & integer'image(n_new(0) - a0) & " arrivals, spacing "
                             & integer'image(spacing) & ", stops " & boolean'image(stops) & ", clk " & time'image(t_clk)
                             & ", ClkMem " & time'image(t_mem));
                    end if;
                    if owed /= vec'(others => '0') then
                        fail("the last event is late");
                    end if;
                end if;

                -- Restarting the clock must not set a flag
                a0       := n_new(0);
                stopping <= false;
                if stops then
                    run_clk <= true;
                end if;
                wait for t_stop + 12 * (t_clk + t_mem);
                if stops and n_new(0) /= a0 then
                    fail("a restart of clk sets a flag");
                end if;
            end loop;
            tied  <= false;
            p_clr <= 0.0;
        end loop;

        -- The run must have covered merged events and met clears
        if n_merge < 100 or n_meet < 100 then
            fail("coverage: " & integer'image(n_merge) & " merges, " & integer'image(n_meet) & " clears met");
        end if;
        done <= true;
        report "ALL CHECKS PASSED";
        wait;
    end process;
end architecture;
