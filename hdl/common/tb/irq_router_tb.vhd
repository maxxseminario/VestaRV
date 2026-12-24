-- Tests the interrupt router: routing, claim and complete, status words and watchdog outputs
-- Each access is a one-cycle strobe; the read data is valid one clock later

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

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

    -- Stops the clock at the end
    signal done : boolean := false;

    -- Claim register, and the value it gives when nothing is pending
    constant W_CLAIM : natural := 512;
    constant SENTINEL : std_logic_vector(31 downto 0) := (others => '1');

    -- Enable words in each row, and the number of used bits in the last one
    constant NUM_EN_WORDS : natural := (NUM_SRCS + 31) / 32;
    constant TOP_LIVE     : natural := NUM_SRCS - 32*(NUM_EN_WORDS-1);

    -- The last source, for the test of the fourth status word
    constant SRC_X : natural := NUM_SRCS - 1;
    constant BX    : natural := SRC_X mod 32;

    -- Failed checks
    signal fails : integer := 0;

begin

    -- === Clock ===
    clk <= not clk after CLK_PERIOD / 2 when not done else '0';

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
        variable rd : std_logic_vector(31 downto 0);
        variable saw_pulse : boolean;

        -- Waits n clocks
        procedure tick(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk);
            end loop;
        end procedure;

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

        -- Counts and reports a failed check
        procedure check(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                fails <= fails + 1;
                report "CHECK FAILED: " & msg severity error;

                -- Let the count update before the next check
                wait for 0 ns;
            end if;
        end procedure;

        -- Scratch variables
        variable rd32 : std_logic_vector(31 downto 0);
        variable enx  : std_logic_vector(31 downto 0);
    begin
        -- Reset
        resetn <= '0';
        tick(4);
        resetn <= '1';
        tick(2);

        -- 1. After reset all rows are zero and no interrupt is active
        check(meip = conv_std_logic_vector(0, NHARTS), "reset: meip not all-0");
        bus_read(0, 0, rd32);
        check(rd32 = x"00000000", "reset: H0ENL not 0");

        -- 2. Rows: write and read, byte lanes, unused bits and reserved word
        bus_write(4*3 + 0, 0, x"DEADBEEF", "1111");
        bus_read(4*3 + 0, 1, rd32);
        check(rd32 = x"DEADBEEF", "H3ENL readback");
        bus_write(4*3 + 0, 0, x"115500AA", "0011");
        bus_read(4*3 + 0, 0, rd32);
        check(rd32 = x"DEAD00AA", "H3ENL lane merge");

        -- Unused bits of the last enable word stay zero
        bus_write(4*3 + (NUM_EN_WORDS-1), 0, x"FFFFFFFF", "1111");
        bus_read(4*3 + (NUM_EN_WORDS-1), 0, rd32);
        if TOP_LIVE < 32 then
            check(conv_integer(rd32(31 downto TOP_LIVE)) = 0,
                  "top EN word dead bits not masked (storage)");
        end if;
        if NUM_EN_WORDS < 4 then
            bus_read(4*3 + 3, 0, rd32);
            check(rd32 = x"00000000", "reserved row word not 0");
        end if;

        -- Clear row 3
        bus_write(4*3 + 0, 0, x"00000000", "1111");
        bus_write(4*3 + (NUM_EN_WORDS-1), 0, x"00000000", "1111");

        -- 3. A row past the last hart reads zero
        bus_write(4*NHARTS + 0, 0, x"FFFFFFFF", "1111");
        bus_read(4*NHARTS + 0, 0, rd32);
        check(rd32 = x"00000000", "dead row not 0");

        -- 4. A routed source interrupts its hart only
        bus_write(4*1 + 0, 0, x"00000020", "1111");
        irq_in(5) <= '1';
        tick(3);
        check(meip(1) = '1', "meip(1) did not rise");
        check(meip(0) = '0' and meip(2) = '0' and meip(3) = '0',
              "unrouted meip rose");

        -- 5. A source routed to two harts can be claimed only once
        bus_write(4*2 + 0, 0, x"00000020", "1111");
        tick(3);
        check(meip(2) = '1', "meip(2) did not rise (multi-route)");
        bus_read(W_CLAIM, 2, rd32);
        check(rd32 = x"00000005", "claim(hart2) /= 5");
        tick(2);
        check(meip(1) = '0' and meip(2) = '0',
              "in_service did not mask meip on all harts");

        -- The second hart finds nothing
        bus_read(W_CLAIM, 1, rd32);
        check(rd32 = SENTINEL, "second claim not sentinel");

        -- 6. Complete: with the source still high, the interrupt returns
        -- Completing the no-source value does nothing
        bus_write(W_CLAIM, 0, SENTINEL, "1111");
        tick(2);
        check(meip(1) = '0', "sentinel complete had an effect");

        -- Any hart may complete the claim
        bus_write(W_CLAIM, 1, x"00000005", "1111");
        tick(3);
        check(meip(1) = '1' and meip(2) = '1',
              "re-pend after complete-with-level-high failed");

        -- With the source low, the interrupt stays away
        irq_in(5) <= '0';
        tick(3);
        check(meip(1) = '0' and meip(2) = '0', "meip stuck after level drop");

        -- 7. The lowest pending source is claimed first
        bus_write(4*0 + 0, 0, x"00000408", "1111");
        irq_in(3)  <= '1';
        irq_in(10) <= '1';
        tick(3);
        check(meip(0) = '1', "meip(0) did not rise");
        bus_read(W_CLAIM, 0, rd32);
        check(rd32 = x"00000003", "priority: first claim /= 3");
        bus_read(W_CLAIM, 0, rd32);
        check(rd32 = x"0000000A", "priority: second claim /= 10");

        -- 8. Status words: pending and in service
        bus_read(516, 0, rd32);
        check(rd32(3) = '1' and rd32(10) = '1', "PENDL levels wrong");
        bus_read(520, 0, rd32);
        check(rd32(3) = '1' and rd32(10) = '1', "INSVCL flags wrong");
        irq_in(3)  <= '0';
        irq_in(10) <= '0';
        bus_write(W_CLAIM, 0, x"00000003", "1111");
        bus_write(W_CLAIM, 0, x"0000000A", "1111");
        bus_read(520, 0, rd32);
        check(rd32 = x"00000000", "INSVCL not cleared after completes");
        bus_write(4*0 + 0, 0, x"00000000", "1111");

        -- 8b. Fourth status word, with the last source
        if NUM_SRCS > 96 then
            -- Route the source to hart 0
            bus_read(519, 0, rd32);
            check(rd32 = x"00000000", "PENDX not 0 while idle");
            enx := (others => '0');
            enx(BX) := '1';
            bus_write(4*0 + 3, 0, enx, "1111");
            irq_in(SRC_X) <= '1';
            tick(3);
            check(meip(0) = '1', "meip(0) did not rise for word-3 source");
            bus_read(519, 0, rd32);
            check(rd32(BX) = '1', "PENDX bit not set");
            bus_read(523, 0, rd32);
            check(rd32 = x"00000000", "INSVCX set before claim");

            -- Claim, then complete with the source low
            bus_read(W_CLAIM, 0, rd32);
            check(rd32 = conv_std_logic_vector(SRC_X, 32), "claim /= word-3 source");
            bus_read(523, 0, rd32);
            check(rd32(BX) = '1', "INSVCX bit not set after claim");
            irq_in(SRC_X) <= '0';
            bus_write(W_CLAIM, 0, conv_std_logic_vector(SRC_X, 32), "1111");
            bus_read(523, 0, rd32);
            check(rd32 = x"00000000", "INSVCX not cleared after complete");
            bus_read(519, 0, rd32);
            check(rd32 = x"00000000", "PENDX not 0 after level drop");
            bus_write(4*0 + 3, 0, x"00000000", "1111");
        else
            -- With fewer sources both words read zero
            bus_read(519, 0, rd32);
            check(rd32 = x"00000000", "PENDX not 0 at NUM_SRCS <= 96");
            bus_read(523, 0, rd32);
            check(rd32 = x"00000000", "INSVCX not 0 at NUM_SRCS <= 96");
        end if;

        -- 9. The two CLINT sources never interrupt through the router
        bus_write(4*1 + 2, 0, x"00180000", "1111");
        irq_in(83) <= '1';
        irq_in(84) <= '1';
        tick(3);
        check(meip(1) = '0', "CLINT source leaked into meip");
        irq_in(83) <= '0';
        irq_in(84) <= '0';
        bus_write(4*1 + 2, 0, x"00000000", "1111");

        -- 10. Watchdog outputs: routed flag, and a pulse on complete
        check(wdt_routed = '0', "wdt_routed high with source 0 unrouted");
        bus_write(4*2 + 0, 0, x"00000001", "1111");
        tick(1);
        check(wdt_routed = '1', "wdt_routed did not rise");
        irq_in(0) <= '1';
        tick(3);
        check(meip(2) = '1', "WDT source did not deliver");
        bus_read(W_CLAIM, 2, rd32);
        check(rd32 = x"00000000", "WDT claim /= 0");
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
                    check(false, "wdt_complete longer than one cycle");
                end if;
                saw_pulse := true;
            end if;
        end loop;
        check(saw_pulse, "no wdt_complete pulse on COMPLETE(0)");

        -- The routed flag falls with the enable bit
        bus_write(4*2 + 0, 0, x"00000000", "1111");
        tick(1);
        check(wdt_routed = '0', "wdt_routed did not fall");

        -- Verdict
        tick(2);
        if fails = 0 then
            report "ALL CHECKS PASSED" severity note;
        else
            report "CHECKS FAILED: " & integer'image(fails) severity error;
        end if;
        done <= true;
        wait;
    end process;

end architecture;
