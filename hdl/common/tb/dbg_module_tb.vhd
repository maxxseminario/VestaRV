-- VestaRV: debug module testbench
-- Checks abstract commands, autoexec, hart reset reporting and random debugger traffic
-- Models of the shared memory and of three harts stand in for the chip and run no real code

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use IEEE.MATH_REAL.ALL;

entity dbg_module_tb is
    generic (
        -- Seed of the random parts, printed with every failure, and number of random rounds
        SEED  : positive := 1;
        ITERS : natural  := 400
    );
end entity;

architecture sim of dbg_module_tb is

    -- === Constants ===
    -- Harts, address width and clock period
    constant NH      : integer := 3;
    constant SH_AW_G : integer := 15;

    constant clk_period : time := (1 sec) / 24000000;

    -- Debug memory layout in words; the model has exactly this size, so a stray address fails
    constant W_DATA0  : integer := 16#10680# / 4;
    constant OFF_DATA0: integer := 0;
    constant OFF_FLAGS: integer := (16#10700# / 4) - W_DATA0;
    constant BAND_W   : integer := 128;

    -- Handshake tokens, which must match those in debug_module
    constant TOK_HALTED : integer := 1;
    constant TOK_RESUME : integer := 2;
    constant TOK_GO     : integer := 4;
    constant TOK_DONE   : integer := 12;

    -- DMI register addresses
    constant A_DATA0     : integer := 16#04#;
    constant A_DMCONTROL : integer := 16#10#;
    constant A_DMSTATUS  : integer := 16#11#;
    constant A_ABSTRACTCS: integer := 16#16#;
    constant A_COMMAND   : integer := 16#17#;
    constant A_ABSTAUTO  : integer := 16#18#;
    constant A_PROGBUF0  : integer := 16#20#;
    constant A_PROGBUF1  : integer := 16#21#;

    -- DMI request opcodes and response codes
    constant OP_READ  : std_logic_vector(1 downto 0) := "01";
    constant OP_WRITE : std_logic_vector(1 downto 0) := "10";
    constant RSP_OK   : std_logic_vector(1 downto 0) := "00";

    -- Values of abstractcs.cmderr
    constant CMDERR_BUSY    : integer := 1;
    constant CMDERR_NOTSUP  : integer := 2;
    constant CMDERR_HALTRES : integer := 4;

    -- A legal register read; the hart model answers every command in the same way
    constant CMD_READ_A0 : std_logic_vector(31 downto 0) := x"0022100A";

    -- Value that the hart model leaves in data0, plus the number of commands run
    constant DATA_BASE : integer := 16#0A5E0000#;

    -- Limits on every wait
    constant W_XACT : integer := 2000;
    constant N_BUSY : integer := 400;

    -- === Signal declarations ===
    -- Clock, reset and check counts
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';
    signal done   : boolean := false;
    signal fails  : integer := 0;
    signal checks : integer := 0;
    signal dmi_dead : boolean := false;

    -- DMI port
    signal dmi_req_valid : std_logic := '0';
    signal dmi_req_op    : std_logic_vector(1 downto 0) := "00";
    signal dmi_req_addr  : std_logic_vector(6 downto 0) := (others => '0');
    signal dmi_req_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal dmi_req_ready : std_logic;
    signal dmi_rsp_valid : std_logic;
    signal dmi_rsp_data  : std_logic_vector(31 downto 0);
    signal dmi_rsp_op    : std_logic_vector(1 downto 0);

    -- Halt requests and hart status
    signal dbg_haltreq      : std_logic_vector(NH-1 downto 0);
    signal dbg_resethaltreq : std_logic_vector(NH-1 downto 0);
    signal dbg_halted       : std_logic_vector(NH-1 downto 0) := (others => '0');

    -- Hart in reset or isolated, as the debug module sees it
    signal hart_unavail     : std_logic_vector(NH-1 downto 0) := (others => '0');

    -- Bus master port
    signal m_req   : std_logic;
    signal m_we    : std_logic_vector(3 downto 0);
    signal m_addr  : std_logic_vector(SH_AW_G-1 downto 0);
    signal m_wdata : std_logic_vector(31 downto 0);
    signal m_gnt   : std_logic := '0';
    signal m_done  : std_logic := '0';
    signal m_rdata : std_logic_vector(31 downto 0) := (others => '0');

    -- Commands that the hart model has run
    signal go_count : integer := 0;

    -- Stress sections: behavior of the chip model
    type int_arr is array (0 to NH-1) of integer;
    signal rnd_bus   : boolean := false;
    signal rnd_lat   : boolean := false;
    signal cmd_fault : std_logic_vector(NH-1 downto 0) := (others => '0');
    signal cmd_hang  : std_logic_vector(NH-1 downto 0) := (others => '0');

    -- Stress sections: what the chip model and the monitor saw
    signal res_count : int_arr := (others => 0);
    signal exc_count : integer := 0;
    signal dm_busy   : std_logic;
    signal err_swaps : integer := 0;

begin

    -- === Clock and error monitor ===
    -- Busy flag inside the debug module
    dm_busy <= << signal dut.busy_r : std_logic >>;

    -- Counts another error replaced by busy, which the debug specification forbids
    err_mon: process(clk)
        variable last : std_logic_vector(2 downto 0) := "000";
    begin
        if falling_edge(clk) then
            if last /= "000" and last /= "001" and << signal dut.cmderr_r : std_logic_vector(2 downto 0) >> = "001" then
                err_swaps <= err_swaps + 1;
            end if;
            last := << signal dut.cmderr_r : std_logic_vector(2 downto 0) >>;
        end if;
    end process;

    -- System clock
    clk_gen: process
    begin
        if done then wait; end if;
        clk <= '0';
        wait for clk_period / 2;
        clk <= '1';
        wait for clk_period / 2;
    end process;

    -- === Device under test ===
    -- Debug module
    dut: entity work.debug_module
        generic map (
            ENABLE_DEBUG => true,
            NHARTS       => NH,
            SH_AW        => SH_AW_G,
            DATA0_ADDR   => x"00010680",
            FLAGS_ADDR   => x"00010700",
            ENTRY_ADDR   => x"00010780"
        )
        port map (
            clk              => clk,
            resetn           => resetn,
            dmi_req_valid    => dmi_req_valid,
            dmi_req_op       => dmi_req_op,
            dmi_req_addr     => dmi_req_addr,
            dmi_req_data     => dmi_req_data,
            dmi_req_ready    => dmi_req_ready,
            dmi_rsp_valid    => dmi_rsp_valid,
            dmi_rsp_data     => dmi_rsp_data,
            dmi_rsp_op       => dmi_rsp_op,
            dbg_haltreq      => dbg_haltreq,
            dbg_resethaltreq => dbg_resethaltreq,
            dbg_halted       => dbg_halted,
            hart_unavail     => hart_unavail,
            m_req            => m_req,
            m_we             => m_we,
            m_addr           => m_addr,
            m_wdata          => m_wdata,
            m_gnt            => m_gnt,
            m_done           => m_done,
            m_rdata          => m_rdata
        );

    -- === Chip model ===
    -- Memory and harts in one process, because both use the same storage
    chip_model: process(clk, resetn)
        type mem_t is array (0 to BAND_W-1) of std_logic_vector(31 downto 0);
        type hstate_t is (
            H_RUN,
            H_ENTER,
            H_IDLE,
            H_EXEC,
            H_DONE,
            H_REENTER
        );
        type hstate_arr is array (0 to NH-1) of hstate_t;
        type hcnt_arr is array (0 to NH-1) of integer;
        variable mem    : mem_t;
        variable hs     : hstate_arr;
        variable hcnt   : hcnt_arr;
        variable served : boolean;
        variable off    : integer;
        variable n      : integer;

        -- Set for one cycle when the debug module reads a done token, which lets the hart go on
        variable donerd : std_logic_vector(NH-1 downto 0);

        -- Delays of the hart model, longer than one bus access
        constant T_ENTER : integer := 20;
        constant T_EXEC  : integer := 20;
        constant T_REENT : integer := 20;

        -- Bus wait count and random seeds
        variable wait_g  : integer := 0;
        variable s1      : positive := SEED;
        variable s2      : positive := 4711;

        -- Random integer from zero to hi
        impure function rnd(hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return integer(floor(r * real(hi + 1)));
        end function;

        -- Hart delay, fixed or random
        impure function lat(fixed : integer) return integer is
        begin
            if rnd_lat then
                return 1 + rnd(59);
            else
                return fixed;
            end if;
        end function;
    begin
        if resetn = '0' then
            mem    := (others => (others => '0'));
            served := false;
            donerd := (others => '0');
            for i in 0 to NH-1 loop
                hs(i)   := H_RUN;
                hcnt(i) := 0;
            end loop;
            m_gnt      <= '0';
            m_done     <= '0';
            m_rdata    <= (others => '0');
            dbg_halted <= (others => '0');
            go_count   <= 0;
            wait_g     := 0;
        elsif rising_edge(clk) then
            m_gnt  <= '0';
            m_done <= '0';
            donerd := (others => '0');

            -- Memory, with one answer for each request
            if m_req = '1' and not served and wait_g > 0 then
                wait_g := wait_g - 1;
            elsif m_req = '1' and not served then
                off := conv_integer(m_addr) - W_DATA0;
                assert off >= 0 and off < BAND_W
                    report "dbg_module_tb: master address outside the claimed "
                         & "debug band -- CHECK FAILED: master band"
                    severity failure;
                if m_we = "0000" then
                    m_rdata <= mem(off);
                    for i in 0 to NH-1 loop
                        if off = OFF_FLAGS + i
                           and mem(off) = conv_std_logic_vector(TOK_DONE, 32) then
                            donerd(i) := '1';
                        end if;
                    end loop;
                else
                    mem(off) := m_wdata;
                    m_rdata  <= (others => '0');
                end if;
                m_gnt  <= '1';
                m_done <= '1';
                served := true;
            elsif m_req = '0' then
                served := false;
                if rnd_bus then
                    wait_g := rnd(12);
                end if;
            end if;

            -- Harts
            for i in 0 to NH-1 loop
                case hs(i) is
                    -- Running: a halt request sets the halted flag well before the token appears
                    when H_RUN =>
                        if dbg_haltreq(i) = '1' then
                            dbg_halted(i) <= '1';
                            hcnt(i) := lat(T_ENTER);
                            hs(i)   := H_ENTER;
                        end if;
                    when H_ENTER =>
                        if hcnt(i) > 0 then
                            hcnt(i) := hcnt(i) - 1;
                        else
                            mem(OFF_FLAGS + i) := conv_std_logic_vector(TOK_HALTED, 32);
                            hs(i) := H_IDLE;
                        end if;

                    -- Halted: wait for a command or a resume
                    when H_IDLE =>
                        if mem(OFF_FLAGS + i) = conv_std_logic_vector(TOK_GO, 32) then
                            hcnt(i) := lat(T_EXEC);
                            hs(i)   := H_EXEC;
                        elsif mem(OFF_FLAGS + i) = conv_std_logic_vector(TOK_RESUME, 32) then
                            mem(OFF_FLAGS + i) := (others => '0');
                            dbg_halted(i) <= '0';
                            res_count(i)  <= res_count(i) + 1;
                            hs(i) := H_RUN;
                        end if;

                    -- Executing: write data0 first and the done token last
                    when H_EXEC =>
                        if hcnt(i) > 0 then
                            hcnt(i) := hcnt(i) - 1;
                        elsif cmd_hang(i) = '1' then
                            null;
                        elsif cmd_fault(i) = '1' then
                            exc_count <= exc_count + 1;
                            hcnt(i) := lat(T_REENT);
                            hs(i)   := H_REENTER;
                        else
                            n := go_count + 1;
                            go_count <= n;
                            mem(OFF_DATA0) := conv_std_logic_vector(DATA_BASE + n, 32);
                            mem(OFF_FLAGS + i) := conv_std_logic_vector(TOK_DONE, 32);
                            hs(i) := H_DONE;
                        end if;
                    when H_DONE =>
                        if donerd(i) = '1' then
                            hcnt(i) := lat(T_REENT);
                            hs(i)   := H_REENTER;
                        end if;

                    -- After a command the hart enters the halted loop again
                    when H_REENTER =>
                        if hcnt(i) > 0 then
                            hcnt(i) := hcnt(i) - 1;
                        else
                            mem(OFF_FLAGS + i) := conv_std_logic_vector(TOK_HALTED, 32);
                            hs(i) := H_IDLE;
                        end if;
                end case;

                -- A hart in reset forgets its state but its token stays
                if hart_unavail(i) = '1' then
                    dbg_halted(i) <= '0';
                    hs(i) := H_RUN;
                end if;
            end loop;
        end if;
    end process;

    -- === Tests ===
    -- Ends a run that hangs
    watchdog: process
    begin
        wait for 2 sec;
        if not done then
            report "dbg_module_tb: WATCHDOG. CHECK FAILED: watchdog"
                severity note;
            report "dbg_module_tb: WATCHDOG" severity failure;
        end if;
        wait;
    end process;

    -- Runs the directed checks, then the stress sections
    stim: process

        -- Counts and reports one check
        procedure chk(
            cond : boolean;
            msg  : string) is
        begin
            checks <= checks + 1;
            if cond then
                report "CHECK ok: " & msg severity note;
            else
                -- A warning lets the run continue to the later checks
                report "CHECK FAILED: " & msg severity warning;
                fails <= fails + 1;
            end if;
            wait for 0 ns;
        end procedure;

        -- One DMI access: hold the request until ready, then take the response
        procedure dmi_x(
            op    : in  std_logic_vector(1 downto 0);
            addr  : in  integer;
            wdata : in  std_logic_vector(31 downto 0);
            rop   : out std_logic_vector(1 downto 0);
            rdata : out std_logic_vector(31 downto 0)) is
            variable accepted : boolean := false;
            variable got      : boolean := false;
        begin
            if dmi_dead then
                rop := "11";
                rdata := (others => '0');
                return;
            end if;
            wait until falling_edge(clk);
            dmi_req_addr  <= conv_std_logic_vector(addr, 7);
            dmi_req_data  <= wdata;
            dmi_req_op    <= op;
            dmi_req_valid <= '1';
            for i in 0 to W_XACT loop
                wait until falling_edge(clk);
                if dmi_req_ready = '1' then
                    accepted := true;
                    exit;
                end if;
            end loop;
            dmi_req_valid <= '0';
            dmi_req_op    <= "00";
            rop := "11";
            rdata := (others => '0');
            if not accepted then
                report "DMI: no req_ready inside budget -- port latched DEAD"
                    severity warning;
                dmi_dead <= true;
                return;
            end if;
            for i in 0 to W_XACT loop
                wait until falling_edge(clk);
                if dmi_rsp_valid = '1' then
                    rop := dmi_rsp_op;
                    rdata := dmi_rsp_data;
                    got := true;
                    exit;
                end if;
            end loop;
            if not got then
                report "DMI: no rsp_valid inside budget" severity warning;
            end if;
        end procedure;

        -- Reads one DMI register
        procedure dmi_rd(
            addr : in  integer;
            d    : out std_logic_vector(31 downto 0);
            rop  : out std_logic_vector(1 downto 0)) is
            variable rr : std_logic_vector(1 downto 0);
            variable dd : std_logic_vector(31 downto 0);
        begin
            dmi_x(OP_READ, addr, (others => '0'), rr, dd);
            d := dd;
            rop := rr;
        end procedure;

        -- Writes one DMI register
        procedure dmi_wr(
            addr : in integer;
            d    : in std_logic_vector(31 downto 0)) is
            variable rr : std_logic_vector(1 downto 0);
            variable dd : std_logic_vector(31 downto 0);
        begin
            dmi_x(OP_WRITE, addr, d, rr, dd);
        end procedure;

        -- Field of a word, in 31 bits because conv_integer rejects 32
        function fld(
            v  : std_logic_vector(31 downto 0);
            hi : integer;
            lo : integer) return integer is
            variable t : std_logic_vector(30 downto 0) := (others => '0');
        begin
            t(hi-lo downto 0) := v(hi downto lo);
            return conv_integer(t);
        end function;

        -- Builds a dmcontrol word with dmactive set, since clearing it resets the module
        function dmcontrol_w(
            hartsel : integer;
            extra   : std_logic_vector(31 downto 0))
                return std_logic_vector is
            variable v : std_logic_vector(31 downto 0);
        begin
            v := extra;
            v(25 downto 16) := conv_std_logic_vector(hartsel, 10);
            v(0) := '1';
            return v;
        end function;

        -- Waits for the command to end and returns abstractcs
        procedure wait_busy(d : out std_logic_vector(31 downto 0)) is
            variable dd : std_logic_vector(31 downto 0);
            variable rr : std_logic_vector(1 downto 0);
        begin
            for i in 0 to N_BUSY loop
                dmi_rd(A_ABSTRACTCS, dd, rr);
                exit when fld(dd, 12, 12) = 0;
            end loop;
            d := dd;
        end procedure;

        -- Clears cmderr
        procedure clear_cmderr is
        begin
            dmi_wr(A_ABSTRACTCS, x"00000700");
        end procedure;

        variable d        : std_logic_vector(31 downto 0);
        variable d2       : std_logic_vector(31 downto 0);
        variable rop      : std_logic_vector(1 downto 0);
        variable g0       : integer;
        variable g1       : integer;
        variable stuck    : integer;
        variable f0       : integer := 0;
        variable f_start  : integer := 0;
        variable k        : integer := 0;
        variable e        : integer := 0;
        variable hh       : integer := 0;
        variable cmd_h    : integer := 0;
        variable want     : int_arr;
        variable err_may  : boolean;
        variable reset_dm : boolean;

        -- Random seeds, case number and counters for the stress sections
        variable s1     : positive := SEED;
        variable s2     : positive := 7919;
        variable where_v: integer := 0;
        variable r0     : int_arr;
        variable e0     : integer;

        -- Random integer from lo to hi
        impure function rnd(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(floor(r * real(hi - lo + 1)));
        end function;

        -- Reports a stress check only when it fails
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                chk(false, "seed " & integer'image(SEED) & " case " & integer'image(where_v) & ": " & msg);
            end if;
        end procedure;

        -- Waits some clock cycles
        procedure ticks(n : integer) is
        begin
            for i in 1 to n loop
                wait until falling_edge(clk);
            end loop;
        end procedure;

        -- Selects a hart, with extra dmcontrol bits
        procedure sel(
            h    : integer;
            bits : std_logic_vector(31 downto 0) := x"00000000") is
        begin
            dmi_wr(A_DMCONTROL, dmcontrol_w(h, bits));
        end procedure;

        -- Resets the module through dmactive
        procedure toggle_dm is
        begin
            dmi_wr(A_DMCONTROL, x"00000000");
            sel(0);
        end procedure;

        -- Halts a hart, with a limit on the wait
        procedure halt(h : integer) is
        begin
            sel(h, x"80000000");
            for i in 0 to 4000 loop
                exit when dbg_halted(h) = '1';
                ticks(1);
            end loop;
            sel(h);
            ok(dbg_halted(h) = '1', "hart " & integer'image(h) & " halts");
        end procedure;

        -- Waits for a hart to reach a number of resumes
        procedure wait_resumes(
            h : integer;
            n : integer) is
        begin
            for i in 0 to 6000 loop
                exit when res_count(h) = n;
                ticks(1);
            end loop;
            ticks(4);
            ok(
                res_count(h) = n,
                "hart " & integer'image(h) & " resumes " & integer'image(n - r0(h)) & " time(s), took "
                    & integer'image(res_count(h) - r0(h)));
        end procedure;

        -- Waits until the module is idle and returns cmderr
        procedure idle_dm(e : out integer) is
            variable d : std_logic_vector(31 downto 0);
        begin
            for i in 0 to 4000 loop
                dmi_rd(A_ABSTRACTCS, d, rop);
                exit when fld(d, 12, 12) = 0;
            end loop;
            ok(fld(d, 12, 12) = 0, "busy ends");
            e := fld(d, 10, 8);
        end procedure;

        -- Remembers the counters before a stress case
        procedure mark is
        begin
            r0 := res_count;
            g0 := go_count;
            e0 := exc_count;
        end procedure;

        -- Checks that the module still runs a command on any hart
        procedure recover is
            variable d : std_logic_vector(31 downto 0);
            variable h : integer := rnd(0, NH - 1);
            variable v : std_logic_vector(31 downto 0) := conv_std_logic_vector(rnd(0, 2**30), 32);
            variable e : integer;
        begin
            cmd_fault <= (others => '0');
            dmi_wr(A_ABSTAUTO, x"00000000");
            idle_dm(e);

            -- A resume may still be running, which refuses the access
            for i in 0 to 400 loop
                clear_cmderr;
                dmi_wr(A_DATA0, v);
                dmi_rd(A_ABSTRACTCS, d, rop);
                exit when fld(d, 10, 8) = 0;
            end loop;
            dmi_rd(A_DATA0, d, rop);
            ok(d = v, "data0 holds a value");
            dmi_wr(A_ABSTAUTO, x"00000000");
            halt(h);
            g0 := go_count;
            dmi_wr(A_COMMAND, CMD_READ_A0);
            idle_dm(e);
            dmi_rd(A_DATA0, d, rop);
            ok(e = 0 and go_count = g0 + 1 and d = conv_std_logic_vector(DATA_BASE + g0 + 1, 32),
               "a command runs, cmderr " & integer'image(e) & " runs " & integer'image(go_count - g0));

            -- After a failure, reset so that the next case starts clean
            if fails > f0 then
                f0 := fails;
                resetn <= '0';
                ticks(5);
                resetn <= '1';
                ticks(5);
                sel(0);
            end if;
        end procedure;

    begin
        -- Reset
        hart_unavail <= (others => '0');
        resetn <= '0';
        wait for clk_period * 10;
        resetn <= '1';
        wait for clk_period * 10;

        -- G1 to G3: havereset after reset, checked before anything else
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(rop = RSP_OK, "G1a: dmstatus read returns op = success");
        chk(fld(d, 19, 19) = 1 and fld(d, 18, 18) = 1,
            "G1b: hart 0 reports havereset out of reset, on BOTH the all "
            & "and any bit -- the harts really did just reset");
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 1 and fld(d, 18, 18) = 1,
            "G1c: ...and so does hart 1");

        -- Acknowledge acts on the hart selected in the same write
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, x"10000000"));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 0 and fld(d, 18, 18) = 0,
            "G2: ackhavereset clears the selected hart's havereset");
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 1 and fld(d, 18, 18) = 1,
            "G3: ...and ONLY that hart's -- hart 0 is untouched by an ack "
            & "aimed at hart 1");
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, x"10000000"));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 0, "G3b: hart 0 acks too, so the board is clean");

        -- A: abstractauto register
        dmi_rd(A_ABSTAUTO, d, rop);
        chk(rop = RSP_OK and d = x"00000000",
            "A1: abstractauto reads zero out of reset");
        dmi_wr(A_ABSTAUTO, x"FFFFFFFF");
        dmi_rd(A_ABSTAUTO, d, rop);
        chk(d = x"00030001",
            "A2: abstractauto is WARL to the implemented words only -- "
            & "autoexecdata bit 0 (datacount 1) and autoexecprogbuf bits "
            & "17:16 (progbufsize 2), everything else hardwired zero");
        dmi_wr(A_ABSTAUTO, x"00020000");
        dmi_rd(A_ABSTAUTO, d, rop);
        chk(d = x"00020000",
            "A3: the two progbuf bits are INDEPENDENT -- writing only bit 17 "
            & "reads back only bit 17, so A2 is not a stuck all-ones");
        dmi_wr(A_ABSTAUTO, x"00000000");
        dmi_rd(A_ABSTAUTO, d, rop);
        chk(d = x"00000000", "A4: abstractauto clears again");

        -- E1: autoexec without an earlier command runs nothing and reports an error
        dmi_wr(A_ABSTAUTO, x"00000001");
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d);
        chk(go_count = g0,
            "E1a: an autoexec access with no accepted command runs nothing");
        chk(fld(d, 10, 8) = CMDERR_NOTSUP,
            "E1b: ...and says so with cmderr = NOT_SUPPORTED");
        clear_cmderr;
        dmi_wr(A_ABSTAUTO, x"00000000");

        -- B: halt hart 0 and run one command
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, x"80000000"));
        for i in 0 to N_BUSY loop
            dmi_rd(A_DMSTATUS, d, rop);
            exit when fld(d, 9, 9) = 1;
        end loop;
        chk(fld(d, 9, 9) = 1 and fld(d, 8, 8) = 1,
            "B0: hart 0 halts on haltreq -- the precondition for the "
            & "abstract commands below");
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));

        g0 := go_count;
        dmi_wr(A_COMMAND, CMD_READ_A0);
        wait_busy(d);
        chk(fld(d, 10, 8) = 0, "B1a: an ordinary abstract command reports cmderr = 0");
        chk(go_count = g0 + 1, "B1b: ...and the hart executed it exactly once");
        dmi_rd(A_DATA0, d, rop);
        chk(d = conv_std_logic_vector(DATA_BASE + go_count, 32),
            "B1c: ...and data0 carries what that execution left");

        -- Without autoexec, a data0 access runs nothing
        -- Wait for busy to fall before each count, as a wrong command would still be running
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "B2: with abstractauto CLEAR, data0 reads trigger nothing -- the "
            & "trigger is the register and not the access");

        -- B3 to B4: a data0 read runs the command again and returns the previous result
        dmi_wr(A_ABSTAUTO, x"00000001");
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        chk(d = conv_std_logic_vector(DATA_BASE + g0, 32),
            "B3a: an autoexec data0 read returns the value the PREVIOUS "
            & "execution left, not the one the re-issue is about to write");
        wait_busy(d2);
        chk(fld(d2, 10, 8) = 0, "B3b: ...the re-issued command reports cmderr = 0");
        chk(go_count = g0 + 1,
            "B3c: ...and it really ran again -- exactly once more");
        dmi_rd(A_DATA0, d, rop);
        chk(d = conv_std_logic_vector(DATA_BASE + g0 + 1, 32),
            "B4a: the next autoexec read hands back what the re-issue wrote");
        wait_busy(d2);
        chk(go_count = g0 + 2, "B4b: ...and triggers the one after it");

        -- B5: a data0 write runs it too
        g1 := go_count;
        dmi_wr(A_DATA0, x"DEADBEEF");
        wait_busy(d2);
        chk(go_count = g1 + 1,
            "B5: an autoexec data0 WRITE re-issues the command as well");

        -- B6: autoexec off again
        dmi_wr(A_ABSTAUTO, x"00000000");
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "B6: clearing abstractauto disarms the trigger again");

        -- C: autoexec on each program buffer word
        dmi_wr(A_ABSTAUTO, x"00010000");
        g0 := go_count;
        dmi_rd(A_PROGBUF0, d, rop);
        wait_busy(d2);
        chk(go_count = g0 + 1, "C1: a progbuf0 read with bit 16 set re-issues");
        g0 := go_count;
        dmi_wr(A_PROGBUF0, x"00000013");
        wait_busy(d2);
        chk(go_count = g0 + 1, "C2: a progbuf0 WRITE does too");
        g0 := go_count;
        dmi_rd(A_PROGBUF1, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "C3: ...and progbuf1 does NOT, because its own bit is clear -- "
            & "the two words are armed separately");
        dmi_wr(A_ABSTAUTO, x"00020000");
        g0 := go_count;
        dmi_rd(A_PROGBUF1, d, rop);
        wait_busy(d2);
        chk(go_count = g0 + 1, "C4: bit 17 arms progbuf1, and only bit 17 does");
        dmi_wr(A_ABSTAUTO, x"00000000");

        -- D: accesses while a command runs are refused with a busy error
        dmi_wr(A_ABSTAUTO, x"00000001");
        g0 := go_count;

        -- This access lands while the command runs
        dmi_rd(A_DATA0, d, rop);
        dmi_wr(A_ABSTAUTO, x"00030001");
        dmi_rd(A_ABSTRACTCS, d, rop);
        chk(fld(d, 10, 8) = CMDERR_BUSY,
            "D1a: writing abstractauto while a command executes reports "
            & "cmderr = BUSY");
        wait_busy(d2);
        clear_cmderr;
        dmi_rd(A_ABSTAUTO, d, rop);
        chk(d = x"00000001",
            "D1b: ...and the write did NOT land -- the arming is unchanged");
        chk(go_count = g0 + 1,
            "D1c: ...and the refused write did not itself run a command");

        -- A refused data0 access does not run the command
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(fld(d2, 10, 8) = CMDERR_BUSY,
            "D2a: a data0 access while a command executes reports cmderr = BUSY");
        chk(go_count = g0 + 1,
            "D2b: ...and the refused access triggered NOTHING, so exactly one "
            & "command ran across the pair");

        -- E2: no autoexec while an error is set
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "E2: with cmderr standing, an autoexec access starts nothing");
        clear_cmderr;
        dmi_wr(A_ABSTAUTO, x"00000000");

        -- F: a reset of the module clears abstractauto but reports no hart reset
        dmi_wr(A_ABSTAUTO, x"00030001");
        dmi_wr(A_DMCONTROL, x"00000000");
        wait for clk_period * 20;
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
        dmi_rd(A_ABSTAUTO, d, rop);
        chk(d = x"00000000",
            "F1: cycling dmactive clears abstractauto -- a stale autoexec bit "
            & "surviving a DM reset would fire a stale command");
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 0 and fld(d, 18, 18) = 0,
            "F2: ...and does NOT manufacture a havereset for a hart that "
            & "never reset, because this DM observes hart reset directly");

        -- G4 to G5: a hart reset during the session is reported until acknowledged
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, x"10000000"));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 0, "G4a: hart 1 starts this leg with havereset clear");

        hart_unavail(1) <= '1';
        wait for clk_period * 20;
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 13, 13) = 1 and fld(d, 12, 12) = 1,
            "G4b: a hart held in reset reads unavailable");
        hart_unavail(1) <= '0';
        wait for clk_period * 20;
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 1 and fld(d, 18, 18) = 1,
            "G5a: a hart that LEAVES RESET mid-session reports havereset -- "
            & "the DM learns of the reset without a per-hart reset input");
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 1,
            "G5b: ...and it is a LEVEL that stands until acknowledged, not a "
            & "one-shot a polling debugger can miss");
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 0,
            "G5c: ...and it is hart 1's alone -- hart 0 reports nothing");
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, x"10000000"));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 0, "G5d: ...and the acknowledge clears it");

        -- G6: a hart reset while the module is inactive is still reported
        dmi_wr(A_DMCONTROL, x"00000000");
        wait for clk_period * 20;
        hart_unavail(1) <= '1';
        wait for clk_period * 20;
        hart_unavail(1) <= '0';
        wait for clk_period * 20;
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 1 and fld(d, 18, 18) = 1,
            "G6: a reset taken while dmactive was LOW is still reported once "
            & "the debugger re-arms the DM");

        -- G7: a hart reset in the same cycle as an acknowledge is not lost
        wait for clk_period * 40;
        wait until falling_edge(clk);
        hart_unavail(1)  <= '1';
        wait for clk_period * 20;
        wait until falling_edge(clk);
        dmi_req_addr  <= conv_std_logic_vector(A_DMCONTROL, 7);
        dmi_req_data  <= dmcontrol_w(1, x"10000000");
        dmi_req_op    <= OP_WRITE;
        dmi_req_valid <= '1';
        hart_unavail(1) <= '0';
        wait until falling_edge(clk);
        chk(dmi_req_ready = '1',
            "G7a: the acknowledge was captured in the very cycle the hart "
            & "left reset -- the precondition that makes G7b a race and not "
            & "an ordering");
        dmi_req_valid <= '0';
        dmi_req_op    <= "00";
        wait for clk_period * 40;
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 1 and fld(d, 18, 18) = 1,
            "G7b: the reset WINS that race -- an acknowledge landing in the "
            & "same cycle must not swallow a reset the debugger has not seen");
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, x"10000000"));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 19, 19) = 0, "G7c: ...and a LATER acknowledge does clear it");

        -- H: data0 still holds what is written
        dmi_wr(A_DATA0, x"5EED0D2A");
        dmi_rd(A_DATA0, d, rop);
        chk(rop = RSP_OK and d = x"5EED0D2A",
            "H1a: data0 still round-trips through the proxy");
        dmi_wr(A_DATA0, x"A5A5F00D");
        dmi_rd(A_DATA0, d, rop);
        chk(d = x"A5A5F00D", "H1b: ...and a SECOND value, so H1a is no constant");

        -- I: autoexec on a running hart is refused, checked last because hart 0 then runs
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, x"40000000"));
        for i in 0 to N_BUSY loop
            dmi_rd(A_DMSTATUS, d, rop);
            exit when fld(d, 11, 11) = 1;
        end loop;
        chk(fld(d, 11, 11) = 1 and fld(d, 17, 17) = 1,
            "I1: hart 0 resumes and sets resumeack -- the precondition for I2");
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
        wait for clk_period * 40;
        dmi_wr(A_ABSTAUTO, x"00000001");
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "I2a: an autoexec access aimed at a hart that has since RESUMED "
            & "runs nothing");
        chk(fld(d2, 10, 8) = CMDERR_HALTRES,
            "I2b: ...and reports cmderr = HALT_RESUME, the same answer a "
            & "`command` write would have got");
        clear_cmderr;
        dmi_wr(A_ABSTAUTO, x"00000000");

        -- J: a queued resume survives an access at any delay around the end of a command
        for kind in 0 to 2 loop
            stuck := -1;
            for delay in 0 to 60 loop
                for h in 0 to 1 loop
                    dmi_wr(A_DMCONTROL, dmcontrol_w(h, x"80000000"));
                    for i in 0 to N_BUSY loop
                        exit when dbg_halted(h) = '1';
                        wait until falling_edge(clk);
                    end loop;
                end loop;
                dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
                g0 := go_count;
                dmi_wr(A_COMMAND, CMD_READ_A0);
                dmi_wr(A_DMCONTROL, dmcontrol_w(1, x"40000000"));
                dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
                for i in 0 to W_XACT loop
                    exit when go_count /= g0;
                    wait until falling_edge(clk);
                end loop;
                wait for clk_period * delay;
                case kind is
                    when 0      => dmi_rd(A_DATA0, d, rop);
                    when 1      => dmi_wr(A_PROGBUF0, x"00000013");
                    when others => dmi_wr(A_COMMAND, CMD_READ_A0);
                end case;
                for i in 0 to W_XACT loop
                    exit when dbg_halted(1) = '0';
                    wait until falling_edge(clk);
                end loop;
                if dbg_halted(1) = '1' then
                    stuck := delay;
                    exit;
                end if;
                wait_busy(d2);
                clear_cmderr;
            end loop;
            chk(
                stuck < 0,
                "J" & integer'image(kind + 1) & ": a queued resume survives a colliding access"
                    & " (stuck at delay " & integer'image(stuck) & ")");

            -- Reset after a lost resume
            if stuck >= 0 then
                resetn <= '0';
                wait for clk_period * 5;
                resetn <= '1';
                wait for clk_period * 5;
            end if;
        end loop;

        f_start := fails;

        -- K: pairs of operations, with the second at every delay after the first
        for kind in 1 to 9 loop
            f0 := fails;
            k  := 0;
            while k < 240 loop
                where_v := 1000 * kind + k;
                rnd_bus <= k mod 3 = 2;
                recover;

                -- Bring the harts to the state that the case needs
                for h in 0 to NH - 1 loop
                    if (kind /= 8 and kind /= 9) or h = 0 then
                        halt(h);
                    elsif dbg_halted(h) = '1' then
                        mark;
                        sel(h, x"40000000");
                        wait_resumes(h, r0(h) + 1);
                    end if;
                end loop;
                sel(0);
                mark;
                case kind is
                    -- A resume during a command
                    when 1 =>
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        ticks(k);
                        sel(1, x"40000000");
                        idle_dm(e);
                        wait_resumes(1, r0(1) + 1);
                        dmi_rd(A_DMSTATUS, d, rop);
                        ok(e = 0 and go_count = g0 + 1, "the command runs");
                        ok(fld(d, 17, 17) = 1, "resumeack");

                    -- A module reset during a command that will fail
                    when 2 =>
                        cmd_fault(0) <= '1';
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        ticks(2 * k);
                        toggle_dm;
                        ticks(2500);
                        idle_dm(e);
                        ok(e = 0, "a reset module does not report the old command, cmderr " & integer'image(e));

                    -- A command during a resume
                    when 3 =>
                        sel(1, x"40000000");
                        sel(0);
                        ticks(k);
                        for i in 0 to 200 loop
                            dmi_wr(A_COMMAND, CMD_READ_A0);
                            idle_dm(e);
                            exit when e /= CMDERR_BUSY;
                            clear_cmderr;
                        end loop;
                        wait_resumes(1, r0(1) + 1);
                        ok(e = 0 and go_count = g0 + 1, "the command runs once");

                    -- A module reset during a resume
                    when 4 =>
                        sel(1, x"40000000");
                        ticks(k);
                        toggle_dm;
                        ticks(1500);
                        ok(res_count(1) <= r0(1) + 1, "at most one resume");

                    -- A resume during an autoexec access
                    when 5 =>
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        idle_dm(e);
                        dmi_wr(A_ABSTAUTO, x"00000001");
                        dmi_rd(A_DATA0, d, rop);
                        ticks(k);
                        sel(1, x"40000000");
                        ok(d = conv_std_logic_vector(DATA_BASE + g0 + 1, 32), "the access returns the first result");
                        idle_dm(e);
                        wait_resumes(1, r0(1) + 1);
                        ok(e = 0 and go_count = g0 + 2, "the command runs twice");

                    -- Two resumes
                    when 6 =>
                        sel(0, x"40000000");
                        ticks(k);
                        sel(1, x"40000000");
                        wait_resumes(0, r0(0) + 1);
                        wait_resumes(1, r0(1) + 1);
                        ok(res_count(2) = r0(2), "the third hart stays halted");

                    -- A data0 access during a command that will fail
                    when 7 =>
                        cmd_fault(0) <= '1';
                        g1 := err_swaps;
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        ticks(2 * k);
                        dmi_rd(A_DATA0, d, rop);
                        idle_dm(e);
                        ok((e = CMDERR_BUSY or e = 3) and go_count = g0 and exc_count = e0 + 1, "the failure is reported");

                        -- The error stays when a later access is refused as busy
                        sel(1, x"40000000");
                        dmi_rd(A_DATA0, d, rop);
                        wait_resumes(1, r0(1) + 1);
                        ok(err_swaps = g1, "busy does not replace another error");

                    -- A halt group during a command
                    when 8 =>
                        for h in 1 to 2 loop
                            sel(h);
                            dmi_wr(16#32#, x"00000006");
                        end loop;
                        sel(0);
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        ticks(k);
                        halt(1);
                        idle_dm(e);
                        for i in 0 to 200 loop
                            exit when dbg_halted(2) = '1';
                            ticks(1);
                        end loop;
                        ok(e = 0 and go_count = g0 + 1, "the command runs");
                        ok(dbg_halted(2) = '1', "the group halts together");
                        mark;
                        sel(2, x"40000000");
                        wait_resumes(2, r0(2) + 1);
                        ticks(60);
                        ok(dbg_halted(2) = '0', "a resumed member keeps running");
                        for h in 1 to 2 loop
                            sel(h);
                            dmi_wr(16#32#, x"00000002");
                        end loop;

                    -- Another hart resets during a command
                    when others =>
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        sel(1, x"10000000");
                        ticks(k);
                        hart_unavail(1) <= '1';
                        ticks(rnd(1, 20));
                        hart_unavail(1) <= '0';
                        ticks(2);
                        dmi_rd(A_DMSTATUS, d, rop);
                        idle_dm(e);
                        ok(fld(d, 19, 19) = 1, "havereset");
                        ok(e = 0 and go_count = g0 + 1, "the command runs");
                end case;
                k := k + rnd(1, 3);
                exit when fails > 40;
            end loop;
            where_v := 1000 * kind;
            recover;
            chk(fails = f_start, "K" & integer'image(kind) & ": no collision breaks the pair");
            f_start := fails;
        end loop;

        -- L: a command that never ends is given up, and the next access gets its own answer
        rnd_bus <= true;
        for i in 0 to 11 loop
            where_v := 10000 + i;
            recover;
            halt(0);
            dmi_wr(A_DATA0, x"0BADCAFE");
            cmd_hang(0) <= '1';
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait until dm_busy = '0' for 80000 * clk_period;
            ok(dm_busy = '0', "a hung command is given up");
            ticks(i);
            dmi_rd(A_DATA0, d, rop);
            dmi_rd(A_ABSTRACTCS, d2, rop);
            ok(fld(d2, 10, 8) = 7, "and reported");
            ok(d = x"0BADCAFE", "data0 after it");
            cmd_hang(0) <= '0';
            resetn <= '0';
            ticks(5);
            resetn <= '1';
            ticks(5);
            sel(0);
        end loop;
        chk(fails = f_start, "L: a hung command leaves nothing behind");
        f_start := fails;

        -- M: random operations, delays and gaps
        for it in 1 to ITERS loop
            where_v := 20000 + it;
            recover;
            rnd_bus <= rnd(0, 1) = 1;
            rnd_lat <= rnd(0, 1) = 1;
            for h in 0 to NH - 1 loop
                if rnd(0, 3) /= 0 then
                    halt(h);
                end if;
            end loop;
            mark;
            want    := (others => 0);
            cmd_h   := -1;
            err_may := false;
            reset_dm:= false;
            for n in 1 to rnd(2, 8) loop
                if rnd(0, 1) = 0 then
                    ticks(rnd(0, 10));
                else
                    ticks(rnd(0, 200));
                end if;
                hh := rnd(0, NH - 1);

                -- One random operation, with a note of what it may change
                case rnd(0, 12) is
                    when 0 | 1 | 2 =>
                        if dbg_halted(hh) = '1' and want(hh) = 0 then
                            want(hh) := 1;
                            sel(hh, x"40000000");
                        end if;
                    when 3 | 4 | 5 =>
                        if dbg_halted(hh) = '1' and want(hh) = 0 and cmd_h < 0 and not reset_dm then
                            cmd_fault(hh) <= '0';
                            if rnd(0, 4) = 0 then
                                cmd_fault(hh) <= '1';
                            end if;
                            sel(hh);
                            clear_cmderr;
                            dmi_wr(A_COMMAND, CMD_READ_A0);
                            dmi_rd(A_ABSTRACTCS, d, rop);
                            if fld(d, 10, 8) = CMDERR_BUSY then
                                clear_cmderr;
                            else
                                ok(fld(d, 12, 12) = 1 and fld(d, 10, 8) = 0, "a command is accepted or refused as busy");
                                cmd_h   := hh;
                                err_may := false;
                            end if;
                        end if;
                    when 6 | 7 =>
                        dmi_rd(A_DATA0, d, rop);
                        err_may := true;
                    when 8 =>
                        dmi_wr(A_PROGBUF0, x"00000013");
                        err_may := true;
                    when 9 =>
                        if dbg_halted(hh) = '0' then
                            halt(hh);
                        end if;
                    when 10 =>
                        if hh /= cmd_h and want(hh) = 0 then
                            hart_unavail(hh) <= '1';
                            ticks(rnd(1, 10));
                            hart_unavail(hh) <= '0';
                        end if;
                    when 11 =>
                        dmi_rd(A_DMSTATUS, d, rop);
                    when others =>
                        if rnd(0, 3) = 0 then
                            toggle_dm;
                            reset_dm := true;
                        end if;
                end case;
            end loop;

            -- Compare the counters with what was asked for
            idle_dm(e);
            if reset_dm then
                ticks(3000);
                for h in 0 to NH - 1 loop
                    ok(res_count(h) <= r0(h) + want(h), "no extra resume");
                end loop;
            else
                for h in 0 to NH - 1 loop
                    wait_resumes(h, r0(h) + want(h));
                end loop;
                if cmd_h < 0 then
                    ok(go_count = g0 and exc_count = e0, "no command, no run");
                elsif cmd_fault(cmd_h) = '1' then
                    ok(go_count = g0 and exc_count = e0 + 1 and (e = 3 or (err_may and e = CMDERR_BUSY)), "a failed command is reported");
                else
                    ok(go_count = g0 + 1 and exc_count = e0 and (e = 0 or (err_may and e = CMDERR_BUSY)), "an accepted command runs once");
                end if;
            end if;
            exit when fails > 40;
        end loop;
        where_v := 20000;
        recover;
        chk(fails = f_start, "M: random operations");
        report "dbg_module_tb: stress seed " & integer'image(SEED) severity note;

        wait for clk_period * 20;

        -- Final result
        report "dbg_module_tb: " & integer'image(checks) & " checks, "
             & integer'image(fails) & " failed" severity note;
        if fails = 0 and checks > 0 and not dmi_dead then
            report "ALL CHECKS PASSED" severity note;
        else
            report "CHECK FAILED: run summary" severity warning;
        end if;
        done <= true;
        wait;
    end process;

end architecture;
