-- VestaRV: I2C target testbench
-- Directed bench for the I2C target, driven by a bus master model
-- A second bench below adds random traffic and a reference model

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.i2ct_bfm_pkg.all;

-- === Directed testbench ===
entity I2CTarget_tb is
end entity I2CTarget_tb;

architecture sim of I2CTarget_tb is

    -- === Constants ===
    -- Clock period
    constant PERIOD : time := 40 ns;

    -- === Component declarations ===
    -- Device under test, whose ports must match the entity for default binding
    component I2CTarget is
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            irq_ae      : out std_logic;
            irq_data    : out std_logic;
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);
            SDA_IN      : in  std_logic;
            SDA_DIR     : out std_logic;
            SCL_IN      : in  std_logic;
            SCL_DIR     : out std_logic;
            evt_amf     : out std_logic
        );
    end component;

    -- I2C bus master model
    component i2c_host_model is
        port (
            scl_in : in std_logic;
            sda_in : in std_logic;
            sda_out : out std_logic := '0';
            sda_oe  : out std_logic := '0';
            scl_out : out std_logic := '0';
            scl_oe  : out std_logic := '0';
            cfg_go          : in std_logic := '0';
            cfg_op          : in natural   := I2CT_OP_XFER;
            cfg_sr          : in boolean   := false;
            cfg_stop        : in boolean   := true;
            cfg_addr        : in std_logic_vector(6 downto 0) := (others => '0');
            cfg_rnw         : in std_logic := '0';
            cfg_nbytes      : in natural   := 0;
            cfg_wdata       : in i2ct_byte_array(0 to I2CT_MODEL_MAX_BYTES-1) := (others => (others => '0'));
            cfg_rd_ack      : in std_logic_vector(0 to I2CT_MODEL_MAX_BYTES-1) := (others => '0');
            cfg_hold        : in natural   := 0;
            cfg_corrupt     : in boolean   := false;
            cfg_tick_period : in time      := 40 ns;
            obs_count     : out natural := 0;
            obs_addr_ack  : out std_logic := '0';
            obs_wr_ack    : out std_logic_vector(0 to I2CT_MODEL_MAX_BYTES-1) := (others => '0');
            obs_rdata     : out i2ct_byte_array(0 to I2CT_MODEL_MAX_BYTES-1) := (others => (others => '0'));
            obs_wait_scl  : out std_logic := '0';
            obs_stretched : out std_logic := '0';
            obs_timeout   : out std_logic := '0';
            obs_viol      : out std_logic := '0'
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Interrupts
    signal irq_ae   : std_logic;
    signal irq_data : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Pad drive enables of the target
    signal dut_sda_dir : std_logic;
    signal dut_scl_dir : std_logic;

    -- Event output
    signal evt_amf : std_logic;

    -- Event monitor: pulse starts and high cycles since the last clear
    signal evt_amf_starts    : natural := 0;
    signal evt_amf_highs     : natural := 0;
    signal evt_amf_prev      : std_logic := '0';
    signal evt_amf_mon_clear : std_logic := '0';

    -- Open-drain drive of the host model
    signal host_sda_out : std_logic;
    signal host_sda_oe  : std_logic;
    signal host_scl_out : std_logic;
    signal host_scl_oe  : std_logic;

    -- Resolved bus lines and their clean copies
    signal sda_bus     : std_logic;
    signal scl_bus     : std_logic;
    signal sda_bus_x01 : std_logic;
    signal scl_bus_x01 : std_logic;

    -- Settings of one host transfer
    signal cfg_go       : std_logic := '0';
    signal cfg_op       : natural   := I2CT_OP_XFER;
    signal cfg_sr       : boolean   := false;
    signal cfg_stop     : boolean   := true;
    signal cfg_addr     : std_logic_vector(6 downto 0) := (others => '0');
    signal cfg_rnw      : std_logic := '0';
    signal cfg_nbytes   : natural   := 0;
    signal cfg_wdata    : i2ct_byte_array(0 to I2CT_MODEL_MAX_BYTES-1) := (others => (others => '0'));
    signal cfg_rd_ack   : std_logic_vector(0 to I2CT_MODEL_MAX_BYTES-1) := (others => '0');
    signal cfg_hold     : natural   := 0;
    signal cfg_corrupt  : boolean   := false;

    -- What the host saw
    signal obs_count     : natural;
    signal obs_addr_ack  : std_logic;
    signal obs_wr_ack    : std_logic_vector(0 to I2CT_MODEL_MAX_BYTES-1);
    signal obs_rdata     : i2ct_byte_array(0 to I2CT_MODEL_MAX_BYTES-1);
    signal obs_wait_scl  : std_logic;
    signal obs_stretched : std_logic;
    signal obs_timeout   : std_logic;
    signal obs_viol      : std_logic;

    -- End-of-test flag
    signal tb_done : boolean := false;

    -- Check counter shared by all groups
    shared variable sb : scoreboard;

begin

    -- === Clocks and open-drain bus ===
    -- Clock and gated register bus clock
    clk    <= not clk after PERIOD / 2;
    ClkMem <= clk when pbus.en_mem = '0' else '0';

    -- Open-drain bus: any driver can pull a line low
    sda_bus <= '0'          when dut_sda_dir  = '1' else 'Z';
    sda_bus <= host_sda_out when host_sda_oe  = '1' else 'Z';
    sda_bus <= 'H';
    sda_bus_x01 <= to_X01(sda_bus);

    scl_bus <= '0'          when dut_scl_dir  = '1' else 'Z';
    scl_bus <= host_scl_out when host_scl_oe  = '1' else 'Z';
    scl_bus <= 'H';
    scl_bus_x01 <= to_X01(scl_bus);

    -- === Event monitor ===
    -- Counts event pulses and their width
    evt_amf_mon_proc : process(clk)
        variable a_lvl : std_logic;
    begin
        if rising_edge(clk) then
            a_lvl := to_X01(evt_amf);
            if evt_amf_mon_clear = '1' then
                evt_amf_starts <= 0;
                evt_amf_highs  <= 0;
                evt_amf_prev   <= a_lvl;
            else
                if a_lvl = '1' then
                    evt_amf_highs <= evt_amf_highs + 1;
                    if evt_amf_prev /= '1' then
                        evt_amf_starts <= evt_amf_starts + 1;
                    end if;
                end if;
                evt_amf_prev <= a_lvl;
            end if;
        end if;
    end process;

    -- === Device under test and host model ===
    -- Device under test
    dut : component I2CTarget
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_ae      => irq_ae,
            irq_data    => irq_data,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            SDA_IN      => sda_bus_x01,
            SDA_DIR     => dut_sda_dir,
            SCL_IN      => scl_bus_x01,
            SCL_DIR     => dut_scl_dir,
            evt_amf     => evt_amf
        );

    -- I2C bus master model
    host : component i2c_host_model
        port map (
            scl_in          => scl_bus_x01,
            sda_in          => sda_bus_x01,
            sda_out         => host_sda_out,
            sda_oe          => host_sda_oe,
            scl_out         => host_scl_out,
            scl_oe          => host_scl_oe,
            cfg_go          => cfg_go,
            cfg_op          => cfg_op,
            cfg_sr          => cfg_sr,
            cfg_stop        => cfg_stop,
            cfg_addr        => cfg_addr,
            cfg_rnw         => cfg_rnw,
            cfg_nbytes      => cfg_nbytes,
            cfg_wdata       => cfg_wdata,
            cfg_rd_ack      => cfg_rd_ack,
            cfg_hold        => cfg_hold,
            cfg_corrupt     => cfg_corrupt,
            cfg_tick_period => PERIOD,
            obs_count       => obs_count,
            obs_addr_ack    => obs_addr_ack,
            obs_wr_ack      => obs_wr_ack,
            obs_rdata       => obs_rdata,
            obs_wait_scl    => obs_wait_scl,
            obs_stretched   => obs_stretched,
            obs_timeout     => obs_timeout,
            obs_viol        => obs_viol
        );

    -- === Tests ===
    -- Stops the run if the test hangs
    watchdog : process
    begin
        wait for 60 ms;
        if not tb_done then
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   I2CTARGET_TB FAIL (WATCHDOG TIMEOUT -- stimulus never finished)" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
            stop;
        end if;
        wait;
    end process;

    -- Runs all test groups
    stim_proc : process
        -- Address of the target
        constant SAD : std_logic_vector(6 downto 0) := "1010101";
        variable rdw : std_logic_vector(31 downto 0);
        variable ok  : boolean;
        variable seg : natural := 0;

        -- Write the control register
        procedure set_cr(
            en     : std_logic;
            gcen   : std_logic;
            csen   : std_logic;
            aeie   : std_logic;
            dataie : std_logic;
            sad    : std_logic_vector(6 downto 0);
            sadm   : std_logic_vector(6 downto 0)) is
        begin
            bus_write(clk, pbus, I2CT_SLOT_CR, i2ct_mk_cr(en, gcen, csen, aeie, dataie, sad, sadm));
        end procedure;

        -- Write with chosen byte lanes, active low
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

        -- Clear status flags and wait until the clear has taken effect
        procedure w1c(mask : std_logic_vector(31 downto 0)) is
        begin
            bus_write(clk, pbus, I2CT_SLOT_SR, mask);
            wait for 6 * PERIOD;
        end procedure;

        -- Start one host transfer without waiting for its end
        procedure launch(
            op      : natural;
            sr      : boolean;
            stop    : boolean;
            addr    : std_logic_vector(6 downto 0);
            rnw     : std_logic;
            nbytes  : natural;
            corrupt : boolean := false;
            hold    : natural := 0) is
        begin
            cfg_op <= op;
            cfg_sr <= sr;
            cfg_stop <= stop;
            cfg_addr <= addr;
            cfg_rnw <= rnw;
            cfg_nbytes <= nbytes;
            cfg_corrupt <= corrupt;
            cfg_hold <= hold;
            wait for 2 ns;
            cfg_go <= '1';
            wait for 2 ns;
            cfg_go <= '0';
            wait for 2 ns;
        end procedure;

        -- Wait for the transfer to end, with a limit
        procedure finish is
            variable g : natural := 0;
        begin
            seg := seg + 1;
            loop
                exit when obs_count = seg;
                wait for PERIOD;
                g := g + 1;
                exit when g > 400000;
            end loop;
        end procedure;

        -- Clear the event monitor
        procedure evt_amf_mon_reset is
        begin
            wait until clk = '0';
            evt_amf_mon_clear <= '1';
            wait until clk = '1';
            wait until clk = '0';
            evt_amf_mon_clear <= '0';
        end procedure;

        -- Wait until the target stretches the clock, with a limit
        procedure wait_stretch(done_ok : out boolean) is
            variable g : natural := 0;
        begin
            done_ok := false;
            loop
                if to_X01(obs_wait_scl) = '1' then
                    done_ok := true;
                    exit;
                end if;
                wait for PERIOD;
                g := g + 1;
                exit when g > 400000;
            end loop;
        end procedure;

    begin
        -- Reset
        resetn <= '0';
        pbus   <= PERIPH_BUS_IDLE;
        cfg_wdata  <= (others => (others => '0'));
        cfg_rd_ack <= (others => '0');
        wait for 12 * PERIOD;
        wait for 1 ns;
        resetn <= '1';
        wait for 8 * PERIOD;

        -- Reset values
        report "=== GROUP G0: reset defaults ===" severity note;
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_CR, rdw);
        sb.check_slv("G0: CR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_slv("G0: SR resets to 0 (BUSY/TM/flags/TXE all 0 at idle)", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_RX, rdw);
        sb.check_slv("G0: RX resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_WDG, rdw);
        sb.check_slv("G0: WDG resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, 5, rdw);
        sb.check_slv("G0: slot 5 (>=5) reads 0", rdw, x"00000000");
        sb.check_bit("G0: irq_ae = 0 out of reset", to_X01(irq_ae), '0');
        sb.check_bit("G0: irq_data = 0 out of reset", to_X01(irq_data), '0');

        -- Byte lanes and reserved bits, with the target disabled
        report "=== GROUP G-LANE: byte lanes and reserved bits ===" severity note;
        bus_write_lanes(I2CT_SLOT_CR, "1110", x"007F7F1E");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_CR, rdw);
        sb.check_slv(
            "G-LANE: a lane-0 CR write moves SAD at 14:8 and SADM at 22:16 too (WIDEWR)",
            rdw,
            x"007F7F1E");
        bus_write(clk, pbus, I2CT_SLOT_CR, x"00807FE0");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_CR, rdw);
        sb.check_slv(
            "G-LANE: CR bits 7:5 and 15 are reserved, hold no flop and read 0",
            rdw,
            x"00007F00");

        bus_write_lanes(I2CT_SLOT_TX, "1110", x"0000005A");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_TX, rdw);
        sb.check_slv("G-LANE: a lane-0 TX write moves the transmit byte", rdw, x"0000005A");
        bus_write_lanes(I2CT_SLOT_TX, "1101", x"0000FF00");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_TX, rdw);
        sb.check_slv("G-LANE: TX ignores lane 1, which holds no stored bit", rdw, x"0000005A");

        bus_write_lanes(I2CT_SLOT_WDG, "1101", x"0000A5A5");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_WDG, rdw);
        sb.check_slv(
            "G-LANE: a lane-1 WDG write moves the whole WDTO field (WIDEWR; " & "the old decode dropped it)",
            rdw,
            x"0000A5A5");
        bus_write_lanes(I2CT_SLOT_CR, "1011", x"00000000");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_CR, rdw);
        sb.check_slv(
            "G-LANE: a lane-2 CR write also moves the whole word (WIDEWR)",
            rdw,
            x"00000000");
        bus_write(clk, pbus, I2CT_SLOT_WDG, x"00000000");

        -- Address match, mask and mismatch
        report "=== GROUP G1: address match / mask / mismatch ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        launch(I2CT_OP_XFER, false, true, SAD, '0', 0);
        finish;
        sb.check_bit("G1: exact-match address ACKed", to_X01(obs_addr_ack), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G1: AMF set on exact match", to_X01(rdw(I2CT_SR_AMF)), '1');
        sb.check_bit("G1: TM=0 (receiver) on write-direction match", to_X01(rdw(I2CT_SR_TM)), '0');
        sb.check_bit("G1: BUSY cleared after STOP", to_X01(rdw(I2CT_SR_BUSY)), '0');
        w1c(x"000007DC");

        -- Address differs only in the masked bit
        set_cr('1', '0', '0', '0', '0', SAD, "0000001");
        launch(I2CT_OP_XFER, false, true, "1010100", '0', 0);
        finish;
        sb.check_bit("G1: masked (SADM wildcard) match ACKed", to_X01(obs_addr_ack), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G1: AMF set on masked match", to_X01(rdw(I2CT_SR_AMF)), '1');
        w1c(x"000007DC");

        -- Full mismatch
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        launch(I2CT_OP_XFER, false, true, "0101010", '0', 0);
        finish;
        sb.check_bit("G1: mismatched address NOT ACKed", to_X01(obs_addr_ack), '0');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G1: AMF stays 0 on mismatch (silent ignore)", to_X01(rdw(I2CT_SR_AMF)), '0');
        w1c(x"000007DC");

        -- General call, enabled then disabled
        report "=== GROUP G2: general call ===" severity note;
        set_cr('1', '1', '0', '0', '0', SAD, "0000000");
        launch(I2CT_OP_XFER, false, true, "0000000", '0', 0);
        finish;
        sb.check_bit("G2: general call (0x00 write) ACKed with GCEN=1", to_X01(obs_addr_ack), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G2: GCF set on general call", to_X01(rdw(I2CT_SR_GCF)), '1');
        sb.check_bit("G2: AMF companion set on general call", to_X01(rdw(I2CT_SR_AMF)), '1');
        w1c(x"000007DC");

        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        launch(I2CT_OP_XFER, false, true, "0000000", '0', 0);
        finish;
        sb.check_bit("G2: 0x00 ignored with GCEN=0", to_X01(obs_addr_ack), '0');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G2: GCF stays 0 with GCEN=0", to_X01(rdw(I2CT_SR_GCF)), '0');
        w1c(x"000007DC");

        -- Host writes: received byte and flags
        report "=== GROUP G3: host-write (RX) ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        cfg_wdata(0) <= x"A5";
        launch(I2CT_OP_XFER, false, true, SAD, '0', 1);
        finish;
        sb.check_bit("G3: written byte ACKed (buffer free)", to_X01(obs_wr_ack(0)), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G3: RXF set after a received byte", to_X01(rdw(I2CT_SR_RXF)), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_RX, rdw);
        sb.check_slv("G3: RX = 0xA5", rdw(7 downto 0), x"A5");
        sb.check_bit("G3: host saw a stable ACK sample (obs_viol=0)", to_X01(obs_viol), '0');
        w1c(x"000007DC");

        -- Asymmetric byte shows the bit order
        cfg_wdata(0) <= x"0F";
        launch(I2CT_OP_XFER, false, true, SAD, '0', 1);
        finish;
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_RX, rdw);
        sb.check_slv("G3: RX = 0x0F, MSB-first (a reversed capture reads 0xF0)", rdw(7 downto 0), x"0F");
        w1c(x"000007DC");

        -- Second byte arrives before the first is read
        cfg_wdata(0) <= x"11";
        cfg_wdata(1) <= x"22";
        launch(I2CT_OP_XFER, false, true, SAD, '0', 2);
        finish;
        sb.check_bit("G3: first byte ACKed", to_X01(obs_wr_ack(0)), '1');
        sb.check_bit("G3: overrun byte auto-NACKed (RXF still set)", to_X01(obs_wr_ack(1)), '0');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G3: OVF set on overrun", to_X01(rdw(I2CT_SR_OVF)), '1');
        sb.check_bit("G3: NACKF set on auto-NACK", to_X01(rdw(I2CT_SR_NACKF)), '1');
        w1c(x"000007DC");

        -- With stretching on, the host waits until the buffer is free
        set_cr('1', '0', '1', '0', '0', SAD, "0000000");
        cfg_wdata(0) <= x"33";
        launch(I2CT_OP_XFER, false, true, SAD, '0', 1);
        wait_stretch(ok);
        sb.check_true("G3: RX-stretch: host blocked on held SCL (bounded)", ok);
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_RX, rdw);
        sb.check_slv("G3: RX-stretch: RX = 0x33 read during the stall", rdw(7 downto 0), x"33");
        w1c(x"000007DC");
        finish;
        sb.check_bit("G3: RX-stretch: a real stretch was observed", to_X01(obs_stretched), '1');
        sb.check_bit("G3: RX-stretch: no bounded-wait timeout", to_X01(obs_timeout), '0');
        w1c(x"000007DC");

        -- Host reads: transmitted byte and flags
        report "=== GROUP G4: host-read (TX) ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        bus_write(clk, pbus, I2CT_SLOT_TX, x"00000096");
        cfg_rd_ack(0) <= '0';
        launch(I2CT_OP_XFER, false, true, SAD, '1', 1);
        finish;
        sb.check_bit("G4: read address ACKed", to_X01(obs_addr_ack), '1');
        sb.check_slv("G4: read byte = 0x96, MSB-first (a reversed shift sends 0x69)", obs_rdata(0), x"96");
        sb.check_bit("G4: host saw stable TX data (obs_viol=0)", to_X01(obs_viol), '0');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G4: TM=1 (transmitter) on read-direction match", to_X01(rdw(I2CT_SR_TM)), '1');
        sb.check_bit("G4: NACKF set when host NACKs the last byte", to_X01(rdw(I2CT_SR_NACKF)), '1');
        w1c(x"000007DC");

        -- With stretching on and no byte loaded, the host waits for one
        set_cr('1', '0', '1', '0', '0', SAD, "0000000");
        cfg_rd_ack(0) <= '0';
        launch(I2CT_OP_XFER, false, true, SAD, '1', 1);
        wait_stretch(ok);
        sb.check_true("G4: TX-stretch: host blocked (stretch-until-loaded)", ok);
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G4: TX-stretch: TXE asserted during the stall", to_X01(rdw(I2CT_SR_TXE)), '1');
        bus_write(clk, pbus, I2CT_SLOT_TX, x"0000005A");
        finish;
        sb.check_slv("G4: TX-stretch: read byte = loaded 0x5A", obs_rdata(0), x"5A");
        sb.check_bit("G4: TX-stretch: a real stretch was observed", to_X01(obs_stretched), '1');
        w1c(x"000007DC");

        -- With stretching off and no byte loaded, the host reads all ones
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        cfg_rd_ack(0) <= '0';
        launch(I2CT_OP_XFER, false, true, SAD, '1', 1);
        finish;
        sb.check_slv("G4: CSEN=0 underrun sends 0xFF (SDA released)", obs_rdata(0), x"FF");
        sb.check_bit("G4: CSEN=0 underrun: no stretch", to_X01(obs_stretched), '0');
        w1c(x"000007DC");

        -- Host acknowledge continues the read, the last one ends it
        set_cr('1', '0', '1', '0', '0', SAD, "0000000");
        bus_write(clk, pbus, I2CT_SLOT_TX, x"00000011");
        cfg_rd_ack(0) <= '1';
        cfg_rd_ack(1) <= '0';
        launch(I2CT_OP_XFER, false, true, SAD, '1', 2);
        wait_stretch(ok);
        sb.check_true("G4: host-ACK-continue reached the byte1 stretch", ok);
        bus_write(clk, pbus, I2CT_SLOT_TX, x"00000022");
        finish;
        sb.check_slv("G4: byte0 = 0x11 (host ACK continued the read)", obs_rdata(0), x"11");
        sb.check_slv("G4: byte1 = 0x22 (second byte read after ACK)", obs_rdata(1), x"22");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G4: NACKF set on the final host NACK", to_X01(rdw(I2CT_SR_NACKF)), '1');
        w1c(x"000007DC");

        -- Check that the host model reports unstable data
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        bus_write(clk, pbus, I2CT_SLOT_TX, x"000000C3");
        cfg_rd_ack(0) <= '0';
        launch(I2CT_OP_XFER, false, true, SAD, '1', 1, corrupt => true);
        finish;
        sb.check_bit("G4: corrupt self-test forces the host checker flag high", to_X01(obs_viol), '1');
        sb.check_slv("G4: corrupt self-test leaves read data correct (0xC3)", obs_rdata(0), x"C3");
        w1c(x"000007DC");

        -- Repeated START: write address, then read
        report "=== GROUP G5: repeated-START ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        launch(I2CT_OP_XFER, false, false, SAD, '0', 0);
        finish;
        sb.check_bit("G5: segment-A write address ACKed", to_X01(obs_addr_ack), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G5: BUSY held after segment A (no STOP)", to_X01(rdw(I2CT_SR_BUSY)), '1');
        sb.check_bit("G5: TM=0 during the write phase", to_X01(rdw(I2CT_SR_TM)), '0');
        sb.check_bit("G5: AMF set on segment A", to_X01(rdw(I2CT_SR_AMF)), '1');
        w1c(x"00000004");

        -- Load the byte to read, then send a repeated START
        bus_write(clk, pbus, I2CT_SLOT_TX, x"00000088");
        cfg_rd_ack(0) <= '0';
        launch(I2CT_OP_XFER, true, true, SAD, '1', 1);
        finish;
        sb.check_bit("G5: repeated-START re-address ACKed", to_X01(obs_addr_ack), '1');
        sb.check_slv("G5: read byte after Sr = 0x88", obs_rdata(0), x"88");
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G5: RSTARTF set on repeated-START", to_X01(rdw(I2CT_SR_RSTARTF)), '1');
        sb.check_bit("G5: TM flipped to 1 after the Sr read-address", to_X01(rdw(I2CT_SR_TM)), '1');
        sb.check_bit("G5: BUSY cleared after the final STOP", to_X01(rdw(I2CT_SR_BUSY)), '0');
        w1c(x"000007DC");

        -- STOP flag
        report "=== GROUP G6: STOP flag ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        launch(I2CT_OP_XFER, false, true, SAD, '0', 0);
        finish;
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G6: STOPF set on clean STOP", to_X01(rdw(I2CT_SR_STOPF)), '1');
        sb.check_bit("G6: BUSY cleared after STOP", to_X01(rdw(I2CT_SR_BUSY)), '0');
        sb.check_bit("G6: SDA released high after STOP", to_X01(sda_bus_x01), '1');
        sb.check_bit("G6: SCL released high after STOP", to_X01(scl_bus_x01), '1');
        w1c(x"000007DC");

        -- Watchdog on a clock line held low
        report "=== GROUP G7: watchdog error ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        bus_write(clk, pbus, I2CT_SLOT_WDG, x"00000001");
        launch(I2CT_OP_WDOG, false, true, SAD, '0', 0, hold => 600);
        finish;
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G7: ERRF set on SCL-low watchdog timeout", to_X01(rdw(I2CT_SR_ERRF)), '1');
        sb.check_bit("G7: BUSY dropped on watchdog abort", to_X01(rdw(I2CT_SR_BUSY)), '0');
        w1c(x"000007DC");

        -- Watchdog off
        bus_write(clk, pbus, I2CT_SLOT_WDG, x"00000000");
        launch(I2CT_OP_WDOG, false, true, SAD, '0', 0, hold => 600);
        finish;
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G7: WDTO=0 -> no watchdog trip (ERRF stays 0)", to_X01(rdw(I2CT_SR_ERRF)), '0');
        w1c(x"000007DC");

        -- Interrupt enables and flag clears
        report "=== GROUP G8: IRQ demux / W1C ===" severity note;
        set_cr('1', '0', '0', '1', '1', SAD, "0000000");
        cfg_wdata(0) <= x"44";
        launch(I2CT_OP_XFER, false, true, SAD, '0', 1);
        finish;
        wait for 2 * PERIOD;
        sb.check_bit("G8: irq_ae asserts (AMF|STOPF & AEIE)", to_X01(irq_ae), '1');
        sb.check_bit("G8: irq_data asserts (RXF & DATAIE)", to_X01(irq_data), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_RX, rdw);
        w1c(x"00000010");
        wait for 2 * PERIOD;
        sb.check_bit("G8: irq_data drops after W1C RXF", to_X01(irq_data), '0');
        sb.check_bit("G8: irq_ae still high (AE sources remain)", to_X01(irq_ae), '1');
        w1c(x"000007CC");
        wait for 2 * PERIOD;
        sb.check_bit("G8: irq_ae drops once all AE sources cleared", to_X01(irq_ae), '0');

        -- Mask a pending interrupt
        set_cr('1', '0', '0', '1', '1', SAD, "0000000");
        cfg_wdata(0) <= x"55";
        launch(I2CT_OP_XFER, false, true, SAD, '0', 1);
        finish;
        wait for 2 * PERIOD;
        sb.check_bit("G8: irq_ae high before masking", to_X01(irq_ae), '1');
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        wait for 2 * PERIOD;
        sb.check_bit("G8: irq_ae masked by AEIE=0 (flags still pending)", to_X01(irq_ae), '0');
        sb.check_bit("G8: irq_data masked by DATAIE=0", to_X01(irq_data), '0');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G8: AMF still pending under the mask", to_X01(rdw(I2CT_SR_AMF)), '1');
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_RX, rdw);
        w1c(x"000007DC");

        -- === Event output ===
        -- The event does not depend on the interrupt enables
        report "=== GROUP G-EV: EVFAB tap (evt_amf) ===" severity note;

        -- One transfer gives one pulse of one cycle
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        evt_amf_mon_reset;
        launch(I2CT_OP_XFER, false, true, SAD, '0', 0);
        finish;
        sb.check_true("G-EV a1: evt_amf pulses exactly once on address match", evt_amf_starts = 1);
        sb.check_true("G-EV a2: that evt_amf pulse is exactly one clk wide", evt_amf_highs = 1);
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G-EV a3: AMF sticky set as before", to_X01(rdw(I2CT_SR_AMF)), '1');

        -- A flag that is already set must not block the pulse
        evt_amf_mon_reset;
        launch(I2CT_OP_XFER, false, true, SAD, '0', 0);
        finish;
        sb.check_true("G-EV b1: evt_amf pulses again with AMF already sticky-set", evt_amf_starts = 1);
        sb.check_true("G-EV b2: that pulse is still exactly one clk wide", evt_amf_highs = 1);
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_SR, rdw);
        sb.check_bit("G-EV b3: AMF still reads 1 (never W1C'd since a1)", to_X01(rdw(I2CT_SR_AMF)), '1');
        w1c(x"000007DC");

        -- Pulse with the interrupt disabled
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        evt_amf_mon_reset;
        launch(I2CT_OP_XFER, false, true, SAD, '0', 0);
        finish;
        sb.check_true("G-EV c1: evt_amf pulses with AEIE=0 (pre-IE tap)", evt_amf_starts = 1);
        wait for 2 * PERIOD;
        sb.check_bit(
            "G-EV c2: irq_ae stays low despite the pulse (AEIE=0 masks the IRQ, not the tap)",
            to_X01(irq_ae),
            '0');
        w1c(x"000007DC");

        -- No pulse for another address
        evt_amf_mon_reset;
        launch(I2CT_OP_XFER, false, true, "0101010", '0', 0);
        finish;
        sb.check_true("G-EV d1: no evt_amf pulse over a non-matching address",
                      evt_amf_starts = 0 and evt_amf_highs = 0);

        -- A general call also pulses
        set_cr('1', '1', '0', '0', '0', SAD, "0000000");
        evt_amf_mon_reset;
        launch(I2CT_OP_XFER, false, true, "0000000", '0', 0);
        finish;
        sb.check_true("G-EV d2: a general call also pulses evt_amf exactly once (gc sets amf too)",
                      evt_amf_starts = 1 and evt_amf_highs = 1);
        w1c(x"000007DC");

        -- No pulse on a quiet bus
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        evt_amf_mon_reset;
        wait for 40 * PERIOD;
        sb.check_true("G-EV e1: evt_amf stays 0 over a quiet window with no transaction",
                      evt_amf_starts = 0 and evt_amf_highs = 0);

        -- Stretching switched off while the target waits for a byte
        report "=== GROUP G-CSEN: CSEN cleared during a transmit stretch ===" severity note;
        set_cr('1', '0', '1', '0', '0', SAD, "0000000");
        cfg_rd_ack(0) <= '0';
        launch(I2CT_OP_XFER, false, true, SAD, '1', 1);
        wait_stretch(ok);
        sb.check_true("G-CSEN: target stretches with no byte loaded", ok);
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        finish;
        sb.check_bit("G-CSEN: SCL released after CSEN is cleared", to_X01(obs_timeout), '0');
        sb.check_slv("G-CSEN: host reads the underrun byte", obs_rdata(0), x"FF");
        w1c(x"000007DC");

        -- Second byte written around the cycle where the first one is sent
        -- It may replace or follow the first byte, but never vanish
        report "=== GROUP G-TXRACE: transmit write against transmit load ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        for d in 20 to 44 loop
            bus_write(clk, pbus, I2CT_SLOT_TX, x"00000031");
            cfg_rd_ack(0) <= '1';
            cfg_rd_ack(1) <= '0';
            launch(I2CT_OP_XFER, false, true, SAD, '1', 2);

            -- Skip the START and the address bits
            for i in 0 to 8 loop
                wait until scl_bus_x01 = '0' for 100 * PERIOD;
            end loop;
            wait for d * PERIOD;
            bus_write(clk, pbus, I2CT_SLOT_TX, x"00000042");
            finish;
            sb.check_true("G-TXRACE: byte written " & integer'image(d) & " cycles after the address",
                          obs_rdata(0) = x"42" or (obs_rdata(0) = x"31" and obs_rdata(1) = x"42"));
            w1c(x"000007DC");
        end loop;

        -- Negative control: this one check must fail
        report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
        set_cr('1', '0', '0', '0', '0', SAD, "0000000");
        cfg_wdata(0) <= x"A5";
        launch(I2CT_OP_XFER, false, true, SAD, '0', 1);
        finish;
        bus_read(clk, pbus, rdata_out, I2CT_SLOT_RX, rdw);
        sb.check_slv("NEGATIVE CONTROL: wrong expected RX byte (must FAIL)", rdw(7 downto 0), x"00");
        w1c(x"000007DC");

        -- Pass only if the negative control is the single failure
        wait for 1 us;
        sb.report_summary("I2CTARGET TB");

        if sb.errors = 1 then
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   I2CTARGET_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   I2CTARGET TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   I2CTARGET_TB FAIL (expected exactly 1 failure [negative control], got " &
                integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        tb_done <= true;
        stop;
        wait;
    end process stim_proc;

end architecture sim;

-- I2CTarget_rand_tb: random test against a reference model
-- A host with random timing and firmware on any cycle share the target
-- Every output and register read is checked each cycle

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.i2ct_bfm_pkg.all;

-- === Random testbench ===
entity I2CTarget_rand_tb is
    generic (
        SEED : positive := 1;
        NTX  : natural  := 1200
    );
end entity I2CTarget_rand_tb;

architecture sim of I2CTarget_rand_tb is

    -- === Types and signals ===
    constant PERIOD : time := 20 ns;
    subtype word is std_logic_vector(31 downto 0);
    subtype byte is std_logic_vector(7 downto 0);

    -- Clock, register bus and I2C lines
    signal clk      : std_logic := '0';
    signal resetn   : std_logic := '0';
    signal bus_s    : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata    : word;
    signal irq_ae   : std_logic;
    signal irq_data : std_logic;
    signal evt_amf  : std_logic;
    signal sda_dir  : std_logic;
    signal scl_dir  : std_logic;
    signal host_sda : std_logic := '1';
    signal host_scl : std_logic := '1';
    signal sda      : std_logic;
    signal scl      : std_logic;
    signal cycle    : natural := 0;
    signal finished : boolean := false;

    -- Settings the host asks the firmware to program
    signal want_cr  : word := (others => '0');
    signal want_wdg : word := (others => '0');
    signal cfg_req  : boolean := false;
    signal cfg_ack  : boolean := false;

    -- Longest pause between firmware accesses
    signal fw_delay : natural := 20;

    -- Polite firmware only serves flags, lazy firmware lets the buffer overrun
    signal fw_polite : boolean := true;
    signal fw_lazy   : boolean := false;

    -- Toggles near a bus edge to ask for a register access
    signal poke : boolean := false;

    -- Model state for the host checks
    signal on_s : std_logic := '0';

    -- Counts each time the target joins or leaves a transfer
    signal epoch : natural := 0;
    signal ack_s : std_logic := '0';
    signal tx_s  : byte := x"FF";

    -- Byte logs
    constant LOG_N : natural := 256;
    type state_t is (
        OPEN_B,
        ACKED,
        DROPPED
    );
    type hlog_t is array (0 to LOG_N-1) of state_t;
    signal h_log   : hlog_t := (others => DROPPED);

    -- Bytes sent by the host, and stray bytes that cut transfers can leave
    signal h_n     : natural := 0;
    signal h_stray : natural := 0;

    -- Bytes seen by the firmware, and flag clears that can lose one
    signal f_n     : natural := 0;
    signal f_blind : natural := 0;

    -- Bytes written by the firmware
    signal t_n     : natural := 0;

    -- === Helper functions ===
    -- Byte n of a stream, never all ones
    function nth(n : natural) return byte is
    begin
        return std_logic_vector(to_unsigned((n * 37 + 11) mod 255, 8));
    end function;

    -- Natural to a 32-bit word
    function w32(n : natural) return word is
    begin
        return std_logic_vector(to_unsigned(n, 32));
    end function;

    -- Stop the run with the seed and cycle
    procedure fail(
        cyc : natural;
        msg : string) is
    begin
        report "I2CTARGET_RAND_TB FAIL SEED=" & integer'image(SEED) & " cycle=" & integer'image(cyc) & ": " & msg
            severity failure;
    end procedure;

begin

    -- === Clock and device under test ===
    clk <= not clk after PERIOD / 2;
    sda <= host_sda and not sda_dir;
    scl <= host_scl and not scl_dir;

    -- The I2C target
    dut : entity work.I2CTarget
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_ae      => irq_ae,
            irq_data    => irq_data,
            ClkMem      => clk,
            EnMemPeriph => bus_s.en_mem,
            WEn         => bus_s.wen,
            MABPart     => bus_s.addr_periph,
            wdata       => bus_s.write_data,
            rdata_out   => rdata,
            SDA_IN      => sda,
            SDA_DIR     => sda_dir,
            SCL_IN      => scl,
            SCL_DIR     => scl_dir,
            evt_amf     => evt_amf
        );

    -- === Reference model ===
    -- Predicts every output and register from the bus
    model : process

        -- What the target is doing
        type mode_t is (
            OFF,
            ADDR,
            RX,
            TX
        );
        type pipe_t is array (2 downto 0) of word;
        variable mode : mode_t := OFF;

        -- Clock rises in this nine-bit frame
        variable pos : natural := 0;
        variable sh  : byte := x"00";
        variable ack : std_logic := '0';

        -- A byte is wanted, a byte is staged
        variable load : std_logic := '0';
        variable hold : std_logic := '0';

        -- Stretching until the receive flag clears
        variable rx_wait   : std_logic := '0';
        variable hold_d    : byte := x"00";
        variable tx_d      : byte := x"00";
        variable rx_d      : byte := x"00";
        variable host_nack : std_logic := '0';
        variable sr        : word := (others => '0');
        variable clr       : word := (others => '0');
        variable cr        : word := (others => '0');
        variable wdg       : word := (others => '0');
        variable tx_reg    : byte := x"00";
        variable clr_p     : pipe_t := (others => (others => '0'));
        variable tx_p      : std_logic_vector(2 downto 0) := "000";
        variable x_sda     : std_logic := '0';
        variable x_scl     : std_logic := '0';
        variable x_evt     : std_logic := '0';
        variable low_n     : natural := 0;
        variable d1        : std_logic := '1';
        variable d2        : std_logic := '1';
        variable d3        : std_logic := '1';
        variable c1        : std_logic := '1';
        variable c2        : std_logic := '1';
        variable c3        : std_logic := '1';
        variable rise      : std_logic;
        variable fall      : std_logic;
        variable was_busy  : std_logic;
        variable was_on    : std_logic;
        variable was_rxf   : std_logic;
        variable match     : boolean;
        variable gc        : boolean;
        variable rd_chk    : boolean := false;
        variable rd_exp    : word;
        variable slot      : natural;
        variable lost      : natural;
        variable n_hit     : natural := 0;
        variable n_ovf     : natural := 0;
        variable n_rst     : natural := 0;
        variable n_err     : natural := 0;
        variable n_ff      : natural := 0;
        variable n_str     : natural := 0;

        -- Fail when a condition does not hold
        procedure chk(
            ok  : boolean;
            msg : string) is
        begin
            if not ok then fail(cycle, msg); end if;
        end procedure;

        -- Enter a mode with the bit counters cleared
        procedure restart(m : mode_t) is
        begin
            mode := m;
            pos := 0;
            load := '0';
            rx_wait := '0';
            x_sda := '0';
            x_scl := '0';
        end procedure;
    begin
        wait until resetn = '1';
        loop
            wait until rising_edge(clk);
            cycle <= cycle + 1;

            sr(I2CT_SR_TXE) := load and not hold;
            chk(sda_dir = x_sda, "SDA_DIR is " & std_logic'image(sda_dir));
            chk(scl_dir = x_scl, "SCL_DIR is " & std_logic'image(scl_dir));
            chk(evt_amf = x_evt, "evt_amf is " & std_logic'image(evt_amf));
            chk(irq_ae = (any(sr and x"000007CC") and cr(I2CT_CR_AEIE)), "irq_ae is " & std_logic'image(irq_ae));
            chk(irq_data = (any(sr and x"00000030") and cr(I2CT_CR_DATAIE)), "irq_data is " & std_logic'image(irq_data));
            chk(
                not rd_chk or rdata = rd_exp,
                "slot " & integer'image(slot) & " reads " & hex(rdata) & ", expected " & hex(rd_exp));
            x_evt := '0';

            -- Expected value of a register read
            slot   := to_integer(unsigned(bus_s.addr_periph));
            rd_chk := bus_s.en_mem = '0' and bus_s.wen = "1111";
            case slot is
                when I2CT_SLOT_CR  => rd_exp := cr;
                when I2CT_SLOT_SR  =>
                    rd_exp := sr;
                    rd_exp(I2CT_SR_TXE) := sr(I2CT_SR_TXE) and not any(tx_p);
                when I2CT_SLOT_TX  => rd_exp := x"000000" & tx_reg;
                when I2CT_SLOT_RX  => rd_exp := x"000000" & rx_d;
                when I2CT_SLOT_WDG => rd_exp := wdg;
                when others        => rd_exp := (others => '0');
            end case;

            rise     := c2 and not c3;
            fall     := c3 and not c2;
            was_busy := sr(I2CT_SR_BUSY);
            was_rxf  := sr(I2CT_SR_RXF);
            was_on   := '0' when mode = OFF else '1';

            sr := sr and not clr_p(2);

            -- A disabled target drops the transfer
            if cr(I2CT_CR_EN) = '0' then
                restart(OFF);
                sr(I2CT_SR_BUSY) := '0';
                low_n := 0;
                if tx_p(2) = '1' then
                    hold := '1';
                    hold_d := tx_reg;
                end if;
            else
                -- A wanted byte: send the staged one, stretch, or send all ones
                if load = '1' then
                    if hold = '1' then
                        tx_d := hold_d;
                        hold := '0';
                        load := '0';
                        x_scl := '0';
                        x_sda := not tx_d(7);
                    elsif cr(I2CT_CR_CSEN) = '1' then
                        if x_scl = '0' then n_str := n_str + 1; end if;
                        x_scl := '1';
                    else
                        tx_d := x"FF";
                        load := '0';
                        x_scl := '0';
                        x_sda := '0';
                        n_ff := n_ff + 1;
                    end if;
                end if;

                -- A byte written as the last one leaves stays staged
                if tx_p(2) = '1' then
                    hold := '1';
                    hold_d := tx_reg;
                end if;
                if rx_wait = '1' and was_rxf = '0' then
                    rx_wait := '0';
                    x_scl := '0';
                end if;

                -- Count bits, match the address and take received bytes
                if mode /= OFF and rise = '1' then
                    pos := pos + 1;
                    if mode /= TX and pos <= 8 then
                        sh := sh(6 downto 0) & d2;
                    end if;
                    if mode = ADDR and pos = 8 then
                        match := true;
                        for i in 0 to 6 loop
                            if cr(I2CT_CR_SADM_LO + i) = '0' and cr(I2CT_CR_SAD_LO + i) /= sh(i + 1) then match := false; end if;
                        end loop;
                        gc := cr(I2CT_CR_GCEN) = '1' and sh = x"00";
                        if match or gc then
                            ack := '1';
                            x_evt := '1';
                            n_hit := n_hit + 1;
                            sr(I2CT_SR_AMF) := '1';
                            sr(I2CT_SR_TM)  := sh(0);
                            if gc then sr(I2CT_SR_GCF) := '1'; end if;
                        else
                            mode := OFF;
                        end if;
                    elsif mode = RX and pos = 8 then
                        ack := not was_rxf;
                        if ack = '1' then
                            rx_d := sh;
                            sr(I2CT_SR_RXF) := '1';
                        else
                            sr(I2CT_SR_OVF) := '1';
                            sr(I2CT_SR_NACKF) := '1';
                            n_ovf := n_ovf + 1;
                        end if;
                    elsif mode = TX and pos = 9 then
                        host_nack := d2;
                        if d2 = '1' then sr(I2CT_SR_NACKF) := '1'; end if;
                    end if;

                -- Drive acknowledge and data bits after a falling clock
                elsif mode /= OFF and fall = '1' then
                    if pos = 9 then
                        x_sda := '0';
                        pos := 0;
                        if mode = RX and cr(I2CT_CR_CSEN) = '1' and was_rxf = '1' then
                            rx_wait := '1';
                            x_scl := '1';
                            n_str := n_str + 1;
                        elsif mode = ADDR and sr(I2CT_SR_TM) = '0' then
                            mode := RX;
                        elsif mode = ADDR then
                            mode := TX;
                            load := '1';
                        elsif mode = TX and host_nack = '1' then
                            mode := OFF;
                        elsif mode = TX then
                            load := '1';
                        end if;
                    elsif mode = TX and pos = 8 then
                        x_sda := '0';
                    elsif mode = TX and pos > 0 then
                        x_sda := not tx_d(7 - pos);
                    elsif mode /= TX and pos = 8 then
                        x_sda := ack;
                    end if;
                end if;

                -- STOP and START
                if c2 = '1' and c3 = '1' and d2 = '1' and d3 = '0' then
                    restart(OFF);
                    sr(I2CT_SR_STOPF) := '1';
                    sr(I2CT_SR_BUSY)  := '0';
                elsif c2 = '1' and c3 = '1' and d2 = '0' and d3 = '1' then
                    restart(ADDR);
                    if was_busy = '1' then
                        sr(I2CT_SR_RSTARTF) := '1';
                        n_rst := n_rst + 1;
                    end if;
                    sr(I2CT_SR_BUSY) := '1';
                end if;

                -- A clock held low too long ends the transfer
                if was_busy = '0' or c2 = '1' then
                    low_n := 0;
                elsif unsigned(wdg) /= 0 then
                    low_n := low_n + 1;
                    if low_n = 256 * (to_integer(unsigned(wdg)) + 1) then
                        restart(OFF);
                        sr(I2CT_SR_ERRF) := '1';
                        sr(I2CT_SR_BUSY) := '0';
                        low_n := 0;
                        n_err := n_err + 1;
                    end if;
                end if;
            end if;

            -- Input synchronizers
            d3 := d2;
            d2 := d1;
            d1 := sda;
            c3 := c2;
            c2 := c1;
            c1 := scl;

            clr  := (others => '0');
            tx_p := tx_p(1 downto 0) & '0';

            -- Register writes
            if bus_s.en_mem = '0' and bus_s.wen = "0000" then
                case slot is
                    when I2CT_SLOT_CR  => cr     := bus_s.write_data and x"007F7F1F";
                    when I2CT_SLOT_SR  => clr    := bus_s.write_data and x"000007DC";
                    when I2CT_SLOT_TX  =>
                        tx_reg := bus_s.write_data(7 downto 0);
                        tx_p(0) := '1';
                    when I2CT_SLOT_WDG => wdg    := bus_s.write_data and x"0000FFFF";
                    when others        => null;
                end case;
            end if;
            clr_p := clr_p(1 downto 0) & clr;

            on_s  <= '0' when mode = OFF else '1';
            if (mode = OFF) = (was_on = '1') then epoch <= epoch + 1; end if;
            ack_s <= ack;
            tx_s  <= tx_d;

            -- End of the test: no acknowledged byte may be missing
            if finished then
                lost := 0;
                for i in f_n to h_n - 1 loop
                    if h_log(i mod LOG_N) = ACKED then lost := lost + 1; end if;
                end loop;
                chk(lost <= f_blind, "an acknowledged byte never reached the firmware");
                chk(NTX < 1000 or (n_hit > 0 and n_ovf > 0 and n_rst > 0 and n_err > 0 and n_ff > 0 and n_str > 0),
                    "the stimulus missed a case");
                report "SEED=" & integer'image(SEED) & " cycles=" & integer'image(cycle) & " matches=" & integer'image(n_hit)
                    & " host bytes=" & integer'image(h_n) & " target bytes=" & integer'image(t_n)
                    & " overruns=" & integer'image(n_ovf) & " underruns=" & integer'image(n_ff)
                    & " stretches=" & integer'image(n_str) & " repeated starts=" & integer'image(n_rst)
                    & " watchdog=" & integer'image(n_err);
                report "I2CTARGET_RAND_TB: ALL CHECKS PASSED";
                stop;
                wait;
            end if;
        end loop;
    end process;

    -- === Firmware model ===
    -- Programs the target and serves its flags, with random disturbances
    firmware : process
        variable s1     : positive;
        variable s2     : positive;
        variable v      : word := (others => '0');
        variable cr     : word := (others => '0');
        variable n      : natural;
        variable strays : natural := 0;
        variable losses : natural := 0;
        variable poked  : boolean := false;

        -- Random integer from lo to hi
        impure function ri(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(trunc(r * real(hi - lo + 1)));
        end function;

        -- True with a chance given in thousandths
        impure function chance(permille : natural) return boolean is
        begin
            return ri(1, 1000) <= permille;
        end function;

        -- Wait one cycle
        procedure tick is
        begin
            wait until falling_edge(clk);
        end procedure;

        -- Write one register
        procedure wr(
            slot : natural;
            data : word) is
        begin
            bus_s <= (
                en_mem      => '0',
                wen         => "0000",
                addr_periph => std_logic_vector(to_unsigned(slot, 6)),
                write_data  => data
            );
            tick;
            bus_s <= PERIPH_BUS_IDLE;
        end procedure;

        -- Pause, but answer a poke at once with one random access
        procedure idle(k : natural) is
        begin
            for i in 1 to k loop
                tick;
                if poke /= poked and k > 4 then
                    poked := poke;
                    case ri(0, 3) is
                        when 0      => f_blind <= f_blind + 1;
                                       wr(I2CT_SLOT_SR, x"000007DC");
                        when 1      => wr(I2CT_SLOT_SR, x"000007CC");
                        when 2      => t_n <= t_n + 1;
                                       wr(I2CT_SLOT_TX, x"000000" & nth(t_n));
                        when others => cr(I2CT_CR_CSEN) := not cr(I2CT_CR_CSEN);
                                       wr(I2CT_SLOT_CR, cr);
                    end case;
                    for j in 1 to 4 loop tick; end loop;
                end if;
            end loop;
        end procedure;

        -- Read one register
        procedure rd(slot : natural) is
        begin
            bus_s <= (
                en_mem      => '0',
                wen         => "1111",
                addr_periph => std_logic_vector(to_unsigned(slot, 6)),
                write_data  => x"FFFFFFFF"
            );
            tick;
            v     := rdata;
            bus_s <= PERIPH_BUS_IDLE;
        end procedure;

        -- Send the next byte and leave a gap, as the real bus does
        procedure send_next is
        begin
            t_n <= t_n + 1;
            wr(I2CT_SLOT_TX, x"000000" & nth(t_n));
            idle(3);
        end procedure;

        -- Match a received byte to the host log and detect lost bytes
        procedure take(b : byte) is
        begin
            n := f_n;
            while n < h_n and nth(n) /= b loop
                n := n + 1;
            end loop;

            -- A cut transfer can leave a stray byte
            if n = h_n or h_log(n mod LOG_N) = DROPPED then
                strays := strays + 1;
                if strays > h_stray then fail(cycle, "received a byte the host never sent, or one twice"); end if;
                return;
            end if;
            for i in f_n to n - 1 loop
                if h_log(i mod LOG_N) = ACKED then losses := losses + 1; end if;
            end loop;
            if losses > f_blind then fail(cycle, "an acknowledged byte was lost"); end if;
            f_n <= n + 1;
        end procedure;

        -- Serve the receive and transmit flags once
        procedure serve is
        begin
            rd(I2CT_SLOT_SR);
            if v(I2CT_SR_RXF) = '1' then
                idle(ri(0, 1) * ri(0, fw_delay));
                rd(I2CT_SLOT_RX);
                take(v(7 downto 0));
                wr(I2CT_SLOT_SR, w32(2**I2CT_SR_RXF));
                idle(4);
            elsif v(I2CT_SR_TXE) = '1' then
                idle(ri(0, 1) * ri(0, fw_delay));
                send_next;
            end if;
        end procedure;

    begin
        s1 := SEED;
        s2 := 104729;
        wait until resetn = '1';
        idle(4);
        loop
            -- New settings requested by the host
            if cfg_req /= cfg_ack then
                cr := want_cr;
                wr(I2CT_SLOT_WDG, want_wdg);
                wr(I2CT_SLOT_CR, cr);
                idle(4);
                cfg_ack <= cfg_req;
            end if;
            if not fw_lazy or chance(100) then serve; end if;

            -- Disturbances: stray clears, toggled enables, spare accesses
            if not fw_polite then
                case ri(0, 19) is
                    when 0 to 3 => wr(I2CT_SLOT_SR, w32(ri(0, 2047)) and not w32(2**I2CT_SR_RXF));
                    when 4      => if chance(200) then send_next; end if;
                    when 5      => cr(I2CT_CR_CSEN) := cr(I2CT_CR_CSEN) xor to_unsigned(ri(0, 1), 1)(0);
                                   wr(I2CT_SLOT_CR, cr);
                    when 6      => cr(4 downto 3) := std_logic_vector(to_unsigned(ri(0, 3), 2));
                                   wr(I2CT_SLOT_CR, cr);
                    when 7      => if chance(60) then
                                       wr(I2CT_SLOT_CR, cr and not w32(1));
                                       idle(ri(0, 1) * ri(0, 60));
                                       wr(I2CT_SLOT_CR, cr);
                                   end if;
                    when 8      => rd(ri(0, 7));
                    when others => null;
                end case;
            end if;
            idle(ri(0, 1) * ri(0, fw_delay));
        end loop;
    end process;

    -- === Host model ===
    -- Drives the bus with random timing and checks what it reads back
    host : process
        variable s1   : positive;
        variable s2   : positive;
        variable half : time;

        -- Clock pulses left before the transfer is cut, negative for never
        variable cut    : integer;
        variable e0     : natural;
        variable target : byte;

        -- Data line and target state in the middle of the high phase
        variable got    : std_logic;
        variable got_on : std_logic;

        -- Target bytes seen so far
        variable last_t : natural := 0;
        variable cr     : word;
        variable b      : byte;
        variable full   : boolean;
        variable steal  : boolean;

        -- Random integer from lo to hi
        impure function ri(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(trunc(r * real(hi - lo + 1)));
        end function;

        -- True with a chance given in thousandths
        impure function chance(permille : natural) return boolean is
        begin
            return ri(1, 1000) <= permille;
        end function;

        -- A high level with a chance given in thousandths
        impure function coin(permille : natural) return std_logic is
        begin
            if chance(permille) then
                return '1';
            else
                return '0';
            end if;
        end function;

        -- Wait, but never land on a clock edge
        procedure pause(t : time) is
        begin
            wait for t;
            if now mod (PERIOD / 2) = 0 ns then wait for 1 ps; end if;
        end procedure;

        -- Pause for a random time, in hundredths of a cycle
        procedure clocks(
            lo : natural;
            hi : natural) is
        begin
            pause(ri(lo, hi) * (PERIOD / 100));
        end procedure;

        -- Ask the firmware for an access that lands near the coming bus edge
        variable nudge_rate : natural := 100;
        procedure nudge(t : time) is
        begin
            if not fw_polite and chance(nudge_rate) then
                poke <= transport not poke after t - ri(0, 500) * (PERIOD / 100);
            end if;
        end procedure;

        -- Release SCL and wait for the target to let it rise
        procedure scl_up is
        begin
            host_scl <= '1';
            wait for 1 ps;
            if scl /= '1' then wait until scl = '1' for 20000 * PERIOD; end if;
            if scl /= '1' then fail(cycle, "the target holds SCL for ever"); end if;
            if now mod (PERIOD / 2) < 10 ps then wait for 10 ps; end if;
        end procedure;

        -- One clock pulse that samples the data line
        procedure pulse(level : std_logic) is
            variable hold_t : time := ri(0, 300) * (PERIOD / 100);
            variable e      : natural;
        begin
            pause(hold_t);
            host_sda <= level;
            nudge(half - hold_t);
            pause(half - hold_t);
            if chance(4) then clocks(0, 90000); end if;
            scl_up;
            e := epoch;
            pause(half / 2);
            got    := sda;
            got_on := on_s;
            nudge(half - half / 2);
            pause(half - half / 2);
            if sda /= got and epoch = e then fail(cycle, "SDA moved while SCL was high"); end if;
            host_scl <= '0';
            if cut > 0 then cut := cut - 1; end if;
        end procedure;

        -- START from a low clock, false when the target drives the data line
        procedure start(ok : out boolean) is
        begin
            host_sda <= '1';
            pause(half);
            scl_up;
            nudge(half);
            pause(half);
            ok := sda = '1';
            if sda = '1' then
                host_sda <= '0';
                pause(half);
            end if;
            host_scl <= '0';
        end procedure;

        -- STOP, clocking on while the target holds the data line low
        procedure finish_stop is
            variable tries : natural := 0;
        begin
            loop
                host_sda <= '0';
                pause(half);
                scl_up;
                nudge(half);
                pause(half);
                host_sda <= '1';
                pause(half);
                exit when sda = '1';

                -- The target is sending a 0: clock it on
                loop
                    host_scl <= '0';
                    pause(half);
                    scl_up;
                    pause(half);
                    exit when sda = '1';
                    tries := tries + 1;
                    if tries > 40 then fail(cycle, "the target holds SDA for ever"); end if;
                end loop;
                host_scl <= '0';
            end loop;
        end procedure;

        -- A very short pulse on one line
        procedure glitch is
        begin
            if host_scl = '1' then
                host_sda <= not host_sda;
                clocks(20, 350);
                host_sda <= not host_sda;
                clocks(20, 350);
            else
                clocks(800, 1000);
                host_scl <= '1';
                clocks(20, 350);
                host_scl <= '0';
                clocks(800, 1000);
            end if;
        end procedure;

        -- Pick random target settings and hand them to the firmware
        procedure configure is
        begin
            cr := i2ct_mk_cr(
                '1',
                coin(500),
                coin(600),
                '1',
                '1',
                std_logic_vector(to_unsigned(ri(0, 127), 7)),
                "0000000");
            if chance(300) then
                cr(I2CT_CR_SADM_LO + 6 downto I2CT_CR_SADM_LO) := std_logic_vector(to_unsigned(2**ri(0, 7) - 1, 7));
            end if;
            want_cr   <= cr;
            want_wdg  <= w32(ri(1, 2)) when chance(300) else w32(0);
            fw_polite <= chance(300);
            fw_lazy   <= chance(250);
            fw_delay  <= 2 ** ri(0, 9);
            cfg_req   <= not cfg_req;
            wait until cfg_req = cfg_ack;
            half := ri(1200, 1200 * 2**ri(0, 2)) * (PERIOD / 100);
        end procedure;

        -- One addressed transfer, which returns early when it is cut
        procedure transfer(
            rnw    : std_logic;
            nbytes : natural) is
        begin
            if chance(800) then
                target := cr(I2CT_CR_SAD_LO + 6 downto I2CT_CR_SAD_LO) & rnw;
                target(7 downto 1) := target(7 downto 1) xor
                    (cr(I2CT_CR_SADM_LO + 6 downto I2CT_CR_SADM_LO) and std_logic_vector(to_unsigned(ri(0, 127), 7)));
            elsif chance(500) then
                target := "0000000" & rnw;
            else
                target := std_logic_vector(to_unsigned(ri(0, 127), 7)) & rnw;
            end if;
            for i in 7 downto 0 loop
                if cut = 0 then return; end if;
                pulse(target(i));
            end loop;
            if cut = 0 then return; end if;
            pulse('1');
            if got = got_on then fail(cycle, "wrong acknowledge of the address"); end if;
            e0 := epoch;

            -- Data bytes
            for k in 1 to nbytes loop
                if rnw = '0' then
                    b := nth(h_n);
                    for i in 7 downto 0 loop
                        if cut = 0 then return; end if;
                        if i = 0 then
                            h_log(h_n mod LOG_N) <= OPEN_B;
                            h_n <= h_n + 1;
                            nudge_rate := 700;
                        end if;
                        pulse(b(i));
                        nudge_rate := 100;
                    end loop;
                    if cut = 0 then return; end if;
                    full := epoch = e0 and on_s = '1';
                    pulse('1');
                    if full and epoch = e0 and got = ack_s then fail(cycle, "wrong acknowledge of a data byte"); end if;
                    if not full and got = '0' then fail(cycle, "a data byte was acknowledged by a target that is off"); end if;
                    if got = '0' then
                        h_log((h_n - 1) mod LOG_N) <= ACKED;
                    elsif full and epoch = e0 then
                        h_log((h_n - 1) mod LOG_N) <= DROPPED;
                    end if;
                else
                    b := x"FF";
                    for i in 7 downto 0 loop
                        if cut = 0 then return; end if;
                        pulse('1');
                        b(i) := got;
                    end loop;
                    if epoch = e0 and on_s = '1' then
                        if b /= tx_s then fail(cycle, "read " & hex(b) & " instead of " & hex(tx_s)); end if;
                        if b /= x"FF" then
                            while last_t < t_n and nth(last_t) /= b loop last_t := last_t + 1; end loop;
                            if last_t = t_n then fail(cycle, "a target byte was sent twice or never written"); end if;
                            last_t := last_t + 1;
                        end if;
                    elsif on_s = '0' and epoch = e0 and b /= x"FF" then
                        fail(cycle, "a target that is off drives data");
                    end if;
                    if cut = 0 then return; end if;
                    if k = nbytes then
                        pulse('1');
                    else
                        pulse('0');
                    end if;
                end if;
            end loop;
        end procedure;

        variable ok : boolean;
    begin
        -- First settings
        s1 := SEED;
        s2 := 7919;
        wait for 10 * PERIOD + 3 ns;
        resetn <= '1';
        configure;

        -- Random transfers, with new settings now and then
        for i in 1 to NTX loop
            if i mod 8 = 0 then
                wait for 40 * PERIOD;
                configure;
            end if;
            if chance(100) then
                glitch;
                pause(half);
            end if;

            -- START from the idle bus, then transfers joined by repeated STARTs
            host_sda <= '0';
            pause(half);
            host_scl <= '0';
            loop
                cut := ri(0, 40) when chance(300) else -1;
                transfer(coin(500), ri(0, 4));
                if cut = 0 then
                    h_stray <= h_stray + 1;
                    if chance(200) then
                        glitch;
                        h_stray <= h_stray + 2;
                    end if;
                end if;
                exit when chance(600);
                start(ok);
                exit when not ok;
            end loop;
            finish_stop;
            clocks(0, 3000);
        end loop;

        wait for 6000 * PERIOD;
        finished <= true;
        wait;
    end process;

end architecture sim;
