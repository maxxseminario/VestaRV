-- VestaRV: register conformance testbench of the debug module
-- Checks status, hart select and command registers through the debug port of the chip
-- Resume, register access and program buffer need code in the image, so are not tested

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.periph_tb_pkg.all;
use work.dbg_bfm_pkg.all;

entity dbg_dmi_tb is
    generic (
        -- Any image that boots will do
        TEST_FILE : string(1 to 29) := "../rcf/xxxrv32ui-p-simple.rcf";

        -- Harts in the chip
        NHARTS_G : integer := 4
    );
end entity;

architecture sim of dbg_dmi_tb is

    -- === Constants ===
    constant CLK_PERIOD : time := (0.5 sec) / 24000000 * 2;

    -- Not a register, so an access must fail
    constant A_UNIMPL : natural := 16#1A#;

    -- Clears the error of abstractcs
    constant CLEAR_CMDERR : std_logic_vector(31 downto 0) := x"00000700";

    -- Empty word
    constant ZERO : std_logic_vector(31 downto 0) := x"00000000";

    -- Limits on each transfer and each poll, so that a dead port cannot hang the run
    constant N_XACT : natural := 400;
    constant N_HALT : natural := 400;
    constant N_BUSY : natural := 200;

    -- === Signals ===
    shared variable sb : scoreboard;

    signal mclk      : std_logic;
    signal resetn    : std_logic := '0';
    signal boot_seen : std_logic;
    signal dmi_req   : dmi_req_t := DMI_REQ_IDLE;
    signal dmi_rsp   : dmi_rsp_t;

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
            dmi_rsp   => dmi_rsp
        );

    -- === Tests ===
    -- Ends a run that hangs
    time_limit("DBG_DMI_TB", 60 ms);

    -- Boots the chip, then runs all checks
    stim_proc : process

        -- Last read data and response
        variable d   : std_logic_vector(31 downto 0);
        variable rop : std_logic_vector(1 downto 0);

        -- Read one register into d and rop
        procedure rd(addr : natural) is
        begin
            dmi_access(mclk, dmi_req, dmi_rsp, OP_READ, addr, ZERO, rop, d, N_XACT);
        end procedure;

        -- Write one register
        procedure wr(
            addr : natural;
            data : std_logic_vector(31 downto 0)) is
            variable q : std_logic_vector(31 downto 0);
        begin
            dmi_access(mclk, dmi_req, dmi_rsp, OP_WRITE, addr, data, rop, q, N_XACT);
        end procedure;

        -- Select a hart, and read its status
        procedure read_status(
            hart : natural;
            bits : std_logic_vector(31 downto 0) := ZERO) is
        begin
            wr(A_DMCONTROL, dmcontrol_word(hart, bits));
            rd(A_DMSTATUS);
        end procedure;

        -- Start a command and wait until it ends, leaving its status in d
        procedure run_command(cmd : std_logic_vector(31 downto 0)) is
        begin
            wr(A_COMMAND, cmd);
            for i in 0 to N_BUSY loop
                rd(A_ABSTRACTCS);
                exit when d(CMD_BUSY) = '0';
            end loop;
        end procedure;

        -- C0a: the chip booted, which does not depend on the debug module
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

            for i in 0 to 400 loop
                exit when boot_seen = '1';
                wait for 50 us;
            end loop;
            sb.check_bit("C0a: the chip booted from its flash", boot_seen, '1');
        end procedure;

        -- C0 to C4: status with hart 0 selected
        procedure test_status is
        begin
            read_status(0);
            sb.check_slv("C0: dmstatus read succeeds", rop, RSP_SUCCESS);
            sb.check_slv("C1: dmstatus.version = 3 (debug spec 1.0)", d(3 downto 0), x"3");
            sb.check_bit("C2: dmstatus.authenticated = 1", d(7), '1');
            sb.check_bit("C3: dmstatus.hasresethaltreq = 1", d(5), '1');
            sb.check_bit("C4: dmstatus.impebreak = 1", d(22), '1');
        end procedure;

        -- C5: all fields are zero on purpose, because no data address can be shown here
        procedure test_hartinfo is
        begin
            rd(A_HARTINFO);
            sb.check_slv("C5a: hartinfo read succeeds", rop, RSP_SUCCESS);
            sb.check_slv("C5b: hartinfo.dataaddr = 0", d(11 downto 0), x"000");
            sb.check_bit("C5c: hartinfo.dataaccess = 0", d(16), '0');
            sb.check_slv("C5d: hartinfo.datasize = 0", d(15 downto 12), x"0");
            sb.check_slv("C5e: hartinfo.nscratch = 0", d(23 downto 20), x"0");
        end procedure;

        -- C6: command status before any command
        procedure test_command_status is
        begin
            rd(A_ABSTRACTCS);
            sb.check_slv("C6a: abstractcs read succeeds", rop, RSP_SUCCESS);
            sb.check_slv("C6b: abstractcs.progbufsize = 2", d(28 downto 24), "00010");
            sb.check_slv("C6c: abstractcs.datacount = 1", d(3 downto 0), x"1");
            sb.check_bit("C6d: abstractcs.busy = 0 before any command", d(CMD_BUSY), '0');
            sb.check_slv("C6e: abstractcs.cmderr = 0 before any command", d(CMDERR), CMDERR_NONE);
        end procedure;

        -- C7: the low hart-select field keeps all its bits, whatever the number of harts
        procedure test_control_fields is
        begin
            wr(A_DMCONTROL, x"03FFFFC1");
            rd(A_DMCONTROL);
            sb.check_slv("C7a: hartsello stores all ten bits", d(25 downto 16), "1111111111");
            sb.check_slv("C7b: hartselhi reads zero", d(15 downto 6), "0000000000");
            sb.check_bit("C7c: ndmreset reads zero", d(1), '0');
            sb.check_bit("C7d: hartreset reads zero", d(29), '0');
            sb.check_bit("C7e: hasel reads zero", d(26), '0');
        end procedure;

        -- C8: a hart that does not exist; one just out of range shows a masked select
        procedure test_missing_hart is
            variable control : std_logic_vector(31 downto 0);
        begin
            wr(A_DMCONTROL, dmcontrol_word(NHARTS_G + 1));
            rd(A_DMCONTROL);
            control := d;
            rd(A_DMSTATUS);
            sb.check_true("C8a: hartsel = NHARTS+1 reads back unmasked and sets both nonexistent bits",
                          d(NONEXISTENT) = "11"
                          and unsigned(control(25 downto 16)) = NHARTS_G + 1);
            sb.check_slv("C8b: it is not halted, so the select did not clamp", d(HALTED), "00");
            sb.check_slv("C8c: it is not running either", d(RUNNING), "00");
            read_status(NHARTS_G - 1);
            sb.check_slv("C8d: hartsel = NHARTS-1 exists", d(NONEXISTENT), "00");
        end procedure;

        -- C9 to C11: halt summaries and an address without a register
        procedure test_halt_summaries is
        begin
            wr(A_DMCONTROL, dmcontrol_word(0));
            rd(A_HALTSUM0);
            sb.check_slv("C9a: haltsum0 read succeeds", rop, RSP_SUCCESS);
            sb.check_slv("C9b: haltsum0 = 0 with nothing halted", d, ZERO);
            rd(A_HALTSUM1);
            sb.check_slv("C10a: haltsum1 read succeeds", rop, RSP_SUCCESS);
            sb.check_slv("C10b: haltsum1 reads zero", d, ZERO);
            rd(A_UNIMPL);
            sb.check_slv("C11: an address without a register fails", rop, RSP_FAILED);
        end procedure;

        -- C12: data register, with two values, so that a constant cannot pass
        procedure test_data_register is
        begin
            wr(A_DATA0, x"5EED0D2A");
            rd(A_DATA0);
            sb.check_true("C12a: data0 keeps a written value", rop = RSP_SUCCESS and d = x"5EED0D2A");
            wr(A_DATA0, x"A5A5F00D");
            rd(A_DATA0);
            sb.check_slv("C12b: data0 keeps a second value", d, x"A5A5F00D");
        end procedure;

        -- C13: a command to a running hart sets an error, which only writing ones clears
        procedure test_command_error is
        begin
            wr(A_DMCONTROL, dmcontrol_word(1));
            run_command(x"00221008");
            sb.check_slv("C13a: a command to a running hart sets cmderr", d(CMDERR), CMDERR_HALTRESUME);
            wr(A_ABSTRACTCS, ZERO);
            rd(A_ABSTRACTCS);
            sb.check_slv("C13b: writing zeros to cmderr leaves it set", d(CMDERR), CMDERR_HALTRESUME);
            wr(A_ABSTRACTCS, CLEAR_CMDERR);
            rd(A_ABSTRACTCS);
            sb.check_slv("C13c: writing ones to cmderr clears it", d(CMDERR), CMDERR_NONE);
        end procedure;

        -- C14: only the bits of existing data and program buffer words can be set
        procedure test_abstractauto is
        begin
            rd(A_ABSTRACTAUTO);
            sb.check_true("C14a: abstractauto reads zero at first", rop = RSP_SUCCESS and d = ZERO);
            wr(A_ABSTRACTAUTO, x"FFFFFFFF");
            rd(A_ABSTRACTAUTO);
            sb.check_slv("C14b: abstractauto keeps only the bits of existing words", d, x"00030001");
            wr(A_ABSTRACTAUTO, x"00020000");
            rd(A_ABSTRACTAUTO);
            sb.check_slv("C14c: the two program buffer bits are separate", d, x"00020000");

            -- Turn this off, or each later data access would start a command
            wr(A_ABSTRACTAUTO, ZERO);
            rd(A_ABSTRACTAUTO);
            sb.check_slv("C14d: abstractauto clears again", d, ZERO);
        end procedure;

        -- C15: halt groups
        procedure test_halt_group is
        begin
            rd(A_DMCS2);
            sb.check_slv("C15a: dmcs2.group resets to 0", d(6 downto 2), "00000");

            -- The group is stored only with its write bit set
            wr(A_DMCS2, x"0000007E");
            rd(A_DMCS2);
            sb.check_slv("C15b: dmcs2.group keeps three bits", d(6 downto 2), "00111");
            sb.check_bit("C15c: dmcs2.hgselect stays 0", d(0), '0');

            -- Back to group 0
            wr(A_DMCS2, x"00000002");
            wr(A_DMCS2, ZERO);
        end procedure;

        -- C16 to C20: halt one hart, which shows that the zeros above are real
        procedure test_halt is
        begin
            read_status(1);
            sb.check_slv("C16: hart 1 runs before the halt request", d(RUNNING), "11");

            wr(A_DMCONTROL, dmcontrol_word(1, DM_HALT));
            for i in 0 to N_HALT loop
                rd(A_DMSTATUS);
                exit when d(HALTED'high) = '1';
                wait for 2 us;
            end loop;
            sb.check_bit("C17a: the halt request halts hart 1 (allhalted)", d(HALTED'high), '1');
            sb.check_bit("C17b: anyhalted is set too", d(HALTED'low), '1');
            sb.check_slv("C17c: hart 1 no longer runs", d(RUNNING), "00");

            -- Drop the halt request, as a debugger does
            read_status(1);
            sb.check_bit("C18: hart 1 stays halted after the request is dropped", d(HALTED'high), '1');
            rd(A_HALTSUM0);
            sb.check_slv("C19: haltsum0 shows only hart 1", d, x"00000002");
            read_status(2);
            sb.check_true("C20: hart 2 still runs",
                          d(HALTED'high) = '0' and d(RUNNING'high) = '1');
        end procedure;

        -- C21 and C22: unsupported commands to the halted hart
        procedure test_unsupported_commands is
        begin
            wr(A_DMCONTROL, dmcontrol_word(1));
            run_command(x"02201000");
            sb.check_slv("C21: a memory access command is not supported", d(CMDERR), CMDERR_NOTSUP);
            wr(A_ABSTRACTCS, CLEAR_CMDERR);
            run_command(x"00321008");
            sb.check_slv("C22: a 64-bit register access is not supported", d(CMDERR), CMDERR_NOTSUP);
            wr(A_ABSTRACTCS, CLEAR_CMDERR);
        end procedure;

    begin
        report "=== dbg_dmi_tb start ===" severity note;

        test_boot;
        test_status;
        test_hartinfo;
        test_command_status;
        test_control_fields;
        test_missing_hart;
        test_halt_summaries;
        test_data_register;
        test_command_error;
        test_abstractauto;
        test_halt_group;
        test_halt;
        test_unsupported_commands;

        -- The hart stays halted, because a resume needs code in the image
        wait for 20 us;
        sb.finish("DBG_DMI_TB");
        wait;
    end process;

end architecture;
