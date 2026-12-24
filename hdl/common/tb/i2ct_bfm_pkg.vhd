-- VestaRV: I2C target bench support package
-- Register map, bus timing, word builder and status polls for the I2C target bench
-- A poll that never ends returns false instead of hanging

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package i2ct_bfm_pkg is

    -- === Register map ===
    -- Register slots
    constant I2CT_SLOT_CR  : natural := 0;
    constant I2CT_SLOT_SR  : natural := 1;
    constant I2CT_SLOT_TX  : natural := 2;
    constant I2CT_SLOT_RX  : natural := 3;
    constant I2CT_SLOT_WDG : natural := 4;

    -- Control register bits
    constant I2CT_CR_EN     : natural := 0;
    constant I2CT_CR_GCEN   : natural := 1;
    constant I2CT_CR_CSEN   : natural := 2;
    constant I2CT_CR_AEIE   : natural := 3;
    constant I2CT_CR_DATAIE : natural := 4;

    -- Lowest bit of the address and of the address mask
    constant I2CT_CR_SAD_LO  : natural := 8;
    constant I2CT_CR_SADM_LO : natural := 16;

    -- Status register bits
    constant I2CT_SR_BUSY    : natural := 0;
    constant I2CT_SR_TM      : natural := 1;
    constant I2CT_SR_AMF     : natural := 2;
    constant I2CT_SR_GCF     : natural := 3;
    constant I2CT_SR_RXF     : natural := 4;
    constant I2CT_SR_TXE     : natural := 5;
    constant I2CT_SR_OVF     : natural := 6;
    constant I2CT_SR_NACKF   : natural := 7;
    constant I2CT_SR_STOPF   : natural := 8;
    constant I2CT_SR_RSTARTF : natural := 9;
    constant I2CT_SR_ERRF    : natural := 10;

    -- === Bench constants and types ===
    -- Host model operations: a normal transfer, or SCL held low
    constant I2CT_OP_XFER : natural := 0;
    constant I2CT_OP_WDOG : natural := 1;

    -- Bytes of one transfer
    constant I2CT_MODEL_MAX_BYTES : natural := 8;
    type i2ct_byte_array is array (natural range <>) of std_logic_vector(7 downto 0);

    -- SCL timing in clocks; the target needs a clock much faster than SCL
    constant I2CT_SCL_HALF_TICKS : natural := 16;
    constant I2CT_SCL_SAMPLE_TICKS : natural := 8;

    -- Limit on waiting for a stretched clock
    constant I2CT_STRETCH_GUARD  : natural := 20000;

    -- Limit on polls, well inside the watchdog of the bench
    constant I2CT_POLL_GUARD : natural := 20000;

    -- === Function and procedure declarations ===
    -- Control word
    function i2ct_mk_cr(
        en     : std_logic;
        gcen   : std_logic;
        csen   : std_logic;
        aeie   : std_logic;
        dataie : std_logic;
        sad    : std_logic_vector(6 downto 0);
        sadm   : std_logic_vector(6 downto 0))
        return std_logic_vector;

    -- Wait until one status bit has the expected value
    procedure i2ct_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean);

    -- Wait until the bus is no longer busy
    procedure i2ct_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

end package i2ct_bfm_pkg;

package body i2ct_bfm_pkg is

    -- === Package body ===
    -- Control word
    function i2ct_mk_cr(
        en     : std_logic;
        gcen   : std_logic;
        csen   : std_logic;
        aeie   : std_logic;
        dataie : std_logic;
        sad    : std_logic_vector(6 downto 0);
        sadm   : std_logic_vector(6 downto 0))
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(I2CT_CR_EN)     := en;
        v(I2CT_CR_GCEN)   := gcen;
        v(I2CT_CR_CSEN)   := csen;
        v(I2CT_CR_AEIE)   := aeie;
        v(I2CT_CR_DATAIE) := dataie;
        v(I2CT_CR_SAD_LO  + 6 downto I2CT_CR_SAD_LO)  := sad;
        v(I2CT_CR_SADM_LO + 6 downto I2CT_CR_SADM_LO) := sadm;
        return v;
    end function;

    -- Wait for one status bit
    procedure i2ct_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, I2CT_SLOT_SR, s);
            if to_X01(s(bit_idx)) = exp_val then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > I2CT_POLL_GUARD;
        end loop;
    end procedure;

    -- Wait until not busy
    procedure i2ct_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, I2CT_SLOT_SR, s);
            if to_X01(s(I2CT_SR_BUSY)) = '0' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > I2CT_POLL_GUARD;
        end loop;
    end procedure;

end package body i2ct_bfm_pkg;
