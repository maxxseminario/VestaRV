-- VestaRV: JTAG TAP testbench
-- Checks the TAP of the whole chip, first during system reset and then after boot

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.periph_tb_pkg.all;
use work.dbg_bfm_pkg.all;

entity dbg_tap_tb is
    generic (
        -- Any image that boots will do
        TEST_FILE : string(1 to 29) := "../rcf/xxxrv32ui-p-simple.rcf";

        -- Harts in the chip, which also selects the expected IDCODE
        NHARTS_G : integer := 4
    );
end entity;

architecture sim of dbg_tap_tb is

    -- === Constants ===
    constant CLK_PERIOD : time := (0.5 sec) / 24000000 * 2;

    -- Half a TCK period, independent of the system clock
    constant TCK_HALF : time := 70 ns;

    -- Not a register, so an access must fail
    constant A_UNIMPL : natural := 16#1A#;

    -- Empty word
    constant ZERO : std_logic_vector(31 downto 0) := x"00000000";

    -- Limits on every wait
    constant N_XACT  : natural := 400;
    constant N_IDLE  : natural := 16;
    constant N_RETRY : natural := 8;

    -- Part number of each chip
    function partnum return std_logic_vector is
    begin
        if NHARTS_G = 18 then
            return x"A265";
        end if;
        return x"CA57";
    end function;

    constant IDCODE : std_logic_vector(31 downto 0) := x"1" & partnum & x"EEF";

    -- === Signals ===
    shared variable sb : scoreboard;

    signal mclk      : std_logic;
    signal resetn    : std_logic := '0';
    signal boot_seen : std_logic;
    signal dmi_req   : dmi_req_t := DMI_REQ_IDLE;
    signal dmi_rsp   : dmi_rsp_t;
    signal jtag      : jtag_t := JTAG_IDLE;
    signal trstn     : std_logic := '0';
    signal tdo       : std_logic;

begin

    -- === Chip and board ===
    board : entity work.dbg_board
        generic map (
            TEST_FILE => TEST_FILE
        )
        port map (
            mclk      => mclk,
            resetn    => resetn,
            boot_seen => boot_seen,
            dmi_req   => dmi_req,
            dmi_rsp   => dmi_rsp,
            jtag      => jtag,
            trstn     => trstn,
            tdo       => tdo
        );

    -- === Tests ===
    -- Ends a run that hangs
    time_limit("DBG_TAP_TB", 60 ms);

    -- Runs every check in order
    stim_proc : process

        -- Last read data and response
        variable d   : std_logic_vector(31 downto 0);
        variable rop : std_logic_vector(1 downto 0);

        -- Load the instruction register
        procedure load_ir(v : std_logic_vector(4 downto 0)) is
            variable q : std_logic_vector(4 downto 0);
        begin
            scan_ir(jtag, tdo, TCK_HALF, v, q);
        end procedure;

        -- Scan the selected 32-bit register, leaving the old value in d
        procedure scan_word(v : std_logic_vector(31 downto 0)) is
        begin
            scan_dr(jtag, tdo, TCK_HALF, v, d);
        end procedure;

        -- Scan the DMI register, leaving the last response in d and rop
        procedure scan_dmi(
            op   : std_logic_vector(1 downto 0);
            addr : natural;
            data : std_logic_vector(31 downto 0)) is
            variable q : std_logic_vector(40 downto 0);
        begin
            scan_dr(jtag, tdo, TCK_HALF, std_logic_vector(to_unsigned(addr, 7)) & data & op, q);
            d   := q(33 downto 2);
            rop := q(1 downto 0);
        end procedure;

        -- Clear the kept DMI error
        procedure clear_dmi_error is
            variable q : std_logic_vector(31 downto 0);
        begin
            load_ir(IR_DTMCS);
            scan_dr(jtag, tdo, TCK_HALF, DMIRESET, q);
        end procedure;

        -- One access through the TAP; a refused request is sent again, a limited number of times
        procedure tap_dmi(
            op   : std_logic_vector(1 downto 0);
            addr : natural;
            data : std_logic_vector(31 downto 0) := ZERO) is
            variable taken : boolean := false;
        begin
            for i in 1 to N_RETRY loop
                load_ir(IR_DMI);
                if not taken then
                    scan_dmi(op, addr, data);
                    taken := rop /= RSP_BUSY;
                end if;
                tck_run(jtag, TCK_HALF, '0', N_IDLE);
                scan_dmi(OP_NOP, 0, ZERO);
                exit when rop = RSP_SUCCESS;
                clear_dmi_error;
                exit when rop /= RSP_BUSY;
            end loop;
        end procedure;

        -- One access on the raw DMI port
        procedure raw_dmi(
            op   : std_logic_vector(1 downto 0);
            addr : natural;
            data : std_logic_vector(31 downto 0) := ZERO) is
        begin
            dmi_access(mclk, dmi_req, dmi_rsp, op, addr, data, rop, d, N_XACT);
        end procedure;

        -- J1 to J4: the TAP works while the chip is in system reset
        procedure test_tap_in_reset is
        begin
            wait for 30 * CLK_PERIOD;
            trstn <= '1';
            wait for 10 * CLK_PERIOD;

            -- IDCODE is selected after reset
            tap_reset(jtag, TCK_HALF);
            scan_word(ZERO);
            sb.check_slv("J1: IDCODE is right with the chip in system reset", d, IDCODE);
            sb.check_bit("J2: IDCODE bit 0 = 1", d(0), '1');
            sb.check_slv("J3a: IDCODE version = 1", d(31 downto 28), x"1");
            sb.check_slv("J3b: IDCODE manufacturer = 0x777", d(11 downto 1), "11101110111");
            sb.check_slv("J3c: IDCODE part number", d(27 downto 12), partnum);

            load_ir(IR_DTMCS);
            scan_word(ZERO);
            sb.check_slv("J4a: dtmcs.version = 1, still in system reset", d(3 downto 0), x"1");
            sb.check_slv("J4b: dtmcs.abits = 7, still in system reset", d(9 downto 4), "000111");
            sb.check_slv("J4c: dtmcs.dmistat = 0 at rest", d(11 downto 10), "00");
        end procedure;

        -- J5: the chip boots, and the system reset leaves the TAP alone
        procedure test_boot is
        begin
            -- The flash model needs the second reset pulse
            resetn <= '0';
            wait for 40 * CLK_PERIOD;
            resetn <= '1';
            wait for 200 * CLK_PERIOD;
            resetn <= '0';
            wait for 4 * CLK_PERIOD;
            resetn <= '1';

            for i in 1 to 400 loop
                exit when boot_seen = '1';
                wait for 50 us;
            end loop;
            sb.check_bit("J5a: the chip booted from its flash", boot_seen, '1');

            tap_reset(jtag, TCK_HALF);
            scan_word(ZERO);
            sb.check_slv("J5b: IDCODE is still right after the system reset", d, IDCODE);

            -- Let the tiles park
            wait for 2 ms;
        end procedure;

        -- J6 to J8: register reads through the TAP
        procedure test_tap_access is
        begin
            tap_dmi(OP_READ, A_DMSTATUS);
            sb.check_slv("J6a: a dmstatus read over the TAP succeeds", rop, RSP_SUCCESS);
            sb.check_slv("J6b: dmstatus.version = 3 over the TAP", d(3 downto 0), x"3");

            -- The data register address does not fit hartinfo, so every field must read zero
            tap_dmi(OP_READ, A_HARTINFO);
            sb.check_true("J7: hartinfo reads zero over the TAP", rop = RSP_SUCCESS and d = ZERO);

            tap_dmi(OP_READ, A_UNIMPL);
            sb.check_slv("J8: an address without a register fails over the TAP", rop, RSP_FAILED);
        end procedure;

        -- J9 to J11: the raw port reaches the same debug module, with the TAP idle
        procedure test_raw_port is
        begin
            raw_dmi(OP_READ, A_DMSTATUS);
            sb.check_true("J9: the raw DMI port reaches the debug module too",
                          rop = RSP_SUCCESS and d(3 downto 0) = x"3");

            -- A write on one port is read back on the other
            raw_dmi(OP_WRITE, A_DATA0, x"5EED0D3A");
            tap_dmi(OP_READ, A_DATA0);
            sb.check_true("J10: a raw write is read back over the TAP",
                          rop = RSP_SUCCESS and d = x"5EED0D3A");
            tap_dmi(OP_WRITE, A_DATA0, x"0D3A5EED");
            raw_dmi(OP_READ, A_DATA0);
            sb.check_true("J11: a TAP write is read back over the raw port",
                          rop = RSP_SUCCESS and d = x"0D3A5EED");
        end procedure;

        -- J12: a failed access is kept in dtmcs and blocks new requests until it is cleared
        procedure test_kept_error is
        begin
            tap_dmi(OP_WRITE, A_DATA0, x"5AFE0D3A");
            load_ir(IR_DMI);
            scan_dmi(OP_READ, A_UNIMPL, ZERO);
            tck_run(jtag, TCK_HALF, '0', N_IDLE);
            load_ir(IR_DTMCS);
            scan_word(ZERO);
            sb.check_slv("J12a: dtmcs.dmistat = 2 after a failed access", d(11 downto 10), "10");

            -- This write must be ignored
            load_ir(IR_DMI);
            scan_dmi(OP_WRITE, A_DATA0, x"0BAD0BAD");
            tck_run(jtag, TCK_HALF, '0', N_IDLE);
            clear_dmi_error;
            scan_word(ZERO);
            sb.check_slv("J12b: dmireset clears dmistat", d(11 downto 10), "00");
            tap_dmi(OP_READ, A_DATA0);
            sb.check_true("J12c: a request after the failed access is ignored",
                          rop = RSP_SUCCESS and d = x"5AFE0D3A");
        end procedure;

    begin
        report "=== dbg_tap_tb start ===" severity note;

        test_tap_in_reset;
        test_boot;
        test_tap_access;
        test_raw_port;
        test_kept_error;

        sb.finish("DBG_TAP_TB");
        wait;
    end process;

end architecture;
