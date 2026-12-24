-- VestaRV: external TCM port testbench
-- Reads the TCM of a real hart_tile through its external port while the core runs a check program

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity tcm_port_tb is
end entity;

architecture sim of tcm_port_tb is

    -- === Constants and types ===
    -- Bus clock and shared address width
    constant MCLK_PERIOD : time    := 41.667 ns;
    constant SH_AW_C     : natural := 15;

    -- Bus model regions: the program at 0x0 and the core's report words at 0x10000
    constant SH_RPT_BASE : integer := 16#4000#;
    constant RPT_READY   : integer := 0;
    constant RPT_ITERS   : integer := 1;
    constant RPT_ERRS    : integer := 2;
    constant READY_MAGIC : std_logic_vector(31 downto 0) := x"11111111";

    -- Words the core writes to its TCM
    constant N_PLANT     : integer := 16;
    constant PLANT_BASE  : std_logic_vector(31 downto 0) := x"a5a50000";
    constant POISON_IDX  : integer := 100;
    constant POISON_VAL  : std_logic_vector(31 downto 0) := x"deadbeef";

    -- Shared memory of the bus model
    type mem_t is array (0 to 63) of std_logic_vector(31 downto 0);

    -- Program run from shared memory, without compressed instructions
    constant PROG_IMG : mem_t := (
        -- Load the TCM base and the pattern
        16#00# => x"000082b7",
        16#01# => x"a5a50337",
        16#02# => x"00000393",
        16#03# => x"01000e93",

        -- Fill the TCM words with the pattern
        16#04# => x"00730e33",
        16#05# => x"01c2a023",
        16#06# => x"00428293",
        16#07# => x"00138393",
        16#08# => x"ffd398e3",

        -- Write the poison word, which lies outside the checked range
        16#09# => x"deadce37",
        16#0a# => x"eefe0e13",
        16#0b# => x"000082b7",
        16#0c# => x"19028293",
        16#0d# => x"01c2a023",

        -- Publish ready and clear the counters
        16#0e# => x"000105b7",
        16#0f# => x"11111637",
        16#10# => x"11160613",
        16#11# => x"00c5a023",
        16#12# => x"00000693",
        16#13# => x"00000713",

        -- Check loop
        16#14# => x"000082b7",
        16#15# => x"00000393",

        -- Load each word and count a mismatch
        16#16# => x"0002ae03",
        16#17# => x"00730f33",
        16#18# => x"01ee0463",
        16#19# => x"00168693",

        -- Next word
        16#1a# => x"00428293",
        16#1b# => x"00138393",
        16#1c# => x"ffd394e3",

        -- Publish the iteration and mismatch counts
        16#1d# => x"00170713",
        16#1e# => x"00e5a223",
        16#1f# => x"00d5a423",
        16#20# => x"fd1ff06f",
        others => x"00000000"
    );

    -- Limits in mclk, wide because only a hang should reach them
    constant W_BOOT   : integer := 60000;
    constant W_XACT   : integer := 200;
    constant W_PROG   : integer := 60000;

    -- === Signal declarations ===
    -- Clock, reset and check counts
    signal mclk   : std_logic := '0';
    signal resetn : std_logic := '0';
    shared variable sb : scoreboard;

    -- Shared bus between the model and the tile
    signal sh_req    : std_logic;
    signal sh_we     : std_logic_vector(3 downto 0);
    signal sh_addr   : std_logic_vector(SH_AW_C-1 downto 0);
    signal sh_wdata  : std_logic_vector(31 downto 0);
    signal sh_gnt    : std_logic := '0';
    signal sh_done   : std_logic := '0';
    signal sh_rdata  : std_logic_vector(31 downto 0) := (others => '0');

    -- External TCM port, which is what this bench tests
    signal x_req     : std_logic := '0';
    signal x_addr    : std_logic_vector(10 downto 0) := (others => '0');
    signal x_rdata   : std_logic_vector(31 downto 0);
    signal x_done    : std_logic;

    -- Bus model state
    signal shram     : mem_t := (others => (others => '0'));
    constant R_IDLE  : std_logic_vector(1 downto 0) := "00";
    constant R_SERVE : std_logic_vector(1 downto 0) := "01";
    constant R_REL   : std_logic_vector(1 downto 0) := "10";
    constant R_STALL : std_logic_vector(1 downto 0) := "11";
    signal rstate    : std_logic_vector(1 downto 0) := R_IDLE;

    -- Stall of the fetch that follows the core's TCM load, longer than one external read
    constant STALL_WORD : integer := 16#17#;
    constant STALL_N    : integer := 24;
    signal stall_arm : std_logic := '0';
    signal stall_win : std_logic := '0';
    signal stall_cnt : integer   := 0;
    signal stall_len : integer   := 0;

    -- Trap output of the core, and a memory of it
    signal t_trap    : std_logic;
    signal trap_seen : std_logic := '0';

    -- === Helper functions ===
    -- Word planted at a given address
    function plant_val(i : integer) return std_logic_vector is
    begin
        return std_logic_vector(unsigned(PLANT_BASE) + i);
    end function;

    -- Low half of a counter
    function ctr(v : std_logic_vector(31 downto 0)) return integer is
    begin
        return to_integer(unsigned(v(15 downto 0)));
    end function;

begin

    -- Clock, and a limit for a run that hangs
    clock_gen(mclk, MCLK_PERIOD);
    time_limit("TCM_PORT_TB", 20 ms);

    -- === Bus model and trap monitor ===
    -- Shared bus model with one master, which waits for the request to fall before a new grant
    bus_model_proc : process(mclk)
        variable wa : integer;
    begin
        if rising_edge(mclk) then
            sh_done <= '0';
            case rstate is
                -- Idle: grant a request
                when R_IDLE =>
                    if sh_req = '1' then
                        sh_gnt <= '1';
                        rstate <= R_SERVE;
                    end if;
                when R_STALL =>
                    -- Stalled: hold the access open
                    stall_len <= stall_len + 1;
                    if stall_cnt = 0 then
                        stall_win <= '0';
                        sh_done   <= '1';
                        sh_gnt    <= '0';
                        rstate    <= R_REL;
                    else
                        stall_cnt <= stall_cnt - 1;
                    end if;

                when R_SERVE =>
                    -- Serve: read the program or the report words, write only the report words
                    wa := to_integer(unsigned(sh_addr));
                    if sh_we = "0000" then
                        if wa <= 63 then
                            sh_rdata <= PROG_IMG(wa);
                        elsif wa >= SH_RPT_BASE and wa <= SH_RPT_BASE + 63 then
                            sh_rdata <= shram(wa - SH_RPT_BASE);
                        else
                            sh_rdata <= (others => '0');
                        end if;
                    else
                        if wa >= SH_RPT_BASE and wa <= SH_RPT_BASE + 63 then
                            for b in 0 to 3 loop
                                if sh_we(b) = '1' then
                                    shram(wa - SH_RPT_BASE)(8*b+7 downto 8*b)
                                        <= sh_wdata(8*b+7 downto 8*b);
                                end if;
                            end loop;
                        end if;
                    end if;
                    if stall_arm = '1' and sh_we = "0000" and wa = STALL_WORD then
                        -- Start the armed stall instead of completing
                        stall_cnt <= STALL_N;
                        stall_len <= 1;
                        stall_win <= '1';
                        rstate    <= R_STALL;
                    else
                        sh_done <= '1';
                        sh_gnt  <= '0';
                        rstate  <= R_REL;
                    end if;

                -- Release: wait for the request to fall
                when others =>
                    if sh_req = '0' then
                        rstate <= R_IDLE;
                    end if;
            end case;
        end if;
    end process;

    -- Latches a trap
    trap_mon_proc : process(mclk)
    begin
        if rising_edge(mclk) then
            if t_trap = '1' then
                trap_seen <= '1';
            end if;
        end if;
    end process;

    -- Hart tile, with its power, interrupt and debug inputs at their defaults
    tile: entity work.hart_tile
        generic map (
            PC_RST_VAL => x"00000000",
            SH_AW      => SH_AW_C
        )
        port map (
            clk           => mclk,
            resetn        => resetn,
            hart_id       => x"00000001",
            flash_mem_en  => open,
            flash_clk_mem => open,
            flash_mab     => open,
            sh_req        => sh_req,
            sh_we         => sh_we,
            sh_addr       => sh_addr,
            sh_wdata      => sh_wdata,
            sh_gnt        => sh_gnt,
            sh_done       => sh_done,
            sh_rdata      => sh_rdata,
            sh_lrsc       => open,
            sh_lock       => open,
            tcm_ext_req   => x_req,
            tcm_ext_addr  => x_addr,
            tcm_ext_rdata => x_rdata,
            tcm_ext_done  => x_done,
            trap_flag     => t_trap,
            a0            => open
        );

    -- === Tests ===
    -- Runs every test in order
    stim_proc : process

        -- Last external read: data, clocks until done, and no answer in time
        variable d        : std_logic_vector(31 downto 0);
        variable cyc      : integer;
        variable timeout  : boolean;

        -- Reads of the current test: timeouts, wrong words, and the shortest and longest delay
        variable n_to    : natural;
        variable n_bad   : natural;
        variable cyc_min : integer;
        variable cyc_max : integer;

        -- Iterations of the check program before the current test
        variable it0 : integer;

        -- === Helpers ===
        -- Starts the counts of a test
        procedure begin_test is
        begin
            n_to    := 0;
            n_bad   := 0;
            cyc_min := integer'high;
            cyc_max := 0;
            it0     := ctr(shram(RPT_ITERS));
        end procedure;

        -- One external read, after which the request is low for one clock
        procedure ext_read(idx : natural) is
        begin
            x_req   <= '1';
            x_addr  <= std_logic_vector(to_unsigned(idx, 11));
            timeout := true;
            for n in 1 to W_XACT loop
                wait_rising(mclk);
                cyc := n;
                if x_done = '1' then
                    timeout := false;
                    exit;
                end if;
            end loop;
            d := x_rdata;
            x_req <= '0';
            wait_rising(mclk);
        end procedure;

        -- Reads one word and counts a timeout or a wrong value
        procedure read_word(
            idx : natural;
            exp : std_logic_vector(31 downto 0)) is
        begin
            ext_read(idx);
            if timeout then
                n_to := n_to + 1;
                return;
            end if;
            if cyc < cyc_min then
                cyc_min := cyc;
            end if;
            if cyc > cyc_max then
                cyc_max := cyc;
            end if;
            if d /= exp then
                n_bad := n_bad + 1;
                report "external read of word " & integer'image(idx) & ": got " & hex(d) & " expected " & hex(exp)
                    severity warning;
            end if;
        end procedure;

        -- Reads every planted word and the poison word
        procedure read_all_words is
        begin
            for i in 0 to N_PLANT - 1 loop
                read_word(i, plant_val(i));
            end loop;
            read_word(POISON_IDX, POISON_VAL);
        end procedure;

        -- Checks that the check program has finished another iteration since the test began
        procedure check_progress(msg : string) is
            constant IT1 : integer := ctr(shram(RPT_ITERS));
        begin
            sb.check_true(
                msg & " (iterations " & integer'image(it0) & " -> " & integer'image(IT1) & ")",
                IT1 > it0);
        end procedure;

        -- Checks the mismatch count that the check program publishes
        procedure check_core_loads(msg : string) is
        begin
            sb.check_true(msg & " -- got " & hex(shram(RPT_ERRS)), shram(RPT_ERRS) = x"00000000");
        end procedure;

        -- === Test groups ===
        -- T5a: a request during reset is ignored, checked here because a later reset restarts the core
        procedure test_request_in_reset is
            variable saw_done : boolean := false;
        begin
            resetn <= '0';
            x_req  <= '1';
            x_addr <= std_logic_vector(to_unsigned(POISON_IDX, 11));
            for n in 1 to 40 loop
                wait_rising(mclk);
                saw_done := saw_done or x_done = '1';
            end loop;
            sb.check_true(
                "T5a: no tcm_ext_done while resetn is low (request during reset ignored)",
                not saw_done);
            sb.check_true(
                "T5a: tcm_ext_rdata parked at its reset value through reset",
                x_rdata = x"00000000");
            x_req <= '0';
            wait_rising(mclk, 2);
        end procedure;

        -- Boot: wait for the core to report ready, or the later checks mean nothing
        procedure test_boot is
        begin
            resetn <= '1';
            for n in 1 to W_BOOT loop
                wait_rising(mclk);
                exit when shram(RPT_READY) = READY_MAGIC;
            end loop;
            sb.check_true(
                "BOOT: the tile booted from the shared BFM and published READY "
                    & "(it planted its TCM patterns)",
                shram(RPT_READY) = READY_MAGIC);
            sb.check_true("BOOT: the core did not trap while planting", trap_seen = '0');
        end procedure;

        -- T1: every word reads back as the core wrote it
        procedure test_words is
        begin
            begin_test;
            read_all_words;
            sb.check_true("T1: every external read completed (no handshake timeout)", n_to = 0);
            sb.check_true("T1: all 17 externally-read words match what the core planted", n_bad = 0);
            report "tcm_port_tb: external read latency, mclk edges from request to done sample: min "
                & integer'image(cyc_min) & " max " & integer'image(cyc_max) severity note;
            sb.check_true(
                "T1: the transaction latency is DETERMINISTIC (min = max) -- the "
                    & "port does not depend on what the core happens to be doing",
                cyc_min = cyc_max);
        end procedure;

        -- T2: external reads and the running core do not disturb each other
        procedure test_contention is
        begin
            begin_test;
            for k in 1 to 24 loop
                read_all_words;
            end loop;
            sb.check_true("T2: every contended external read completed", n_to = 0);
            sb.check_true(
                "T2: every contended external read returned the planted value "
                    & "(408 reads against a running core)",
                n_bad = 0);
            check_core_loads("T2: the CORE still reads its own TCM correctly under contention "
                & "(its published mismatch count is 0)");
            check_progress("T2: the core kept making progress through the contention window");
            sb.check_true("T2: the core did not trap under contention", trap_seen = '0');
        end procedure;

        -- T3: the core makes progress under back-to-back reads, and after them
        procedure test_back_to_back is
        begin
            begin_test;
            for n in 1 to W_PROG / 10 loop
                exit when ctr(shram(RPT_ITERS)) > it0;
                read_word(POISON_IDX, POISON_VAL);
            end loop;
            check_progress("T3: the core completed a full check iteration WHILE being hammered "
                & "with back-to-back external reads -- the stall is bounded, not a livelock");
            sb.check_true("T3: no external read timed out during the hammer", n_to = 0);
            sb.check_true("T3: every hammer read returned the poison word", n_bad = 0);

            -- The core keeps running after the reads stop
            it0 := ctr(shram(RPT_ITERS));
            for n in 1 to W_PROG loop
                wait_rising(mclk);
                exit when ctr(shram(RPT_ITERS)) > it0;
            end loop;
            check_progress("T3: the core kept running after the hammer stopped");
            check_core_loads("T3: still no core-side mismatches after the hammer");
        end procedure;

        -- T5b and T5c: done lasts one clock, the data is valid with it and holds after it
        procedure test_done_pulse is
            variable stable : boolean := true;
        begin
            x_req  <= '1';
            x_addr <= std_logic_vector(to_unsigned(POISON_IDX, 11));
            for n in 1 to W_XACT loop
                wait_rising(mclk);
                exit when x_done = '1';
            end loop;
            sb.check_true("T5b: the transaction completed", x_done = '1');
            sb.check_true(
                "T5b: tcm_ext_rdata is VALID WITH the done pulse (value-with-pulse)",
                x_rdata = POISON_VAL);
            wait_rising(mclk);
            sb.check_true("T5b: tcm_ext_done is exactly ONE mclk wide", x_done = '0');

            x_req <= '0';
            for n in 1 to 200 loop
                wait_rising(mclk);
                stable := stable and x_rdata = POISON_VAL and x_done = '0';
            end loop;
            sb.check_true(
                "T5c: tcm_ext_rdata HELD its value for 200 mclk after done, and no "
                    & "spurious done fired with the request low",
                stable);
        end procedure;

        -- T5d: two reads in a row, at different addresses so that the data must change
        procedure test_two_reads is
        begin
            ext_read(3);
            sb.check_true(
                "T5d: back-to-back transaction 1 of 2 read word 3 correctly",
                not timeout and d = plant_val(3));
            ext_read(POISON_IDX);
            sb.check_true(
                "T5d: back-to-back transaction 2 of 2 read word 100 correctly "
                    & "(the one-shot rearmed on the single idle cycle)",
                not timeout and d = POISON_VAL);
            sb.check_true("T5: the core never trapped anywhere in this run", trap_seen = '0');
        end procedure;

        -- T6: an external read during a long core stall does not reach the core's own load
        procedure test_long_stall is
            variable missed : natural := 0;
        begin
            begin_test;
            for k in 0 to 17 loop
                -- Wait for the stalled fetch
                stall_arm <= '1';
                for n in 1 to W_PROG loop
                    wait_rising(mclk);
                    exit when stall_win = '1';
                end loop;
                stall_arm <= '0';
                if stall_win /= '1' then
                    missed := missed + 1;
                    exit;
                end if;

                -- Move the read to a different point of the stall on each pass, then let the core resume
                wait_rising(mclk, k mod 6 + 1);
                read_word(POISON_IDX, POISON_VAL);
                wait_rising(mclk, 61);
            end loop;
            sb.check(missed = 0, "T6: the BFM never saw the stalled fetch");

            -- The stall must be longer than the external read
            sb.check_true(
                "T6: the core's freeze really did outlast the external transaction "
                    & "(stalled fetch held " & integer'image(stall_len) & " mclk) -- "
                    & "the topology under test is present, not vacuous",
                stall_len > 10);
            sb.check_true("T6: every external read inside a long freeze completed", n_to = 0);
            sb.check_true(
                "T6: every external read inside a long freeze returned the poison "
                    & "word (the PORT side is unaffected by the freeze)",
                n_bad = 0);
            check_core_loads("T6: the CORE's own load result survived an external read taken "
                & "while it was frozen on a LONGER shared transaction -- its "
                & "published mismatch count is 0");
            check_progress("T6: the core kept making progress across the long freezes");
            sb.check_true(
                "T6: the core did not trap (a corrupted load feeds compare/branch, "
                    & "and the chip-level flavour of this bug was a PC excursion)",
                trap_seen = '0');
        end procedure;

    begin
        test_request_in_reset;
        test_boot;
        test_words;
        test_contention;
        test_back_to_back;
        test_done_pulse;
        test_two_reads;
        test_long_stall;
        sb.finish("TCM_PORT_TB");
        wait;
    end process;

end architecture;
