-- I2C master model for the tests of the I2C slave port
-- T is a third of an SCL period; 3*T must be at least 32 peripheral clocks
-- The bench combines these pulls with those of the device, as on an open-drain bus

library ieee;
use ieee.std_logic_1164.all;

package i2c_bfm_pkg is

    -- === Bus type ===
    -- A one pulls the line low
    type i2c_master_t is record
        sda_low : std_logic;
        scl_low : std_logic;
    end record;

    -- Both lines released
    constant I2C_MASTER_IDLE : i2c_master_t := (
        sda_low => '0',
        scl_low => '0'
    );

    -- === Procedure declarations ===
    -- START, STOP, one bit and one byte
    procedure i2c_start(
        signal m : inout i2c_master_t;
        T        : in    time);
    procedure i2c_stop (
        signal m : inout i2c_master_t;
        T        : in    time);
    procedure i2c_bit  (
        signal m : inout i2c_master_t;
        b        : in    std_logic;
        T        : in    time);
    procedure i2c_byte (
        signal m : inout i2c_master_t;
        d        : in    std_logic_vector(7 downto 0);
        T        : in    time);

    -- Ninth clock: reads the acknowledge, where a zero means ACK
    procedure i2c_get_ack(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        ack           : out   std_logic;
        T             : in    time);

    -- One byte and its acknowledge
    procedure i2c_write_byte(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        d             : in    std_logic_vector(7 downto 0);
        ack           : out   std_logic;
        T             : in    time);

    -- Versions that wait while the slave stretches the clock
    procedure i2c_wait_scl(signal scl_in : in std_logic);
    procedure i2c_bit_st  (
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        b             : in    std_logic;
        T             : in    time);
    procedure i2c_byte_st (
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        d             : in    std_logic_vector(7 downto 0);
        T             : in    time);
    procedure i2c_get_ack_st(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        signal scl_in : in    std_logic;
        ack           : out   std_logic;
        T             : in    time);

    -- Repeated START; no extra clock pulse, as the bus is already busy
    procedure i2c_restart(
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        T             : in    time);

    -- Reads a byte, then drives the ninth clock, where a zero means ACK
    procedure i2c_read_byte(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        signal scl_in : in    std_logic;
        d             : out   std_logic_vector(7 downto 0);
        T             : in    time);
    procedure i2c_put_ack  (
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        ack           : in    std_logic;
        T             : in    time);

end package i2c_bfm_pkg;

package body i2c_bfm_pkg is

    -- === Package body ===
    -- START; the SCL pulse before it clears an old start detect in the slave
    procedure i2c_start(
        signal m : inout i2c_master_t;
        T        : in    time) is
    begin
        m.sda_low <= '0';
        m.scl_low <= '0';
        wait for T;
        m.scl_low <= '1';
        wait for T;
        m.scl_low <= '0';
        wait for T;

        -- SDA falls while SCL is high
        m.sda_low <= '1';
        wait for T;
        m.scl_low <= '1';
        wait for T;
    end procedure;

    -- STOP: SDA rises while SCL is high
    procedure i2c_stop(
        signal m : inout i2c_master_t;
        T        : in    time) is
    begin
        m.scl_low <= '1';
        m.sda_low <= '1';
        wait for T;
        m.scl_low <= '0';
        wait for T;
        m.sda_low <= '0';
        wait for T;
    end procedure;

    -- One bit: set SDA while SCL is low, then pulse SCL
    procedure i2c_bit(
        signal m : inout i2c_master_t;
        b        : in    std_logic;
        T        : in    time) is
    begin
        m.scl_low <= '1';
        if b = '1' then
            m.sda_low <= '0';
        else
            m.sda_low <= '1';
        end if;
        wait for T;
        m.scl_low <= '0';
        wait for T;
        m.scl_low <= '1';
        wait for T;
    end procedure;

    -- One byte, high bit first
    procedure i2c_byte(
        signal m : inout i2c_master_t;
        d        : in    std_logic_vector(7 downto 0);
        T        : in    time) is
    begin
        for i in 7 downto 0 loop
            i2c_bit(m, d(i), T);
        end loop;
    end procedure;

    -- Ninth clock: release SDA and sample it while SCL is high
    procedure i2c_get_ack(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        ack           : out   std_logic;
        T             : in    time) is
    begin
        m.scl_low <= '1';
        m.sda_low <= '0';
        wait for T;
        m.scl_low <= '0';
        wait for T;
        ack := sda_in;
        m.scl_low <= '1';
        wait for T;
    end procedure;

    -- One byte and its acknowledge
    procedure i2c_write_byte(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        d             : in    std_logic_vector(7 downto 0);
        ack           : out   std_logic;
        T             : in    time) is
    begin
        i2c_byte(m, d, T);
        i2c_get_ack(m, sda_in, ack, T);
    end procedure;

    -- Waits until SCL is really high
    procedure i2c_wait_scl(signal scl_in : in std_logic) is
    begin
        if scl_in /= '1' then
            wait until scl_in = '1';
        end if;
    end procedure;

    -- One bit, with clock stretching
    procedure i2c_bit_st(
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        b             : in    std_logic;
        T             : in    time) is
    begin
        m.scl_low <= '1';
        if b = '1' then
            m.sda_low <= '0';
        else
            m.sda_low <= '1';
        end if;
        wait for T;
        m.scl_low <= '0';
        i2c_wait_scl(scl_in);
        wait for T;
        m.scl_low <= '1';
        wait for T;
    end procedure;

    -- One byte, with clock stretching
    procedure i2c_byte_st(
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        d             : in    std_logic_vector(7 downto 0);
        T             : in    time) is
    begin
        for i in 7 downto 0 loop
            i2c_bit_st(m, scl_in, d(i), T);
        end loop;
    end procedure;

    -- Acknowledge, with clock stretching
    procedure i2c_get_ack_st(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        signal scl_in : in    std_logic;
        ack           : out   std_logic;
        T             : in    time) is
    begin
        m.scl_low <= '1';
        m.sda_low <= '0';
        wait for T;
        m.scl_low <= '0';
        i2c_wait_scl(scl_in);
        wait for T;
        ack := sda_in;
        m.scl_low <= '1';
        wait for T;
    end procedure;

    -- Repeated START: SDA rises while SCL is low and falls while it is high
    procedure i2c_restart(
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        T             : in    time) is
    begin
        m.scl_low <= '1';
        wait for T;
        m.sda_low <= '0';
        wait for T;
        m.scl_low <= '0';
        i2c_wait_scl(scl_in);
        wait for T;
        m.sda_low <= '1';
        wait for T;
        m.scl_low <= '1';
        wait for T;
    end procedure;

    -- Reads one byte, high bit first
    procedure i2c_read_byte(
        signal m      : inout i2c_master_t;
        signal sda_in : in    std_logic;
        signal scl_in : in    std_logic;
        d             : out   std_logic_vector(7 downto 0);
        T             : in    time) is
        variable acc : std_logic_vector(7 downto 0) := (others => '0');
    begin
        m.sda_low <= '0';
        for i in 7 downto 0 loop
            m.scl_low <= '1';
            wait for T;
            m.scl_low <= '0';
            i2c_wait_scl(scl_in);
            wait for T;
            acc(i) := sda_in;
            m.scl_low <= '1';
            wait for T;
        end loop;
        d := acc;
    end procedure;

    -- Drives ACK or NACK, then releases SDA
    procedure i2c_put_ack(
        signal m      : inout i2c_master_t;
        signal scl_in : in    std_logic;
        ack           : in    std_logic;
        T             : in    time) is
    begin
        m.scl_low <= '1';
        if ack = '0' then
            m.sda_low <= '1';
        else
            m.sda_low <= '0';
        end if;
        wait for T;
        m.scl_low <= '0';
        i2c_wait_scl(scl_in);
        wait for T;
        m.scl_low <= '1';
        m.sda_low <= '0';
        wait for T;
    end procedure;

end package body i2c_bfm_pkg;
