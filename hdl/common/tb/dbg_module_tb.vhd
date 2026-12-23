-- VestaRV: Debug Module unit testbench
-- Debug Module UNIT bench: it binds entity work.debug_module directly and grades abstractauto (0x18) and the dmstatus havereset lifecycle.
-- The whole source closure is debug_module.vhd, so unlike the MCU-level dbg_dmi_tb this file needs no vendor macro, no boot image and no flash model, and it runs under GHDL.
-- Two models stand in for the rest of the chip: a 128-word shared-window RAM on the master port, and a token-protocol hart that plays the trampoline's half of the FLAGS handshake.
-- The hart model does NOT execute the synthesized abstract body; it publishes the tokens the Debug Module waits on and stamps a COMMAND COUNTER into data0, which is what makes "the command ran again" observable from the DMI side.
-- PASS iff the log prints "ALL CHECKS PASSED" and contains no "CHECK FAILED".

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use IEEE.MATH_REAL.ALL;

entity dbg_module_tb is
    generic (
        SEED  : positive := 1;    -- seed of the random latencies and of section M, printed with every failure
        ITERS : natural  := 400   -- random rounds in section M
    );
end entity;

architecture sim of dbg_module_tb is

    -- === Constants ===
    -- Two harts separate "the selected hart" from "some other hart"; the third is a bystander the stress sections also drive.
    constant NH      : integer := 3;
    constant SH_AW_G : integer := 15;

    constant clk_period : time := (1 sec) / 24000000;   -- 24 MHz mclk

    /* The DUT's band, in the arbiter's word unit, recomputed here from the same byte addresses the generics carry.
       DATA0 sits at the bottom, FLAGS 32 words above it and the entry page 64 words above that, and the entry page is 64 words long.
       So the whole band is 128 words wide and the RAM model below is exactly that size, which turns a stray master address into an index fault rather than a silent aliased write. */
    constant W_DATA0  : integer := 16#10680# / 4;
    constant OFF_DATA0: integer := 0;
    constant OFF_FLAGS: integer := (16#10700# / 4) - W_DATA0;
    constant BAND_W   : integer := 128;

    -- FLAGS[h] handshake tokens; these are debug_module.vhd's own constants and the two files must agree exactly or the handshake never completes.
    constant TOK_HALTED : integer := 1;
    constant TOK_RESUME : integer := 2;
    constant TOK_GO     : integer := 4;
    constant TOK_DONE   : integer := 12;

    -- DMI register word addresses.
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

    -- abstractcs.cmderr encodings this bench expects.
    constant CMDERR_BUSY    : integer := 1;
    constant CMDERR_NOTSUP  : integer := 2;
    constant CMDERR_HALTRES : integer := 4;

    /* One legal access-register command: cmdtype 0, aarsize 2 (32 bit), transfer 1, write 0, regno 0x100A (x10).
       Nothing here depends on WHICH register it names, only that the word passes the DM's accept guards, because the hart model answers every command the same way. */
    constant CMD_READ_A0 : std_logic_vector(31 downto 0) := x"0022100A";

    -- The value the hart model stamps into data0, one higher per execution, so a debugger read tells the bench how many times the command has run.
    constant DATA_BASE : integer := 16#0A5E0000#;

    -- Budgets: bounded everywhere, because a bench that can hang promises evidence that never arrives.
    constant W_XACT : integer := 2000;   -- clk cycles per DMI phase
    constant N_BUSY : integer := 400;    -- abstractcs polls while busy

    -- === Signal declarations ===
    -- Clock, reset and check counts
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';
    signal done   : boolean := false;
    signal fails  : integer := 0;
    signal checks : integer := 0;
    signal dmi_dead : boolean := false;

    -- The DMI port under test.
    signal dmi_req_valid : std_logic := '0';
    signal dmi_req_op    : std_logic_vector(1 downto 0) := "00";
    signal dmi_req_addr  : std_logic_vector(6 downto 0) := (others => '0');
    signal dmi_req_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal dmi_req_ready : std_logic;
    signal dmi_rsp_valid : std_logic;
    signal dmi_rsp_data  : std_logic_vector(31 downto 0);
    signal dmi_rsp_op    : std_logic_vector(1 downto 0);

    -- Per-hart run control.
    signal dbg_haltreq      : std_logic_vector(NH-1 downto 0);
    signal dbg_resethaltreq : std_logic_vector(NH-1 downto 0);
    signal dbg_halted       : std_logic_vector(NH-1 downto 0) := (others => '0');
    -- Driven by the bench: this is the "isolated or held in reset" wire the DM reads hart reset out of.
    signal hart_unavail     : std_logic_vector(NH-1 downto 0) := (others => '0');

    -- The shared-bus master port.
    signal m_req   : std_logic;
    signal m_we    : std_logic_vector(3 downto 0);
    signal m_addr  : std_logic_vector(SH_AW_G-1 downto 0);
    signal m_wdata : std_logic_vector(31 downto 0);
    signal m_gnt   : std_logic := '0';
    signal m_done  : std_logic := '0';
    signal m_rdata : std_logic_vector(31 downto 0) := (others => '0');

    -- How many times the hart model has executed a dispatched command; the bench grades autoexec against this.
    signal go_count : integer := 0;

    -- ---- Stress sections: how the chip model behaves, and what it saw.
    type int_arr is array (0 to NH-1) of integer;
    signal rnd_bus   : boolean := false;                                       -- grants after 0 to 12 cycles
    signal rnd_lat   : boolean := false;                                       -- hart latencies of 1 to 60 cycles
    signal cmd_fault : std_logic_vector(NH-1 downto 0) := (others => '0');     -- commands raise an exception
    signal cmd_hang  : std_logic_vector(NH-1 downto 0) := (others => '0');     -- commands never finish
    signal res_count : int_arr := (others => 0);                               -- resumes taken per hart
    signal exc_count : integer := 0;                                           -- commands that raised an exception
    signal dm_busy   : std_logic;                                              -- abstractcs.busy as the module holds it
    signal err_swaps : integer := 0;                                           -- another cmderr replaced by "busy"

begin

    -- === Clock and error monitor ===
    dm_busy <= << signal dut.busy_r : std_logic >>;

    -- The debug spec writes "busy" only over a clear cmderr.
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
    -- The Debug Module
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
    -- THE REST OF THE CHIP, in one process because the RAM and the hart share the same storage.
    -- The bus half answers one master transaction per request with grant and done together, which is the fastest legal shape of the arbiter contract and the one that stresses the DM's own gap cycle.
    -- The hart half plays the trampoline's side of the FLAGS handshake: it publishes HALTED after entering debug mode, turns a GO into a DONE, re-enters after the DM has read that DONE, and clears itself on RESUME.
    -- Re-entry is triggered by the DM's OWN read of the DONE token rather than by a delay, so the bench cannot race the poll loop and cannot be tuned into passing.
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
        -- Set for one pass when the DM reads a hart's FLAGS word and gets DONE back; that read is what licences the re-entry.
        variable donerd : std_logic_vector(NH-1 downto 0);
        -- The token entry and execution latencies, both far shorter than the DM's poll bound and both longer than one bus transaction.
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

        -- Hart latency, fixed or random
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

            -- ---- the shared-window RAM -------------------------------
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

            -- ---- the token-protocol hart -----------------------------
            for i in 0 to NH-1 loop
                case hs(i) is
                    -- Running: a halt request is taken, and dbg_halted rises well BEFORE the token appears, which is the ordering the DM's handoff wait exists for.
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
                    -- Parked in the trampoline's poll loop, waiting for the DM to dispatch something.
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
                    /* Executing: the counter stamp into data0 is this model's whole answer, and it is what makes a re-issued command visible to a debugger that can only read registers.
                       The stamp lands BEFORE the DONE token, mirroring the real epilogue's order, so a DM that reported success early would be caught by the data0 value rather than by the counter alone. */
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
                    -- The epilogue's ebreak re-enters the trampoline, which republishes HALTED; without this the DM's next handoff wait would never be satisfied.
                    when H_REENTER =>
                        if hcnt(i) > 0 then
                            hcnt(i) := hcnt(i) - 1;
                        else
                            mem(OFF_FLAGS + i) := conv_std_logic_vector(TOK_HALTED, 32);
                            hs(i) := H_IDLE;
                        end if;
                end case;
                -- A hart in reset forgets everything; its FLAGS word keeps the last token.
                if hart_unavail(i) = '1' then
                    dbg_halted(i) <= '0';
                    hs(i) := H_RUN;
                end if;
            end loop;
        end if;
    end process;

    -- === Tests ===
    -- A bench that can hang promises evidence that never arrives, so this is the belt for anything the per-loop bounds cannot see.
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

        -- Grade one check, counting it either way.
        procedure chk(
            cond : boolean;
            msg  : string) is
        begin
            checks <= checks + 1;
            if cond then
                report "CHECK ok: " & msg severity note;
            else
                -- Severity WARNING, not error: an error stops the run at the first failure, hiding whether the rest would have failed too.
                report "CHECK FAILED: " & msg severity warning;
                fails <= fails + 1;
            end if;
            wait for 0 ns;
        end procedure;

        -- ONE DMI transaction: valid is held until ready is sampled high, then the one-shot response is collected.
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

        -- Read one DMI register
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

        -- Write one DMI register
        procedure dmi_wr(
            addr : in integer;
            d    : in std_logic_vector(31 downto 0)) is
            variable rr : std_logic_vector(1 downto 0);
            variable dd : std_logic_vector(31 downto 0);
        begin
            dmi_x(OP_WRITE, addr, d, rr, dd);
        end procedure;

        -- Field extract from a DMI word.
        -- The temporary is THIRTY-ONE bits, not 32: conv_integer rejects a 32-bit argument outright, whatever its value.
        function fld(
            v  : std_logic_vector(31 downto 0);
            hi,
            lo : integer) return integer is
            variable t : std_logic_vector(30 downto 0) := (others => '0');
        begin
            t(hi-lo downto 0) := v(hi downto lo);
            return conv_integer(t);
        end function;

        -- Build a dmcontrol write word; dmactive is always kept set, because clearing it resets the DM and must be a deliberate act.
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

        -- Spin on abstractcs.busy until the command retires, then hand back the whole word so the caller can read cmderr out of the same sample.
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

        -- Clear whatever cmderr is standing, so the next check starts from a known state.
        procedure clear_cmderr is
        begin
            dmi_wr(A_ABSTRACTCS, x"00000700");
        end procedure;

        variable d, d2 : std_logic_vector(31 downto 0);
        variable rop   : std_logic_vector(1 downto 0);
        variable g0, g1: integer;
        variable stuck : integer;
        variable f0, f_start, k, e, hh, cmd_h : integer := 0;
        variable want  : int_arr;
        variable err_may, reset_dm : boolean;

        -- ---- Stress sections K to M: properties at every delay, reported only when one fails.
        variable s1     : positive := SEED;
        variable s2     : positive := 7919;
        variable where_v: integer := 0;                      -- the section and case, for the failure report
        variable r0     : int_arr;
        variable e0     : integer;

        -- Random integer from lo to hi
        impure function rnd(
            lo,
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(floor(r * real(hi - lo + 1)));
        end function;

        -- Report a stress check only when it fails
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                chk(false, "seed " & integer'image(SEED) & " case " & integer'image(where_v) & ": " & msg);
            end if;
        end procedure;

        -- Wait n clock cycles
        procedure ticks(n : integer) is
        begin
            for i in 1 to n loop
                wait until falling_edge(clk);
            end loop;
        end procedure;

        -- Select a hart, with extra dmcontrol bits
        procedure sel(
            h    : integer;
            bits : std_logic_vector(31 downto 0) := x"00000000") is
        begin
            dmi_wr(A_DMCONTROL, dmcontrol_w(h, bits));
        end procedure;

        -- Reset the module through dmactive
        procedure toggle_dm is
        begin
            dmi_wr(A_DMCONTROL, x"00000000");
            sel(0);
        end procedure;

        -- Bounded waits; a miss is graded by the check that follows.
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

        -- Wait for a hart to reach n resumes
        procedure wait_resumes(
            h,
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

        -- Wait until the module is idle and return its cmderr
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

        -- Remember the counters before a stress case
        procedure mark is
        begin
            r0 := res_count;
            g0 := go_count;
            e0 := exc_count;
        end procedure;

        -- Whatever came before, the module must run a command on any hart.
        procedure recover is
            variable d : std_logic_vector(31 downto 0);
            variable h : integer := rnd(0, NH - 1);
            variable v : std_logic_vector(31 downto 0) := conv_std_logic_vector(rnd(0, 2**30), 32);
            variable e : integer;
        begin
            cmd_fault <= (others => '0');
            dmi_wr(A_ABSTAUTO, x"00000000");
            idle_dm(e);
            -- The sequencer may still be on a resume, which refuses a data0 access.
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

        -- G1-G3: the havereset lifecycle out of reset, graded BEFORE anything else touches dmcontrol.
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

        -- ackhavereset is dmcontrol bit 28 and it acts on the hart selected by the SAME write.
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

        -- A: the abstractauto register shape.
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

        -- E1: with abstractauto armed but NO command ever accepted, an access must not run anything.
        -- The DM has nothing to re-issue, and reporting NOT_SUPPORTED is the visible answer; silently doing nothing would look identical to a broken trigger.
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

        -- Bring hart 0 into debug mode and run one ordinary abstract command, which is the precondition for every autoexec check below.
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, x"80000000"));   -- haltreq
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

        -- The control that stops every later check passing on an accident: with abstractauto clear, reading data0 is just a read.
        /* EVERY "nothing happened" CHECK BELOW WAITS OUT abstractcs.busy FIRST.
           A re-issued command takes hundreds of clocks and the counter only moves at its end, so sampling go_count straight after the access would read "unchanged" whether the trigger fired or not, and the check would pass against RTL that fires when it must not.
           wait_busy costs nothing in the correct case: busy is already low, so it returns on its first poll. */
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "B2: with abstractauto CLEAR, data0 reads trigger nothing -- the "
            & "trigger is the register and not the access");

        -- B3-B5: autoexecdata on data0, which is the burst-read idiom a debugger uses to pull memory out through the program buffer.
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

        -- A WRITE arms it too; that is the burst-WRITE idiom, and a read-only trigger would break memory writes through the program buffer.
        g1 := go_count;
        dmi_wr(A_DATA0, x"DEADBEEF");
        wait_busy(d2);
        chk(go_count = g1 + 1,
            "B5: an autoexec data0 WRITE re-issues the command as well");

        dmi_wr(A_ABSTAUTO, x"00000000");
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "B6: clearing abstractauto disarms the trigger again");

        -- C: autoexecprogbuf, one bit per program-buffer word.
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

        -- D: what happens when the debugger touches these registers while a command is still running.
        dmi_wr(A_ABSTAUTO, x"00000001");
        g0 := go_count;
        -- The re-issue is hundreds of cycles long, so the very next transaction lands inside the busy window.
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

        -- A data0 access while busy is an error the debug specification names, and it must NOT be counted as a trigger.
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(fld(d2, 10, 8) = CMDERR_BUSY,
            "D2a: a data0 access while a command executes reports cmderr = BUSY");
        chk(go_count = g0 + 1,
            "D2b: ...and the refused access triggered NOTHING, so exactly one "
            & "command ran across the pair");

        -- E2: a standing cmderr suppresses the re-issue, because no abstract command starts while cmderr is set.
        g0 := go_count;
        dmi_rd(A_DATA0, d, rop);
        wait_busy(d2);
        chk(go_count = g0,
            "E2: with cmderr standing, an autoexec access starts nothing");
        clear_cmderr;
        dmi_wr(A_ABSTAUTO, x"00000000");

        -- F: abstractauto is DM state, so the DM's own reset must clear it.
        dmi_wr(A_ABSTAUTO, x"00030001");
        dmi_wr(A_DMCONTROL, x"00000000");        -- dmactive low: reset the DM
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

        -- G4-G8: a hart that resets while the debugger is attached.
        -- hart_unavail is "isolated or held in reset", and the power controller un-isolates before it un-resets, so the falling edge of that wire is the reset release.
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, x"10000000"));   -- start clean on hart 1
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

        -- A reset that happens while the DM is parked is exactly the one a re-attaching debugger cannot learn about any other way.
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

        /* G7: the same-cycle race between the acknowledge and a new reset.
           The DM is idle and quiet here, so a request driven at a falling edge is captured at the very next rising edge; dropping hart_unavail at that same falling edge puts the reset release and the acknowledge in ONE cycle.
           The acknowledge answers a reset the debugger has already read out of dmstatus, so a newer one arriving in the same cycle must survive it. */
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

        -- H: the proxy path still behaves, which is the regression the autoexec arming rides on.
        dmi_wr(A_DATA0, x"5EED0D2A");
        dmi_rd(A_DATA0, d, rop);
        chk(rop = RSP_OK and d = x"5EED0D2A",
            "H1a: data0 still round-trips through the proxy");
        dmi_wr(A_DATA0, x"A5A5F00D");
        dmi_rd(A_DATA0, d, rop);
        chk(d = x"A5A5F00D", "H1b: ...and a SECOND value, so H1a is no constant");

        -- I: the re-issue re-checks that the hart is STILL HALTED, which is the guard a burst left armed across a resume runs into.
        -- Done last, because it ends with hart 0 running.
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, x"40000000"));   -- resumereq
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

        -- J: a resume queued behind a running command must survive a DMI access accepted on the cycle it launches.
        -- That cycle is not visible here, so sweep the access across the end of the command.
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
            if stuck >= 0 then
                resetn <= '0';
                wait for clk_period * 5;
                resetn <= '1';
                wait for clk_period * 5;
            end if;
        end loop;

        f_start := fails;
        -- K: two operations, the second at every delay after the first.
        for kind in 1 to 9 loop
            f0 := fails;
            k  := 0;
            while k < 240 loop
                where_v := 1000 * kind + k;
                rnd_bus <= k mod 3 = 2;
                recover;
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
                    when 1 =>                              -- a resume under a command
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        ticks(k);
                        sel(1, x"40000000");
                        idle_dm(e);
                        wait_resumes(1, r0(1) + 1);
                        dmi_rd(A_DMSTATUS, d, rop);
                        ok(e = 0 and go_count = g0 + 1, "the command runs");
                        ok(fld(d, 17, 17) = 1, "resumeack");
                    when 2 =>                              -- a module reset under a command that will fail
                        cmd_fault(0) <= '1';
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        ticks(2 * k);
                        toggle_dm;
                        ticks(2500);
                        idle_dm(e);
                        ok(e = 0, "a reset module does not report the old command, cmderr " & integer'image(e));
                    when 3 =>                              -- a command under a resume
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
                    when 4 =>                              -- a module reset under a resume
                        sel(1, x"40000000");
                        ticks(k);
                        toggle_dm;
                        ticks(1500);
                        ok(res_count(1) <= r0(1) + 1, "at most one resume");
                    when 5 =>                              -- a resume and a halt under an autoexec access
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
                    when 6 =>                              -- two resumes
                        sel(0, x"40000000");
                        ticks(k);
                        sel(1, x"40000000");
                        wait_resumes(0, r0(0) + 1);
                        wait_resumes(1, r0(1) + 1);
                        ok(res_count(2) = r0(2), "the third hart stays halted");
                    when 7 =>                              -- a data access under a command that will fail
                        cmd_fault(0) <= '1';
                        g1 := err_swaps;
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        ticks(2 * k);
                        dmi_rd(A_DATA0, d, rop);
                        idle_dm(e);
                        ok((e = CMDERR_BUSY or e = 3) and go_count = g0 and exc_count = e0 + 1, "the failure is reported");
                        -- The error stands against an access the busy sequencer refuses.
                        sel(1, x"40000000");
                        dmi_rd(A_DATA0, d, rop);
                        wait_resumes(1, r0(1) + 1);
                        ok(err_swaps = g1, "busy does not replace another error");
                    when 8 =>                              -- a halt group under a command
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
                    when others =>                         -- another hart resets under a command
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

        -- L: a command that never finishes is given up, and the next access is not answered by its last poll.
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

        -- M: random operations, latencies and gaps.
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
