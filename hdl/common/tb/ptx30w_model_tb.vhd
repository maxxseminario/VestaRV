-- Self-checking test of the PTX30W wireless-charging model
-- The bench is the I2C host, the NFC poller and the analog surroundings

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.ptx30w_pkg.all;

entity ptx30w_model_tb is
    generic (
        -- True adds one check at the end that must fail
        NEGCTRL : boolean := true
    );
end entity ptx30w_model_tb;

architecture sim of ptx30w_model_tb is

    -- === Constants ===
    -- I2C half period, power step (must match the generic of the model), and address
    constant SCL_HALF : time := 500 ns;
    constant PWR_TICK : time := 20 us;
    constant DEV_ADDR : std_logic_vector(6 downto 0) := "1001011";

    -- === Signal declarations ===
    -- Open-drain bus
    signal sda       : std_logic;
    signal scl       : std_logic;
    signal m_sda_oe  : std_logic := '0';
    signal m_scl_oe  : std_logic := '0';
    signal d_sda_oe  : std_logic;
    signal d_scl_oe  : std_logic;
    signal d_sda_out : std_logic;
    signal d_scl_out : std_logic;

    -- Device pins
    signal irq     : std_logic;
    signal gpo0_oe : std_logic;
    signal gpo1_oe : std_logic;
    signal sm_n    : std_logic := '1';

    -- Surroundings: RF field, power, loads, temperature and battery
    signal rf_field     : boolean := false;
    signal rf_mw        : natural := 0;
    signal vddc_load    : natural := 0;
    signal vdmcu_load   : natural := 0;
    signal vdmcu_ext    : natural := 0;
    signal ntc_v        : natural := 690;
    signal tj           : natural := 25;
    signal bat_conn     : boolean := true;
    signal poller_ctl   : std_logic := '0';

    -- Reported state
    signal vdmcu_good : std_logic;
    signal vdmcu_mv   : natural;
    signal vddc_mv    : natural;
    signal vbat_mv    : natural;
    signal ibat_ua    : natural;
    signal chg_state  : natural;
    signal ntc_state  : natural;
    signal err_state  : natural;
    signal bod_reset  : std_logic;
    signal shipping   : std_logic;

    -- Data channel on the poller side
    signal pol_go    : std_logic := '0';
    signal pol_len   : natural := 0;
    signal pol_data  : ptx_msg_t := (others => (others => '0'));
    signal lis_rd_go : std_logic := '0';
    signal lis_valid : std_logic;
    signal lis_len   : natural;
    signal lis_data  : ptx_buf64_t;
    signal lis_msgs  : natural;

    -- What the model saw of the host
    signal obs_frames    : natural;
    signal obs_last_nak  : std_logic_vector(7 downto 0);
    signal obs_addr_nack : natural;
    signal obs_msg_out   : natural;

    -- Pass and fail counts
    shared variable sb : scoreboard;

    -- === Helper functions ===
    -- Reference checksum, written apart from the one in the model
    function crc_b_tb(
        d : ptx_byte_array;
        n : natural) return std_logic_vector is
        variable r : unsigned(15 downto 0) := x"FFFF";
        variable b : unsigned(15 downto 0);
    begin
        for i in 0 to n - 1 loop
            b := x"00" & unsigned(d(i));
            r := r xor b;
            for k in 1 to 8 loop
                if r(0) = '1' then
                    r := shift_right(r, 1) xor x"8408";
                else
                    r := shift_right(r, 1);
                end if;
            end loop;
        end loop;
        return std_logic_vector(not r);
    end function;

    -- Low byte of a natural
    function u8(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n mod 256, 8));
    end function;

    -- Unsigned value of a vector
    function to_nat(v : std_logic_vector) return natural is
    begin
        return to_integer(unsigned(v));
    end function;

begin

    -- === Bus and device under test ===
    -- Open-drain bus with pull-ups
    sda <= '0' when (m_sda_oe = '1' or d_sda_oe = '1') else 'H';
    scl <= '0' when (m_scl_oe = '1' or d_scl_oe = '1') else 'H';

    -- Model, with a small battery so that a full charge fits in the run
    dut : entity work.ptx30w_model
        generic map (
            G_I2C_ADDR      => DEV_ADDR,
            G_STANDBY_EN    => true,
            G_WAKE_HOLD     => 100 ms,
            G_PWR_TICK      => PWR_TICK,
            G_BAT_CAP_MAH   => 0.0005,
            G_VBAT_INIT_MV  => 2800,
            G_CV_DECAY      => 0.97,
            G_VDMCU_MODE    => "10"
        )
        port map (
            scl     => scl,
            sda_in  => sda,
            sda_out => d_sda_out,
            sda_oe  => d_sda_oe,
            scl_out => d_scl_out,
            scl_oe  => d_scl_oe,
            irq     => irq,
            gpo0_oe => gpo0_oe,
            gpo1_oe => gpo1_oe,
            sm_n    => sm_n,

            rf_field_present => rf_field,
            rf_available_mw  => rf_mw,
            vddc_load_ma     => vddc_load,
            vdmcu_load_ma    => vdmcu_load,
            vdmcu_ext_mv     => vdmcu_ext,
            ntc_mv           => ntc_v,
            tj_degc          => tj,
            bat_connected    => bat_conn,
            gpo_poller_ctl   => poller_ctl,

            vdmcu_good   => vdmcu_good,
            vdmcu_mv     => vdmcu_mv,
            vddc_mv      => vddc_mv,
            vbat_mv      => vbat_mv,
            ibat_ua      => ibat_ua,
            charge_state => chg_state,
            ntc_state    => ntc_state,
            error_state  => err_state,
            bod_reset    => bod_reset,
            shipping     => shipping,

            tdc_pol_go    => pol_go,
            tdc_pol_len   => pol_len,
            tdc_pol_data  => pol_data,
            tdc_lis_rd_go => lis_rd_go,
            obs_lis_valid => lis_valid,
            obs_lis_len   => lis_len,
            obs_lis_data  => lis_data,
            obs_lis_msgs  => lis_msgs,

            obs_frames    => obs_frames,
            obs_last_nak  => obs_last_nak,
            obs_addr_nack => obs_addr_nack,
            obs_msg_out   => obs_msg_out
        );

    -- === Test sequence ===
    -- Runs all test groups
    stim : process

        -- Pull a line low or release it
        procedure sda_low is begin m_sda_oe <= '1'; end procedure;
        procedure sda_rel is begin m_sda_oe <= '0'; end procedure;
        procedure scl_low is begin m_scl_oe <= '1'; end procedure;
        procedure scl_rel is begin m_scl_oe <= '0'; end procedure;

        -- START
        procedure i2c_start is
        begin
            sda_rel;
            scl_rel;
            wait for SCL_HALF;
            sda_low;
            wait for SCL_HALF;
            scl_low;
            wait for SCL_HALF;
        end procedure;

        -- Repeated START; leaves the clock low
        procedure i2c_rstart is
        begin
            sda_rel;
            wait for SCL_HALF;
            scl_rel;
            wait for SCL_HALF;
            sda_low;
            wait for SCL_HALF;
            scl_low;
            wait for SCL_HALF;
        end procedure;

        -- STOP
        procedure i2c_stop is
        begin
            sda_low;
            wait for SCL_HALF;
            scl_rel;
            wait for SCL_HALF;
            sda_rel;
            wait for SCL_HALF;
        end procedure;

        -- Sends one bit
        procedure wr_bit(b : std_logic) is
        begin
            if b = '1' then
                sda_rel;
            else
                sda_low;
            end if;
            wait for SCL_HALF;
            scl_rel;
            wait for SCL_HALF;
            scl_low;
        end procedure;

        -- Reads one bit
        procedure rd_bit(b : out std_logic) is
        begin
            sda_rel;
            wait for SCL_HALF;
            scl_rel;
            wait for SCL_HALF / 2;
            b := to_X01(sda);
            wait for SCL_HALF / 2;
            scl_low;
        end procedure;

        -- Sends one byte and reads the acknowledge
        procedure wr_byte(
            d   : std_logic_vector(7 downto 0);
            ack : out std_logic) is
            variable a : std_logic;
        begin
            for i in 7 downto 0 loop wr_bit(d(i)); end loop;
            rd_bit(a);
            ack := not a;
        end procedure;

        -- Reads one byte, without the acknowledge
        procedure rd_byte(d : out std_logic_vector(7 downto 0)) is
            variable v : std_logic_vector(7 downto 0);
            variable b : std_logic;
        begin
            for i in 7 downto 0 loop
                rd_bit(b);
                v(i) := b;
            end loop;
            d := v;
        end procedure;

        -- Sends the acknowledge; a one means ACK
        procedure send_ack(a : std_logic) is
        begin
            wr_bit(not a);
        end procedure;

        -- Sends an address and leaves the clock low
        procedure addr_phase(
            a   : std_logic_vector(6 downto 0);
            rnw : std_logic;
            ack : out std_logic) is
        begin
            wr_byte(a & rnw, ack);
        end procedure;

        -- Sends a command frame; without a STOP a repeated START can follow
        procedure hip_cmd(
            op        : natural;
            rak       : boolean;
            use_crc   : boolean;
            payload   : ptx_msg_t;
            plen      : natural;
            corrupt   : boolean;
            with_stop : boolean;
            addr_ack  : out std_logic) is
            variable frame : ptx_msg_t := (others => (others => '0'));
            variable flen  : natural;
            variable lenf  : natural;
            variable fcb   : std_logic_vector(7 downto 0);
            variable c     : std_logic_vector(15 downto 0);
            variable a     : std_logic;
        begin
            fcb := u8(op * 16);
            if rak     then fcb(2) := '1'; end if;
            if use_crc then fcb(1) := '1'; end if;

            -- The length covers the control byte, the payload and the checksum
            lenf := 1 + plen;
            if use_crc then lenf := lenf + 2; end if;
            frame(0) := u8(lenf / 256);
            frame(1) := u8(lenf mod 256);
            frame(2) := fcb;
            for i in 0 to plen - 1 loop
                frame(3 + i) := payload(i);
            end loop;
            flen := 3 + plen;

            -- The checksum goes low byte first
            if use_crc then
                c := crc_b_tb(frame, flen);
                if corrupt then c := c xor x"0001"; end if;
                frame(flen)     := c(7 downto 0);
                frame(flen + 1) := c(15 downto 8);
                flen := flen + 2;
            end if;

            -- Send the frame
            i2c_start;
            addr_phase(DEV_ADDR, '0', a);
            addr_ack := a;
            if a = '1' then
                for i in 0 to flen - 1 loop
                    wr_byte(frame(i), a);
                end loop;
            end if;
            if with_stop then
                i2c_stop;
            end if;
        end procedure;

        -- Reads a response; the last byte needs a NACK, or the target keeps driving
        procedure hip_resp(
            sr   : boolean;
            resp : out ptx_msg_t;
            rlen : out natural;
            aack : out std_logic) is
            variable r : ptx_msg_t := (others => (others => '0'));
            variable a : std_logic;
            variable b : std_logic_vector(7 downto 0);
            variable n : natural;
        begin
            if sr then
                i2c_rstart;
            else
                i2c_start;
            end if;
            addr_phase(DEV_ADDR, '1', a);
            aack := a;
            if a = '0' then
                i2c_stop;
                resp := r;
                rlen := 0;
                return;
            end if;

            -- Length
            rd_byte(b);
            r(0) := b;
            send_ack('1');
            rd_byte(b);
            r(1) := b;
            n := to_nat(r(0)) * 256 + to_nat(r(1));
            if n = 0 then
                send_ack('0');
                i2c_stop;
                resp := r;
                rlen := 0;
                return;
            end if;

            -- Payload
            send_ack('1');
            for i in 0 to n - 1 loop
                rd_byte(b);
                r(2 + i) := b;
                if i = n - 1 then
                    send_ack('0');
                else
                    send_ack('1');
                end if;
            end loop;
            i2c_stop;
            resp := r;
            rlen := n;
        end procedure;

        -- Scratch variables
        variable pay  : ptx_msg_t := (others => (others => '0'));
        variable resp : ptx_msg_t := (others => (others => '0'));
        variable rlen : natural := 0;
        variable aack : std_logic;
        variable ack  : std_logic;
        variable neg_val : std_logic_vector(7 downto 0) := x"00";

        -- Sends a message to the input buffer
        procedure nsc_send(
            msg  : ptx_msg_t;
            mlen : natural;
            aok  : out std_logic) is
            variable p : ptx_msg_t := (others => (others => '0'));
        begin
            p(0) := x"00";
            for i in 0 to mlen - 1 loop
                p(1 + i) := msg(i);
            end loop;
            hip_cmd(PTX_OP_WMSG, false, false, p, mlen + 1, false, true, aok);
        end procedure;

        -- Reads the length of the pending message, then the message
        procedure nsc_recv(
            msg  : out ptx_msg_t;
            mlen : out natural) is
            variable p  : ptx_msg_t := (others => (others => '0'));
            variable r  : ptx_msg_t := (others => (others => '0'));
            variable rl : natural;
            variable a  : std_logic;
            variable ml : natural;
            variable m  : ptx_msg_t := (others => (others => '0'));
        begin
            -- Message length
            hip_cmd(PTX_OP_RML, false, false, p, 0, false, false, a);
            hip_resp(true, r, rl, a);
            ml := to_nat(r(3)) * 256 + to_nat(r(4));
            if ml = 0 then
                msg  := m;
                mlen := 0;
                return;
            end if;

            -- Whole message
            p(0) := u8(ml / 256);
            p(1) := u8(ml mod 256);
            hip_cmd(PTX_OP_RMSG, false, false, p, 2, false, false, a);
            hip_resp(true, r, rl, a);
            for i in 0 to ml - 1 loop
                m(i) := r(3 + i);
            end loop;
            msg  := m;
            mlen := ml;
        end procedure;

        -- Address the device and stop
        procedure probe(
            a   : std_logic_vector(6 downto 0);
            rnw : std_logic) is
        begin
            i2c_start;
            addr_phase(a, rnw, ack);
            i2c_stop;
        end procedure;

        -- Send a command from pay and read its response into resp
        procedure hip_read(
            op   : natural;
            plen : natural) is
        begin
            hip_cmd(op, false, false, pay, plen, false, false, aack);
            hip_resp(true, resp, rlen, aack);
        end procedure;

        -- Read all status parameters into resp
        procedure get_params is
        begin
            pay(0) := PTX_NSC_GET_PARAM;
            nsc_send(pay, 1, ack);
            wait for 5 us;
            nsc_recv(resp, rlen);
        end procedure;

        -- The poller reads the message of the host
        procedure poller_read is
        begin
            lis_rd_go <= '1';
            wait for 1 us;
            lis_rd_go <= '0';
            wait for 5 us;
        end procedure;

        -- Set the battery temperature and check the reported range
        procedure check_ntc(
            mv  : natural;
            exp : natural;
            tag : string) is
        begin
            ntc_v <= mv;
            wait for 4 * PWR_TICK;
            sb.check_true(tag, ntc_state = exp);
        end procedure;

        -- G-STBY: in standby the first address is refused, but it wakes the part
        procedure test_standby is
        begin
            report "=== G-STBY: standby address NACK + wake window ===" severity note;
            probe(DEV_ADDR, '0');
            sb.check_bit("G-STBY: first address in standby is NACKed (4.8.4)", ack, '0');
            sb.check_true("G-STBY: the NACK was counted by the model",
                          obs_addr_nack = 1);

            wait for 20 us;
            probe(DEV_ADDR, '0');
            sb.check_bit("G-STBY: retry inside the 100 ms wake window is ACKed", ack, '1');
        end procedure;

        -- G-ADDR: address match, with the field on
        procedure test_address is
        begin
            report "=== G-ADDR: I2C address match / NACK ===" severity note;
            rf_field <= true;
            rf_mw    <= 0;
            wait for 4 * PWR_TICK;

            probe("0101010", '0');
            sb.check_bit("G-ADDR: wrong 7-bit address is NACKed", ack, '0');

            probe(DEV_ADDR, '0');
            sb.check_bit("G-ADDR: address 0x4B (I2C_ADDR default) is ACKed", ack, '1');

            probe(DEV_ADDR, '1');
            sb.check_bit("G-ADDR: address 0x4B with RnW=1 is ACKed", ack, '1');
        end procedure;

        -- G-RSS: system status
        procedure test_status is
        begin
            report "=== G-RSS: HIP Read System Status round trip ===" severity note;
            pay(0) := x"14";
            hip_cmd(PTX_OP_RSS, false, false, pay, 1, false, false, aack);
            sb.check_bit("G-RSS: command address phase ACKed", aack, '1');
            hip_resp(true, resp, rlen, aack);

            sb.check_true("G-RSS: response LEN = 1 (FCB) + N = 21", rlen = 21);
            sb.check_slv(
                "G-RSS: response FCB echoes OPCODE 0x2, RAK=0, CRC=0",
                resp(2),
                x"20");
            sb.check_slv(
                "G-RSS: status[0] = ACK/NAK of the previous command = 0x00",
                resp(3),
                PTX_NAK_NONE);
            sb.check_slv("G-RSS: status[1] = HW_VERSION", resp(4), x"30");
            sb.check_slv(
                "G-RSS: status[2:3] = FW_VERSION MSB first (hi)",
                resp(5),
                x"14");
            sb.check_slv(
                "G-RSS: status[2:3] = FW_VERSION MSB first (lo)",
                resp(6),
                x"8B");
            sb.check_slv("G-RSS: status[4] = DIE_INFO[0]", resp(7), x"D0");
            sb.check_slv("G-RSS: status[19] = DIE_INFO[15]", resp(22), x"DF");

            -- Kept for the negative control
            neg_val := resp(4);

            -- Whole status block
            pay(0) := x"15";
            hip_read(PTX_OP_RSS, 1);
            sb.check_true("G-RSS: N=21 gives LEN=22", rlen = 22);
            sb.check_slv("G-RSS: status[20] = OEM_VALID_FLAG = 1", resp(23), x"01");

            -- A longer read is filled with zeros
            pay(0) := x"18";
            hip_read(PTX_OP_RSS, 1);
            sb.check_true("G-RSS: N=24 gives LEN=25", rlen = 25);
            sb.check_slv("G-RSS: padding byte 21 is 0x00", resp(24), x"00");
            sb.check_slv("G-RSS: padding byte 23 is 0x00", resp(26), x"00");
        end procedure;

        -- G-RSS: refused commands leave an error code
        procedure test_bad_commands is
        begin
            pay(0) := x"00";
            hip_cmd(PTX_OP_RSS, false, false, pay, 1, false, true, aack);
            wait for 5 us;
            sb.check_slv(
                "G-RSS: N=0 stores NAK 0x04 (invalid parameter)",
                obs_last_nak,
                PTX_NAK_PARAM);
            pay(0) := x"01";
            hip_read(PTX_OP_RSS, 1);
            sb.check_slv(
                "G-RSS: the stored NAK is readable as status[0]",
                resp(3),
                PTX_NAK_PARAM);

            -- Unknown command
            hip_cmd(16#5#, false, false, pay, 0, false, true, aack);
            wait for 5 us;
            sb.check_slv(
                "G-RSS: unknown OPCODE stores NAK 0x01 (invalid command)",
                obs_last_nak,
                PTX_NAK_CMD);

            -- The length field does not match the bytes sent
            i2c_start;
            addr_phase(DEV_ADDR, '0', ack);
            wr_byte(x"00", ack);
            wr_byte(x"04", ack);
            wr_byte(x"20", ack);
            i2c_stop;
            wait for 5 us;
            sb.check_slv(
                "G-RSS: short frame stores NAK 0x02 (invalid length)",
                obs_last_nak,
                PTX_NAK_LEN);
        end procedure;

        -- G-CRC: frames with a checksum
        procedure test_checksum is
            variable c16 : std_logic_vector(15 downto 0);
        begin
            report "=== G-CRC: FCB.CRC frames ===" severity note;
            pay(0) := x"04";
            hip_cmd(PTX_OP_RSS, false, true, pay, 1, false, false, aack);
            hip_resp(true, resp, rlen, aack);
            sb.check_true("G-CRC: response LEN = 1 FCB + 4 payload + 2 CRC = 7",
                          rlen = 7);
            sb.check_slv("G-CRC: response FCB has the CRC bit set", resp(2), x"22");
            c16 := crc_b_tb(resp, rlen);
            sb.check_slv(
                "G-CRC: response CRC_B low byte matches an independent CRC",
                resp(rlen),
                c16(7 downto 0));
            sb.check_slv(
                "G-CRC: response CRC_B high byte matches",
                resp(rlen + 1),
                c16(15 downto 8));

            -- A wrong checksum is refused
            pay(0) := x"04";
            hip_cmd(PTX_OP_RSS, false, true, pay, 1, true, true, aack);
            wait for 5 us;
            sb.check_slv(
                "G-CRC: corrupted command CRC stores NAK 0x03",
                obs_last_nak,
                PTX_NAK_CRC);
        end procedure;

        -- G-IRQ: the interrupt stays high while a message is pending
        procedure test_interrupt is
            variable n : natural;
        begin
            report "=== G-IRQ: IRQ assert / RML / RMSG / IRQ clear ===" severity note;
            sb.check_bit("G-IRQ: IRQ idle low before any message", irq, '0');

            pay(0) := PTX_NSC_GET_PARAM;
            nsc_send(pay, 1, ack);
            sb.check_bit("G-IRQ: WMSG address phase ACKed", ack, '1');
            wait for 5 us;
            sb.check_bit("G-IRQ: IRQ asserted once a message is pending", irq, '1');
            sb.check_slv(
                "G-IRQ: WMSG with RAK=0 produced no NAK",
                obs_last_nak,
                PTX_NAK_NONE);

            -- Length of the message
            hip_read(PTX_OP_RML, 0);
            sb.check_true("G-IRQ: RML response LEN = 3", rlen = 3);
            sb.check_slv("G-IRQ: RML response FCB echoes OPCODE 0x9", resp(2), x"90");
            n := to_nat(resp(3)) * 256 + to_nat(resp(4));
            sb.check_true(
                "G-IRQ: RML reports ML = 10 for NSC_GET_PARAM_RSP (Figure 36 shows RML=0x0A)",
                n = 10);
            sb.check_bit("G-IRQ: IRQ still asserted after RML", irq, '1');

            -- A short read leaves the message pending
            pay(0) := x"00";
            pay(1) := x"04";
            hip_read(PTX_OP_RMSG, 2);
            sb.check_true("G-IRQ: short RMSG N=4 gives LEN=5", rlen = 5);
            sb.check_bit("G-IRQ: IRQ stays asserted after a short RMSG", irq, '1');

            -- A full read takes it
            pay(0) := x"00";
            pay(1) := x"0A";
            hip_read(PTX_OP_RMSG, 2);
            sb.check_true("G-IRQ: full RMSG N=10 gives LEN=11", rlen = 11);
            sb.check_slv("G-IRQ: RMSG response FCB echoes OPCODE 0x8", resp(2), x"80");
            wait for 5 us;
            sb.check_bit("G-IRQ: IRQ clears once the message is read", irq, '0');
            sb.check_true("G-IRQ: model counted one delivered message",
                          obs_msg_out = 1);

            -- Nothing pending
            hip_read(PTX_OP_RML, 0);
            n := to_nat(resp(3)) * 256 + to_nat(resp(4));
            sb.check_true("G-IRQ: RML reports ML = 0 with nothing pending", n = 0);
        end procedure;

        -- G-NSC: parameters against the state that the model reports
        procedure test_parameters is
        begin
            report "=== G-NSC: NSC_GET_PARAM RD parameter block ===" severity note;
            get_params;
            sb.check_true("G-NSC: NSC_GET_PARAM_RSP is 10 bytes", rlen = 10);
            sb.check_slv("G-NSC: byte 0 = opcode 0x03", resp(0), PTX_NSC_GET_PARAM);
            sb.check_slv("G-NSC: byte 1 = EC 0x00 (no error)", resp(1), PTX_EC_NONE);
            sb.check_slv("G-NSC: RD#1 BC_ENABLE = 1 (OEM default)", resp(2), x"01");
            sb.check_slv("G-NSC: RD#2 RFF_STATUS = 1 (field on)", resp(3), x"01");
            sb.check_true("G-NSC: RD#4 BC_STATUS agrees with charge_state",
                          to_nat(resp(5)) = chg_state);
            sb.check_true("G-NSC: RD#5 VDBAT_ADC_VAL decodes to vbat_mv within 1 LSB "
                          & "(V = 12.5 mV * code + 2.4 V, 4.8.1)",
                          abs(((to_nat(resp(6)) * 125) / 10 + 2400) - vbat_mv) <= 13);
            sb.check_true("G-NSC: RD#6 VDDC_ADC_VAL decodes to vddc_mv within 1 LSB",
                          abs(((to_nat(resp(7)) * 125) / 10 + 2400) - vddc_mv) <= 13);
            sb.check_slv(
                "G-NSC: RD#7 NTC_STATUS = 0x00 (normal range)",
                resp(8),
                x"00");
            sb.check_true("G-NSC: RD#8 WLCP_CONNECTED is non-zero with a field present",
                          to_nat(resp(9)) /= 0);

            -- Set the charge current and the end voltage
            pay(0) := PTX_NSC_SET_PARAM;
            pay(1) := u8(PTX_ID_ICHG);
            pay(2) := x"32";
            pay(3) := u8(PTX_ID_VTERM);
            pay(4) := x"11";
            pay(5) := x"00";
            nsc_send(pay, 6, ack);
            wait for 5 us;
            nsc_recv(resp, rlen);
            sb.check_true("G-NSC: NSC_SET_PARAM_RSP is 2 bytes", rlen = 2);
            sb.check_slv("G-NSC: SET_PARAM response opcode 0x02", resp(0), PTX_NSC_SET_PARAM);
            sb.check_slv("G-NSC: SET_PARAM EC = 0x00", resp(1), PTX_EC_NONE);

            -- Unknown parameter
            pay(0) := PTX_NSC_SET_PARAM;
            pay(1) := x"7E";
            pay(2) := x"00";
            pay(3) := x"00";
            nsc_send(pay, 4, ack);
            wait for 5 us;
            nsc_recv(resp, rlen);
            sb.check_slv(
                "G-NSC: unknown WR parameter ID gives EC 0x02",
                resp(1),
                PTX_EC_PARAM);
        end procedure;

        -- G-TDCP: poller to host, in two chunks
        procedure test_poller_to_host is
        begin
            report "=== G-TDCP: TDC poller -> host, 70 bytes, chunked ===" severity note;
            for i in 0 to 69 loop
                pol_data(i) <= u8(16#40# + i);
            end loop;
            pol_len <= 70;
            wait for 1 us;
            pol_go <= '1';
            wait for 1 us;
            pol_go <= '0';
            wait for 5 us;

            sb.check_bit("G-TDCP: IRQ asserted for the first poller chunk", irq, '1');
            nsc_recv(resp, rlen);
            sb.check_true("G-TDCP: chunk 1 is 1 header + 63 data bytes", rlen = 64);
            sb.check_slv(
                "G-TDCP: chunk 1 header is NSC_DATA_MSG with length 63",
                resp(0),
                x"BF");
            sb.check_slv("G-TDCP: chunk 1 data[0]", resp(1), x"40");
            sb.check_slv("G-TDCP: chunk 1 data[62]", resp(63), x"7E");

            -- The second chunk comes only after the first is read
            wait for 5 us;
            sb.check_bit(
                "G-TDCP: IRQ re-asserts for the second chunk once the buffer is free (4.6.2.1 step 18)",
                irq,
                '1');
            nsc_recv(resp, rlen);
            sb.check_true("G-TDCP: chunk 2 is 1 header + 7 data bytes", rlen = 8);
            sb.check_slv(
                "G-TDCP: chunk 2 header is NSC_DATA_MSG with length 7",
                resp(0),
                x"87");
            sb.check_slv("G-TDCP: chunk 2 data[0] continues the stream", resp(1), x"7F");
            sb.check_slv("G-TDCP: chunk 2 data[6] is the last byte", resp(7), x"85");
            wait for 5 us;
            sb.check_bit(
                "G-TDCP: IRQ clears when the whole message is delivered",
                irq,
                '0');
        end procedure;

        -- G-TDCL: host to poller, in two chunks
        procedure test_host_to_poller is
        begin
            report "=== G-TDCL: TDC host -> poller, chunking + flow control ===" severity note;
            pay(0) := x"BF";
            for i in 0 to 62 loop
                pay(1 + i) := u8(16#A0# + i);
            end loop;
            nsc_send(pay, 64, ack);
            wait for 5 us;
            sb.check_bit(
                "G-TDCL: TDC_BUF_LIS[0][7] set after the host write",
                lis_valid,
                '1');
            sb.check_true("G-TDCL: TDC_BUF_LIS holds 63 payload bytes", lis_len = 63);
            sb.check_slv("G-TDCL: TDC_BUF_LIS[0] is H1 = 0x80 | 63", lis_data(0), x"BF");
            sb.check_slv(
                "G-TDCL: TDC_BUF_LIS[1] = first payload byte",
                lis_data(1),
                x"A0");
            sb.check_slv(
                "G-TDCL: TDC_BUF_LIS[63] = last payload byte",
                lis_data(63),
                x"DE");
            sb.check_bit("G-TDCL: no NSC_DATA_ACK yet (poller has not read)", irq, '0');

            -- Refused while the poller has not read the first chunk
            pay(0) := x"87";
            for i in 0 to 6 loop
                pay(1 + i) := u8(16#E0# + i);
            end loop;
            nsc_send(pay, 8, ack);
            wait for 5 us;
            sb.check_slv(
                "G-TDCL: second data WMSG into a full buffer -> NAK 0x05",
                obs_last_nak,
                PTX_NAK_FULL);
            sb.check_true("G-TDCL: the rejected message did not overwrite the buffer",
                          lis_len = 63);

            -- The poller reads, and the host gets an acknowledge
            poller_read;
            sb.check_bit(
                "G-TDCL: TDC_BUF_LIS[0][7] cleared after the poller read",
                lis_valid,
                '0');
            sb.check_bit("G-TDCL: NSC_DATA_ACK pending -> IRQ", irq, '1');
            nsc_recv(resp, rlen);
            sb.check_true("G-TDCL: NSC_DATA_ACK is a single byte", rlen = 1);
            sb.check_slv(
                "G-TDCL: NSC_DATA_ACK = opcode 10b with length 0 (Figure 24)",
                resp(0),
                x"80");

            -- Now the second chunk is accepted
            pay(0) := x"87";
            for i in 0 to 6 loop
                pay(1 + i) := u8(16#E0# + i);
            end loop;
            nsc_send(pay, 8, ack);
            wait for 5 us;
            sb.check_slv(
                "G-TDCL: second chunk accepted after the ACK (no NAK)",
                obs_last_nak,
                PTX_NAK_NONE);
            sb.check_true("G-TDCL: TDC_BUF_LIS now holds the 7-byte tail",
                          lis_len = 7);
            sb.check_slv("G-TDCL: tail byte 0", lis_data(1), x"E0");
            sb.check_slv("G-TDCL: tail byte 6", lis_data(7), x"E6");
            poller_read;
            sb.check_true("G-TDCL: two listener->poller messages completed",
                          lis_msgs = 2);
            nsc_recv(resp, rlen);
            sb.check_slv("G-TDCL: second NSC_DATA_ACK", resp(0), x"80");
        end procedure;

        -- G-PWR: charger phases, with the settings of group G-NSC
        procedure test_charger is
        begin
            report "=== G-PWR: LDO + charger phase walk ===" severity note;

            -- Little power: the harvest limits the charge current
            rf_mw <= 30;
            wait for 20 * PWR_TICK;
            sb.check_true("G-PWR: BC_STATUS = 1 (Trickle Charge Mode) below VTRICKLE",
                          chg_state = PTX_BC_TCM);
            sb.check_true("G-PWR: trickle charge current is HARVEST limited (< 10 mA)",
                          ibat_ua > 5000 and ibat_ua < 9990);
            sb.check_bit(
                "G-PWR: vdmcu_good high, 3.3 V LDO out of dropout",
                vdmcu_good,
                '1');
            sb.check_true("G-PWR: VDMCU sits at its 3.3 V target", vdmcu_mv = 3300);

            -- Enough power: the programmed trickle current
            rf_mw <= 800;
            wait for 20 * PWR_TICK;
            sb.check_true("G-PWR: with 800 mW the trickle current is the programmed "
                          & "10% of ICHG (~9.99 mA)",
                          ibat_ua > 9000 and ibat_ua < 11000);

            -- Constant current
            wait until chg_state = PTX_BC_CCM for 60 ms;
            sb.check_true("G-PWR: charger reached Constant Current Mode (BC_STATUS=2)",
                          chg_state = PTX_BC_CCM);
            sb.check_true("G-PWR: VDBAT crossed VTRICKLE = 3.00 V", vbat_mv >= 3000);
            wait for 4 * PWR_TICK;
            sb.check_true("G-PWR: CC current is the programmed ICHG (~99.9 mA)",
                          ibat_ua > 95000 and ibat_ua < 105000);

            -- Constant voltage
            wait until chg_state = PTX_BC_CVM for 60 ms;
            sb.check_true("G-PWR: charger reached Constant Voltage Mode (BC_STATUS=3)",
                          chg_state = PTX_BC_CVM);
            sb.check_true("G-PWR: VDBAT is held at VTERM = 4.18 V",
                          vbat_mv >= 4150 and vbat_mv <= 4200);

            -- Charge complete
            wait until chg_state = PTX_BC_DONE for 20 ms;
            sb.check_true("G-PWR: charging completed (BC_STATUS=4)",
                          chg_state = PTX_BC_DONE);
            sb.check_true("G-PWR: no charge current once terminated", ibat_ua = 0);

            -- The host sees the same state
            get_params;
            sb.check_slv(
                "G-PWR: NSC_GET_PARAM reports BC_STATUS = 4",
                resp(5),
                x"04");
        end procedure;

        -- G-NTC: battery temperature; the voltage falls as the cell heats up
        procedure test_battery_temperature is
        begin
            report "=== G-NTC: NTC thresholds and hysteresis ===" severity note;

            -- Very hot
            check_ntc(240, PTX_NTC_EHOT, "G-NTC: NTC_STATUS = 0x0C (eHot) below VNTC_EHOT_SET");
            sb.check_true("G-NTC: ERROR_STATUS = 0x08 (battery temperature error)",
                          err_state = PTX_ERR_BATTEMP);

            -- Still very hot inside the hysteresis
            check_ntc(280, PTX_NTC_EHOT, "G-NTC: eHot HOLDS between VNTC_EHOT_SET and VNTC_EHOT_RESET (305 mV)");

            -- Hot
            check_ntc(330, PTX_NTC_HOT, "G-NTC: eHot resets above 305 mV, Hot still set");

            -- Very cold
            check_ntc(1800, PTX_NTC_ECOLD, "G-NTC: NTC_STATUS = 0x03 (eCold) above VNTC_ECOLD_SET");

            -- Normal
            check_ntc(690, PTX_NTC_NORMAL, "G-NTC: NTC_STATUS back to 0x00 (normal)");

            -- Reading the error status clears it
            get_params;
            sb.check_slv(
                "G-NTC: ERROR_STATUS still latched on the first read",
                resp(4),
                u8(PTX_ERR_BATTEMP));
            wait for 4 * PWR_TICK;
            get_params;
            sb.check_slv(
                "G-NTC: ERROR_STATUS cleared by the read (4.8.1)",
                resp(4),
                u8(PTX_ERR_NONE));
        end procedure;

        -- G-PWR: overload of the MCU supply, and a brownout
        procedure test_supply is
        begin
            vdmcu_load <= 60;
            wait for 4 * PWR_TICK;
            sb.check_bit(
                "G-PWR: vdmcu_good drops above the 50 mA IVDMCU limit",
                vdmcu_good,
                '0');
            sb.check_true("G-PWR: VDMCU folds back below its target",
                          vdmcu_mv < 3300);
            vdmcu_load <= 0;
            wait for 4 * PWR_TICK;
            sb.check_bit(
                "G-PWR: vdmcu_good recovers when the load is removed",
                vdmcu_good,
                '1');

            -- Brownout: no field and no battery, so I2C does not answer
            rf_field  <= false;
            bat_conn  <= false;
            vddc_load <= 5;
            wait for 8 * PWR_TICK;
            sb.check_bit(
                "G-PWR: VDDC brownout asserted with no field and no battery",
                bod_reset,
                '1');
            sb.check_bit("G-PWR: vdmcu_good is low in brownout", vdmcu_good, '0');
            probe(DEV_ADDR, '0');
            sb.check_bit(
                "G-PWR: I2C target does not answer while held in BOD reset",
                ack,
                '0');

            -- Recovery
            bat_conn  <= true;
            vddc_load <= 0;
            rf_field  <= true;
            wait for 8 * PWR_TICK;
            sb.check_bit("G-PWR: BOD released once VDDC recovers", bod_reset, '0');
        end procedure;

        -- G-RST: system reset; another reset code is refused
        procedure test_reset is
        begin
            report "=== G-RST: HIP System Reset ===" severity note;
            pay(0) := x"02";
            hip_cmd(PTX_OP_RST, true, false, pay, 1, false, true, aack);
            wait for 5 us;
            sb.check_slv(
                "G-RST: DFYS other than 0x01 stores NAK 0x04",
                obs_last_nak,
                PTX_NAK_PARAM);

            -- Valid reset, with an acknowledge frame
            pay(0) := x"01";
            hip_cmd(PTX_OP_RST, true, false, pay, 1, false, false, aack);
            hip_resp(true, resp, rlen, aack);
            sb.check_true("G-RST: acknowledge frame LEN = 2 (FCB + ACK)", rlen = 2);
            sb.check_slv(
                "G-RST: acknowledge FCB has RAK set (4.8.3.4)",
                resp(2),
                x"14");
            sb.check_slv("G-RST: ACK value is 0x00", resp(3), x"00");
            wait for 5 us;
            sb.check_bit(
                "G-RST: reset cleared any pending message (IRQ low)",
                irq,
                '0');
            sb.check_bit("G-RST: reset cleared TDC_BUF_LIS", lis_valid, '0');
        end procedure;

        -- G-TJ: the field is cut off at 120 degC and comes back below 100 degC
        procedure test_die_temperature is
            -- Set the temperature and check whether the field feeds the rail
            procedure check_tj(
                degc : natural;
                fed  : boolean;
                err  : natural) is
            begin
                tj <= degc;
                wait for 4 * PWR_TICK;
                sb.check_true("G-TJ: supply from the field at " & integer'image(degc) & " degC",
                              (vddc_mv > vbat_mv) = fed);
                sb.check_true("G-TJ: ERROR_STATUS at " & integer'image(degc) & " degC", err_state = err);
            end procedure;
        begin
            report "=== G-TJ: die temperature limits ===" severity note;
            check_tj(119, true, PTX_ERR_NONE);
            check_tj(120, false, PTX_ERR_ICTEMP);
            check_tj(100, false, PTX_ERR_ICTEMP);
            check_tj(99, true, PTX_ERR_ICTEMP);

            -- Reading the error status clears it
            get_params;
            check_tj(25, true, PTX_ERR_NONE);
        end procedure;

        -- G-NTC: each battery temperature limit, at its last value on both sides
        procedure test_battery_limits is
        begin
            report "=== G-NTC: exact NTC limits ===" severity note;
            check_ntc(1174, PTX_NTC_NORMAL, "G-NTC: normal at 1174 mV");
            check_ntc(1175, PTX_NTC_COLD, "G-NTC: cold from 1175 mV");
            check_ntc(1784, PTX_NTC_COLD, "G-NTC: still cold at 1784 mV");
            check_ntc(1785, PTX_NTC_ECOLD, "G-NTC: very cold from 1785 mV");
            check_ntc(1717, PTX_NTC_ECOLD, "G-NTC: still very cold at 1717 mV");
            check_ntc(1716, PTX_NTC_COLD, "G-NTC: cold again below 1717 mV");
            check_ntc(1115, PTX_NTC_COLD, "G-NTC: still cold at 1115 mV");
            check_ntc(1114, PTX_NTC_NORMAL, "G-NTC: normal again below 1115 mV");
            check_ntc(378, PTX_NTC_NORMAL, "G-NTC: normal at 378 mV");
            check_ntc(377, PTX_NTC_HOT, "G-NTC: hot from 377 mV");
            check_ntc(248, PTX_NTC_HOT, "G-NTC: still hot at 248 mV");
            check_ntc(247, PTX_NTC_EHOT, "G-NTC: very hot from 247 mV");
            check_ntc(305, PTX_NTC_EHOT, "G-NTC: still very hot at 305 mV");
            check_ntc(306, PTX_NTC_HOT, "G-NTC: hot again above 305 mV");
            check_ntc(437, PTX_NTC_HOT, "G-NTC: still hot at 437 mV");
            check_ntc(438, PTX_NTC_NORMAL, "G-NTC: normal again above 437 mV");
        end procedure;

        -- G-NEG: negative control, a check that must fail
        procedure test_negative_control is
        begin
            report "=== G-NEG: NEGATIVE CONTROL ===" severity note;
            if NEGCTRL then
                sb.check_slv(
                    "NEGATIVE CONTROL: wrong expected HW_VERSION (must FAIL)",
                    neg_val,
                    std_logic_vector(unsigned(neg_val) + 1));
            end if;
        end procedure;

    begin
        report "=== ptx30w_model_tb start ===" severity note;
        wait for 2 us;

        test_standby;
        test_address;
        test_status;
        test_bad_commands;
        test_checksum;
        test_interrupt;
        test_parameters;
        test_poller_to_host;
        test_host_to_poller;
        test_charger;
        test_battery_temperature;
        test_supply;
        test_reset;
        test_die_temperature;
        test_battery_limits;
        test_negative_control;

        -- Only the negative control may fail
        wait for 2 us;
        sb.finish("PTX30W_TB", expected_errors => boolean'pos(NEGCTRL));
        wait;
    end process stim;

end architecture sim;
