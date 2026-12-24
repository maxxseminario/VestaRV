-- VestaRV: NTAG 5 model testbench
-- Checks the NFC tag model over a bit-banged I2C bus at two speeds
-- One negative control must fail in a healthy run

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;

entity ntag5_model_tb is
    generic (
        -- False turns off the negative control
        NEGCTRL : boolean := true
    );
end entity ntag5_model_tb;

architecture sim of ntag5_model_tb is

    -- === Constants and types ===
    -- Quarter bit times of fast and standard mode
    constant TQ_FAST : time := 625 ns;
    constant TQ_STD  : time := 2500 ns;

    -- EEPROM write time, longer than one I2C frame so that an access can fall inside it
    constant T_PROG      : time := 400 us;
    constant T_PROG_WAIT : time := 450 us;

    -- The address of the tag, and one it must ignore
    constant DEV_ADDR : std_logic_vector(6 downto 0) := "1010100";
    constant BAD_ADDR : std_logic_vector(6 downto 0) := "0101010";

    -- Byte array for frames
    type u8_arr is array (natural range <>) of std_logic_vector(7 downto 0);

    -- === Signal declarations ===
    -- Resolved open-drain lines
    signal sda : std_logic;
    signal scl : std_logic;
    signal ed_n : std_logic;

    -- Bus drive of this bench
    signal m_sda_oe : std_logic := '0';
    signal m_scl_oe : std_logic := '0';

    -- Bus drive of the model
    signal d_sda_oe  : std_logic;
    signal d_sda_out : std_logic;
    signal d_scl_oe  : std_logic;
    signal d_scl_out : std_logic;
    signal d_ed_oe   : std_logic;

    -- RF side
    signal rf_field       : std_logic := '0';
    signal rf_power_ok    : std_logic := '1';
    signal rf_write_sram  : std_logic := '0';
    signal rf_read_sram   : std_logic := '0';
    signal rf_data        : std_logic_vector(7 downto 0) := x"30";
    signal rf_sram_len    : natural range 0 to 256 := 256;
    signal rf_disable_i2c : std_logic := '0';

    -- Energy harvesting outputs
    signal eh_enabled    : std_logic;
    signal eh_vout_on    : std_logic;
    signal eh_vout_mv    : natural;
    signal eh_iout_ua    : natural;
    signal eh_vout_rfu_v : std_logic;

    -- Model observations
    signal obs_variant_ok      : std_logic;
    signal obs_txn_count       : natural;
    signal obs_addr_acked      : std_logic;
    signal obs_last_addr       : std_logic_vector(6 downto 0);
    signal obs_last_rnw        : std_logic;
    signal obs_last_block      : natural;
    signal obs_nack_count      : natural;
    signal obs_wbyte_count     : natural;
    signal obs_rbyte_count     : natural;
    signal obs_sram_data_ready : std_logic;
    signal obs_pt_dir          : std_logic;
    signal obs_eep_busy        : std_logic;

    -- Pass and fail counts
    shared variable sb : scoreboard;

    -- === Bus and frame helpers ===
    -- Bus idle; the I2C steps below start and end with SCL low
    procedure i2c_idle(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        tq          : in  time) is
    begin
        sdao <= '0';
        sclo <= '0';
        wait for tq;
    end procedure;

    -- START
    procedure i2c_start(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        tq          : in  time) is
    begin
        sdao <= '0';
        sclo <= '0';
        wait for tq;
        sdao <= '1';
        wait for tq;
        sclo <= '1';
        wait for tq;
    end procedure;

    -- Repeated START
    procedure i2c_rstart(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        tq          : in  time) is
    begin
        sdao <= '0';
        wait for tq;
        sclo <= '0';
        wait for tq;
        sdao <= '1';
        wait for tq;
        sclo <= '1';
        wait for tq;
    end procedure;

    -- STOP
    procedure i2c_stop(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        tq          : in  time) is
    begin
        sdao <= '1';
        wait for tq;
        sclo <= '0';
        wait for tq;
        sdao <= '0';
        wait for tq;
                     wait for tq;
    end procedure;

    -- Write one byte and read the acknowledge
    procedure i2c_wbyte(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        signal sdai : in  std_logic;
        tq          : in  time;
        b           : in  std_logic_vector(7 downto 0);
        ack         : out boolean) is
    begin
        for i in 7 downto 0 loop
            if b(i) = '0' then
                sdao <= '1';
            else
                sdao <= '0';
            end if;
            wait for tq;
            sclo <= '0';
            wait for tq;
                         wait for tq;
            sclo <= '1';
            wait for tq;
        end loop;
        sdao <= '0';
        wait for tq;
        sclo <= '0';
        wait for tq;
        ack := (to_X01(sdai) = '0');
                        wait for tq;
        sclo <= '1';
        wait for tq;
    end procedure;

    -- Read one byte and acknowledge it or not
    procedure i2c_rbyte(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        signal sdai : in  std_logic;
        tq          : in  time;
        ack         : in  boolean;
        b           : out std_logic_vector(7 downto 0)) is
        variable v : std_logic_vector(7 downto 0) := (others => '0');
    begin
        sdao <= '0';
        for i in 7 downto 0 loop
            wait for tq;
            sclo <= '0';
            wait for tq;
            v(i) := to_X01(sdai);
                         wait for tq;
            sclo <= '1';
            wait for tq;
        end loop;
        if ack then
            sdao <= '1';
        else
            sdao <= '0';
        end if;
        wait for tq;
        sclo <= '0';
        wait for tq;
                     wait for tq;
        sclo <= '1';
        wait for tq;
        sdao <= '0';
        b := v;
    end procedure;

    -- Write a frame that starts with the block address
    -- nack_idx is the index of the first refused byte, or -1
    procedure i2c_write_frame(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        signal sdai : in  std_logic;
        tq          : in  time;
        data        : in  u8_arr;
        addr_ack    : out boolean;
        nack_idx    : out integer) is
        variable a  : boolean;
        variable ni : integer := -1;
    begin
        i2c_start(sdao, sclo, tq);
        i2c_wbyte(sdao, sclo, sdai, tq, DEV_ADDR & '0', a);
        addr_ack := a;
        if a then
            for k in data'range loop
                i2c_wbyte(sdao, sclo, sdai, tq, data(k), a);
                if not a then
                    ni := k;
                    exit;
                end if;
            end loop;
        end if;
        i2c_stop(sdao, sclo, tq);
        nack_idx := ni;
    end procedure;

    -- Read n bytes and refuse the last one
    procedure i2c_read_frame(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        signal sdai : in  std_logic;
        tq          : in  time;
        n           : in  natural;
        addr_ack    : out boolean;
        d           : out u8_arr) is
        variable a : boolean;
        variable b : std_logic_vector(7 downto 0);
    begin
        i2c_start(sdao, sclo, tq);
        i2c_wbyte(sdao, sclo, sdai, tq, DEV_ADDR & '1', a);
        addr_ack := a;
        if a then
            for k in 0 to n - 1 loop
                i2c_rbyte(sdao, sclo, sdai, tq, (k < n - 1), b);
                d(k) := b;
            end loop;
        end if;
        i2c_stop(sdao, sclo, tq);
    end procedure;

    -- High byte of a block address
    function blk_hi(blk : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(blk / 256, 8));
    end function;

    -- Low byte of a block address
    function blk_lo(blk : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(blk mod 256, 8));
    end function;

    -- Number as a 16-bit word, for the checks
    function nat16(v : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(v, 16));
    end function;

begin

    -- === Device under test ===
    -- Open-drain bus with pull-ups
    sda <= '0' when (m_sda_oe = '1') or (d_sda_oe = '1' and d_sda_out = '0')
           else 'H';
    scl <= '0' when (m_scl_oe = '1') or (d_scl_oe = '1' and d_scl_out = '0')
           else 'H';
    ed_n <= '0' when d_ed_oe = '1' else 'H';

    -- NTAG 5 model
    dut : entity work.ntag5_model
        generic map (
            VARIANT          => "NTP5332",
            I2C_ADDR         => DEV_ADDR,
            EEPROM_PROG_TIME => T_PROG
        )
        port map (
            scl     => scl,
            sda_in  => sda,
            sda_out => d_sda_out,
            sda_oe  => d_sda_oe,
            scl_out => d_scl_out,
            scl_oe  => d_scl_oe,
            ed_n_oe => d_ed_oe,

            rf_field       => rf_field,
            rf_power_ok    => rf_power_ok,
            rf_write_sram  => rf_write_sram,
            rf_read_sram   => rf_read_sram,
            rf_data        => rf_data,
            rf_sram_len    => rf_sram_len,
            rf_disable_i2c => rf_disable_i2c,

            eh_enabled    => eh_enabled,
            eh_vout_on    => eh_vout_on,
            eh_vout_mv    => eh_vout_mv,
            eh_iout_ua    => eh_iout_ua,
            eh_vout_rfu_v => eh_vout_rfu_v,

            obs_variant_ok      => obs_variant_ok,
            obs_txn_count       => obs_txn_count,
            obs_addr_acked      => obs_addr_acked,
            obs_last_addr       => obs_last_addr,
            obs_last_rnw        => obs_last_rnw,
            obs_last_block      => obs_last_block,
            obs_nack_count      => obs_nack_count,
            obs_wbyte_count     => obs_wbyte_count,
            obs_rbyte_count     => obs_rbyte_count,
            obs_sram_data_ready => obs_sram_data_ready,
            obs_pt_dir          => obs_pt_dir,
            obs_eep_busy        => obs_eep_busy
        );

    -- === Test sequence ===
    -- Runs all test groups in order
    stim : process
        variable aack   : boolean;
        variable ni     : integer;
        variable rd4    : u8_arr(0 to 3);
        variable rd8    : u8_arr(0 to 7);
        variable rv     : std_logic_vector(7 downto 0);
        variable f6     : u8_arr(0 to 5);
        variable f2     : u8_arr(0 to 1);

        -- Write one memory block
        procedure wr_block(
            blk : in  natural;
            b0  : in  std_logic_vector(7 downto 0);
            b1  : in  std_logic_vector(7 downto 0);
            b2  : in  std_logic_vector(7 downto 0);
            b3  : in  std_logic_vector(7 downto 0);
            aa  : out boolean;
            nn  : out integer) is
            variable f : u8_arr(0 to 5);
        begin
            f(0) := blk_hi(blk);
            f(1) := blk_lo(blk);
            f(2) := b0;
            f(3) := b1;
            f(4) := b2;
            f(5) := b3;
            i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, f, aa, nn);
        end procedure;

        -- Set the memory read address
        procedure set_ptr(
            blk : in  natural;
            aa  : out boolean;
            nn  : out integer) is
            variable f : u8_arr(0 to 1);
        begin
            f(0) := blk_hi(blk);
            f(1) := blk_lo(blk);
            i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, f, aa, nn);
        end procedure;

        -- Set the register read address
        procedure set_reg_ptr(
            blk  : in  natural;
            rega : in  natural;
            aa   : out boolean;
            nn   : out integer) is
            variable f : u8_arr(0 to 2);
        begin
            f(0) := blk_hi(blk);
            f(1) := blk_lo(blk);
            f(2) := std_logic_vector(to_unsigned(rega, 8));
            i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, f, aa, nn);
        end procedure;

        -- Write one register under a mask
        procedure wr_reg(
            blk  : in  natural;
            rega : in  natural;
            mask : in  std_logic_vector(7 downto 0);
            dat  : in  std_logic_vector(7 downto 0);
            aa   : out boolean;
            nn   : out integer) is
            variable f : u8_arr(0 to 4);
        begin
            f(0) := blk_hi(blk);
            f(1) := blk_lo(blk);
            f(2) := std_logic_vector(to_unsigned(rega, 8));
            f(3) := mask;
            f(4) := dat;
            i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, f, aa, nn);
        end procedure;

        -- Read one register
        procedure rd_reg(
            blk  : in  natural;
            rega : in  natural;
            val  : out std_logic_vector(7 downto 0)) is
            variable aa : boolean;
            variable nn : integer;
            variable d  : u8_arr(0 to 0);
        begin
            set_reg_ptr(blk, rega, aa, nn);
            i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 1, aa, d);
            val := d(0);
        end procedure;

    begin
        -- === Tests ===
        report "=== ntag5_model_tb: NXP NTAG 5 (NTP5332/NTA5332) I2C-slave model ===" severity note;
        i2c_idle(m_sda_oe, m_scl_oe, TQ_FAST);
        wait for 5 us;

        -- State after reset
        report "=== G-INIT: reset state ===" severity note;
        sb.check_bit("G-INIT: VARIANT recognized", obs_variant_ok, '1');
        sb.check_bit("G-INIT: EH disabled at reset", eh_enabled, '0');
        sb.check_bit("G-INIT: VOUT off at reset", eh_vout_on, '0');
        sb.check_slv("G-INIT: EH_VOUT_V_SEL reset = 1.8 V", nat16(eh_vout_mv), nat16(1800));
        sb.check_slv("G-INIT: EH_VOUT_I_SEL reset = 0.4 mA", nat16(eh_iout_ua), nat16(400));
        sb.check_bit("G-INIT: EH RFU voltage code clear", eh_vout_rfu_v, '0');
        sb.check_bit("G-INIT: ED pin released", ed_n, 'H');

        -- Factory content of the first block
        set_ptr(16#0000#, aack, ni);
        sb.check_true("G-INIT: pointer frame addressed", aack);
        sb.check_true("G-INIT: pointer frame fully ACKed", ni = -1);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-INIT: block 0 byte 0 (CC E1h)", rd4(0), x"E1");
        sb.check_slv("G-INIT: block 0 byte 1 (40h)",    rd4(1), x"40");
        sb.check_slv("G-INIT: block 0 byte 2 (80h)",    rd4(2), x"80");
        sb.check_slv("G-INIT: block 0 byte 3 (09h)",    rd4(3), x"09");

        -- Own address is acknowledged
        report "=== G-ADDR: address match / mismatch ===" severity note;
        sb.check_bit("G-ADDR: matching address was ACKed", obs_addr_acked, '1');
        sb.check_slv("G-ADDR: captured address = 54h", ('0' & obs_last_addr), ('0' & DEV_ADDR));

        -- A wrong address is refused
        i2c_start(m_sda_oe, m_scl_oe, TQ_FAST);
        i2c_wbyte(m_sda_oe, m_scl_oe, sda, TQ_FAST, BAD_ADDR & '0', aack);
        sb.check_true("G-ADDR: wrong address 2Ah NACKed", not aack);
        i2c_stop(m_sda_oe, m_scl_oe, TQ_FAST);
        sb.check_bit("G-ADDR: obs_addr_acked cleared on mismatch", obs_addr_acked, '0');

        -- The own address still works afterwards
        set_ptr(16#0000#, aack, ni);
        sb.check_true("G-ADDR: own address still ACKed after a mismatch", aack);

        -- Memory write and read
        report "=== G-MEM: block-addressed memory access ===" severity note;
        wr_block(16#0010#, x"A1", x"A2", x"A3", x"A4", aack, ni);
        sb.check_true("G-MEM: EEPROM block write fully ACKed", ni = -1);
        sb.check_slv(
            "G-MEM: model latched block address 0010h",
            nat16(obs_last_block),
            nat16(16#0010#));
        sb.check_bit("G-MEM: programming cycle started", obs_eep_busy, '1');
        wait for T_PROG_WAIT;
        sb.check_bit("G-MEM: programming cycle finished", obs_eep_busy, '0');

        wr_block(16#0011#, x"B1", x"B2", x"B3", x"B4", aack, ni);
        sb.check_true("G-MEM: second block write fully ACKed", ni = -1);
        wait for T_PROG_WAIT;

        -- A read continues into the next block
        set_ptr(16#0010#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 8, aack, rd8);
        sb.check_slv("G-MEM: 0010h.0 = A1h", rd8(0), x"A1");
        sb.check_slv("G-MEM: 0010h.3 = A4h", rd8(3), x"A4");
        sb.check_slv("G-MEM: auto-inc into 0011h.0 = B1h", rd8(4), x"B1");
        sb.check_slv("G-MEM: 0011h.3 = B4h", rd8(7), x"B4");
        sb.check_slv(
            "G-MEM: model sourced 8 bytes",
            nat16(obs_rbyte_count),
            nat16(8));

        -- The counter block cannot be read over I2C
        set_ptr(16#01FF#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-MEM: counter block reads FFh from I2C", rd4(0), x"FF");

        -- Registers
        report "=== G-REG: READ/WRITE REGISTER ===" severity note;

        -- Write and read back
        wr_reg(16#10A2#, 0, x"FF", x"5A", aack, ni);
        sb.check_true("G-REG: register write fully ACKed", ni = -1);
        rd_reg(16#10A2#, 0, rv);
        sb.check_slv("G-REG: register round trip 5Ah", rv, x"5A");

        -- Only the bits in the mask change
        wr_reg(16#10A2#, 0, x"0F", x"F3", aack, ni);
        rd_reg(16#10A2#, 0, rv);
        sb.check_slv("G-REG: masked write kept the upper nibble", rv, x"53");

        -- The field status follows the RF field
        rd_reg(16#10A0#, 0, rv);
        sb.check_bit("G-REG: STATUS0 NFC_FIELD_OK = 0 (no field)", rv(0), '0');
        sb.check_bit("G-REG: STATUS0 VCC_SUPPLY_OK = 1", rv(1), '1');
        rf_field <= '1';
        wait for 2 us;
        rd_reg(16#10A0#, 0, rv);
        sb.check_bit("G-REG: STATUS0 NFC_FIELD_OK = 1 (field present)", rv(0), '1');

        -- Energy harvesting: voltage and current settings
        report "=== G-EH: energy-harvesting decode ===" severity note;

        -- Lowest settings, field strong enough
        wr_block(16#103D#, x"01", x"00", x"00", x"00", aack, ni);
        sb.check_true("G-EH: EH_CONFIG write ACKed", ni = -1);
        wait for T_PROG_WAIT;
        sb.check_bit("G-EH: EH_ENABLE decoded", eh_enabled, '1');
        sb.check_slv("G-EH: 1.8 V", nat16(eh_vout_mv), nat16(1800));
        sb.check_slv("G-EH: >0.4 mA", nat16(eh_iout_ua), nat16(400));
        sb.check_bit("G-EH: VOUT on (field ok)", eh_vout_on, '1');

        -- Field too weak: the output stays off
        rf_power_ok <= '0';
        wait for 2 us;
        sb.check_bit("G-EH: VOUT off when field too weak", eh_vout_on, '0');

        -- With the power check disabled the output is always on
        wr_block(16#103D#, x"09", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_bit("G-EH: DISABLE_POWER_CHECK forces VOUT on", eh_vout_on, '1');
        rf_power_ok <= '1';
        wait for 2 us;

        -- 2.4 V, 2.7 mA
        wr_block(16#103D#, x"33", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_slv("G-EH: 2.4 V", nat16(eh_vout_mv), nat16(2400));
        sb.check_slv("G-EH: >2.7 mA", nat16(eh_iout_ua), nat16(2700));

        -- 3.0 V, 12.5 mA
        wr_block(16#103D#, x"75", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_slv("G-EH: 3.0 V", nat16(eh_vout_mv), nat16(3000));
        sb.check_slv("G-EH: >12.5 mA", nat16(eh_iout_ua), nat16(12500));

        -- 1.8 V, 6.5 mA
        wr_block(16#103D#, x"51", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_slv("G-EH: >6.5 mA", nat16(eh_iout_ua), nat16(6500));
        sb.check_slv("G-EH: back to 1.8 V", nat16(eh_vout_mv), nat16(1800));

        -- 9.0 mA with the reserved voltage code
        wr_block(16#103D#, x"67", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_slv("G-EH: >9.0 mA", nat16(eh_iout_ua), nat16(9000));
        sb.check_bit("G-EH: RFU voltage code flagged", eh_vout_rfu_v, '1');
        sb.check_slv("G-EH: RFU voltage code -> 0 mV", nat16(eh_vout_mv), nat16(0));

        -- 1.4 mA, harvesting off
        wr_block(16#103D#, x"20", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_slv("G-EH: >1.4 mA", nat16(eh_iout_ua), nat16(1400));
        sb.check_bit("G-EH: EH_ENABLE cleared", eh_enabled, '0');
        sb.check_bit("G-EH: VOUT off when EH disabled", eh_vout_on, '0');

        -- 0.6 mA
        wr_block(16#103D#, x"10", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_slv("G-EH: >0.6 mA", nat16(eh_iout_ua), nat16(600));

        -- 4.0 mA, harvesting on again
        wr_block(16#103D#, x"41", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        sb.check_slv("G-EH: >4.0 mA", nat16(eh_iout_ua), nat16(4000));
        sb.check_bit("G-EH: EH re-enabled", eh_enabled, '1');

        -- Event pin
        report "=== G-ED: event detection pin ===" severity note;

        -- Source: field present
        wr_reg(16#10A8#, 0, x"0F", x"01", aack, ni);
        sb.check_true("G-ED: ED_CONFIG_REG write ACKed", ni = -1);
        wait for 2 us;
        sb.check_bit("G-ED: ED asserted LOW while the field is present", ed_n, '0');
        rf_field <= '0';
        wait for 2 us;
        sb.check_bit("G-ED: ED released when the field goes away", ed_n, 'H');
        rf_field <= '1';
        wait for 2 us;
        sb.check_bit("G-ED: ED re-asserted on the next field", ed_n, '0');

        -- Source: software interrupt, which stays until it is cleared
        wr_reg(16#10A8#, 0, x"0F", x"0D", aack, ni);
        wait for 2 us;
        sb.check_bit("G-ED: software interrupt asserted ED", ed_n, '0');
        rf_field <= '0';
        wait for 2 us;
        sb.check_bit("G-ED: software interrupt survives field removal", ed_n, '0');
        wr_reg(16#10AB#, 0, x"01", x"01", aack, ni);
        wait for 2 us;
        sb.check_bit("G-ED: ED_INTR_CLEAR released the pin", ed_n, 'H');
        rd_reg(16#10AB#, 0, rv);
        sb.check_bit("G-ED: ED_INTR_CLEAR bit self-cleared", rv(0), '0');

        -- Source off for the next groups
        wr_reg(16#10A8#, 0, x"0F", x"00", aack, ni);
        wait for 2 us;
        sb.check_bit("G-ED: ED disabled source keeps the pin released", ed_n, 'H');

        -- Pass-through memory, which needs a configuration write and a reset
        report "=== G-PT: SRAM pass-through ===" severity note;

        -- Not readable before the reset
        set_ptr(16#2000#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-PT: SRAM reads FFh while SRAM_ENABLE=0", rd4(0), x"FF");

        -- Turn on the memory in pass-through mode
        wr_block(16#1037#, x"08", x"0A", x"0F", x"00", aack, ni);
        sb.check_true("G-PT: CONFIG block write ACKed", ni = -1);
        wait for T_PROG_WAIT;

        -- The reset command refuses its last byte by design
        wr_reg(16#10AA#, 0, x"FF", x"E7", aack, ni);
        sb.check_true("G-PT: RESET_GEN_REG E7h NACKs the DATA byte", ni = 4);
        wait for 5 us;

        set_ptr(16#2000#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-PT: SRAM readable after the reset", rd4(0), x"00");

        -- Direction from the RF side to I2C
        wr_reg(16#10A1#, 1, x"01", x"01", aack, ni);
        wait for 2 us;
        sb.check_bit("G-PT: PT direction set to NFC->I2C", obs_pt_dir, '1');

        -- Event pin shows that data is ready
        wr_reg(16#10A8#, 0, x"0F", x"04", aack, ni);
        rf_field <= '1';
        wait for 2 us;
        sb.check_bit("G-PT: ED released before any reader write", ed_n, 'H');
        sb.check_bit(
            "G-PT: SRAM_DATA_READY clear before the transfer",
            obs_sram_data_ready,
            '0');

        -- A reader writes the memory
        rf_data      <= x"30";
        rf_sram_len  <= 256;
        wait for 1 us;
        rf_write_sram <= '1';
        wait for 1 us;
        rf_write_sram <= '0';
        wait for 1 us;
        sb.check_bit(
            "G-PT: SRAM_DATA_READY set by the reader write",
            obs_sram_data_ready,
            '1');
        sb.check_bit("G-PT: ED asserted (host may read the SRAM)", ed_n, '0');

        rd_reg(16#10A0#, 0, rv);
        sb.check_bit("G-PT: STATUS0 SRAM_DATA_READY bit 5 set", rv(5), '1');
        sb.check_bit("G-PT: STATUS0 PT_TRANSFER_DIR bit 2 set", rv(2), '1');

        -- Read what the reader wrote
        set_ptr(16#2000#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-PT: SRAM byte 0 = seed 30h", rd4(0), x"30");
        sb.check_slv("G-PT: SRAM byte 1 = 31h",      rd4(1), x"31");
        sb.check_slv("G-PT: SRAM byte 3 = 33h",      rd4(3), x"33");
        sb.check_bit(
            "G-PT: still ready before the terminator block",
            obs_sram_data_ready,
            '1');

        -- Reading the last block ends the transfer
        set_ptr(16#203F#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-PT: terminator byte 0 = 2Ch", rd4(0), x"2C");
        sb.check_bit(
            "G-PT: SRAM_DATA_READY cleared by the terminator read",
            obs_sram_data_ready,
            '0');
        sb.check_bit("G-PT: ED released after the handshake", ed_n, 'H');

        -- The memory can also be written over I2C, without a write cycle
        wr_block(16#2001#, x"11", x"22", x"33", x"44", aack, ni);
        sb.check_true("G-PT: SRAM block write fully ACKed", ni = -1);
        sb.check_bit(
            "G-PT: SRAM write starts no programming cycle",
            obs_eep_busy,
            '0');
        set_ptr(16#2001#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-PT: SRAM write round trip byte 0", rd4(0), x"11");
        sb.check_slv("G-PT: SRAM write round trip byte 3", rd4(3), x"44");

        -- Event source off again
        wr_reg(16#10A8#, 0, x"0F", x"00", aack, ni);
        wait for 2 us;

        -- === Write protection ===
        report "=== G-LOCK: write protection ===" severity note;

        -- The block can be written before it is locked
        wr_block(16#0002#, x"C1", x"C2", x"C3", x"C4", aack, ni);
        sb.check_true("G-LOCK: block 2 writable before locking", ni = -1);
        wait for T_PROG_WAIT;

        -- Lock the first four blocks
        wr_block(16#108A#, x"01", x"00", x"00", x"00", aack, ni);
        sb.check_true("G-LOCK: lock-byte write ACKed", ni = -1);
        wait for T_PROG_WAIT;

        -- A locked block refuses the last data byte
        wr_block(16#0002#, x"D1", x"D2", x"D3", x"D4", aack, ni);
        sb.check_true("G-LOCK: locked block NACKs on the 4th data byte", ni = 5);
        wait for T_PROG_WAIT;
        set_ptr(16#0002#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-LOCK: locked block content unchanged (C1h)", rd4(0), x"C1");
        sb.check_slv("G-LOCK: locked block content unchanged (C4h)", rd4(3), x"C4");

        -- A block outside the lock still takes writes
        wr_block(16#0004#, x"E1", x"E2", x"E3", x"E4", aack, ni);
        sb.check_true("G-LOCK: unlocked block 4 still writable", ni = -1);
        wait for T_PROG_WAIT;

        -- Lock bits cannot be cleared
        wr_block(16#108A#, x"00", x"00", x"00", x"00", aack, ni);
        wait for T_PROG_WAIT;
        set_ptr(16#108A#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-LOCK: lock bit is OTP (still 01h)", rd4(0), x"01");

        -- A read-only register accepts the frame but does not change
        rd_reg(16#10A7#, 0, rv);
        sb.check_bit("G-LOCK: EH_CONFIG_REG EH_ENABLE reads 0", rv(0), '0');
        wr_reg(16#10A7#, 0, x"FF", x"FF", aack, ni);
        sb.check_true("G-LOCK: read-only register write is ACKed on the bus",
                      ni = -1);
        rd_reg(16#10A7#, 0, rv);
        sb.check_bit(
            "G-LOCK: read-only EH_CONFIG_REG did NOT change",
            rv(0),
            '0');

        -- === Error cases ===
        report "=== G-ERR: error handling ===" severity note;

        -- An unmapped block reads all ones and refuses writes
        set_ptr(16#0800#, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        sb.check_slv("G-ERR: unmapped block reads FFh", rd4(0), x"FF");
        wr_block(16#0800#, x"55", x"55", x"55", x"55", aack, ni);
        sb.check_true("G-ERR: unmapped block write NACKs on the 1st data byte",
                      ni = 2);

        -- Memory is refused during a write cycle
        wr_block(16#0014#, x"77", x"77", x"77", x"77", aack, ni);
        sb.check_true("G-ERR: setup write ACKed", ni = -1);
        sb.check_bit("G-ERR: programming cycle running", obs_eep_busy, '1');
        set_ptr(16#0014#, aack, ni);
        sb.check_true("G-ERR: memory access during EEP cycle NACKs BL_AD0",
                      ni = 1);
        wait for T_PROG_WAIT;

        -- Registers still work during a write cycle
        wr_block(16#0015#, x"88", x"88", x"88", x"88", aack, ni);
        set_reg_ptr(16#10A2#, 0, aack, ni);
        sb.check_true("G-ERR: register access during EEP cycle still ACKs",
                      ni = -1);
        wait for T_PROG_WAIT;

        -- The RF side can turn I2C off
        rf_disable_i2c <= '1';
        wait for 2 us;
        set_ptr(16#0000#, aack, ni);
        sb.check_true("G-ERR: DISABLE_I2C NACKs on BL_AD0", ni = 1);
        rf_disable_i2c <= '0';
        wait for 2 us;
        set_ptr(16#0000#, aack, ni);
        sb.check_true("G-ERR: access restored when DISABLE_I2C clears", ni = -1);

        -- The same round trip in standard mode
        report "=== G-SPEED: 100 kHz standard mode ===" severity note;
        f6(0) := blk_hi(16#0018#);
        f6(1) := blk_lo(16#0018#);
        f6(2) := x"5A";
        f6(3) := x"A5";
        f6(4) := x"3C";
        f6(5) := x"C3";
        i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_STD, f6, aack, ni);
        sb.check_true("G-SPEED: 100 kHz write frame fully ACKed", ni = -1);
        wait for T_PROG_WAIT;
        f2(0) := blk_hi(16#0018#);
        f2(1) := blk_lo(16#0018#);
        i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_STD, f2, aack, ni);
        i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_STD, 4, aack, rd4);
        sb.check_slv("G-SPEED: 100 kHz read byte 0", rd4(0), x"5A");
        sb.check_slv("G-SPEED: 100 kHz read byte 3", rd4(3), x"C3");

        -- Negative control: this one check must fail
        report "=== G-NEG: NEGATIVE CONTROL ===" severity note;
        if NEGCTRL then
            sb.check_slv(
                "NEGATIVE CONTROL: wrong expected EEPROM byte (must FAIL)",
                rd4(0),
                std_logic_vector(unsigned(rd4(0)) + 1));
        end if;

        -- === Verdict ===
        wait for 5 us;
        sb.report_summary("NTAG5 MODEL TB");

        if (NEGCTRL and sb.errors = 1) or ((not NEGCTRL) and sb.errors = 0) then
            -- The summary counts the negative control as a failure, so print the pass text here
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   NTAG5_MODEL_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   NTAG5 MODEL TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   NTAG5_MODEL_TB FAIL (expected exactly 1 failure " &
                "[negative control], got " & integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        stop;
        wait;
    end process stim;

end architecture sim;
