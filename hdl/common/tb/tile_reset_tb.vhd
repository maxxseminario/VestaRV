-- VestaRV: tile reset release testbench
-- Resets one tile by the pad, the watchdog, its power sequencer and the boot gate, wired as in the MCU
-- The tile clock never stops, so the tile must release its own flops two clock edges later

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity tile_reset_tb is
    generic (
        SEED : positive := 1
    );
end entity tile_reset_tb;

architecture sim of tile_reset_tb is

    -- === Constants and signals ===
    -- HFXT period, and the width of the shared address
    constant PERIOD : time    := 40 ns;
    constant AW     : natural := 15;

    -- Registers of the power controller, and its boot gate bits: arm, release on power good, close again
    constant PWRCR   : natural := 0;
    constant PWRWAKE : natural := 5;
    constant GATE    : std_logic_vector(31 downto 0) := x"00000013";

    -- Clocks and resets
    signal clk_hfxt   : std_logic := '0';
    signal clk_lfxt   : std_logic := '0';
    signal mclk       : std_logic;
    signal resetn_por : std_logic := '0';
    signal resetn     : std_logic;
    signal pgood_rstn : std_logic;
    signal pd_rstn    : std_logic_vector(1 downto 1);
    signal pd_iso_en  : std_logic_vector(1 downto 1);
    signal tile_rstn  : std_logic;

    -- Register bus of SYSTEM, bus of the power controller and the power good pad
    signal pbus  : periph_bus_t := PERIPH_BUS_IDLE;
    signal en    : std_logic := '0';
    signal addr  : std_logic_vector(3 downto 0)  := (others => '0');
    signal wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal pgood : std_logic := '1';

    -- Core clock and reset inside the tile
    signal clk_cpu : std_logic;
    signal rst_n   : std_logic;

    -- Shared bus of the tile
    signal req      : std_logic;
    signal req_iso  : std_logic_vector(1 downto 0);
    signal we       : std_logic_vector(7 downto 0)      := (others => '0');
    signal sh_addr  : std_logic_vector(2*AW-1 downto 0) := (others => '0');
    signal sh_wdata : std_logic_vector(63 downto 0)     := (others => '0');
    signal gnt      : std_logic_vector(1 downto 0);
    signal done     : std_logic_vector(1 downto 0);
    signal rdata    : std_logic_vector(31 downto 0);
    signal s_en     : std_logic;
    signal s_we     : std_logic_vector(3 downto 0);
    signal s_addr   : std_logic_vector(AW-1 downto 0);
    signal s_wdata  : std_logic_vector(31 downto 0);
    signal s_rdata  : std_logic_vector(31 downto 0) := (others => '0');

    -- What the monitors saw: releases, clock edges in reset, up to the release of the flops and before the core runs
    signal releases  : natural := 0;
    signal on_rise   : boolean := false;
    signal waited    : natural := 0;
    signal cut       : boolean := true;
    signal low_edges : natural := 0;
    signal quiet     : natural := 0;
    signal core_runs : boolean := false;

    -- First fetch since the release, and the numbers the program stored
    signal fetches  : natural := 0;
    signal first_at : natural := 0;
    signal stores   : natural := 0;
    signal in_order : boolean := true;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and time limit ===
    clock_gen(clk_hfxt, PERIOD);
    clock_gen(clk_lfxt, 900 ns);
    time_limit("TILE_RESET_TB", 20 ms);

    -- === Devices under test ===
    -- Clock and system reset
    system0: entity work.SYSTEM
        port map (
            clk_lfxt_in  => clk_lfxt,
            clk_hfxt_in  => clk_hfxt,
            clk_dco0_in  => '0',
            clk_dco1_in  => '0',
            resetn_in    => '1',
            resetn_por   => resetn_por,
            resetn_sys   => resetn,
            irq_sys_wdt  => open,
            clk_mem      => mclk,
            en_mem       => pbus.en_mem,
            wen          => pbus.wen,
            addr_periph  => pbus.addr_periph,
            write_data   => pbus.write_data,
            read_data    => open,
            mclk_out     => mclk,
            smclk_out    => open,
            clk_lfxt_out => open,
            clk_hfxt_out => open,
            en_dco0_out  => open,
            DCO0_BIAS    => open,
            en_dco1_out  => open,
            DCO1_BIAS    => open,
            PGEN_mem     => open
        );

    -- Power controller with the wait times of the chip
    pwr0: entity work.pwr_ctrl
        generic map (
            NHARTS => 2
        )
        port map (
            clk          => mclk,
            resetn       => resetn,
            en           => en,
            we           => "1111",
            addr         => addr,
            wdata        => wdata,
            rdata        => open,
            pd_iso_en    => pd_iso_en,
            pd_sleep     => open,
            pd_rstn      => pd_rstn,
            pgood_pad    => pgood,
            strap_pad    => '0',
            field_detect => '0',
            pgood_rstn   => pgood_rstn
        );

    tile_rstn <= resetn and pd_rstn(1) and pgood_rstn;

    -- Tile
    tile: entity work.hart_tile
        generic map (
            SH_AW => AW
        )
        port map (
            clk           => mclk,
            resetn        => tile_rstn,
            hart_id       => x"00000001",
            dbg_halted    => open,
            flash_mem_en  => open,
            flash_clk_mem => open,
            flash_mab     => open,
            sh_req        => req,
            sh_we         => we(3 downto 0),
            sh_addr       => sh_addr(AW-1 downto 0),
            sh_wdata      => sh_wdata(31 downto 0),
            sh_gnt        => gnt(0),
            sh_done       => done(0),
            sh_rdata      => rdata,
            sh_lrsc       => open,
            sh_scfail     => '0',
            sh_resv_valid => '0',
            sh_lock       => open,
            tcm_ext_rdata => open,
            tcm_ext_done  => open,
            trap_flag     => open,
            a0            => open
        );

    -- Isolation and arbiter
    req_iso <= '0' & (req and not pd_iso_en(1));

    arbiter: entity work.mp_arbiter
        generic map (
            N          => 2,
            ADDR_WIDTH => AW,
            MW         => 1
        )
        port map (
            clk      => mclk,
            resetn   => resetn,
            req      => req_iso,
            we       => we,
            addr     => sh_addr,
            wdata    => sh_wdata,
            gnt      => gnt,
            done     => done,
            rdata    => rdata,
            s_en     => s_en,
            s_master => open,
            s_we     => s_we,
            s_addr   => s_addr,
            s_wdata  => s_wdata,
            s_rdata  => s_rdata
        );

    -- === Memory ===
    -- Program that stores 1, 2, 3 and so on
    memory_proc: process (mclk, tile_rstn)
    begin
        if rising_edge(mclk) and s_en = '1' then
            if s_we /= "0000" then
                stores   <= stores + 1;
                in_order <= in_order and unsigned(s_wdata) = stores + 1;
            else
                fetches <= fetches + 1;
                if fetches = 0 then
                    first_at <= to_integer(unsigned(s_addr));
                end if;
            end if;
            case to_integer(unsigned(s_addr)) is
                when 0      => s_rdata <= x"000100B7";  -- lui  x1, 0x10
                when 1      => s_rdata <= x"00000113";  -- addi x2, x0, 0
                when 2      => s_rdata <= x"00110113";  -- addi x2, x2, 1
                when 3      => s_rdata <= x"0020A023";  -- sw   x2, 0(x1)
                when others => s_rdata <= x"FF9FF06F";  -- j    0x8
            end case;
        end if;
        if tile_rstn = '0' then
            fetches  <= 0;
            stores   <= 0;
            in_order <= true;
        end if;
    end process;

    -- === Monitor ===
    -- Counts the edges of the tile clock and of the core clock around each release
    clk_cpu <= <<signal tile.clk_cpu : std_logic>>;
    rst_n   <= <<signal tile.rst_n : std_logic>>;

    release_proc: process (tile_rstn, rst_n, mclk, clk_cpu)
        variable t_rise : time := 0 ns;
        variable t_low  : time := 0 ns;
        variable n      : natural := 0;
    begin
        if rising_edge(mclk) then
            t_rise := now;
            if tile_rstn = '0' then
                low_edges <= low_edges + 1;
            elsif not core_runs then
                quiet <= quiet + 1;
                n     := n + 1;
            end if;
        end if;
        if falling_edge(tile_rstn) then
            low_edges <= 0;
            t_low     := now;
        end if;
        if falling_edge(rst_n) then
            cut <= t_low = now;
        end if;
        if rising_edge(rst_n) then
            on_rise <= t_rise = now;
            waited  <= n;
        end if;
        if rising_edge(tile_rstn) then
            releases  <= releases + 1;
            quiet     <= 0;
            n         := 0;
            core_runs <= false;
        elsif rising_edge(clk_cpu) then
            core_runs <= true;
        end if;
    end process;

    -- === Test sequence ===
    -- Every way to reset the tile
    stim_proc: process
        variable rand : random_gen;
        variable r0   : natural;

        -- Writes a register of the power controller
        procedure pwr_write(
            slot : natural;
            data : std_logic_vector(31 downto 0)) is
        begin
            wait_falling(mclk);
            en    <= '1';
            addr  <= std_logic_vector(to_unsigned(slot, 4));
            wdata <= data;
            wait_falling(mclk);
            en <= '0';
        end procedure;

        -- Sets the MCLK divider and waits for the change
        procedure set_divider(div : natural) is
        begin
            bus_write(mclk, pbus, RegSlotSYS_CLK_DIV_CR, std_logic_vector(to_unsigned(9 * div, 32)));
            wait for 8 * PERIOD * 2 ** div;
        end procedure;

        -- Checks one release of the tile and that its program starts again
        procedure check_release(tag : string) is
        begin
            if releases = r0 then
                wait until releases /= r0 for 400 * 8 * PERIOD;
            end if;
            wait_rising(mclk, 120);
            sb.check_true(tag & ": one release", releases = r0 + 1);
            sb.check_true(tag & ": MCLK runs in reset", low_edges >= 2);
            sb.check_true(tag & ": the flops assert at once", cut);
            sb.check_true(tag & ": the flops release on a rising edge of MCLK", on_rise);
            sb.check_true(tag & ": edges before the flops release " & integer'image(waited), waited = 2);
            sb.check_true(tag & ": core clock waits, edges " & integer'image(quiet), quiet >= 4);
            sb.check_true(tag & ": first fetch at 0", first_at = 0);
            sb.check_true(tag & ": program runs, stores " & integer'image(stores), stores >= 2 and in_order);
        end procedure;

        -- System reset by the pad
        procedure test_pad is
        begin
            r0         := releases;
            resetn_por <= '0';
            wait for 1 ps;
            sb.check_bit("pad: asserts at once", tile_rstn, '0');
            wait for 3 * PERIOD + rand.int(1, 40000) * 1 ps;
            resetn_por <= '1';
            check_release("pad");
        end procedure;

        -- System reset by a watchdog timeout
        procedure test_watchdog is
        begin
            r0 := releases;
            bus_write(mclk, pbus, RegSlotSYS_WDT_PASS, WDT_UNLCK_PASSWD);
            bus_write(mclk, pbus, RegSlotSYS_WDT_CR, x"00000094");
            check_release("watchdog");
        end procedure;

        -- Tile switched off and on
        procedure test_wake is
        begin
            r0 := releases;
            pwr_write(PWRCR, x"00000002");
            wait_rising(mclk, rand.int(20, 60));
            sb.check_bit("wake: held while off", tile_rstn, '0');
            pwr_write(PWRCR, x"00000000");
            check_release("wake");
        end procedure;

        -- Boot gate closed by a loss of power good, and opened again
        procedure test_boot_gate is
        begin
            pwr_write(PWRWAKE, GATE);
            wait_rising(mclk, 4);
            sb.check_bit("boot gate: open while power is good", tile_rstn, '1');
            r0    := releases;
            pgood <= '0';
            wait until falling_edge(pgood_rstn) for 100 * PERIOD;
            wait for 1 ps;
            sb.check_bit("boot gate: closes at once", tile_rstn, '0');
            wait_rising(mclk, rand.int(4, 40));
            pgood <= '1';
            check_release("boot gate");

            -- A tile that wakes behind a closed gate stays in reset
            pgood <= '0';
            pwr_write(PWRCR, x"00000002");
            wait_rising(mclk, 30);
            pwr_write(PWRCR, x"00000000");
            wait_rising(mclk, 300);
            sb.check_bit("wake behind the gate: held", tile_rstn, '0');
            r0    := releases;
            pgood <= '1';
            check_release("wake behind the gate");
            pwr_write(PWRWAKE, x"00000000");
        end procedure;

    begin
        rand.seed(SEED, 7);
        wait for 10 * PERIOD + rand.int(1, 40000) * 1 ps;
        r0         := releases;
        resetn_por <= '1';
        check_release("power on");
        for div in 0 to 3 loop
            set_divider(div);
            test_wake;
            test_boot_gate;
            test_pad;
            set_divider(div);
            test_watchdog;
        end loop;

        -- Verdict
        sb.finish("TILE_RESET_TB");
        wait;
    end process;

end architecture sim;