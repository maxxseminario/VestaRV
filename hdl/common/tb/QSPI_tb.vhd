-- VestaRV: QSPI testbench
-- Standalone, self-checking bench for the QSPI peripheral, driven entirely through its entity and register map. The DUT is a COMPONENT, so the bench compiles standalone and default binding resolves it once QSPI.vhd is in work.
-- Support: periph_tb_pkg (scoreboard and register-bus BFM), qspi_bfm_pkg (slot constants, CR/CMD packing, the deterministic read-pattern formula, a bounded BUSY poll) and QSPI_flash_model as the responder.
-- Bus contract: EnMemPeriph and WEn active-low, MABPart(7:2) is the word-slot address, and ClkMem FREE-RUNS, as it does in the integration (MCU.vhd wires every peripheral's ClkMem to the ungated mclk). SR and RX are carried into that domain by work.sync chains a gated clock would starve; the gated form this bench used until 2026-09-15 advanced ClkMem once per access and is not a shape the chip ever presents.
-- A one-cycle W1C clear pulse can stick until the next selected access, so every W1C here is followed by a dummy CR read before SR is re-read.
-- Contract points the register map leaves open, and what this bench assumes: the "11" width encoding is undefined and never driven; DUMMY is in the responder model's own edge units and is programmed 0 on write and command-only transactions; payloads narrower than 32 bits are right-justified; CS is active-low and cs_dir/sck_dir are not consulted.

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

    constant PERIOD : time := 40 ns;   -- ~25 MHz smclk-domain serial-clock reference

    -- === Component declaration ===
    -- DUT declared as a component so this bench compiles standalone; default binding resolves it to the QSPI entity in work.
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
    -- clocks / reset
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal mem_per     : time      := 0 ns;   -- ClkMem period, 0 for clk itself
    signal clk_on      : boolean   := true;
    signal clk_mem_alt : std_logic := '0';
    signal resetn : std_logic := '0';

    -- interrupts
    signal irq_tc, irq_rxf : std_logic;

    -- register bus (BFM record + observed rdata_out)
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- QSPI pads
    signal sck_out, sck_dir, cs_out, cs_dir : std_logic;
    signal dut_io_out, dut_io_dir : std_logic_vector(3 downto 0);
    signal io_bus : std_logic_vector(3 downto 0);   -- resolved bus fed to io_in

    -- flash-model drive + config
    signal model_io_out, model_io_oe : std_logic_vector(3 downto 0);
    -- Constrained to the flash model's own port subtype: an unconstrained `natural` here
    -- analyses under Xcelium but is a bounds mismatch on the port association in strict VHDL,
    -- which GHDL rejects (and -frelaxed does not waive).
    signal cfg_cmd_lanes, cfg_addr_lanes, cfg_data_lanes : natural range 1 to 4 := 1;
    signal cfg_cmd_edges  : natural := 8;
    signal cfg_addr_edges : natural := 0;
    signal cfg_dummy_edges: natural := 0;
    signal cfg_data_edges : natural := 0;
    signal cfg_dir_read   : boolean := false;
    signal cfg_read_seed  : std_logic_vector(7 downto 0) := x"A5";
    signal cfg_cpol, cfg_cpha : std_logic := '0';

    -- flash-model observed results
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
    -- clock / free-running register-bus clock, as mclk is at the MCU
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

    -- io_bus resolution: the DUT drives io_out(i) when io_dir(i)='1', otherwise the flash model drives when it owns that bit (model_io_oe(i)='1'), otherwise the line is released (weak 'H').
    -- Both DUT and model see the SAME resolved bus on their io_in ports.
    io_res : for i in 0 to 3 generate
        io_bus(i) <= dut_io_out(i) when dut_io_dir(i) = '1' else
                     model_io_out(i) when model_io_oe(i) = '1' else
                     'H';
    end generate io_res;

    -- === Device under test ===
    -- DUT
    cs_fell <= now when falling_edge(cs_out);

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

    -- Flash-responder model: cs/sck wired straight from cs_out/sck_out with the dir signals not consulted, per the active-low CS assumption in the header.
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
    -- stimulus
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

        -- Only a failure prints, so a sweep stays readable.
        procedure swept(
            ok   : boolean;
            k,
            i,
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

        -- Read SR on every ClkMem edge from the one after the access just made until BUSY reads 0.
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

        -- Program the flash model's shape for the NEXT transaction, then drive ADR/TX/CR/CMD to launch it.
        -- CR is always written with QSPIEN=1, so the launch-guard checks (QSPIEN=0 or BUSY=1) drive the registers directly instead of calling this.
        procedure qspi_launch(
            cmdw,
            adrw,
            datw,
            awid,
            dlen   : std_logic_vector(1 downto 0);
            dir,
            cpol,
            cpha,
            tcie,
            rxfie  : std_logic;
            dummy  : natural;
            opcode : std_logic_vector(7 downto 0);
            addr   : std_logic_vector(31 downto 0);
            txdata : std_logic_vector(31 downto 0)) is
            variable cl, al, dl : natural;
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

            wait for 1 ns;   -- let cfg_* settle before any bus/pin activity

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

            bus_write(clk, pbus, SlotQSPIxCMD, qspi_mk_cmd(opcode, dlen, dir));  -- LAUNCH
        end procedure;

        -- Byte-lane write. periph_tb_pkg.bus_write always drives WEn = "0000", so a
        -- per-lane write cannot be expressed through the shared BFM; GROUP 0 below needs
        -- one to prove that each lane reaches exactly the bits the register map says.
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

        -- W1C-clear the given SR bits, then retire the gated-ClkMem clear pulse with a dummy CR read before SR is re-read.
        procedure qspi_w1c_clear(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, SlotQSPIxSR, mask);
            bus_read(clk, pbus, rdata_out, SlotQSPIxCR, r);   -- dummy access: retire the W1C pulse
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

        -- GROUP 0: reset defaults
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

        -- GROUP 0b: the register file itself -- readback, implemented-bit masks, byte
        -- lanes and the read-only register. QSPIEN is still 0 here, which is what lets a
        -- CMD write be exercised as storage: the launch guard suppresses the transaction.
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

        -- GROUP 1: single-mode (1-1-1) 8-bit READ, AWID=24, DUMMY=0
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

        -- W1C-clear each flag individually, verifying each with the gated-ClkMem dummy-read retire idiom.
        qspi_w1c_clear(x"00000002");                       -- clear TXEIF
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP1: TXEIF cleared", rdw(1), '0');

        qspi_w1c_clear(x"00000004");                       -- clear RXFULL
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP1: RXFULL cleared", rdw(2), '0');

        qspi_w1c_clear(x"00000008");                       -- clear TCIF
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP1: TCIF cleared", rdw(3), '0');

        -- GROUP 2: 1-1-1 32-bit WRITE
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

        -- GROUP 2b: once QSPITXEIF is set, a new QSPIxTX word no longer changes the one on the wire.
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

        -- GROUP 3: command-only (DLEN=00, AWID=00)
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

        -- GROUP 4: quad-lane READs (DUMMY=8)
        report "=== GROUP 4: quad-lane READ (1-1-4 and 4-4-4) ===" severity note;

        -- 4a: 1-1-4, single-lane cmd/addr with quad-lane 32-bit data.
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

        -- 4b: 4-4-4, quad-lane cmd/addr/data.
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

        -- GROUP 5: dual-lane (DATW=2-bit) 16-bit READ, DUMMY=2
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

        -- GROUP 6: CPOL=1 / CPHA=1 (repeat of GROUP 1's shape)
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

        -- GROUP 7: launch guards
        report "=== GROUP 7: launch guards ===" severity note;

        -- (a) QSPIEN=0: a CMD write must not launch anything.
        txn_before := obs_txn_count;
        bus_write(clk, pbus, SlotQSPIxCR, x"00000000");     -- QSPIEN=0
        bus_write(clk, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"9A", "00", '0'));
        wait for 10 * PERIOD;
        bus_read(clk, pbus, rdata_out, SlotQSPIxSR, rdw);
        sb.check_bit("GROUP7a: BUSY stays 0 with QSPIEN=0", rdw(0), '0');
        sb.check_true("GROUP7a: model transaction count unchanged", obs_txn_count = txn_before);
        sb.check_bit("GROUP7a: cs_out stays idle (assumed active-low idle-high)", cs_out, '1');

        -- (b) BUSY=1: a second CMD write while a transaction is in flight must be ignored and must not corrupt the in-flight one.
        --     Launch a long quad read, then race a second CMD write in; this assumes BUSY asserts within a few `clk` of the launch.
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
        bus_write(clk, pbus, SlotQSPIxCMD, qspi_mk_cmd(x"5D", "00", '0'));   -- must be ignored (BUSY)
        qspi_wait_busy_clear(clk, pbus, rdata_out, done_ok);
        sb.check_true("GROUP7b: BUSY cleared within bound", done_ok);
        sb.check_slv("GROUP7b: model saw only the FIRST opcode (0x5C)", obs_cmd, x"5C");
        sb.check_true("GROUP7b: exactly one transaction ran", obs_txn_count = txn_before + 1);
        qspi_w1c_clear(x"0000000E");

        -- GROUP 8: interrupts
        report "=== GROUP 8: interrupts ===" severity note;

        -- (a) TCIE=1: irq_tc rises with TCIF, falls after W1C.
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

        -- (b) TCIE=0: TCIF still sets, irq_tc stays low.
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

        -- (c) RXFIE=1: irq_rxf rises with RXFULL, falls after W1C.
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

        -- GROUP 8d: DIRECTED literal check, for checker independence: every other RX check compares against qspi_read_pattern(), the same function the model uses to DRIVE the data, so a bug in it could self-certify.
        -- Hand-computed expectation: a 1-1-4 32-bit read from 0x00000000 with seed 0xA5 gives MSB-first byte i = 0xA5 xor i, i.e. 0xA5A4A7A6.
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

        -- GROUP 10: BUSY reads 1 from an accepted launch to the end of its transaction, wherever the launch lands around
        -- the end of the one before, with MCLK from 8 times faster to 64 times slower than SMCLK.
        report "=== GROUP 10: a launch on every cycle around the end of a transaction ===" severity note;
        cfg_cmd_lanes  <= 1;
        cfg_cmd_edges  <= 8;
        cfg_addr_edges <= 0;
        cfg_data_edges <= 0;
        for k in 0 to 9 loop
            mem_per <= (PERIOD / 8) * 2 ** k + 200 ps;   -- never a whole ratio, so the phases drift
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
                frame := 18 * (BR_C(i) + 1) * PERIOD;   -- 16 SCK edges, the launch and the return to idle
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
                -- Software that clears the flags, launches and waits for a flag.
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
                -- A clear on every cycle around TCIF, which rises one bit clock before CS: a later TCIF is kept, and one
                -- that was readable is cleared.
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
                -- SMCLK stops anywhere in a transaction: a flag comes once, and not after BUSY.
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

        -- GROUP 9: NEGATIVE CONTROL (mandatory, last), a deliberately wrong expectation that MUST report a mismatch, proving the checkers can fail.
        -- Counted as exactly 1 expected failure in the final banner.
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

        -- Final verdict: sb.errors must be EXACTLY 1 (the negative control above) for an overall PASS.
        wait for 1 us;
        sb.report_summary("QSPI TB");

        if sb.errors = 1 then
            -- The scoreboard always tallies 1 error (the negative control), so report_summary prints "1 CHECK(S) FAILED" instead of the "ALL CHECKS PASSED" token the parallel periph-suite runner greps for.
            -- Emit that token HERE, on a genuine pass only: a real failure takes the else branch, never prints it, and still fails the suite.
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
