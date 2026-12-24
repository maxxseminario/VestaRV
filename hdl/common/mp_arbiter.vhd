-- Round-robin arbiter serializing N masters onto one single-port slave; a grant holds for the whole transaction.
-- Runs on the free-running clock: a hart gated off by its own stall could not clock its own release.
-- req is held until the one-cycle done; s_stall is only for a slave that always completes by itself.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity mp_arbiter is
    generic (
        N          : natural := 4;
        ADDR_WIDTH : natural := 12;
        DATA_WIDTH : natural := 32;
        MW         : natural := 2
    );
    port (
        clk      : in  std_logic;
        resetn   : in  std_logic;

        -- Master side
        req      : in  std_logic_vector(N-1 downto 0);
        we       : in  std_logic_vector(N*4-1 downto 0);
        addr     : in  std_logic_vector(N*ADDR_WIDTH-1 downto 0);
        wdata    : in  std_logic_vector(N*DATA_WIDTH-1 downto 0);
        lock     : in  std_logic_vector(N-1 downto 0) := (others => '0');
        gnt      : out std_logic_vector(N-1 downto 0);
        done     : out std_logic_vector(N-1 downto 0);
        rdata    : out std_logic_vector(DATA_WIDTH-1 downto 0);

        -- Slave side
        s_en     : out std_logic;
        s_stall  : in  std_logic := '0';
        s_master : out std_logic_vector(MW-1 downto 0);
        s_we     : out std_logic_vector(3 downto 0);
        s_addr   : out std_logic_vector(ADDR_WIDTH-1 downto 0);
        s_wdata  : out std_logic_vector(DATA_WIDTH-1 downto 0);
        s_rdata  : in  std_logic_vector(DATA_WIDTH-1 downto 0)
    );
end entity;

architecture behav of mp_arbiter is
    -- === Signal declarations ===
    -- Arbiter state
    type state_t is (
        IDLE,
        LATCH,
        DATA,
        LOCKED
    );
    signal state : state_t := IDLE;

    -- Current master, round-robin start and write lanes
    signal cur    : natural range 0 to N-1 := 0;
    signal rr_ptr : natural range 0 to N-1 := 0;
    signal cur_we : std_logic_vector(3 downto 0) := (others => '0');

    -- A served master stays masked until its req is seen low, never for a fixed time: its stale req would run a ghost
    -- transaction.
    signal need_release : std_logic_vector(N-1 downto 0) := (others => '0');

    -- === Functions ===
    -- One helper per width: Genus rejects a slice whose width is a function argument (CDFG-231).
    function we_of(
        v : std_logic_vector;
        i : natural) return std_logic_vector is
    begin
        return v((i+1)*4-1 downto i*4);
    end function;

    function addr_of(
        v : std_logic_vector;
        i : natural) return std_logic_vector is
    begin
        return v((i+1)*ADDR_WIDTH-1 downto i*ADDR_WIDTH);
    end function;

    function wdata_of(
        v : std_logic_vector;
        i : natural) return std_logic_vector is
    begin
        return v((i+1)*DATA_WIDTH-1 downto i*DATA_WIDTH);
    end function;
begin
    -- === Arbiter ===
    -- Checks the width of the master number
    assert 2**MW >= N
        report "mp_arbiter: MW too small for N masters (2**MW must be >= N)"
        severity failure;

    -- Runs one transaction at a time
    arb_proc: process (clk, resetn)
        variable winner : integer;
        variable idx    : natural;
    begin
        if resetn = '0' then
            state        <= IDLE;
            cur          <= 0;
            rr_ptr       <= 0;
            gnt          <= (others => '0');
            done         <= (others => '0');
            rdata        <= (others => '0');
            s_en         <= '0';
            s_master     <= (others => '0');
            s_we         <= (others => '0');
            cur_we       <= (others => '0');
            s_addr       <= (others => '0');
            s_wdata      <= (others => '0');
            need_release <= (others => '0');
        elsif rising_edge(clk) then
            -- Default outputs
            gnt  <= (others => '0');
            done <= (others => '0');
            s_en <= '0';

            -- A master that dropped its request may be served again
            for k in 0 to N-1 loop
                if req(k) = '0' then
                    need_release(k) <= '0';
                end if;
            end loop;

            case state is
                -- Picks the next waiting master
                when IDLE =>
                    winner := -1;
                    for k in 0 to N-1 loop
                        idx := (rr_ptr + k) mod N;
                        if winner = -1 and req(idx) = '1'
                           and need_release(idx) = '0' then
                            winner := idx;
                        end if;
                    end loop;

                    if winner >= 0 then
                        cur          <= winner;
                        gnt(winner)  <= '1';
                        s_en         <= '1';
                        s_master     <= std_logic_vector(to_unsigned(winner, MW));
                        s_we         <= we_of(we, winner);
                        cur_we       <= we_of(we, winner);
                        s_addr       <= addr_of(addr, winner);
                        s_wdata      <= wdata_of(wdata, winner);
                        state        <= LATCH;
                    end if;

                -- Waits for the slave
                when LATCH =>
                    gnt(cur) <= '1';
                    if s_stall = '0' then
                        state <= DATA;
                    end if;

                -- Returns the data and moves the priority on
                when DATA =>
                    gnt(cur)  <= '1';
                    done(cur) <= '1';
                    rdata     <= s_rdata;
                    if cur = N-1 then
                        rr_ptr <= 0;
                    else
                        rr_ptr <= cur + 1;
                    end if;
                    need_release(cur) <= '1';
                    if lock(cur) = '1' and cur_we = "0000" then
                        state <= LOCKED;
                    else
                        state <= IDLE;
                    end if;

                -- Keeps the bus for the write of an atomic
                when LOCKED =>
                    if lock(cur) = '0' then
                        -- Release valve: the AMO flow ended without a write (trap or IRQ divert), and the bus must
                        -- never deadlock.
                        state <= IDLE;
                    elsif req(cur) = '1' and need_release(cur) = '0' then
                        gnt(cur) <= '1';
                        s_en     <= '1';
                        s_master <= std_logic_vector(to_unsigned(cur, MW));
                        s_we     <= we_of(we, cur);
                        cur_we   <= we_of(we, cur);
                        s_addr   <= addr_of(addr, cur);
                        s_wdata  <= wdata_of(wdata, cur);
                        state    <= LATCH;
                    end if;
            end case;
        end if;
    end process;
end architecture;
