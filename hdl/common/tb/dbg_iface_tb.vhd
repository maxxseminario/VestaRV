-- Tests the debug ports of the hart tile: halt request, halt on reset and halted output
-- Debug registers and single steps are not covered, as they need a debug program

library ieee;
use ieee.std_logic_1164.all;
use work.periph_tb_pkg.all;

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
    -- Clock, reset and check counts
    signal mclk   : std_logic := '0';
    signal resetn : std_logic := '0';
    shared variable sb : scoreboard;

    -- Debug ports of tile 1; those of tile 2 stay open
    signal t1_haltreq : std_logic := '0';
    signal t1_rsthalt : std_logic := '0';
    signal t1_halted  : std_logic;

    -- Shared bus of tiles 1 and 2
    type rdata_t is array (1 to 2) of std_logic_vector(31 downto 0);
    signal sh_req   : std_logic_vector(1 to 2);
    signal sh_gnt   : std_logic_vector(1 to 2) := (others => '0');
    signal sh_done  : std_logic_vector(1 to 2) := (others => '0');
    signal sh_rdata : rdata_t := (others => (others => '0'));

    -- Fetches of tile 2, which show that it runs; its halted output cannot be seen
    signal t2_reqs : natural := 0;

begin

    -- === Clock and bus responders ===
    -- Clock, and a limit for a run that hangs
    clock_gen(mclk, MCLK_PERIOD);
    time_limit("DBG_IFACE_TB", 5 ms);

    -- Answers every request; all reads return a NOP
    responders_gen : for t in 1 to 2 generate
        responder_proc : process(mclk)
        begin
            if rising_edge(mclk) then
                sh_done(t) <= '0';
                sh_gnt(t)  <= sh_req(t);
                if sh_req(t) = '1' and sh_done(t) = '0' and sh_gnt(t) = '1' then
                    sh_done(t)  <= '1';
                    sh_rdata(t) <= x"00000013";
                end if;
            end if;
        end process;
    end generate;

    -- Counts the fetches of tile 2
    fetch_count_proc : process(mclk)
    begin
        if rising_edge(mclk) then
            if sh_done(2) = '1' then
                t2_reqs <= t2_reqs + 1;
            end if;
        end if;
    end process;

    -- === Devices under test ===
    -- Tile 1, with all debug ports
    tile1 : entity work.hart_tile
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
            flash_mem_en     => open,
            flash_clk_mem    => open,
            flash_mab        => open,
            sh_req           => sh_req(1),
            sh_we            => open,
            sh_addr          => open,
            sh_wdata         => open,
            sh_gnt           => sh_gnt(1),
            sh_done          => sh_done(1),
            sh_rdata         => sh_rdata(1),
            sh_lrsc          => open,
            sh_lock          => open,
            trap_flag        => open,
            a0               => open
        );

    -- Tile 2, without the debug ports
    tile2 : entity work.hart_tile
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
            flash_mem_en  => open,
            flash_clk_mem => open,
            flash_mab     => open,
            sh_req        => sh_req(2),
            sh_we         => open,
            sh_addr       => open,
            sh_wdata      => open,
            sh_gnt        => sh_gnt(2),
            sh_done       => sh_done(2),
            sh_rdata      => sh_rdata(2),
            sh_lrsc       => open,
            sh_lock       => open,
            trap_flag     => open,
            a0            => open
        );

    -- === Tests ===
    -- Runs checks A to E in order
    stim_proc : process

        -- Fetches of tile 2 after check A
        variable reqs_a : natural;

        -- Watches the halted output for n clocks: high at least once, and high all the time
        procedure watch_halted(
            n      : in  natural;
            ever   : out boolean;
            always : out boolean) is
            variable high : natural := 0;
        begin
            for i in 1 to n loop
                wait_rising(mclk);
                if t1_halted = '1' then
                    high := high + 1;
                end if;
            end loop;
            ever   := high > 0;
            always := high = n;
        end procedure;

        -- Resets both tiles, with or without a halt request that is held through reset
        procedure reset_tiles(halt_on_reset : std_logic) is
        begin
            t1_haltreq <= '0';
            t1_rsthalt <= halt_on_reset;
            resetn     <= '0';
            wait_rising(mclk, 20);
            resetn <= '1';
        end procedure;

        -- A: without a request no hart halts
        procedure test_no_request is
            variable ever   : boolean;
            variable always : boolean;
        begin
            watch_halted(W_IDLE, ever, always);
            sb.check_true("A: dbg_halted stayed low with no halt request (knob-ON inertness)", not ever);

            -- Tile 2 runs, so its open request inputs default to zero
            reqs_a := t2_reqs;
            sb.check_true(
                "A2: the tie-off instance is RUNNING (shared fetches observed) -- "
                    & "proves the omitted-port default is '0', not '1'",
                reqs_a > 4);
        end procedure;

        -- B and C: a halt request stops a running hart, which stays halted after the request ends
        procedure test_halt_request is
            variable ever   : boolean;
            variable always : boolean;
        begin
            t1_haltreq <= '1';
            watch_halted(W_ENTER, ever, always);
            sb.check_true("B: dbg_haltreq raised dbg_halted on a running hart", ever);
            t1_haltreq <= '0';
            watch_halted(W_HOLD, ever, always);
            sb.check_true(
                "C: dbg_halted STAYED high after dbg_haltreq was dropped (only dret may resume)",
                always);
        end procedure;

        -- D: tile 2 kept fetching
        procedure test_open_ports is
        begin
            sb.check_true(
                "D: the omitted-debug-port tile kept fetching throughout (it never halted itself)",
                t2_reqs > reqs_a);
        end procedure;

        -- E: a halt request held through reset
        procedure test_halt_on_reset is
            variable ever   : boolean;
            variable always : boolean;
        begin
            reset_tiles('1');
            watch_halted(W_ENTER, ever, always);
            sb.check_true("E: dbg_resethaltreq held across reset release raised dbg_halted", ever);
        end procedure;

    begin
        reset_tiles('0');
        test_no_request;
        test_halt_request;
        test_open_ports;
        test_halt_on_reset;
        sb.finish("DBG_IFACE_TB");
        wait;
    end process;

end architecture;
