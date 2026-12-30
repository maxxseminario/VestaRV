-- VestaRV: flops with skewed inputs and outputs, for the netlists of skew_netlist.py
-- Every bit has its own random data, reset and output delay
-- A bit that changes at the clock edge resolves at random, and a clock pulse that is too short clocks bits at random

library ieee;
use ieee.std_logic_1164.all;

package skew_pkg is
    -- A new value draws new delays for every flop
    signal skew_draw : natural := 0;

    -- Clock pulses that were too short, summed over the flops
    type counter is protected
        procedure add;
        impure function value return natural;
    end protected;
    shared variable short_pulses : counter;
end package;

package body skew_pkg is
    type counter is protected body
        variable n : natural := 0;
        procedure add is
        begin
            n := n + 1;
        end procedure;
        impure function value return natural is
        begin
            return n;
        end function;
    end protected body;
end package body;

library ieee;
use ieee.std_logic_1164.all;
use ieee.math_real.all;
use work.skew_pkg.all;

entity skew_ff is
    generic (
        N    : positive;
        LATE : time := 0 ps
    );
    port (
        clk : in  std_logic;

        -- Asynchronous load of av, active high
        ar  : in  std_logic := '0';
        av  : in  std_logic_vector(N - 1 downto 0) := (others => '0');

        -- Data
        d   : in  std_logic_vector(N - 1 downto 0);
        q   : out std_logic_vector(N - 1 downto 0)
    );
end entity;

architecture sim of skew_ff is
    -- Sampling window on each side of the edge, and the shortest good clock pulse
    constant WINDOW    : time := 50 ps;
    constant MIN_PULSE : time := 300 ps;

    -- Number from the name of the instance
    function hash(s : string) return natural is
        variable h : natural := 0;
    begin
        for i in s'range loop
            h := (h * 31 + character'pos(s(i))) mod 1000003;
        end loop;
        return h;
    end function;

    -- Inputs after their delays
    signal d_s  : std_logic_vector(N - 1 downto 0);
    signal ar_s : std_logic_vector(N - 1 downto 0);
    signal av_s : std_logic_vector(N - 1 downto 0);
begin
    -- The flops
    ff_proc: process(clk, ar, av, d, d_s, ar_s, av_s, skew_draw)
        type time_arr is array (N - 1 downto 0) of time;
        constant NONE   : std_logic_vector(N - 1 downto 0) := (others => '0');
        variable dly_d  : time_arr;
        variable dly_r  : time_arr;
        variable dly_q  : time_arr;
        variable id     : integer := -1;
        variable s1     : positive;
        variable s2     : positive;
        variable t_edge : time := -1 us;
        variable t_last : time := -1 us;
        variable t_chg  : time_arr := (others => -1 us);
        variable t_rel  : time_arr := (others => -1 us);
        variable cur    : std_logic_vector(N - 1 downto 0);
        variable prev   : std_logic_vector(N - 1 downto 0);
        variable load   : std_logic_vector(N - 1 downto 0) := NONE;
        variable old    : std_logic_vector(N - 1 downto 0);
        variable nxt    : std_logic_vector(N - 1 downto 0);
        variable was    : std_logic_vector(N - 1 downto 0);

        impure function rnd return real is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return r;
        end function;

        -- Random delay on a coarse grid, which keeps the simulator fast
        impure function steps(first, last : positive) return time is
        begin
            return (first + integer(floor(rnd * real(last - first + 1)))) * 100 ps;
        end function;

        -- Seeds from the name of the instance and the draw number
        procedure draw is
            variable r : real;
        begin
            if id < 0 then
                id := hash(skew_ff'path_name);
            end if;
            s1 := id + 1000 * (skew_draw mod 2000000) + 1;
            s2 := id * 7 + 40013 * (skew_draw mod 50000) + 1;
            for i in 1 to 4 loop
                r := rnd;
            end loop;
            for i in 0 to N - 1 loop
                dly_d(i) := steps(1, 8);
                dly_r(i) := steps(1, 6);
                dly_q(i) := steps(2, 6) + LATE;
            end loop;
        end procedure;
    begin
        was := nxt;
        if id < 0 or skew_draw'event then
            draw;
        end if;

        -- Input delays
        if d'event then
            for i in 0 to N - 1 loop
                d_s(i) <= transport d(i) after dly_d(i);
            end loop;
        end if;
        if ar'event then
            for i in 0 to N - 1 loop
                ar_s(i) <= transport ar after dly_r(i);
            end loop;
        end if;
        if av'event or now = 0 fs then
            for i in 0 to N - 1 loop
                av_s(i) <= transport av(i) after dly_r(i);
            end loop;
        end if;

        -- A short pulse clocks only some bits
        if falling_edge(clk) and now - t_edge < MIN_PULSE then
            short_pulses.add;
            for i in 0 to N - 1 loop
                if rnd < 0.5 then
                    nxt(i) := old(i);
                end if;
            end loop;
        end if;

        -- Rising edge, with a random result for a bit that has just changed or left its reset
        if rising_edge(clk) then
            old    := nxt;
            t_edge := now;
            if now - t_last >= WINDOW then
                nxt := d_s;
            else
                for i in 0 to N - 1 loop
                    if now - t_rel(i) >= WINDOW or rnd < 0.5 then
                        nxt(i) := d_s(i);
                        if now - t_chg(i) < WINDOW and rnd < 0.5 then
                            nxt(i) := prev(i);
                        end if;
                    end if;
                end loop;
            end if;
        end if;

        -- Delayed inputs that change, also just after the edge
        if d_s'event then
            t_last := now;
            for i in 0 to N - 1 loop
                if d_s(i) /= cur(i) then
                    if t_chg(i) /= now then
                        prev(i) := cur(i);
                    end if;
                    cur(i)   := d_s(i);
                    t_chg(i) := now;
                    if now - t_edge < WINDOW and rnd < 0.5 then
                        nxt(i) := d_s(i);
                    end if;
                end if;
            end loop;
        end if;
        if ar_s'event then
            t_last := now;
            for i in 0 to N - 1 loop
                if load(i) = '1' and ar_s(i) = '0' then
                    t_rel(i) := now;
                end if;
            end loop;
            load := to_x01(ar_s);
        end if;

        -- Asynchronous load
        if load /= NONE then
            for i in 0 to N - 1 loop
                if load(i) = '1' then
                    nxt(i) := av_s(i);
                    old(i) := av_s(i);
                end if;
            end loop;
        end if;

        -- Output delays
        if nxt /= was then
            for i in 0 to N - 1 loop
                if nxt(i) /= was(i) then
                    q(i) <= transport nxt(i) after dly_q(i);
                end if;
            end loop;
        end if;
    end process;
end architecture;
