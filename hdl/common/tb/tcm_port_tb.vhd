-- VestaRV: external TCM port testbench
-- Reads the TCM of a real hart_tile through its external port while the core runs a check program

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

library work;
use work.constants.all;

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
    -- Clock, reset and failure count
    signal mclk   : std_logic := '0';
    signal resetn : std_logic := '0';
    signal tb_end : boolean   := false;
    signal fails  : integer   := 0;

    -- Shared bus between the model and the tile
    signal sh_req    : std_logic;
    signal sh_we     : std_logic_vector(3 downto 0);
    signal sh_addr   : std_logic_vector(SH_AW_C-1 downto 0);
    signal sh_wdata  : std_logic_vector(31 downto 0);
    signal sh_gnt    : std_logic := '0';
    signal sh_done   : std_logic := '0';
    signal sh_rdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal sh_lrsc   : std_logic_vector(1 downto 0);
    signal sh_lock   : std_logic;

    -- Other ports of the tile
    signal t_a0      : std_logic_vector(31 downto 0);
    signal t_trap    : std_logic;
    signal t_fmen    : std_logic;
    signal t_fclk    : std_logic;
    signal t_fmab    : std_logic_vector(31 downto 0);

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

    -- Remembers any trap of the core
    signal trap_seen : std_logic := '0';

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
            report "CHECK FAILED: " & msg severity warning;
            f <= f + 1;
        end if;
    end procedure;

    -- Word as hex text
    function hex8(v : std_logic_vector(31 downto 0)) return string is
        constant D : string(1 to 16) := "0123456789abcdef";
        variable s : string(1 to 8);
        variable n : integer;
    begin
        for i in 0 to 7 loop
            n := conv_integer('0' & v(4*i+3 downto 4*i));
            s(8-i) := D(n+1);
        end loop;
        return s;
    end function;

    -- One external read, with its delay in mclk; request must then be low for a cycle
    procedure ext_read(
        signal clk_s     : in  std_logic;
        signal req_s     : out std_logic;
        signal addr_s    : out std_logic_vector(10 downto 0);
        signal done_s    : in  std_logic;
        signal rdata_s   : in  std_logic_vector(31 downto 0);
        constant widx    : in  integer;
        variable d       : out std_logic_vector(31 downto 0);
        variable cyc     : out integer;
        variable timeout : out boolean) is
        variable n : integer := 0;
    begin
        req_s   <= '1';
        addr_s  <= conv_std_logic_vector(widx, 11);
        timeout := false;
        loop
            wait until rising_edge(clk_s);
            n := n + 1;
            exit when done_s = '1';
            if n >= W_XACT then
                timeout := true;
                exit;
            end if;
        end loop;
        d   := rdata_s;
        cyc := n;
        req_s <= '0';
        wait until rising_edge(clk_s);
    end procedure;

    -- Word planted at a given address
    function plant_val(i : integer) return std_logic_vector is
    begin
        return PLANT_BASE + conv_std_logic_vector(i, 32);
    end function;

    -- Low half of a counter, since conv_integer warns on 32-bit values
    function ctr(v : std_logic_vector(31 downto 0)) return integer is
    begin
        return conv_integer('0' & v(15 downto 0));
    end function;

begin

    -- Clock
    mclk <= not mclk after MCLK_PERIOD / 2 when not tb_end else '0';

    -- === Bus model and trap monitor ===
    -- Shared bus model with one master, which waits for the request to fall before a new grant
    bfm: process(mclk)
        variable wa : integer;
    begin
        if rising_edge(mclk) then
            sh_done <= '0';
            case rstate is
                -- Idle: grant a request
                when R_IDLE =>
                    -- Nothing in flight: grant as soon as the tile raises req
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
                    wa := conv_integer(sh_addr);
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
    trap_mon: process(mclk)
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
            flash_mem_en  => t_fmen,
            flash_clk_mem => t_fclk,
            flash_mab     => t_fmab,
            sh_req        => sh_req,
            sh_we         => sh_we,
            sh_addr       => sh_addr,
            sh_wdata      => sh_wdata,
            sh_gnt        => sh_gnt,
            sh_done       => sh_done,
            sh_rdata      => sh_rdata,
            sh_lrsc       => sh_lrsc,
            sh_lock       => sh_lock,
            tcm_ext_req   => x_req,
            tcm_ext_addr  => x_addr,
            tcm_ext_rdata => x_rdata,
            tcm_ext_done  => x_done,
            trap_flag     => t_trap,
            a0            => t_a0
        );

    -- === Test sequence ===
    -- Runs every test in order
    stim: process
        variable d        : std_logic_vector(31 downto 0);
        variable cyc      : integer;
        variable to_flag  : boolean;
        variable cyc_min  : integer;
        variable cyc_max  : integer;
        variable n_bad    : integer;
        variable n_to     : integer;
        variable i        : integer;
        variable k        : integer;
        variable it0      : integer;
        variable it1      : integer;
        variable boot_ok  : boolean;
        variable saw_done : boolean;
        variable stable   : boolean;
        variable hold_val : std_logic_vector(31 downto 0);
    begin
        report "tcm_port_tb: CPR2 external TCM slave port bench starting" severity note;

        -- T5a: a request during reset is ignored, checked here because a later reset restarts the core
        resetn <= '0';
        x_req  <= '1';
        x_addr <= conv_std_logic_vector(POISON_IDX, 11);
        saw_done := false;
        for n in 0 to 39 loop
            wait until rising_edge(mclk);
            if x_done = '1' then saw_done := true; end if;
        end loop;
        chk(not saw_done,
            "T5a: no tcm_ext_done while resetn is low (request during reset ignored)",
            fails);
        chk(
            x_rdata = x"00000000",
            "T5a: tcm_ext_rdata parked at its reset value through reset",
            fails);
        x_req <= '0';
        wait until rising_edge(mclk);
        wait until rising_edge(mclk);

        -- Boot: wait for the core to report ready, or the later checks mean nothing
        resetn <= '1';
        boot_ok := false;
        for n in 0 to W_BOOT-1 loop
            wait until rising_edge(mclk);
            if shram(RPT_READY) = READY_MAGIC then
                boot_ok := true;
                exit;
            end if;
        end loop;
        chk(
            boot_ok,
            "BOOT: the tile booted from the shared BFM and published READY " & "(it planted its TCM patterns)",
            fails);
        chk(trap_seen = '0', "BOOT: the core did not trap while planting", fails);
        if not boot_ok then
            report "tcm_port_tb: core never booted -- remaining checks are vacuous"
                severity warning;
        end if;

        -- T1: every word reads back as the core wrote it
        n_bad   := 0;
        n_to    := 0;
        cyc_min := 1000000;
        cyc_max := 0;
        for i in 0 to N_PLANT-1 loop
            ext_read(mclk, x_req, x_addr, x_done, x_rdata, i, d, cyc, to_flag);
            if to_flag then
                n_to := n_to + 1;
            else
                if cyc < cyc_min then cyc_min := cyc; end if;
                if cyc > cyc_max then cyc_max := cyc; end if;
                if d /= plant_val(i) then
                    n_bad := n_bad + 1;
                    report "T1 word " & integer'image(i) & ": got " & hex8(d)
                        & " expected " & hex8(plant_val(i)) severity warning;
                end if;
            end if;
        end loop;

        -- Read the poison word
        ext_read(mclk, x_req, x_addr, x_done, x_rdata, POISON_IDX, d, cyc, to_flag);
        if to_flag then
            n_to := n_to + 1;
        else
            if cyc < cyc_min then cyc_min := cyc; end if;
            if cyc > cyc_max then cyc_max := cyc; end if;
            if d /= POISON_VAL then
                n_bad := n_bad + 1;
                report "T1 poison word: got " & hex8(d) & " expected "
                    & hex8(POISON_VAL) severity warning;
            end if;
        end if;
        chk(n_to = 0, "T1: every external read completed (no handshake timeout)", fails);
        chk(
            n_bad = 0,
            "T1: all 17 externally-read words match what the core planted",
            fails);
        report "tcm_port_tb: external read latency, mclk edges from request to "
            & "done sample: min " & integer'image(cyc_min)
            & " max " & integer'image(cyc_max) severity note;
        chk(
            cyc_min = cyc_max,
            "T1: the transaction latency is DETERMINISTIC (min = max) -- the "
                & "port does not depend on what the core happens to be doing",
            fails);

        -- T2: external reads and the running core do not disturb each other
        it0   := ctr(shram(RPT_ITERS));
        n_bad := 0;
        n_to  := 0;
        for k in 0 to 23 loop
            for i in 0 to N_PLANT-1 loop
                ext_read(mclk, x_req, x_addr, x_done, x_rdata, i, d, cyc, to_flag);
                if to_flag then
                    n_to := n_to + 1;
                elsif d /= plant_val(i) then
                    n_bad := n_bad + 1;
                end if;
            end loop;
            ext_read(mclk, x_req, x_addr, x_done, x_rdata, POISON_IDX, d, cyc, to_flag);
            if to_flag then
                n_to := n_to + 1;
            elsif d /= POISON_VAL then
                n_bad := n_bad + 1;
            end if;
        end loop;
        chk(n_to = 0, "T2: every contended external read completed", fails);
        chk(
            n_bad = 0,
            "T2: every contended external read returned the planted value " & "(408 reads against a running core)",
            fails);
        chk(
            shram(RPT_ERRS) = x"00000000",
            "T2: the CORE still reads its own TCM correctly under contention "
                & "(its published mismatch count is 0) -- got "
                & hex8(shram(RPT_ERRS)),
            fails);
        it1 := ctr(shram(RPT_ITERS));
        chk(
            it1 > it0,
            "T2: the core kept making progress through the contention window "
                & "(iterations " & integer'image(it0) & " -> "
                & integer'image(it1) & ")",
            fails);
        chk(trap_seen = '0', "T2: the core did not trap under contention", fails);

        -- T3: the core makes progress under back-to-back reads
        it0 := ctr(shram(RPT_ITERS));
        i   := 0;
        n_to := 0;
        while ctr(shram(RPT_ITERS)) <= it0 and i < W_PROG loop
            ext_read(mclk, x_req, x_addr, x_done, x_rdata, POISON_IDX, d, cyc, to_flag);
            if to_flag then n_to := n_to + 1; end if;
            if d /= POISON_VAL then n_bad := n_bad + 1; end if;
            i := i + 10;
        end loop;
        it1 := ctr(shram(RPT_ITERS));
        chk(it1 > it0,
            "T3: the core completed a full check iteration WHILE being hammered "
            & "with back-to-back external reads (" & integer'image(it0) & " -> "
            & integer'image(it1) & ") -- the stall is bounded, not a livelock",
            fails);
        chk(n_to = 0, "T3: no external read timed out during the hammer", fails);
        chk(n_bad = 0, "T3: every hammer read returned the poison word", fails);

        -- The core keeps running after the reads stop
        it0 := ctr(shram(RPT_ITERS));
        boot_ok := false;
        for n in 0 to W_PROG-1 loop
            wait until rising_edge(mclk);
            if ctr(shram(RPT_ITERS)) > it0 then
                boot_ok := true;
                exit;
            end if;
        end loop;
        chk(
            boot_ok,
            "T3: the core kept running after the hammer stopped",
            fails);
        chk(
            shram(RPT_ERRS) = x"00000000",
            "T3: still no core-side mismatches after the hammer -- got " & hex8(shram(RPT_ERRS)),
            fails);

        -- T5b: done lasts one cycle and the data is valid with it
        x_req  <= '1';
        x_addr <= conv_std_logic_vector(POISON_IDX, 11);
        n_bad  := 0;
        to_flag := false;
        for n in 0 to W_XACT-1 loop
            wait until rising_edge(mclk);
            exit when x_done = '1';
            if n = W_XACT-1 then to_flag := true; end if;
        end loop;
        chk(not to_flag, "T5b: the transaction completed", fails);
        hold_val := x_rdata;
        chk(hold_val = POISON_VAL,
            "T5b: tcm_ext_rdata is VALID WITH the done pulse (value-with-pulse)",
            fails);
        wait until rising_edge(mclk);
        chk(
            x_done = '0',
            "T5b: tcm_ext_done is exactly ONE mclk wide",
            fails);

        -- T5c: the data holds after done
        x_req <= '0';
        stable := true;
        for n in 0 to 199 loop
            wait until rising_edge(mclk);
            if x_rdata /= hold_val then stable := false; end if;
            if x_done = '1' then
                stable := false;
                report "T5c: spurious tcm_ext_done with no request" severity warning;
            end if;
        end loop;
        chk(
            stable,
            "T5c: tcm_ext_rdata HELD its value for 200 mclk after done, and no "
                & "spurious done fired with the request low",
            fails);

        -- T5d: two reads in a row, at different addresses so that the data must change
        ext_read(mclk, x_req, x_addr, x_done, x_rdata, 3, d, cyc, to_flag);
        chk(
            (not to_flag) and d = plant_val(3),
            "T5d: back-to-back transaction 1 of 2 read word 3 correctly",
            fails);
        ext_read(mclk, x_req, x_addr, x_done, x_rdata, POISON_IDX, d, cyc, to_flag);
        chk(
            (not to_flag) and d = POISON_VAL,
            "T5d: back-to-back transaction 2 of 2 read word 100 correctly "
                & "(the one-shot rearmed on the single idle cycle)",
            fails);
        chk(
            trap_seen = '0',
            "T5: the core never trapped anywhere in this run",
            fails);

        -- T6: an external read during a long core stall does not reach the core's own load
        it0    := ctr(shram(RPT_ITERS));
        n_bad  := 0;
        n_to   := 0;
        for k in 0 to 17 loop
            -- Wait for the stalled fetch
            stall_arm <= '1';
            to_flag := true;
            for n in 0 to W_PROG-1 loop
                wait until rising_edge(mclk);
                if stall_win = '1' then
                    to_flag := false;
                    exit;
                end if;
            end loop;
            if to_flag then
                report "T6: the BFM never saw the stalled fetch" severity warning;
                exit;
            end if;
            stall_arm <= '0';

            -- Move the read to a different point of the stall on each pass
            for n in 0 to (k mod 6) loop
                wait until rising_edge(mclk);
            end loop;
            ext_read(
                mclk,
                x_req,
                x_addr,
                x_done,
                x_rdata,
                POISON_IDX,
                d,
                cyc,
                to_flag);
            if to_flag then
                n_to := n_to + 1;
            elsif d /= POISON_VAL then
                n_bad := n_bad + 1;
            end if;

            -- Let the core resume before the next pass
            for n in 0 to 60 loop
                wait until rising_edge(mclk);
            end loop;
        end loop;
        stall_arm <= '0';

        -- The stall must be longer than the external read
        report "tcm_port_tb: T6 stall window measured " &
            integer'image(stall_len) & " mclk (external transaction is ~7)"
            severity note;
        chk(
            stall_len > 10,
            "T6: the core's freeze really did outlast the external transaction "
                & "(stalled fetch held " & integer'image(stall_len) & " mclk) -- "
                & "the topology under test is present, not vacuous",
            fails);
        chk(
            n_to = 0,
            "T6: every external read inside a long freeze completed",
            fails);
        chk(
            n_bad = 0,
            "T6: every external read inside a long freeze returned the poison "
                & "word (the PORT side is unaffected by the freeze)",
            fails);
        chk(shram(RPT_ERRS) = x"00000000",
            "T6: the CORE's own load result survived an external read taken "
            & "while it was frozen on a LONGER shared transaction -- its "
            & "published mismatch count is 0 -- got " & hex8(shram(RPT_ERRS)),
            fails);
        it1 := ctr(shram(RPT_ITERS));
        chk(
            it1 > it0,
            "T6: the core kept making progress across the long freezes ("
                & integer'image(it0) & " -> " & integer'image(it1) & ")",
            fails);
        chk(trap_seen = '0',
            "T6: the core did not trap (a corrupted load feeds compare/branch, "
            & "and the chip-level flavour of this bug was a PC excursion)",
            fails);

        -- Verdict
        wait for 1 us;
        report "tcm_port_tb: failures = " & integer'image(fails) severity note;
        if fails = 0 then
            report "ALL CHECKS PASSED" severity note;
        else
            report "tcm_port_tb: FAILURES" severity note;
        end if;
        tb_end <= true;
        wait;
    end process;

end architecture;
