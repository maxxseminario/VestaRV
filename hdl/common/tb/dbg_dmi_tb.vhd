-- VestaRV: register conformance testbench of the debug module
-- Checks status, hart select and command registers through the debug port of the chip
-- Resume, register access and program buffer need code in the image, so are not tested

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

library work;
use work.constants.all;
use work.MemoryMap.all;

entity dbg_dmi_tb is
    generic (
        -- Any image that boots will do
        TEST_FILE : string(1 to 29) := "../rcf/xxxrv32ui-p-simple.rcf";
        -- Harts in the chip
        NHARTS_G  : integer := 4
    );
end entity;

architecture sim of dbg_dmi_tb is

    -- === Constants ===
    -- Clock half periods and periods
    constant clk_hfxt_delay  : time := (0.5 sec) / 24000000;
    constant clk_lfxt_delay  : time := (0.5 sec) / 32768;
    constant clk_hfxt_period : time := clk_hfxt_delay * 2;
    constant clk_lfxt_period : time := clk_lfxt_delay * 2;

    -- Debug module register addresses
    constant A_DATA0      : integer := 16#04#;
    constant A_DMCONTROL  : integer := 16#10#;
    constant A_DMSTATUS   : integer := 16#11#;
    constant A_HARTINFO   : integer := 16#12#;
    constant A_HALTSUM1   : integer := 16#13#;
    constant A_ABSTRACTCS : integer := 16#16#;
    constant A_COMMAND    : integer := 16#17#;
    constant A_ABSTRACTAUTO : integer := 16#18#;
    constant A_DMCS2      : integer := 16#32#;
    constant A_HALTSUM0   : integer := 16#40#;
    -- Not a register, so an access must fail
    constant A_UNIMPL     : integer := 16#1A#;

    -- Request opcodes and response codes
    constant OP_READ  : std_logic_vector(1 downto 0) := "01";
    constant OP_WRITE : std_logic_vector(1 downto 0) := "10";
    constant RSP_SUCCESS : std_logic_vector(1 downto 0) := "00";
    constant RSP_FAILED  : std_logic_vector(1 downto 0) := "10";

    -- Command error codes
    constant CMDERR_NOTSUP     : integer := 2;
    constant CMDERR_HALTRESUME : integer := 4;

    -- Limits on each transfer and each poll, so that a dead port cannot hang the run
    constant W_XACT  : integer := 400;
    constant N_HALT  : integer := 400;
    constant N_BUSY  : integer := 200;

    -- === Signal declarations ===
    -- Clocks, reset and check counts
    signal mclk    : std_logic;
    signal clk_lfxt: std_logic;
    signal resetn  : std_logic := '0';
    -- End of the test, failed checks and all checks
    signal done    : boolean := false;
    signal fails   : integer := 0;
    signal checks  : integer := 0;
    -- Set when a request is never accepted; later transfers then fail at once
    signal dmi_dead : boolean := false;

    -- Debug port
    signal dmi_req_valid : std_logic := '0';
    signal dmi_req_op    : std_logic_vector(1 downto 0) := "00";
    signal dmi_req_addr  : std_logic_vector(6 downto 0) := (others => '0');
    signal dmi_req_data  : std_logic_vector(31 downto 0) := (others => '0');
    signal dmi_req_ready : std_logic;
    signal dmi_rsp_valid : std_logic;
    signal dmi_rsp_data  : std_logic_vector(31 downto 0);
    signal dmi_rsp_op    : std_logic_vector(1 downto 0);

    -- Pads and GPIO ports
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
    signal spi_miso    : std_logic;
    signal flash_awake : std_logic;
    -- Set when the chip first reads its flash, which shows that it booted
    signal boot_seen : boolean := false;
    signal boot_done_flag : std_logic := '0';
    signal cs_flash : std_logic;
    signal ram_file_name : string(1 to 29) := TEST_FILE;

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
    -- Main oscillator
    ProcClkHFXT: process
    begin
        if done then wait; end if;
        mclk <= '0';
        wait for clk_hfxt_period / 2;
        mclk <= '1';
        wait for clk_hfxt_period / 2;
    end process;

    -- Slow oscillator, which the boot ROM uses as well
    ProcClkLFXT: process
    begin
        if done then wait; end if;
        clk_lfxt <= '0';
        wait for clk_lfxt_period / 2;
        clk_lfxt <= '1';
        wait for clk_lfxt_period / 2;
    end process;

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
    -- Boot from flash
    prt1(7)               <= '1' when boot_done_flag = '0' else 'Z';

    prt2_in <= (others => '0');
    prt3_in <= (others => '0');
    prt4_in <= (others => '0');
    prt5_in <= (others => '0');
    prt6_in <= (others => '0');

    -- The boot ends when the flash model goes back to sleep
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

    -- Notes that the chip read its flash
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
            report "dbg_dmi_tb: WATCHDOG -- the bench did not finish. "
                 & "CHECK FAILED: watchdog" severity note;
            report "dbg_dmi_tb: WATCHDOG" severity failure;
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
    -- The chip itself, not a component, so a missing debug port stops the build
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
            dmi_rsp_op    => dmi_rsp_op
        );

    -- === Tests ===
    -- Boots the chip, then runs all checks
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
                -- Only a warning, so that the run goes on to the other checks
                report "CHECK FAILED: " & msg severity warning;
                fails <= fails + 1;
            end if;
            wait for 0 ns;
        end procedure;

        -- One debug transfer
        procedure dmi_x(
            op    : in  std_logic_vector(1 downto 0);
            addr  : in  integer;
            wdata : in  std_logic_vector(31 downto 0);
            rop   : out std_logic_vector(1 downto 0);
            rdata : out std_logic_vector(31 downto 0);
            ok    : out boolean) is
            variable accepted : boolean := false;
            variable got      : boolean := false;
        begin
            -- A dead port fails at once
            if dmi_dead then
                rop   := "11";
                rdata := (others => '0');
                ok    := false;
                return;
            end if;
            wait until falling_edge(mclk);
            dmi_req_addr  <= conv_std_logic_vector(addr, 7);
            dmi_req_data  <= wdata;
            dmi_req_op    <= op;
            dmi_req_valid <= '1';
            -- Hold the request until it is accepted
            for i in 0 to W_XACT loop
                wait until falling_edge(mclk);
                if dmi_req_ready = '1' then
                    accepted := true;
                    exit;
                end if;
            end loop;
            dmi_req_valid <= '0';
            dmi_req_op    <= "00";
            rop   := "11";
            rdata := (others => '0');
            if not accepted then
                report "DMI: no req_ready inside budget -- port latched DEAD"
                    severity warning;
                dmi_dead <= true;
                ok := false;
                return;
            end if;
            -- Wait for the single response
            for i in 0 to W_XACT loop
                wait until falling_edge(mclk);
                if dmi_rsp_valid = '1' then
                    rop   := dmi_rsp_op;
                    rdata := dmi_rsp_data;
                    got   := true;
                    exit;
                end if;
            end loop;
            if not got then
                report "DMI: no rsp_valid inside budget" severity warning;
            end if;
            ok := got;
        end procedure;

        -- Reads one register
        procedure dmi_rd(
            addr : in  integer;
            d    : out std_logic_vector(31 downto 0);
            rop  : out std_logic_vector(1 downto 0)) is
            variable o : boolean;
            variable rr : std_logic_vector(1 downto 0);
            variable dd : std_logic_vector(31 downto 0);
        begin
            dmi_x(OP_READ, addr, (others => '0'), rr, dd, o);
            d := dd;
            rop := rr;
        end procedure;

        -- Writes one register
        procedure dmi_wr(
            addr : in integer;
            d    : in std_logic_vector(31 downto 0)) is
            variable o : boolean;
            variable rr : std_logic_vector(1 downto 0);
            variable dd : std_logic_vector(31 downto 0);
        begin
            dmi_x(OP_WRITE, addr, d, rr, dd, o);
        end procedure;

        -- Field of a word; the temporary is one bit short because conv_integer rejects 32 bits
        function fld(
            v  : std_logic_vector(31 downto 0);
            hi : integer;
            lo : integer) return integer is
            variable t : std_logic_vector(30 downto 0) := (others => '0');
        begin
            t(hi-lo downto 0) := v(hi downto lo);
            return conv_integer(t);
        end function;

        -- Control word for a hart; dmactive stays set, because clearing it resets the module
        function dmcontrol_w(
            hartsel : integer;
            extra   : std_logic_vector(31 downto 0))
                return std_logic_vector is
            variable v : std_logic_vector(31 downto 0) := (others => '0');
            variable h : std_logic_vector(31 downto 0);
        begin
            h := conv_std_logic_vector(hartsel, 32);
            v(25 downto 16) := h(9 downto 0);
            return (v or extra or x"00000001");
        end function;

        -- Bits needed to select one of n harts
        function hartsel_w(n : integer) return integer is
            variable w : integer := 0;
            variable p : integer := 1;
        begin
            while p < n loop
                p := p * 2;
                w := w + 1;
            end loop;
            if w = 0 then w := 1; end if;
            return w;
        end function;

        -- Read data and response
        variable d   : std_logic_vector(31 downto 0);
        variable d2  : std_logic_vector(31 downto 0);
        variable rop : std_logic_vector(1 downto 0);
        -- Results of the hart checks
        variable halted_seen : boolean;
        variable w     : integer;
        variable expect_hs : integer;

    begin
        -- Reset and boot
        report "dbg_dmi_tb: D2 DM register-map conformance bench starting" severity note;
        w := hartsel_w(NHARTS_G);

        -- The flash model needs the second reset pulse
        resetn <= '0';
        wait for 40 * clk_hfxt_period;
        resetn <= '1';
        wait for 200 * clk_hfxt_period;
        resetn <= '0';
        wait for 4 * clk_hfxt_period;
        resetn <= '1';

        -- Wait until the chip reads its flash
        for i in 0 to 400 loop
            exit when boot_seen;
            wait for 50 us;
        end loop;

        -- C0a: the chip booted, which does not depend on the debug module
        chk(boot_seen,
            "C0a: the chip BOOTED -- the bootrom drove the SPI flash (this "
            & "check knows nothing about the DM)");

        -- C1 to C4: status with hart 0 selected
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(rop = RSP_SUCCESS, "C0: dmstatus read returns op = success");
        chk(fld(d, 3, 0) = 3,
            "C1: dmstatus.version = 3 (debug spec 1.0; Spike's 2 is the deviation)");
        chk(fld(d, 7, 7) = 1, "C2: dmstatus.authenticated = 1");
        chk(fld(d, 5, 5) = 1,
            "C3: dmstatus.hasresethaltreq = 1 (D1 shipped dbg_resethaltreq; "
            & "Spike reads 0 here and is NOT the reference)");
        chk(fld(d, 22, 22) = 1,
            "C4: dmstatus.impebreak = 1 (the third progbuf word, free)");

        -- C5: all fields are zero on purpose, because no data address can be shown here
        dmi_rd(A_HARTINFO, d, rop);
        chk(rop = RSP_SUCCESS, "C5a: hartinfo read returns op = success");
        chk(fld(d, 11, 0) = 0,
            "C5b: hartinfo.dataaddr = 0 (null claim; 0x680 would alias the boot ROM)");
        chk(fld(d, 16, 16) = 0, "C5c: hartinfo.dataaccess = 0 (no shadowed data region)");
        chk(fld(d, 15, 12) = 0, "C5d: hartinfo.datasize = 0");
        chk(fld(d, 23, 20) = 0, "C5e: hartinfo.nscratch = 0 (use the program buffer)");

        -- C6: command status before any command
        dmi_rd(A_ABSTRACTCS, d, rop);
        chk(rop = RSP_SUCCESS, "C6a: abstractcs read returns op = success");
        chk(fld(d, 28, 24) = 2, "C6b: abstractcs.progbufsize = 2");
        chk(fld(d, 3, 0) = 1,   "C6c: abstractcs.datacount = 1");
        chk(fld(d, 12, 12) = 0, "C6d: abstractcs.busy = 0 before any command");
        chk(fld(d, 10, 8) = 0,  "C6e: abstractcs.cmderr = 0 before any command");

        -- C7: write all hart-select bits
        dmi_wr(A_DMCONTROL, x"03FFFFC1");
        dmi_rd(A_DMCONTROL, d, rop);
        -- The low field keeps all its bits, whatever the number of harts
        expect_hs := 16#3FF#;
        chk(fld(d, 25, 16) = expect_hs,
            "C7a: hartsello stores ALL TEN bits at both N (no mask, no clamp)");
        chk(fld(d, 15, 6) = 0, "C7b: hartselhi reads zero on both chips");
        chk(fld(d, 1, 1) = 0,  "C7c: ndmreset reads zero (WARL, D2 residue)");
        chk(fld(d, 29, 29) = 0,"C7d: hartreset reads zero (WARL, D2 residue)");
        chk(fld(d, 26, 26) = 0,"C7e: hasel reads zero (dropped at D2)");

        -- C8: a hart that does not exist; one just out of range shows a masked select
        dmi_wr(A_DMCONTROL, dmcontrol_w(NHARTS_G + 1, (others => '0')));
        dmi_rd(A_DMCONTROL, d2, rop);
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 14, 14) = 1 and fld(d, 15, 15) = 1
            and fld(d2, 25, 16) = (NHARTS_G + 1),
            "C8a: hartsel = NHARTS+1 reads back UNMASKED and sets BOTH nonexistent bits");
        chk(fld(d, 9, 9) = 0 and fld(d, 8, 8) = 0,
            "C8b: ...and reports NOT halted -- i.e. it did not CLAMP onto a "
            & "real hart the way Spike does");
        chk(fld(d, 11, 11) = 0 and fld(d, 10, 10) = 0,
            "C8c: ...and reports NOT running either");
        dmi_wr(A_DMCONTROL, dmcontrol_w(NHARTS_G - 1, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 14, 14) = 0 and fld(d, 15, 15) = 0,
            "C8d: hartsel = NHARTS-1 is EXISTENT -- the pair that stops a "
            & "hardwired nonexistent from passing C8a");

        -- C9 to C11: halt summaries and an address without a register
        dmi_wr(A_DMCONTROL, dmcontrol_w(0, (others => '0')));
        dmi_rd(A_HALTSUM0, d, rop);
        chk(rop = RSP_SUCCESS, "C9a: haltsum0 (0x40) reads op = success");
        chk(d = x"00000000",   "C9b: haltsum0 = 0 with nothing halted");
        dmi_rd(A_HALTSUM1, d, rop);
        chk(rop = RSP_SUCCESS,
            "C10a: haltsum1 (0x13) reads op = SUCCESS -- d2_spec section 2 "
            & "carves it out of the unimplemented-address rule by name");
        chk(d = x"00000000", "C10b: haltsum1 reads zero");
        dmi_rd(A_UNIMPL, d, rop);
        chk(rop = RSP_FAILED,
            "C11: an unimplemented DMI address DOES return failed (the "
            & "counterpart to C10 -- either check alone is satisfiable by "
            & "an accident)");

        -- C12: data register
        dmi_wr(A_DATA0, x"5EED0D2A");
        dmi_rd(A_DATA0, d, rop);
        chk(rop = RSP_SUCCESS and d = x"5EED0D2A",
            "C12a: data0 proxy round-trips a written value");
        dmi_wr(A_DATA0, x"A5A5F00D");
        dmi_rd(A_DATA0, d, rop);
        chk(d = x"A5A5F00D",
            "C12b: ...and a SECOND value, so C12a is not a reset constant");

        -- C13: a command to a running hart sets an error, which only writing ones clears
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, (others => '0')));
        dmi_wr(A_COMMAND, x"00221008");
        -- Wait for the command to end
        for i in 0 to N_BUSY loop
            dmi_rd(A_ABSTRACTCS, d, rop);
            exit when fld(d, 12, 12) = 0;
        end loop;
        chk(fld(d, 10, 8) = CMDERR_HALTRESUME,
            "C13a: a command aimed at a RUNNING hart sets cmderr = HALT_RESUME");
        -- Write zeros to the error field
        dmi_wr(A_ABSTRACTCS, x"00000000");
        dmi_rd(A_ABSTRACTCS, d, rop);
        chk(fld(d, 10, 8) = CMDERR_HALTRESUME,
            "C13b: writing ZERO to cmderr leaves it SET -- W1C, not "
            & "read/write (a normal RW register fails exactly here)");
        -- Write ones to the error field
        dmi_wr(A_ABSTRACTCS, x"00000700");
        dmi_rd(A_ABSTRACTCS, d, rop);
        chk(fld(d, 10, 8) = 0, "C13c: writing ONES to cmderr clears it");

        -- C14 and C15: automatic commands and halt groups
        dmi_rd(A_ABSTRACTAUTO, d, rop);
        chk(rop = RSP_SUCCESS and d = x"00000000",
            "C14a: abstractauto reads zero before anything arms it");
        dmi_wr(A_ABSTRACTAUTO, x"FFFFFFFF");
        dmi_rd(A_ABSTRACTAUTO, d, rop);
        chk(d = x"00030001",
            "C14b: abstractauto is WARL to the words that EXIST -- "
            & "autoexecdata bit 0 for datacount 1 and autoexecprogbuf bits "
            & "17:16 for progbufsize 2, so an all-ones write cannot arm a "
            & "data or progbuf word this DM does not have");
        dmi_wr(A_ABSTRACTAUTO, x"00020000");
        dmi_rd(A_ABSTRACTAUTO, d, rop);
        chk(d = x"00020000",
            "C14c: the two progbuf words are armed SEPARATELY -- writing "
            & "only bit 17 reads back only bit 17, which C14b alone cannot "
            & "tell apart from a stuck field");
        -- Turn this off, or each later data access would start a command
        dmi_wr(A_ABSTRACTAUTO, x"00000000");
        dmi_rd(A_ABSTRACTAUTO, d, rop);
        chk(d = x"00000000", "C14d: ...and it disarms again");

        dmi_rd(A_DMCS2, d, rop);
        chk(fld(d, 6, 2) = 0, "C15a: dmcs2.group resets to 0 (= no group)");
        -- The group is stored only with its write bit set
        dmi_wr(A_DMCS2, x"0000007E");
        dmi_rd(A_DMCS2, d, rop);
        chk(fld(d, 6, 2) = 7,
            "C15b: dmcs2.group is WARL to 8 groups (all-ones reads back 7)");
        chk(fld(d, 0, 0) = 0, "C15c: dmcs2.hgselect stays 0 (harts, not triggers)");
        -- Back to group 0
        dmi_wr(A_DMCS2, x"00000002");
        dmi_wr(A_DMCS2, x"00000000");

        -- C16 to C22: halt a hart, which shows that the zeros above are real
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 11, 11) = 1 and fld(d, 10, 10) = 1,
            "C16: hart 1 reads all- AND anyrunning BEFORE the halt request "
            & "(both bits of the pair driven -- OpenOCD misreads otherwise)");

        -- Request the halt
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, x"80000000"));
        halted_seen := false;
        for i in 0 to N_HALT loop
            dmi_rd(A_DMSTATUS, d, rop);
            if fld(d, 9, 9) = 1 then
                halted_seen := true;
                exit;
            end if;
            wait for 2 us;
        end loop;
        chk(halted_seen,
            "C17a: haltreq through DMI halted hart 1 (allhalted)");
        chk(fld(d, 8, 8) = 1, "C17b: ...and anyhalted is driven too");
        chk(fld(d, 11, 11) = 0 and fld(d, 10, 10) = 0,
            "C17c: ...and running went low: the state is exclusive");
        -- Drop the halt request, as a debugger does
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 9, 9) = 1,
            "C18: hart 1 STAYS halted after haltreq is dropped (halt is a "
            & "state; only a resume may end it)");

        dmi_rd(A_HALTSUM0, d, rop);
        chk(d = x"00000002",
            "C19: haltsum0 now reads EXACTLY bit 1 -- nonzero, and in the "
            & "right place.  This is what makes C9b evidence rather than a "
            & "hardwired zero (method rule 5)");

        dmi_wr(A_DMCONTROL, dmcontrol_w(2, (others => '0')));
        dmi_rd(A_DMSTATUS, d, rop);
        chk(fld(d, 9, 9) = 0 and fld(d, 11, 11) = 1,
            "C20: hart 2 is still RUNNING -- halting hart 1 halted only hart 1");

        -- C21 and C22: unsupported commands to the halted hart
        dmi_wr(A_DMCONTROL, dmcontrol_w(1, (others => '0')));
        -- Memory access command
        dmi_wr(A_COMMAND, x"02201000");
        for i in 0 to N_BUSY loop
            dmi_rd(A_ABSTRACTCS, d, rop);
            exit when fld(d, 12, 12) = 0;
        end loop;
        chk(fld(d, 10, 8) = CMDERR_NOTSUP,
            "C21: cmdtype 2 (access memory) on a HALTED hart returns "
            & "NOT_SUPPORTED -- that IS DD5's memory answer");
        dmi_wr(A_ABSTRACTCS, x"00000700");

        -- 64-bit register access
        dmi_wr(A_COMMAND, x"00321008");
        for i in 0 to N_BUSY loop
            dmi_rd(A_ABSTRACTCS, d, rop);
            exit when fld(d, 12, 12) = 0;
        end loop;
        chk(fld(d, 10, 8) = CMDERR_NOTSUP,
            "C22: aarsize = 3 on a HALTED hart returns NOT_SUPPORTED");
        dmi_wr(A_ABSTRACTCS, x"00000700");

        -- The hart stays halted, because a resume needs code in the image
        wait for 20 us;

        -- Final result
        if fails = 0 then
            report "ALL CHECKS PASSED" severity note;
        else
            report "dbg_dmi_tb: FAILURES" severity note;
        end if;
        done <= true;
        wait;
    end process;

end architecture;
