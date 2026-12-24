-- Tests the shared-bus arbiter with four masters that share one memory
-- Covers data integrity, locked updates, starvation and slave stalls

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

-- === Bus master ===
-- Keeps its request through done and drops it one clock later, like a hart tile
entity mp_master is
    generic (
        INDEX : natural := 0;

        -- Accesses in each pass, and locked updates of the shared counter
        NTX   : natural := 4;
        N_RMW : natural := 8
    );
    port (
        -- Clock and reset
        clk      : in  std_logic;
        resetn   : in  std_logic;

        -- Arbiter port; we has one strobe for each byte lane
        req      : out std_logic;
        we       : out std_logic_vector(3 downto 0);
        addr     : out std_logic_vector(11 downto 0);
        wdata    : out std_logic_vector(31 downto 0);
        lock     : out std_logic;
        gnt      : in  std_logic;
        done     : in  std_logic;
        rdata    : in  std_logic_vector(31 downto 0);

        -- Stall rounds: ready means waiting for the next round
        sp_phase : in  integer;
        ready    : out std_logic;

        -- Status
        finished : out std_logic;
        err      : out std_logic
    );
end entity;

architecture bfm of mp_master is
    -- Private address and data pattern of each word
    function addr_for(k : natural) return std_logic_vector is
    begin
        return conv_std_logic_vector(INDEX*16 + k, 12);
    end function;
    function data_for(k : natural) return std_logic_vector is
    begin
        return x"A5" & conv_std_logic_vector(INDEX, 8)
                     & conv_std_logic_vector(k, 8) & x"C3";
    end function;

    -- Shared counter, outside the private ranges
    constant CTR_ADDR : std_logic_vector(11 downto 0) := x"F00";
begin
    -- Runs all passes
    main_proc: process
        variable rd       : std_logic_vector(31 downto 0);
        variable expected : std_logic_vector(31 downto 0);
        variable lane     : natural;
    begin
        -- Idle until reset ends
        req <= '0';
        we <= (others => '0');
        addr <= (others => '0');
        wdata <= (others => '0');
        lock <= '0';
        finished <= '0';
        err <= '0';
        ready <= '0';
        wait until resetn = '1';
        wait until rising_edge(clk);

        -- Write the private words
        for k in 0 to NTX-1 loop
            req <= '1';
            we <= "1111";
            addr <= addr_for(k);
            wdata <= data_for(k);
            wait until done = '1';

            -- Hold the request through the done cycle
            wait until rising_edge(clk);
            req <= '0';
            we <= (others => '0');
            wait until rising_edge(clk);
        end loop;

        -- Read them back
        for k in 0 to NTX-1 loop
            req <= '1';
            we <= (others => '0');
            addr <= addr_for(k);
            wait until done = '1';

            -- The data is valid only in the done cycle
            rd := rdata;
            if rd /= data_for(k) then
                err <= '1';
                report "mp_master " & integer'image(INDEX) &
                       " readback MISMATCH at k=" & integer'image(k) severity error;
            end if;
            wait until rising_edge(clk);
            req <= '0';
            wait until rising_edge(clk);
        end loop;

        -- Write one byte lane of word 0
        lane := INDEX mod 4;
        req <= '1';
        addr <= addr_for(0);
        wdata <= x"EEEEEEEE";
        we <= (others => '0');
        we(lane) <= '1';
        wait until done = '1';
        wait until rising_edge(clk);
        req <= '0';
        we <= (others => '0');
        wait until rising_edge(clk);

        -- The other lanes must not change
        expected := data_for(0);
        expected((lane+1)*8-1 downto lane*8) := x"EE";
        req <= '1';
        we <= (others => '0');
        addr <= addr_for(0);
        wait until done = '1';
        rd := rdata;
        if rd /= expected then
            err <= '1';
            report "mp_master " & integer'image(INDEX) &
                   " BYTE-LANE merge MISMATCH (lane " & integer'image(lane) & ")"
                severity error;
        end if;
        wait until rising_edge(clk);
        req <= '0';
        wait until rising_edge(clk);

        -- Locked updates of the shared counter; the lock stays from the read to the write
        for k in 0 to N_RMW-1 loop
            lock <= '1';
            req <= '1';
            we <= (others => '0');
            addr <= CTR_ADDR;
            wait until done = '1';
            rd := rdata;
            wait until rising_edge(clk);
            req <= '0';
            wait until rising_edge(clk);
            wait until rising_edge(clk);
            req <= '1';
            we <= "1111";
            addr <= CTR_ADDR;
            wdata <= rd + 1;
            wait until done = '1';
            wait until rising_edge(clk);
            req <= '0';
            we <= (others => '0');
            lock <= '0';
            wait until rising_edge(clk);
        end loop;

        -- Stall rounds: all masters read at once while the bench stalls one of them
        ready <= '1';
        for p in 1 to 2 loop
            -- Test the level, as an event on sp_phase could be missed
            while sp_phase < p loop
                wait until rising_edge(clk);
            end loop;
            req <= '1';
            we <= (others => '0');
            addr <= addr_for(0);
            wait until done = '1';
            rd := rdata;
            if rd /= expected then
                err <= '1';
                report "mp_master " & integer'image(INDEX) &
                       " STALL-PASS readback MISMATCH (phase " &
                       integer'image(p) & ")" severity error;
            end if;
            wait until rising_edge(clk);
            req <= '0';
            wait until rising_edge(clk);
        end loop;

        finished <= '1';
        wait;
    end process;
end architecture;

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

-- === Testbench ===
entity mp_arbiter_tb is
end entity;

architecture sim of mp_arbiter_tb is

    -- === Constants ===
    -- Number of masters, bus widths, accesses in each pass and clock period
    constant N   : natural := 4;
    constant AW  : natural := 12;
    constant DW  : natural := 32;
    constant NTX : natural := 4;
    constant CLK_PERIOD : time := 10 ns;

    -- === Signal declarations ===
    -- Clock, reset and run control
    signal clk        : std_logic := '0';
    signal resetn     : std_logic := '0';
    signal stop_clock : boolean   := false;

    -- Master signals
    type slv12_arr is array(0 to N-1) of std_logic_vector(AW-1 downto 0);
    type slv32_arr is array(0 to N-1) of std_logic_vector(DW-1 downto 0);
    type slv4_arr  is array(0 to N-1) of std_logic_vector(3 downto 0);
    signal m_req      : std_logic_vector(N-1 downto 0);
    signal m_gnt      : std_logic_vector(N-1 downto 0);
    signal m_done     : std_logic_vector(N-1 downto 0);
    signal m_lock     : std_logic_vector(N-1 downto 0);
    signal m_we       : slv4_arr;
    signal m_addr     : slv12_arr;
    signal m_wdata    : slv32_arr;
    signal m_finished : std_logic_vector(N-1 downto 0) := (others => '0');
    signal m_err      : std_logic_vector(N-1 downto 0) := (others => '0');
    signal m_ready    : std_logic_vector(N-1 downto 0) := (others => '0');

    -- Master signals as flat buses
    signal f_we    : std_logic_vector(N*4-1 downto 0);
    signal f_addr  : std_logic_vector(N*AW-1 downto 0);
    signal f_wdata : std_logic_vector(N*DW-1 downto 0);
    signal a_rdata : std_logic_vector(DW-1 downto 0);

    -- Arbiter to memory
    signal s_en    : std_logic;
    signal s_we    : std_logic_vector(3 downto 0);
    signal s_addr  : std_logic_vector(AW-1 downto 0);
    signal s_wdata : std_logic_vector(DW-1 downto 0);
    signal s_rdata : std_logic_vector(DW-1 downto 0);

    -- Error flags: two grants, and a foreign access inside a locked update
    signal mutex_err : std_logic := '0';
    signal cs_err    : std_logic := '0';

    -- Stall generator; sp_arm stalls the next transaction
    signal s_stall   : std_logic;
    signal sp_arm    : std_logic := '0';
    signal sp_launch : std_logic;
    signal sp_busy   : std_logic;
    signal sp_cnt    : integer := 0;
    signal sp_load   : integer := 0;
    signal sp_phase  : integer := 0;

    -- Stall length in each round: long, and the shortest possible
    constant SP_LEN_LONG  : integer := 12;
    constant SP_LEN_SHORT : integer := 1;

    -- Clock edges from s_en to done without a stall, as the monitor counts them
    constant BASE_LAT : integer := 3;

    -- Latency results: counts, then latency and stalled cycles of each round
    signal n_txn      : integer := 0;
    signal n_unstall  : integer := 0;
    signal lat_bad    : integer := 0;
    signal n_stalled  : integer := 0;
    signal stall_lat1 : integer := 0;
    signal stall_cyc1 : integer := 0;
    signal stall_lat2 : integer := 0;
    signal stall_cyc2 : integer := 0;

    -- A transaction finished during a stall
    signal foreign_done_err : std_logic := '0';

    -- Locked updates of each master, and the address of the counter
    constant N_RMW   : natural := 8;
    constant CTR_ADDR_I : natural := 16#F00#;

    -- Shared memory
    type ram_t is array(0 to 2**AW-1) of std_logic_vector(DW-1 downto 0);
    signal shram : ram_t := (others => (others => '0'));

    -- === Component declaration ===
    -- Keep s_stall listed: the entity has a default, so without it the stall goes untested
    component mp_arbiter
        generic (
            N          : natural;
            ADDR_WIDTH : natural;
            DATA_WIDTH : natural
        );
        port (
            clk    : in  std_logic;
            resetn : in  std_logic;
            req    : in  std_logic_vector(N-1 downto 0);
            we     : in  std_logic_vector(N*4-1 downto 0);
            addr   : in  std_logic_vector(N*ADDR_WIDTH-1 downto 0);
            wdata  : in  std_logic_vector(N*DATA_WIDTH-1 downto 0);
            lock   : in  std_logic_vector(N-1 downto 0);
            gnt    : out std_logic_vector(N-1 downto 0);
            done   : out std_logic_vector(N-1 downto 0);
            rdata  : out std_logic_vector(DATA_WIDTH-1 downto 0);
            s_en    : out std_logic;
            s_stall : in  std_logic;
            s_we    : out std_logic_vector(3 downto 0);
            s_addr  : out std_logic_vector(ADDR_WIDTH-1 downto 0);
            s_wdata : out std_logic_vector(DATA_WIDTH-1 downto 0);
            s_rdata : in  std_logic_vector(DATA_WIDTH-1 downto 0)
        );
    end component;

begin

    -- === Clock and reset ===
    clk <= not clk after CLK_PERIOD/2 when not stop_clock else '0';
    resetn <= '0', '1' after 3*CLK_PERIOD;

    -- === Masters ===
    -- Flat buses from the master signals
    gen_flat: for i in 0 to N-1 generate
        f_we((i+1)*4-1 downto i*4)      <= m_we(i);
        f_addr((i+1)*AW-1 downto i*AW)  <= m_addr(i);
        f_wdata((i+1)*DW-1 downto i*DW) <= m_wdata(i);
    end generate;

    -- Four masters that compete for the bus
    gen_masters: for i in 0 to N-1 generate
        mst: entity work.mp_master
            generic map (
                INDEX => i,
                NTX   => NTX,
                N_RMW => N_RMW
            )
            port map (
                clk      => clk,
                resetn   => resetn,
                req      => m_req(i),
                we       => m_we(i),
                addr     => m_addr(i),
                wdata    => m_wdata(i),
                lock     => m_lock(i),
                gnt      => m_gnt(i),
                done     => m_done(i),
                rdata    => a_rdata,
                sp_phase => sp_phase,
                ready    => m_ready(i),
                finished => m_finished(i),
                err      => m_err(i)
            );
    end generate;

    -- === Device under test ===
    -- Arbiter
    dut: mp_arbiter
        generic map (
            N          => N,
            ADDR_WIDTH => AW,
            DATA_WIDTH => DW
        )
        port map (
            clk     => clk,
            resetn  => resetn,
            req     => m_req,
            we      => f_we,
            addr    => f_addr,
            wdata   => f_wdata,
            lock    => m_lock,
            gnt     => m_gnt,
            done    => m_done,
            rdata   => a_rdata,
            s_en    => s_en,
            s_stall => s_stall,
            s_we    => s_we,
            s_addr  => s_addr,
            s_wdata => s_wdata,
            s_rdata => s_rdata
        );

    -- === Slave stall and latency monitor ===
    -- The stall must be combinational on s_en, or it comes one clock too late
    sp_launch <= s_en and sp_arm;
    sp_busy   <= '1' when sp_cnt /= 0 else '0';
    s_stall   <= sp_launch or sp_busy;

    -- Stalls one transaction in each round
    stall_gen: process(clk)
        variable ph_prev : integer := 0;
    begin
        if rising_edge(clk) then
            if sp_phase /= ph_prev then
                ph_prev := sp_phase;
                if sp_phase = 1 then
                    sp_arm  <= '1';
                    sp_load <= SP_LEN_LONG;
                elsif sp_phase = 2 then
                    sp_arm  <= '1';
                    sp_load <= SP_LEN_SHORT;
                end if;
            end if;
            if sp_launch = '1' then
                sp_arm <= '0';
                sp_cnt <= sp_load - 1;
            elsif sp_cnt /= 0 then
                sp_cnt <= sp_cnt - 1;
            end if;
        end if;
    end process;

    -- Times each transaction; a stall must add exactly its own length
    lat_mon: process(clk)
        variable active : boolean := false;
        variable n      : integer := 0;
        variable sc     : integer := 0;
    begin
        if rising_edge(clk) then
            if s_stall = '1' and m_done /= (m_done'range => '0') then
                foreign_done_err <= '1';
                report "S2 VIOLATED: a transaction completed while s_stall was high"
                    severity error;
            end if;
            if (not active) and s_en = '1' then
                active := true;
                n := 0;
                sc := 0;
            end if;
            if active then
                n := n + 1;
                if s_stall = '1' then sc := sc + 1; end if;
                if m_done /= (m_done'range => '0') then
                    active := false;
                    n_txn <= n_txn + 1;
                    if sc = 0 then
                        n_unstall <= n_unstall + 1;
                        if n /= BASE_LAT then
                            lat_bad <= lat_bad + 1;
                            report "S0 VIOLATED: unstalled transaction latency " &
                                   integer'image(n) & " (expected " &
                                   integer'image(BASE_LAT) & ")" severity error;
                        end if;
                    else
                        n_stalled <= n_stalled + 1;
                        if sp_phase = 1 then
                            stall_lat1 <= n;
                            stall_cyc1 <= sc;
                        else
                            stall_lat2 <= n;
                            stall_cyc2 <= sc;
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- === Shared memory ===
    -- Memory with byte lanes and a registered read
    slave: process(clk)
        variable merged : std_logic_vector(DW-1 downto 0);
    begin
        if rising_edge(clk) then
            if s_en = '1' then
                merged := shram(conv_integer(s_addr));
                for l in 0 to 3 loop
                    if s_we(l) = '1' then
                        merged((l+1)*8-1 downto l*8) := s_wdata((l+1)*8-1 downto l*8);
                    end if;
                end loop;
                shram(conv_integer(s_addr)) <= merged;
                s_rdata <= merged;
            end if;
        end if;
    end process;

    -- === Checkers ===
    -- Never more than one grant
    mutex_chk: process(clk)
        variable cnt : natural;
    begin
        if rising_edge(clk) then
            cnt := 0;
            for i in 0 to N-1 loop
                if m_gnt(i) = '1' then cnt := cnt + 1; end if;
            end loop;
            if cnt > 1 then
                mutex_err <= '1';
                report "MUTUAL EXCLUSION VIOLATED: " & integer'image(cnt) &
                       " grants asserted simultaneously" severity error;
            end if;
        end if;
    end process;

    -- No other master may finish between the read and the write of a locked update
    cs_chk: process(clk)
        variable cs_active : boolean := false;
        variable cs_owner  : natural range 0 to N-1 := 0;
    begin
        if rising_edge(clk) then
            for i in 0 to N-1 loop
                if m_done(i) = '1' then
                    if cs_active and i /= cs_owner then
                        cs_err <= '1';
                        report "GRANT-LOCK VIOLATED: master " & integer'image(i) &
                               " completed a txn inside master " &
                               integer'image(cs_owner) & "'s locked RMW pair"
                            severity error;
                    elsif cs_active and i = cs_owner then
                        -- The write ends the locked update
                        cs_active := false;
                    elsif m_lock(i) = '1' and m_we(i) = "0000" then
                        -- The locked read starts it
                        cs_active := true;
                        cs_owner  := i;
                    end if;
                end if;
            end loop;
        end if;
    end process;

    -- === Final checks ===
    -- Runs the stall rounds, waits for the masters and prints the verdict
    report_proc: process
        variable txn0 : integer;
    begin
        wait until resetn = '1';

        -- Wait until all masters are ready for the stall rounds
        for t in 0 to 5000 loop
            wait until rising_edge(clk);
            exit when m_ready = (m_ready'range => '1');
        end loop;
        if m_ready /= (m_ready'range => '1') then
            report "WATCHDOG: masters never reached the stall pass" severity failure;
        end if;

        -- One round for each stall length
        for p in 1 to 2 loop
            txn0 := n_txn;
            sp_phase <= p;
            for t in 0 to 2000 loop
                wait until rising_edge(clk);
                exit when n_txn >= txn0 + N;
            end loop;
            if n_txn < txn0 + N then
                report "STALL PASS WATCHDOG: only " & integer'image(n_txn - txn0) &
                       " of " & integer'image(N) & " masters completed in phase " &
                       integer'image(p) & " -- s_stall did not release"
                    severity failure;
            end if;
            wait for 10*CLK_PERIOD;
        end loop;
        sp_phase <= 0;

        -- The long stall delays done by exactly its length
        if not (stall_cyc1 = SP_LEN_LONG and stall_lat1 = BASE_LAT + SP_LEN_LONG) then
            report "S1 FAILED: stalled transaction latency " &
                   integer'image(stall_lat1) & " with " &
                   integer'image(stall_cyc1) & " stalled cycles (expected " &
                   integer'image(BASE_LAT + SP_LEN_LONG) & " / " &
                   integer'image(SP_LEN_LONG) & ")" severity failure;
        end if;

        -- So does the shortest stall
        if not (stall_cyc2 = SP_LEN_SHORT and stall_lat2 = BASE_LAT + SP_LEN_SHORT) then
            report "S3 FAILED: aborted-stall transaction latency " &
                   integer'image(stall_lat2) & " with " &
                   integer'image(stall_cyc2) & " stalled cycles (expected " &
                   integer'image(BASE_LAT + SP_LEN_SHORT) & " / " &
                   integer'image(SP_LEN_SHORT) & ")" severity failure;
        end if;

        -- One stall in each round, and nothing finished during it
        if n_stalled /= 2 then
            report "STALL PASS: " & integer'image(n_stalled) &
                   " transactions were stalled, expected exactly 2" severity failure;
        end if;
        if foreign_done_err /= '0' then
            report "S2 FAILED: a transaction completed while s_stall was high"
                severity failure;
        end if;
        report "mp_arbiter_tb: s_stall pass -- " & integer'image(n_txn) &
               " transactions timed, " & integer'image(n_unstall) &
               " unstalled (all at latency " & integer'image(BASE_LAT) &
               ", lat_bad=" & integer'image(lat_bad) & "), 2 stalled: " &
               integer'image(stall_lat1) & " mclk for a " &
               integer'image(SP_LEN_LONG) & "-cycle stall and " &
               integer'image(stall_lat2) & " mclk for a " &
               integer'image(SP_LEN_SHORT) & "-cycle stall" severity note;

        -- Wait for all masters, with a limit
        for t in 0 to 5000 loop
            wait until rising_edge(clk);
            exit when m_finished = (m_finished'range => '1');
        end loop;

        if m_finished /= (m_finished'range => '1') then
            report "WATCHDOG: not all masters finished (possible starvation/deadlock)"
                severity failure;
        end if;

        wait for 5*CLK_PERIOD;

        -- No update of the shared counter was lost
        if shram(CTR_ADDR_I) /= conv_std_logic_vector(N*N_RMW, 32) then
            report "GRANT-LOCK COUNTER MISMATCH: expected " &
                   integer'image(N*N_RMW) & " got " &
                   integer'image(conv_integer(shram(CTR_ADDR_I)(30 downto 0)))
                severity failure;
        end if;

        -- Transactions without a stall all take the base latency, and enough were timed
        if lat_bad /= 0 then
            report "S0 FAILED: " & integer'image(lat_bad) &
                   " unstalled transactions did not take " &
                   integer'image(BASE_LAT) & " mclk" severity failure;
        end if;
        if n_unstall < 40 then
            report "S0 VACUOUS: only " & integer'image(n_unstall) &
                   " unstalled transactions were timed" severity failure;
        end if;

        -- Verdict
        if (m_err = (m_err'range => '0')) and (mutex_err = '0')
           and (cs_err = '0') and (foreign_done_err = '0') and (lat_bad = 0) then
            report "ALL CHECKS PASSED" severity note;
        else
            report "CHECKS FAILED (m_err, mutex_err or cs_err set)" severity failure;
        end if;

        stop_clock <= true;
        wait;
    end process;

end architecture;
