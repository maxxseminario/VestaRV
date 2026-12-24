-- VestaRV: 1-Wire testbench
-- Checks the 1-Wire master against a device model on a shared open-drain line
-- One negative control must fail in a healthy run

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.onewire_bfm_pkg.all;

entity OneWire_tb is
end entity OneWire_tb;

architecture sim of OneWire_tb is

    -- === Constants ===
    -- Clock and bus period
    constant PERIOD : time := 20 ns;

    -- Clock divider: keep it small for speed but not 0
    -- At 0 the input synchronizer is too slow for overdrive reads
    constant OW0DIV_VAL : natural := 3;
    constant TICKP      : time    := (OW0DIV_VAL + 1) * PERIOD;

    -- === Component declaration ===
    -- Declared here so that the bench compiles without the OneWire source
    component OneWire is
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            irq_ow      : out std_logic;
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);
            OW_DQ_IN    : in  std_logic;
            OW_DQ_OUT   : out std_logic;
            OW_DQ_DIR   : out std_logic
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Interrupt output
    signal irq_ow : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Data line: master side, resolved line and clean copy
    signal dut_dq_out : std_logic;
    signal dut_dq_dir : std_logic;
    signal dq_bus     : std_logic;
    signal dq_bus_x01 : std_logic;

    -- Model drive and settings for each operation
    signal model_dq_out : std_logic;
    signal model_dq_oe  : std_logic;
    signal target_cfg   : ow_target_cfg_t := OW_TARGET_CFG_IDLE;

    -- What the model saw
    signal obs_wbyte     : std_logic_vector(7 downto 0);
    signal obs_wbits     : natural;
    signal obs_viol_rstl : std_logic;
    signal obs_viol_w0l  : std_logic;
    signal obs_viol_w1l  : std_logic;
    signal obs_viol_rl   : std_logic;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks, time limit and shared line ===
    -- Clock and gated register bus clock
    clock_gen(clk, PERIOD);
    time_limit("ONEWIRE_TB", 20 ms);
    ClkMem <= clk when pbus.en_mem = '0' else '0';

    -- Open-drain line: any driver can pull it low
    dq_bus <= dut_dq_out   when dut_dq_dir = '1' else 'Z';
    dq_bus <= model_dq_out when model_dq_oe = '1' else 'Z';
    dq_bus <= 'H';

    -- The master compares against a strong 1, so remove the weak level
    dq_bus_x01 <= to_X01(dq_bus);

    -- === Device under test ===
    -- 1-Wire master
    dut : component OneWire
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_ow      => irq_ow,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            OW_DQ_IN    => dq_bus_x01,
            OW_DQ_OUT   => dut_dq_out,
            OW_DQ_DIR   => dut_dq_dir
        );

    -- Device model, which times the pulses on the master drive enable, not on the line
    model : entity work.OneWire_target_model
        port map (
            mon_dir         => dut_dq_dir,
            dq_out          => model_dq_out,
            dq_oe           => model_dq_oe,
            cfg             => target_cfg,
            cfg_tick_period => TICKP,
            obs_wbyte       => obs_wbyte,
            obs_wbits       => obs_wbits,
            obs_viol_rstl   => obs_viol_rstl,
            obs_viol_w0l    => obs_viol_w0l,
            obs_viol_w1l    => obs_viol_w1l,
            obs_viol_rl     => obs_viol_rl
        );

    -- === Test sequence ===
    -- Runs all test groups in order
    stim_proc : process
        variable rdw : std_logic_vector(31 downto 0);
        variable ok  : boolean;

        -- Start one operation
        procedure ow_launch(
            op     : std_logic_vector(2 downto 0);
            bitval : std_logic) is
        begin
            bus_write(clk, pbus, OW_SLOT_CMD, ow_mk_cmd(op, bitval));
        end procedure;

        -- Set up the model, run one operation and wait for its end
        procedure ow_run(
            op      : std_logic_vector(2 downto 0);
            ods     : std_logic                    := '0';
            bitval  : std_logic                    := '0';
            present : boolean                      := true;
            stuck   : boolean                      := false;
            pattern : std_logic_vector(7 downto 0) := x"00";
            corrupt : boolean                      := false) is
        begin
            ow_arm(target_cfg, op, ods, present, stuck, pattern, corrupt);
            ow_launch(op, bitval);
            ow_wait_busy_clear(clk, pbus, rdata_out, ok);
        end procedure;

        -- Write the control register
        procedure ow_set_cr(
            owen  : std_logic;
            ods   : std_logic := '0';
            tcie  : std_logic := '0';
            errie : std_logic := '0') is
        begin
            bus_write(clk, pbus, OW_SLOT_CR, ow_mk_cr(owen, ods, '0', tcie, errie));
        end procedure;

        -- Clear status flags and wait until the clear has taken effect
        procedure ow_w1c(mask : std_logic_vector(31 downto 0)) is
        begin
            bus_write(clk, pbus, OW_SLOT_SR, mask);
            wait for 4 * PERIOD;
        end procedure;

        -- Group G0: reset values
        procedure test_reset_values is
        begin
            report "=== GROUP G0: reset defaults ===" severity note;
            bus_read(clk, pbus, rdata_out, OW_SLOT_CR, rdw);
            sb.check_slv("G0: CR resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_slv("G0: SR resets to 0 (BUSY/TCIF/PRES/NOPRES/SHORT)", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, OW_SLOT_RX, rdw);
            sb.check_slv("G0: RX resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, OW_SLOT_DIV, rdw);
            sb.check_slv("G0: DIV resets to 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, OW_SLOT_SPU, rdw);
            sb.check_slv("G0: SPU (reserved) reads 0", rdw, x"00000000");
            bus_read(clk, pbus, rdata_out, 7, rdw);
            sb.check_slv("G0: slot 7 reads 0", rdw, x"00000000");
            sb.check_bit("G0: irq_ow = 0 out of reset", to_X01(irq_ow), '0');
        end procedure;

        -- Group G-LANE: byte lanes, with the master disabled so that nothing starts
        procedure test_byte_lanes is
        begin
            report "=== GROUP G-LANE: byte lanes ===" severity note;
            bus_write_lanes(clk, pbus, OW_SLOT_CMD, "1110", x"00000102");
            bus_read(clk, pbus, rdata_out, OW_SLOT_CMD, rdw);
            sb.check_slv(
                "G-LANE: a lane-0 CMD write moves OWBITVAL at bit 8 too (WIDEWR)",
                rdw,
                x"00000102");
            bus_write_lanes(clk, pbus, OW_SLOT_CR, "1110", x"0000001E");
            bus_read(clk, pbus, rdata_out, OW_SLOT_CR, rdw);
            sb.check_slv(
                "G-LANE: a lane-0 CR write moves OWERRIE..OWODS (OWEN left 0)",
                rdw,
                x"0000001E");
            bus_write_lanes(clk, pbus, OW_SLOT_CR, "1101", x"0000FF00");
            bus_read(clk, pbus, rdata_out, OW_SLOT_CR, rdw);
            sb.check_slv("G-LANE: CR ignores lane 1, which holds no stored bit", rdw, x"0000001E");

            -- Keep this value small: the running divider must count down before the next group
            bus_write_lanes(clk, pbus, OW_SLOT_DIV, "1101", x"00000100");
            bus_read(clk, pbus, rdata_out, OW_SLOT_DIV, rdw);
            sb.check_slv(
                "G-LANE: a lane-1 DIV write moves the whole OWDIV field (WIDEWR; the old decode dropped it)",
                rdw,
                x"00000100");
            bus_write_lanes(clk, pbus, OW_SLOT_CMD, "1011", x"00000000");
            bus_read(clk, pbus, rdata_out, OW_SLOT_CMD, rdw);
            sb.check_slv(
                "G-LANE: a lane-2 CMD write also moves the whole word (WIDEWR)",
                rdw,
                x"00000000");
        end procedure;

        -- Sets the divider before any bus operation
        procedure set_divider is
        begin
            ow_set_cr(owen => '0');
            bus_write(clk, pbus, OW_SLOT_DIV, std_logic_vector(to_unsigned(OW0DIV_VAL, 32)));

            -- Let the divider finish the old count
            wait for 300 * PERIOD;
        end procedure;

        -- Group G1: reset and presence
        procedure test_presence is
        begin
            report "=== GROUP G1: reset / presence ===" severity note;

            -- A command written while disabled is stored but not started
            ow_set_cr(owen => '0');
            ow_launch(OW_OP_WRBIT, '1');
            wait for 4 * PERIOD;
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit(
                "G1: launch suppressed while OWEN=0 (BUSY stays 0)",
                to_X01(rdw(OW_SR_BUSY)),
                '0');
            bus_read(clk, pbus, rdata_out, OW_SLOT_CMD, rdw);
            sb.check_slv(
                "G1: OW0CMD content always captured even when OWEN=0 (D8)",
                rdw,
                ow_mk_cmd(OW_OP_WRBIT, '1'));

            -- Reset pulse with a device present
            ow_set_cr(owen => '1');
            ow_arm(target_cfg, OW_OP_RESET);
            ow_launch(OW_OP_RESET, '0');
            wait for 2 * PERIOD;
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G1: BUSY asserts shortly after launch", to_X01(rdw(OW_SR_BUSY)), '1');
            ow_wait_busy_clear(clk, pbus, rdata_out, ok);
            sb.check_true("G1: BUSY clears (bounded wait)", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G1: PRES=1 with the model present", to_X01(rdw(OW_SR_PRES)), '1');
            sb.check_bit("G1: NOPRES=0 with the model present", to_X01(rdw(OW_SR_NOPRES)), '0');
            sb.check_bit("G1: SHORT=0 (clean reset)", to_X01(rdw(OW_SR_SHORT)), '0');
            sb.check_bit("G1: TCIF=1 at completion", to_X01(rdw(OW_SR_TCIF)), '1');
            sb.check_bit(
                "G1: model observed an in-window tRSTL pulse (STD)",
                to_X01(obs_viol_rstl),
                '0');
            ow_w1c(x"00000002");

            -- Reset pulse with no device
            ow_run(OW_OP_RESET, present => false);
            sb.check_true("G1: BUSY clears (no-device leg)", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G1: PRES=0 with no device", to_X01(rdw(OW_SR_PRES)), '0');
            sb.check_bit("G1: NOPRES=1 with no device", to_X01(rdw(OW_SR_NOPRES)), '1');
            sb.check_bit("G1: TCIF=1 at completion (no-device leg)", to_X01(rdw(OW_SR_TCIF)), '1');
            ow_w1c(x"0000000A");
        end procedure;

        -- Group G2: write a byte whose value shows the bit order
        procedure test_write_byte is
        begin
            report "=== GROUP G2: write byte ===" severity note;
            bus_write(clk, pbus, OW_SLOT_TX, x"0000000F");
            ow_run(OW_OP_WRBYTE);
            sb.check_true("G2: BUSY clears after WRBYTE", ok);
            sb.check_slv(
                "G2: model captured 0x0F, LSB-first order (asymmetric byte)",
                obs_wbyte,
                x"0F");
            sb.check_true("G2: model captured all 8 bits", obs_wbits = 8);
            sb.check_bit("G2: every write-0 pulse in the standard window", to_X01(obs_viol_w0l), '0');
            sb.check_bit("G2: every write-1 pulse in the standard window", to_X01(obs_viol_w1l), '0');
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G2: TCIF=1 at completion", to_X01(rdw(OW_SR_TCIF)), '1');
            ow_w1c(x"00000002");
        end procedure;

        -- Group G3: read a byte whose value shows the bit order
        procedure test_read_byte is
        begin
            report "=== GROUP G3: read byte ===" severity note;
            ow_run(OW_OP_RDBYTE, pattern => x"3C");
            sb.check_true("G3: BUSY clears after RDBYTE", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_RX, rdw);
            sb.check_slv(
                "G3: RX = model's driven pattern 0x3C, LSB-first assembly",
                rdw(7 downto 0),
                x"3C");
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G3: TCIF=1 at completion", to_X01(rdw(OW_SR_TCIF)), '1');
            ow_w1c(x"00000002");
        end procedure;

        -- Group G4: single bits
        procedure test_single_bits is
        begin
            report "=== GROUP G4: bit ops ===" severity note;

            -- Write a 0 bit
            ow_run(OW_OP_WRBIT);
            sb.check_true("G4: BUSY clears after WRBIT(0)", ok);
            sb.check_bit("G4: model sees WRBIT value 0 (tW0L-class pulse)", to_X01(obs_wbyte(0)), '0');
            sb.check_bit("G4: WRBIT(0) pulse in the standard tW0L window", to_X01(obs_viol_w0l), '0');
            ow_w1c(x"00000002");

            -- Write a 1 bit
            ow_run(OW_OP_WRBIT, bitval => '1');
            sb.check_true("G4: BUSY clears after WRBIT(1)", ok);
            sb.check_bit("G4: model sees WRBIT value 1 (tW1L-class pulse)", to_X01(obs_wbyte(0)), '1');
            sb.check_bit("G4: WRBIT(1) pulse in the standard tW1L window", to_X01(obs_viol_w1l), '0');
            ow_w1c(x"00000002");

            -- Read a 0 bit
            ow_run(OW_OP_RDBIT, pattern => x"00");
            sb.check_true("G4: BUSY clears after RDBIT (pattern 0)", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_RX, rdw);
            sb.check_bit("G4: RDBIT result 0", to_X01(rdw(0)), '0');
            ow_w1c(x"00000002");

            -- Read a 1 bit
            ow_run(OW_OP_RDBIT, pattern => x"01");
            sb.check_true("G4: BUSY clears after RDBIT (pattern 1)", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_RX, rdw);
            sb.check_bit("G4: RDBIT result 1", to_X01(rdw(0)), '1');
            ow_w1c(x"00000002");
        end procedure;

        -- Group G5: overdrive speed
        procedure test_overdrive is
        begin
            report "=== GROUP G5: overdrive re-run ===" severity note;
            ow_set_cr(owen => '1', ods => '1');

            -- Reset pulse
            ow_run(OW_OP_RESET, ods => '1');
            sb.check_true("G5: BUSY clears after OD RESET", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G5: OD RESET: PRES=1 with the model present", to_X01(rdw(OW_SR_PRES)), '1');
            sb.check_bit("G5: OD RESET: tRSTL pulse in the OD window", to_X01(obs_viol_rstl), '0');
            ow_w1c(x"00000002");

            -- Write a byte
            bus_write(clk, pbus, OW_SLOT_TX, x"000000A5");
            ow_run(OW_OP_WRBYTE, ods => '1');
            sb.check_true("G5: BUSY clears after OD WRBYTE", ok);
            sb.check_slv("G5: OD WRBYTE: model captured 0xA5", obs_wbyte, x"A5");
            sb.check_bit("G5: OD WRBYTE: write-0 pulses in the OD window", to_X01(obs_viol_w0l), '0');
            sb.check_bit("G5: OD WRBYTE: write-1 pulses in the OD window", to_X01(obs_viol_w1l), '0');
            ow_w1c(x"00000002");

            -- Read a byte
            ow_run(OW_OP_RDBYTE, ods => '1', pattern => x"5A");
            sb.check_true("G5: BUSY clears after OD RDBYTE", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_RX, rdw);
            sb.check_slv("G5: OD RDBYTE: RX = model's pattern 0x5A", rdw(7 downto 0), x"5A");
            sb.check_bit("G5: OD RDBYTE: read-initiate pulses in the OD window", to_X01(obs_viol_rl), '0');
            ow_w1c(x"00000002");

            -- Back to standard speed
            ow_set_cr(owen => '1');
        end procedure;

        -- Group G6: shorted line, and the timing check of the model
        procedure test_short is
        begin
            report "=== GROUP G6: error / short ===" severity note;

            -- Line stuck low: the short flag wins over the no-device flag
            ow_run(OW_OP_RESET, present => false, stuck => true);
            sb.check_true("G6: BUSY clears despite the stuck bus (fixed-tick FSM)", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G6: SHORT=1 (bus never returns high, A5)", to_X01(rdw(OW_SR_SHORT)), '1');
            sb.check_bit(
                "G6: NOPRES=0 -- SHORT wins, NOPRES suppressed (A5)",
                to_X01(rdw(OW_SR_NOPRES)),
                '0');
            sb.check_bit("G6: TCIF=1 at completion (SHORT leg)", to_X01(rdw(OW_SR_TCIF)), '1');
            ow_w1c(x"00000012");

            -- Check that the timing checker of the model can fire
            ow_run(OW_OP_RESET, corrupt => true);
            sb.check_true("G6: BUSY clears after the corrupt-window RESET", ok);
            sb.check_bit(
                "G6: model timing checker fires under the corrupt-window self-test",
                to_X01(obs_viol_rstl),
                '1');
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit(
                "G6: the DUT's own SHORT stays clear (only the model's checker was corrupted)",
                to_X01(rdw(OW_SR_SHORT)),
                '0');
            ow_w1c(x"00000002");
        end procedure;

        -- Group G7: interrupts and how their flags clear
        procedure test_interrupts is
        begin
            report "=== GROUP G7: IRQ demux / W1C ===" severity note;

            -- Completion interrupt only
            ow_set_cr(owen => '1', tcie => '1');
            ow_run(OW_OP_RESET);
            sb.check_true("G7: BUSY clears (TCIE leg)", ok);
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_ow asserts (TCIF & TCIE)", to_X01(irq_ow), '1');
            ow_w1c(x"00000002");
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_ow drops after W1C TCIF", to_X01(irq_ow), '0');

            -- Error interrupt only
            ow_set_cr(owen => '1', errie => '1');
            ow_run(OW_OP_RESET, present => false);
            sb.check_true("G7: BUSY clears (ERRIE leg)", ok);
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_ow asserts (NOPRES & ERRIE)", to_X01(irq_ow), '1');
            ow_w1c(x"0000000A");
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_ow drops after clearing NOPRES", to_X01(irq_ow), '0');

            -- Both pending: the interrupt drops only when both flags are clear
            ow_set_cr(owen => '1', tcie => '1', errie => '1');
            ow_run(OW_OP_RESET, present => false);
            sb.check_true("G7: BUSY clears (both enabled)", ok);
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_ow high with TCIF and NOPRES both pending", to_X01(irq_ow), '1');
            ow_w1c(x"00000002");
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_ow still high (NOPRES & ERRIE remains)", to_X01(irq_ow), '1');
            ow_w1c(x"00000008");
            wait for 2 * PERIOD;
            sb.check_bit("G7: irq_ow drops only once both sources are cleared", to_X01(irq_ow), '0');

            -- Flags pending but both interrupts disabled
            ow_set_cr(owen => '1');
            ow_run(OW_OP_RESET, present => false);
            sb.check_true("G7: BUSY clears (both disabled)", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit("G7: TCIF pending under IE=0", to_X01(rdw(OW_SR_TCIF)), '1');
            sb.check_bit("G7: NOPRES pending under IE=0", to_X01(rdw(OW_SR_NOPRES)), '1');
            wait for 2 * PERIOD;
            sb.check_bit(
                "G7: irq_ow stays low with both flags pending but both IE=0",
                to_X01(irq_ow),
                '0');
            ow_w1c(x"0000000A");
        end procedure;

        -- Group G-NEG: negative control, one check that must fail
        procedure negative_control is
        begin
            report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
            ow_set_cr(owen => '1');
            ow_run(OW_OP_RESET);
            sb.check_true("G-NEG: BUSY clears", ok);
            bus_read(clk, pbus, rdata_out, OW_SLOT_SR, rdw);
            sb.check_bit(
                "NEGATIVE CONTROL: wrong expected PRES polarity (must FAIL)",
                to_X01(rdw(OW_SR_PRES)),
                '0');
            ow_w1c(x"00000002");
        end procedure;

    begin
        -- Reset
        pbus <= PERIPH_BUS_IDLE;
        reset_pulse(resetn, PERIOD, 12, 8);

        -- Tests; most need the settings that the one before leaves
        test_reset_values;
        test_byte_lanes;
        set_divider;
        test_presence;
        test_write_byte;
        test_read_byte;
        test_single_bits;
        test_overdrive;
        test_short;
        test_interrupts;
        negative_control;

        -- Verdict: exactly one error, from the negative control
        wait for 1 us;
        sb.finish("ONEWIRE_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process stim_proc;

end architecture sim;
