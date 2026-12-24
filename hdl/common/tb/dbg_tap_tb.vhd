-- VestaRV: JTAG TAP testbench
-- Checks the TAP of the whole chip, first during system reset and then after boot
-- The ports are connected by name, so a missing debug port stops elaboration

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

library work;
use work.constants.all;
use work.MemoryMap.all;

entity dbg_tap_tb is
    generic (
        -- Any boot image, as the checks do not depend on the program
        TEST_FILE : string(1 to 29) := "../rcf/xxxrv32ui-p-simple.rcf";

        -- Number of harts, which also selects the expected IDCODE
        NHARTS_G  : integer := 4
    );
end entity;

architecture sim of dbg_tap_tb is

    -- === Constants ===
    -- Clock periods
    constant clk_hfxt_delay  : time := (0.5 sec) / 24000000;
    constant clk_lfxt_delay  : time := (0.5 sec) / 32768;
    constant clk_hfxt_period : time := clk_hfxt_delay * 2;
    constant clk_lfxt_period : time := clk_lfxt_delay * 2;

    -- TCK timing, independent of the system clock
    constant tck_setup : time := 20 ns;
    constant tck_half  : time := 60 ns;

    -- Debug module register addresses
    constant A_DATA0      : integer := 16#04#;
    constant A_DMCONTROL  : integer := 16#10#;
    constant A_DMSTATUS   : integer := 16#11#;
    constant A_HARTINFO   : integer := 16#12#;
    constant A_UNIMPL     : integer := 16#1A#;

    -- Instruction codes and length of the DMI register
    constant IR_IDCODE : std_logic_vector(4 downto 0) := "00001";
    constant IR_DTMCS  : std_logic_vector(4 downto 0) := "10000";
    constant IR_DMI    : std_logic_vector(4 downto 0) := "10001";
    constant IR_BYPASS : std_logic_vector(4 downto 0) := "11111";
    constant DR_DMI_LEN : integer := 41;

    -- Expected IDCODE of each chip
    constant IDCODE_CASTALIA : std_logic_vector(31 downto 0) := x"1CA57EEF";
    constant IDCODE_ARGUS    : std_logic_vector(31 downto 0) := x"1A265EEF";

    -- DMI request opcodes and response codes
    constant OP_READ  : std_logic_vector(1 downto 0) := "01";
    constant OP_WRITE : std_logic_vector(1 downto 0) := "10";
    constant RSP_SUCCESS : std_logic_vector(1 downto 0) := "00";
    constant RSP_FAILED  : std_logic_vector(1 downto 0) := "10";

    -- Limits on every wait
    constant W_XACT   : integer := 400;
    constant N_IDLE   : integer := 16;
    constant N_RETRY  : integer := 8;

    -- === Signal declarations ===
    -- Clocks, reset and check counts
    signal mclk    : std_logic;
    signal clk_lfxt: std_logic;
    signal resetn  : std_logic := '0';
    signal done    : boolean := false;
    signal fails   : integer := 0;
    signal checks  : integer := 0;
    signal dmi_dead : boolean := false;

    -- Raw DMI port
    signal dmi_req_valid : std_logic := '0';
    signal dmi_req_op    : std_logic_vector(1 downto 0) := "00";
    signal dmi_req_addr  : std_logic_vector(6 downto 0) := (others => '0');
    signal dmi_req_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal dmi_req_ready : std_logic;
    signal dmi_rsp_valid : std_logic;
    signal dmi_rsp_data  : std_logic_vector(31 downto 0);
    signal dmi_rsp_op    : std_logic_vector(1 downto 0);

    -- JTAG pins, with the TAP in reset at first
    signal tck   : std_logic := '0';
    signal tms   : std_logic := '1';
    signal tdi   : std_logic := '0';
    signal trstn : std_logic := '0';
    signal tdo   : std_logic;

    -- Pads needed for booting
    signal resetn_pad : std_logic;
    signal resetn_in  : std_logic;
    signal resetn_out : std_logic;
    signal resetn_dir : std_logic;
    signal resetn_ren : std_logic;
    signal prt1       : std_logic_vector(7 downto 0);
    signal prt1_in    : std_logic_vector(7 downto 0);
    signal prt1_out   : std_logic_vector(7 downto 0);
    signal prt1_dir   : std_logic_vector(7 downto 0);
    signal prt1_ren   : std_logic_vector(7 downto 0);
    signal prt2_in    : std_logic_vector(7 downto 0);
    signal prt2_out   : std_logic_vector(7 downto 0);
    signal prt2_dir   : std_logic_vector(7 downto 0);
    signal prt2_ren   : std_logic_vector(7 downto 0);
    signal prt3_in    : std_logic_vector(7 downto 0);
    signal prt3_out   : std_logic_vector(7 downto 0);
    signal prt3_dir   : std_logic_vector(7 downto 0);
    signal prt3_ren   : std_logic_vector(7 downto 0);
    signal prt4_in    : std_logic_vector(7 downto 0);
    signal prt4_out   : std_logic_vector(7 downto 0);
    signal prt4_dir   : std_logic_vector(7 downto 0);
    signal prt4_ren   : std_logic_vector(7 downto 0);
    signal prt5_in    : std_logic_vector(7 downto 0);
    signal prt5_out   : std_logic_vector(7 downto 0);
    signal prt5_dir   : std_logic_vector(7 downto 0);
    signal prt5_ren   : std_logic_vector(7 downto 0);
    signal prt6_in    : std_logic_vector(7 downto 0);
    signal prt6_out   : std_logic_vector(7 downto 0);
    signal prt6_dir   : std_logic_vector(7 downto 0);
    signal prt6_ren   : std_logic_vector(7 downto 0);

    -- SPI flash pins and boot status
    signal spi_miso       : std_logic;
    signal flash_awake    : std_logic;
    signal boot_seen      : boolean := false;
    signal boot_done_flag : std_logic := '0';
    signal cs_flash       : std_logic;
    signal ram_file_name  : string(1 to 29) := TEST_FILE;

    -- Boot flash model
    component serial_flash is
        generic (
            ProgramAddress       : natural;
            RamSizeBytes         : natural;
            SwapBytesIn32BitWord : boolean
        );
        port (
            CSb     : in  std_logic;
            SPCLK   : in  std_logic;
            MOSI    : in  std_logic;
            MISO    : out std_logic;
            mem_reset : in std_logic;
            awake   : out std_logic;
            RAM_FILE_PATH : in string
        );
    end component;

begin

    -- === Clocks, pads and flash ===
    -- System clock
    ProcClkHFXT: process
    begin
        if done then wait; end if;
        mclk <= '0';
        wait for clk_hfxt_period / 2;
        mclk <= '1';
        wait for clk_hfxt_period / 2;
    end process;

    -- Slow clock
    ProcClkLFXT: process
    begin
        if done then wait; end if;
        clk_lfxt <= '0';
        wait for clk_lfxt_period / 2;
        clk_lfxt <= '1';
        wait for clk_lfxt_period / 2;
    end process;

    -- Reset pin
    resetn_pad <= resetn;

    -- Pads for the reset pin and GPIO port 1
    reset_pad: entity work.PDUW16SDGZ_G
        port map (
            I   => resetn_out,
            OEN => resetn_dir,
            REN => resetn_ren,
            PAD => resetn_pad,
            C   => resetn_in
        );

    pad_prt1_gen: for i in 7 downto 0 generate
        pad_p1: entity work.PDUW16SDGZ_G
            port map (
                I   => prt1_out(i),
                OEN => prt1_dir(i),
                REN => prt1_ren(i),
                PAD => prt1(i),
                C   => prt1_in(i)
            );
    end generate;

    -- Board wiring of the port 1 pins
    prt1(pnum_gpio0_hfxt) <= mclk;
    prt1(pnum_gpio0_lfxt) <= clk_lfxt;
    prt1(pnum_gpio0_miso) <= spi_miso when flash_awake = '1' else 'Z';
    prt1(7)               <= '1' when boot_done_flag = '0' else 'Z';

    -- Unused ports
    prt2_in <= (others => '0');
    prt3_in <= (others => '0');
    prt4_in <= (others => '0');
    prt5_in <= (others => '0');
    prt6_in <= (others => '0');

    -- Set when the boot copy from flash ends
    boot_done_proc: process(resetn, flash_awake)
    begin
        if resetn = '0' then
            boot_done_flag <= '0';
        elsif falling_edge(flash_awake) then
            boot_done_flag <= '1';
        end if;
    end process;

    -- The flash is selected only while booting
    cs_flash <= prt1(pnum_gpio0_cs_flash) when boot_done_flag = '0' else '1';

    -- Remembers that the flash was used, which shows that the chip booted
    boot_watch: process(mclk)
    begin
        if rising_edge(mclk) then
            if flash_awake = '1' then boot_seen <= true; end if;
        end if;
    end process;

    -- Ends a run that hangs
    watchdog: process
    begin
        wait for 60 ms;
        if not done then
            report "dbg_tap_tb: WATCHDOG -- the bench did not finish. "
                 & "CHECK FAILED: watchdog" severity note;
            report "dbg_tap_tb: WATCHDOG" severity failure;
        end if;
        wait;
    end process;

    -- Boot flash
    spi_slave_flash: serial_flash
        generic map (
            ProgramAddress       => 16#0000#,
            RamSizeBytes         => 16#8100#,
            SwapBytesIn32BitWord => false
        )
        port map (
            CSb           => cs_flash,
            SPCLK         => prt1(pnum_gpio0_spi_clk),
            MOSI          => prt1(pnum_gpio0_mosi),
            MISO          => spi_miso,
            mem_reset     => not resetn,
            awake         => flash_awake,
            RAM_FILE_PATH => ram_file_name
        );

    -- === Device under test ===
    -- Chip
    dut: entity work.MCU
        port map (
            resetn_in     => resetn_in,
            resetn_out    => resetn_out,
            resetn_dir    => resetn_dir,
            resetn_ren    => resetn_ren,
            prt1_in       => prt1_in,
            prt1_out      => prt1_out,
            prt1_dir      => prt1_dir,
            prt1_ren      => prt1_ren,
            prt2_in       => prt2_in,
            prt2_out      => prt2_out,
            prt2_dir      => prt2_dir,
            prt2_ren      => prt2_ren,
            prt3_in       => prt3_in,
            prt3_out      => prt3_out,
            prt3_dir      => prt3_dir,
            prt3_ren      => prt3_ren,
            prt4_in       => prt4_in,
            prt4_out      => prt4_out,
            prt4_dir      => prt4_dir,
            prt4_ren      => prt4_ren,
            prt5_in       => prt5_in,
            prt5_out      => prt5_out,
            prt5_dir      => prt5_dir,
            prt5_ren      => prt5_ren,
            prt6_in       => prt6_in,
            prt6_out      => prt6_out,
            prt6_dir      => prt6_dir,
            prt6_ren      => prt6_ren,
            dmi_req_valid => dmi_req_valid,
            dmi_req_op    => dmi_req_op,
            dmi_req_addr  => dmi_req_addr,
            dmi_req_data  => dmi_req_data,
            dmi_req_ready => dmi_req_ready,
            dmi_rsp_valid => dmi_rsp_valid,
            dmi_rsp_data  => dmi_rsp_data,
            dmi_rsp_op    => dmi_rsp_op,
            tck           => tck,
            tms           => tms,
            tdi           => tdi,
            tdo           => tdo,
            trstn         => trstn
        );

    -- === Tests ===
    -- Runs every check in order
    stim: process

        variable idcode_exp : std_logic_vector(31 downto 0);
        variable dr32 : std_logic_vector(31 downto 0);
        variable dr41 : std_logic_vector(40 downto 0);
        variable cap41 : std_logic_vector(40 downto 0);
        variable rop  : std_logic_vector(1 downto 0);
        variable rdat : std_logic_vector(31 downto 0);
        variable ok   : boolean;
        variable i    : integer;

        -- Counts and reports one check
        procedure chk(
            cond : boolean;
            msg  : string) is
        begin
            checks <= checks + 1;
            if cond then
                report "CHECK ok: " & msg severity note;
            else
                report "CHECK FAILED: " & msg severity warning;
                fails <= fails + 1;
            end if;
            wait for 0 ns;
        end procedure;

        -- One TCK cycle, with the inputs set before the rising edge and TDO valid at the end
        procedure tck_cycle(
            tms_v : std_logic;
            tdi_v : std_logic) is
        begin
            tms <= tms_v;
            tdi <= tdi_v;
            wait for tck_setup;
            tck <= '1';
            wait for tck_half;
            tck <= '0';
            wait for tck_half;
        end procedure;

        -- Goes to Run-Test/Idle from any state
        procedure tap_tlr is
        begin
            for k in 0 to 4 loop tck_cycle('1', '0'); end loop;
            tck_cycle('0', '0');
        end procedure;

        -- Waits in Run-Test/Idle
        procedure tap_idle(n : integer) is
        begin
            for k in 1 to n loop tck_cycle('0', '0'); end loop;
        end procedure;

        -- Loads the instruction register, from and to Run-Test/Idle
        procedure scan_ir(v : std_logic_vector(4 downto 0)) is
        begin
            -- Select-DR, Select-IR, Capture-IR, Shift-IR
            tck_cycle('1', '0');
            tck_cycle('1', '0');
            tck_cycle('0', '0');
            tck_cycle('0', '0');
            for k in 0 to 3 loop tck_cycle('0', v(k)); end loop;
            tck_cycle('1', v(4));

            -- Update-IR, Run-Test/Idle
            tck_cycle('1', '0');
            tck_cycle('0', '0');
        end procedure;

        -- Shifts a 32-bit register, lowest bit first, reading TDO before each cycle
        procedure scan_dr32(
            vout : std_logic_vector(31 downto 0);
            vin  : out std_logic_vector(31 downto 0)) is
            variable c : std_logic_vector(31 downto 0);
        begin
            c := (others => '0');

            -- Select-DR, Capture-DR, Shift-DR
            tck_cycle('1', '0');
            tck_cycle('0', '0');
            tck_cycle('0', '0');
            for k in 0 to 31 loop
                c(k) := tdo;
                if k = 31 then
                    tck_cycle('1', vout(k));
                else
                    tck_cycle('0', vout(k));
                end if;
            end loop;

            -- Update-DR, Run-Test/Idle
            tck_cycle('1', '0');
            tck_cycle('0', '0');
            vin := c;
        end procedure;

        -- Same for the 41-bit DMI register
        procedure scan_dr41(
            vout : std_logic_vector(40 downto 0);
            vin  : out std_logic_vector(40 downto 0)) is
            variable c : std_logic_vector(40 downto 0);
        begin
            c := (others => '0');
            tck_cycle('1', '0');
            tck_cycle('0', '0');
            tck_cycle('0', '0');
            for k in 0 to DR_DMI_LEN-1 loop
                c(k) := tdo;
                if k = DR_DMI_LEN-1 then
                    tck_cycle('1', vout(k));
                else
                    tck_cycle('0', vout(k));
                end if;
            end loop;
            tck_cycle('1', '0');
            tck_cycle('0', '0');
            vin := c;
        end procedure;

        -- Builds a DMI word from opcode, data and address
        function dmi_word(
            op  : std_logic_vector(1 downto 0);
            dat : std_logic_vector(31 downto 0);
            adr : integer) return std_logic_vector is
            variable w : std_logic_vector(40 downto 0);
        begin
            w := (others => '0');
            w(1 downto 0)  := op;
            w(33 downto 2) := dat;
            w(40 downto 34) := conv_std_logic_vector(adr, 7);
            return w;
        end function;

        -- One DMI access through the TAP, repeated a limited number of times while busy
        procedure tap_dmi(
            op     : std_logic_vector(1 downto 0);
            adr    : integer;
            dat    : std_logic_vector(31 downto 0);
            rop_o  : out std_logic_vector(1 downto 0);
            rdat_o : out std_logic_vector(31 downto 0)) is
            variable cap : std_logic_vector(40 downto 0);
            variable dc  : std_logic_vector(31 downto 0);
            variable junk : std_logic_vector(31 downto 0);
            variable attempt : integer;
            variable finished : boolean;
            variable taken : boolean := false;
        begin
            -- Reserved code, kept if no answer comes
            rop_o := "01";
            rdat_o := (others => '0');
            finished := false;
            attempt := 0;
            while (not finished) and (attempt < N_RETRY) loop
                attempt := attempt + 1;
                scan_ir(IR_DMI);
                if not taken then
                    scan_dr41(dmi_word(op, dat, adr), cap);
                    taken := cap(1 downto 0) /= "11";
                end if;
                tap_idle(N_IDLE);
                scan_dr41(dmi_word("00", (others => '0'), 0), cap);
                if cap(1 downto 0) = "11" then
                    -- Busy: clear the error, and send the request again only if it was refused
                    scan_ir(IR_DTMCS);
                    dc := (others => '0');
                    dc(16) := '1';
                    scan_dr32(dc, junk);
                else
                    rop_o := cap(1 downto 0);
                    rdat_o := cap(33 downto 2);
                    finished := true;
                    if cap(1 downto 0) = RSP_FAILED then
                        -- Failed: clear the error for the next access
                        scan_ir(IR_DTMCS);
                        dc := (others => '0');
                        dc(16) := '1';
                        scan_dr32(dc, junk);
                    end if;
                end if;
            end loop;
        end procedure;

        -- One access on the raw DMI port
        procedure raw_dmi(
            op     : std_logic_vector(1 downto 0);
            adr    : integer;
            dat    : std_logic_vector(31 downto 0);
            rop_o  : out std_logic_vector(1 downto 0);
            rdat_o : out std_logic_vector(31 downto 0)) is
            variable n : integer;
            variable got : boolean;
        begin
            rop_o := "01";
            rdat_o := (others => '0');
            if dmi_dead then return; end if;
            dmi_req_addr <= conv_std_logic_vector(adr, 7);
            dmi_req_data <= dat;
            dmi_req_op   <= op;
            dmi_req_valid <= '1';
            got := false;
            n := 0;

            -- Wait until the request is accepted
            while (not got) and (n < W_XACT) loop
                wait until rising_edge(mclk);
                n := n + 1;
                if dmi_req_ready = '1' then got := true; end if;
            end loop;
            dmi_req_valid <= '0';
            dmi_req_op <= "00";
            if not got then
                -- Without an answer, skip all later raw accesses
                dmi_dead <= true;
                return;
            end if;
            got := false;
            n := 0;

            -- Wait for the response
            while (not got) and (n < W_XACT) loop
                wait until rising_edge(mclk);
                n := n + 1;
                if dmi_rsp_valid = '1' then
                    rop_o := dmi_rsp_op;
                    rdat_o := dmi_rsp_data;
                    got := true;
                end if;
            end loop;
        end procedure;

    begin
        -- Expected IDCODE
        if NHARTS_G = 18 then
            idcode_exp := IDCODE_ARGUS;
        else
            idcode_exp := IDCODE_CASTALIA;
        end if;

        -- Phase 1: the TAP works while the chip is in system reset
        wait for 20 * clk_hfxt_period;
        trstn <= '0';
        wait for 10 * clk_hfxt_period;
        trstn <= '1';
        wait for 10 * clk_hfxt_period;

        -- IDCODE is selected after reset
        tap_tlr;

        scan_dr32(x"00000000", dr32);
        chk(dr32 = idcode_exp,
            "J1: IDCODE reads correctly WITH THE CHIP HELD IN SYSTEM RESET "
          & "(the TAP is not in the resetn domain -- d3_cdc_spec 3)");
        chk(dr32(0) = '1', "J2: IDCODE bit 0 = 1 (1149.1 mandatory)");
        chk(dr32(31 downto 28) = "0001", "J3a: IDCODE version = 1");
        chk(dr32(11 downto 1) = "11101110111",
            "J3b: IDCODE manufid = 0x777 (R-DD4(1))");
        if NHARTS_G = 18 then
            chk(dr32(27 downto 12) = x"A265", "J3c: IDCODE partnum = 0xA265 (Argus)");
        else
            chk(dr32(27 downto 12) = x"CA57", "J3c: IDCODE partnum = 0xCA57 (Castalia)");
        end if;

        -- The DTM control register
        scan_ir(IR_DTMCS);
        scan_dr32(x"00000000", dr32);
        chk(dr32(3 downto 0) = "0001", "J4a: dtmcs.version = 1, still in system reset");
        chk(dr32(9 downto 4) = "000111", "J4b: dtmcs.abits = 7, still in system reset");
        chk(dr32(11 downto 10) = "00", "J4c: dtmcs.dmistat = 0 at rest");

        -- Phase 2: release reset and boot
        resetn <= '0';
        wait for 40 * clk_hfxt_period;
        resetn <= '1';
        wait for 200 * clk_hfxt_period;

        -- Short reset pulse, which must not disturb the TAP
        resetn <= '0';
        wait for 4 * clk_hfxt_period;
        resetn <= '1';

        -- Wait for the boot
        i := 0;
        while (not boot_seen) and (i < 400) loop
            wait for 50 us;
            i := i + 1;
        end loop;
        chk(
            boot_seen,
            "J5a: the chip BOOTED (the SPI flash was driven) -- "
                & "so a later failure is about the DM, not the plumbing");

        -- IDCODE after boot
        tap_tlr;
        scan_dr32(x"00000000", dr32);
        chk(dr32 = idcode_exp,
            "J5b: IDCODE still reads correctly AFTER the system reset pulses -- "
          & "system resetn did not disturb the TAP");

        -- Let the tiles park
        wait for 2 ms;

        -- DMI reads through the TAP
        tap_dmi(OP_READ, A_DMSTATUS, x"00000000", rop, rdat);
        chk(rop = RSP_SUCCESS,
            "J6a: a DMI read of dmstatus over the TAP returned SUCCESS");
        chk(rdat(3 downto 0) = "0011",
            "J6b: ...and dmstatus.version = 3 -- the 41 bits landed where the "
          & "DM expects them (d2_spec 3; Spike's 2 is the deviation)");

        tap_dmi(OP_READ, A_HARTINFO, x"00000000", rop, rdat);

        -- The data register address does not fit hartinfo, so every field must read zero
        chk(rop = RSP_SUCCESS and rdat = x"00000000",
            "J7: hartinfo is the null claim -- all four fields zero over the TAP");

        tap_dmi(OP_READ, A_UNIMPL, x"00000000", rop, rdat);
        chk(rop = RSP_FAILED,
            "J8: an unimplemented DMI address returns FAILED over the TAP "
          & "(the same question dbg_conf's K11 asks over the raw port)");

        -- Phase 3: the raw DMI port also works, with the TAP idle
        raw_dmi(OP_READ, A_DMSTATUS, x"00000000", rop, rdat);
        chk((not dmi_dead) and rop = RSP_SUCCESS and rdat(3 downto 0) = "0011",
            "J9: the RAW dmi_* port ALSO reaches the DM with the DTM present "
          & "and idle -- d3_cdc_spec 7's OR-merge, proven at run time");

        -- A write on one port is read back on the other
        raw_dmi(OP_WRITE, A_DATA0, x"5EED0D3A", rop, rdat);
        tap_dmi(OP_READ, A_DATA0, x"00000000", rop, rdat);
        chk(rop = RSP_SUCCESS and rdat = x"5EED0D3A",
            "J10: a RAW write is read back over the TAP -- both masters are "
          & "talking to ONE Debug Module");

        tap_dmi(OP_WRITE, A_DATA0, x"0D3A5EED", rop, rdat);
        raw_dmi(OP_READ, A_DATA0, x"00000000", rop, rdat);
        chk((not dmi_dead) and rop = RSP_SUCCESS and rdat = x"0D3A5EED",
            "J11: ...and the converse, a TAP write read back over the raw port");

        if dmi_dead then
            report "dbg_tap_tb: the RAW dmi_* port never handshook; J9/J11 are "
                 & "about the OR-merge, not about the TAP" severity note;
        end if;

        -- Final result
        if fails = 0 then
            report "ALL CHECKS PASSED" severity note;
        else
            report "dbg_tap_tb: FAILURES" severity note;
        end if;
        done <= true;
        wait;
    end process;

end architecture;
