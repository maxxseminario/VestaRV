-- Random test of the shared-bus arbiter with five masters
-- Mixes reads, writes, locked updates, late request release, dropped locks and slave stalls

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use IEEE.MATH_REAL.ALL;

entity mp_arbiter_rand_tb is
    -- Random seed and length of the run
    generic (
        SEED   : positive := 1;
        CYCLES : natural  := 400000
    );
end entity;

architecture sim of mp_arbiter_rand_tb is
    -- === Constants ===
    -- Number of masters; not a power of two, to test the round-robin wrap
    constant N  : natural := 5;

    -- Bus widths
    constant MW : natural := 3;
    constant AW : natural := 8;
    constant DW : natural := 32;

    -- Address of the shared counter; masters otherwise use private words
    constant CTR : natural := 2**AW - 1;

    -- === Signal declarations ===
    -- Clock and reset
    signal clk     : std_logic := '0';
    signal resetn  : std_logic := '0';

    -- Master side
    signal req     : std_logic_vector(N-1 downto 0) := (others => '0');
    signal we      : std_logic_vector(N*4-1 downto 0) := (others => '0');
    signal addr    : std_logic_vector(N*AW-1 downto 0) := (others => '0');
    signal wdata   : std_logic_vector(N*DW-1 downto 0) := (others => '0');
    signal lock    : std_logic_vector(N-1 downto 0) := (others => '0');
    signal gnt     : std_logic_vector(N-1 downto 0);
    signal done    : std_logic_vector(N-1 downto 0);
    signal rdata   : std_logic_vector(DW-1 downto 0);

    -- Slave side
    signal s_en    : std_logic;
    signal s_stall : std_logic;
    signal s_master: std_logic_vector(MW-1 downto 0);
    signal s_we    : std_logic_vector(3 downto 0);
    signal s_addr  : std_logic_vector(AW-1 downto 0);
    signal s_wdata : std_logic_vector(DW-1 downto 0);
    signal s_rdata : std_logic_vector(DW-1 downto 0) := (others => '0');

    -- Length of the next stall, and cycles left of the current one
    signal stall_n : natural := 0;
    signal stall_c : natural := 0;

    -- Stops the clock at the end
    signal stopped : boolean := false;
begin
    -- === Clock ===
    clk <= not clk after 5 ns when not stopped;

    -- === Device under test ===
    -- Arbiter
    dut: entity work.mp_arbiter
        generic map (
            N          => N,
            ADDR_WIDTH => AW,
            DATA_WIDTH => DW,
            MW         => MW
        )
        port map (
            clk      => clk,
            resetn   => resetn,
            req      => req,
            we       => we,
            addr     => addr,
            wdata    => wdata,
            lock     => lock,
            gnt      => gnt,
            done     => done,
            rdata    => rdata,
            s_en     => s_en,
            s_stall  => s_stall,
            s_master => s_master,
            s_we     => s_we,
            s_addr   => s_addr,
            s_wdata  => s_wdata,
            s_rdata  => s_rdata
        );

    -- === Slave stall ===
    -- Must be combinational on s_en, as the arbiter samples it at the next edge
    s_stall <= '1' when (s_en = '1' and stall_n > 0) or stall_c > 0 else '0';

    -- === Test ===
    -- Plays the masters and the slave, and checks every clock
    test: process

        -- Memory contents
        type mem_t  is array (0 to 2**AW-1) of std_logic_vector(DW-1 downto 0);

        -- What a master is doing
        type st_t   is (
            GAP,
            WAITING,
            STALE,
            THINK
        );

        -- Kind of transaction
        type kind_t is (
            PLAIN,
            LOCK_RD,
            LOCK_WR
        );

        -- State of one master
        -- cnt: cycles left; starts: accesses seen; passed: masters served while it waits
        type master_t is record
            st     : st_t;
            kind   : kind_t;
            cnt    : natural;
            we     : std_logic_vector(3 downto 0);
            addr   : natural;
            data   : std_logic_vector(DW-1 downto 0);
            starts : natural;
            passed : std_logic_vector(N-1 downto 0);
        end record;
        type masters_t is array (0 to N-1) of master_t;

        -- Masters, slave memory, expected memory, and holder of the lock
        variable m       : masters_t := (others => (GAP, PLAIN, 3, "0000", 0, (others => '0'), 0, (others => '0')));
        variable mem     : mem_t := (others => (others => '0'));
        variable model   : mem_t := (others => (others => '0'));
        variable owner   : integer := -1;

        -- Random state and counters
        variable s1      : positive := SEED;
        variable s2      : positive := 90001;
        variable fails   : natural := 0;
        variable served  : natural := 0;
        variable amos    : natural := 0;
        variable w       : natural;

        -- Cycles since the last access, and how often the masters ask
        variable since   : natural := 3;
        variable load    : natural := 1;

        -- Random integer from lo to hi
        impure function rnd(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(floor(r * real(hi - lo + 1)));
        end function;

        -- Counts and reports a failed check
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                fails := fails + 1;
                report "CHECK FAILED: seed " & integer'image(SEED) & " at " & time'image(now) & ": " & msg severity error;
            end if;
        end procedure;

        -- Writes the enabled byte lanes
        procedure merge(
            variable v : inout mem_t;
            a          : natural;
            lanes      : std_logic_vector(3 downto 0);
            d          : std_logic_vector(DW-1 downto 0)) is
        begin
            for l in 0 to 3 loop
                if lanes(l) = '1' then
                    v(a)(l*8+7 downto l*8) := d(l*8+7 downto l*8);
                end if;
            end loop;
        end procedure;

        -- Puts the request of a master on the bus
        procedure raise_req(i : natural) is
        begin
            m(i).st     := WAITING;
            m(i).starts := 0;
            m(i).passed := (others => '0');
            req(i)                           <= '1';
            we(i*4+3 downto i*4)             <= m(i).we;
            addr((i+1)*AW-1 downto i*AW)     <= conv_std_logic_vector(m(i).addr, AW);
            wdata((i+1)*DW-1 downto i*DW)    <= m(i).data;
        end procedure;
    begin
        -- Reset
        wait for 22 ns;
        resetn <= '1';

        -- One pass for each clock
        for c in 1 to CYCLES loop
            wait until rising_edge(clk);
            if c mod 2000 = 0 then
                load := rnd(0, 3);
            end if;

            -- At most one grant, and done only with the grant
            w := 0;
            for i in 0 to N-1 loop
                if gnt(i) = '1' then
                    w := w + 1;
                end if;
            end loop;
            ok(w <= 1, "one grant at a time");
            ok((done and not gnt) = 0, "done comes with the grant");

            -- Count down the stall
            if stall_c > 0 then
                stall_c <= stall_c - 1;
            end if;
            since := since + 1;

            -- A new access reaches the slave
            if s_en = '1' then
                -- The peripheral registers rely on idle cycles between accesses
                ok(since >= 3, "two idle cycles between accesses");
                since := 0;
                w := conv_integer(s_master);
                ok(m(w).st = WAITING and m(w).starts = 0, "master " & integer'image(w) & " starts once per request");
                ok(gnt(w) = '1', "the started master holds the grant");
                ok(owner = -1 or owner = w, "nobody enters a lock");
                ok(s_we = m(w).we and conv_integer(s_addr) = m(w).addr and (s_we = "0000" or s_wdata = m(w).data),
                   "the slave sees the master's own access");
                m(w).starts := m(w).starts + 1;

                -- No master may pass a waiting one twice, except to finish a locked update
                for i in 0 to N-1 loop
                    if i /= w and m(i).st = WAITING and m(i).starts = 0 and m(w).kind /= LOCK_WR then
                        ok(m(i).passed(w) = '0', "master " & integer'image(w) & " passes waiting master " & integer'image(i) & " twice");
                        m(i).passed(w) := '1';
                    end if;
                end loop;

                -- Serve the access, and sometimes stall a later one
                merge(mem, conv_integer(s_addr), s_we, s_wdata);
                s_rdata <= mem(conv_integer(s_addr));
                if stall_n > 0 then
                    stall_c <= stall_n - 1;
                end if;
                stall_n <= 0;
                if rnd(0, 2) = 0 then
                    stall_n <= rnd(1, 9);
                end if;
            end if;

            -- Finished accesses, and the next step of each master
            for i in 0 to N-1 loop
                if done(i) = '1' then
                    ok(m(i).st = WAITING and m(i).starts = 1, "master " & integer'image(i) & " is done once, after its access");
                    ok(s_stall = '0', "no done under a stall");
                    served := served + 1;
                    if m(i).we = "0000" then
                        ok(rdata = model(m(i).addr), "master " & integer'image(i) & " reads its own data");
                    else
                        merge(model, m(i).addr, m(i).we, m(i).data);
                    end if;

                    -- Track the lock and the counter
                    if m(i).kind = LOCK_RD then
                        owner := i;
                        m(i).data := rdata + 1;
                    elsif m(i).kind = LOCK_WR then
                        owner := -1;
                        amos  := amos + 1;
                    end if;

                    -- Keep the request high after done, for a random time
                    m(i).st  := STALE;
                    m(i).cnt := 0;
                    if rnd(0, 3) = 0 then
                        m(i).cnt := rnd(1, 6);
                    end if;
                elsif m(i).cnt > 0 then
                    m(i).cnt := m(i).cnt - 1;
                else
                    case m(i).st is
                        when WAITING => null;
                        when STALE =>
                            -- Drop the request, then finish the locked update or pause
                            req(i) <= '0';
                            m(i).cnt := rnd(0, 3);
                            m(i).st  := THINK;
                            if m(i).kind /= LOCK_RD then
                                lock(i) <= '0';
                                m(i).st := GAP;
                                case load is
                                    when 0      => m(i).cnt := 0;
                                    when 1      => m(i).cnt := rnd(0, 3);
                                    when 2      => m(i).cnt := rnd(0, 40);
                                    when others => m(i).cnt := rnd(0, 1) * 200 * (i mod 2);
                                end case;
                            end if;
                        when THINK =>
                            -- Sometimes drop the lock without a write, as a trap does
                            if rnd(0, 5) = 0 then
                                lock(i) <= '0';
                                owner   := -1;
                                m(i).st  := GAP;
                                m(i).cnt := rnd(0, 3);
                            else
                                m(i).kind := LOCK_WR;
                                m(i).we   := "1111";
                                raise_req(i);
                            end if;

                        -- Choose the next access
                        when GAP =>
                            m(i).kind := PLAIN;
                            m(i).addr := i * 32 + rnd(0, 7);
                            m(i).we   := "0000";
                            for l in 0 to 3 loop
                                m(i).data(l*8+7 downto l*8) := conv_std_logic_vector(rnd(0, 255), 8);
                            end loop;
                            case rnd(0, 3) is
                                when 0 =>
                                    m(i).kind := LOCK_RD;
                                    m(i).addr := CTR;
                                    lock(i) <= '1';
                                when 1 | 2 =>
                                    m(i).we := conv_std_logic_vector(rnd(1, 15), 4);
                                when others => null;
                            end case;
                            raise_req(i);
                    end case;
                end if;
            end loop;
            exit when fails > 20;
        end loop;

        -- The bus kept moving, and no counter update was lost
        ok(served > CYCLES / 40, "the bus keeps moving, " & integer'image(served) & " accesses");
        ok(mem(CTR) - amos <= 1, "no counter update is lost or doubled");
        report "mp_arbiter_rand_tb: seed " & integer'image(SEED) & ", " & integer'image(served) & " accesses, "
               & integer'image(amos) & " locked pairs, " & integer'image(fails) & " failed" severity note;

        -- Verdict
        if fails = 0 then
            report "ALL CHECKS PASSED" severity note;
        end if;
        stopped <= true;
        wait;
    end process;
end architecture;
