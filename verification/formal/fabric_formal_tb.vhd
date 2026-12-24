-- VestaRV: directed test of the mutex, the reservation unit and the arbiter lock
-- Its properties are in separate PSL files, which use the signal names below
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity fabric_formal_tb is
    -- Number of arbiter masters, at least 4 because the tests use masters 0 to 3
    generic (N : natural := 4);
end entity;

architecture tb of fabric_formal_tb is
    -- === Constants and helper functions ===
    -- Number of bits that index a range
    function clog2(v : natural) return natural is
        variable w : natural := 0;
    begin
        while 2**w < v loop w := w + 1; end loop;
        return w;
    end function;

    -- Widths of the master number and of the reservation address
    constant MW : natural := clog2(N);
    constant AW : natural := 8;

    -- Master number and one-hot grant for any number of masters
    function mid(i : natural) return std_logic_vector is
    begin return std_logic_vector(to_unsigned(i, MW)); end function;
    function oh(i : natural) return std_logic_vector is
        variable v : std_logic_vector(N-1 downto 0) := (others => '0');
    begin
        v(i) := '1';
        return v;
    end function;

    -- Reservation code of master 0
    function lr0(code : std_logic_vector(1 downto 0)) return std_logic_vector is
        variable v : std_logic_vector(N*2-1 downto 0) := (others => '0');
    begin
        v(1 downto 0) := code;
        return v;
    end function;

    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';
    signal stopc  : boolean   := false;

    -- Mutex bank
    signal mx_en    : std_logic := '0';
    signal mx_we    : std_logic_vector(3 downto 0) := "0000";
    signal mx_addr  : std_logic_vector(3 downto 0) := (others => '0');
    signal mx_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal mx_master: std_logic_vector(MW-1 downto 0) := (others => '0');
    signal mx_rdata : std_logic_vector(31 downto 0);

    -- Expected answer to a claim, and whether the mutex is already held
    signal mx_exp        : std_logic_vector(31 downto 0) := (others => '0');
    signal mx_exp_valid  : std_logic := '0';
    signal mx_claim_held : std_logic := '0';

    -- Reservation unit
    signal rv_lrsc   : std_logic_vector(N*2-1 downto 0) := (others => '0');
    signal rv_gnt    : std_logic_vector(N-1 downto 0)   := (others => '0');
    signal rv_sen    : std_logic := '0';
    signal rv_we     : std_logic_vector(3 downto 0) := "0000";
    signal rv_addr   : std_logic_vector(AW-1 downto 0) := (others => '0');
    signal rv_weg    : std_logic_vector(3 downto 0);
    signal rv_scfail : std_logic_vector(N-1 downto 0);
    signal rv_valid  : std_logic_vector(N-1 downto 0);

    -- Set once another master has written the reserved address
    signal foreign_write_done : std_logic := '0';

    -- Arbiter
    signal ab_req   : std_logic_vector(N-1 downto 0) := (others => '0');
    signal ab_lock  : std_logic_vector(N-1 downto 0) := (others => '0');
    signal ab_we    : std_logic_vector(N*4-1 downto 0) := (others => '0');
    signal ab_addr  : std_logic_vector(N*12-1 downto 0) := (others => '0');
    signal ab_wdata : std_logic_vector(N*32-1 downto 0) := (others => '0');
    signal ab_gnt   : std_logic_vector(N-1 downto 0);
    signal ab_done  : std_logic_vector(N-1 downto 0);
    signal ab_rdata : std_logic_vector(31 downto 0);
    signal ab_sen   : std_logic;
    signal ab_smst  : std_logic_vector(MW-1 downto 0);
    signal ab_swe   : std_logic_vector(3 downto 0);
    signal ab_saddr : std_logic_vector(11 downto 0);
    signal ab_swdat : std_logic_vector(31 downto 0);

    -- Set while master 0 holds the arbiter lock, which cannot be seen from the ports
    signal lock_window : std_logic := '0';
begin
    -- Clock
    clk <= not clk after 5 ns when not stopc else '0';

    -- === Devices under test ===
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
            we     => mx_we,
            addr   => mx_addr,
            wdata  => mx_wdata,
            master => mx_master,
            rdata  => mx_rdata
        );

    -- Bus arbiter
    arb : entity work.mp_arbiter
        generic map (
            N          => N,
            ADDR_WIDTH => 12,
            DATA_WIDTH => 32,
            MW         => MW
        )
        port map (
            clk      => clk,
            resetn   => resetn,
            req      => ab_req,
            we       => ab_we,
            addr     => ab_addr,
            wdata    => ab_wdata,
            lock     => ab_lock,
            gnt      => ab_gnt,
            done     => ab_done,
            rdata    => ab_rdata,
            s_en     => ab_sen,
            s_stall  => '0',
            s_master => ab_smst,
            s_we     => ab_swe,
            s_addr   => ab_saddr,
            s_wdata  => ab_swdat,
            s_rdata  => x"DEADBEEF"
        );

    -- Reservation unit
    rsv : entity work.resv_unit
        generic map (
            N          => N,
            ADDR_WIDTH => AW
        )
        port map (
            clk          => clk,
            resetn       => resetn,
            lr_sc        => rv_lrsc,
            gnt          => rv_gnt,
            s_en         => rv_sen,
            s_we         => rv_we,
            s_addr       => rv_addr,
            s_we_gated   => rv_weg,
            sc_fail      => rv_scfail,
            resv_valid_o => rv_valid
        );

    -- === Test sequence ===
    -- Drives the three blocks through the directed cases
    stim : process

        -- Waits for one clock edge
        procedure tick is begin wait until rising_edge(clk); end procedure;
    begin
        -- Reset
        resetn <= '0';
        tick;
        tick;
        resetn <= '1';
        tick;

        -- Mutex: a claim of a free mutex returns zero
        mx_addr <= "0000";
        mx_master <= mid(1);
        mx_we <= "0000";
        mx_en <= '1';
        mx_exp <= (others => '0');
        mx_exp_valid <= '1';
        mx_claim_held <= '0';
        tick;
        mx_en <= '0';
        tick;
        mx_exp_valid <= '0';
        tick;

        -- A claim of a held mutex returns the holder and does not move the ownership
        mx_master <= mid(2);
        mx_we <= "0000";
        mx_en <= '1';
        mx_exp <= x"00000002";
        mx_exp_valid <= '1';
        mx_claim_held <= '1';
        tick;
        mx_en <= '0';
        tick;
        mx_exp_valid <= '0';
        mx_claim_held <= '0';
        tick;

        -- A second claim still returns the first holder
        mx_master <= mid(2);
        mx_we <= "0000";
        mx_en <= '1';
        mx_exp <= x"00000002";
        mx_exp_valid <= '1';
        mx_claim_held <= '1';
        tick;
        mx_en <= '0';
        tick;
        mx_exp_valid <= '0';
        mx_claim_held <= '0';
        tick;

        -- After a release the next claim sees a free mutex
        mx_master <= mid(1);
        mx_we <= "1111";
        mx_wdata <= (others => '0');
        mx_en <= '1';
        tick;
        mx_en <= '0';
        tick;
        mx_master <= mid(3);
        mx_we <= "0000";
        mx_en <= '1';
        mx_exp <= (others => '0');
        mx_exp_valid <= '1';
        tick;
        mx_en <= '0';
        tick;
        mx_exp_valid <= '0';
        tick;

        -- Reservation: master 0 reserves an address
        rv_addr <= x"20";
        rv_gnt <= oh(0);
        rv_lrsc <= lr0("01");
        rv_sen <= '1';
        rv_we <= "0000";
        tick;
        rv_sen <= '0';
        rv_lrsc <= (others => '0');
        rv_gnt <= (others => '0');
        tick;

        -- Master 1 writes the same address, which breaks the reservation
        rv_addr <= x"20";
        rv_gnt <= oh(1);
        rv_lrsc <= (others => '0');
        rv_sen <= '1';
        rv_we <= "1111";
        tick;
        foreign_write_done <= '1';
        rv_sen <= '0';
        rv_we <= "0000";
        rv_gnt <= (others => '0');
        tick;
        tick;

        -- The store-conditional of master 0 must now fail
        rv_addr <= x"20";
        rv_gnt <= oh(0);
        rv_lrsc <= lr0("10");
        rv_sen <= '1';
        rv_we <= "1111";
        tick;
        rv_sen <= '0';
        rv_we <= "0000";
        rv_gnt <= (others => '0');
        rv_lrsc <= (others=>'0');
        tick;
        tick;

        -- Arbiter: locked read and write of master 0, while the other masters keep requesting
        for k in 0 to 9 loop tick; end loop;

        -- Read with the lock set, after which no other master may be granted
        ab_lock(0) <= '1';
        ab_we(3 downto 0) <= "0000";
        ab_req(0) <= '1';
        wait until rising_edge(clk) and ab_done(0) = '1';

        -- Write; the request must first be low for a cycle
        lock_window <= '1';
        ab_req(0) <= '0';
        tick;
        ab_we(3 downto 0) <= "1111";
        ab_req(0) <= '1';
        wait until rising_edge(clk) and ab_done(0) = '1';

        -- Release the lock
        lock_window <= '0';
        ab_lock(0) <= '0';
        ab_req(0) <= '0';
        for k in 0 to 9 loop tick; end loop;

        report "fabric_formal_tb: stimulus complete" severity note;
        stopc <= true;
        wait;
    end process;

    -- Other masters, which request all the time so that the lock has competition
    g_bfm_other : for i in 1 to N-1 generate
        bfm_other : process
        begin
            wait until resetn = '1';
            loop
                ab_req(i) <= '1';
                wait until rising_edge(clk) and ab_done(i) = '1';
                ab_req(i) <= '0';
                wait until rising_edge(clk);
            end loop;
        end process;
    end generate;
end architecture;
