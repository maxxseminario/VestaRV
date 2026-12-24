-- VestaRV: QSPI testbench
-- Drives the peripheral through its registers, with a flash model on the pins
-- Ends in one deliberate failure, so a good run counts exactly one error

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.qspi_bfm_pkg.all;

entity QSPI_tb is
end entity QSPI_tb;

architecture sim of QSPI_tb is

    -- === Types and constants ===
    -- List of clock divider settings
    type int_arr is array (natural range <>) of natural;

    -- Serial clock reference
    constant PERIOD : time := 40 ns;

    -- === Component declaration ===
    -- Declared here so that the bench compiles without the QSPI source
    component QSPI is
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            irq_tc      : out std_logic;
            irq_rxf     : out std_logic;
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);
            sck_out     : out std_logic;
            sck_dir     : out std_logic;
            cs_out      : out std_logic;
            cs_dir      : out std_logic;
            io_in       : in  std_logic_vector(3 downto 0);
            io_out      : out std_logic_vector(3 downto 0);
            io_dir      : out std_logic_vector(3 downto 0)
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset; mem_per is the ClkMem period, or zero to use clk
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal mem_per     : time      := 0 ns;
    signal clk_on      : boolean   := true;
    signal clk_mem_alt : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Interrupts
    signal irq_tc  : std_logic;
    signal irq_rxf : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- QSPI pads and the shared data lines
    signal sck_out    : std_logic;
    signal sck_dir    : std_logic;
    signal cs_out     : std_logic;
    signal cs_dir     : std_logic;
    signal dut_io_out : std_logic_vector(3 downto 0);
    signal dut_io_dir : std_logic_vector(3 downto 0);
    signal io_bus     : std_logic_vector(3 downto 0);

    -- Flash model drive and settings
    signal model_io_out : std_logic_vector(3 downto 0);
    signal model_io_oe  : std_logic_vector(3 downto 0);
    -- Same range as the model port, which strict VHDL requires
    signal cfg_cmd_lanes   : natural range 1 to 4 := 1;
    signal cfg_addr_lanes  : natural range 1 to 4 := 1;
    signal cfg_data_lanes  : natural range 1 to 4 := 1;
    signal cfg_cmd_edges   : natural := 8;
    signal cfg_addr_edges  : natural := 0;
    signal cfg_dummy_edges : natural := 0;
    signal cfg_data_edges  : natural := 0;
    signal cfg_dir_read    : boolean := false;
    signal cfg_read_seed   : std_logic_vector(7 downto 0) := x"A5";
    signal cfg_cpol        : std_logic := '0';
    signal cfg_cpha        : std_logic := '0';

    -- What the flash model saw
    signal cs_fell       : time := 0 ns;
    signal obs_valid     : std_logic;
    signal obs_cmd       : std_logic_vector(7 downto 0);
    signal obs_addr      : std_logic_vector(31 downto 0);
    signal obs_wdata     : std_logic_vector(31 downto 0);
    signal obs_txn_count : natural;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks and pad bus ===
    -- Bus clock, which never stops, as on the chip
    clk    <= not clk after PERIOD / 2 when clk = '1' or clk_on;
    ClkMem <= clk when mem_per = 0 ns else clk_mem_alt;

    -- Bus clock with its own period, used by the clock sweeps
    alt_clk : process
    begin
        wait until mem_per /= 0 ns;
        while mem_per /= 0 ns loop
            clk_mem_alt <= not clk_mem_alt;
            wait for mem_per / 2;
        end loop;
        clk_mem_alt <= '0';
    end process alt_clk;

    -- Each data line: driven by the QSPI, else by the flash model, else released
    io_res : for i in 0 to 3 generate
        io_bus(i) <= dut_io_out(i) when dut_io_dir(i) = '1' else
                     model_io_out(i) when model_io_oe(i) = '1' else
                     'H';
    end generate io_res;

    -- === Device under test ===
    -- Time of the last chip select
    cs_fell <= now when falling_edge(cs_out);

    -- QSPI peripheral
    dut : component QSPI
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_tc      => irq_tc,
            irq_rxf     => irq_rxf,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            sck_out     => sck_out,
            sck_dir     => sck_dir,
            cs_out      => cs_out,
            cs_dir      => cs_dir,
            io_in       => io_bus,
            io_out      => dut_io_out,
            io_dir      => dut_io_dir
        );

    -- Flash model, which does not look at the pin direction signals
    flash : entity work.QSPI_flash_model
        port map (
            cs              => cs_out,
            sck             => sck_out,
            cpol            => cfg_cpol,
            cpha            => cfg_cpha,
            io_in           => io_bus,
            io_out          => model_io_out,
            io_oe           => model_io_oe,
            cfg_cmd_lanes   => cfg_cmd_lanes,
            cfg_cmd_edges   => cfg_cmd_edges,
            cfg_addr_lanes  => cfg_addr_lanes,
            cfg_addr_edges  => cfg_addr_edges,
            cfg_dummy_edges => cfg_dummy_edges,
            cfg_data_lanes  => cfg_data_lanes,
            cfg_data_edges  => cfg_data_edges,
            cfg_dir_read    => cfg_dir_read,
            cfg_read_seed   => cfg_read_seed,
            obs_valid       => obs_valid,
            obs_cmd         => obs_cmd,
            obs_addr        => obs_addr,
            obs_wdata       => obs_wdata,
            obs_txn_count   => obs_txn_count
        );

    -- === Test sequence ===
    -- Main test
    stim_proc : process
        variable rdw     : std_logic_vector(31 downto 0);
        variable sr2     : std_logic_vector(31 downto 0);
        variable done_ok : boolean;
        variable txn_before : natural;
        variable expected_byte : std_logic_vector(7 downto 0);
        variable expected_word : std_logic_vector(31 downto 0);

        variable checks : natural := 0;
        variable frame  : time;
        variable step   : time;
        variable t_clr  : time;
        variable t_tcif : time;
        variable txns   : natural;
        constant BR_C   : int_arr := (0, 1, 6);

        -- Counts a sweep check and prints only a failure
        procedure swept(
            ok   : boolean;
            k    : integer;
            i    : integer;
            d    : integer;
            what : string) is
        begin
            checks := checks + 1;
            if not ok then
                sb.check_true(
                    "ratio " & integer'image(k) & " divider " & integer'image(i) & " step " & integer'image(d)
                        & ": " & what,
                    false);
            end if;
        end procedure;

        -- Reads SR on every bus clock until BUSY is 0
        procedure hold_sr_until_idle(ok : out boolean) is
            variable limit : time;
        begin
            pbus.addr_periph <= std_logic_vector(to_unsigned(SlotQSPIxSR, 6));
            pbus.en_mem      <= '0';
            ok    := false;
            limit := now + 3 * frame + 30 * step;
            while now < limit loop
                wait until ClkMem = '1';
                wait until ClkMem = '0';
                if rdata_out(0) = '0' then
                    ok := true;
                    exit;
                end if;
            end loop;
            pbus.en_mem <= '1';
        end procedure;

        -- Sets up the flash model and starts a transaction; always sets QSPIEN
        procedure qspi_launch(
            cmdw   : std_logic_vector(1 downto 0);
            adrw   : std_logic_vector(1 downto 0);
            datw   : std_logic_vector(1 downto 0);
            awid   : std_logic_vector(1 downto 0);
            dlen   : std_logic_vector(1 downto 0);
            dir    : std_logic;
            cpol   : std_logic;
            cpha   : std_logic;
            tcie   : std_logic;
            rxfie  : std_logic;
            dummy  : natural;
            opcode : std_logic_vector(7 downto 0);
            addr   : std_logic_vector(31 downto 0);
            txdata : std_logic_vector(31 downto 0)) is
            variable cl : natural;
            variable al : natural;
            variable dl : natural;
        begin
            cl := qspi_width_lanes(cmdw);
            al := qspi_width_lanes(adrw);
            dl := qspi_width_lanes(datw);

            cfg_cmd_lanes  <= cl;
            cfg_cmd_edges  <= 8 / cl;
            cfg_addr_lanes <= al;
            if qspi_awid_bits(awid) > 0 then
                cfg_addr_edges <= qspi_awid_bits(awid) / al;
            else
                cfg_addr_edges <= 0;
            end if;
            cfg_data_lanes <= dl;
            if qspi_dlen_bits(dlen) > 0 then
                cfg_data_edges <= qspi_dlen_bits(dlen) / dl;
            else
                cfg_data_edges <= 0;
            end if;
            cfg_dummy_edges <= dummy;
            if dir = '1' then
                cfg_dir_read <= true;
            else
                cfg_dir_read <= false;
            end if;
            cfg_cpol <= cpol;
            cfg_cpha <= cpha;
            cfg_read_seed <= x"A5";

            -- Let the model settings settle first
            wait for 1 ns;

            if qspi_awid_bits(awid) > 0 then
                bus_write(clk, pbus, SlotQSPIxADR, addr);
            end if;
            if dir = '0' and qspi_dlen_bits(dlen) > 0 then
                bus_write(clk, pbus, SlotQSPIxTX, txdata);
            end if;

            bus_write(
                clk,
                pbus,
                SlotQSPIxCR,
                qspi_mk_cr(
                    '1',
                    cpol,
                    cpha,
                    tcie,
                    rxfie,
                    cmdw,
                    adrw,
                    datw,
                    awid,
                    std_logic_vector(to_unsigned(dummy, 5)),
                    std_logic_vector(to_unsigned(0, 8))));

            -- Launch
            bus_write(clk, pbus, SlotQSPIxCMD, qspi_mk_cmd(opcode, dlen, dir));
        end procedure;

        -- Register write with chosen byte lanes
        procedure bus_write_lanes(
            slot  : in natural;
            lanes : in std_logic_vector(3 downto 0);
            data  : in std_logic_vector(31 downto 0)) is
        begin
            wait until clk = '0';
            pbus.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
            pbus.write_data  <= data;
            pbus.wen         <= lanes;
            pbus.en_mem      <= '0';
            wait until clk = '1';
            wait until clk = '0';
            pbus.en_mem <= '1';
            pbus.wen    <= (others => '1');
        end procedure;

        -- Clears SR bits; the extra read ends the clear pulse before SR is read again
        procedure qspi_w1c_clear(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, SlotQSPIxSR, mask);
            bus_read(clk, pbus, rdata_out, SlotQSPIxCR, r);
        end procedure;

    begin
        -- === Tests ===
        -- Reset
        resetn <= '0';
        pbus   <= PERIPH_BUS_IDLE;
        wait for 4 * PERIOD;
        wait for 1 ns;
        resetn <= '1';
        wait for 4 * PERIOD;

        -- Group 0: reset defaults
        report "=== GROUP 0: reset defaults ===" severity note;

        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_slv("SR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv("RX resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxCR, rdw);
        sb.check_slv("CR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxCMD, rdw);
        sb.check_slv("CMD resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxADR, rdw);
        sb.check_slv("ADR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxTX, rdw);
        sb.check_slv("TX resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, 6, rdw);
        sb.check_slv("slot 6, outside the six-word window, reads 0", rdw, x"00000000");

        -- Group 0b: register storage and byte lanes; QSPIEN is 0, so CMD starts nothing
        report "=== GROUP 0b: register file ===" severity note;

        bus_write(clk, pbus, SlotQSPIxADR, x"5AC3961E");
        bus_read(clk, pbus, rdata_out, SlotQSPIxADR, rdw);
        sb.check_slv("GROUP0b: ADR holds all 32 bits", rdw, x"5AC3961E");
        bus_write_lanes(SlotQSPIxADR, "1110", x"000000A7");
        bus_read(clk, pbus, rdata_out, SlotQSPIxADR, rdw);
        sb.check_slv("GROUP0b: ADR lane 0 alone moves bits 7:0", rdw, x"5AC396A7");
        bus_write_lanes(SlotQSPIxADR, "0111", x"3B000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxADR, rdw);
        sb.check_slv("GROUP0b: ADR lane 3 alone moves bits 31:24", rdw, x"3BC396A7");
        bus_write(clk, pbus, SlotQSPIxADR, x"00000000");

        -- Transmit word
        bus_write(clk, pbus, SlotQSPIxTX, x"12345678");
        bus_read(clk, pbus, rdata_out, SlotQSPIxTX, rdw);
        sb.check_slv("GROUP0b: TX holds all 32 bits", rdw, x"12345678");
        bus_write(clk, pbus, SlotQSPIxTX, x"00000000");

        bus_write(clk, pbus, SlotQSPIxCMD, x"7FFFFFFF");
        bus_read(clk, pbus, rdata_out, SlotQSPIxCMD, rdw);
        sb.check_slv("GROUP0b: CMD implements bits 10:0 only", rdw, x"000007FF");
        bus_write(clk, pbus, SlotQSPIxCMD, x"00000000");
        bus_write_lanes(SlotQSPIxCMD, "1101", x"00000700");
        bus_read(clk, pbus, rdata_out, SlotQSPIxCMD, rdw);
        sb.check_slv("GROUP0b: CMD lane 1 alone moves bits 10:8", rdw, x"00000700");
        bus_write(clk, pbus, SlotQSPIxCMD, x"00000000");

        bus_write(clk, pbus, SlotQSPIxRX, x"7FFFFFFF");
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv("GROUP0b: RX is read-only", rdw, x"00000000");

        bus_write(clk, pbus, SlotQSPIxCR, x"7FFFFFFF");
        bus_read(clk, pbus, rdata_out, SlotQSPIxCR, rdw);
        sb.check_slv("GROUP0b: CR implements bits 28:0 only", rdw, x"1FFFFFFF");
        bus_write(clk, pbus, SlotQSPIxCR, x"00000000");
        bus_write_lanes(SlotQSPIxCR, "0111", x"3F000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxCR, rdw);
        sb.check_slv("GROUP0b: CR lane 3 alone moves bits 28:24", rdw, x"1F000000");
        bus_write(clk, pbus, SlotQSPIxCR, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotQSPIxCR, rdw);
        sb.check_slv("GROUP0b: CR back to 0", rdw, x"00000000");

        -- Group 1: single-lane 8-bit read
        report "=== GROUP 1: single-mode 8-bit READ ===" severity note;

        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "01",
            dlen   => "01",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '1',
            rxfie  => '1',
            dummy  => 0,
            opcode => x"03",
            addr   => x"00123456",
            txdata => (others => '0'));

        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP1: BUSY cleared within bound", done_ok);
        sb.check_bit("GROUP1: model saw a transaction (obs_valid)", obs_valid, '1');

        sb.check_slv("GROUP1: model saw opcode 0x03", obs_cmd, x"03");
        sb.check_slv("GROUP1: model saw addr(23:0)", obs_addr(23 downto 0), x"123456");

        expected_word := qspi_read_pattern(x"00123456", x"A5");
        expected_byte := expected_word(31 downto 24);
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv("GROUP1: RX byte matches pattern", rdw(7 downto 0), expected_byte);

        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP1: TCIF set",   rdw(3), '1');
        sb.check_bit("GROUP1: RXFULL set", rdw(2), '1');
        sb.check_bit("GROUP1: TXEIF set",  rdw(1), '1');

        -- Clear each flag on its own
        qspi_w1c_clear(x"00000002");
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP1: TXEIF cleared", rdw(1), '0');

        qspi_w1c_clear(x"00000004");
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP1: RXFULL cleared", rdw(2), '0');

        qspi_w1c_clear(x"00000008");
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP1: TCIF cleared", rdw(3), '0');

        -- Group 2: single-lane 32-bit write
        report "=== GROUP 2: single-mode 32-bit WRITE ===" severity note;

        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "01",
            dlen   => "11",
            dir    => '0',
            cpol   => '0',
            cpha   => '0',
            tcie   => '1',
            rxfie  => '0',
            dummy  => 0,
            opcode => x"02",
            addr   => x"00ABCDEF",
            txdata => x"11223344");

        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP2: BUSY cleared within bound", done_ok);
        sb.check_slv("GROUP2: model saw opcode 0x02", obs_cmd, x"02");
        sb.check_slv("GROUP2: model saw addr(23:0)", obs_addr(23 downto 0), x"ABCDEF");
        sb.check_slv("GROUP2: model captured the 4 TX bytes in order", obs_wdata, x"11223344");

        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP2: TCIF set",       rdw(3), '1');
        sb.check_bit("GROUP2: RXFULL NOT set", rdw(2), '0');
        qspi_w1c_clear(x"0000000E");
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_slv("GROUP2: SR flags cleared", rdw(3 downto 1), "000");

        -- Group 2b: a TX write after TXEIF does not change the word being sent
        report "=== GROUP 2b: QSPIxTX after QSPITXEIF ===" severity note;
        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "01",
            dlen   => "11",
            dir    => '0',
            cpol   => '0',
            cpha   => '0',
            tcie   => '0',
            rxfie  => '0',
            dummy  => 0,
            opcode => x"02",
            addr   => x"00000100",
            txdata => x"5EADBEEF");
        for n in 1 to 1000 loop
            bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
            exit when rdw(1) = '1';
        end loop;
        sb.check_bit("GROUP2b: TXEIF set", rdw(1), '1');
        sb.check_bit("GROUP2b: TXEIF rises before the transaction ends", rdw(0), '1');
        bus_write(clk, pbus, SlotQSPIxTX, x"12345678");
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_slv("GROUP2b: the word written before the launch is on the wire", obs_wdata, x"5EADBEEF");
        qspi_w1c_clear(x"0000000E");

        -- Group 3: command only
        report "=== GROUP 3: command-only ===" severity note;

        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "00",
            dlen   => "00",
            dir    => '0',
            cpol   => '0',
            cpha   => '0',
            tcie   => '1',
            rxfie  => '0',
            dummy  => 0,
            opcode => x"06",
            addr   => (others => '0'),
            txdata => (others => '0'));

        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP3: BUSY cleared within bound", done_ok);
        sb.check_slv("GROUP3: model saw opcode 0x06", obs_cmd, x"06");
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP3: TCIF set", rdw(3), '1');
        qspi_w1c_clear(x"0000000E");

        -- Group 4: four-lane reads
        report "=== GROUP 4: quad-lane READ (1-1-4 and 4-4-4) ===" severity note;

        -- Four lanes for data only
        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "10",
            awid   => "01",
            dlen   => "11",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '1',
            rxfie  => '1',
            dummy  => 8,
            opcode => x"EB",
            addr   => x"00445566",
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP4a (1-1-4): BUSY cleared within bound", done_ok);
        sb.check_slv("GROUP4a: model saw opcode 0xEB", obs_cmd, x"EB");
        expected_word := qspi_read_pattern(x"00445566", x"A5");
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv("GROUP4a (1-1-4): RX word matches pattern", rdw, expected_word);
        qspi_w1c_clear(x"0000000E");

        -- Four lanes for command, address and data
        qspi_launch(
            cmdw   => "10",
            adrw   => "10",
            datw   => "10",
            awid   => "01",
            dlen   => "11",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '1',
            rxfie  => '1',
            dummy  => 8,
            opcode => x"EC",
            addr   => x"00778899",
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP4b (4-4-4): BUSY cleared within bound", done_ok);
        sb.check_slv("GROUP4b: model saw opcode 0xEC", obs_cmd, x"EC");
        sb.check_slv("GROUP4b: model saw addr(23:0)", obs_addr(23 downto 0), x"778899");
        expected_word := qspi_read_pattern(x"00778899", x"A5");
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv("GROUP4b (4-4-4): RX word matches pattern", rdw, expected_word);
        qspi_w1c_clear(x"0000000E");

        -- Group 5: two-lane 16-bit read
        report "=== GROUP 5: dual-lane 16-bit READ ===" severity note;

        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "01",
            awid   => "01",
            dlen   => "10",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '1',
            rxfie  => '1',
            dummy  => 2,
            opcode => x"3B",
            addr   => x"00AABBCC",
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP5: BUSY cleared within bound", done_ok);
        sb.check_slv("GROUP5: model saw opcode 0x3B", obs_cmd, x"3B");
        expected_word := qspi_read_pattern(x"00AABBCC", x"A5");
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv("GROUP5: RX halfword matches pattern", rdw(15 downto 0), expected_word(31 downto 16));
        qspi_w1c_clear(x"0000000E");

        -- Group 6: group 1 with CPOL and CPHA set
        report "=== GROUP 6: CPOL=1/CPHA=1 ===" severity note;

        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "01",
            dlen   => "01",
            dir    => '1',
            cpol   => '1',
            cpha   => '1',
            tcie   => '1',
            rxfie  => '1',
            dummy  => 0,
            opcode => x"03",
            addr   => x"00998877",
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP6: BUSY cleared within bound (CPOL=1/CPHA=1)", done_ok);
        sb.check_slv("GROUP6: model saw opcode 0x03", obs_cmd, x"03");
        expected_word := qspi_read_pattern(x"00998877", x"A5");
        expected_byte := expected_word(31 downto 24);
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv("GROUP6: RX byte matches pattern (CPOL=1/CPHA=1)", rdw(7 downto 0), expected_byte);
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP6: TCIF set (CPOL=1/CPHA=1)", rdw(3), '1');
        qspi_w1c_clear(x"0000000E");

        -- Group 7: launch guards
        report "=== GROUP 7: launch guards ===" severity note;

        -- A CMD write does nothing while QSPIEN is 0
        txn_before := obs_txn_count;
        bus_write(clk, pbus, SlotQSPIxCR, x"00000000");
        bus_write(clk, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"9A", "00", '0'));
        wait for 10 * PERIOD;
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP7a: BUSY stays 0 with QSPIEN=0", rdw(0), '0');
        sb.check_true("GROUP7a: model transaction count unchanged", obs_txn_count = txn_before);
        sb.check_bit("GROUP7a: cs_out stays idle (assumed active-low idle-high)", cs_out, '1');

        -- A CMD write during a transaction is ignored
        txn_before := obs_txn_count;
        qspi_launch(
            cmdw   => "10",
            adrw   => "10",
            datw   => "10",
            awid   => "01",
            dlen   => "11",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '0',
            rxfie  => '0',
            dummy  => 8,
            opcode => x"5C",
            addr   => x"00112233",
            txdata => (others => '0'));
        wait for 3 * PERIOD;
        bus_write(clk, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"5D", "00", '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP7b: BUSY cleared within bound", done_ok);
        sb.check_slv("GROUP7b: model saw only the FIRST opcode (0x5C)", obs_cmd, x"5C");
        sb.check_true("GROUP7b: exactly one transaction ran", obs_txn_count = txn_before + 1);
        qspi_w1c_clear(x"0000000E");

        -- Group 8: interrupts
        report "=== GROUP 8: interrupts ===" severity note;

        -- Enabled TC interrupt follows its flag
        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "00",
            dlen   => "00",
            dir    => '0',
            cpol   => '0',
            cpha   => '0',
            tcie   => '1',
            rxfie  => '0',
            dummy  => 0,
            opcode => x"04",
            addr   => (others => '0'),
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP8a: BUSY cleared within bound", done_ok);
        sb.check_bit("GROUP8a: irq_tc asserted (TCIF & TCIE)", irq_tc, '1');
        qspi_w1c_clear(x"00000008");
        sb.check_bit("GROUP8a: irq_tc cleared after TCIF W1C", irq_tc, '0');

        -- Disabled TC interrupt stays low while its flag sets
        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "00",
            dlen   => "00",
            dir    => '0',
            cpol   => '0',
            cpha   => '0',
            tcie   => '0',
            rxfie  => '0',
            dummy  => 0,
            opcode => x"05",
            addr   => (others => '0'),
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP8b: BUSY cleared within bound", done_ok);
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP8b: TCIF still sets with TCIE=0", rdw(3), '1');
        sb.check_bit("GROUP8b: irq_tc stays low with TCIE=0", irq_tc, '0');
        qspi_w1c_clear(x"0000000E");

        -- Enabled RX interrupt follows its flag
        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "01",
            dlen   => "01",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '0',
            rxfie  => '1',
            dummy  => 0,
            opcode => x"03",
            addr   => x"00000001",
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP8c: BUSY cleared within bound", done_ok);
        sb.check_bit("GROUP8c: irq_rxf asserted (RXFULL & RXFIE)", irq_rxf, '1');
        qspi_w1c_clear(x"00000004");
        sb.check_bit("GROUP8c: irq_rxf cleared after RXFULL W1C", irq_rxf, '0');
        qspi_w1c_clear(x"0000000E");

        -- Group 8d: literal expected word, independent of the pattern the model uses
        report "=== GROUP 8d: DIRECTED literal RX check ===" severity note;

        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "10",
            awid   => "01",
            dlen   => "11",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '0',
            rxfie  => '0',
            dummy  => 8,
            opcode => x"6B",
            addr   => x"00000000",
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP8d: BUSY cleared within bound", done_ok);
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv(
            "GROUP8d: RX matches HAND-COMPUTED literal 0xA5A4A7A6",
            rdw,
            x"A5A4A7A6");
        qspi_w1c_clear(x"0000000E");

        -- Group 10: BUSY covers each transaction, for launches around the end of the last one
        report "=== GROUP 10: a launch on every cycle around the end of a transaction ===" severity note;
        cfg_cmd_lanes  <= 1;
        cfg_cmd_edges  <= 8;
        cfg_addr_edges <= 0;
        cfg_data_edges <= 0;
        for k in 0 to 9 loop
            -- Never a whole clock ratio, so the phases drift
            mem_per <= (PERIOD / 8) * 2 ** k + 200 ps;
            wait for 10 * PERIOD;
            step := maximum(PERIOD, mem_per) / 3;
            for i in BR_C'range loop
                bus_write(
                    ClkMem,
                    pbus,
                    SlotQSPIxCR,
                    qspi_mk_cr(
                        '1',
                        '0',
                        '0',
                        '0',
                        '0',
                        "00",
                        "00",
                        "00",
                        "00",
                        "00000",
                        std_logic_vector(to_unsigned(BR_C(i), 8))));
                -- Length of a transaction, with its launch and return to idle
                frame := 18 * (BR_C(i) + 1) * PERIOD;
                for d in -12 to 12 loop
                    txns := obs_txn_count;
                    bus_write(ClkMem, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"06", "00", '0'));
                    if frame + d * step > 0 ns then
                        wait for frame + d * step;
                    end if;
                    bus_write(ClkMem, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"06", "00", '0'));
                    hold_sr_until_idle(done_ok);
                    swept(done_ok, k, i, d, "BUSY ends");
                    swept(obs_txn_count > txns and cs_out = '1', k, i, d, "BUSY reads 0 in a transaction");
                    txns := obs_txn_count;
                    wait for 40 * (BR_C(i) + 1) * PERIOD + 8 * step;
                    swept(obs_txn_count = txns, k, i, d, "BUSY reads 0 before an accepted launch has run");
                end loop;
                bus_write(ClkMem, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"06", "00", '0'));
                t_clr := now - mem_per / 2;
                hold_sr_until_idle(done_ok);
                swept(
                    cs_fell - t_clr > PERIOD and cs_fell - t_clr < (3 + BR_C(i)) * PERIOD,
                    k,
                    i,
                    0,
                    "CS falls after two SMCLK edges, not " & time'image(cs_fell - t_clr));
                wait for 40 * (BR_C(i) + 1) * PERIOD + 8 * step;
                -- Software that clears the flags, launches and waits for a flag
                for d in 1 to 3 loop
                    bus_write(ClkMem, pbus, SlotQSPIxSR, x"0000000E");
                    bus_write(ClkMem, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"06", "00", '0'));
                    for n in 1 to 1000 loop
                        bus_read(ClkMem, pbus, rdata_out, SlotQSPIxSR, rdw);
                        exit when rdw(3) = '1';
                    end loop;
                    swept(rdw(3) = '1', k, i, d, "TCIF comes after a clear and a launch");
                    hold_sr_until_idle(done_ok);
                end loop;
                -- Clears around TCIF: a later flag is kept, a readable one is cleared
                for d in -12 to 12 loop
                    bus_write(ClkMem, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"06", "00", '0'));
                    if frame + d * step > 0 ns then
                        wait for frame + d * step;
                    end if;
                    bus_write(ClkMem, pbus, SlotQSPIxSR, x"0000000E");
                    t_clr := now - mem_per / 2;
                    hold_sr_until_idle(done_ok);
                    wait for 40 * (BR_C(i) + 1) * PERIOD + 8 * step;
                    t_tcif := now - cs_out'last_event - (BR_C(i) + 1) * PERIOD;
                    bus_read(ClkMem, pbus, rdata_out, SlotQSPIxSR, rdw);
                    if t_tcif > t_clr then
                        swept(rdw(3) = '1', k, i, d, "a TCIF after the clear is kept");
                    elsif t_tcif < t_clr - 4 * mem_per - 2 * PERIOD then
                        swept(rdw(3) = '0', k, i, d, "TCIF is cleared");
                    end if;
                end loop;
                -- Stop SMCLK during a transaction: a flag comes once, and not after BUSY
                for d in 1 to 24 loop
                    bus_write(ClkMem, pbus, SlotQSPIxSR, x"0000000E");
                    bus_write(ClkMem, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"06", "00", '0'));
                    wait for d * frame / 20;
                    wait until clk = '1';
                    clk_on <= false;
                    wait for 5 * mem_per;
                    bus_read(ClkMem, pbus, rdata_out, SlotQSPIxSR, rdw);
                    swept(rdw(0) = '1' or (rdw(3) = '1' and rdw(1) = '1'), k, i, d, "a flag is late when SMCLK stops");
                    bus_write(ClkMem, pbus, SlotQSPIxSR, rdw);
                    clk_on <= true;
                    hold_sr_until_idle(done_ok);
                    wait for 5 * mem_per;
                    bus_read(ClkMem, pbus, rdata_out, SlotQSPIxSR, sr2);
                    swept((rdw(3) xor sr2(3)) = '1' and (rdw(1) xor sr2(1)) = '1', k, i, d, "each flag comes once around the stop");
                end loop;
            end loop;
        end loop;
        mem_per <= 0 ns;
        wait for 10 * PERIOD;
        qspi_w1c_clear(x"0000000E");
        sb.check_true("GROUP10: " & integer'image(checks) & " swept checks", checks > 0);

        -- Group 9: negative control, a wrong expected value that must fail
        report "=== GROUP 9: NEGATIVE CONTROL ===" severity note;

        qspi_launch(
            cmdw   => "00",
            adrw   => "00",
            datw   => "00",
            awid   => "01",
            dlen   => "01",
            dir    => '1',
            cpol   => '0',
            cpha   => '0',
            tcie   => '0',
            rxfie  => '0',
            dummy  => 0,
            opcode => x"03",
            addr   => x"00000042",
            txdata => (others => '0'));
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP9: BUSY cleared within bound", done_ok);
        expected_word := qspi_read_pattern(x"00000042", x"A5");
        expected_byte := expected_word(31 downto 24);
        bus_read(clk, pbus, rdata_out, SlotQSPIxRX, rdw);
        sb.check_slv(
            "NEGATIVE CONTROL: deliberately wrong RX expectation (must FAIL)",
            rdw(7 downto 0),
            std_logic_vector(unsigned(expected_byte) + 1));
        qspi_w1c_clear(x"0000000E");

        -- Verdict: exactly one error, from the negative control
        wait for 1 us;
        sb.report_summary("QSPI TB");

        if sb.errors = 1 then
            -- The suite searches for this pass text; the summary above cannot print it
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   QSPI_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   QSPI TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   QSPI_TB FAIL (expected exactly 1 failure [negative control], got " &
                integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        stop;
        wait;
    end process stim_proc;

end architecture sim;
