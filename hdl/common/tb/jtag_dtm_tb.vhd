-- VestaRV: JTAG debug transport testbench
-- Checks the TAP, its registers, the sticky errors and the clock crossing against a DMI slave model
-- TDO changes on the falling edge of TCK, so the bench samples it before the next rising edge

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.dbg_bfm_pkg.all;

entity jtag_dtm_tb is
    generic (
        -- Seed of the random sessions, printed with every failure, and their number
        SEED  : positive := 1;
        ITERS : natural  := 600;

        -- True allows no request after TRSTn, false allows one empty request
        STRICT_TRSTN_GUARD : boolean := false;

        -- Clock periods, not multiples of each other so that the crossing sees many phases
        MCLK_PERIOD : time    := 10 ns;
        TCK_PERIOD  : time    := 37 ns;
        IDLE_CYC    : natural := 5
    );
end entity;

architecture tb of jtag_dtm_tb is

    -- === Constants ===
    -- Expected IDCODE
    constant IDCODE_VAL : std_logic_vector(31 downto 0) := x"1CA57EEF";

    -- Expected dtmcs value without an error
    constant DTMCS_BASE : std_logic_vector(31 downto 0) :=
        "00000000000000000" & std_logic_vector(to_unsigned(IDLE_CYC, 3)) &
        "00" & "000111" & "0001";

    -- Sticky error values in dtmcs
    constant STICKY_BUSY   : std_logic_vector(31 downto 0) := x"00000C00";
    constant STICKY_FAILED : std_logic_vector(31 downto 0) := x"00000800";

    -- Unsupported instruction code
    constant IR_JUNK : std_logic_vector(4 downto 0) := "00111";

    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- JTAG pins, shared by both instances
    signal jtag  : jtag_t := JTAG_IDLE;
    signal tdo   : std_logic;
    signal trstn : std_logic := '0';

    -- DMI port of the device under test
    signal req : dmi_req_t;
    signal rsp : dmi_rsp_t := DMI_RSP_IDLE;

    -- Outputs of the instance with debug disabled
    signal tdo_off : std_logic;
    signal req_off : dmi_req_t;

    -- Settings of the DMI slave model: delays in clk cycles, failure and data
    signal slv_rdy_lat : natural := 0;
    signal slv_rsp_lat : natural := 2;
    signal slv_fail    : std_logic := '0';
    signal slv_rdata   : std_logic_vector(31 downto 0) := x"00000000";
    signal slv_echo    : std_logic := '0';

    -- What the slave model saw, with a hash of all accepted requests in order
    signal slv_req     : dmi_req_t := DMI_REQ_IDLE;
    signal slv_accepts : natural := 0;
    signal slv_hash    : std_logic_vector(31 downto 0) := (others => '0');

    -- Requests, and requests with an illegal opcode together with their content
    signal req_rises   : natural := 0;
    signal req_illegal : natural := 0;
    signal ill_req     : dmi_req_t := DMI_REQ_IDLE;

    -- Time of the last request, to check the length of the synchronizer
    signal req_rise_at : time := 0 ns;

    -- Activity on the instance with debug disabled
    signal off_active : natural := 0;

    -- Counts all checks
    shared variable sb : scoreboard;

    -- TDO bits that differ from the independent TAP
    signal ref_errs : natural := 0;

    -- === Helper function ===
    -- Folds one request into the running hash
    function mix(
        h : std_logic_vector(31 downto 0);
        w : std_logic_vector(40 downto 0)) return std_logic_vector is
    begin
        return (h(26 downto 0) & h(31 downto 27)) xor w(31 downto 0) xor ("00000000000000000000000" & w(40 downto 32));
    end function;

begin

    -- Bus clock, and a limit for a run that hangs
    clock_gen(clk, MCLK_PERIOD);
    time_limit("JTAG_DTM_TB", 200 ms);

    -- === Independent TAP model ===
    -- Follows the pins and checks every TDO bit of all scans except DMI
    tap_ref_proc : process(jtag, trstn)
        type tap_t is (
            tlr,
            rti,
            seldr,
            capdr,
            shdr,
            ex1dr,
            pdr,
            ex2dr,
            updr,
            selir,
            capir,
            shir,
            ex1ir,
            pir,
            ex2ir,
            upir
        );
        type next_t is array (tap_t, std_logic range '0' to '1') of tap_t;
        constant NXT : next_t := (
            tlr   => (rti, tlr),
            rti   => (rti, seldr),
            seldr => (capdr, selir),
            capdr => (shdr, ex1dr),
            shdr  => (shdr, ex1dr),
            ex1dr => (pdr, updr),
            pdr   => (pdr, ex2dr),
            ex2dr => (shdr, updr),
            updr  => (rti, seldr),
            selir => (capir, tlr),
            capir => (shir, ex1ir),
            shir  => (shir, ex1ir),
            ex1ir => (pir, upir),
            pir   => (pir, ex2ir),
            ex2ir => (shir, upir),
            upir  => (rti, seldr)
        );
        variable st   : tap_t := tlr;
        variable ir   : std_logic_vector(4 downto 0) := IR_IDCODE;
        variable ish  : std_logic_vector(4 downto 0);
        variable dsh  : std_logic_vector(31 downto 0);
        variable care : std_logic_vector(31 downto 0);
    begin
        if trstn = '0' then
            st := tlr;
            ir := IR_IDCODE;
        elsif rising_edge(jtag.tck) then
            if st = shir then
                if tdo /= ish(0) then
                    ref_errs <= ref_errs + 1;
                end if;
                ish := jtag.tdi & ish(4 downto 1);
            elsif st = shdr and ir /= IR_DMI then
                if care(0) = '1' and tdo /= dsh(0) then
                    ref_errs <= ref_errs + 1;
                end if;
                care := '1' & care(31 downto 1);
                if ir = IR_IDCODE or ir = IR_DTMCS then
                    dsh := jtag.tdi & dsh(31 downto 1);
                else
                    dsh(0) := jtag.tdi;
                end if;
            end if;
            st := NXT(st, jtag.tms);

            -- Register captures and updates, without the dmistat bits, which other checks cover
            case st is
                when tlr   => ir := IR_IDCODE;
                when capir => ish := "00001";
                when upir  => ir := ish;
                when capdr =>
                    care := (others => '1');
                    dsh  := (others => '0');
                    if ir = IR_IDCODE then
                        dsh := IDCODE_VAL;
                    elsif ir = IR_DTMCS then
                        dsh := DTMCS_BASE;
                        care(11 downto 10) := "00";
                    end if;
                when others => null;
            end case;
        end if;
    end process;

    -- === Devices under test ===
    -- Transport module
    dut: entity work.jtag_dtm
        generic map (
            ENABLE_DEBUG => true,
            IDCODE       => IDCODE_VAL,
            IDLE_CYCLES  => IDLE_CYC
        )
        port map (
            tck           => jtag.tck,
            tms           => jtag.tms,
            tdi           => jtag.tdi,
            tdo           => tdo,
            trstn         => trstn,
            clk           => clk,
            resetn        => resetn,
            dmi_req_valid => req.valid,
            dmi_req_op    => req.op,
            dmi_req_addr  => req.addr,
            dmi_req_data  => req.data,
            dmi_req_ready => rsp.ready,
            dmi_rsp_valid => rsp.valid,
            dmi_rsp_data  => rsp.data,
            dmi_rsp_op    => rsp.op
        );

    -- Transport module with debug disabled, which must stay inert
    dut_off: entity work.jtag_dtm
        generic map (
            ENABLE_DEBUG => false,
            IDCODE       => IDCODE_VAL,
            IDLE_CYCLES  => IDLE_CYC
        )
        port map (
            tck           => jtag.tck,
            tms           => jtag.tms,
            tdi           => jtag.tdi,
            tdo           => tdo_off,
            trstn         => trstn,
            clk           => clk,
            resetn        => resetn,
            dmi_req_valid => req_off.valid,
            dmi_req_op    => req_off.op,
            dmi_req_addr  => req_off.addr,
            dmi_req_data  => req_off.data,
            dmi_req_ready => open,
            dmi_rsp_valid => open,
            dmi_rsp_data  => open,
            dmi_rsp_op    => open
        );

    -- === DMI slave model ===
    -- Accepts a request, then answers, each after a settable delay
    slave_proc : process(clk, resetn)
        variable st  : natural := 0;
        variable cnt : natural := 0;
    begin
        if resetn = '0' then
            rsp <= DMI_RSP_IDLE;
            st  := 0;
            cnt := 0;
        elsif rising_edge(clk) then
            rsp.ready <= '0';
            rsp.valid <= '0';
            if st = 0 then
                if req.valid = '1' then
                    if cnt >= slv_rdy_lat then
                        rsp.ready   <= '1';
                        slv_req     <= req;
                        slv_accepts <= slv_accepts + 1;
                        slv_hash    <= mix(slv_hash, req.addr & req.data & req.op);
                        cnt := 0;
                        st  := 1;
                    else
                        cnt := cnt + 1;
                    end if;
                else
                    cnt := 0;
                end if;
            else
                if cnt >= slv_rsp_lat then
                    rsp.valid <= '1';
                    rsp.op    <= slv_fail & '0';
                    rsp.data  <= slv_rdata;
                    if slv_echo = '1' then
                        rsp.data <= not slv_req.data;
                    end if;
                    cnt := 0;
                    st  := 0;
                else
                    cnt := cnt + 1;
                end if;
            end if;
        end if;
    end process;

    -- === Monitors ===
    -- Counts requests and illegal opcodes, so that a request nobody made is seen
    monitor_proc : process(clk, resetn)
        variable prev : std_logic := '0';
    begin
        if resetn = '0' then
            req_rises   <= 0;
            req_illegal <= 0;
            prev := '0';
        elsif rising_edge(clk) then
            if req.valid = '1' and prev = '0' then
                req_rises   <= req_rises + 1;
                req_rise_at <= now;
            end if;
            if req.valid = '1' and req.op /= OP_READ and req.op /= OP_WRITE then
                req_illegal <= req_illegal + 1;
                ill_req     <= req;
            end if;
            prev := req.valid;
        end if;
    end process;

    -- Watches every cycle for activity on the disabled instance
    fold_watch_proc : process(clk)
    begin
        if rising_edge(clk) then
            if tdo_off /= '0' or req_off /= DMI_REQ_IDLE then
                off_active <= off_active + 1;
            end if;
        end if;
    end process;

    -- === Tests ===
    -- Runs every test group in order
    stim_proc : process

        -- Half a TCK period, random numbers and random pauses in DR scans
        variable tck_half : time := TCK_PERIOD / 2;
        variable rand     : random_gen;
        variable pauses   : boolean := false;

        -- Result of the last scans
        variable cap5  : std_logic_vector(4 downto 0);
        variable w1    : std_logic_vector(0 downto 0);
        variable w32   : std_logic_vector(31 downto 0);
        variable rop   : std_logic_vector(1 downto 0);
        variable raddr : std_logic_vector(6 downto 0);
        variable rdata : std_logic_vector(31 downto 0);

        -- Time of the last DR update
        variable upd_at : time := 0 ns;

        -- Number of the random session, printed with its failures
        variable case_v : natural := 0;

        -- Model of the transport: the last accepted request and its result, and the requests sent
        variable last_op   : std_logic_vector(1 downto 0);
        variable last_addr : std_logic_vector(6 downto 0);
        variable last_data : std_logic_vector(31 downto 0);
        variable sent      : natural;

        -- Sessions that wait: the result has arrived, and it is a failure
        variable known  : boolean;
        variable failed : boolean;

        -- Sessions that do not wait: hash of the requests, no result yet, and the last scan was busy
        variable hash    : std_logic_vector(31 downto 0);
        variable empty   : boolean;
        variable refused : boolean;

        -- === Checks and random numbers ===
        -- Check of a random session
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            sb.check(cond, "seed " & integer'image(SEED) & " case " & integer'image(case_v) & ": " & msg);
        end procedure;

        -- Random vector of n bits
        impure function rbits(n : natural) return std_logic_vector is
            variable v : std_logic_vector(n - 1 downto 0);
        begin
            for i in v'range loop
                v(i) := to_sl(rand.int(0, 1) = 1);
            end loop;
            return v;
        end function;

        -- === JTAG access ===
        -- TCK cycles with constant inputs
        procedure tck_n(
            tms : std_logic;
            n   : natural := 1;
            tdi : std_logic := '0') is
        begin
            tck_run(jtag, tck_half, tms, n, tdi);
        end procedure;

        -- Waits in Run-Test/Idle, as a debugger does for a DMI access
        procedure idle(n : natural) is
        begin
            tck_n('0', n);
        end procedure;

        -- Goes to Run-Test/Idle through Test-Logic-Reset
        procedure reset_tap is
        begin
            tap_reset(jtag, tck_half);
        end procedure;

        -- Loads an instruction
        procedure load_ir(v : std_logic_vector(4 downto 0)) is
        begin
            scan_ir(jtag, tdo, tck_half, v, cap5);
        end procedure;

        -- Scans the selected data register, with random pauses if they are on
        procedure swap_dr(
            din  : in  std_logic_vector;
            dout : out std_logic_vector) is
            variable pause : pause_t := NO_PAUSE;
        begin
            if pauses then
                for i in 0 to din'length - 2 loop
                    if rand.int(0, 20) = 0 then
                        pause(i) := rand.int(1, 3);
                    end if;
                end loop;
            end if;
            scan_dr(jtag, tdo, tck_half, din, dout, pause);
            upd_at := now - 3 * tck_half;
        end procedure;

        -- Scans a 32-bit register and checks what comes out
        procedure check_dr(
            din : std_logic_vector(31 downto 0);
            exp : std_logic_vector(31 downto 0);
            msg : string) is
        begin
            swap_dr(din, w32);
            sb.check(w32 = exp, msg & " (got " & hex(w32) & ")");
        end procedure;

        -- DMI scan, which returns the previous result and starts a new access
        procedure dmi_scan(
            op   : std_logic_vector(1 downto 0);
            addr : std_logic_vector(6 downto 0)  := (others => '0');
            data : std_logic_vector(31 downto 0) := (others => '0')) is
            variable d : std_logic_vector(40 downto 0);
        begin
            swap_dr(addr & data & op, d);
            rop   := d(1 downto 0);
            rdata := d(33 downto 2);
            raddr := d(40 downto 34);
        end procedure;

        -- Waits until the slave has finished and its answer has crossed back
        procedure settle is
        begin
            wait for (slv_rdy_lat + slv_rsp_lat + 12) * MCLK_PERIOD;
            idle(6);
        end procedure;

        -- === Directed tests ===
        -- A: reset and IDCODE
        procedure test_idcode is
        begin
            resetn <= '0';
            trstn  <= '0';
            wait for 4 * MCLK_PERIOD;
            resetn <= '1';
            wait for 4 * MCLK_PERIOD;

            -- During TRSTn, TDO is low and no request is made
            tck_n('0', 3);
            sb.check(tdo = '0', "A1: tdo not low while trstn is asserted");
            sb.check(req.valid = '0', "A2: dmi_req_valid asserted while trstn is asserted");
            sb.check(req_rises = 0, "A3: a DMI request was issued before trstn was released");

            trstn <= '1';
            wait for 3 * MCLK_PERIOD;
            reset_tap;

            -- IDCODE is selected after reset and does not change with the shifted data
            check_dr(x"00000000", IDCODE_VAL, "A4: wrong IDCODE after trstn release");
            check_dr(x"5A5AA5A5", IDCODE_VAL, "A5: second IDCODE read differs from the first");
            check_dr(x"FFFFFFFF", IDCODE_VAL, "A6: IDCODE is not constant across scans");

            -- Value captured in the instruction register
            load_ir(IR_IDCODE);
            sb.check(cap5 = "00001", "A7: Capture-IR value is not 0x01");
            sb.check(req_rises = 0, "A8: an IDCODE or IR scan issued a DMI request");
        end procedure;

        -- B: instruction decode and BYPASS
        procedure test_bypass is
        begin
            -- BYPASS captures zero again on every scan
            load_ir(IR_BYPASS);
            swap_dr("0", w1);
            sb.check(w1 = "0", "B1: BYPASS did not capture 0");
            swap_dr("1", w1);
            sb.check(w1 = "0", "B2: BYPASS returned other than its captured 0");

            -- An unsupported opcode selects BYPASS, whose length shows in a long scan
            load_ir(IR_JUNK);
            swap_dr("0", w1);
            sb.check(w1 = "0", "B3: an unsupported IR did not select BYPASS");
            check_dr(x"FFFFFFFF", x"FFFFFFFE", "B4: BYPASS is not a one-bit chain under an unsupported IR");

            -- Test-Logic-Reset selects IDCODE again
            reset_tap;
            check_dr(x"00000000", IDCODE_VAL, "B5: Test-Logic-Reset did not restore IR = IDCODE");
        end procedure;

        -- C: dtmcs, whose reset bits read as zero
        procedure test_dtmcs is
        begin
            load_ir(IR_DTMCS);
            sb.check(cap5 = "00001", "C1: Capture-IR value changed with the loaded IR");
            check_dr(x"00000000", DTMCS_BASE, "C2: dtmcs at reset is not the expected constant");
            sb.check(w32(3 downto 0) = "0001", "C3: dtmcs.version is not 1");
            sb.check(w32(9 downto 4) = "000111", "C4: dtmcs.abits is not 7");
            sb.check(unsigned(w32(14 downto 12)) = IDLE_CYC, "C5: dtmcs.idle does not match IDLE_CYCLES");
            sb.check(w32(11 downto 10) = "00", "C6: dtmcs.dmistat is nonzero at reset");
            sb.check(w32(17 downto 16) = "00", "C7: the dmireset strobes read back nonzero");
        end procedure;

        -- D: DMI write
        procedure test_dmi_write is
            variable n0 : natural;
        begin
            load_ir(IR_DMI);
            slv_rdy_lat <= 0;
            slv_rsp_lat <= 2;
            slv_fail    <= '0';
            slv_rdata   <= x"00000000";
            n0 := req_rises;

            -- The first scan returns an empty result and starts the write
            dmi_scan(OP_WRITE, "0010000", x"DEADBEEF");
            sb.check(rop = RSP_SUCCESS, "D1: the first DMI capture is not op = 0");
            sb.check(rdata = x"00000000", "D2: the first DMI capture is not an empty shadow");
            sb.check(raddr = "0000000", "D3: the first DMI capture has a nonzero address");
            idle(12);

            -- One request with the right content, not sooner than the synchronizer allows
            sb.check(req_rises = n0 + 1, "D4: the DMI write did not raise exactly one request");
            sb.check(slv_req.op = OP_WRITE, "D5: the slave saw the wrong DMI op");
            sb.check(slv_req.addr = "0010000", "D6: the slave saw the wrong DMI address");
            sb.check(slv_req.data = x"DEADBEEF", "D7: the slave saw the wrong DMI write data");
            sb.check(req.valid = '0', "D8: dmi_req_valid is still high after the accept");
            sb.check(req_illegal = 0, "D9: dmi_req_valid was asserted with an illegal op");
            sb.check(
                req_rise_at - upd_at > 2 * MCLK_PERIOD,
                "D10: the request crossed in " & time'image(req_rise_at - upd_at) &
                    ", short of the three mclk edges a 2-flop chain plus edge detect costs");
        end procedure;

        -- E: DMI read, with its address kept in the result
        procedure test_dmi_read is
            variable n0 : natural;
            variable a0 : natural;
        begin
            slv_rdata <= x"0BADF00D";
            a0 := slv_accepts;
            dmi_scan(OP_READ, "1010101");
            sb.check(rop = RSP_SUCCESS, "E1: the write result is not op = ok");
            sb.check(raddr = "0010000", "E2: the write result did not preserve its address");
            sb.check(rdata = x"00000000", "E3: the write result carries unexpected data");
            idle(12);
            sb.check(slv_accepts = a0 + 1, "E4: the DMI read was not accepted");
            sb.check(slv_req.op = OP_READ, "E5: the slave saw the wrong op on the read");
            sb.check(slv_req.addr = "1010101", "E6: the slave saw the wrong read address");

            dmi_scan(OP_NOP);
            sb.check(rop = RSP_SUCCESS, "E7: the read result is not op = ok");
            sb.check(rdata = x"0BADF00D", "E8: the read result did not carry the slave's data");
            sb.check(raddr = "1010101", "E9: the read result did not preserve its address");
            idle(12);

            -- A no-op scan starts no access
            n0 := req_rises;
            a0 := slv_accepts;
            dmi_scan(OP_NOP, "1111111", x"FFFFFFFF");
            idle(12);
            sb.check(req_rises = n0, "E10: a NOP DMI scan raised a request");
            sb.check(slv_accepts = a0, "E11: a NOP DMI scan reached the slave");
            sb.check(rdata = x"0BADF00D", "E12: the NOP capture did not re-read the shadow");
        end procedure;

        -- F: sticky busy, from a scan while an access still runs
        procedure test_sticky_busy is
            variable n0 : natural;
        begin
            slv_rsp_lat <= 400;
            slv_rdata   <= x"55AA55AA";
            n0 := req_rises;
            dmi_scan(OP_READ, "0000011");

            -- Scan again at once, while the slave still holds
            dmi_scan(OP_READ, "0000100");
            sb.check(rop = RSP_BUSY, "F1: a capture during an in-flight transaction is not op = busy");
            sb.check(rdata = x"00000000", "F2: the busy capture is not the literal 3 (data)");
            sb.check(raddr = "0000000", "F3: the busy capture is not the literal 3 (address)");
            sb.check(req_rises = n0 + 1, "F4: the DMI op issued while busy reached the master");

            -- dtmcs reports busy, and new accesses are refused
            load_ir(IR_DTMCS);
            check_dr(x"00000000", DTMCS_BASE or STICKY_BUSY, "F5: dtmcs.dmistat is not sticky BUSY");
            load_ir(IR_DMI);
            n0 := req_rises;
            dmi_scan(OP_WRITE, "0000101", x"11111111");
            idle(12);
            sb.check(req_rises = n0, "F6: a DMI op was accepted while dmistat was sticky");

            -- Let the access finish, then clear the error with dmireset
            slv_rsp_lat <= 2;
            idle(60);
            load_ir(IR_DTMCS);
            check_dr(DMIRESET, DTMCS_BASE or STICKY_BUSY, "F7: the dtmcs read before dmireset lost the sticky flag");
            check_dr(x"00000000", DTMCS_BASE, "F8: dmireset did not clear dtmcs.dmistat");

            -- Accesses work again
            load_ir(IR_DMI);
            slv_rdata <= x"C0FFEE11";
            n0 := req_rises;
            dmi_scan(OP_READ, "0100000");
            idle(20);
            sb.check(req_rises = n0 + 1, "F9: no DMI request after dmireset");
            dmi_scan(OP_NOP);
            sb.check(rop = RSP_SUCCESS, "F10: the post-dmireset read did not complete cleanly");
            sb.check(rdata = x"C0FFEE11", "F11: the post-dmireset read returned the wrong data");
            idle(12);
        end procedure;

        -- G: sticky failed
        procedure test_sticky_failed is
            variable n0 : natural;
        begin
            slv_fail  <= '1';
            slv_rdata <= x"FEEDFACE";
            dmi_scan(OP_READ, "0110011");
            idle(20);
            dmi_scan(OP_NOP);
            sb.check(rop = RSP_FAILED, "G1: the failed transaction did not capture op = failed");
            sb.check(raddr = "0110011", "G2: the failed capture did not preserve its address");
            idle(12);
            load_ir(IR_DTMCS);
            check_dr(x"00000000", DTMCS_BASE or STICKY_FAILED, "G3: dtmcs.dmistat is not sticky FAILED");

            -- A failed access also blocks new ones
            load_ir(IR_DMI);
            slv_fail <= '0';
            n0 := req_rises;
            dmi_scan(OP_WRITE, "0111000", x"22222222");
            idle(12);
            sb.check(req_rises = n0, "G4: a DMI op was accepted while dmistat was sticky FAILED");

            -- dmireset clears the flag but keeps the failed result, which must not set the flag again
            load_ir(IR_DTMCS);
            swap_dr(DMIRESET, w32);
            check_dr(x"00000000", DTMCS_BASE, "G5: dmireset did not clear sticky FAILED");
            load_ir(IR_DMI);
            dmi_scan(OP_NOP);
            sb.check(rop = RSP_FAILED, "G6: dmireset cleared the shadow as well as the flag");
            idle(12);
            load_ir(IR_DTMCS);
            check_dr(x"00000000", DTMCS_BASE, "G7: a capture of a stale failed shadow re-raised dmistat");

            -- dmihardreset clears the result too
            swap_dr(DMIHARDRESET, w32);
            load_ir(IR_DMI);
            dmi_scan(OP_NOP);
            sb.check(rop = RSP_SUCCESS, "G8: dmihardreset did not clear the shadow op");
            sb.check(rdata = x"00000000", "G9: dmihardreset did not clear the shadow data");
            sb.check(raddr = "0000000", "G10: dmihardreset did not clear the shadow address");
            idle(12);

            -- Accesses work after a hard reset
            slv_rdata <= x"A5A5F0F0";
            n0 := req_rises;
            dmi_scan(OP_READ, "1000001");
            idle(20);
            sb.check(req_rises = n0 + 1, "G11: no DMI request after dmihardreset");
            dmi_scan(OP_NOP);
            sb.check(rdata = x"A5A5F0F0", "G12: the post-dmihardreset read returned the wrong data");
            idle(12);
        end procedure;

        -- H: TRSTn while no access runs
        procedure test_idle_trstn(k : natural) is
            constant H : string := "H" & integer'image(k);
            variable n0 : natural := req_rises;
            variable a0 : natural := slv_accepts;
        begin
            -- Reset at a time off both clock grids
            wait for 3 ns;
            trstn <= '0';
            wait for 2 * TCK_PERIOD;
            trstn <= '1';
            wait for 40 * MCLK_PERIOD;
            if STRICT_TRSTN_GUARD then
                sb.check(req_rises = n0, H & "a: trstn manufactured a phantom DMI request while idle");
                sb.check(slv_accepts = a0, H & "b: a phantom transaction reached the slave after an idle trstn");
                sb.check(req_illegal = 0, H & "c: a request was presented with op = 00 after an idle trstn");
            else
                -- At most one request may escape, and it must be empty
                sb.check(req_rises <= n0 + 1, H & "a: more than one request escaped an idle trstn");
                sb.check(slv_accepts <= a0 + 1,
                    H & "b: more than one transaction reached the slave after an idle trstn");
                sb.check(req_illegal <= k, H & "c: more than one unqualified request per idle trstn");
                if req_illegal > 0 then
                    sb.check(ill_req.op = OP_NOP, H & "f: the escaping request carries a live op");
                    sb.check(ill_req.addr = "0000000", H & "g: the escaping request replays a real address");
                    sb.check(ill_req.data = x"00000000", H & "h: the escaping request replays real write data");
                end if;
            end if;

            -- Complete one access, which flips the request toggle
            reset_tap;
            load_ir(IR_DMI);
            slv_rdata <= x"3C3C0F0F";
            n0 := req_rises;
            dmi_scan(OP_READ, "1011011");
            idle(20);
            sb.check(req_rises = n0 + 1, H & "d: the transport is dead after an idle trstn");
            dmi_scan(OP_NOP);
            sb.check(rdata = x"3C3C0F0F", H & "e: the post-trstn read returned the wrong data");
            idle(12);
        end procedure;

        -- I: TRSTn in the middle of a DR scan while an access runs
        procedure test_busy_trstn is
            variable n0   : natural;
            variable a0   : natural;
            variable ill0 : natural;
        begin
            slv_rsp_lat <= 500;
            slv_rdata   <= x"DEAD0000";
            n0   := req_rises;
            a0   := slv_accepts;
            ill0 := req_illegal;
            dmi_scan(OP_WRITE, "1100000", x"87654321");
            idle(8);
            sb.check(req_rises = n0 + 1, "I1: the long transaction was not armed");
            sb.check(slv_accepts = a0 + 1, "I2: the long transaction was not accepted");

            -- Stop part way through Shift-DR
            tck_n('1');
            tck_n('0', 2);
            tck_n('0', 15, tdi => '1');
            n0 := req_rises;
            a0 := slv_accepts;

            -- Reset at a time off both clock grids
            wait for 3 ns;
            trstn <= '0';
            wait for 17 ns;
            sb.check(tdo = '0', "I3: tdo is not forced low by trstn");
            wait for 2 * TCK_PERIOD;
            trstn <= '1';
            wait for 3 * MCLK_PERIOD;

            -- The TAP is back in reset with IDCODE selected
            reset_tap;
            check_dr(x"00000000", IDCODE_VAL, "I4: IR is not IDCODE after an asynchronous trstn");

            -- The late answer is dropped, and no request is made
            slv_rsp_lat <= 2;
            idle(80);
            sb.check(req_rises = n0, "I5: trstn manufactured a phantom DMI request");
            sb.check(slv_accepts = a0, "I6: a phantom transaction reached the slave");
            sb.check(req_illegal = ill0, "I7: trstn mid-transaction presented a request with an illegal op");

            -- TRSTn also clears the error and the result
            load_ir(IR_DTMCS);
            check_dr(x"00000000", DTMCS_BASE, "I8: dtmcs.dmistat survived trstn");
            load_ir(IR_DMI);
            dmi_scan(OP_NOP);
            sb.check(rop = RSP_SUCCESS, "I9: the shadow op survived trstn");
            sb.check(rdata = x"00000000", "I10: the shadow data survived trstn");
            idle(12);

            -- A new access returns its own data, not the late answer
            slv_rdata <= x"1234ABCD";
            n0 := req_rises;
            dmi_scan(OP_READ, "1110000");
            idle(20);
            sb.check(req_rises = n0 + 1, "I11: the transport is dead after trstn");
            dmi_scan(OP_NOP);
            sb.check(rop = RSP_SUCCESS, "I12: the post-trstn read did not complete cleanly");
            sb.check(rdata = x"1234ABCD", "I13: the post-trstn read returned the abandoned data");
            sb.check(raddr = "1110000", "I14: the post-trstn read lost its address");
            idle(12);
        end procedure;

        -- J: slower accept and answer
        procedure test_slow_slave is
            variable n0 : natural;
        begin
            slv_rdy_lat <= 7;
            slv_rsp_lat <= 11;
            slv_rdata   <= x"7777EEEE";
            n0 := req_rises;
            dmi_scan(OP_WRITE, "0001111", x"CAFEBABE");
            idle(24);
            sb.check(req_rises = n0 + 1, "J1: exactly one request was not issued at the wide latency");
            sb.check(slv_req.data = x"CAFEBABE", "J2: the held request payload changed while in flight");
            sb.check(slv_req.addr = "0001111", "J3: the held request address changed while in flight");
            sb.check(
                req_rise_at - upd_at > 2 * MCLK_PERIOD,
                "J3b: the request crossed in " & time'image(req_rise_at - upd_at) &
                    " at the wide latency, short of three mclk edges");
            dmi_scan(OP_NOP);
            sb.check(rop = RSP_SUCCESS, "J4: the wide-latency transaction did not complete");
            sb.check(raddr = "0001111", "J5: the wide-latency result lost its address");
            idle(12);
            slv_rdy_lat <= 0;
            slv_rsp_lat <= 2;
        end procedure;

        -- K: the instance with debug disabled was inert
        procedure test_debug_off is
        begin
            sb.check(off_active = 0, "K1: the ENABLE_DEBUG=false instance was not inert");
            sb.check(tdo_off = '0', "K2: the folded instance drives tdo");
            sb.check(req_off.valid = '0', "K3: the folded instance drives dmi_req_valid");
            sb.check(req_off.op = "00", "K4: the folded instance drives dmi_req_op");
            sb.check(req_off.addr = "0000000", "K5: the folded instance drives dmi_req_addr");
            sb.check(req_off.data = x"00000000", "K6: the folded instance drives dmi_req_data");
        end procedure;

        -- === Random sessions that wait for results ===
        -- Clears all state after a reset or an abandoned access
        procedure clean_start is
        begin
            reset_tap;
            settle;
            load_ir(IR_DTMCS);
            swap_dr(DMIHARDRESET, w32);
            swap_dr(x"00000000", w32);
            ok(w32 = DTMCS_BASE, "dmihardreset clears dmistat");
            load_ir(IR_DMI);
            known     := true;
            failed    := false;
            sent      := slv_accepts;
            last_op   := "00";
            last_addr := (others => '0');
            last_data := (others => '0');
        end procedure;

        -- After busy or failed, clears the error; the last result stays
        procedure clear_error(busy : boolean) is
        begin
            settle;
            ok(slv_accepts = sent, "a refused request does not reach the slave");
            load_ir(IR_DTMCS);
            swap_dr(DMIRESET, w32);
            if busy then
                ok(w32 = (DTMCS_BASE or STICKY_BUSY) or (failed and w32 = (DTMCS_BASE or STICKY_FAILED)),
                    "dmistat after busy");
            else
                ok(w32 = (DTMCS_BASE or STICKY_FAILED), "dmistat is failed");
            end if;
            swap_dr(x"00000000", w32);
            ok(w32 = DTMCS_BASE, "dmireset clears dmistat");
            load_ir(IR_DMI);
            known  := true;
            failed := false;
        end procedure;

        -- One access, whose request must reach the slave once unless the last one still runs
        procedure access_dmi is
            variable op   : std_logic_vector(1 downto 0) := OP_READ;
            variable addr : std_logic_vector(6 downto 0);
            variable data : std_logic_vector(31 downto 0);
            variable busy : boolean;
        begin
            if rand.int(0, 1) = 1 then
                op := OP_WRITE;
            end if;
            addr := rbits(7);
            data := rbits(32);
            dmi_scan(op, addr, data);
            busy := rop = RSP_BUSY;
            if known then
                ok(rop = last_op and raddr = last_addr and rdata = last_data,
                    "a settled scan returns the last result");
            elsif not busy then
                ok(rop = last_op and raddr = last_addr and rdata = last_data,
                    "a scan returns the last result or busy");
            end if;
            if busy or failed then
                clear_error(busy);
                return;
            end if;
            sent      := sent + 1;
            failed    := slv_fail = '1';
            last_op   := slv_fail & '0';
            last_addr := addr;
            last_data := slv_rdata;
            known     := rand.int(0, 1) = 1;

            -- Check the request after some of the accesses
            if known then
                settle;
                ok(slv_accepts = sent and slv_req.op = op and slv_req.addr = addr and slv_req.data = data,
                    "the request arrives unchanged");
            end if;
        end procedure;

        -- Changes the slave settings, only while it is idle
        procedure random_slave is
        begin
            slv_rdy_lat <= rand.int(0, 6);
            slv_rsp_lat <= rand.int(0, 1) * rand.int(0, 300);
            slv_rdata   <= rbits(32);
            slv_fail    <= to_sl(rand.int(0, 5) = 0);
            wait for 0 ns;
        end procedure;

        -- Leaves a DR scan at a random bit and a random time
        procedure stop_in_scan is
        begin
            tck_n('1');
            for i in 1 to rand.int(0, 42) loop
                tck_n('0', tdi => rbits(1)(0));
            end loop;
            wait for rand.int(0, 20000) * 1 ps;
        end procedure;

        -- TRSTn in a scan, with or without a running access
        procedure trstn_in_scan is
            variable a0 : natural;
            variable n0 : natural;
        begin
            load_ir(IR_DTMCS);
            swap_dr(DMIRESET, w32);
            load_ir(IR_DMI);
            if rand.int(0, 1) = 1 then
                dmi_scan(OP_READ, rbits(7), rbits(32));
                idle(rand.int(0, 4));
            end if;
            a0 := slv_accepts;
            n0 := req_rises;
            stop_in_scan;
            trstn <= '0';
            wait for 4 * MCLK_PERIOD + rand.int(0, 60000) * 1 ps;
            ok(tdo = '0', "tdo is low in TRSTn");
            trstn <= '1';
            wait for (slv_rdy_lat + slv_rsp_lat + 12) * MCLK_PERIOD;
            ok(req_rises <= n0 + 1 and slv_accepts <= a0 + 1, "TRSTn makes no request");
            ok(req.valid = '0', "no request is left");
            reset_tap;
            swap_dr(x"00000000", w32);
            ok(w32 = IDCODE_VAL, "IDCODE after TRSTn");
            load_ir(IR_DTMCS);
            swap_dr(x"00000000", w32);
            ok(w32 = DTMCS_BASE, "dtmcs after TRSTn");
        end procedure;

        -- System reset in a scan
        procedure resetn_in_scan is
        begin
            stop_in_scan;
            resetn <= '0';
            wait for 3 * MCLK_PERIOD + rand.int(0, 20000) * 1 ps;
            resetn <= '1';
            wait for 20 * MCLK_PERIOD;
            ok(req_rises = 0, "resetn makes no request");
        end procedure;

        -- L: random sessions, with resets in the middle of a scan
        procedure test_random_sessions is
            constant ERR0 : natural := sb.errors;
        begin
            pauses := true;
            for it in 1 to ITERS loop
                case_v := it;

                -- Random TCK rate, from much faster to much slower than the bus clock
                case rand.int(0, 2) is
                    when 0      => tck_half := rand.int(1, 20) * 1 ns + rand.int(0, 9) * 100 ps;
                    when 1      => tck_half := rand.int(5, 6) * 1 ns;
                    when others => tck_half := rand.int(20, 200) * 1 ns;
                end case;
                clean_start;
                for n in 1 to rand.int(1, 8) loop
                    if known then
                        random_slave;
                    end if;
                    access_dmi;
                    idle(rand.int(0, 10));
                end loop;
                settle;

                -- End with a random walk, TRSTn in a scan, or resetn in a scan
                case rand.int(0, 3) is
                    when 0 =>
                        for i in 1 to rand.int(1, 300) loop
                            tck_n(rbits(1)(0), 1, rbits(1)(0));
                        end loop;
                    when 1 | 2 =>
                        trstn_in_scan;
                    when others =>
                        resetn_in_scan;
                end case;
                exit when sb.errors > ERR0 + 20;
            end loop;
            sb.check(ref_errs = 0, "L: " & integer'image(ref_errs) & " tdo bits differ from the reference TAP");
        end procedure;

        -- === Random sessions that do not wait ===
        -- One scan, which returns the last result or busy and then starts a new access
        procedure try_dmi(op : std_logic_vector(1 downto 0)) is
            variable addr : std_logic_vector(6 downto 0)  := rbits(7);
            variable data : std_logic_vector(31 downto 0) := rbits(32);
        begin
            dmi_scan(op, addr, data);
            if refused then
                ok(rop = RSP_BUSY, "busy is sticky");
            end if;
            refused := rop = RSP_BUSY;
            if refused then
                return;
            end if;
            if empty then
                ok(rop = RSP_SUCCESS and raddr = "0000000" and rdata = x"00000000",
                    "a hard reset leaves an empty result");
            else
                ok(rop = RSP_SUCCESS and raddr = last_addr and rdata = last_data,
                    "a scan returns its own request's result");
            end if;
            if op /= OP_NOP then
                sent      := sent + 1;
                hash      := mix(hash, addr & data & op);
                last_addr := addr;
                last_data := not data;
                empty     := false;
            end if;
        end procedure;

        -- Writes a reset bit of dtmcs
        procedure strobe(bits : std_logic_vector(31 downto 0)) is
        begin
            load_ir(IR_DTMCS);
            swap_dr(bits, w32);
            ok(refused = (w32(11 downto 10) = "11"), "dmistat is busy exactly after a busy scan");
            swap_dr(x"00000000", w32);
            ok(w32 = DTMCS_BASE, "either strobe clears dmistat");
            load_ir(IR_DMI);
            refused := false;
            empty   := empty or bits = DMIHARDRESET;
        end procedure;

        -- Checks that the slave saw exactly the accepted requests, in order
        procedure audit is
        begin
            settle;
            ok(slv_accepts = sent,
                "the slave saw " & integer'image(slv_accepts) & " requests of " & integer'image(sent));
            ok(slv_hash = hash, "the slave saw other requests");
            sent := slv_accepts;
            hash := slv_hash;
        end procedure;

        -- Scans, short waits and strobes in random order
        procedure random_scans is
        begin
            for n in 1 to rand.int(1, 12) loop
                case rand.int(0, 7) is
                    when 0      => try_dmi(OP_NOP);
                    when 1 | 2  => try_dmi(OP_READ);
                    when others => try_dmi(OP_WRITE);
                end case;
                idle(rand.int(0, 1) * rand.int(0, 30));
                if refused or rand.int(0, 5) = 0 then
                    if rand.int(0, 3) = 0 then
                        strobe(DMIHARDRESET);
                    else
                        strobe(DMIRESET);
                    end if;
                    idle(rand.int(0, 1) * rand.int(0, 30));
                end if;
            end loop;
            audit;
        end procedure;

        -- Writes and polls with no-ops as OpenOCD does, waiting longer after each busy
        procedure openocd_loop is
        begin
            strobe(DMIRESET);
            try_dmi(OP_WRITE);
            for i in 1 to 400 loop
                idle(i);
                try_dmi(OP_NOP);
                exit when not refused;
                strobe(DMIRESET);
            end loop;
            ok(not refused, "the OpenOCD loop ends");
            audit;
        end procedure;

        -- Starts an access that the slave holds for a long time
        procedure park is
            variable a0 : natural;
        begin
            slv_rsp_lat <= 300;
            wait for 0 ns;
            a0 := slv_accepts;
            try_dmi(OP_WRITE);
            for i in 1 to 40 loop
                exit when slv_accepts /= a0;
                wait for MCLK_PERIOD;
            end loop;
            ok(slv_accepts = a0 + 1, "the parked write reaches the slave");
        end procedure;

        -- TRSTn during an access drops only the result
        procedure trstn_in_access is
        begin
            park;
            trstn <= '0';
            wait for 4 * MCLK_PERIOD + rand.int(0, 20000) * 1 ps;
            trstn <= '1';
            reset_tap;
            load_ir(IR_DMI);
            refused := false;
            empty   := true;
            try_dmi(OP_WRITE);
            audit;
        end procedure;

        -- System reset during an access makes it fail
        procedure resetn_in_access is
            variable a0 : natural;
        begin
            park;
            resetn <= '0';
            wait for 3 * MCLK_PERIOD + rand.int(0, 20000) * 1 ps;
            resetn <= '1';
            settle;
            load_ir(IR_DTMCS);
            swap_dr(DMIRESET, w32);
            ok(w32 = (DTMCS_BASE or STICKY_FAILED), "a transaction lost to resetn reads failed");
            load_ir(IR_DMI);
            a0 := slv_accepts;
            dmi_scan(OP_WRITE, rbits(7), rbits(32));
            settle;
            ok(slv_accepts = a0 + 1, "the next write after resetn arrives");
        end procedure;

        -- M: strobes and resets while an access runs, without waiting for it
        procedure test_no_wait_sessions is
            constant ERR0 : natural := sb.errors;
        begin
            slv_fail <= '0';
            slv_echo <= '1';
            for it in 1 to ITERS / 2 loop
                case_v := it;
                case rand.int(0, 2) is
                    when 0      => tck_half := rand.int(1, 4) * 1 ns + rand.int(0, 9) * 100 ps;
                    when 1      => tck_half := rand.int(4, 7) * 1 ns + rand.int(0, 9) * 100 ps;
                    when others => tck_half := rand.int(20, 100) * 1 ns;
                end case;
                clean_start;
                hash    := slv_hash;
                empty   := true;
                refused := false;
                slv_rdy_lat <= rand.int(0, 6);
                slv_rsp_lat <= rand.int(0, 1) * rand.int(0, 400);
                wait for 0 ns;
                random_scans;
                openocd_loop;
                case rand.int(0, 3) is
                    when 0      => trstn_in_access;
                    when 1      => resetn_in_access;
                    when others => null;
                end case;
                exit when sb.errors > ERR0 + 20;
            end loop;
        end procedure;

    begin
        rand.seed(SEED, 2203);
        report "jtag_dtm_tb: stress seed " & integer'image(SEED) severity note;
        test_idcode;
        test_bypass;
        test_dtmcs;
        test_dmi_write;
        test_dmi_read;
        test_sticky_busy;
        test_sticky_failed;

        -- Twice, so that the request toggle is high in one of them
        test_idle_trstn(1);
        test_idle_trstn(2);
        test_busy_trstn;
        test_slow_slave;
        test_debug_off;
        test_random_sessions;
        test_no_wait_sessions;
        idle(4);
        sb.finish("JTAG_DTM_TB");
        wait;
    end process;

end architecture;
