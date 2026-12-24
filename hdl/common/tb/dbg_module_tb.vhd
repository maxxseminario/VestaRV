-- VestaRV: debug module testbench
-- Checks abstract commands, autoexec, hart reset reporting and random debugger traffic
-- Models of the shared memory and of three harts stand in for the chip and run no real code

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.dbg_bfm_pkg.all;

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
    constant TOK_HALTED : std_logic_vector(31 downto 0) := x"00000001";
    constant TOK_RESUME : std_logic_vector(31 downto 0) := x"00000002";
    constant TOK_GO     : std_logic_vector(31 downto 0) := x"00000004";
    constant TOK_DONE   : std_logic_vector(31 downto 0) := x"0000000C";

    -- A legal register read; the hart model answers every command in the same way
    constant CMD_READ_A0 : std_logic_vector(31 downto 0) := x"0022100A";

    -- Value that the hart model leaves in data0, plus the number of commands run
    constant DATA_BASE : integer := 16#0A5E0000#;

    -- Limits on the waits of the directed tests
    constant W_XACT : integer := 2000;
    constant N_BUSY : integer := 400;

    -- === Signal declarations ===
    -- Clock, reset and check counts
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';
    shared variable sb : scoreboard;

    -- DMI port
    signal dmi_req : dmi_req_t := DMI_REQ_IDLE;
    signal dmi_rsp : dmi_rsp_t;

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
    signal dm_cmderr : std_logic_vector(2 downto 0);
    signal err_swaps : integer := 0;

    -- === Helper function ===
    -- Word that the hart model leaves in data0 after its n-th command
    function data_word(n : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(DATA_BASE + n, 32));
    end function;

begin

    -- === Clock and error monitor ===
    -- System clock, and a limit for a run that hangs
    clock_gen(clk, clk_period);
    time_limit("DBG_MODULE_TB", 2 sec);

    -- Busy flag and command error inside the debug module
    dm_busy   <= << signal dut.busy_r : std_logic >>;
    dm_cmderr <= << signal dut.cmderr_r : std_logic_vector(2 downto 0) >>;

    -- Counts another error replaced by busy, which the debug specification forbids
    err_mon_proc : process(clk)
        variable last : std_logic_vector(2 downto 0) := CMDERR_NONE;
    begin
        if falling_edge(clk) then
            if last /= CMDERR_NONE and last /= CMDERR_BUSY and dm_cmderr = CMDERR_BUSY then
                err_swaps <= err_swaps + 1;
            end if;
            last := dm_cmderr;
        end if;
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
            dmi_req_valid    => dmi_req.valid,
            dmi_req_op       => dmi_req.op,
            dmi_req_addr     => dmi_req.addr,
            dmi_req_data     => dmi_req.data,
            dmi_req_ready    => dmi_rsp.ready,
            dmi_rsp_valid    => dmi_rsp.valid,
            dmi_rsp_data     => dmi_rsp.data,
            dmi_rsp_op       => dmi_rsp.op,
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
    chip_model_proc : process(clk, resetn)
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

        -- Bus wait count and random numbers
        variable wait_g : integer := 0;
        variable rand   : random_gen;
        variable seeded : boolean := false;

        -- Hart delay, fixed or random
        impure function lat(fixed : integer) return integer is
        begin
            if rnd_lat then
                return rand.int(1, 60);
            else
                return fixed;
            end if;
        end function;
    begin
        if not seeded then
            rand.seed(SEED, 4711);
            seeded := true;
        end if;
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
                off := to_integer(unsigned(m_addr)) - W_DATA0;
                assert off >= 0 and off < BAND_W
                    report "dbg_module_tb: master address outside the claimed "
                         & "debug band -- CHECK FAILED: master band"
                    severity failure;
                if m_we = "0000" then
                    m_rdata <= mem(off);
                    for i in 0 to NH-1 loop
                        if off = OFF_FLAGS + i and mem(off) = TOK_DONE then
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
                    wait_g := rand.int(0, 12);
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
                            mem(OFF_FLAGS + i) := TOK_HALTED;
                            hs(i) := H_IDLE;
                        end if;

                    -- Halted: wait for a command or a resume
                    when H_IDLE =>
                        if mem(OFF_FLAGS + i) = TOK_GO then
                            hcnt(i) := lat(T_EXEC);
                            hs(i)   := H_EXEC;
                        elsif mem(OFF_FLAGS + i) = TOK_RESUME then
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
                            mem(OFF_DATA0) := data_word(n);
                            mem(OFF_FLAGS + i) := TOK_DONE;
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
                            mem(OFF_FLAGS + i) := TOK_HALTED;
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
    -- Runs the directed tests, then the stress tests
    stim_proc : process

        variable rand : random_gen;

        -- Set when the port stops answering; later accesses then return at once
        variable dmi_dead : boolean := false;

        -- Response code of the last access, last word read, and last command error
        variable rop : std_logic_vector(1 downto 0);
        variable d   : std_logic_vector(31 downto 0);
        variable e   : std_logic_vector(2 downto 0);

        -- Counters before a test: commands run, commands failed and resumes
        variable g0 : integer;
        variable e0 : integer;
        variable r0 : int_arr;

        -- Case number of the stress tests, and the failures already followed by a reset
        variable where_v : integer := 0;
        variable f0      : natural := 0;

        -- Random operations: resumes asked for, hart of the command or -1, and what may have happened
        variable want     : int_arr;
        variable cmd_h    : integer;
        variable err_may  : boolean;
        variable reset_dm : boolean;

        -- === Helpers ===
        -- Check of a stress test, printed only when it fails
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            sb.check(cond, "seed " & integer'image(SEED) & " case " & integer'image(where_v) & ": " & msg);
        end procedure;

        -- One DMI access
        procedure dmi_x(
            op    : in  std_logic_vector(1 downto 0);
            addr  : in  natural;
            wdata : in  std_logic_vector(31 downto 0);
            rdata : out std_logic_vector(31 downto 0)) is
        begin
            rop   := RSP_BUSY;
            rdata := (others => '0');
            if not dmi_dead then
                dmi_access(clk, dmi_req, dmi_rsp, op, addr, wdata, rop, rdata, W_XACT);
                dmi_dead := rop = RSP_BUSY;
                ok(not dmi_dead, "the DMI port answers");
            end if;
        end procedure;

        -- Reads one DMI register
        procedure dmi_rd(
            addr : in  natural;
            data : out std_logic_vector(31 downto 0)) is
        begin
            dmi_x(OP_READ, addr, x"00000000", data);
        end procedure;

        -- Writes one DMI register
        procedure dmi_wr(
            addr : in natural;
            data : in std_logic_vector(31 downto 0)) is
            variable unused : std_logic_vector(31 downto 0);
        begin
            dmi_x(OP_WRITE, addr, data, unused);
        end procedure;

        -- Selects a hart, with extra dmcontrol bits
        procedure sel(
            h    : natural;
            bits : std_logic_vector(31 downto 0) := x"00000000") is
        begin
            dmi_wr(A_DMCONTROL, dmcontrol_word(h, bits));
        end procedure;

        -- Same, then reads dmstatus
        procedure sel_status(
            h    : natural;
            bits : std_logic_vector(31 downto 0) := x"00000000") is
        begin
            sel(h, bits);
            dmi_rd(A_DMSTATUS, d);
        end procedure;

        -- Clears cmderr
        procedure clear_cmderr is
        begin
            dmi_wr(A_ABSTRACTCS, x"00000700");
        end procedure;

        -- Waits until the module is idle, and reads the error
        procedure wait_idle is
            variable cs : std_logic_vector(31 downto 0);
        begin
            for i in 0 to 4000 loop
                dmi_rd(A_ABSTRACTCS, cs);
                exit when cs(CMD_BUSY) = '0';
            end loop;
            ok(cs(CMD_BUSY) = '0', "busy ends");
            e := cs(CMDERR);
        end procedure;

        -- Remembers the counters
        procedure mark is
        begin
            g0 := go_count;
            e0 := exc_count;
            r0 := res_count;
        end procedure;

        -- Reads a register and checks how many commands that runs
        procedure read_runs(
            addr : natural;
            n    : natural;
            msg  : string) is
        begin
            mark;
            dmi_rd(addr, d);
            wait_idle;
            sb.check_true(msg, go_count = g0 + n);
        end procedure;

        -- Waits for the halted flag of a hart
        procedure wait_halted(
            h     : natural;
            level : std_logic) is
        begin
            for i in 0 to 4000 loop
                exit when dbg_halted(h) = level;
                wait_falling(clk);
            end loop;
        end procedure;

        -- Halts a hart
        procedure halt(h : natural) is
        begin
            sel(h, DM_HALT);
            wait_halted(h, '1');
            sel(h);
            ok(dbg_halted(h) = '1', "hart " & integer'image(h) & " halts");
        end procedure;

        -- Waits until a hart has resumed n times since the counters were remembered
        procedure wait_resumes(
            h : natural;
            n : natural) is
        begin
            for i in 0 to 6000 loop
                exit when res_count(h) = r0(h) + n;
                wait_falling(clk);
            end loop;
            wait_falling(clk, 4);
            ok(
                res_count(h) = r0(h) + n,
                "hart " & integer'image(h) & " resumes " & integer'image(n) & " time(s), took "
                    & integer'image(res_count(h) - r0(h)));
        end procedure;

        -- Resets the module through dmactive
        procedure toggle_dm is
        begin
            dmi_wr(A_DMCONTROL, x"00000000");
            sel(0);
        end procedure;

        -- Resets the module and the chip model
        procedure reset_all is
        begin
            resetn <= '0';
            wait_falling(clk, 5);
            resetn <= '1';
            wait_falling(clk, 5);
            sel(0);
        end procedure;

        -- === Directed tests ===
        -- G1 to G3: havereset after reset, checked before anything else
        procedure test_reset_status is
        begin
            sel_status(0);
            sb.check_true("G1a: dmstatus read returns op = success", rop = RSP_SUCCESS);
            sb.check_true(
                "G1b: hart 0 reports havereset out of reset, on BOTH the all "
                    & "and any bit -- the harts really did just reset",
                d(HAVERESET) = "11");
            sel_status(1);
            sb.check_true("G1c: ...and so does hart 1", d(HAVERESET) = "11");

            -- Acknowledge acts on the hart selected in the same write
            sel_status(1, DM_ACK_RESET);
            sb.check_true("G2: ackhavereset clears the selected hart's havereset", d(HAVERESET) = "00");
            sel_status(0);
            sb.check_true(
                "G3: ...and ONLY that hart's -- hart 0 is untouched by an ack aimed at hart 1",
                d(HAVERESET) = "11");
            sel_status(0, DM_ACK_RESET);
            sb.check_true("G3b: hart 0 acks too, so the board is clean", d(HAVERESET) = "00");
        end procedure;

        -- A: abstractauto register
        procedure test_abstractauto is
        begin
            dmi_rd(A_ABSTRACTAUTO, d);
            sb.check_true(
                "A1: abstractauto reads zero out of reset",
                rop = RSP_SUCCESS and d = x"00000000");
            dmi_wr(A_ABSTRACTAUTO, x"FFFFFFFF");
            dmi_rd(A_ABSTRACTAUTO, d);
            sb.check_true(
                "A2: abstractauto is WARL to the implemented words only -- "
                    & "autoexecdata bit 0 (datacount 1) and autoexecprogbuf bits "
                    & "17:16 (progbufsize 2), everything else hardwired zero",
                d = x"00030001");
            dmi_wr(A_ABSTRACTAUTO, x"00020000");
            dmi_rd(A_ABSTRACTAUTO, d);
            sb.check_true(
                "A3: the two progbuf bits are INDEPENDENT -- writing only bit 17 "
                    & "reads back only bit 17, so A2 is not a stuck all-ones",
                d = x"00020000");
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
            dmi_rd(A_ABSTRACTAUTO, d);
            sb.check_true("A4: abstractauto clears again", d = x"00000000");
        end procedure;

        -- E1: autoexec without an earlier command runs nothing and reports an error
        procedure test_no_command is
        begin
            dmi_wr(A_ABSTRACTAUTO, x"00000001");
            read_runs(A_DATA0, 0, "E1a: an autoexec access with no accepted command runs nothing");
            sb.check_true("E1b: ...and says so with cmderr = NOT_SUPPORTED", e = CMDERR_NOTSUP);
            clear_cmderr;
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
        end procedure;

        -- B0 and B1: halt hart 0 and run one command
        procedure test_command is
        begin
            sel(0, DM_HALT);
            for i in 0 to N_BUSY loop
                dmi_rd(A_DMSTATUS, d);
                exit when d(HALTED) = "11";
            end loop;
            sb.check_true(
                "B0: hart 0 halts on haltreq -- the precondition for the abstract commands below",
                d(HALTED) = "11");
            sel(0);

            mark;
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait_idle;
            sb.check_true("B1a: an ordinary abstract command reports cmderr = 0", e = CMDERR_NONE);
            sb.check_true("B1b: ...and the hart executed it exactly once", go_count = g0 + 1);
            dmi_rd(A_DATA0, d);
            sb.check_true("B1c: ...and data0 carries what that execution left", d = data_word(go_count));
        end procedure;

        -- B2 to B6: autoexec on data0
        procedure test_data_autoexec is
        begin
            -- Without autoexec, a data0 access runs nothing
            -- Wait for busy to fall before each count, as a wrong command would still be running
            mark;
            dmi_rd(A_DATA0, d);
            dmi_rd(A_DATA0, d);
            wait_idle;
            sb.check_true(
                "B2: with abstractauto CLEAR, data0 reads trigger nothing -- the "
                    & "trigger is the register and not the access",
                go_count = g0);

            -- A data0 read runs the command again and returns the previous result
            dmi_wr(A_ABSTRACTAUTO, x"00000001");
            mark;
            dmi_rd(A_DATA0, d);
            sb.check_true(
                "B3a: an autoexec data0 read returns the value the PREVIOUS "
                    & "execution left, not the one the re-issue is about to write",
                d = data_word(g0));
            wait_idle;
            sb.check_true("B3b: ...the re-issued command reports cmderr = 0", e = CMDERR_NONE);
            sb.check_true("B3c: ...and it really ran again -- exactly once more", go_count = g0 + 1);
            dmi_rd(A_DATA0, d);
            sb.check_true(
                "B4a: the next autoexec read hands back what the re-issue wrote",
                d = data_word(g0 + 1));
            wait_idle;
            sb.check_true("B4b: ...and triggers the one after it", go_count = g0 + 2);

            -- A data0 write runs it too
            mark;
            dmi_wr(A_DATA0, x"DEADBEEF");
            wait_idle;
            sb.check_true("B5: an autoexec data0 WRITE re-issues the command as well", go_count = g0 + 1);

            -- Autoexec off again
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
            read_runs(A_DATA0, 0, "B6: clearing abstractauto disarms the trigger again");
        end procedure;

        -- C: autoexec on each program buffer word
        procedure test_progbuf_autoexec is
        begin
            dmi_wr(A_ABSTRACTAUTO, x"00010000");
            read_runs(A_PROGBUF0, 1, "C1: a progbuf0 read with bit 16 set re-issues");
            mark;
            dmi_wr(A_PROGBUF0, x"00000013");
            wait_idle;
            sb.check_true("C2: a progbuf0 WRITE does too", go_count = g0 + 1);
            read_runs(
                A_PROGBUF1,
                0,
                "C3: ...and progbuf1 does NOT, because its own bit is clear -- "
                    & "the two words are armed separately");
            dmi_wr(A_ABSTRACTAUTO, x"00020000");
            read_runs(A_PROGBUF1, 1, "C4: bit 17 arms progbuf1, and only bit 17 does");
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
        end procedure;

        -- D and E2: accesses while a command runs are refused with a busy error
        procedure test_busy_refusal is
        begin
            dmi_wr(A_ABSTRACTAUTO, x"00000001");
            mark;

            -- The write lands while the command runs
            dmi_rd(A_DATA0, d);
            dmi_wr(A_ABSTRACTAUTO, x"00030001");
            dmi_rd(A_ABSTRACTCS, d);
            sb.check_true(
                "D1a: writing abstractauto while a command executes reports cmderr = BUSY",
                d(CMDERR) = CMDERR_BUSY);
            wait_idle;
            clear_cmderr;
            dmi_rd(A_ABSTRACTAUTO, d);
            sb.check_true(
                "D1b: ...and the write did NOT land -- the arming is unchanged",
                d = x"00000001");
            sb.check_true(
                "D1c: ...and the refused write did not itself run a command",
                go_count = g0 + 1);

            -- A refused data0 access does not run the command
            mark;
            dmi_rd(A_DATA0, d);
            dmi_rd(A_DATA0, d);
            wait_idle;
            sb.check_true(
                "D2a: a data0 access while a command executes reports cmderr = BUSY",
                e = CMDERR_BUSY);
            sb.check_true(
                "D2b: ...and the refused access triggered NOTHING, so exactly one "
                    & "command ran across the pair",
                go_count = g0 + 1);

            -- No autoexec while an error is set
            read_runs(A_DATA0, 0, "E2: with cmderr standing, an autoexec access starts nothing");
            clear_cmderr;
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
        end procedure;

        -- F: a reset of the module clears abstractauto but reports no hart reset
        procedure test_module_reset is
        begin
            dmi_wr(A_ABSTRACTAUTO, x"00030001");
            dmi_wr(A_DMCONTROL, x"00000000");
            wait_falling(clk, 20);
            sel(0);
            dmi_rd(A_ABSTRACTAUTO, d);
            sb.check_true(
                "F1: cycling dmactive clears abstractauto -- a stale autoexec bit "
                    & "surviving a DM reset would fire a stale command",
                d = x"00000000");
            dmi_rd(A_DMSTATUS, d);
            sb.check_true(
                "F2: ...and does NOT manufacture a havereset for a hart that "
                    & "never reset, because this DM observes hart reset directly",
                d(HAVERESET) = "00");
        end procedure;

        -- G4 and G5: a hart reset during the session is reported until acknowledged
        procedure test_hart_reset is
        begin
            sel_status(1, DM_ACK_RESET);
            sb.check_true("G4a: hart 1 starts this leg with havereset clear", d(HAVERESET) = "00");
            hart_unavail(1) <= '1';
            wait_falling(clk, 20);
            dmi_rd(A_DMSTATUS, d);
            sb.check_true("G4b: a hart held in reset reads unavailable", d(UNAVAIL) = "11");
            hart_unavail(1) <= '0';
            wait_falling(clk, 20);
            dmi_rd(A_DMSTATUS, d);
            sb.check_true(
                "G5a: a hart that LEAVES RESET mid-session reports havereset -- "
                    & "the DM learns of the reset without a per-hart reset input",
                d(HAVERESET) = "11");
            dmi_rd(A_DMSTATUS, d);
            sb.check_true(
                "G5b: ...and it is a LEVEL that stands until acknowledged, not a "
                    & "one-shot a polling debugger can miss",
                d(HAVERESET) = "11");
            sel_status(0);
            sb.check_true("G5c: ...and it is hart 1's alone -- hart 0 reports nothing", d(HAVERESET) = "00");
            sel_status(1, DM_ACK_RESET);
            sb.check_true("G5d: ...and the acknowledge clears it", d(HAVERESET) = "00");
        end procedure;

        -- G6: a hart reset while the module is inactive is still reported
        procedure test_reset_while_inactive is
        begin
            dmi_wr(A_DMCONTROL, x"00000000");
            wait_falling(clk, 20);
            hart_unavail(1) <= '1';
            wait_falling(clk, 20);
            hart_unavail(1) <= '0';
            wait_falling(clk, 20);
            sel_status(1);
            sb.check_true(
                "G6: a reset taken while dmactive was LOW is still reported once "
                    & "the debugger re-arms the DM",
                d(HAVERESET) = "11");
        end procedure;

        -- G7: a hart reset in the same cycle as an acknowledge is not lost
        procedure test_reset_and_ack is
        begin
            wait_falling(clk, 40);
            hart_unavail(1) <= '1';
            wait_falling(clk, 20);
            dmi_req <= (
                valid => '1',
                op    => OP_WRITE,
                addr  => std_logic_vector(to_unsigned(A_DMCONTROL, 7)),
                data  => dmcontrol_word(1, DM_ACK_RESET)
            );
            hart_unavail(1) <= '0';
            wait_falling(clk);
            sb.check_true(
                "G7a: the acknowledge was captured in the very cycle the hart "
                    & "left reset -- the precondition that makes G7b a race and not "
                    & "an ordering",
                dmi_rsp.ready = '1');
            dmi_req <= DMI_REQ_IDLE;
            wait_falling(clk, 40);
            dmi_rd(A_DMSTATUS, d);
            sb.check_true(
                "G7b: the reset WINS that race -- an acknowledge landing in the "
                    & "same cycle must not swallow a reset the debugger has not seen",
                d(HAVERESET) = "11");
            sel_status(1, DM_ACK_RESET);
            sb.check_true("G7c: ...and a LATER acknowledge does clear it", d(HAVERESET) = "00");
        end procedure;

        -- H: data0 still holds what is written
        procedure test_data0 is
        begin
            dmi_wr(A_DATA0, x"5EED0D2A");
            dmi_rd(A_DATA0, d);
            sb.check_true(
                "H1a: data0 still round-trips through the proxy",
                rop = RSP_SUCCESS and d = x"5EED0D2A");
            dmi_wr(A_DATA0, x"A5A5F00D");
            dmi_rd(A_DATA0, d);
            sb.check_true("H1b: ...and a SECOND value, so H1a is no constant", d = x"A5A5F00D");
        end procedure;

        -- I: autoexec on a running hart is refused, checked last because hart 0 then runs
        procedure test_running_hart is
        begin
            sel(0, DM_RESUME);
            for i in 0 to N_BUSY loop
                dmi_rd(A_DMSTATUS, d);
                exit when d(RUNNING) = "11";
            end loop;
            sb.check_true(
                "I1: hart 0 resumes and sets resumeack -- the precondition for I2",
                d(RUNNING) = "11" and d(RESUMEACK) = "11");
            sel(0);
            wait_falling(clk, 40);
            dmi_wr(A_ABSTRACTAUTO, x"00000001");
            read_runs(
                A_DATA0,
                0,
                "I2a: an autoexec access aimed at a hart that has since RESUMED runs nothing");
            sb.check_true(
                "I2b: ...and reports cmderr = HALT_RESUME, the same answer a "
                    & "`command` write would have got",
                e = CMDERR_HALTRESUME);
            clear_cmderr;
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
        end procedure;

        -- J: a queued resume survives an access at any delay around the end of a command
        procedure test_queued_resume(kind : natural) is
            variable stuck : integer := -1;
        begin
            for delay in 0 to 60 loop
                for h in 0 to 1 loop
                    sel(h, DM_HALT);
                    wait_halted(h, '1');
                end loop;
                sel(0);
                mark;
                dmi_wr(A_COMMAND, CMD_READ_A0);
                sel(1, DM_RESUME);
                sel(0);
                for i in 0 to W_XACT loop
                    exit when go_count /= g0;
                    wait_falling(clk);
                end loop;
                wait_falling(clk, delay);
                case kind is
                    when 1      => dmi_rd(A_DATA0, d);
                    when 2      => dmi_wr(A_PROGBUF0, x"00000013");
                    when others => dmi_wr(A_COMMAND, CMD_READ_A0);
                end case;
                wait_halted(1, '0');
                if dbg_halted(1) = '1' then
                    stuck := delay;
                    exit;
                end if;
                wait_idle;
                clear_cmderr;
            end loop;
            sb.check_true(
                "J" & integer'image(kind) & ": a queued resume survives a colliding access"
                    & " (stuck at delay " & integer'image(stuck) & ")",
                stuck < 0);

            -- Reset after a lost resume
            if stuck >= 0 then
                reset_all;
            end if;
        end procedure;

        -- === Stress tests ===
        -- Checks that the module still runs a command on any hart
        procedure recover is
            constant H : natural := rand.int(0, NH - 1);
            constant V : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(rand.int(0, 2**30), 32));
        begin
            cmd_fault <= (others => '0');
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
            wait_idle;

            -- A resume may still be running, which refuses the access
            for i in 0 to 400 loop
                clear_cmderr;
                dmi_wr(A_DATA0, V);
                dmi_rd(A_ABSTRACTCS, d);
                exit when d(CMDERR) = CMDERR_NONE;
            end loop;
            dmi_rd(A_DATA0, d);
            ok(d = V, "data0 holds a value");
            dmi_wr(A_ABSTRACTAUTO, x"00000000");
            halt(H);
            mark;
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait_idle;
            dmi_rd(A_DATA0, d);
            ok(e = CMDERR_NONE and go_count = g0 + 1 and d = data_word(g0 + 1),
                "a command runs, cmderr " & img(e) & " runs " & integer'image(go_count - g0));

            -- After a failure, reset so that the next case starts clean
            if sb.errors > f0 then
                f0 := sb.errors;
                reset_all;
            end if;
        end procedure;

        -- Ends of the pairs: hart 1 resumed once, and hart 0 ran n commands without an error
        procedure check_resume_and_runs(n : natural) is
        begin
            wait_idle;
            wait_resumes(1, 1);
            ok(e = CMDERR_NONE and go_count = g0 + n, "the command runs " & integer'image(n) & " time(s)");
        end procedure;

        -- K1: a resume during a command
        procedure resume_in_command(k : natural) is
        begin
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait_falling(clk, k);
            sel(1, DM_RESUME);
            check_resume_and_runs(1);
            dmi_rd(A_DMSTATUS, d);
            ok(d(RESUMEACK) = "11", "resumeack");
        end procedure;

        -- K2: a module reset during a command that will fail
        procedure module_reset_in_command(k : natural) is
        begin
            cmd_fault(0) <= '1';
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait_falling(clk, 2 * k);
            toggle_dm;
            wait_falling(clk, 2500);
            wait_idle;
            ok(e = CMDERR_NONE, "a reset module does not report the old command, cmderr " & img(e));
        end procedure;

        -- K3: a command during a resume
        procedure command_in_resume(k : natural) is
        begin
            sel(1, DM_RESUME);
            sel(0);
            wait_falling(clk, k);
            for i in 0 to 200 loop
                dmi_wr(A_COMMAND, CMD_READ_A0);
                wait_idle;
                exit when e /= CMDERR_BUSY;
                clear_cmderr;
            end loop;
            wait_resumes(1, 1);
            ok(e = CMDERR_NONE and go_count = g0 + 1, "the command runs once");
        end procedure;

        -- K4: a module reset during a resume
        procedure module_reset_in_resume(k : natural) is
        begin
            sel(1, DM_RESUME);
            wait_falling(clk, k);
            toggle_dm;
            wait_falling(clk, 1500);
            ok(res_count(1) <= r0(1) + 1, "at most one resume");
        end procedure;

        -- K5: a resume during an autoexec access
        procedure resume_in_autoexec(k : natural) is
        begin
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait_idle;
            dmi_wr(A_ABSTRACTAUTO, x"00000001");
            dmi_rd(A_DATA0, d);
            wait_falling(clk, k);
            sel(1, DM_RESUME);
            ok(d = data_word(g0 + 1), "the access returns the first result");
            check_resume_and_runs(2);
        end procedure;

        -- K6: two resumes
        procedure two_resumes(k : natural) is
        begin
            sel(0, DM_RESUME);
            wait_falling(clk, k);
            sel(1, DM_RESUME);
            wait_resumes(0, 1);
            wait_resumes(1, 1);
            ok(res_count(2) = r0(2), "the third hart stays halted");
        end procedure;

        -- K7: a data0 access during a command that will fail
        procedure access_in_failing_command(k : natural) is
            constant SWAPS0 : integer := err_swaps;
        begin
            cmd_fault(0) <= '1';
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait_falling(clk, 2 * k);
            dmi_rd(A_DATA0, d);
            wait_idle;
            ok((e = CMDERR_BUSY or e = CMDERR_EXCEPTION) and go_count = g0 and exc_count = e0 + 1,
                "the failure is reported");

            -- The error stays when a later access is refused as busy
            sel(1, DM_RESUME);
            dmi_rd(A_DATA0, d);
            wait_resumes(1, 1);
            ok(err_swaps = SWAPS0, "busy does not replace another error");
        end procedure;

        -- Puts harts 1 and 2 into a halt group, or into group 0, which is none
        procedure set_group(group_bits : std_logic_vector(31 downto 0)) is
        begin
            for h in 1 to 2 loop
                sel(h);
                dmi_wr(A_DMCS2, group_bits);
            end loop;
        end procedure;

        -- K8: a halt group during a command
        procedure group_halt_in_command(k : natural) is
        begin
            set_group(x"00000006");
            sel(0);
            dmi_wr(A_COMMAND, CMD_READ_A0);
            wait_falling(clk, k);
            halt(1);
            wait_idle;
            wait_halted(2, '1');
            ok(e = CMDERR_NONE and go_count = g0 + 1, "the command runs");
            ok(dbg_halted(2) = '1', "the group halts together");
            mark;
            sel(2, DM_RESUME);
            wait_resumes(2, 1);
            wait_falling(clk, 60);
            ok(dbg_halted(2) = '0', "a resumed member keeps running");
            set_group(x"00000002");
        end procedure;

        -- K9: another hart resets during a command
        procedure hart_reset_in_command(k : natural) is
        begin
            dmi_wr(A_COMMAND, CMD_READ_A0);
            sel(1, DM_ACK_RESET);
            wait_falling(clk, k);
            hart_unavail(1) <= '1';
            wait_falling(clk, rand.int(1, 20));
            hart_unavail(1) <= '0';
            wait_falling(clk, 2);
            dmi_rd(A_DMSTATUS, d);
            wait_idle;
            ok(d(HAVERESET) = "11", "havereset");
            ok(e = CMDERR_NONE and go_count = g0 + 1, "the command runs");
        end procedure;

        -- K: pairs of operations, with the second at every delay after the first
        procedure test_pairs(kind : natural) is
            constant ERR0 : natural := sb.errors;
            variable k    : natural := 0;
        begin
            while k < 240 loop
                where_v := 1000 * kind + k;
                rnd_bus <= k mod 3 = 2;
                recover;

                -- Halt all harts, or only hart 0 where the others must run
                for h in 0 to NH - 1 loop
                    if kind < 8 or h = 0 then
                        halt(h);
                    elsif dbg_halted(h) = '1' then
                        mark;
                        sel(h, DM_RESUME);
                        wait_resumes(h, 1);
                    end if;
                end loop;
                sel(0);
                mark;
                case kind is
                    when 1      => resume_in_command(k);
                    when 2      => module_reset_in_command(k);
                    when 3      => command_in_resume(k);
                    when 4      => module_reset_in_resume(k);
                    when 5      => resume_in_autoexec(k);
                    when 6      => two_resumes(k);
                    when 7      => access_in_failing_command(k);
                    when 8      => group_halt_in_command(k);
                    when others => hart_reset_in_command(k);
                end case;
                k := k + rand.int(1, 3);
                exit when sb.errors > 40;
            end loop;
            where_v := 1000 * kind;
            recover;
            sb.check_true("K" & integer'image(kind) & ": no collision breaks the pair", sb.errors = ERR0);
        end procedure;

        -- L: a command that never ends is given up, and the next access gets its own answer
        procedure test_hung_command is
            constant ERR0 : natural := sb.errors;
        begin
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
                wait_falling(clk, i);
                dmi_rd(A_DATA0, d);
                wait_idle;
                ok(e = CMDERR_TIMEOUT, "and reported");
                ok(d = x"0BADCAFE", "data0 after it");
                cmd_hang(0) <= '0';
                reset_all;
            end loop;
            sb.check_true("L: a hung command leaves nothing behind", sb.errors = ERR0);
        end procedure;

        -- One random operation, with a note of what it may change
        procedure random_operation is
            constant H : natural := rand.int(0, NH - 1);
        begin
            case rand.int(0, 12) is
                -- Resume
                when 0 | 1 | 2 =>
                    if dbg_halted(H) = '1' and want(H) = 0 then
                        want(H) := 1;
                        sel(H, DM_RESUME);
                    end if;

                -- Command, at most one in a round
                when 3 | 4 | 5 =>
                    if dbg_halted(H) = '1' and want(H) = 0 and cmd_h < 0 and not reset_dm then
                        cmd_fault(H) <= to_sl(rand.int(0, 4) = 0);
                        sel(H);
                        clear_cmderr;
                        dmi_wr(A_COMMAND, CMD_READ_A0);
                        dmi_rd(A_ABSTRACTCS, d);
                        if d(CMDERR) = CMDERR_BUSY then
                            clear_cmderr;
                        else
                            ok(d(CMD_BUSY) = '1' and d(CMDERR) = CMDERR_NONE,
                                "a command is accepted or refused as busy");
                            cmd_h   := H;
                            err_may := false;
                        end if;
                    end if;

                -- Access that may be refused as busy
                when 6 | 7 =>
                    dmi_rd(A_DATA0, d);
                    err_may := true;
                when 8 =>
                    dmi_wr(A_PROGBUF0, x"00000013");
                    err_may := true;

                -- Halt, hart reset, status read and module reset
                when 9 =>
                    if dbg_halted(H) = '0' then
                        halt(H);
                    end if;
                when 10 =>
                    if H /= cmd_h and want(H) = 0 then
                        hart_unavail(H) <= '1';
                        wait_falling(clk, rand.int(1, 10));
                        hart_unavail(H) <= '0';
                    end if;
                when 11 =>
                    dmi_rd(A_DMSTATUS, d);
                when others =>
                    if rand.int(0, 3) = 0 then
                        toggle_dm;
                        reset_dm := true;
                    end if;
            end case;
        end procedure;

        -- Compares the counters with what the random operations asked for
        procedure check_operations is
            variable err_ok : boolean;
        begin
            wait_idle;
            if reset_dm then
                wait_falling(clk, 3000);
                for h in 0 to NH - 1 loop
                    ok(res_count(h) <= r0(h) + want(h), "no extra resume");
                end loop;
                return;
            end if;
            for h in 0 to NH - 1 loop
                wait_resumes(h, want(h));
            end loop;
            err_ok := err_may and e = CMDERR_BUSY;
            if cmd_h < 0 then
                ok(go_count = g0 and exc_count = e0, "no command, no run");
            elsif cmd_fault(cmd_h) = '1' then
                ok(go_count = g0 and exc_count = e0 + 1 and (e = CMDERR_EXCEPTION or err_ok),
                    "a failed command is reported");
            else
                ok(go_count = g0 + 1 and exc_count = e0 and (e = CMDERR_NONE or err_ok),
                    "an accepted command runs once");
            end if;
        end procedure;

        -- M: random operations, delays and gaps
        procedure test_random_operations is
            constant ERR0 : natural := sb.errors;
        begin
            for it in 1 to ITERS loop
                where_v := 20000 + it;
                recover;
                rnd_bus <= rand.int(0, 1) = 1;
                rnd_lat <= rand.int(0, 1) = 1;
                for h in 0 to NH - 1 loop
                    if rand.int(0, 3) /= 0 then
                        halt(h);
                    end if;
                end loop;
                mark;
                want     := (others => 0);
                cmd_h    := -1;
                err_may  := false;
                reset_dm := false;
                for n in 1 to rand.int(2, 8) loop
                    if rand.int(0, 1) = 0 then
                        wait_falling(clk, rand.int(0, 10));
                    else
                        wait_falling(clk, rand.int(0, 200));
                    end if;
                    random_operation;
                end loop;
                check_operations;
                exit when sb.errors > 40;
            end loop;
            where_v := 20000;
            recover;
            sb.check_true("M: random operations", sb.errors = ERR0);
        end procedure;

    begin
        rand.seed(SEED, 7919);
        report "dbg_module_tb: stress seed " & integer'image(SEED) severity note;
        reset_pulse(resetn, clk_period, 10, 10);
        test_reset_status;
        test_abstractauto;
        test_no_command;
        test_command;
        test_data_autoexec;
        test_progbuf_autoexec;
        test_busy_refusal;
        test_module_reset;
        test_hart_reset;
        test_reset_while_inactive;
        test_reset_and_ack;
        test_data0;
        test_running_hart;
        for kind in 1 to 3 loop
            test_queued_resume(kind);
        end loop;
        for kind in 1 to 9 loop
            test_pairs(kind);
        end loop;
        test_hung_command;
        test_random_operations;
        sb.finish("DBG_MODULE_TB");
        wait;
    end process;

end architecture;
