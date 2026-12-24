-- VestaRV: clock-select testbench
-- Switches the clocks of SYSTEM and two timers at random periods, phases and spacing
-- No clock may show a short phase or stay stopped, and no gate enable may move at a low clock

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.env.all;
use work.constants.WDT_UNLCK_PASSWD;
use work.periph_tb_pkg.all;

entity clock_select_tb is
    generic (
        -- Test group, number of episodes and random seed; group 5 mixes everything at random
        GROUP_SEL : natural := 5;
        EPISODES  : natural := 200;
        SEED      : positive := 1
    );
end entity clock_select_tb;

architecture sim of clock_select_tb is

    -- === Constants ===
    -- Register slots and control bits
    constant SLOT_CLK_CR  : natural := 0;
    constant SLOT_DIV_CR  : natural := 1;
    constant SLOT_WDT_PASS : natural := 12;
    constant SLOT_WDT_CR  : natural := 13;
    constant SLOT_TIM_CR  : natural := 0;
    constant TEN          : natural := 64;
    constant SSEL         : natural := 256;
    constant LFXTOFF      : natural := 32;
    constant HFXTOFF      : natural := 64;
    constant SMCLK_LF     : natural := 4;
    constant SMCLKOFF     : natural := 16;

    -- === Signal declarations ===
    type time_arr is array (natural range <>) of time;

    -- Half periods and levels of HFXT, LFXT, DCO0 and DCO1; a dead source does not run
    signal half   : time_arr(0 to 3) := (20 ns, 503 ns, 13 ns, 31 ns);
    signal osc    : std_logic_vector(0 to 3) := "0000";
    signal dead   : std_logic_vector(0 to 3) := "0000";
    signal dco_en : std_logic_vector(2 to 3);

    -- Resets and the clocks under test
    signal resetn_por : std_logic := '0';
    signal resetn     : std_logic := '0';
    signal mclk       : std_logic;
    signal smclk      : std_logic;
    signal clk_lfxt   : std_logic;
    signal clk_hfxt   : std_logic;

    -- Clock requests from the timers
    type req_arr is array (0 to 1) of std_logic_vector(2 downto 0);
    signal req : req_arr;

    -- Register buses for SYSTEM and the timers
    type bus_arr is array (0 to 2) of periph_bus_t;
    signal pbus  : bus_arr := (others => PERIPH_BUS_IDLE);

    -- Watched clocks: MCLK, SMCLK, LFXT, HFXT and the two timer clocks
    signal mon    : std_logic_vector(0 to 5);
    signal armed  : boolean := false;

    -- Edges and short phases of each clock, and the shortest legal phase
    type cnt_arr is array (0 to 5) of natural;
    signal edges  : cnt_arr := (others => 0);
    signal shorts : cnt_arr := (others => 0);
    signal tmin   : time := 0 ns;

    -- Gate enables and gated clocks of HFXT, LFXT and SMCLK, with the count of bad moves
    signal gate_en : std_logic_vector(0 to 2);
    signal gate_ck : std_logic_vector(0 to 2);
    type nat3 is array (0 to 2) of natural;
    signal loose            : nat3 := (others => 0);

begin

    -- === Clock sources ===
    -- HFXT and LFXT always run
    xtal: for i in 0 to 1 generate
        xtal_proc: process begin
            wait for half(i);
            osc(i) <= not osc(i) and not dead(i);
        end process;
    end generate;

    -- A DCO starts some time after its enable and stops at the end of a low phase
    dco: for i in 2 to 3 generate
        dco_proc: process begin
            if dco_en(i) /= '1' or dead(i) = '1' then
                wait until dco_en(i) = '1' and dead(i) = '0';
                wait for 7 * half(i);
            end if;
            osc(i) <= '1';
            wait for half(i);
            osc(i) <= '0';
            wait for half(i);
        end process;
    end generate;

    -- === Devices under test ===
    -- Clock and reset block
    sys: entity work.SYSTEM
        port map (
            clk_lfxt_in  => osc(1),
            clk_hfxt_in  => osc(0),
            clk_dco0_in  => osc(2),
            clk_dco1_in  => osc(3),
            resetn_in    => '1',
            resetn_por   => resetn_por,
            resetn_sys   => resetn,
            irq_sys_wdt  => open,
            clk_mem      => mclk,
            en_mem       => pbus(0).en_mem,
            wen          => pbus(0).wen,
            addr_periph  => pbus(0).addr_periph,
            write_data   => pbus(0).write_data,
            read_data    => open,
            mclk_out     => mclk,
            smclk_out    => smclk,
            clk_lfxt_out => clk_lfxt,
            clk_hfxt_out => clk_hfxt,
            en_dco0_out  => dco_en(2),
            DCO0_BIAS    => open,
            en_dco1_out  => dco_en(3),
            DCO1_BIAS    => open,
            PGEN_mem     => open,
            tim0_clk_req => req(0),
            tim1_clk_req => req(1)
        );

    -- The two timers
    tim: for i in 0 to 1 generate
        t: entity work.TIMER
            port map (
                mclk         => mclk,
                smclk        => smclk,
                clk_lfxt     => clk_lfxt,
                clk_hfxt     => clk_hfxt,
                resetn       => resetn,
                irq_cap0     => open,
                irq_cap1     => open,
                irq_ovf      => open,
                irq_cmp0     => open,
                irq_cmp1     => open,
                irq_cmp2     => open,
                clk_mem      => mclk,
                en_mem       => pbus(i + 1).en_mem,
                wen          => pbus(i + 1).wen,
                addr_periph  => pbus(i + 1).addr_periph,
                write_data   => pbus(i + 1).write_data,
                read_data    => open,
                cmp0_ren_in  => '0',
                cmp0_out     => open,
                cmp0_dir     => open,
                cmp0_ren     => open,
                cmp1_ren_in  => '0',
                cmp1_out     => open,
                cmp1_dir     => open,
                cmp1_ren     => open,
                cap0_ren_in  => '0',
                cap0_in      => '0',
                cap0_dir     => open,
                cap0_ren     => open,
                cap1_ren_in  => '0',
                cap1_in      => '0',
                cap1_dir     => open,
                cap1_ren     => open,
                evt_compare0 => open,
                evt_overflow => open,
                clk_req      => req(i)
            );
    end generate;

    -- === Checkers ===
    -- Clocks being watched
    mon(0 to 3) <= mclk & smclk & clk_lfxt & clk_hfxt;
    mon(4) <= <<signal .clock_select_tb.tim(0).t.timer_clock : std_logic>>;
    mon(5) <= <<signal .clock_select_tb.tim(1).t.timer_clock : std_logic>>;

    -- Counts edges and short phases on each clock
    watch: for i in 0 to 5 generate
        watch_proc: process (mon(i))
            variable last : time := 0 ns;
        begin
            if rising_edge(mon(i)) then
                edges(i) <= edges(i) + 1;
            end if;
            if armed and mon(i)'event and now - last < tmin then
                shorts(i) <= shorts(i) + 1;
                if shorts(i) < 3 then
                    report "short phase of " & time'image(now - last) & " on clock " & integer'image(i)
                        severity note;
                end if;
            end if;
            last := now;
        end process;
    end generate;

    -- Gate enables and the clocks they gate
    gate_en <= <<signal .clock_select_tb.sys.cg_clk_hfxt.En : std_logic>>
             & <<signal .clock_select_tb.sys.cg_clk_lfxt.En : std_logic>>
             & <<signal .clock_select_tb.sys.cg_smclk.En : std_logic>>;
    gate_ck <= osc(0) & osc(1) & <<signal .clock_select_tb.sys.cg_smclk.ClkIn : std_logic>>;

    -- An enable that moves while its clock is low can race the next rising edge
    enables: for i in 0 to 2 generate
        enable_proc: process (gate_en(i)) begin
            if armed and gate_ck(i) = '0' then
                loose(i) <= loose(i) + 1;
            end if;
        end process;
    end generate;

    -- === Tests ===
    -- Runs the episodes of the chosen group
    stim: process
        variable s1   : positive;
        variable s2   : positive;
        variable bad  : natural := 0;
        variable eps  : natural := 0;
        variable cr   : natural := 0;
        variable cyc  : natural;
        variable slow : time;
        variable t0   : time;
        variable src  : natural;

        -- Random integer below n
        impure function rnd(n : natural) return natural is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return integer(floor(r * real(n)));
        end function;

        -- Writes one register, then waits gap MCLK cycles; a stopped MCLK does not hang it
        procedure wr(
            dev  : natural;
            slot : natural;
            data : natural;
            gap  : natural := 4) is
        begin
            wait until falling_edge(mclk) for 200 us;
            pbus(dev) <= (
                en_mem      => '0',
                wen         => "0000",
                addr_periph => std_logic_vector(to_unsigned(slot, 6)),
                write_data  => std_logic_vector(to_unsigned(data, 32))
            );
            wait until falling_edge(mclk) for 200 us;
            pbus(dev) <= PERIPH_BUS_IDLE;
            for i in 1 to gap loop
                wait until falling_edge(mclk) for 200 us;
            end loop;
        end procedure;

        -- Resets the chip with new random clock periods and phases
        procedure start is
            variable f : time;
        begin
            armed      <= false;
            resetn_por <= '0';
            half(0) <= 10 ns + rnd(30000) * 1 ps;
            half(1) <= 200 ns + rnd(900000) * 1 ps;
            half(2) <= 5 ns + rnd(60000) * 1 ps;
            half(3) <= 5 ns + rnd(60000) * 1 ps;
            wait for 4 us + rnd(1000000) * 1 ps;
            f := half(0);
            slow := half(1) * 2;
            for i in 1 to 3 loop
                if half(i) < f then f := half(i); end if;
            end loop;
            tmin       <= f - 1 ps;
            resetn_por <= '1';
            wait until resetn = '1';
            cr := 0;
            wr(1, SLOT_TIM_CR, TEN);
            wr(2, SLOT_TIM_CR, TEN);
            wait for 1 us;
            armed <= true;
            eps := eps + 1;
        end procedure;

        -- Counts an error if clock i does not run
        procedure alive(
            tag : string;
            i   : natural) is
            variable e : natural;
        begin
            e := edges(i);
            wait for 4 * slow;
            if edges(i) - e < 2 then
                bad := bad + 1;
                if bad < 6 then
                    report tag & ": clock " & integer'image(i) & " is stopped" severity note;
                end if;
            end if;
        end procedure;

        -- Selects HFXT everywhere with all sources on, after which every clock must run
        procedure recover(tag : string) is
        begin
            wr(0, SLOT_CLK_CR, 0);
            wait for 12 * slow;
            wr(1, SLOT_TIM_CR, TEN);
            wr(2, SLOT_TIM_CR, TEN);
            wait for 12 * slow;
            for i in 0 to 5 loop
                alive(tag, i);
            end loop;
        end procedure;
    begin
        -- Seeds the random numbers
        s1 := SEED;
        s2 := SEED + 77;
        for ep in 1 to EPISODES loop
            start;
            case GROUP_SEL is
                when 0 =>
                    -- SMCLK select, taken back after a random time
                    src := 1 + rnd(3);
                    wr(0, SLOT_CLK_CR, src * SMCLK_LF, 4 + rnd(2 ** (1 + rnd(8))));
                    wr(0, SLOT_CLK_CR, 0);
                    wait for 8 * slow;
                    recover("SMCLK select taken back");

                when 1 =>
                    -- The same with the slow source switched off, then on
                    wr(0, SLOT_CLK_CR, LFXTOFF);
                    wait for 4 * slow;
                    wr(0, SLOT_CLK_CR, LFXTOFF + SMCLK_LF, 4 + rnd(2 ** (1 + rnd(8))));
                    wr(0, SLOT_CLK_CR, LFXTOFF);
                    wait for 8 * slow;
                    wr(0, SLOT_CLK_CR, 0);
                    wait for 8 * slow;
                    recover("source on after a select taken back");

                when 2 =>
                    -- Timer select, taken back
                    src := 1 + rnd(3);
                    wr(1, SLOT_TIM_CR, TEN + src * SSEL, 4 + rnd(2 ** (1 + rnd(8))));
                    wr(1, SLOT_TIM_CR, TEN);
                    wait for 8 * slow;
                    recover("timer select taken back");

                when 3 =>
                    -- MCLK select, taken back
                    src := 2 + rnd(2);
                    wr(0, SLOT_CLK_CR, src, rnd(16));
                    wr(0, SLOT_CLK_CR, 0);
                    wait for 8 * slow;
                    recover("MCLK select taken back");

                when 4 =>
                    -- The source of a timer is switched off, then the timer moves away
                    src := 2 + rnd(2);
                    cr  := LFXTOFF;
                    if src = 3 then
                        wr(0, SLOT_CLK_CR, 2 + 2 * SMCLK_LF);
                        wait for 8 * slow;
                        cr := HFXTOFF + 2 + 2 * SMCLK_LF;
                    end if;
                    wr(1, SLOT_TIM_CR, TEN + src * SSEL);
                    wait for 8 * slow;
                    wr(0, SLOT_CLK_CR, cr);
                    wait for 4 * slow + rnd(1000) * 1 ns;
                    wr(1, SLOT_TIM_CR, TEN + SSEL * rnd(2));
                    wait for 12 * slow;
                    alive("timer moved off a stopped source", 4);
                    recover("timer source off");

                when 6 =>
                    -- Both dividers, any change at any spacing
                    for k in 1 to 2 + rnd(6) loop
                        wr(0, SLOT_DIV_CR, rnd(4) + 8 * rnd(4), 4 + rnd(2 ** (1 + rnd(6))));
                    end loop;
                    wr(0, SLOT_DIV_CR, 0);
                    recover("divider changes");

                when 7 =>
                    -- SMCLK switched off, then a timer moves away from it
                    wr(0, SLOT_CLK_CR, SMCLKOFF);
                    wait for 1 us;
                    wr(1, SLOT_TIM_CR, TEN + SSEL * (1 + rnd(3)));
                    wait for 12 * slow;
                    alive("timer moved off a stopped SMCLK", 4);
                    recover("SMCLK off");

                when 8 =>
                    -- Selecting a missing source and coming back must not stop the other clocks
                    src       := 1 + rnd(3);
                    dead(src) <= '1';
                    wait for 2 us;
                    wr(0, SLOT_CLK_CR, src * SMCLK_LF + LFXTOFF * rnd(2), 4 + rnd(200));
                    wr(2, SLOT_TIM_CR, TEN + 2 * SSEL, 4 + rnd(200));
                    wr(1, SLOT_TIM_CR, TEN + 3 * SSEL, 4 + rnd(200));
                    if rnd(2) = 0 then
                        wr(0, SLOT_CLK_CR, 0);
                        wr(2, SLOT_TIM_CR, TEN + SSEL);
                    else
                        -- The watchdog must bring the block back by itself
                        wr(0, SLOT_WDT_PASS, to_integer(unsigned(WDT_UNLCK_PASSWD)));
                        wr(0, SLOT_WDT_CR, 128 + 16, 0);
                        wait until resetn = '0' for 100 us;
                        if resetn /= '0' then
                            bad := bad + 1;
                            report "no watchdog reset" severity note;
                        end if;
                        armed <= false;
                        wait until resetn = '1' for 100 us;
                        wait for 1 us;
                        armed <= true;
                        wr(1, SLOT_TIM_CR, TEN);
                        wr(2, SLOT_TIM_CR, TEN + SSEL);
                    end if;
                    wait for 12 * slow;
                    for i in 0 to 5 loop
                        if i /= 2 or src /= 1 then
                            alive("source " & integer'image(src) & " missing", i);
                        end if;
                    end loop;
                    dead <= "0000";

                when others =>
                    -- Any mix of selects, dividers and switched-off sources, at any spacing
                    for k in 1 to 6 + rnd(10) loop
                        if rnd(5) = 0 then
                            wr(0, SLOT_DIV_CR, rnd(4) + 8 * rnd(4));
                        elsif rnd(2) = 0 then
                            cr := rnd(16) + LFXTOFF * rnd(16) + SMCLKOFF * (rnd(3) / 2);

                            -- MCLK from LFXT is legal but slow, so use it rarely
                            if (cr / 4) mod 4 = 1 and cr mod 4 = 1 and rnd(4) > 0 then
                                cr := cr - 1;
                            end if;
                            wr(0, SLOT_CLK_CR, cr);
                        else
                            wr(1 + rnd(2), SLOT_TIM_CR, TEN + SSEL * rnd(4));
                        end if;
                        if rnd(2) = 0 then
                            wait for rnd(5000) * 1 ns;
                        end if;
                    end loop;
                    wr(0, SLOT_DIV_CR, 0);
                    recover("random walk");
            end case;
            armed <= false;
        end loop;

        -- Final result
        report "clock_select_tb group " & integer'image(GROUP_SEL) & ": episodes " & integer'image(eps)
            & " stopped " & integer'image(bad) & " short mclk " & integer'image(shorts(0))
            & " smclk " & integer'image(shorts(1)) & " lfxt " & integer'image(shorts(2))
            & " hfxt " & integer'image(shorts(3)) & " tim0 " & integer'image(shorts(4))
            & " tim1 " & integer'image(shorts(5)) & " loose enables " & integer'image(loose(0) + loose(1) + loose(2)) severity note;
        if bad = 0 and shorts = (0, 0, 0, 0, 0, 0) and loose = (0, 0, 0) and eps = EPISODES then
            report "CLOCK_SELECT_TB PASS" severity note;
        else
            report "CLOCK_SELECT_TB FAIL" severity note;
        end if;
        finish;
    end process;

end architecture sim;
