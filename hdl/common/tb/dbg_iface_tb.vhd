-- Tests the debug ports of the hart tile: halt request, halt on reset and halted output
-- Debug registers and single steps are not covered, as they need a debug program

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

library work;
use work.constants.all;

entity dbg_iface_tb is
end entity;

architecture sim of dbg_iface_tb is

    -- === Constants ===
    -- Clock period and address width of the shared window
    constant MCLK_PERIOD : time := 41.667 ns;
    constant SH_AW_C     : natural := 15;

    -- Debug entry inside the shared window, where the bench supplies instructions
    constant DBG_ENTRY_C : std_logic_vector(31 downto 0) := x"00000100";

    -- Clocks to stay running, to enter halt, and to stay halted
    -- Generous, as the time to halt is not specified
    constant W_IDLE  : integer := 2000;
    constant W_ENTER : integer := 4000;
    constant W_HOLD  : integer := 4000;

    -- === Signal declarations ===
    -- Clock, reset, end flag and failed checks
    signal mclk   : std_logic := '0';
    signal resetn : std_logic := '0';
    signal done   : boolean   := false;
    signal fails  : integer   := 0;

    -- Tile 1: all debug ports connected
    signal t1_haltreq  : std_logic := '0';
    signal t1_rsthalt  : std_logic := '0';
    signal t1_halted   : std_logic;
    signal t1_req      : std_logic;
    signal t1_we       : std_logic_vector(3 downto 0);
    signal t1_addr     : std_logic_vector(SH_AW_C-1 downto 0);
    signal t1_wdata    : std_logic_vector(31 downto 0);
    signal t1_gnt      : std_logic := '0';
    signal t1_done     : std_logic := '0';
    signal t1_rdata    : std_logic_vector(31 downto 0) := (others => '0');
    signal t1_lrsc     : std_logic_vector(1 downto 0);
    signal t1_lock     : std_logic;
    signal t1_a0       : std_logic_vector(31 downto 0);
    signal t1_trap     : std_logic;
    signal t1_fmen     : std_logic;
    signal t1_fclk     : std_logic;
    signal t1_fmab     : std_logic_vector(31 downto 0);

    -- Tile 2: debug ports left open
    signal t2_req      : std_logic;
    signal t2_we       : std_logic_vector(3 downto 0);
    signal t2_addr     : std_logic_vector(SH_AW_C-1 downto 0);
    signal t2_wdata    : std_logic_vector(31 downto 0);
    signal t2_gnt      : std_logic := '0';
    signal t2_done     : std_logic := '0';
    signal t2_rdata    : std_logic_vector(31 downto 0) := (others => '0');
    signal t2_lrsc     : std_logic_vector(1 downto 0);
    signal t2_lock     : std_logic;
    signal t2_a0       : std_logic_vector(31 downto 0);
    signal t2_trap     : std_logic;
    signal t2_fmen     : std_logic;
    signal t2_fclk     : std_logic;
    signal t2_fmab     : std_logic_vector(31 downto 0);

    -- Fetches of tile 2, which show that it runs; its halted output cannot be seen
    signal t2_reqs     : integer := 0;

    -- === Helper procedures ===
    -- Reports one check and counts a failure
    procedure chk(
        cond     : boolean;
        msg      : string;
        signal f : inout integer) is
    begin
        if cond then
            report "CHECK ok: " & msg severity note;
        else
            -- Only a warning, so that the run goes on to the later checks
            report "CHECK FAILED: " & msg severity warning;
            f <= f + 1;
        end if;
    end procedure;

begin

    -- === Clock and bus responders ===
    -- Clock
    mclk <= not mclk after MCLK_PERIOD / 2 when not done else '0';

    -- Answers every request of tile 1; all reads return a NOP
    resp1: process(mclk)
    begin
        if rising_edge(mclk) then
            t1_done <= '0';
            t1_gnt  <= t1_req;
            if t1_req = '1' and t1_done = '0' and t1_gnt = '1' then
                t1_done  <= '1';
                t1_rdata <= x"00000013";
            end if;
        end if;
    end process;

    -- Same for tile 2, and counts its fetches
    resp2: process(mclk)
    begin
        if rising_edge(mclk) then
            t2_done <= '0';
            t2_gnt  <= t2_req;
            if t2_req = '1' and t2_done = '0' and t2_gnt = '1' then
                t2_done  <= '1';
                t2_rdata <= x"00000013";
                t2_reqs  <= t2_reqs + 1;
            end if;
        end if;
    end process;

    -- === Devices under test ===
    -- Tile 1, with all debug ports
    tile1: entity work.hart_tile
        generic map (
            PC_RST_VAL       => x"00000000",
            SH_AW            => SH_AW_C,
            ENABLE_TRAPCSR   => true,
            ENABLE_DEBUG     => true,
            DEBUG_ENTRY_ADDR => DBG_ENTRY_C
        )
        port map (
            clk              => mclk,
            resetn           => resetn,
            hart_id          => x"00000000",
            dbg_haltreq      => t1_haltreq,
            dbg_resethaltreq => t1_rsthalt,
            dbg_halted       => t1_halted,
            flash_mem_en     => t1_fmen,
            flash_clk_mem    => t1_fclk,
            flash_mab        => t1_fmab,
            sh_req           => t1_req,
            sh_we            => t1_we,
            sh_addr          => t1_addr,
            sh_wdata         => t1_wdata,
            sh_gnt           => t1_gnt,
            sh_done          => t1_done,
            sh_rdata         => t1_rdata,
            sh_lrsc          => t1_lrsc,
            sh_lock          => t1_lock,
            trap_flag        => t1_trap,
            a0               => t1_a0
        );

    -- Tile 2, without the debug ports
    tile2: entity work.hart_tile
        generic map (
            PC_RST_VAL       => x"00000000",
            SH_AW            => SH_AW_C,
            ENABLE_TRAPCSR   => true,
            ENABLE_DEBUG     => true,
            DEBUG_ENTRY_ADDR => DBG_ENTRY_C
        )
        port map (
            clk           => mclk,
            resetn        => resetn,
            hart_id       => x"00000001",
            flash_mem_en  => t2_fmen,
            flash_clk_mem => t2_fclk,
            flash_mab     => t2_fmab,
            sh_req        => t2_req,
            sh_we         => t2_we,
            sh_addr       => t2_addr,
            sh_wdata      => t2_wdata,
            sh_gnt        => t2_gnt,
            sh_done       => t2_done,
            sh_rdata      => t2_rdata,
            sh_lrsc       => t2_lrsc,
            sh_lock       => t2_lock,
            trap_flag     => t2_trap,
            a0            => t2_a0
        );

    -- === Tests ===
    -- Runs checks A to E in order
    stim: process
        variable halted_seen : boolean;
        variable reqs_a      : integer;
    begin
        report "dbg_iface_tb: D1 port-conformance bench starting" severity note;

        -- Reset both tiles
        t1_haltreq <= '0';
        t1_rsthalt <= '0';
        resetn     <= '0';
        for i in 0 to 19 loop wait until rising_edge(mclk); end loop;
        resetn <= '1';

        -- A: without a request the hart never halts
        halted_seen := false;
        for i in 0 to W_IDLE-1 loop
            wait until rising_edge(mclk);
            if t1_halted = '1' then halted_seen := true; end if;
        end loop;
        chk(not halted_seen,
            "A: dbg_halted stayed low with no halt request (knob-ON inertness)",
            fails);

        -- A2: tile 2 runs, so its open request inputs default to zero
        reqs_a := t2_reqs;
        chk(
            reqs_a > 4,
            "A2: the tie-off instance is RUNNING (shared fetches observed) -- "
                & "proves the omitted-port default is '0', not '1'",
            fails);

        -- B: a halt request stops a running hart
        t1_haltreq <= '1';
        halted_seen := false;
        for i in 0 to W_ENTER-1 loop
            wait until rising_edge(mclk);
            if t1_halted = '1' then halted_seen := true; end if;
        end loop;
        chk(
            halted_seen,
            "B: dbg_haltreq raised dbg_halted on a running hart",
            fails);

        -- C: the hart stays halted after the request ends
        t1_haltreq <= '0';
        halted_seen := true;
        for i in 0 to W_HOLD-1 loop
            wait until rising_edge(mclk);
            if t1_halted = '0' then halted_seen := false; end if;
        end loop;
        chk(
            halted_seen,
            "C: dbg_halted STAYED high after dbg_haltreq was dropped " & "(only dret may resume)",
            fails);

        -- D: tile 2 kept fetching
        chk(
            t2_reqs > reqs_a,
            "D: the omitted-debug-port tile kept fetching throughout " & "(it never halted itself)",
            fails);

        -- E: a halt request held through reset
        resetn     <= '0';
        t1_haltreq <= '0';
        t1_rsthalt <= '1';
        for i in 0 to 19 loop wait until rising_edge(mclk); end loop;
        resetn <= '1';
        halted_seen := false;
        for i in 0 to W_ENTER-1 loop
            wait until rising_edge(mclk);
            if t1_halted = '1' then halted_seen := true; end if;
        end loop;
        chk(halted_seen,
            "E: dbg_resethaltreq held across reset release raised dbg_halted",
            fails);

        wait for 1 us;

        -- Verdict
        if fails = 0 then
            report "ALL CHECKS PASSED" severity note;
        else
            report "dbg_iface_tb: FAILURES" severity note;
        end if;
        done <= true;
        wait;
    end process;

end architecture;
