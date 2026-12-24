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
        -- Private range as it must be, and results of the last transaction
        type model_t is array(0 to 15) of std_logic_vector(31 downto 0);
        variable model : model_t := (others => (others => '0'));
        variable rd    : std_logic_vector(31 downto 0);
        variable scf   : std_logic;

        -- Reports a failed check
        procedure fail(msg : string) is
        begin
            err <= '1';
            report "master " & integer'image(INDEX) & " " & msg severity error;
        end procedure;

        -- Waits some clock cycles
        procedure pause(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk);
            end loop;
        end procedure;

        -- One transaction; data and fail flag are valid only in the done cycle
        procedure txn(
            a     : std_logic_vector(11 downto 0);
            lanes : std_logic_vector(3 downto 0);
            d     : std_logic_vector(31 downto 0);
            tag   : std_logic_vector(1 downto 0) := "00") is
        begin
            req   <= '1';
            we    <= lanes;
            addr  <= a;
            wdata <= d;
            lrsc  <= tag;
            busy  <= '1';
            wait until done = '1';
            rd  := rdata;
            scf := scfail;
            wait until rising_edge(clk);
            req  <= '0';
            we   <= (others => '0');
            lrsc <= "00";
            busy <= '0';
        end procedure;

        -- Reads a word, then leaves one idle clock
        procedure read_word(
            a   : std_logic_vector(11 downto 0);
            tag : std_logic_vector(1 downto 0) := "00") is
        begin
            txn(a, "0000", x"00000000", tag);
            pause(1);
        end procedure;

        -- Writes a word, then leaves one idle clock
        procedure write_word(
            a     : std_logic_vector(11 downto 0);
            d     : std_logic_vector(31 downto 0);
            lanes : std_logic_vector(3 downto 0) := "1111";
            tag   : std_logic_vector(1 downto 0) := "00") is
        begin
            txn(a, lanes, d, tag);
            pause(1);
        end procedure;

        -- The last read must give this master as the owner of the mutex
        procedure check_owner(msg : string) is
        begin
            if conv_integer(rd(7 downto 0)) /= INDEX + 1 then
                fail(msg);
            end if;
        end procedure;

        -- Passes 1 and 2: write the private range and read it back
        procedure test_private_range is
        begin
            for k in 0 to NTX-1 loop
                write_word(addr_for(k), data_for(k));
                model(k) := data_for(k);
            end loop;
            for k in 0 to NTX-1 loop
                read_word(addr_for(k));
                if rd /= data_for(k) then
                    fail("READBACK mismatch at k=" & integer'image(k));
                end if;
            end loop;
        end procedure;

        -- Pass 3: write a single byte lane
        procedure test_byte_lane is
            constant LANE  : natural := INDEX mod 4;
            variable lanes : std_logic_vector(3 downto 0) := "0000";
        begin
            lanes(LANE) := '1';
            write_word(addr_for(0), x"EEEEEEEE", lanes);
            model(0)((LANE+1)*8-1 downto LANE*8) := x"EE";
            read_word(addr_for(0));
            if rd /= model(0) then
                fail("BYTE-LANE mismatch");
            end if;
        end procedure;

        -- Pass 4: random accesses against the model of the private range
        procedure test_random is
            variable seed : std_logic_vector(15 downto 0) := conv_std_logic_vector(16#B00B# + INDEX*257, 16);
            variable off  : natural;
        begin
            for k in 0 to N_RND-1 loop
                seed := lfsr16(seed);
                off  := conv_integer(seed(3 downto 0));
                if seed(4) = '1' then
                    model(off) := seed & (seed xor x"5A5A");
                    write_word(addr_for(off), model(off));
                else
                    read_word(addr_for(off));
                    if rd /= model(off) then
                        fail("RANDOM mismatch at off=" & integer'image(off));
                    end if;
                end if;
            end loop;
        end procedure;

        -- Pass 5: shared counter with load-reserved and store-conditional
        -- The wait after a failure grows with the index, or equal masters could block each other
        procedure test_lr_sc is
            variable attempts : natural;
        begin
            for k in 0 to N_LRSC-1 loop
                attempts := 0;
                loop
                    read_word(LRSC_ADDR, tag => "01");
                    write_word(LRSC_ADDR, rd + 1, tag => "10");
                    exit when scf = '0';
                    attempts := attempts + 1;
                    if attempts > 256 then
                        fail("LR/SC retry budget EXHAUSTED (livelock?)");
                        exit;
                    end if;
                    pause(INDEX*4 + (attempts mod 5) + 1);
                end loop;
            end loop;
        end procedure;

        -- Pass 6: shared counter under the bus lock, held from the read to the write
        procedure test_locked_update is
        begin
            for k in 0 to N_RMW-1 loop
                lock <= '1';
                txn(CTR_ADDR, "0000", x"00000000");

                -- Negative control: early drop of the lock
                if BREAK_MODE = 1 and INDEX = 0 then
                    lock <= '0';
                end if;
                pause(2);
                txn(CTR_ADDR, "1111", rd + 1);
                lock <= '0';
                pause(1);
            end loop;
        end procedure;

        -- Claims the mutex by reading it; zero means acquired, else it gives the owner
        procedure claim_mutex is
            variable owner    : natural;
            variable attempts : natural := 0;
        begin
            loop
                read_word(MTX_ADDR);
                exit when rd = x"00000000";
                owner := conv_integer(rd(7 downto 0));
                if owner = 0 or owner > N_TOTAL then
                    fail("MUTEX bogus owner readback");
                end if;
                attempts := attempts + 1;
                if attempts > 4096 then
                    fail("MUTEX acquire budget EXHAUSTED");
                    exit;
                end if;
                pause(INDEX*4 + (attempts mod 7) + 1);
            end loop;
        end procedure;

        -- Pass 7: shared counter under a mutex
        procedure test_mutex is
            variable lanes : std_logic_vector(3 downto 0);
        begin
            for k in 0 to N_MTX-1 loop
                claim_mutex;

                -- A second read must give this master and keep the mutex
                read_word(MTX_ADDR);
                check_owner("MUTEX own-marker mismatch");

                -- Counter update without the bus lock, as the mutex protects it
                read_word(PROT_ADDR);
                write_word(PROT_ADDR, rd + 1);

                -- A nonzero write returns the owner and must not change it
                write_word(MTX_ADDR, x"DEADBEEF");
                check_owner("MUTEX nonzero write did not return the owner");
                read_word(MTX_ADDR);
                check_owner("MUTEX nonzero write FORGED an owner");

                -- Release with a zero on any one byte lane; the next claim proves it worked
                lanes := "0000";
                lanes((INDEX + k) mod 4) := '1';
                write_word(MTX_ADDR, x"00000000", lanes);
            end loop;
        end procedure;
    begin
        -- Idle until reset ends
        req      <= '0';
        we       <= (others => '0');
        addr     <= (others => '0');
        wdata    <= (others => '0');
        lock     <= '0';
        lrsc     <= "00";
        busy     <= '0';
        finished <= '0';
        err      <= '0';
        wait until resetn = '1';
        wait until rising_edge(clk);

        test_private_range;
        test_byte_lane;
        test_random;
        test_lr_sc;
        test_locked_update;
        test_mutex;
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
        -- Compares a shared counter with the number of updates
        procedure check_counter(
            name     : string;
            address  : natural;
            expected : natural) is
        begin
            if shram(address) /= conv_std_logic_vector(expected, 32) then
                report name & " COUNTER MISMATCH: expected " & integer'image(expected) &
                       " got " & integer'image(conv_integer(shram(address)(30 downto 0)))
                    severity failure;
            end if;
        end procedure;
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

        -- No update of a shared counter may be lost or counted twice
        check_counter("GRANT-LOCK", CTR_ADDR_I, N*N_RMW);
        check_counter("LR/SC", LRSC_ADDR_I, N*N_LRSC);
        check_counter("MUTEX-PROTECTED", PROT_ADDR_I, N*N_MTX);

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
