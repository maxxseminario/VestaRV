-- VestaRV: ST25DV model testbench
-- Checks the dynamic NFC tag model over a bit-banged I2C bus
-- One negative control must fail in a healthy run

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity st25dv_model_tb is
    generic (
        -- 1 runs the negative control
        NEGCTRL : integer := 1
    );
end entity st25dv_model_tb;

architecture sim of st25dv_model_tb is

    -- === Types and constants ===
    -- Byte array
    type byte_arr is array (natural range <>) of std_logic_vector(7 downto 0);

    -- I2C bit timing: half period, and a gap that keeps SDA off the SCL edge
    constant T_HALF : time := 500 ns;
    constant T_Q    : time := 125 ns;

    -- Device select codes: user write and read, system write and read
    constant DS_UW : std_logic_vector(7 downto 0) := x"A6";
    constant DS_UR : std_logic_vector(7 downto 0) := x"A7";
    constant DS_SW : std_logic_vector(7 downto 0) := x"AE";
    constant DS_SR : std_logic_vector(7 downto 0) := x"AF";

    -- EEPROM write time
    constant TW_MODEL : time := 5 ms;

    -- Longest run allowed
    constant T_LIMIT : time := 200 ms;

    -- === Signal declarations ===
    -- Bus drive of the master
    signal m_scl_oe : std_logic := '0';
    signal m_sda_oe : std_logic := '0';

    -- Bus drive of the model
    signal d_sda_oe  : std_logic;
    signal d_gpo_oe  : std_logic;
    signal d_sda_out : std_logic;
    signal d_gpo_out : std_logic;

    -- Resolved bus lines
    signal scl : std_logic;
    signal sda : std_logic;
    signal gpo : std_logic;

    -- Power and RF stimulus
    signal resetn      : std_logic := '0';
    signal vcc_on      : std_logic := '1';
    signal rf_field    : std_logic := '0';
    signal rf_put_msg  : std_logic := '0';
    signal rf_put_len  : natural   := 0;
    signal rf_put_seed : std_logic_vector(7 downto 0) := x"00";
    signal rf_get_msg  : std_logic := '0';
    signal rf_write_ee : std_logic := '0';
    signal cfg_veh_ua  : natural   := 250;

    -- Model observations
    signal eh_enabled   : std_logic;
    signal veh_active   : std_logic;
    signal veh_avail_ua : natural;
    signal obs_devsel      : std_logic_vector(7 downto 0);
    signal obs_addr        : natural;
    signal obs_txn_count   : natural;
    signal obs_wcommit     : natural;
    signal obs_devsel_nack : natural;
    signal obs_busy        : std_logic;
    signal obs_it_sts      : std_logic_vector(7 downto 0);
    signal obs_mb_ctrl     : std_logic_vector(7 downto 0);
    signal obs_mb_len      : std_logic_vector(7 downto 0);
    signal obs_i2c_sso     : std_logic;
    signal obs_rf_off      : std_logic;

    -- Counts falling edges on the resolved GPO line
    signal gpo_rst   : std_logic := '0';
    signal gpo_falls : natural   := 0;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Bus and device under test ===
    -- Open-drain bus with pull-ups
    scl <= '0' when m_scl_oe = '1' else 'H';
    sda <= '0' when (m_sda_oe = '1' or d_sda_oe = '1') else 'H';
    gpo <= '0' when d_gpo_oe = '1' else 'H';

    -- Dynamic tag model
    dut : entity work.st25dv_model
        generic map (
            T_W        => TW_MODEL,
            IC_REF_VAL => x"51",
            IC_REV_VAL => x"01"
        )
        port map (
            resetn          => resetn,
            vcc_on          => vcc_on,
            scl             => scl,
            sda_in          => sda,
            sda_out         => d_sda_out,
            sda_oe          => d_sda_oe,
            gpo_out         => d_gpo_out,
            gpo_oe          => d_gpo_oe,
            eh_enabled      => eh_enabled,
            veh_active      => veh_active,
            veh_avail_ua    => veh_avail_ua,
            cfg_veh_ua      => cfg_veh_ua,
            rf_field        => rf_field,
            rf_put_msg      => rf_put_msg,
            rf_put_len      => rf_put_len,
            rf_put_seed     => rf_put_seed,
            rf_get_msg      => rf_get_msg,
            rf_write_ee     => rf_write_ee,
            obs_devsel      => obs_devsel,
            obs_addr        => obs_addr,
            obs_txn_count   => obs_txn_count,
            obs_wcommit     => obs_wcommit,
            obs_devsel_nack => obs_devsel_nack,
            obs_busy        => obs_busy,
            obs_it_sts      => obs_it_sts,
            obs_mb_ctrl     => obs_mb_ctrl,
            obs_mb_len      => obs_mb_len,
            obs_i2c_sso     => obs_i2c_sso,
            obs_rf_off      => obs_rf_off
        );

    -- Counts GPO pulses
    gpo_mon : process (gpo, gpo_rst)
    begin
        if to_X01(gpo_rst) = '1' then
            gpo_falls <= 0;
        elsif gpo'event and to_X01(gpo) = '0' then
            gpo_falls <= gpo_falls + 1;
        end if;
    end process gpo_mon;

    -- Ends a run that hangs
    time_limit("ST25DV_MODEL_TB", T_LIMIT);

    -- === Test sequence ===
    -- Runs all test groups in order
    stim : process
        variable rd    : byte_arr(0 to 31);
        variable wd    : byte_arr(0 to 31);
        variable okv   : boolean;
        variable nk    : natural;
        variable tries : natural;

        -- Line drivers
        procedure scl_rel is begin m_scl_oe <= '0'; end procedure;
        procedure scl_low is begin m_scl_oe <= '1'; end procedure;
        procedure sda_rel is begin m_sda_oe <= '0'; end procedure;
        procedure sda_low is begin m_sda_oe <= '1'; end procedure;

        -- START
        procedure i2c_start is
        begin
            sda_rel;
            wait for T_Q;
            scl_rel;
            wait for T_HALF;
            sda_low;
            wait for T_HALF;
            scl_low;
            wait for T_Q;
        end procedure;

        -- Repeated START, entered with SCL low
        procedure i2c_rstart is
        begin
            sda_rel;
            wait for T_HALF;
            scl_rel;
            wait for T_HALF;
            sda_low;
            wait for T_HALF;
            scl_low;
            wait for T_Q;
        end procedure;

        -- STOP
        procedure i2c_stop is
        begin
            sda_low;
            wait for T_HALF;
            scl_rel;
            wait for T_HALF;
            sda_rel;
            wait for T_HALF;
        end procedure;

        -- Write one bit
        procedure wr_bit(v : in std_logic) is
        begin
            if v = '1' then
                sda_rel;
            else
                sda_low;
            end if;
            wait for T_HALF;
            scl_rel;
            wait for T_HALF;
            scl_low;
            wait for T_Q;
        end procedure;

        -- Reads one bit
        procedure rd_bit(v : out std_logic) is
        begin
            sda_rel;
            wait for T_HALF;
            scl_rel;
            wait for T_HALF/2;
            v := to_X01(sda);
            wait for T_HALF/2;
            scl_low;
            wait for T_Q;
        end procedure;

        -- Write one byte, returning 1 when the slave acknowledges
        procedure wr_byte(
            d     : in  std_logic_vector(7 downto 0);
            acked : out std_logic) is
            variable lv : std_logic;
        begin
            for i in 7 downto 0 loop
                wr_bit(d(i));
            end loop;
            rd_bit(lv);
            acked := not lv;
        end procedure;

        -- Read one byte, then acknowledge it or not
        procedure rd_byte(
            do_ack : in  std_logic;
            d      : out std_logic_vector(7 downto 0)) is
            variable lv : std_logic;
            variable v  : std_logic_vector(7 downto 0);
        begin
            for i in 7 downto 0 loop
                rd_bit(lv);
                v(i) := lv;
            end loop;
            wr_bit(not do_ack);
            d := v;
        end procedure;

        -- Send a device select and report the acknowledge; a read takes one byte, to free the bus
        procedure dev_probe(
            dsel  : in  std_logic_vector(7 downto 0);
            acked : out boolean) is
            variable a : std_logic;
            variable d : std_logic_vector(7 downto 0);
        begin
            i2c_start;
            wr_byte(dsel, a);
            if a = '1' and dsel(0) = '1' then
                rd_byte('0', d);
            end if;
            i2c_stop;
            acked := (a = '1');
        end procedure;

        -- Write bytes to an address and count the missing acknowledges
        procedure mem_write(
            dsel    : in  std_logic_vector(7 downto 0);
            addr    : in  natural;
            d       : in  byte_arr;
            n       : in  natural;
            all_ack : out boolean;
            nacks   : out natural) is
            variable c : natural := 0;

            -- One byte, counted if it is refused
            procedure put(v : std_logic_vector(7 downto 0)) is
                variable a : std_logic;
            begin
                wr_byte(v, a);
                if a = '0' then
                    c := c + 1;
                end if;
            end procedure;
        begin
            i2c_start;
            put(dsel);
            if c = 0 then
                put(std_logic_vector(to_unsigned(addr / 256, 8)));
                put(std_logic_vector(to_unsigned(addr mod 256, 8)));
                for i in 0 to n - 1 loop
                    put(d(i));
                end loop;
            end if;
            i2c_stop;
            all_ack := c = 0;
            nacks   := c;
        end procedure;

        -- Read bytes from an address
        procedure mem_read(
            dw   : in  std_logic_vector(7 downto 0);
            dr   : in  std_logic_vector(7 downto 0);
            addr : in  natural;
            n    : in  natural;
            d    : out byte_arr;
            ok   : out boolean) is
            variable a    : std_logic;
            variable v    : std_logic_vector(7 downto 0);
            variable good : boolean := true;
        begin
            i2c_start;
            wr_byte(dw, a);
            if a = '0' then good := false; end if;
            wr_byte(std_logic_vector(to_unsigned(addr / 256, 8)), a);
            if a = '0' then good := false; end if;
            wr_byte(std_logic_vector(to_unsigned(addr mod 256, 8)), a);
            if a = '0' then good := false; end if;
            i2c_rstart;
            wr_byte(dr, a);
            if a = '0' then good := false; end if;
            for i in 0 to n - 1 loop
                if i = n - 1 then
                    rd_byte('0', v);
                else
                    rd_byte('1', v);
                end if;
                d(i) := v;
            end loop;
            i2c_stop;
            ok := good;
        end procedure;

        -- Repeat a device select until the write cycle is over
        procedure poll_ready(
            dsel  : in  std_logic_vector(7 downto 0);
            maxn  : in  natural;
            tries : out natural;
            ok    : out boolean) is
            variable a : std_logic;
            variable c : natural := 0;
        begin
            ok := false;
            loop
                i2c_start;
                wr_byte(dsel, a);
                i2c_stop;
                c := c + 1;
                if a = '1' then
                    ok := true;
                    exit;
                end if;
                exit when c >= maxn;
            end loop;
            tries := c;
        end procedure;

        -- Send a password command
        procedure pwd_cmd(
            p       : in  byte_arr;
            code    : in  std_logic_vector(7 downto 0);
            all_ack : out boolean) is
            variable dat : byte_arr(0 to 31);
            variable c   : natural;
        begin
            for i in 0 to 7 loop dat(i) := p(i); end loop;
            dat(8) := code;
            for i in 0 to 7 loop dat(9 + i) := p(i); end loop;
            mem_write(DS_SW, 16#0900#, dat, 17, all_ack, c);
        end procedure;

        -- Clear the GPO pulse count
        procedure gpo_mon_reset is
        begin
            gpo_rst <= '1';
            wait for T_Q;
            gpo_rst <= '0';
            wait for T_Q;
        end procedure;

        -- Write one byte
        procedure write_byte(
            dsel : in std_logic_vector(7 downto 0);
            addr : in natural;
            data : in std_logic_vector(7 downto 0)) is
        begin
            wd(0) := data;
            mem_write(dsel, addr, wd, 1, okv, nk);
        end procedure;

        -- Read one byte of the user area or of the system area and compare it
        procedure check_user(
            addr : in natural;
            exp  : in std_logic_vector(7 downto 0);
            tag  : in string) is
        begin
            mem_read(DS_UW, DS_UR, addr, 1, rd, okv);
            sb.check_slv(tag, rd(0), exp);
        end procedure;
        procedure check_system(
            addr : in natural;
            exp  : in std_logic_vector(7 downto 0);
            tag  : in string) is
        begin
            mem_read(DS_SW, DS_SR, addr, 1, rd, okv);
            sb.check_slv(tag, rd(0), exp);
        end procedure;

        -- Check whether the tag answers a device select
        procedure check_select(
            dsel    : in std_logic_vector(7 downto 0);
            answers : in boolean;
            tag     : in string) is
        begin
            dev_probe(dsel, okv);
            sb.check_true(tag, okv = answers);
        end procedure;

        -- State after power-on
        procedure test_init is
        begin
            report "=== GROUP G-INIT: reset / boot ===" severity note;
            resetn <= '0';
            wait for 2 us;
            resetn <= '1';
            wait for 2 us;

            sb.check_bit("G-INIT 1: not busy after boot", to_X01(obs_busy), '0');
            sb.check_bit("G-INIT 2: I2C security session CLOSED after boot", to_X01(obs_i2c_sso), '0');
            sb.check_bit(
                "G-INIT 3: EH_EN = 0 after boot (EH_MODE factory 01h = on demand)",
                to_X01(eh_enabled),
                '0');
            sb.check_bit("G-INIT 4: V_EH High-Z after boot", to_X01(veh_active), '0');
            sb.check_bit("G-INIT 5: GPO released (no pending interrupt)", to_X01(gpo), '1');
            sb.check_bit("G-INIT 6: SDA released by the model at idle", to_X01(sda), '1');
        end procedure;

        -- Device select codes, right and wrong
        procedure test_device_select is
        begin
            report "=== GROUP G-ADDR: device select codes ===" severity note;

            check_select(DS_UW, true, "G-ADDR 1: A6h (user memory / dyn / mailbox, write) ACKs");
            check_select(DS_UR, true, "G-ADDR 2: A7h (user memory / dyn / mailbox, read) ACKs");
            check_select(DS_SW, true, "G-ADDR 3: AEh (system configuration, write) ACKs");
            check_select(DS_SR, true, "G-ADDR 4: AFh (system configuration, read) ACKs");

            check_select(
                x"A2",
                false,
                "G-ADDR 5: A2h (E1=0, RFSwitchOff) NACKs -- I2C_RF_SWITCHOFF_EN is 0 at factory");
            check_select(x"A4", false, "G-ADDR 6: A4h (E0=0, wrong chip-enable) NACKs");
            check_select(x"B6", false, "G-ADDR 7: B6h (device code 1011b) NACKs");
            check_select(x"50", false, "G-ADDR 8: 50h (an unrelated EEPROM address) NACKs");
        end procedure;

        -- Read-only system registers
        procedure test_system_read is
        begin
            report "=== GROUP G-SYSRD: system read-only registers ===" severity note;

            check_system(16#0017#, x"51", "G-SYSRD 1: IC_REF (0017h) = 51h for ST25DV64KC");

            check_system(16#0016#, x"03", "G-SYSRD 2: BLK_SIZE (0016h) = 03h");

            -- Memory size, low byte first
            mem_read(DS_SW, DS_SR, 16#0014#, 2, rd, okv);
            sb.check_slv("G-SYSRD 3: MEM_SIZE LSB (0014h) = FFh", rd(0), x"FF");
            sb.check_slv(
                "G-SYSRD 4: MEM_SIZE MSB (0015h) = 07h (2048 blocks = 64 Kbit)",
                rd(1),
                x"07");

            -- Fixed bytes of the unique ID
            mem_read(DS_SW, DS_SR, 16#001D#, 3, rd, okv);
            sb.check_slv("G-SYSRD 5: UID byte 5 (ST product code) = 51h", rd(0), x"51");
            sb.check_slv("G-SYSRD 6: UID byte 6 (IC mfg code) = 02h", rd(1), x"02");
            sb.check_slv("G-SYSRD 7: UID byte 7 = E0h", rd(2), x"E0");

            -- Factory settings
            mem_read(DS_SW, DS_SR, 16#0000#, 2, rd, okv);
            sb.check_slv("G-SYSRD 8: GPO1 factory = 11h (GPO_EN + FIELD_CHANGE_EN)", rd(0), x"11");
            sb.check_slv("G-SYSRD 9: GPO2 factory = 0Ch (IT_TIME = 011b)", rd(1), x"0C");
            check_system(16#0002#, x"01", "G-SYSRD 10: EH_MODE factory = 01h (EH on demand)");
            check_system(16#000E#, x"1A", "G-SYSRD 11: I2C_CFG factory = 1Ah (code 1010b, E0=1, RFSW disabled)");
        end procedure;

        -- System writes and the security session
        procedure test_security_session is
            variable pw : byte_arr(0 to 7);
        begin
            report "=== GROUP G-PWD: security session / configuration write ===" severity note;

            -- A system write with the session closed is refused
            write_byte(DS_SW, 16#0000#, x"71");
            sb.check_true("G-PWD 1: system write with session closed is NACKed", not okv);
            sb.check_true("G-PWD 2: exactly the data byte was NACKed (device select + address ACKed)",
                          nk = 1);
            check_system(16#0000#, x"11", "G-PWD 3: GPO1 unchanged after the inhibited write");

            -- A wrong password keeps the session closed
            pw := (others => x"00");
            pw(0) := x"DE";
            pwd_cmd(pw, x"09", okv);
            sb.check_true("G-PWD 4: present-password frame is fully ACKed (17 data bytes)", okv);
            wait for 1 us;
            sb.check_bit(
                "G-PWD 5a: wrong password leaves the session CLOSED (obs)",
                to_X01(obs_i2c_sso),
                '0');

            -- This status is in the dynamic registers, not the system area
            check_user(16#2004#, x"00", "G-PWD 5b: I2C_SSO_Dyn (2004h) reads 00h");

            -- The factory password opens the session
            pw := (others => x"00");
            pwd_cmd(pw, x"09", okv);
            sb.check_true("G-PWD 6: present-password frame is fully ACKed", okv);
            wait for 1 us;
            sb.check_bit(
                "G-PWD 7: correct password OPENS the session (obs)",
                to_X01(obs_i2c_sso),
                '1');
            check_user(16#2004#, x"01", "G-PWD 8: I2C_SSO_Dyn (2004h, device select A7h) reads 01h");

            -- A real system write, polled until done
            write_byte(DS_SW, 16#0000#, x"71");
            sb.check_true("G-PWD 9: system write with session open is ACKed", okv);
            poll_ready(DS_SW, 2000, tries, okv);
            sb.check_true("G-PWD 10: system EEPROM write cycle completes under ACK polling", okv);
            sb.check_true("G-PWD 11: the system write really was busy (>1 poll needed)", tries > 1);
            check_system(16#0000#, x"71", "G-PWD 12: GPO1 reads back 71h");

            -- Read-only registers refuse writes even with the session open
            write_byte(DS_SW, 16#0017#, x"AA");
            sb.check_true("G-PWD 13: write to IC_REF (read-only) is NACKed", not okv);
            check_system(16#0017#, x"51", "G-PWD 14: IC_REF unchanged");

            -- A system write of more than one byte is refused
            wd(0) := x"0C";
            wd(1) := x"01";
            mem_write(DS_SW, 16#0001#, wd, 2, okv, nk);
            sb.check_true("G-PWD 15: second byte of a system-area sequential write is NACKed",
                          (not okv) and nk = 1);
            poll_ready(DS_SW, 2000, tries, okv);
            check_system(16#0001#, x"0C", "G-PWD 16: GPO2 unchanged (whole write discarded)");
        end procedure;

        -- User EEPROM
        procedure test_eeprom is
            variable ak : std_logic;
            variable b  : std_logic_vector(7 downto 0);
        begin
            report "=== GROUP G-EE: user EEPROM ===" severity note;

            check_user(16#0100#, x"00", "G-EE 1: virgin user memory reads 00h");

            -- One byte, then poll until written
            write_byte(DS_UW, 16#0100#, x"5A");
            sb.check_true("G-EE 2: user byte write is ACKed", okv);

            -- No answer during the write cycle
            check_select(DS_UW, false, "G-EE 3: device select NACKs during the internal write cycle");
            poll_ready(DS_UW, 2000, tries, okv);
            sb.check_true("G-EE 4: write cycle completes under ACK polling", okv);
            sb.check_true("G-EE 5: polling really spanned the tW window (>10 attempts at ~890 kHz)",
                          tries > 10);
            check_user(16#0100#, x"5A", "G-EE 6: byte reads back as 5Ah");

            -- Several bytes in one row
            wd(0) := x"11";
            wd(1) := x"22";
            wd(2) := x"33";
            wd(3) := x"44";
            mem_write(DS_UW, 16#0200#, wd, 4, okv, nk);
            sb.check_true("G-EE 7: 4-byte sequential write is fully ACKed", okv);
            poll_ready(DS_UW, 2000, tries, okv);
            sb.check_true("G-EE 8: sequential write cycle completes", okv);
            mem_read(DS_UW, DS_UR, 16#0200#, 4, rd, okv);
            sb.check_slv("G-EE 9: sequential read byte 0", rd(0), x"11");
            sb.check_slv("G-EE 10: sequential read byte 1", rd(1), x"22");
            sb.check_slv("G-EE 11: sequential read byte 2", rd(2), x"33");
            sb.check_slv("G-EE 12: sequential read byte 3", rd(3), x"44");

            -- A read without address continues after the last one
            i2c_start;
            wr_byte(DS_UR, ak);
            sb.check_bit("G-EE 13: current-address read device select ACKs", ak, '1');
            rd_byte('0', b);
            i2c_stop;
            sb.check_slv(
                "G-EE 14: current-address read returns 0204h (counter advanced past the 4 bytes)",
                b,
                x"00");

            -- An unmapped address reads all ones
            check_user(16#3000#, x"FF", "G-EE 15: unmapped address 3000h reads FFh");
        end procedure;

        -- Mailbox: when it can be turned on
        procedure test_mailbox_enable is
        begin
            report "=== GROUP G-MB: fast transfer mode mailbox ===" severity note;

            -- Cannot be enabled while the system setting forbids it
            write_byte(DS_UW, 16#2006#, x"01");
            sb.check_true("G-MB 1: MB_CTRL_Dyn write is ACKed (dynamic register)", okv);
            check_user(16#2006#, x"00", "G-MB 2: MB_EN stays 0 while FTM.MB_MODE = 0");

            -- Allow the mailbox in the system area
            write_byte(DS_SW, 16#000D#, x"01");
            sb.check_true("G-MB 3: FTM register write is ACKed", okv);
            poll_ready(DS_SW, 2000, tries, okv);
            sb.check_true("G-MB 4: FTM write cycle completes", okv);

            -- Enabling now works at once, without a write cycle
            write_byte(DS_UW, 16#2006#, x"01");
            check_select(DS_UW, true, "G-MB 5: dynamic-register write needs NO write cycle (device answers at once)");
            check_user(16#2006#, x"01", "G-MB 6: MB_CTRL_Dyn = 01h (MB_EN set, mailbox empty)");

            -- The EEPROM refuses writes while the mailbox is on
            write_byte(DS_UW, 16#0300#, x"99");
            sb.check_true("G-MB 7: user EEPROM write is NACKed while FTM is active",
                          (not okv) and nk = 1);
        end procedure;

        -- Mailbox: a message from the RF side
        procedure test_mailbox_from_rf is
        begin
            gpo_mon_reset;
            rf_put_len  <= 8;
            rf_put_seed <= x"40";
            wait for 1 us;
            rf_put_msg <= '1';
            wait for 20 us;
            sb.check_bit(
                "G-MB 8: GPO is ASSERTED (low) by the RF_PUT_MSG interrupt",
                to_X01(gpo),
                '0');
            sb.check_true("G-MB 9: exactly one GPO falling edge", gpo_falls = 1);
            rf_put_msg <= '0';

            -- Wait until the interrupt pulse is over
            wait for 260 us;
            sb.check_bit(
                "G-MB 10: GPO pulse has expired (interrupt self-clears)",
                to_X01(gpo),
                '1');

            check_user(16#2005#, x"20", "G-MB 11: IT_STS_Dyn reports RF_PUT_MSG (bit 5)");
            check_user(16#2005#, x"00", "G-MB 12: IT_STS_Dyn is CLEARED BY READING");

            check_user(16#2006#, x"85", "G-MB 13: MB_CTRL_Dyn = 85h (MB_EN + RF_PUT_MSG + RF_CURRENT_MSG)");
            check_user(16#2007#, x"07", "G-MB 14: MB_LEN_Dyn = 07h (message length minus 1)");

            -- Read the message
            mem_read(DS_UW, DS_UR, 16#2008#, 8, rd, okv);
            sb.check_slv("G-MB 15: mailbox byte 0", rd(0), x"40");
            sb.check_slv("G-MB 16: mailbox byte 3", rd(3), x"43");
            sb.check_slv("G-MB 17: mailbox byte 7 (last)", rd(7), x"47");
            check_user(16#2006#, x"81", "G-MB 18: MB_CTRL_Dyn = 81h after the I2C read (RF_PUT_MSG cleared)");

            -- Reading past the message gives all ones
            check_user(16#2010#, x"FF", "G-MB 19: mailbox read past the message end returns FFh");
        end procedure;

        -- Mailbox: a message to the RF side
        procedure test_mailbox_to_rf is
        begin
            wd(0) := x"C0";
            wd(1) := x"C1";
            wd(2) := x"C2";
            wd(3) := x"C3";
            mem_write(DS_UW, 16#2008#, wd, 4, okv, nk);
            sb.check_true("G-MB 20: I2C mailbox write is fully ACKed", okv);
            check_user(16#2006#, x"43", "G-MB 21: MB_CTRL_Dyn = 43h (HOST_PUT_MSG + HOST_CURRENT_MSG)");
            check_user(16#2007#, x"03", "G-MB 22: MB_LEN_Dyn = 03h");

            -- A second message is refused while one is pending
            write_byte(DS_UW, 16#2008#, x"EE");
            sb.check_true("G-MB 23: mailbox write while a message is pending is NACKed",
                          (not okv) and nk = 1);

            -- A mailbox write must start at its first byte
            write_byte(DS_UW, 16#2009#, x"EE");
            sb.check_true("G-MB 24: mailbox write not starting at 2008h is NACKed",
                          (not okv) and nk = 1);

            -- The RF side takes the message
            gpo_mon_reset;
            rf_get_msg <= '1';
            wait for 20 us;
            sb.check_bit("G-MB 25: GPO asserted by the RF_GET_MSG interrupt", to_X01(gpo), '0');
            rf_get_msg <= '0';
            wait for 260 us;
            sb.check_true("G-MB 26: exactly one GPO pulse for RF_GET_MSG", gpo_falls = 1);
            check_user(16#2006#, x"41", "G-MB 27: MB_CTRL_Dyn = 41h after the RF read (HOST_PUT_MSG cleared)");
            check_user(16#2005#, x"40", "G-MB 28: IT_STS_Dyn reports RF_GET_MSG (bit 6)");

            -- Mailbox off, so that the EEPROM can be written again
            write_byte(DS_UW, 16#2006#, x"00");
            check_user(16#2006#, x"00", "G-MB 29: MB_CTRL_Dyn = 00h once FTM is disabled");
        end procedure;

        -- GPO pulses on a field change, and the output enable
        procedure test_gpo_field is
        begin
            report "=== GROUP G-GPO: GPO output control ===" severity note;

            -- A field change gives a pulse
            gpo_mon_reset;
            rf_field <= '1';
            wait for 20 us;
            sb.check_bit("G-GPO 1: RF field rising pulses GPO (FIELD_CHANGE_EN)", to_X01(gpo), '0');
            wait for 260 us;
            sb.check_true("G-GPO 2: exactly one GPO pulse", gpo_falls = 1);
            check_user(16#2005#, x"10", "G-GPO 3: IT_STS_Dyn reports FIELD_RISING (bit 4)");

            -- With the pin disabled, events are still recorded
            write_byte(DS_UW, 16#2000#, x"00");
            sb.check_true("G-GPO 4: GPO_CTRL_Dyn write is ACKed", okv);
            gpo_mon_reset;
            rf_field <= '0';
            wait for 300 us;
            sb.check_true("G-GPO 5: no GPO pulse while GPO_CTRL_Dyn.GPO_EN = 0", gpo_falls = 0);
            sb.check_bit("G-GPO 6: GPO stays released", to_X01(gpo), '1');
            check_user(16#2005#, x"08", "G-GPO 7: FIELD_FALLING (bit 3) still recorded in IT_STS_Dyn");

            -- Enable the pin again
            write_byte(DS_UW, 16#2000#, x"01");
            gpo_mon_reset;
            rf_field <= '1';
            wait for 20 us;
            sb.check_bit(
                "G-GPO 8: GPO pulses again once GPO_CTRL_Dyn.GPO_EN is restored",
                to_X01(gpo),
                '0');
            wait for 300 us;
        end procedure;

        -- GPO pulses on EEPROM writes from both sides
        procedure test_gpo_write is
        begin
            write_byte(DS_SW, 16#0000#, x"F1");
            poll_ready(DS_SW, 2000, tries, okv);
            sb.check_true("G-GPO 9: GPO1 update (RF_WRITE_EN) completes", okv);

            -- Clear the status by reading it
            mem_read(DS_UW, DS_UR, 16#2005#, 1, rd, okv);
            gpo_mon_reset;
            rf_write_ee <= '1';
            wait for 20 us;
            sb.check_bit("G-GPO 10: RF EEPROM-write interrupt pulses GPO", to_X01(gpo), '0');
            rf_write_ee <= '0';
            wait for 300 us;
            sb.check_true("G-GPO 11: exactly one GPO pulse for RF_WRITE", gpo_falls = 1);
            check_user(16#2005#, x"80", "G-GPO 12: IT_STS_Dyn reports RF_WRITE (bit 7)");

            -- Pulse at the end of a write cycle, not at the STOP
            write_byte(DS_SW, 16#0001#, x"0D");
            poll_ready(DS_SW, 2000, tries, okv);
            sb.check_true("G-GPO 13: GPO2 update (I2C_WRITE_EN) completes", okv);

            -- Let the pulse of this write end
            wait for 400 us;
            gpo_mon_reset;
            write_byte(DS_UW, 16#0400#, x"77");
            sb.check_true("G-GPO 14: user EEPROM write is ACKed", okv);
            sb.check_true("G-GPO 15: NO GPO pulse at the STOP -- I2C_WRITE fires at completion",
                          gpo_falls = 0);
            poll_ready(DS_UW, 2000, tries, okv);
            wait for 20 us;
            sb.check_true("G-GPO 16: exactly one GPO pulse once the tW window closes",
                          gpo_falls = 1);
            wait for 300 us;

            -- Turn this interrupt off again
            write_byte(DS_SW, 16#0001#, x"0C");
            poll_ready(DS_SW, 2000, tries, okv);
            wait for 400 us;
        end procedure;

        -- Energy harvesting
        procedure test_harvesting is
        begin
            report "=== GROUP G-EH: energy harvesting ===" severity note;

            -- Field present but harvesting off
            sb.check_bit(
                "G-EH 1: RF field present but EH disabled -> V_EH High-Z",
                to_X01(veh_active),
                '0');
            sb.check_true("G-EH 2: no harvested current advertised while High-Z",
                          veh_avail_ua = 0);
            check_user(16#2002#, x"0C", "G-EH 3: EH_CTRL_Dyn = 0Ch (FIELD_ON + VCC_ON, EH_EN/EH_ON = 0)");

            -- Enable harvesting
            write_byte(DS_UW, 16#2002#, x"01");
            sb.check_true("G-EH 4: EH_CTRL_Dyn write is ACKed", okv);
            wait for 1 us;
            sb.check_bit(
                "G-EH 5: EH_EN set -> V_EH delivering (field present)",
                to_X01(veh_active),
                '1');
            sb.check_true("G-EH 6: bench-supplied harvested current is advertised",
                          veh_avail_ua = 250);
            check_user(16#2002#, x"0F", "G-EH 7: EH_CTRL_Dyn = 0Fh (EH_EN + EH_ON + FIELD_ON + VCC_ON)");

            -- Without the field the output stops but the enable stays
            rf_field <= '0';
            wait for 400 us;
            sb.check_bit("G-EH 8: no RF field -> V_EH High-Z again", to_X01(veh_active), '0');
            sb.check_bit(
                "G-EH 9: EH_EN is unaffected by the field going away",
                to_X01(eh_enabled),
                '1');
            check_user(16#2002#, x"0B", "G-EH 10: EH_CTRL_Dyn = 0Bh (EH_EN + EH_ON + VCC_ON, FIELD_ON clear)");

            -- The mode setting can force the enable
            write_byte(DS_UW, 16#2002#, x"00");
            wait for 1 us;
            sb.check_bit("G-EH 11: EH_EN cleared through EH_CTRL_Dyn", to_X01(eh_enabled), '0');
            write_byte(DS_SW, 16#0002#, x"00");
            sb.check_true("G-EH 12: EH_MODE write is ACKed", okv);
            poll_ready(DS_SW, 2000, tries, okv);
            sb.check_true("G-EH 13: EH_MODE write cycle completes", okv);
            sb.check_bit(
                "G-EH 14: writing 0 into EH_MODE forces EH_EN to 1",
                to_X01(eh_enabled),
                '1');

            -- With this setting a restart enables harvesting at once
            resetn <= '0';
            wait for 2 us;
            resetn <= '1';
            wait for 2 us;
            sb.check_bit(
                "G-EH 15: after POR with EH_MODE = 0, EH_EN is set at boot",
                to_X01(eh_enabled),
                '1');
            sb.check_bit(
                "G-EH 16: the security session is closed again by POR",
                to_X01(obs_i2c_sso),
                '0');
            check_user(16#0100#, x"5A", "G-EE/POR: user EEPROM is nonvolatile across POR");
        end procedure;

        -- Mailbox with a message waiting: neither side may overwrite it
        procedure test_mailbox_pending is
            constant CTRL_RF_WAITS   : std_logic_vector(7 downto 0) := x"85";
            constant CTRL_RF_TAKEN   : std_logic_vector(7 downto 0) := x"81";
            constant CTRL_HOST_WAITS : std_logic_vector(7 downto 0) := x"43";
            constant RF_MSG          : byte_arr(0 to 3) := (x"60", x"61", x"62", x"63");
            constant HOST_MSG        : byte_arr(0 to 1) := (x"D0", x"D1");
            constant REFUSED_MSG     : byte_arr(0 to 1) := (x"EE", x"EF");

            -- An RF reader tries to leave a message
            procedure rf_put(
                len  : in natural;
                seed : in std_logic_vector(7 downto 0)) is
            begin
                rf_put_len  <= len;
                rf_put_seed <= seed;
                wait for 1 us;
                rf_put_msg <= '1';
                wait for 1 us;
                rf_put_msg <= '0';
            end procedure;
        begin
            report "=== GROUP G-PEND: mailbox with a message waiting ===" severity note;
            write_byte(DS_UW, 16#2006#, x"01");
            rf_put(RF_MSG'length, RF_MSG(0));
            check_user(16#2006#, CTRL_RF_WAITS, "G-PEND 1: an RF message is waiting");
            check_user(16#2005#, x"20", "G-PEND 2: IT_STS_Dyn reports RF_PUT_MSG");

            -- Every data byte of an I2C message is refused, and nothing changes
            mem_write(DS_UW, 16#2008#, REFUSED_MSG, REFUSED_MSG'length, okv, nk);
            sb.check_true("G-PEND 3: I2C mailbox write over an RF message is NACKed",
                          (not okv) and nk = REFUSED_MSG'length);
            check_user(16#2006#, CTRL_RF_WAITS, "G-PEND 4: the RF message still waits");
            check_user(16#2007#, x"03", "G-PEND 5: message length unchanged");

            -- Reading only a part of the message does not free the mailbox
            mem_read(DS_UW, DS_UR, 16#2008#, 2, rd, okv);
            check_user(16#2006#, CTRL_RF_WAITS, "G-PEND 6: a partial read keeps the message");
            mem_read(DS_UW, DS_UR, 16#2008#, RF_MSG'length, rd, okv);
            for i in RF_MSG'range loop
                sb.check_slv("G-PEND 7: RF message byte " & integer'image(i), rd(i), RF_MSG(i));
            end loop;
            check_user(16#2006#, CTRL_RF_TAKEN, "G-PEND 8: reading the last byte frees the mailbox");

            -- The free mailbox takes an I2C message
            mem_write(DS_UW, 16#2008#, HOST_MSG, HOST_MSG'length, okv, nk);
            sb.check_true("G-PEND 9: I2C write to the free mailbox is ACKed", okv);

            -- An RF message is refused while the I2C message waits
            rf_put(RF_MSG'length, RF_MSG(0));
            check_user(16#2005#, x"00", "G-PEND 10: no RF_PUT_MSG for the refused RF message");
            check_user(16#2007#, x"01", "G-PEND 11: I2C message length unchanged");
            mem_read(DS_UW, DS_UR, 16#2008#, HOST_MSG'length, rd, okv);
            for i in HOST_MSG'range loop
                sb.check_slv("G-PEND 12: I2C message byte " & integer'image(i), rd(i), HOST_MSG(i));
            end loop;
            check_user(16#2006#, CTRL_HOST_WAITS, "G-PEND 13: an I2C read keeps the I2C message");
        end procedure;

        -- An RF read counts only while an I2C message is waiting
        procedure test_rf_get_empty is
            constant CTRL_HOST_TAKEN : std_logic_vector(7 downto 0) := x"41";

            -- An RF reader reads the mailbox, then the interrupt pulse ends
            procedure rf_get is
            begin
                gpo_mon_reset;
                rf_get_msg <= '1';
                wait for 1 us;
                rf_get_msg <= '0';
                wait for 300 us;
            end procedure;
        begin
            report "=== GROUP G-GET: RF read with and without a message ===" severity note;
            rf_get;
            sb.check_true("G-GET 1: one GPO pulse for the RF read of the message", gpo_falls = 1);
            check_user(16#2005#, x"40", "G-GET 2: IT_STS_Dyn reports RF_GET_MSG");

            -- The message is gone, so a second read changes nothing
            rf_get;
            sb.check_true("G-GET 3: no GPO pulse without a message", gpo_falls = 0);
            check_user(16#2005#, x"00", "G-GET 4: no RF_GET_MSG without a message");
            check_user(16#2006#, CTRL_HOST_TAKEN, "G-GET 5: MB_CTRL_Dyn unchanged");
        end procedure;

        -- Negative control: this one check must fail
        procedure test_negative_control is
        begin
            report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
            mem_read(DS_SW, DS_SR, 16#0017#, 1, rd, okv);
            if NEGCTRL = 1 then
                sb.check_slv("NEGATIVE CONTROL: wrong expected IC_REF (must FAIL)", rd(0), x"00");
            else
                report "NEGCTRL=0: negative control SKIPPED (the run then proves nothing)"
                    severity warning;
            end if;
        end procedure;

    begin
        test_init;
        test_device_select;
        test_system_read;
        test_security_session;
        test_eeprom;
        test_mailbox_enable;
        test_mailbox_from_rf;
        test_mailbox_to_rf;
        test_gpo_field;
        test_gpo_write;
        test_harvesting;
        test_mailbox_pending;
        test_rf_get_empty;
        test_negative_control;

        -- Only the negative control may fail
        wait for 2 us;
        sb.finish("ST25DV_MODEL_TB", expected_errors => 1);
        wait;
    end process stim;

end architecture sim;
