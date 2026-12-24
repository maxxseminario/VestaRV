-- VestaRV: SPI pad model for test benches
-- Acts as an external master that drives SCK and MOSI of the chip in slave mode

library ieee;
use ieee.std_logic_1164.all;

package spi_bfm_pkg is

    -- === Pad lines ===
    -- Lines driven by the external master
    type spi_ext_master_t is record
        sck  : std_logic;
        mosi : std_logic;
    end record;

    -- Idle value: clock and data both low
    constant SPI_EXT_MASTER_IDLE : spi_ext_master_t := (
        sck  => '0',
        mosi => '0'
    );

    -- === Bus procedures ===
    -- Sends one bit, where half is the time between two SCK steps
    procedure spi_ext_send_bit(
        signal e : inout spi_ext_master_t;
        b        : in    std_logic;
        half     : in    time);

    -- Sends one bit and samples MISO at the trailing edge, as a real master does
    procedure spi_ext_xfer_bit(
        signal e    : inout spi_ext_master_t;
        b           : in    std_logic;
        half        : in    time;
        signal miso : in    std_logic;
        q           : out   std_logic);

    -- Exchanges one bit with CPHA = 1: MOSI changes at the leading edge, MISO is read at the trailing edge
    procedure spi_ext_cpha1_bit(
        signal e    : inout spi_ext_master_t;
        cpol        : in    std_logic;
        b           : in    std_logic;
        half        : in    time;
        signal miso : in    std_logic;
        q           : out   std_logic);

    -- Sends one byte, lowest bit first
    procedure spi_ext_send_byte(
        signal e : inout spi_ext_master_t;
        d        : in    std_logic_vector(7 downto 0);
        half     : in    time);

end package spi_bfm_pkg;

package body spi_bfm_pkg is

    -- === Bus procedures ===
    -- Sends one bit; MOSI stays valid past the falling SCK edge, where the slave samples it
    procedure spi_ext_send_bit(
        signal e : inout spi_ext_master_t;
        b        : in    std_logic;
        half     : in    time) is
    begin
        e.mosi <= b;
        wait for half;
        e.sck <= '1';
        wait for half;
        e.sck <= '0';
        wait for half;
    end procedure;

    -- Sends one bit and samples MISO
    procedure spi_ext_xfer_bit(
        signal e    : inout spi_ext_master_t;
        b           : in    std_logic;
        half        : in    time;
        signal miso : in    std_logic;
        q           : out   std_logic) is
    begin
        e.mosi <= b;
        wait for half;
        e.sck <= '1';
        wait for half;
        q     := miso;
        e.sck <= '0';
        wait for half;
    end procedure;

    -- Exchanges one bit with CPHA = 1
    procedure spi_ext_cpha1_bit(
        signal e    : inout spi_ext_master_t;
        cpol        : in    std_logic;
        b           : in    std_logic;
        half        : in    time;
        signal miso : in    std_logic;
        q           : out   std_logic) is
    begin
        e.sck  <= not cpol;
        e.mosi <= b;
        wait for half;
        q     := miso;
        e.sck <= cpol;
        wait for half;
    end procedure;

    -- Sends one byte
    procedure spi_ext_send_byte(
        signal e : inout spi_ext_master_t;
        d        : in    std_logic_vector(7 downto 0);
        half     : in    time) is
    begin
        for i in 0 to 7 loop
            spi_ext_send_bit(e, d(i), half);
        end loop;
    end procedure;

end package body spi_bfm_pkg;
