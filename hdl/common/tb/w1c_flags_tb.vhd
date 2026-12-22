-- Random bench for w1c_flags. Every round draws both clock periods, event and clear densities, and stops clk at random,
-- also right after an event. Per flag it checks that each event shows after it happened, that no flag is set more often
-- than events happened, that a clear reads back as 0 unless a new event arrives, that a runt on clr clears nothing, and the latency of a lone
-- event.

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;

entity w1c_flags_tb is
    generic (
        SEED   : positive := 1;
        ROUNDS : positive := 1000
    );
end entity;

architecture tb of w1c_flags_tb is
    constant WIDTH : positive := 4;
    subtype vec is std_logic_vector(WIDTH - 1 downto 0);
    type int_arr is array (0 to WIDTH - 1) of integer;

    signal clk, ClkMem, resetn            : std_logic := '0';
    signal evt, clr, new_q, flags         : vec := (others => '0');
    signal t_clk, t_mem                   : time := 10 ns;
    signal p_evt, p_clr                   : real := 0.0;
    signal run_clk                        : boolean := true;
    signal done                           : boolean := false;
    signal n_evt, n_new, n_age            : int_arr := (others => 0);
    signal owed                           : vec := (others => '0');
    signal round                          : natural := 0;
    signal n_merge, n_meet                : natural := 0;

    procedure fail(msg : string) is
    begin
        report "FAIL: " & msg & " round " & integer'image(round) & " SEED " & integer'image(SEED) severity failure;
    end procedure;
begin
    dut: entity work.w1c_flags
        generic map (WIDTH => WIDTH)
        port map (clk => clk, ClkMem => ClkMem, resetn => resetn, evt => evt, clr => clr,
                  new_q => new_q, flags => flags);

    clk_gen: process
    begin
        wait for t_clk / 2;
        if done then
            wait;
        end if;
        if clk = '1' or run_clk then
            clk <= not clk;
        end if;
    end process;

    mem_gen: process
    begin
        wait for t_mem / 2;
        if done then
            wait;
        end if;
        ClkMem <= not ClkMem;
    end process;

    evt_gen: process(clk)
        variable s1 : positive := SEED;
        variable s2 : positive := 77;
        variable r  : real;
        variable v  : vec;
    begin
        if falling_edge(clk) and resetn = '1' then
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

    -- owed: an event that no ClkMem edge has shown yet; n_age counts the edges it waits.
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
                -- was: the flag of the last cycle, with that cycle's clear applied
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
            -- a runt between two edges is no clear
            clr <= vec'(others => '1') after t_mem / 8, vec'(others => '0') after t_mem / 4;
        end if;
        if falling_edge(ClkMem) then
            -- three edges at once, or behind an unseen event three more and the way back through clk
            lim := 7 + 3 * (t_clk / t_mem + 1);
            for i in vec'range loop
                if owed(i) = '1' then
                    if flags(i) = '1' and new_q(i) = '1' then
                        owed(i) <= '0';
                    elsif run_clk then
                        n_age(i) <= n_age(i) + 1;
                        if n_age(i) > lim then
                            fail("an event never arrived");
                            owed(i) <= '0';
                        end if;
                    end if;
                end if;
                uniform(s1, s2, r);
                clr(i) <= '0';
                if r < p_clr then
                    clr(i) <= '1';
                end if;
            end loop;
        end if;
    end process;

    stim: process
        variable s1    : positive := SEED;
        variable s2    : positive := 55;
        variable r     : real;
        variable edges : natural;

        impure function rnd(lo, hi : real) return real is
        begin
            uniform(s1, s2, r);
            return lo + r * (hi - lo);
        end function;
    begin
        for n in 1 to ROUNDS loop
            round  <= n;
            t_clk  <= 2 ps * integer(1000.0 * exp(rnd(0.0, 4.5)));
            t_mem  <= 2 ps * integer(1000.0 * exp(rnd(0.0, 4.5)));
            p_evt  <= rnd(0.0, 1.0) ** 3;
            p_clr  <= rnd(0.0, 1.0) ** 2;
            resetn <= '1';
            wait for 60 * (t_clk + t_mem);

            -- quiet: everything arrives, then a clear holds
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

            -- a lone event, after which clk stops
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
        end loop;

        if n_merge < 100 or n_meet < 100 then
            fail("coverage: " & integer'image(n_merge) & " merges, " & integer'image(n_meet) & " clears met");
        end if;
        done <= true;
        report "ALL CHECKS PASSED";
        wait;
    end process;
end architecture;
