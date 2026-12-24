-- VestaRV: NTAG 5 model testbench
-- Checks the NFC tag model over a bit-banged I2C bus at two speeds
-- One negative control must fail in a healthy run

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.ntag5_bfm_pkg.all;

entity ntag5_model_tb is
    generic (
        -- False turns off the negative control
        NEGCTRL : boolean := true
    );
end entity ntag5_model_tb;

architecture sim of ntag5_model_tb is

    -- === Constants ===
    -- Quarter bit times of fast and standard mode
    constant TQ_FAST : time := 625 ns;
    constant TQ_STD  : time := 2500 ns;

    -- EEPROM write time, longer than one I2C frame so that an access can fall inside it
    constant T_PROG      : time := 400 us;
    constant T_PROG_WAIT : time := 450 us;

    -- An address that the tag must ignore
    constant BAD_ADDR : std_logic_vector(6 downto 0) := "0101010";

    -- First and last block of each reserved range of the configuration memory
    type blk_arr is array (natural range <>) of natural;
    constant RESERVED_BLOCKS : blk_arr := (
        16#100A#, 16#100B#, 16#100F#, 16#1018#, 16#101F#, 16#1040#,
        16#1044#, 16#1059#, 16#1069#, 16#109A#, 16#109F#);

    -- Configuration blocks that a reset copies into the registers, with the bytes of each
    constant RELOAD_CFG   : natural := 16#1038#;
    constant RELOAD_REG   : natural := 16#10A2#;
    constant RELOAD_BYTES : blk_arr := (3, 3, 4, 4, 3);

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
            I2C_ADDR         => NTAG5_ADDR,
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

        -- Send one frame
        procedure send(
            f  : in  u8_arr;
            aa : out boolean;
            nn : out integer) is
        begin
            i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, f, aa, nn);
        end procedure;

        -- Test value of one configuration byte, different for every byte
        function reload_byte(k : natural; i : natural) return std_logic_vector is
        begin
            return std_logic_vector(to_unsigned(16 * (k + 1) + i + 1, 8));
        end function;

        -- Write one memory block
        procedure wr_block(
            blk : in  natural;
            b0  : in  std_logic_vector(7 downto 0);
            b1  : in  std_logic_vector(7 downto 0);
            b2  : in  std_logic_vector(7 downto 0);
            b3  : in  std_logic_vector(7 downto 0);
            aa  : out boolean;
            nn  : out integer) is
        begin
            send(block_addr(blk) & b0 & b1 & b2 & b3, aa, nn);
        end procedure;

        -- Read a block into rd4
        procedure read_block(blk : in natural) is
        begin
            send(block_addr(blk), aack, ni);
            i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
        end procedure;

        -- Set the address pointer and leave out the STOP
        procedure set_pointer(blk : in natural) is
        begin
            i2c_start(m_sda_oe, m_scl_oe, TQ_FAST);
            i2c_wbyte(m_sda_oe, m_scl_oe, sda, TQ_FAST, NTAG5_ADDR & '0', aack);
            for i in 0 to 1 loop
                i2c_wbyte(m_sda_oe, m_scl_oe, sda, TQ_FAST, block_addr(blk)(i), aack);
            end loop;
        end procedure;

        -- Set the harvesting configuration and wait until it is stored
        procedure set_harvesting(cfg : in std_logic_vector(7 downto 0)) is
        begin
            wr_block(16#103D#, cfg, x"00", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;
        end procedure;

        -- Set the event configuration, with harvesting on, and wait until it is stored
        procedure set_event_config(cfg : in std_logic_vector(7 downto 0)) is
        begin
            wr_block(16#103D#, x"41", x"00", cfg, x"00", aack, ni);
            wait for T_PROG_WAIT;
        end procedure;

        -- Write one register under a mask
        procedure wr_reg(
            blk  : in  natural;
            rega : in  natural;
            mask : in  std_logic_vector(7 downto 0);
            dat  : in  std_logic_vector(7 downto 0);
            aa   : out boolean;
            nn   : out integer) is
        begin
            send(block_addr(blk) & std_logic_vector(to_unsigned(rega, 8)) & mask & dat, aa, nn);
        end procedure;

        -- System reset, which refuses its last byte
        procedure system_reset is
        begin
            wr_reg(16#10AA#, 0, x"FF", x"E7", aack, ni);
            wait for 5 us;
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
            send(block_addr(blk) & std_logic_vector(to_unsigned(rega, 8)), aa, nn);
            i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 1, aa, d);
            val := d(0);
        end procedure;

        -- The reader reads the memory
        procedure pulse_reader_read is
        begin
            rf_read_sram <= '1';
            wait for 1 us;
            rf_read_sram <= '0';
            wait for 1 us;
        end procedure;

        -- State after reset
        procedure test_reset_state is
        begin
            report "=== G-INIT: reset state ===" severity note;
            sb.check_bit("G-INIT: VARIANT recognized", obs_variant_ok, '1');
            sb.check_bit("G-INIT: EH disabled at reset", eh_enabled, '0');
            sb.check_bit("G-INIT: VOUT off at reset", eh_vout_on, '0');
            sb.check_slv("G-INIT: EH_VOUT_V_SEL reset = 1.8 V", nat16(eh_vout_mv), nat16(1800));
            sb.check_slv("G-INIT: EH_VOUT_I_SEL reset = 0.4 mA", nat16(eh_iout_ua), nat16(400));
            sb.check_bit("G-INIT: EH RFU voltage code clear", eh_vout_rfu_v, '0');
            sb.check_bit("G-INIT: ED pin released", ed_n, 'H');

            -- Factory content of the first block
            send(block_addr(16#0000#), aack, ni);
            sb.check_true("G-INIT: pointer frame addressed", aack);
            sb.check_true("G-INIT: pointer frame fully ACKed", ni = -1);
            i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
            sb.check_slv("G-INIT: block 0 byte 0 (CC E1h)", rd4(0), x"E1");
            sb.check_slv("G-INIT: block 0 byte 1 (40h)",    rd4(1), x"40");
            sb.check_slv("G-INIT: block 0 byte 2 (80h)",    rd4(2), x"80");
            sb.check_slv("G-INIT: block 0 byte 3 (09h)",    rd4(3), x"09");
        end procedure;

        -- The own address is acknowledged, another one is refused
        procedure test_address is
        begin
            report "=== G-ADDR: address match / mismatch ===" severity note;
            sb.check_bit("G-ADDR: matching address was ACKed", obs_addr_acked, '1');
            sb.check_slv("G-ADDR: captured address = 54h", ('0' & obs_last_addr), ('0' & NTAG5_ADDR));

            -- A wrong address is refused
            i2c_start(m_sda_oe, m_scl_oe, TQ_FAST);
            i2c_wbyte(m_sda_oe, m_scl_oe, sda, TQ_FAST, BAD_ADDR & '0', aack);
            sb.check_true("G-ADDR: wrong address 2Ah NACKed", not aack);
            i2c_stop(m_sda_oe, m_scl_oe, TQ_FAST);
            sb.check_bit("G-ADDR: obs_addr_acked cleared on mismatch", obs_addr_acked, '0');

            -- The own address still works afterwards
            send(block_addr(16#0000#), aack, ni);
            sb.check_true("G-ADDR: own address still ACKed after a mismatch", aack);
        end procedure;

        -- Memory write and read
        procedure test_memory is
        begin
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
            send(block_addr(16#0010#), aack, ni);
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
            read_block(16#01FF#);
            sb.check_slv("G-MEM: counter block reads FFh from I2C", rd4(0), x"FF");

            -- A read after a repeated START keeps the address pointer
            set_pointer(16#0010#);
            i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
            sb.check_slv("G-MEM: read after a repeated START", rd4(0), x"A1");
        end procedure;

        -- Registers
        procedure test_registers is
        begin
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
            rd_reg(16#10A0#, 1, rv);
            sb.check_slv("G-REG: STATUS1 boot flags with field", rv, x"C0");
            rf_field <= '0';
            wait for 2 us;
            rd_reg(16#10A0#, 1, rv);
            sb.check_slv("G-REG: STATUS1 boot flags without field", rv, x"80");
            rf_field <= '1';
            wait for 2 us;

            -- I2C can set and clear the flags of the synchronization block
            wr_reg(16#10A0#, 0, x"18", x"18", aack, ni);
            rd_reg(16#10A0#, 0, rv);
            sb.check_slv("G-REG: STATUS0 synchronization flags set", rv, x"1B");
            wr_reg(16#10A0#, 0, x"18", x"00", aack, ni);
            rd_reg(16#10A0#, 0, rv);
            sb.check_slv("G-REG: STATUS0 synchronization flags cleared", rv, x"03");

            -- The slave address and the reserved event bits are read only
            wr_reg(16#10A9#, 0, x"FF", '0' & BAD_ADDR, aack, ni);
            rd_reg(16#10A9#, 0, rv);
            sb.check_slv("G-REG: slave address is read only", rv, '0' & NTAG5_ADDR);
            wr_reg(16#10A8#, 0, x"FF", x"F0", aack, ni);
            rd_reg(16#10A8#, 0, rv);
            sb.check_slv("G-REG: reserved event bits stay 0", rv, x"00");

            -- The soft reset bit clears itself
            wr_reg(16#10A9#, 1, x"08", x"08", aack, ni);
            rd_reg(16#10A9#, 1, rv);
            sb.check_slv("G-REG: soft reset bit self-cleared", rv, x"00");

            -- A register frame takes one data byte
            send(block_addr(16#10A2#) & x"00" & x"00" & x"00" & x"00", aack, ni);
            sb.check_true("G-REG: extra register byte NACKed", ni = 5);
        end procedure;

        -- Energy harvesting: voltage and current settings
        procedure test_harvesting is
        begin
            report "=== G-EH: energy-harvesting decode ===" severity note;

            -- The load check passes in a strong field
            rd_reg(16#10A7#, 0, rv);
            sb.check_bit("G-EH: EH_LOAD_OK = 1 in a strong field", rv(7), '1');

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
            rd_reg(16#10A7#, 0, rv);
            sb.check_bit("G-EH: EH_LOAD_OK = 0 in a weak field", rv(7), '0');

            -- With the power check disabled the output is always on
            set_harvesting(x"09");
            sb.check_bit("G-EH: DISABLE_POWER_CHECK forces VOUT on", eh_vout_on, '1');

            -- Even then the output needs a field
            rf_field <= '0';
            wait for 2 us;
            sb.check_bit("G-EH: VOUT off without a field", eh_vout_on, '0');
            sb.check_bit("G-EH: EH_ENABLE kept without a field", eh_enabled, '1');
            rf_field <= '1';
            wait for 2 us;
            sb.check_bit("G-EH: VOUT back with the field", eh_vout_on, '1');
            rf_power_ok <= '1';
            wait for 2 us;

            -- 2.4 V, 2.7 mA
            set_harvesting(x"33");
            sb.check_slv("G-EH: 2.4 V", nat16(eh_vout_mv), nat16(2400));
            sb.check_slv("G-EH: >2.7 mA", nat16(eh_iout_ua), nat16(2700));

            -- 3.0 V, 12.5 mA
            set_harvesting(x"75");
            sb.check_slv("G-EH: 3.0 V", nat16(eh_vout_mv), nat16(3000));
            sb.check_slv("G-EH: >12.5 mA", nat16(eh_iout_ua), nat16(12500));

            -- 1.8 V, 6.5 mA
            set_harvesting(x"51");
            sb.check_slv("G-EH: >6.5 mA", nat16(eh_iout_ua), nat16(6500));
            sb.check_slv("G-EH: back to 1.8 V", nat16(eh_vout_mv), nat16(1800));

            -- 9.0 mA with the reserved voltage code
            set_harvesting(x"67");
            sb.check_slv("G-EH: >9.0 mA", nat16(eh_iout_ua), nat16(9000));
            sb.check_bit("G-EH: RFU voltage code flagged", eh_vout_rfu_v, '1');
            sb.check_slv("G-EH: RFU voltage code -> 0 mV", nat16(eh_vout_mv), nat16(0));

            -- 1.4 mA, harvesting off
            set_harvesting(x"20");
            sb.check_slv("G-EH: >1.4 mA", nat16(eh_iout_ua), nat16(1400));
            sb.check_slv("G-EH: 1.8 V after the RFU code", nat16(eh_vout_mv), nat16(1800));
            sb.check_bit("G-EH: RFU voltage flag cleared", eh_vout_rfu_v, '0');
            sb.check_bit("G-EH: EH_ENABLE cleared", eh_enabled, '0');
            sb.check_bit("G-EH: VOUT off when EH disabled", eh_vout_on, '0');

            -- 0.6 mA
            set_harvesting(x"10");
            sb.check_slv("G-EH: >0.6 mA", nat16(eh_iout_ua), nat16(600));

            -- 4.0 mA, harvesting on again
            set_harvesting(x"41");
            sb.check_slv("G-EH: >4.0 mA", nat16(eh_iout_ua), nat16(4000));
            sb.check_bit("G-EH: EH re-enabled", eh_enabled, '1');
        end procedure;

        -- Event pin
        procedure test_event_pin is
        begin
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

            -- The same event through the configuration memory
            set_event_config(x"00");
            sb.check_bit("G-ED: other ED_CONFIG code raises no event", ed_n, 'H');
            set_event_config(x"0D");
            sb.check_bit("G-ED: software interrupt through ED_CONFIG", ed_n, '0');
            wr_reg(16#10AB#, 0, x"01", x"01", aack, ni);
            wait for 2 us;
            sb.check_bit("G-ED: ED_INTR_CLEAR released the ED_CONFIG event", ed_n, 'H');
            set_event_config(x"00");

            -- Source off for the next groups
            wr_reg(16#10A8#, 0, x"0F", x"00", aack, ni);
            wait for 2 us;
            sb.check_bit("G-ED: ED disabled source keeps the pin released", ed_n, 'H');
        end procedure;

        -- Pass-through memory, which needs a configuration write and a reset
        procedure test_pass_through_setup is
        begin
            report "=== G-PT: SRAM pass-through ===" severity note;

            -- Not readable before the reset
            read_block(16#2000#);
            sb.check_slv("G-PT: SRAM reads FFh while SRAM_ENABLE=0", rd4(0), x"FF");
            wr_block(16#2000#, x"99", x"99", x"99", x"99", aack, ni);
            sb.check_true("G-PT: disabled SRAM NACKs the 1st data byte", ni = 2);

            -- The enable bit cannot be set in the register
            wr_reg(16#10A1#, 1, x"02", x"02", aack, ni);
            rd_reg(16#10A1#, 1, rv);
            sb.check_bit("G-PT: SRAM_ENABLE is read only in the register", rv(1), '0');

            -- Turn on the memory in pass-through mode
            wr_block(16#1037#, x"08", x"0A", x"0F", x"00", aack, ni);
            sb.check_true("G-PT: CONFIG block write ACKed", ni = -1);
            wait for T_PROG_WAIT;

            -- The reset command refuses its last byte by design
            wr_reg(16#10AA#, 0, x"FF", x"E7", aack, ni);
            sb.check_true("G-PT: RESET_GEN_REG E7h NACKs the DATA byte", ni = 4);
            wait for 5 us;

            read_block(16#2000#);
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
        end procedure;

        -- Pass-through transfer from a reader, and a write over I2C
        procedure test_pass_through is
        begin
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
            read_block(16#2000#);
            sb.check_slv("G-PT: SRAM byte 0 = seed 30h", rd4(0), x"30");
            sb.check_slv("G-PT: SRAM byte 1 = 31h",      rd4(1), x"31");
            sb.check_slv("G-PT: SRAM byte 3 = 33h",      rd4(3), x"33");
            sb.check_bit(
                "G-PT: still ready before the terminator block",
                obs_sram_data_ready,
                '1');

            -- Reading the last block ends the transfer
            read_block(16#203F#);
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
            read_block(16#2001#);
            sb.check_slv("G-PT: SRAM write round trip byte 0", rd4(0), x"11");
            sb.check_slv("G-PT: SRAM write round trip byte 3", rd4(3), x"44");

            -- Event source off again
            wr_reg(16#10A8#, 0, x"0F", x"00", aack, ni);
            wait for 2 us;
        end procedure;

        -- Transfer from I2C to a reader
        procedure test_pass_through_to_reader is
        begin
            report "=== G-PTR: SRAM pass-through to the reader ===" severity note;
            wr_reg(16#10A1#, 1, x"01", x"00", aack, ni);
            wr_reg(16#10A8#, 0, x"0F", x"03", aack, ni);
            wait for 2 us;
            sb.check_bit("G-PTR: PT direction set to I2C->NFC", obs_pt_dir, '0');

            -- One frame can fill several blocks
            send(block_addr(16#2010#) & x"51" & x"52" & x"53" & x"54"
                 & x"61" & x"62" & x"63" & x"64", aack, ni);
            sb.check_true("G-PTR: write of two SRAM blocks ACKed", ni = -1);
            read_block(16#2010#);
            sb.check_slv("G-PTR: first block of the frame", rd4(0), x"51");
            read_block(16#2011#);
            sb.check_slv("G-PTR: second block of the frame", rd4(0), x"61");
            sb.check_bit("G-PTR: not ready before the last block", obs_sram_data_ready, '0');

            -- Writing the last block hands the buffer to the reader
            wr_block(16#203F#, x"71", x"72", x"73", x"74", aack, ni);
            wait for 2 us;
            sb.check_bit("G-PTR: ready after the last block", obs_sram_data_ready, '1');
            sb.check_bit("G-PTR: ED released until the reader is done", ed_n, 'H');

            -- The event pin tells the host that the reader is done
            pulse_reader_read;
            sb.check_bit("G-PTR: not ready after the reader read", obs_sram_data_ready, '0');
            sb.check_bit("G-PTR: ED asserted after the reader read", ed_n, '0');
            wr_block(16#203F#, x"71", x"72", x"73", x"74", aack, ni);
            wait for 2 us;
            sb.check_bit("G-PTR: ED released by the next write", ed_n, 'H');

            -- Losing the field drops the event for good
            pulse_reader_read;
            rf_field <= '0';
            wait for 2 us;
            rf_field <= '1';
            wait for 2 us;
            sb.check_bit("G-PTR: ED event lost with the field", ed_n, 'H');

            -- A short reader write leaves the rest of the memory and is not signalled
            rf_data     <= x"A0";
            rf_sram_len <= 16;
            wait for 1 us;
            rf_write_sram <= '1';
            wait for 1 us;
            rf_write_sram <= '0';
            wait for 1 us;
            read_block(16#2003#);
            sb.check_slv("G-PTR: last byte of a short reader write", rd4(3), x"AF");
            read_block(16#2004#);
            sb.check_slv("G-PTR: byte after a short reader write", rd4(0), x"40");
            sb.check_bit("G-PTR: no ready in this direction", obs_sram_data_ready, '0');

            -- Event source off again
            wr_reg(16#10A8#, 0, x"0F", x"00", aack, ni);
            wait for 2 us;
        end procedure;

        -- Write protection
        procedure test_write_protection is
        begin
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
            rd_reg(16#10A0#, 0, rv);
            sb.check_bit("G-LOCK: refused write sets the write error", rv(6), '1');
            wait for T_PROG_WAIT;
            read_block(16#0002#);
            sb.check_slv("G-LOCK: locked block content unchanged (C1h)", rd4(0), x"C1");
            sb.check_slv("G-LOCK: locked block content unchanged (C4h)", rd4(3), x"C4");

            -- A block outside the lock still takes writes
            wr_block(16#0004#, x"E1", x"E2", x"E3", x"E4", aack, ni);
            sb.check_true("G-LOCK: unlocked block 4 still writable", ni = -1);
            wait for T_PROG_WAIT;

            -- Lock bits cannot be cleared
            wr_block(16#108A#, x"00", x"00", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;
            read_block(16#108A#);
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
        end procedure;

        -- Lock bits outside the first byte, one for each four blocks
        procedure test_lock_map is
        begin
            report "=== G-LMAP: lock bit map ===" severity note;
            wr_block(16#108A#, x"00", x"02", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;
            wr_block(16#108B#, x"00", x"01", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;
            wr_block(16#1091#, x"01", x"00", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;

            -- The blocks of these bits are locked
            wr_block(16#0024#, x"D1", x"D2", x"D3", x"D4", aack, ni);
            sb.check_true("G-LMAP: block 0024h locked", ni = 5);
            wr_block(16#0060#, x"D1", x"D2", x"D3", x"D4", aack, ni);
            sb.check_true("G-LMAP: block 0060h locked", ni = 5);
            wr_block(16#01C3#, x"D1", x"D2", x"D3", x"D4", aack, ni);
            sb.check_true("G-LMAP: block 01C3h locked", ni = 5);

            -- Their neighbours are not
            wr_block(16#0023#, x"D1", x"D2", x"D3", x"D4", aack, ni);
            sb.check_true("G-LMAP: block 0023h writable", ni = -1);
            wait for T_PROG_WAIT;
            wr_block(16#0064#, x"D1", x"D2", x"D3", x"D4", aack, ni);
            sb.check_true("G-LMAP: block 0064h writable", ni = -1);
            wait for T_PROG_WAIT;

            -- None of the lock bits can be cleared
            wr_block(16#108A#, x"00", x"00", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;
            read_block(16#108A#);
            sb.check_slv("G-LMAP: second lock byte is OTP", rd4(1), x"02");
            wr_block(16#1091#, x"00", x"00", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;
            read_block(16#1091#);
            sb.check_slv("G-LMAP: last lock block is OTP", rd4(0), x"01");
        end procedure;

        -- Reserved configuration blocks refuse a write and read as zero
        procedure test_reserved_blocks is
        begin
            report "=== G-RFU: reserved configuration blocks ===" severity note;
            system_reset;
            rd_reg(16#10A0#, 0, rv);
            sb.check_bit("G-RFU: no write error after a reset", rv(6), '0');

            for i in RESERVED_BLOCKS'range loop
                wr_block(RESERVED_BLOCKS(i), x"A5", x"A5", x"A5", x"A5", aack, ni);
                sb.check_true("G-RFU: " & hex(nat16(RESERVED_BLOCKS(i)))
                              & " NACKs the 4th data byte", ni = 5);
                sb.check_bit("G-RFU: no programming cycle", obs_eep_busy, '0');
                wait for T_PROG_WAIT;
                read_block(RESERVED_BLOCKS(i));
                sb.check_slv("G-RFU: reserved block still reads 00h",
                             rd4(0) or rd4(1) or rd4(2) or rd4(3), x"00");
            end loop;

            rd_reg(16#10A0#, 0, rv);
            sb.check_bit("G-RFU: refused write sets the write error", rv(6), '1');
        end procedure;

        -- Error cases
        procedure test_errors is
        begin
            report "=== G-ERR: error handling ===" severity note;

            -- An unmapped block reads all ones and refuses writes
            read_block(16#0800#);
            sb.check_slv("G-ERR: unmapped block reads FFh", rd4(0), x"FF");
            wr_block(16#0800#, x"55", x"55", x"55", x"55", aack, ni);
            sb.check_true("G-ERR: unmapped block write NACKs on the 1st data byte",
                          ni = 2);

            -- Memory is refused during a write cycle
            wr_block(16#0014#, x"77", x"77", x"77", x"77", aack, ni);
            sb.check_true("G-ERR: setup write ACKed", ni = -1);
            sb.check_bit("G-ERR: programming cycle running", obs_eep_busy, '1');
            send(block_addr(16#0014#), aack, ni);
            sb.check_true("G-ERR: memory access during EEP cycle NACKs BL_AD0",
                          ni = 1);
            wait for T_PROG_WAIT;

            -- Registers still work during a write cycle
            wr_block(16#0015#, x"88", x"88", x"88", x"88", aack, ni);
            send(block_addr(16#10A2#) & x"00", aack, ni);
            sb.check_true("G-ERR: register access during EEP cycle still ACKs",
                          ni = -1);
            rd_reg(16#10A0#, 0, rv);
            sb.check_bit("G-ERR: STATUS0 shows the EEP cycle", rv(7), '1');
            wait for T_PROG_WAIT;
            rd_reg(16#10A0#, 0, rv);
            sb.check_bit("G-ERR: STATUS0 clear after the EEP cycle", rv(7), '0');

            -- A frame writes one block only
            send(block_addr(16#0016#) & x"66" & x"66" & x"66" & x"66" & x"66", aack, ni);
            sb.check_true("G-ERR: 5th EEPROM data byte NACKed", ni = 6);
            wait for T_PROG_WAIT;

            -- The RF side can turn I2C off
            rf_disable_i2c <= '1';
            wait for 2 us;
            send(block_addr(16#0000#), aack, ni);
            sb.check_true("G-ERR: DISABLE_I2C NACKs on BL_AD0", ni = 1);
            send(block_addr(16#10A0#), aack, ni);
            sb.check_true("G-ERR: DISABLE_I2C also refuses registers", ni = 1);
            rf_disable_i2c <= '0';
            wait for 2 us;
            send(block_addr(16#0000#), aack, ni);
            sb.check_true("G-ERR: access restored when DISABLE_I2C clears", ni = -1);
        end procedure;

        -- A reset loads the configuration into the registers
        procedure test_reload is
        begin
            report "=== G-RST: registers loaded by a reset ===" severity note;
            for k in RELOAD_BYTES'range loop
                wr_block(RELOAD_CFG + k, reload_byte(k, 0), reload_byte(k, 1),
                         reload_byte(k, 2), reload_byte(k, 3), aack, ni);
                wait for T_PROG_WAIT;
            end loop;
            wr_block(16#103E#, '0' & NTAG5_ADDR, x"04", x"00", x"00", aack, ni);
            wait for T_PROG_WAIT;
            set_event_config(x"01");

            -- Nothing changes before the reset
            rd_reg(RELOAD_REG, 0, rv);
            sb.check_slv("G-RST: register unchanged before the reset", rv, x"00");
            sb.check_bit("G-RST: ED source unchanged before the reset", ed_n, 'H');

            -- All settings are in the registers afterwards
            system_reset;
            for k in RELOAD_BYTES'range loop
                for i in 0 to RELOAD_BYTES(k) - 1 loop
                    rd_reg(RELOAD_REG + k, i, rv);
                    sb.check_slv("G-RST: register " & hex(nat16(RELOAD_REG + k))
                                 & " byte " & integer'image(i), rv, reload_byte(k, i));
                end loop;
            end loop;
            sb.check_bit("G-RST: ED source loaded, field present", ed_n, '0');

            -- I2C can write every bit of these registers
            for k in RELOAD_BYTES'range loop
                for i in 0 to RELOAD_BYTES(k) - 1 loop
                    wr_reg(RELOAD_REG + k, i, x"FF", not reload_byte(k, i), aack, ni);
                    rd_reg(RELOAD_REG + k, i, rv);
                    sb.check_slv("G-RST: write of register " & hex(nat16(RELOAD_REG + k))
                                 & " byte " & integer'image(i), rv, not reload_byte(k, i));
                end loop;
            end loop;

            -- With this slave setting a repeated START drops the address pointer
            rd_reg(16#10A9#, 1, rv);
            sb.check_slv("G-RST: slave configuration loaded", rv, x"04");
            set_pointer(16#0010#);
            i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_FAST, 4, aack, rd4);
            sb.check_slv("G-RST: pointer dropped by a repeated START", rd4(0), x"FF");

            -- A reset also clears a pending software event
            set_event_config(x"0D");
            system_reset;
            sb.check_bit("G-RST: software event cleared by the reset", ed_n, 'H');
        end procedure;

        -- A round trip in standard mode
        procedure test_standard_mode is
        begin
            report "=== G-SPEED: 100 kHz standard mode ===" severity note;
            i2c_write_frame(
                m_sda_oe,
                m_scl_oe,
                sda,
                TQ_STD,
                block_addr(16#0018#) & x"5A" & x"A5" & x"3C" & x"C3",
                aack,
                ni);
            sb.check_true("G-SPEED: 100 kHz write frame fully ACKed", ni = -1);
            wait for T_PROG_WAIT;
            i2c_write_frame(m_sda_oe, m_scl_oe, sda, TQ_STD, block_addr(16#0018#), aack, ni);
            i2c_read_frame(m_sda_oe, m_scl_oe, sda, TQ_STD, 4, aack, rd4);
            sb.check_slv("G-SPEED: 100 kHz read byte 0", rd4(0), x"5A");
            sb.check_slv("G-SPEED: 100 kHz read byte 3", rd4(3), x"C3");
        end procedure;

        -- Negative control: this one check must fail
        procedure test_negative_control is
        begin
            report "=== G-NEG: NEGATIVE CONTROL ===" severity note;
            if NEGCTRL then
                sb.check_slv(
                    "NEGATIVE CONTROL: wrong expected EEPROM byte (must FAIL)",
                    rd4(0),
                    std_logic_vector(unsigned(rd4(0)) + 1));
            end if;
        end procedure;

    begin
        report "=== ntag5_model_tb: NXP NTAG 5 (NTP5332/NTA5332) I2C-slave model ===" severity note;
        i2c_idle(m_sda_oe, m_scl_oe, TQ_FAST);
        wait for 5 us;

        test_reset_state;
        test_address;
        test_memory;
        test_registers;
        test_harvesting;
        test_event_pin;
        test_pass_through_setup;
        test_pass_through;
        test_pass_through_to_reader;
        test_write_protection;
        test_lock_map;
        test_reserved_blocks;
        test_errors;
        test_reload;
        test_standard_mode;
        test_negative_control;

        -- Only the negative control may fail
        wait for 5 us;
        sb.finish("NTAG5_MODEL_TB", expected_errors => boolean'pos(NEGCTRL));
        wait;
    end process stim;

end architecture sim;
