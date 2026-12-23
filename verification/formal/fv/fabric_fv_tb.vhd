-- VestaRV: constrained-random traffic through fabric_fv, under GHDL.
-- SIMULATION. It exists so the harness Jasper will read has been executed: a false assumption or a wrong monitor shows here instead of as a spurious counterexample on day one.
-- Every master obeys the contract fabric_fv states, and otherwise does as it likes: lock raised early or dropped mid-window, SCs that race, claims on held mutexes, stale req, slave stalls.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity fabric_fv_tb is
    generic (
        N      : natural := 5;
        MW     : natural := 3;
        CYCLES : natural := 200000;
        SEED   : positive := 1
    );
end entity;

architecture tb of fabric_fv_tb is
    -- === Constants and signals ===
    -- Address width
    constant AW : natural := 12;
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';
    signal stop   : boolean := false;

    -- Requests of all masters
    signal req, lock, gnt, done : std_logic_vector(N-1 downto 0) := (others => '0');
    signal we     : std_logic_vector(N*4-1 downto 0) := (others => '0');
    signal addr   : std_logic_vector(N*AW-1 downto 0) := (others => '0');
    signal wdata  : std_logic_vector(N*32-1 downto 0) := (others => '0');
    signal lr_sc  : std_logic_vector(N*2-1 downto 0) := (others => '0');

    -- Shared bus side and random stall control
    signal stall  : std_logic := '0';
    signal quiet  : natural := N;
    signal rdata  : std_logic_vector(31 downto 0) := (others => '0');

    -- Results of the property block
    signal asm_ok : std_logic;
    signal viol   : std_logic_vector(10 downto 0);
    signal cov    : std_logic_vector(7 downto 0);
    -- Random traffic saturates the bus, and a saturated bus hides every lone-master shape: the last master's stale pick needs all others idle. quiet names the one master still allowed to start; N or above means all of them.
begin
    clk <= not clk after 5 ns when not stop else '0';

    -- === Device under test ===
    -- Fabric with its properties
    dut : entity work.fabric_fv
        generic map (
            N  => N,
            MW => MW,
            AW => AW
        )
        port map (
            clk     => clk,
            resetn  => resetn,
            req     => req,
            we      => we,
            addr    => addr,
            wdata   => wdata,
            lock    => lock,
            lr_sc   => lr_sc,
            s_stall => stall,
            s_rdata => rdata,
            gnt_o   => gnt,
            done_o  => done,
            asm_ok  => asm_ok,
            viol    => viol,
            cov     => cov
        );

    -- === Traffic and checks ===
    -- One random master on each port
    masters : for i in 0 to N-1 generate
        bfm : process
            variable s1 : positive := SEED * 7919 + i * 104729 + 1;
            variable s2 : positive := SEED * 31 + i * 1299709 + 3;
            variable r  : real;

            -- Random number below a limit
            impure function rnd(n : natural) return natural is
            begin
                uniform(s1, s2, r);
                return integer(floor(r * real(n)));
            end function;
            variable a  : natural;
            variable kd : natural;
        begin
            wait until resetn = '1';
            loop
                -- Idle a random time. Inputs change just after the edge, like a registered master.
                for k in 1 to rnd(6) loop wait until rising_edge(clk); end loop;
                while quiet < N and quiet /= i loop wait until rising_edge(clk); end loop;
                wait for 1 ns;
                -- A small address pool, so reservations and mutexes actually collide.
                a := rnd(4);
                if rnd(3) = 0 then a := a + 2**(AW-1); end if;
                kd := rnd(8);
                addr((i+1)*AW-1 downto i*AW) <= std_logic_vector(to_unsigned(a, AW));
                wdata((i+1)*32-1 downto i*32) <= (others => '0');
                if rnd(4) = 0 then
                    wdata(i*32+7 downto i*32) <= std_logic_vector(to_unsigned(rnd(256), 8));
                end if;

                -- Pick a kind of access
                case kd is
                    when 0 | 1 =>
                        lr_sc(i*2+1 downto i*2) <= "01";
                        we(i*4+3 downto i*4) <= "0000";
                    when 2 | 3 =>
                        lr_sc(i*2+1 downto i*2) <= "10";
                        we(i*4+3 downto i*4) <= "1111";
                    when 4     =>
                        lr_sc(i*2+1 downto i*2) <= "00";
                        we(i*4+3 downto i*4) <= "0011";
                    when others =>
                        lr_sc(i*2+1 downto i*2) <= "00";
                        we(i*4+3 downto i*4) <= "0000";
                end case;
                -- Lock is free of the master contract: often raised before the grant, sometimes dropped at any moment.
                if rnd(3) = 0 then lock(i) <= '1'; end if;
                req(i) <= '1';
                loop
                    wait until rising_edge(clk);
                    exit when done(i) = '1';
                    wait for 1 ns;
                    if rnd(16) = 0 then lock(i) <= not lock(i); end if;
                end loop;
                wait for 1 ns;
                -- Stale req, as a registered tile boundary produces, then an observed-low gap.
                for k in 1 to rnd(4) loop
                    wait until rising_edge(clk);
                    wait for 1 ns;
                end loop;
                req(i) <= '0';
                if rnd(2) = 0 then
                    -- Follow-up write of a locked pair, or the valve: no write, lock simply drops.
                    if lock(i) = '1' and rnd(3) /= 0 then
                        wait until rising_edge(clk);
                        wait for 1 ns;
                        lr_sc(i*2+1 downto i*2) <= "00";
                        we(i*4+3 downto i*4) <= "1111";
                        req(i) <= '1';
                        loop
                            wait until rising_edge(clk);
                            exit when done(i) = '1';
                        end loop;
                        wait for 1 ns;
                        wait until rising_edge(clk);
                        wait for 1 ns;
                        req(i) <= '0';
                    end if;
                end if;
                lock(i) <= '0';
                wait until rising_edge(clk);
            end loop;
        end process;
    end generate;

    -- Random stalls and read data
    slave : process
        variable s1 : positive := SEED + 11;
        variable s2 : positive := SEED + 13;
        variable tick : natural := 0;
        variable r  : real;
    begin
        wait until rising_edge(clk);
        wait for 1 ns;
        uniform(s1, s2, r);
        stall <= '1' when r < 0.05 else '0';
        tick := tick + 1;
        if tick mod 256 = 0 then
            -- Half the time everyone runs; otherwise one master has the bus to itself.
            uniform(s1, s2, r);
            quiet <= integer(floor(r * real(2 * N)));
        end if;
        rdata <= std_logic_vector(to_unsigned(integer(floor(r * 65535.0)), 32));
    end process;

    -- Counts violations, broken assumptions and covered cases
    check : process
        type cnt_t is array (0 to 7) of natural;
        variable c : cnt_t := (others => 0);
        variable fires : natural := 0;
        variable bad_env : natural := 0;
    begin
        resetn <= '0';
        for k in 1 to 4 loop wait until rising_edge(clk); end loop;
        wait for 1 ns;
        resetn <= '1';
        for k in 1 to CYCLES loop
            wait until falling_edge(clk);
            if asm_ok = '0' then
                bad_env := bad_env + 1;
                report "FV ENV BROKEN" severity warning;
            end if;
            for b in viol'range loop
                if viol(b) = '1' then
                    fires := fires + 1;
                    if fires < 40 then
                        report "FV VIOL " & integer'image(b) severity warning;
                    end if;
                end if;
            end loop;
            for b in 0 to 7 loop
                if cov(b) = '1' then c(b) := c(b) + 1; end if;
            end loop;
        end loop;
        for b in 0 to 7 loop
            report "FV COV " & integer'image(b) & " = " & integer'image(c(b)) severity note;
        end loop;
        report "FV END fires=" & integer'image(fires) & " env=" & integer'image(bad_env) severity note;
        stop <= true;
        wait;
    end process;
end architecture;
