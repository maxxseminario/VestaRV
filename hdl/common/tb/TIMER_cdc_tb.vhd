-- VestaRV: TIMER register writes that meet an edge of the timer clock
-- Runs on a netlist whose flops all have their own random delays, from skew_ff.vhd
-- Each trial aims one write at a known count, and allows only the results of whole-word sampling

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.MemoryMap.all;
use work.skew_pkg.all;

entity TIMER_cdc_tb is
    generic (
        -- One test or all, trials of each, and the seed
        TEST   : string  := "all";
        TRIALS : natural := 100;
        SEED   : natural := 1;

        -- Divider and period of the timer clock source, where 0 selects the bus clock
        DIV    : natural := 1;
        SRC_PS : natural := 0;

        -- First and last bus clock of the write, from the aimed edge
        AIM_LO : integer := -12;
        AIM_HI : integer := 4;

        -- "stop" stops the timer around the write, "stopval" also loads TIMxVAL, "stopval8" then waits 8 clocks
        AROUND : string  := "none"
    );
end entity TIMER_cdc_tb;

architecture sim of TIMER_cdc_tb is

    -- === Constants ===
    -- Bus clock period
    constant PERIOD : time := 40 ns;

    -- Period of the timer clock source
    function source_period return time is
    begin
        if SRC_PS = 0 then
            return PERIOD;
        end if;
        return SRC_PS * 1 ps;
    end function;

    -- Source period and time of one count
    constant SRC : time := source_period;

    function count_time(d : natural) return time is
    begin
        return SRC * 2 ** d;
    end function;

    constant T : time := count_time(DIV);

    -- Control register bits
    constant TEN     : natural := 16#40#;
    constant CMP2RST : natural := 16#80#;
    constant CAP0EN  : natural := 16#400#;

    -- === Signal declarations ===
    -- Clocks, reset and register bus
    signal clk          : std_logic := '0';
    signal smclk        : std_logic := '0';
    signal src_clk      : std_logic := '0';
    signal resetn       : std_logic := '0';
    signal pbus         : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data    : std_logic_vector(31 downto 0);

    -- Pins and event of the timer
    signal cmp1_out     : std_logic;
    signal cap0_in      : std_logic := '0';
    signal evt_compare0 : std_logic;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and device under test ===
    clock_gen(clk, PERIOD);
    clock_gen(src_clk, SRC);
    smclk <= clk when SRC_PS = 0 else src_clk;

    -- TIMER peripheral
    dut : entity work.TIMER
        port map (
            mclk         => clk,
            smclk        => smclk,
            clk_lfxt     => '0',
            clk_hfxt     => '0',
            resetn       => resetn,
            irq_cap0     => open,
            irq_cap1     => open,
            irq_ovf      => open,
            irq_cmp0     => open,
            irq_cmp1     => open,
            irq_cmp2     => open,
            clk_mem      => clk,
            en_mem       => pbus.en_mem,
            wen          => pbus.wen,
            addr_periph  => pbus.addr_periph,
            write_data   => pbus.write_data,
            read_data    => read_data,
            cmp0_ren_in  => '0',
            cmp0_out     => open,
            cmp0_dir     => open,
            cmp0_ren     => open,
            cmp1_ren_in  => '0',
            cmp1_out     => cmp1_out,
            cmp1_dir     => open,
            cmp1_ren     => open,
            cap0_ren_in  => '0',
            cap0_in      => cap0_in,
            cap0_dir     => open,
            cap0_ren     => open,
            cap1_ren_in  => '0',
            cap1_in      => '0',
            cap1_dir     => open,
            cap1_ren     => open,
            evt_compare0 => evt_compare0,
            evt_overflow => open,
            task_start   => '0',
            task_stop    => '0'
        );

    -- === Test sequence ===
    stim_proc : process

        variable random : random_gen;

        -- State of one trial: count at the aimed edge, its time, control word and time of the write
        variable v     : unsigned(31 downto 0);
        variable t_aim : time;
        variable cr    : natural;
        variable t_wr  : time;
        variable good  : boolean;

        -- Short clock pulses, not counting those made by a reset
        variable pulses : natural;

        -- Random number below n, and random word
        impure function rnd(n : positive) return natural is
        begin
            return random.int(0, n - 1);
        end function;

        impure function rnd32 return unsigned is
        begin
            return to_unsigned(rnd(65536), 16) & to_unsigned(rnd(65536), 16);
        end function;

        -- Word with one bit changed
        impure function flip(a : unsigned(31 downto 0); b : natural) return unsigned is
            variable r : unsigned(31 downto 0) := a;
        begin
            r(b) := not r(b);
            return r;
        end function;

        -- Register write and read
        procedure wr(slot : natural; data : unsigned(31 downto 0)) is
        begin
            bus_write(clk, pbus, slot, std_logic_vector(data));
            t_wr := now - PERIOD / 2;
        end procedure;

        procedure rd(slot : natural; data : out unsigned(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, read_data, slot, r);
            data := unsigned(to_x01(r));
        end procedure;

        -- Waits n bus clock periods
        procedure wait_clocks(n : natural) is
        begin
            wait for n * PERIOD;
        end procedure;

        -- Time that every design needs to take a write over
        procedure settle is
        begin
            wait for 14 * PERIOD + 10 * SRC;
        end procedure;

        -- Starts at a count such that count value is left at t_aim, with control bits c
        procedure start(value : unsigned(31 downto 0); c : natural; c1, c2 : unsigned(31 downto 0)) is
            variable n     : natural;
            variable first : std_logic;
        begin
            n         := 1 + (20 * PERIOD + 12 * SRC) / T + rnd(maximum(1, PERIOD / T));
            v         := value;
            cr        := c + DIV * 2 ** 16;
            good      := true;
            resetn    <= '0';
            cap0_in   <= '0';
            skew_draw <= skew_draw + 1;
            wait_clocks(3);
            wait for 1 ns;
            resetn <= '1';
            pulses := short_pulses.value;
            wait_clocks(2 + rnd(4));
            wr(RegSlotTIMxCMP0, v - n);
            wr(RegSlotTIMxCMP1, c1);
            wr(RegSlotTIMxCMP2, c2);
            wr(RegSlotTIMxVAL, v - n);
            settle;
            first := evt_compare0;
            wr(RegSlotTIMxCR, to_unsigned(cr + TEN, 32));
            if evt_compare0 = first then
                wait until evt_compare0 /= first for 3 * T + 40 * PERIOD + 20 * SRC;
            end if;
            t_aim := now - evt_compare0'last_event + n * T;
        end procedure;

        -- Waits so that the next write falls on a random bus clock around the aimed edge
        procedure aim is
            variable t_go : time := t_aim + (AIM_LO + rnd(AIM_HI - AIM_LO + 1)) * PERIOD - 5 * PERIOD / 4;
        begin
            if t_go > now then
                wait for t_go - now;
            end if;
        end procedure;

        -- Whether a read count is that of a counter that left base at t0. Early and late are the errors allowed
        -- in time.
        impure function near(got, base : unsigned(31 downto 0); t0, early, late : time) return boolean is
            variable lo : integer;
            variable hi : integer;
        begin
            if is_x(std_logic_vector(got)) then
                return false;
            end if;
            lo := (now - t0 - late) / T - 1;
            hi := (now - t0 + early) / T + 2;
            return signed(got - base) >= lo and signed(got - base) <= hi;
        end function;

        -- Reads the counter now and one count later, and compares it with a count left at t0
        procedure check_count(base : unsigned(31 downto 0); t0 : time; late : time := 0 ns) is
            variable r : unsigned(31 downto 0);
        begin
            for i in 0 to 1 loop
                rd(RegSlotTIMxVAL, r);
                if not near(r, base, t0, 0 ns, late + 6 * PERIOD + 2 * SRC) then
                    good := false;
                end if;
                wait for T;
            end loop;
        end procedure;

        -- Writes one register, with the timer stopped around it if AROUND says so
        procedure change(slot : natural; data : unsigned(31 downto 0)) is
            constant STOP_LAT : time := 40 * PERIOD + 20 * SRC;
            variable r        : unsigned(31 downto 0);
        begin
            aim;
            if AROUND = "none" then
                wr(slot, data);
            else
                wr(RegSlotTIMxCR, to_unsigned(cr, 32));
                settle;
                wait_clocks(rnd(4));
                if slot = RegSlotTIMxCR then
                    wr(slot, data and not to_unsigned(TEN, 32));
                else
                    wr(slot, data);
                end if;
                if AROUND /= "stop" then
                    if slot = RegSlotTIMxVAL then
                        v := data;
                    end if;
                    wr(RegSlotTIMxVAL, v);
                    if AROUND = "stopval8" then
                        wait_clocks(8);
                    end if;
                else
                    settle;
                    rd(RegSlotTIMxVAL, r);
                    if slot /= RegSlotTIMxVAL then
                        good := good and (near(r, v, t_wr, STOP_LAT, now - t_wr + STOP_LAT)
                                or (cr >= CMP2RST and near(r, x"00000000", t_wr, STOP_LAT, now - t_wr + STOP_LAT)));
                        v    := r;
                    else
                        good := good and r = data;
                        v    := data;
                    end if;
                end if;
                wait_clocks(rnd(4));
                if slot = RegSlotTIMxCR then
                    wr(slot, data);
                else
                    wr(RegSlotTIMxCR, to_unsigned(cr + TEN, 32));
                end if;
                t_aim := t_wr;
            end if;
        end procedure;

        -- Reads the flags
        procedure flags(f : out unsigned(31 downto 0)) is
        begin
            rd(RegSlotTIMxSR, f);
        end procedure;

        -- === One trial of each test ===
        procedure trial(name : string) is
            variable a   : unsigned(31 downto 0);
            variable f   : unsigned(31 downto 0);
            variable r   : unsigned(31 downto 0);
            variable x   : unsigned(31 downto 0) := rnd32;
            variable i   : natural := 12 + rnd(10);
            variable j   : natural := 22 + rnd(10);
            variable hit : boolean;
            variable t_e : time;
            constant LAT : time := 14 * PERIOD + 6 * SRC;
        begin
            -- CMP2 or CMP1 changes from one value to another, and the count is neither. A mix of both would match.
            if name = "cmp2" or name = "cmp1" then
                if name = "cmp2" then
                    start(x, CMP2RST, x"00000000", flip(x, i));
                    change(RegSlotTIMxCMP2, flip(x, j));
                else
                    start(x, 0, flip(x, i), x"00000000");
                    change(RegSlotTIMxCMP1, flip(x, j));
                end if;
                settle;
                check_count(v, t_aim, LAT);
                flags(f);
                good := good and f(2 downto 1) = "00" and cmp1_out = '0';

            -- CMP2 is written twice, and the second write meets the transfer of the first. A mix of both would match.
            elsif name = "rewrite" then
                start(x, CMP2RST, x"00000000", x"00000000");
                aim;
                wr(RegSlotTIMxCMP2, flip(x, i));
                wait_clocks(rnd(3));
                wr(RegSlotTIMxCMP2, flip(x, j));
                settle;
                check_count(v, t_aim, LAT);
                flags(f);
                good := good and f(2) = '0';

            -- CMP2RST changes while the count equals CMP2: all of the counter clears, with the flag, or nothing
            elsif name = "cmp2rst" then
                if rnd(2) = 0 then
                    start(x, 0, x"00000000", x);
                    change(RegSlotTIMxCR, to_unsigned(cr + TEN + CMP2RST, 32));
                else
                    start(x, CMP2RST, x"00000000", x);
                    change(RegSlotTIMxCR, to_unsigned(cr + TEN - CMP2RST, 32));
                end if;
                settle;
                flags(f);
                hit := f(2) = '1';
                if AROUND /= "none" then
                    -- The stop clears the flag, so only the count tells whether the counter has cleared
                    rd(RegSlotTIMxVAL, r);
                    good := good and (near(r, v, t_aim, 0 ns, LAT + T)
                            or near(r, x"00000000", t_aim, 0 ns, LAT + 2 * T + 12 * PERIOD));
                elsif hit then
                    check_count(x"FFFFFFFF", t_aim, LAT);
                else
                    check_count(v, t_aim, LAT);
                end if;

            -- TIMxVAL loads while the timer runs
            elsif name = "val" then
                start(x, 0, x"00000000", x"00000000");
                change(RegSlotTIMxVAL, x"3FFFFFFF");
                t_e := t_wr;
                settle;
                check_count(x"3FFFFFFF", t_e, LAT + T);

            -- The timer stops while many bits change. The count holds, and goes on after a restart.
            elsif name = "stop" then
                start(x"3FFFFFFF", 0, x"00000000", x"00000000");
                aim;
                wr(RegSlotTIMxCR, to_unsigned(cr, 32));
                t_e := t_wr;
                settle;
                rd(RegSlotTIMxVAL, a);
                good := near(a, x"3FFFFFFF", t_aim, LAT, now - t_e + LAT);
                wait_clocks(rnd(8));
                rd(RegSlotTIMxVAL, r);
                good := good and r = a;
                wr(RegSlotTIMxCR, to_unsigned(cr + TEN, 32));
                t_e := t_wr;
                settle;
                check_count(a, t_e, LAT + T);

            -- DIV changes while the timer runs
            elsif name = "div" then
                start(x"3FFFFFFF", 0, x"00000000", x"00000000");
                aim;
                if DIV = 15 or (DIV > 0 and rnd(2) = 0) then
                    wr(RegSlotTIMxCR, to_unsigned(cr + TEN - 2 ** 16, 32));
                else
                    wr(RegSlotTIMxCR, to_unsigned(cr + TEN + 2 ** 16, 32));
                end if;
                settle;
                for k in 0 to 1 loop
                    rd(RegSlotTIMxVAL, r);
                    good := good and signed(r - x"3FFFFFFF") >= (-LAT - (AIM_HI - AIM_LO) * PERIOD) / T - 1
                            and signed(r - x"3FFFFFFF") <= (now - t_aim + LAT) * 2 / T + 3;
                    wait for T;
                end loop;

            -- A match just before or after a clear of its flag. A match after the clear must be flagged.
            elsif name = "clear" then
                start(x, 0, x, x"00000000");
                aim;
                wr(RegSlotTIMxSR, x"00000002");
                settle;
                flags(f);
                if t_aim > t_wr then
                    good := f(1) = '1';
                elsif t_aim < t_wr - 5 * PERIOD then
                    good := f(1) = '0';
                end if;

            -- A capture just before or after a clear of its flag
            elsif name = "capture" then
                start(x, CAP0EN, x"00000000", x"00000000");
                if t_aim - 2 * T > now then
                    wait for t_aim - 2 * T - now;
                end if;
                t_e     := now + 2 * PERIOD + 3 ns;
                cap0_in <= '1' after 2 * PERIOD + 3 ns;
                aim;
                wr(RegSlotTIMxSR, x"00000010");
                settle;
                wait for 4 * T;
                flags(f);
                rd(RegSlotTIMxCAP0, r);
                good := signed(r - x) >= (t_e - t_aim) / T - 2 and signed(r - x) <= (t_e - t_aim) / T + 5
                    and (f(4) = '1' or t_e < t_wr);

            -- Reads around the restart at CMP2, whose Gray code changes in every bit. The count goes back only once.
            elsif name = "read" then
                x := x"AAAAAAAA";
                start(x, CMP2RST, x"00000000", x);
                aim;
                a := x - 2000;
                for k in 1 to 8 loop
                    rd(RegSlotTIMxVAL, r);
                    good := good and not is_x(std_logic_vector(r)) and r <= x and (r >= a or (a >= x - 2000 and r < 2000));
                    a    := r;
                end loop;

            -- Reads over many short periods
            elsif name = "period" then
                x := to_unsigned(16 + rnd(48), 32);
                start(x, CMP2RST, x"00000000", x);
                if t_aim > now then
                    wait for t_aim - now;
                end if;
                for k in 1 to 40 loop
                    rd(RegSlotTIMxVAL, r);
                    good := good and not is_x(std_logic_vector(r)) and r <= x;
                end loop;

            -- Several writes in a row, of one register twice, then the start: the last values count
            elsif name = "burst" then
                start(x, 0, x"00000000", x"00000000");
                aim;
                a := rnd32;
                wr(RegSlotTIMxCR, to_unsigned(cr, 32));
                wr(RegSlotTIMxVAL, not a);
                wr(RegSlotTIMxVAL, a);
                wr(RegSlotTIMxCMP1, a + 1);
                wr(RegSlotTIMxCMP1, a + 5);
                wr(RegSlotTIMxCMP2, a + 2);
                wr(RegSlotTIMxCR, to_unsigned(cr + TEN, 32));
                t_e := t_wr;
                rd(RegSlotTIMxVAL, r);
                good := near(r, a, t_e, 0 ns, 1 ms);
                wait for 70 * PERIOD + 30 * SRC;
                check_count(a, t_e, 60 * PERIOD + 24 * SRC + T);
            else
                report "unknown test " & name severity failure;
            end if;
        end procedure;

        -- Runs all trials of one test
        procedure run(name : string) is
            variable bad   : natural := 0;
            variable short : natural := 0;
        begin
            if TEST /= "all" and TEST /= name then
                return;
            end if;
            for n in 1 to TRIALS loop
                trial(name);
                short := short + short_pulses.value - pulses;
                if not good then
                    bad := bad + 1;
                end if;
            end loop;
            sb.check_true(
                name & " test, DIV " & integer'image(DIV) & " source " & integer'image(SRC_PS) & " ps around " & AROUND
                    & ": " & integer'image(bad) & " bad of " & integer'image(TRIALS) & ", "
                    & integer'image(short) & " short clock pulses",
                bad = 0 and short = 0);
        end procedure;
    begin
        random.seed(SEED * 7919 + DIV * 101 + 1, 4711);
        run("cmp2");
        run("cmp1");
        run("rewrite");
        run("cmp2rst");
        run("val");
        run("stop");
        run("div");
        run("clear");
        run("capture");
        run("burst");
        run("read");
        run("period");

        -- Verdict
        sb.finish("TIMER_CDC_TB");
        wait;
    end process;

end architecture sim;
