-- VestaRV: formal harness for the shared fabric: arbiter, reservations and mutexes
-- Wires the units as MCU.vhd does and checks each contract with a plain VHDL monitor
-- N counts fabric masters, not harts

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity fabric_fv is
    generic (
        -- Masters, master id width, and shared address width
        N  : natural := 5;
        MW : natural := 3;
        -- The top address bit selects the mutex bank
        AW : natural := 12
    );
    port (
        clk     : in  std_logic;
        resetn  : in  std_logic;
        -- Free inputs: everything a master or the slave may do
        req     : in  std_logic_vector(N-1 downto 0);
        we      : in  std_logic_vector(N*4-1 downto 0);
        addr    : in  std_logic_vector(N*AW-1 downto 0);
        wdata   : in  std_logic_vector(N*32-1 downto 0);
        lock    : in  std_logic_vector(N-1 downto 0);
        lr_sc   : in  std_logic_vector(N*2-1 downto 0);
        s_stall : in  std_logic;
        s_rdata : in  std_logic_vector(31 downto 0);
        -- Observed grants
        gnt_o   : out std_logic_vector(N-1 downto 0);
        done_o  : out std_logic_vector(N-1 downto 0);
        -- '0' when the environment breaks the master contract: proofs assume it is '1'
        asm_ok  : out std_logic;
        -- One bit per contract, '1' = violated, numbered by the V_* constants
        viol    : out std_logic_vector(10 downto 0);
        -- One strobe per event that must be reached
        cov     : out std_logic_vector(7 downto 0)
    );
end entity;

architecture fv of fabric_fv is

    -- === Constants ===
    -- Contract numbers, the bit positions in viol
    constant V_MUTEX    : natural := 0;
    constant V_SEN      : natural := 1;
    constant V_ATTRIB   : natural := 2;
    constant V_NOREGRANT: natural := 3;
    constant V_LOCK     : natural := 4;
    constant V_STARVE   : natural := 5;
    constant V_SUPPRESS : natural := 6;
    constant V_SC_ATOMIC: natural := 7;
    constant V_SC_LIVE  : natural := 8;
    constant V_SC_FLAG  : natural := 9;
    constant V_MTX_OLD  : natural := 10;

    -- Longest allowed wait: a transaction is at most 4 cycles without a stall
    constant BOUND : natural := 4*N + 4;

    -- === Signal declarations ===
    -- Arrays for the monitors
    type addr_arr is array (0 to N-1) of std_logic_vector(AW-1 downto 0);
    type cnt_arr  is array (0 to N-1) of natural range 0 to 255;
    type own_arr  is array (0 to 15) of unsigned(MW downto 0);

    -- Fabric signals
    signal gnt       : std_logic_vector(N-1 downto 0);
    signal done      : std_logic_vector(N-1 downto 0);
    signal sc_fail   : std_logic_vector(N-1 downto 0);
    signal s_en      : std_logic;
    signal s_master  : std_logic_vector(MW-1 downto 0);
    signal s_we      : std_logic_vector(3 downto 0);
    signal s_we_g    : std_logic_vector(3 downto 0);
    signal s_addr    : std_logic_vector(AW-1 downto 0);
    signal s_wdata   : std_logic_vector(31 downto 0);
    signal arb_rdata : std_logic_vector(31 downto 0);
    signal mx_rdata  : std_logic_vector(31 downto 0);
    signal mx_en     : std_logic;

    -- Previous-cycle copies
    signal req_d   : std_logic_vector(N-1 downto 0);
    signal lock_d  : std_logic_vector(N-1 downto 0);
    signal we_d    : std_logic_vector(N*4-1 downto 0);
    signal addr_d  : std_logic_vector(N*AW-1 downto 0);
    signal wdata_d : std_logic_vector(N*32-1 downto 0);
    signal lr_sc_d : std_logic_vector(N*2-1 downto 0);

    -- Requests, locked windows and waiting time
    -- Outstanding request, not a stale-high req
    signal active   : std_logic_vector(N-1 downto 0);
    -- Served, but req not yet seen low
    signal pending  : std_logic_vector(N-1 downto 0);
    -- Inside a locked read-modify-write
    signal win      : std_logic_vector(N-1 downto 0);
    signal last_we  : std_logic_vector(3 downto 0);
    signal wait_cnt : cnt_arr;

    -- Reference: an SC commits only if nothing wrote the address since the LR
    signal ref_valid : std_logic_vector(N-1 downto 0);
    signal ref_dirty : std_logic_vector(N-1 downto 0);
    signal ref_addr  : addr_arr;
    -- Whether the last transaction was an SC, and whether it failed
    signal sc_seen  : std_logic_vector(N-1 downto 0);
    signal sc_dead  : std_logic_vector(N-1 downto 0);

    -- Mutex owners and the expected claim result
    signal own_ref   : own_arr;
    signal exp_valid : std_logic;
    signal exp_owner : unsigned(MW downto 0);

    -- === Functions ===
    -- Vector to index
    function idx(v : std_logic_vector) return natural is
    begin
        return to_integer(unsigned(v));
    end function;

    -- Number of ones
    function ones(v : std_logic_vector) return natural is
        variable c : natural := 0;
    begin
        for i in v'range loop
            if v(i) = '1' then c := c + 1; end if;
        end loop;
        return c;
    end function;

    -- LR/SC kind of master i in a flattened vector
    function kind_of(
        v : std_logic_vector;
        i : natural) return std_logic_vector is
    begin
        return v(i*2+1 downto i*2);
    end function;

begin

    -- === Units under check ===
    -- Arbiter
    arb : entity work.mp_arbiter
        generic map (
            N          => N,
            ADDR_WIDTH => AW,
            DATA_WIDTH => 32,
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
            rdata    => arb_rdata,
            s_en     => s_en,
            s_stall  => s_stall,
            s_master => s_master,
            s_we     => s_we,
            s_addr   => s_addr,
            s_wdata  => s_wdata,
            s_rdata  => s_rdata
        );

    -- Reservation table
    rsv : entity work.resv_unit
        generic map (
            N          => N,
            ADDR_WIDTH => AW
        )
        port map (
            clk          => clk,
            resetn       => resetn,
            lr_sc        => lr_sc,
            gnt          => gnt,
            s_en         => s_en,
            s_we         => s_we,
            s_addr       => s_addr,
            s_we_gated   => s_we_g,
            sc_fail      => sc_fail,
            resv_valid_o => open
        );

    -- Address decode of the mutex bank
    mx_en <= s_en and s_addr(AW-1);

    -- Mutex bank
    mtx : entity work.mutex_bank
        generic map (
            NMUTEX => 16,
            AW     => 4,
            MW     => MW
        )
        port map (
            clk    => clk,
            resetn => resetn,
            en     => mx_en,
            we     => s_we_g,
            addr   => s_addr(3 downto 0),
            wdata  => s_wdata,
            master => s_master,
            rdata  => mx_rdata
        );

    -- Observed grants
    gnt_o  <= gnt;
    done_o <= done;

    -- === Monitors ===
    -- Master contract: req and its payload stay stable until done
    env : process(all)
        variable ok : std_logic;
    begin
        ok := '1';
        if resetn = '1' then
            for i in 0 to N-1 loop
                if active(i) = '1' then
                    if req(i) = '0' then ok := '0'; end if;
                    if we(i*4+3 downto i*4) /= we_d(i*4+3 downto i*4) then ok := '0'; end if;
                    if addr((i+1)*AW-1 downto i*AW) /= addr_d((i+1)*AW-1 downto i*AW) then ok := '0'; end if;
                    if wdata((i+1)*32-1 downto i*32) /= wdata_d((i+1)*32-1 downto i*32) then ok := '0'; end if;
                    if kind_of(lr_sc, i) /= kind_of(lr_sc_d, i) then ok := '0'; end if;
                end if;
            end loop;
        end if;
        asm_ok <= ok;
    end process;

    -- Contract verdicts, not checked during reset
    verdict : process(all)
        variable v : std_logic_vector(10 downto 0);
        variable m : natural;
        variable k : std_logic_vector(1 downto 0);
        variable clean_resv : boolean;
    begin
        v := (others => '0');
        if resetn = '1' then
            -- Grant rules
            if ones(gnt) > 1 then v(V_MUTEX) := '1'; end if;
            if s_en = '1' and ones(gnt) = 0 then v(V_SEN) := '1'; end if;
            m := idx(s_master);
            if s_en = '1' and (m > N-1) then
                v(V_ATTRIB) := '1';
            elsif s_en = '1' and gnt(m) = '0' then
                v(V_ATTRIB) := '1';
            end if;

            -- Rules for each master
            for i in 0 to N-1 loop
                if pending(i) = '1' and req(i) = '1' and gnt(i) = '1' then v(V_NOREGRANT) := '1'; end if;
                for j in 0 to N-1 loop
                    if i /= j and win(i) = '1' and gnt(j) = '1' then v(V_LOCK) := '1'; end if;
                end loop;
                if wait_cnt(i) > BOUND then v(V_STARVE) := '1'; end if;
                if done(i) = '1' and sc_seen(i) = '1' and sc_fail(i) /= sc_dead(i) then
                    v(V_SC_FLAG) := '1';
                end if;
            end loop;

            -- Reservation rules
            if s_we_g /= s_we and s_we_g /= "0000" then v(V_SUPPRESS) := '1'; end if;
            if s_en = '1' and m <= N-1 then
                k := kind_of(lr_sc, m);
                clean_resv := ref_valid(m) = '1' and ref_dirty(m) = '0' and ref_addr(m) = s_addr;
                if k = "10" and s_we_g /= "0000" and not clean_resv then v(V_SC_ATOMIC) := '1'; end if;
                if k = "10" and s_we /= "0000" and s_we_g = "0000" and clean_resv then v(V_SC_LIVE) := '1'; end if;
            end if;

            -- Mutex rule
            if exp_valid = '1' and unsigned(mx_rdata) /= resize(exp_owner, 32) then
                v(V_MTX_OLD) := '1';
            end if;
        end if;
        viol <= v;
    end process;

    -- Registered monitor state
    mon : process(clk, resetn)
        variable m          : natural;
        variable k          : std_logic_vector(1 downto 0);
        variable wr         : boolean;
        variable clean_resv : boolean;
    begin
        if resetn = '0' then
            req_d <= (others => '0');
            lock_d <= (others => '0');
            we_d <= (others => '0');
            addr_d <= (others => '0');
            wdata_d <= (others => '0');
            lr_sc_d <= (others => '0');
            active <= (others => '0');
            pending <= (others => '0');
            win <= (others => '0');
            last_we <= (others => '0');
            wait_cnt <= (others => 0);
            ref_valid <= (others => '0');
            ref_dirty <= (others => '0');
            ref_addr <= (others => (others => '0'));
            sc_seen <= (others => '0');
            sc_dead <= (others => '0');
            own_ref <= (others => (others => '0'));
            exp_valid <= '0';
            exp_owner <= (others => '0');
        elsif rising_edge(clk) then
            -- Previous-cycle copies
            req_d <= req;
            lock_d <= lock;
            we_d <= we;
            addr_d <= addr;
            wdata_d <= wdata;
            lr_sc_d <= lr_sc;

            -- Clears the expected claim and saves the write lanes
            exp_valid <= '0';
            if s_en = '1' then
                last_we <= s_we;
            end if;

            -- Request, lock and waiting state of each master
            for i in 0 to N-1 loop
                active(i)  <= (active(i) or (req(i) and not req_d(i))) and not done(i);
                -- A served master stays pending until its req is seen low
                pending(i) <= done(i) or (pending(i) and req(i));
                -- Opens on a finished locked read, ends on the next done or a dropped lock
                if done(i) = '1' and lock_d(i) = '1' and lock(i) = '1' and last_we = "0000" then
                    win(i) <= '1';
                elsif done(i) = '1' or lock(i) = '0' then
                    win(i) <= '0';
                end if;
                -- Counts only while no locked window or stall holds the bus
                if req(i) = '1' and gnt(i) = '0' and pending(i) = '0' and done(i) = '0'
                   and win = (win'range => '0') and s_stall = '0' and wait_cnt(i) < 255 then
                    wait_cnt(i) <= wait_cnt(i) + 1;
                else
                    wait_cnt(i) <= 0;
                end if;
            end loop;

            -- Reservation reference
            if s_en = '1' and idx(s_master) <= N-1 then
                m  := idx(s_master);
                k  := kind_of(lr_sc, m);
                wr := s_we_g /= "0000";
                clean_resv := ref_valid(m) = '1' and ref_dirty(m) = '0' and ref_addr(m) = s_addr;
                sc_seen(m) <= '0';
                if wr then
                    for i in 0 to N-1 loop
                        if ref_addr(i) = s_addr then ref_dirty(i) <= '1'; end if;
                    end loop;
                end if;
                if k = "10" then
                    ref_valid(m) <= '0';
                    sc_seen(m)   <= '1';
                    sc_dead(m)   <= '1' when not clean_resv else '0';
                elsif k = "01" and s_we = "0000" then
                    ref_valid(m) <= '1';
                    ref_dirty(m) <= '0';
                    ref_addr(m)  <= s_addr;
                end if;

                -- Mutex reference
                if s_addr(AW-1) = '1' then
                    if not wr then
                        exp_valid <= '1';
                        exp_owner <= own_ref(idx(s_addr(3 downto 0)));
                        if own_ref(idx(s_addr(3 downto 0))) = 0 then
                            own_ref(idx(s_addr(3 downto 0))) <= to_unsigned(m + 1, MW + 1);
                        end if;
                    elsif s_wdata = x"00000000" then
                        own_ref(idx(s_addr(3 downto 0))) <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- === Coverage ===
    -- Locked window opened, contended, and released early
    cov(0) <= '1' when win /= (win'range => '0') else '0';
    cov(1) <= '1' when win /= (win'range => '0') and req /= (req'range => '0')
                       and (req and not win) /= (req'range => '0') else '0';
    cov(2) <= '1' when (win and not lock) /= (win'range => '0') else '0';
    -- SC committed and SC failed
    cov(3) <= '1' when (done and sc_seen and not sc_dead) /= (done'range => '0') else '0';
    cov(4) <= '1' when (done and sc_seen and sc_dead) /= (done'range => '0') else '0';
    -- Mutex claim won and refused
    cov(5) <= exp_valid when exp_owner = 0 else '0';
    cov(6) <= exp_valid when exp_owner /= 0 else '0';
    -- Stall held a grant
    cov(7) <= s_stall when s_en = '0' and gnt /= (gnt'range => '0') else '0';

end architecture;