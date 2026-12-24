-- Tests the interrupt router: routing, claim and complete, status words and watchdog outputs
-- Each access is a one-cycle strobe; the read data is valid one clock later

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use work.periph_tb_pkg.all;

entity irq_router_tb is
    generic (
        NHARTS   : natural := 4;
        NUM_SRCS : natural := 85;
        MW       : natural := 2
    );
end entity;

architecture tb of irq_router_tb is

    -- === Constants and signals ===
    -- Clock period
    constant CLK_PERIOD : time := 40 ns;

    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Register port; master is the hart that makes the access
    signal en     : std_logic := '0';
    signal we     : std_logic_vector(3 downto 0) := (others => '0');
    signal addr   : std_logic_vector(9 downto 0) := (others => '0');
    signal wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal rdata  : std_logic_vector(31 downto 0);
    signal master : std_logic_vector(MW-1 downto 0) := (others => '0');

    -- Interrupt sources, and the interrupt output for each hart
    signal irq_in : std_logic_vector(NUM_SRCS-1 downto 0) := (others => '0');
    signal meip   : std_logic_vector(NHARTS-1 downto 0);

    -- Watchdog outputs
    signal wdt_routed   : std_logic;
    signal wdt_complete : std_logic;

    -- Claim register, and the value it gives when nothing is pending
    constant W_CLAIM : natural := 512;
    constant SENTINEL : std_logic_vector(31 downto 0) := (others => '1');

    -- Enable words in each row, and the number of used bits in the last one
    constant NUM_EN_WORDS : natural := (NUM_SRCS + 31) / 32;
    constant TOP_LIVE     : natural := NUM_SRCS - 32*(NUM_EN_WORDS-1);

    -- The last source, for the test of the fourth status word
    constant SRC_X : natural := NUM_SRCS - 1;
    constant BX    : natural := SRC_X mod 32;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clock and time limit ===
    clock_gen(clk, CLK_PERIOD);
    time_limit("IRQ_ROUTER_TB", 100 us);

    -- === Device under test ===
    -- Interrupt router
    dut: entity work.irq_router
        generic map (
            NHARTS   => NHARTS,
            NUM_SRCS => NUM_SRCS,
            MW       => MW
        )
        port map (
            clk          => clk,
            resetn       => resetn,
            en           => en,
            we           => we,
            addr         => addr,
            wdata        => wdata,
            rdata        => rdata,
            master       => master,
            irq_in       => irq_in,
            meip_out     => meip,
            wdt_routed   => wdt_routed,
            wdt_complete => wdt_complete
        );

    -- === Tests ===
    -- Runs all checks in order
    stim: process
        variable rd32      : std_logic_vector(31 downto 0);
        variable enx       : std_logic_vector(31 downto 0);
        variable saw_pulse : boolean;

        -- Reads a register as hart mst
        procedure bus_read(
            waddr      : natural;
            mst        : natural;
            variable v : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            en     <= '1';
            we     <= "0000";
            addr   <= conv_std_logic_vector(waddr, 10);
            master <= conv_std_logic_vector(mst, MW);
            wait until rising_edge(clk);
            en <= '0';
            wait until rising_edge(clk);
            v := rdata;
        end procedure;

        -- Writes byte lanes of a register as hart mst
        procedure bus_write(
            waddr : natural;
            mst   : natural;
            v     : std_logic_vector(31 downto 0);
            lanes : std_logic_vector(3 downto 0)) is
        begin
            wait until rising_edge(clk);
            en     <= '1';
            we     <= lanes;
            addr   <= conv_std_logic_vector(waddr, 10);
            wdata  <= v;
            master <= conv_std_logic_vector(mst, MW);
            wait until rising_edge(clk);
            en <= '0';
            we <= "0000";
            wait until rising_edge(clk);
        end procedure;

        -- After reset all rows are zero and no interrupt is active
        procedure test_reset is
        begin
            sb.check(meip = conv_std_logic_vector(0, NHARTS), "reset: meip not all-0");
            bus_read(0, 0, rd32);
            sb.check(rd32 = x"00000000", "reset: H0ENL not 0");
        end procedure;

        -- Rows: write and read, byte lanes, unused bits and reserved word
        procedure test_rows is
        begin
            bus_write(4*3 + 0, 0, x"DEADBEEF", "1111");
            bus_read(4*3 + 0, 1, rd32);
            sb.check(rd32 = x"DEADBEEF", "H3ENL readback");
            bus_write(4*3 + 0, 0, x"115500AA", "0011");
            bus_read(4*3 + 0, 0, rd32);
            sb.check(rd32 = x"DEAD00AA", "H3ENL lane merge");

            -- Unused bits of the last enable word stay zero
            bus_write(4*3 + (NUM_EN_WORDS-1), 0, x"FFFFFFFF", "1111");
            bus_read(4*3 + (NUM_EN_WORDS-1), 0, rd32);
            if TOP_LIVE < 32 then
                sb.check(conv_integer(rd32(31 downto TOP_LIVE)) = 0, "top EN word dead bits not masked (storage)");
            end if;
            if NUM_EN_WORDS < 4 then
                bus_read(4*3 + 3, 0, rd32);
                sb.check(rd32 = x"00000000", "reserved row word not 0");
            end if;

            -- Clear row 3
            bus_write(4*3 + 0, 0, x"00000000", "1111");
            bus_write(4*3 + (NUM_EN_WORDS-1), 0, x"00000000", "1111");
        end procedure;

        -- A row past the last hart reads zero
        procedure test_dead_row is
        begin
            bus_write(4*NHARTS + 0, 0, x"FFFFFFFF", "1111");
            bus_read(4*NHARTS + 0, 0, rd32);
            sb.check(rd32 = x"00000000", "dead row not 0");
        end procedure;

        -- A routed source interrupts its hart only
        procedure test_one_route is
        begin
            bus_write(4*1 + 0, 0, x"00000020", "1111");
            irq_in(5) <= '1';
            wait_rising(clk, 3);
            sb.check(meip(1) = '1', "meip(1) did not rise");
            sb.check(meip(0) = '0' and meip(2) = '0' and meip(3) = '0', "unrouted meip rose");
        end procedure;

        -- A source routed to two harts can be claimed only once
        procedure test_two_routes is
        begin
            bus_write(4*2 + 0, 0, x"00000020", "1111");
            wait_rising(clk, 3);
            sb.check(meip(2) = '1', "meip(2) did not rise (multi-route)");
            bus_read(W_CLAIM, 2, rd32);
            sb.check(rd32 = x"00000005", "claim(hart2) /= 5");
            wait_rising(clk, 2);
            sb.check(meip(1) = '0' and meip(2) = '0', "in_service did not mask meip on all harts");

            -- The second hart finds nothing
            bus_read(W_CLAIM, 1, rd32);
            sb.check(rd32 = SENTINEL, "second claim not sentinel");
        end procedure;

        -- Complete: with the source still high, the interrupt returns
        -- Completing the no-source value does nothing
        procedure test_complete is
        begin
            bus_write(W_CLAIM, 0, SENTINEL, "1111");
            wait_rising(clk, 2);
            sb.check(meip(1) = '0', "sentinel complete had an effect");

            -- Any hart may complete the claim
            bus_write(W_CLAIM, 1, x"00000005", "1111");
            wait_rising(clk, 3);
            sb.check(meip(1) = '1' and meip(2) = '1', "re-pend after complete-with-level-high failed");

            -- With the source low, the interrupt stays away
            irq_in(5) <= '0';
            wait_rising(clk, 3);
            sb.check(meip(1) = '0' and meip(2) = '0', "meip stuck after level drop");
        end procedure;

        -- The lowest pending source is claimed first
        procedure test_priority is
        begin
            bus_write(4*0 + 0, 0, x"00000408", "1111");
            irq_in(3)  <= '1';
            irq_in(10) <= '1';
            wait_rising(clk, 3);
            sb.check(meip(0) = '1', "meip(0) did not rise");
            bus_read(W_CLAIM, 0, rd32);
            sb.check(rd32 = x"00000003", "priority: first claim /= 3");
            bus_read(W_CLAIM, 0, rd32);
            sb.check(rd32 = x"0000000A", "priority: second claim /= 10");
        end procedure;

        -- Status words: pending and in service
        procedure test_status is
        begin
            bus_read(516, 0, rd32);
            sb.check(rd32(3) = '1' and rd32(10) = '1', "PENDL levels wrong");
            bus_read(520, 0, rd32);
            sb.check(rd32(3) = '1' and rd32(10) = '1', "INSVCL flags wrong");
            irq_in(3)  <= '0';
            irq_in(10) <= '0';
            bus_write(W_CLAIM, 0, x"00000003", "1111");
            bus_write(W_CLAIM, 0, x"0000000A", "1111");
            bus_read(520, 0, rd32);
            sb.check(rd32 = x"00000000", "INSVCL not cleared after completes");
            bus_write(4*0 + 0, 0, x"00000000", "1111");
        end procedure;

        -- Fourth status word, with the last source
        procedure test_status_word_3 is
        begin
            if NUM_SRCS > 96 then
                -- Route the source to hart 0
                bus_read(519, 0, rd32);
                sb.check(rd32 = x"00000000", "PENDX not 0 while idle");
                enx := (others => '0');
                enx(BX) := '1';
                bus_write(4*0 + 3, 0, enx, "1111");
                irq_in(SRC_X) <= '1';
                wait_rising(clk, 3);
                sb.check(meip(0) = '1', "meip(0) did not rise for word-3 source");
                bus_read(519, 0, rd32);
                sb.check(rd32(BX) = '1', "PENDX bit not set");
                bus_read(523, 0, rd32);
                sb.check(rd32 = x"00000000", "INSVCX set before claim");

                -- Claim, then complete with the source low
                bus_read(W_CLAIM, 0, rd32);
                sb.check(rd32 = conv_std_logic_vector(SRC_X, 32), "claim /= word-3 source");
                bus_read(523, 0, rd32);
                sb.check(rd32(BX) = '1', "INSVCX bit not set after claim");
                irq_in(SRC_X) <= '0';
                bus_write(W_CLAIM, 0, conv_std_logic_vector(SRC_X, 32), "1111");
                bus_read(523, 0, rd32);
                sb.check(rd32 = x"00000000", "INSVCX not cleared after complete");
                bus_read(519, 0, rd32);
                sb.check(rd32 = x"00000000", "PENDX not 0 after level drop");
                bus_write(4*0 + 3, 0, x"00000000", "1111");
            else
                -- With fewer sources both words read zero
                bus_read(519, 0, rd32);
                sb.check(rd32 = x"00000000", "PENDX not 0 at NUM_SRCS <= 96");
                bus_read(523, 0, rd32);
                sb.check(rd32 = x"00000000", "INSVCX not 0 at NUM_SRCS <= 96");
            end if;
        end procedure;

        -- The two CLINT sources never interrupt through the router
        procedure test_clint_sources is
        begin
            bus_write(4*1 + 2, 0, x"00180000", "1111");
            irq_in(83) <= '1';
            irq_in(84) <= '1';
            wait_rising(clk, 3);
            sb.check(meip(1) = '0', "CLINT source leaked into meip");
            irq_in(83) <= '0';
            irq_in(84) <= '0';
            bus_write(4*1 + 2, 0, x"00000000", "1111");
        end procedure;

        -- Watchdog outputs: routed flag, and a pulse on complete
        procedure test_watchdog_outputs is
        begin
            sb.check(wdt_routed = '0', "wdt_routed high with source 0 unrouted");
            bus_write(4*2 + 0, 0, x"00000001", "1111");
            wait_rising(clk);
            sb.check(wdt_routed = '1', "wdt_routed did not rise");
            irq_in(0) <= '1';
            wait_rising(clk, 3);
            sb.check(meip(2) = '1', "WDT source did not deliver");
            bus_read(W_CLAIM, 2, rd32);
            sb.check(rd32 = x"00000000", "WDT claim /= 0");
            irq_in(0) <= '0';

            -- Completing source 0 must give a pulse of exactly one clock
            saw_pulse := false;
            wait until rising_edge(clk);
            en     <= '1';
            we     <= "1111";
            addr   <= conv_std_logic_vector(W_CLAIM, 10);
            wdata  <= x"00000000";
            master <= conv_std_logic_vector(2, MW);
            wait until rising_edge(clk);
            en <= '0';
            we <= "0000";
            for i in 1 to 4 loop
                wait until rising_edge(clk);
                if wdt_complete = '1' then
                    if saw_pulse then
                        sb.check(false, "wdt_complete longer than one cycle");
                    end if;
                    saw_pulse := true;
                end if;
            end loop;
            sb.check(saw_pulse, "no wdt_complete pulse on COMPLETE(0)");

            -- The routed flag falls with the enable bit
            bus_write(4*2 + 0, 0, x"00000000", "1111");
            wait_rising(clk);
            sb.check(wdt_routed = '0', "wdt_routed did not fall");
        end procedure;

    begin
        -- Reset
        resetn <= '0';
        wait_rising(clk, 4);
        resetn <= '1';
        wait_rising(clk, 2);

        test_reset;
        test_rows;
        test_dead_row;
        test_one_route;
        test_two_routes;
        test_complete;
        test_priority;
        test_status;
        test_status_word_3;
        test_clint_sources;
        test_watchdog_outputs;

        -- Verdict
        wait_rising(clk, 2);
        sb.finish("IRQ_ROUTER_TB");
        wait;
    end process;

end architecture;
