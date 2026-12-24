-- Tests that the shared-bus protocol still works with registers between masters and arbiter
-- The arbiter, reservation unit and mutex bank serve several masters and a shared memory
-- BREAK_MODE 1 and 2 are negative controls: those runs must fail

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

-- === Bus master ===
-- Holds its request through done and drops it one clock later, like a tile
entity arb_lat_master is
    generic (
        INDEX      : natural := 0;

        -- Work done in each test pass
        NTX        : natural := 4;
        N_RND      : natural := 24;
        N_LRSC     : natural := 6;
        N_RMW      : natural := 8;
        N_MTX      : natural := 6;

        -- Mode 1 makes master 0 drop its lock early
        BREAK_MODE : natural := 0;

        -- Number of masters, the largest legal mutex owner
        N_TOTAL    : natural := 4
    );

    port (
        -- Clock and reset
        clk      : in  std_logic;
        resetn   : in  std_logic;

        -- Shared-bus request
        req      : out std_logic;
        we       : out std_logic_vector(3 downto 0);
        addr     : out std_logic_vector(11 downto 0);
        wdata    : out std_logic_vector(31 downto 0);
        lock     : out std_logic;
        lrsc     : out std_logic_vector(1 downto 0);

        -- Shared-bus response
        gnt      : in  std_logic;
        done     : in  std_logic;
        rdata    : in  std_logic_vector(31 downto 0);
        scfail   : in  std_logic;

        -- Status for the checkers
        busy     : out std_logic;
        finished : out std_logic;
        err      : out std_logic
    );
end entity;

architecture bfm of arb_lat_master is
    -- === Helper functions ===
    -- Private address range of each master
    function addr_for(k : natural) return std_logic_vector is
    begin
        return conv_std_logic_vector(INDEX*16 + k, 12);
    end function;

    -- Data pattern of each master and word
    function data_for(k : natural) return std_logic_vector is
    begin
        return x"A5" & conv_std_logic_vector(INDEX, 8)
                     & conv_std_logic_vector(k, 8) & x"C3";
    end function;

    -- Shift register for the random pass
    function lfsr16(s : std_logic_vector(15 downto 0))
        return std_logic_vector is
        variable fb : std_logic;
    begin
        fb := s(15) xor s(13) xor s(12) xor s(10);
        return s(14 downto 0) & fb;
    end function;

    -- === Addresses ===
    -- Words shared by all masters: locked, reserved, mutex-protected, and the mutex itself
    constant CTR_ADDR  : std_logic_vector(11 downto 0) := x"F00";
    constant LRSC_ADDR : std_logic_vector(11 downto 0) := x"E00";
    constant PROT_ADDR : std_logic_vector(11 downto 0) := x"D00";
    constant MTX_ADDR  : std_logic_vector(11 downto 0) := x"C00";
begin
    -- Runs all passes
    main_proc: process
        -- Reference data and scratch variables
        type model_t is array(0 to 15) of std_logic_vector(31 downto 0);
        variable model    : model_t;
        variable rd       : std_logic_vector(31 downto 0);
        variable expected : std_logic_vector(31 downto 0);
        variable lane     : natural;
        variable seed     : std_logic_vector(15 downto 0);
        variable off      : natural;
        variable scf      : std_logic;
        variable attempts : natural;
        variable got      : natural;
        variable mlane    : std_logic_vector(3 downto 0);

        -- One transaction; data and fail flag are valid only in the done cycle
        procedure txn(
            a     : in  std_logic_vector(11 downto 0);
            lanes : in  std_logic_vector(3 downto 0);
            d     : in  std_logic_vector(31 downto 0);
            tag   : in  std_logic_vector(1 downto 0);
            rd_o  : out std_logic_vector(31 downto 0);
            scf_o : out std_logic) is
        begin
            req <= '1';
            we <= lanes;
            addr <= a;
            wdata <= d;
            lrsc <= tag;
            busy <= '1';
            wait until done = '1';
            rd_o  := rdata;
            scf_o := scfail;
            wait until rising_edge(clk);
            req <= '0';
            we <= (others => '0');
            lrsc <= "00";
            busy <= '0';
            wait until rising_edge(clk);
        end procedure;
    begin
        -- Idle until reset ends
        req <= '0';
        we <= (others => '0');
        addr <= (others => '0');
        wdata <= (others => '0');
        lock <= '0';
        lrsc <= "00";
        busy <= '0';
        finished <= '0';
        err <= '0';
        wait until resetn = '1';
        wait until rising_edge(clk);

        -- === Test passes ===
        -- Pass 1: write the private range
        for k in 0 to NTX-1 loop
            txn(addr_for(k), "1111", data_for(k), "00", rd, scf);
        end loop;

        -- Pass 2: read it back
        for k in 0 to NTX-1 loop
            txn(addr_for(k), "0000", x"00000000", "00", rd, scf);
            if rd /= data_for(k) then
                err <= '1';
                report "master " & integer'image(INDEX) &
                       " READBACK mismatch at k=" & integer'image(k)
                    severity error;
            end if;
        end loop;

        -- Pass 3: write a single byte lane
        lane := INDEX mod 4;
        req <= '1';
        addr <= addr_for(0);
        wdata <= x"EEEEEEEE";
        we <= (others => '0');
        we(lane) <= '1';
        busy <= '1';
        wait until done = '1';
        wait until rising_edge(clk);
        req <= '0';
        we <= (others => '0');
        busy <= '0';
        wait until rising_edge(clk);
        expected := data_for(0);
        expected((lane+1)*8-1 downto lane*8) := x"EE";
        txn(addr_for(0), "0000", x"00000000", "00", rd, scf);
        if rd /= expected then
            err <= '1';
            report "master " & integer'image(INDEX) & " BYTE-LANE mismatch"
                severity error;
        end if;

        -- Pass 4: random accesses against a model of the private range
        for k in 0 to 15 loop
            if k = 0 then
                model(k) := expected;
            elsif k < NTX then
                model(k) := data_for(k);
            else
                model(k) := (others => '0');
            end if;
        end loop;
        seed := conv_std_logic_vector(16#B00B# + INDEX*257, 16);
        for k in 0 to N_RND-1 loop
            seed := lfsr16(seed);
            off  := conv_integer(seed(3 downto 0));
            if seed(4) = '1' then
                txn(addr_for(off), "1111", seed & (seed xor x"5A5A"), "00", rd, scf);
                model(off) := seed & (seed xor x"5A5A");
            else
                txn(addr_for(off), "0000", x"00000000", "00", rd, scf);
                if rd /= model(off) then
                    err <= '1';
                    report "master " & integer'image(INDEX) &
                           " RANDOM mismatch at off=" & integer'image(off)
                        severity error;
                end if;
            end if;
        end loop;

        -- Pass 5: shared counter with load-reserved and store-conditional
        -- The wait after a failure grows with the index, or equal masters could block each other
        for k in 0 to N_LRSC-1 loop
            attempts := 0;
            loop
                txn(LRSC_ADDR, "0000", x"00000000", "01", rd, scf);
                txn(LRSC_ADDR, "1111", rd + 1,      "10", rd, scf);
                exit when scf = '0';
                attempts := attempts + 1;
                if attempts > 256 then
                    err <= '1';
                    report "master " & integer'image(INDEX) &
                           " LR/SC retry budget EXHAUSTED (livelock?)"
                        severity error;
                    exit;
                end if;
                for b in 0 to INDEX*4 + (attempts mod 5) loop
                    wait until rising_edge(clk);
                end loop;
            end loop;
        end loop;

        -- Pass 6: shared counter under the bus lock, held from the read to the write
        for k in 0 to N_RMW-1 loop
            lock <= '1';
            req <= '1';
            we <= (others => '0');
            addr <= CTR_ADDR;
            busy <= '1';
            wait until done = '1';
            rd := rdata;
            wait until rising_edge(clk);
            req <= '0';
            busy <= '0';

            -- Negative control: early drop of the lock
            if BREAK_MODE = 1 and INDEX = 0 then
                lock <= '0';
            end if;
            wait until rising_edge(clk);
            wait until rising_edge(clk);
            req <= '1';
            we <= "1111";
            addr <= CTR_ADDR;
            busy <= '1';
            wdata <= rd + 1;
            wait until done = '1';
            wait until rising_edge(clk);
            req <= '0';
            we <= (others => '0');
            busy <= '0';
            lock <= '0';
            wait until rising_edge(clk);
        end loop;

        -- Pass 7: shared counter under a mutex
        for k in 0 to N_MTX-1 loop
            attempts := 0;
            loop
                -- A read claims the mutex; zero means acquired, else it gives the owner
                txn(MTX_ADDR, "0000", x"00000000", "00", rd, scf);
                exit when rd = x"00000000";
                got := conv_integer(rd(7 downto 0));
                if got = 0 or got > N_TOTAL then
                    err <= '1';
                    report "master " & integer'image(INDEX) &
                           " MUTEX bogus owner readback" severity error;
                end if;
                attempts := attempts + 1;
                if attempts > 4096 then
                    err <= '1';
                    report "master " & integer'image(INDEX) &
                           " MUTEX acquire budget EXHAUSTED" severity error;
                    exit;
                end if;

                -- Wait before the next try
                for b in 0 to INDEX*4 + (attempts mod 7) loop
                    wait until rising_edge(clk);
                end loop;
            end loop;

            -- A second read must give this master and keep the mutex
            txn(MTX_ADDR, "0000", x"00000000", "00", rd, scf);
            if conv_integer(rd(7 downto 0)) /= INDEX + 1 then
                err <= '1';
                report "master " & integer'image(INDEX) &
                       " MUTEX own-marker mismatch" severity error;
            end if;

            -- Counter update without the bus lock, as the mutex protects it
            txn(PROT_ADDR, "0000", x"00000000", "00", rd, scf);
            txn(PROT_ADDR, "1111", rd + 1,      "00", rd, scf);

            -- A nonzero write returns the owner and must not change it
            txn(MTX_ADDR, "1111", x"DEADBEEF", "00", rd, scf);
            if conv_integer(rd(7 downto 0)) /= INDEX + 1 then
                err <= '1';
                report "master " & integer'image(INDEX) &
                       " MUTEX nonzero write did not return the owner" severity error;
            end if;
            txn(MTX_ADDR, "0000", x"00000000", "00", rd, scf);
            if conv_integer(rd(7 downto 0)) /= INDEX + 1 then
                err <= '1';
                report "master " & integer'image(INDEX) &
                       " MUTEX nonzero write FORGED an owner" severity error;
            end if;

            -- Release with a zero on any one byte lane; the next claim proves it worked
            mlane := (others => '0');
            mlane((INDEX + k) mod 4) := '1';
            txn(MTX_ADDR, mlane, x"00000000", "00", rd, scf);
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
entity arb_lat_tb is
    generic (
        -- Register stages each way, negative control, and number of masters
        N_DELAY    : natural := 0;
        BREAK_MODE : natural := 0;
        N_MASTERS  : natural := 4
    );
end entity;

architecture sim of arb_lat_tb is

    -- === Constants and helper functions ===
    -- Number of masters
    constant N   : natural := N_MASTERS;

    -- Address bits for a number of items
    function clog2(v : natural) return natural is
        variable w : natural := 0;
    begin
        while 2**w < v loop
            w := w + 1;
        end loop;
        return w;
    end function;

    -- Larger of two numbers
    function max2(
        a : natural;
        b : natural) return natural is
    begin
        if a > b then
            return a;
        else
            return b;
        end if;
    end function;

    -- Bus widths and work of each pass
    constant MW : natural := max2(1, clog2(N));
    constant AW  : natural := 12;
    constant DW  : natural := 32;
    constant NTX : natural := 4;
    constant N_RND  : natural := 24;
    constant N_LRSC : natural := 6;
    constant N_RMW  : natural := 8;
    constant N_MTX  : natural := 6;

    -- Clock period
    constant CLK_PERIOD : time := 10 ns;

    -- === Signal declarations ===
    -- Clock, reset and run control
    signal clk        : std_logic := '0';
    signal resetn     : std_logic := '0';
    signal stop_clock : boolean   := false;

    -- Per-master array types
    type slv12_arr is array(0 to N-1) of std_logic_vector(AW-1 downto 0);
    type slv32_arr is array(0 to N-1) of std_logic_vector(DW-1 downto 0);
    type slv4_arr  is array(0 to N-1) of std_logic_vector(3 downto 0);
    type slv2_arr  is array(0 to N-1) of std_logic_vector(1 downto 0);

    -- Signals at the masters
    signal m_req      : std_logic_vector(N-1 downto 0);
    signal m_lock     : std_logic_vector(N-1 downto 0);
    signal m_busy     : std_logic_vector(N-1 downto 0);
    signal m_gnt      : std_logic_vector(N-1 downto 0);
    signal m_done     : std_logic_vector(N-1 downto 0);
    signal m_scfail   : std_logic_vector(N-1 downto 0);
    signal m_we       : slv4_arr;
    signal m_addr     : slv12_arr;
    signal m_wdata    : slv32_arr;
    signal m_lrsc     : slv2_arr;
    signal m_rdata    : std_logic_vector(DW-1 downto 0);
    signal m_finished : std_logic_vector(N-1 downto 0) := (others => '0');
    signal m_err      : std_logic_vector(N-1 downto 0) := (others => '0');

    -- Master signals as flat vectors
    signal f_we    : std_logic_vector(N*4-1 downto 0);
    signal f_addr  : std_logic_vector(N*AW-1 downto 0);
    signal f_wdata : std_logic_vector(N*DW-1 downto 0);
    signal f_lrsc  : std_logic_vector(N*2-1 downto 0);

    -- Pipes in each direction; one wide register keeps all signals at the same depth
    constant OBW : natural := N + N + N*2 + N*4 + N*AW + N*DW;
    constant IBW : natural := N + N + N + DW;
    signal ob0    : std_logic_vector(OBW-1 downto 0) := (others => '0');
    signal ob1    : std_logic_vector(OBW-1 downto 0) := (others => '0');
    signal ob2    : std_logic_vector(OBW-1 downto 0) := (others => '0');
    signal ib0    : std_logic_vector(IBW-1 downto 0) := (others => '0');
    signal ib1    : std_logic_vector(IBW-1 downto 0) := (others => '0');
    signal ib2    : std_logic_vector(IBW-1 downto 0) := (others => '0');
    signal ob_t   : std_logic_vector(OBW-1 downto 0);
    signal ob_tm1 : std_logic_vector(OBW-1 downto 0);
    signal ib_t   : std_logic_vector(IBW-1 downto 0);

    -- Positions in the outbound pipe
    constant OB_REQ  : natural := OBW - N;
    constant OB_LOCK : natural := OB_REQ - N;
    constant OB_LRSC : natural := OB_LOCK - N*2;
    constant OB_WE   : natural := OB_LRSC - N*4;
    constant OB_ADDR : natural := OB_WE - N*AW;
    constant OB_WDA  : natural := 0;

    -- Positions in the inbound pipe
    constant IB_GNT  : natural := IBW - N;
    constant IB_DONE : natural := IB_GNT - N;
    constant IB_SCF  : natural := IB_DONE - N;
    constant IB_RDA  : natural := 0;

    -- Signals at the arbiter
    signal a_req      : std_logic_vector(N-1 downto 0);
    signal a_lock     : std_logic_vector(N-1 downto 0);
    signal a_we       : std_logic_vector(N*4-1 downto 0);
    signal a_addr     : std_logic_vector(N*AW-1 downto 0);
    signal a_wdata    : std_logic_vector(N*DW-1 downto 0);
    signal a_lrsc     : std_logic_vector(N*2-1 downto 0);
    signal arb_gnt    : std_logic_vector(N-1 downto 0);
    signal arb_done   : std_logic_vector(N-1 downto 0);
    signal arb_scfail : std_logic_vector(N-1 downto 0);
    signal arb_rdata  : std_logic_vector(DW-1 downto 0);

    -- Arbiter to slave
    signal s_en      : std_logic;
    signal s_master  : std_logic_vector(MW-1 downto 0);
    signal s_we      : std_logic_vector(3 downto 0);
    signal s_we_g    : std_logic_vector(3 downto 0);
    signal s_addr    : std_logic_vector(AW-1 downto 0);
    signal s_wdata   : std_logic_vector(DW-1 downto 0);
    signal s_rdata   : std_logic_vector(DW-1 downto 0);

    -- Slave select; the read select is registered to match the read data
    signal mtx_sel   : std_logic;
    signal mtx_en    : std_logic;
    signal ram_en    : std_logic;
    signal rd_mtx    : std_logic := '0';
    signal mtx_rdata : std_logic_vector(DW-1 downto 0);
    signal ram_rdata : std_logic_vector(DW-1 downto 0) := (others => '0');

    -- Shared memory
    type ram_t is array(0 to 2**AW-1) of std_logic_vector(DW-1 downto 0);
    signal shram : ram_t := (others => (others => '0'));

    -- Sticky error flags of the checkers
    signal mutex_err : std_logic := '0';
    signal cs_err    : std_logic := '0';
    signal ghost_err : std_logic := '0';

    -- Addresses the final checks read
    constant CTR_ADDR_I  : natural := 16#F00#;
    constant LRSC_ADDR_I : natural := 16#E00#;
    constant PROT_ADDR_I : natural := 16#D00#;

begin

    -- === Clock and reset ===
    clk <= not clk after CLK_PERIOD/2 when not stop_clock else '0';
    resetn <= '0', '1' after 3*CLK_PERIOD;

    -- === Masters and boundary pipes ===
    -- One bus master for each hart
    gen_masters: for i in 0 to N-1 generate
        mst: entity work.arb_lat_master
            generic map (
                INDEX      => i,
                NTX        => NTX,
                N_RND      => N_RND,
                N_LRSC     => N_LRSC,
                N_RMW      => N_RMW,
                N_MTX      => N_MTX,
                BREAK_MODE => BREAK_MODE,
                N_TOTAL    => N
            )
            port map (
                clk      => clk,
                resetn   => resetn,
                req      => m_req(i),
                we       => m_we(i),
                addr     => m_addr(i),
                wdata    => m_wdata(i),
                lock     => m_lock(i),
                lrsc     => m_lrsc(i),
                gnt      => m_gnt(i),
                done     => m_done(i),
                rdata    => m_rdata,
                scfail   => m_scfail(i),
                busy     => m_busy(i),
                finished => m_finished(i),
                err      => m_err(i)
            );
    end generate;

    -- Flat vectors from the master signals
    gen_flat: for i in 0 to N-1 generate
        f_we((i+1)*4-1 downto i*4)      <= m_we(i);
        f_addr((i+1)*AW-1 downto i*AW)  <= m_addr(i);
        f_wdata((i+1)*DW-1 downto i*DW) <= m_wdata(i);
        f_lrsc((i+1)*2-1 downto i*2)    <= m_lrsc(i);
    end generate;

    -- Pipe inputs
    ob0 <= m_req & m_lock & f_lrsc & f_we & f_addr & f_wdata;
    ib0 <= arb_gnt & arb_done & arb_scfail & arb_rdata;

    -- Moves both directions one stage per clock
    pipes: process(clk, resetn)
    begin
        if resetn = '0' then
            ob1 <= (others => '0');
            ob2 <= (others => '0');
            ib1 <= (others => '0');
            ib2 <= (others => '0');
        elsif rising_edge(clk) then
            ob1 <= ob0;
            ob2 <= ob1;
            ib1 <= ib0;
            ib2 <= ib1;
        end if;
    end process;

    -- Selects the pipe depth
    ob_t   <= ob0 when N_DELAY = 0 else ob1 when N_DELAY = 1 else ob2;
    ob_tm1 <= ob0 when N_DELAY <= 1 else ob1;
    ib_t   <= ib0 when N_DELAY = 0 else ib1 when N_DELAY = 1 else ib2;

    -- Arbiter side; as a negative control the request can arrive one stage early
    a_req   <= ob_t(OB_REQ+N-1     downto OB_REQ) when BREAK_MODE /= 2 else
               ob_tm1(OB_REQ+N-1   downto OB_REQ);
    a_lock  <= ob_t(OB_LOCK+N-1    downto OB_LOCK);
    a_lrsc  <= ob_t(OB_LRSC+N*2-1  downto OB_LRSC);
    a_we    <= ob_t(OB_WE+N*4-1    downto OB_WE);
    a_addr  <= ob_t(OB_ADDR+N*AW-1 downto OB_ADDR);
    a_wdata <= ob_t(OB_WDA+N*DW-1  downto OB_WDA);

    -- Master side
    m_gnt    <= ib_t(IB_GNT+N-1  downto IB_GNT);
    m_done   <= ib_t(IB_DONE+N-1 downto IB_DONE);
    m_scfail <= ib_t(IB_SCF+N-1  downto IB_SCF);
    m_rdata  <= ib_t(IB_RDA+DW-1 downto IB_RDA);

    -- === Devices under test ===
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
            req      => a_req,
            we       => a_we,
            addr     => a_addr,
            wdata    => a_wdata,
            lock     => a_lock,
            gnt      => arb_gnt,
            done     => arb_done,
            rdata    => arb_rdata,
            s_en     => s_en,
            s_master => s_master,
            s_we     => s_we,
            s_addr   => s_addr,
            s_wdata  => s_wdata,
            s_rdata  => s_rdata
        );

    -- Reservation unit, which blocks a store-conditional that has lost
    resv0: entity work.resv_unit
        generic map (
            N          => N,
            ADDR_WIDTH => AW
        )
        port map (
            clk        => clk,
            resetn     => resetn,
            lr_sc      => a_lrsc,
            gnt        => arb_gnt,
            s_en       => s_en,
            s_we       => s_we,
            s_addr     => s_addr,
            s_we_gated => s_we_g,
            sc_fail    => arb_scfail
        );

    -- Slave select: the mutex bank or the memory
    mtx_sel <= '1' when s_addr(11 downto 10) = "11" and s_addr(9 downto 6) = "0000"
               else '0';
    mtx_en  <= s_en and mtx_sel;
    ram_en  <= s_en and not mtx_sel;

    -- Mutex bank
    mtx0: entity work.mutex_bank
        generic map (
            NMUTEX => 16,
            MW     => MW
        )
        port map (
            clk    => clk,
            resetn => resetn,
            en     => mtx_en,
            we     => s_we_g,
            addr   => s_addr(3 downto 0),
            wdata  => s_wdata,
            master => s_master,
            rdata  => mtx_rdata
        );

    -- === Shared memory ===
    -- Memory with the gated write strobes, so a blocked store changes nothing
    slave: process(clk)
        variable merged : std_logic_vector(DW-1 downto 0);
    begin
        if rising_edge(clk) then
            if ram_en = '1' then
                merged := shram(conv_integer(s_addr));
                for l in 0 to 3 loop
                    if s_we_g(l) = '1' then
                        merged((l+1)*8-1 downto l*8) := s_wdata((l+1)*8-1 downto l*8);
                    end if;
                end loop;
                shram(conv_integer(s_addr)) <= merged;
                ram_rdata <= merged;
            end if;
        end if;
    end process;

    -- Read data from the slave of the last access
    rd_sel: process(clk, resetn)
    begin
        if resetn = '0' then
            rd_mtx <= '0';
        elsif rising_edge(clk) then
            if s_en = '1' then
                rd_mtx <= mtx_sel;
            end if;
        end if;
    end process;
    s_rdata <= mtx_rdata when rd_mtx = '1' else ram_rdata;

    -- === Checkers ===
    -- Never more than one grant
    mutex_chk: process(clk)
        variable cnt : natural;
    begin
        if rising_edge(clk) then
            cnt := 0;
            for i in 0 to N-1 loop
                if arb_gnt(i) = '1' then cnt := cnt + 1; end if;
            end loop;
            if cnt > 1 then
                mutex_err <= '1';
                report "MUTUAL EXCLUSION VIOLATED" severity error;
            end if;
        end if;
    end process;

    -- No other master may finish a transaction inside a locked pair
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
                        cs_active := false;
                    elsif m_lock(i) = '1' and m_we(i) = "0000" then
                        cs_active := true;
                        cs_owner  := i;
                    end if;
                end if;
            end loop;
        end if;
    end process;

    -- No done for a master that has no transaction
    ghost_chk: process(clk)
    begin
        if rising_edge(clk) then
            for i in 0 to N-1 loop
                if m_done(i) = '1' and m_busy(i) = '0' then
                    ghost_err <= '1';
                    report "GHOST DONE: master " & integer'image(i) &
                           " got done with no transaction in flight"
                        severity error;
                end if;
            end loop;
        end if;
    end process;

    -- === Final checks ===
    -- Waits for all masters, checks the counters and prints the verdict
    report_proc: process
        variable v : natural;
    begin
        wait until resetn = '1';

        -- The limit grows with the number of masters
        for t in 0 to 50000 * N loop
            wait until rising_edge(clk);
            exit when m_finished = (m_finished'range => '1');
        end loop;

        if m_finished /= (m_finished'range => '1') then
            report "WATCHDOG: not all masters finished (starvation/deadlock)"
                severity failure;
        end if;

        wait for 5*CLK_PERIOD;

        -- Locked counter: no lost update
        if shram(CTR_ADDR_I) /= conv_std_logic_vector(N*N_RMW, 32) then
            v := conv_integer(shram(CTR_ADDR_I)(30 downto 0));
            report "GRANT-LOCK COUNTER MISMATCH: expected " &
                   integer'image(N*N_RMW) & " got " & integer'image(v)
                severity failure;
        end if;

        -- Reserved counter: each success counted once
        if shram(LRSC_ADDR_I) /= conv_std_logic_vector(N*N_LRSC, 32) then
            v := conv_integer(shram(LRSC_ADDR_I)(30 downto 0));
            report "LR/SC COUNTER MISMATCH: expected " &
                   integer'image(N*N_LRSC) & " got " & integer'image(v)
                severity failure;
        end if;

        -- Mutex-protected counter
        if shram(PROT_ADDR_I) /= conv_std_logic_vector(N*N_MTX, 32) then
            v := conv_integer(shram(PROT_ADDR_I)(30 downto 0));
            report "MUTEX-PROTECTED COUNTER MISMATCH: expected " &
                   integer'image(N*N_MTX) & " got " & integer'image(v)
                severity failure;
        end if;

        -- Verdict
        if (m_err = (m_err'range => '0')) and mutex_err = '0'
           and cs_err = '0' and ghost_err = '0' then
            report "ALL CHECKS PASSED" severity note;
        else
            report "CHECKS FAILED (m_err/mutex_err/cs_err/ghost_err set)"
                severity failure;
        end if;

        stop_clock <= true;
        wait;
    end process;

end architecture;
