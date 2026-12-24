-- Model of the NTAG 5 tag, seen from its I2C slave side, and the I2C frames that a bench sends to it
-- The RF side is only a few bench inputs that say what a reader did
-- Citations [L] refer to the NTAG 5 link data sheet

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- === I2C master for the benches ===
-- A one on sdao or sclo pulls the line low; tq is a quarter of a bit
package ntag5_bfm_pkg is

    -- Default address of the tag
    constant NTAG5_ADDR : std_logic_vector(6 downto 0) := "1010100";

    -- Bytes of a frame
    type u8_arr is array (natural range <>) of std_logic_vector(7 downto 0);

    -- Block address as the first two bytes of a frame
    function block_addr(blk : natural) return u8_arr;

    -- Number as a 16-bit word, for the checks
    function nat16(v : natural) return std_logic_vector;

    -- Bus idle, START and STOP
    procedure i2c_idle(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        tq          : in  time);
    procedure i2c_start(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        tq          : in  time);
    procedure i2c_stop(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        tq          : in  time);

    -- Write one byte and read the acknowledge
    procedure i2c_wbyte(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        signal sdai : in  std_logic;
        tq          : in  time;
        b           : in  std_logic_vector(7 downto 0);
        ack         : out boolean);

    -- Write a frame that starts with the block address
    -- nack_idx is the index of the first refused byte, or -1
    procedure i2c_write_frame(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        signal sdai : in  std_logic;
        tq          : in  time;
        data        : in  u8_arr;
        addr_ack    : out boolean;
        nack_idx    : out integer);

    -- Read n bytes and refuse the last one
    procedure i2c_read_frame(
        signal sdao : out std_logic;
        signal sclo : out std_logic;
        signal sdai : in  std_logic;
        tq          : in  time;
        n           : in  natural;
        addr_ack    : out boolean;
        d           : out u8_arr);

end package ntag5_bfm_pkg;

package body ntag5_bfm_pkg is

    -- Block address, high byte first
    function block_addr(blk : natural) return u8_arr is
        constant A : std_logic_vector(15 downto 0) := nat16(blk);
    begin
        return (A(15 downto 8), A(7 downto 0));
    end function;

    -- 16-bit word
    function nat16(v : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(v, 16));
    end function;

    -- Bus idle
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
        wait for 2 * tq;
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
            sdao <= not b(i);
            wait for tq;
            sclo <= '0';
            wait for 2 * tq;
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
        wait for 2 * tq;
        sclo <= '1';
        wait for tq;
        sdao <= '0';
        b := v;
    end procedure;

    -- Write a frame up to the first refused byte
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
        i2c_wbyte(sdao, sclo, sdai, tq, NTAG5_ADDR & '0', a);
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
        i2c_wbyte(sdao, sclo, sdai, tq, NTAG5_ADDR & '1', a);
        addr_ack := a;
        if a then
            for k in 0 to n - 1 loop
                i2c_rbyte(sdao, sclo, sdai, tq, (k < n - 1), b);
                d(k) := b;
            end loop;
        end if;
        i2c_stop(sdao, sclo, tq);
    end procedure;

end package body ntag5_bfm_pkg;

-- === Model ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ntag5_model is
    generic (
        -- NTP5332 or NTA5332; both behave the same on I2C
        VARIANT : string := "NTP5332";

        -- Slave address after reset
        I2C_ADDR : std_logic_vector(6 downto 0) := "1010100";

        -- Length of a write cycle; assumed, as the data sheet gives none
        EEPROM_PROG_TIME : time := 500 us
    );
    port (
        -- I2C bus
        scl    : in std_logic;
        sda_in : in std_logic;

        -- A one on an _oe output pulls the line low; the clock is never stretched
        sda_out : out std_logic := '0';
        sda_oe  : out std_logic := '0';
        scl_out : out std_logic := '0';
        scl_oe  : out std_logic := '0';

        -- Event detection pin, active low
        ed_n_oe : out std_logic := '0';

        -- RF side: field present, field strong enough, and SRAM accesses by the reader
        rf_field       : in std_logic := '0';
        rf_power_ok    : in std_logic := '1';
        rf_write_sram  : in std_logic := '0';
        rf_read_sram   : in std_logic := '0';

        -- First byte and length of the data the reader writes, and its lock on I2C
        rf_data        : in std_logic_vector(7 downto 0) := x"00";
        rf_sram_len    : in natural range 0 to 256 := 256;
        rf_disable_i2c : in std_logic := '0';

        -- Energy harvesting; a voltage of 0 means a reserved code
        eh_enabled    : out std_logic := '0';
        eh_vout_on    : out std_logic := '0';
        eh_vout_mv    : out natural   := 1800;
        eh_iout_ua    : out natural   := 400;
        eh_vout_rfu_v : out std_logic := '0';

        -- Observations: frames, last address phase, refused bytes and bytes moved
        obs_variant_ok      : out std_logic := '0';
        obs_txn_count       : out natural   := 0;
        obs_addr_acked      : out std_logic := '0';
        obs_last_addr       : out std_logic_vector(6 downto 0) := (others => '0');
        obs_last_rnw        : out std_logic := '0';
        obs_last_block      : out natural   := 0;
        obs_nack_count      : out natural   := 0;
        obs_wbyte_count     : out natural   := 0;
        obs_rbyte_count     : out natural   := 0;

        -- Pass-through state; direction 1 is NFC to I2C
        obs_sram_data_ready : out std_logic := '0';
        obs_pt_dir          : out std_logic := '0';
        obs_eep_busy        : out std_logic := '0'
    );
end entity ntag5_model;

architecture behavioral of ntag5_model is

    -- === Constants and types ===
    -- Sizes of the memories; a block is four bytes
    constant EEP_BYTES  : natural := 2048;
    constant CFG_BLOCKS : natural := 160;
    constant REG_BLOCKS : natural := 16;
    constant SRAM_BYTES : natural := 256;

    -- Block addresses of each memory
    constant BLK_USER_LAST_RW : natural := 16#01FE#;
    constant BLK_COUNTER      : natural := 16#01FF#;
    constant BLK_CFG_BASE     : natural := 16#1000#;
    constant BLK_CFG_LAST     : natural := 16#109F#;
    constant BLK_REG_BASE     : natural := 16#10A0#;
    constant BLK_REG_LAST     : natural := 16#10AF#;
    constant BLK_SRAM_BASE    : natural := 16#2000#;
    constant BLK_SRAM_TERM    : natural := 16#203F#;

    -- Configuration blocks, relative to their base
    constant CFO_CONFIG   : natural := 16#37#;
    constant CFO_SYNC     : natural := 16#38#;
    constant CFO_PWMGPIO  : natural := 16#39#;
    constant CFO_PWM0     : natural := 16#3A#;
    constant CFO_PWM1     : natural := 16#3B#;
    constant CFO_WDT      : natural := 16#3C#;
    constant CFO_EHED     : natural := 16#3D#;
    constant CFO_I2CSLV   : natural := 16#3E#;
    constant CFO_LOCK_BL  : natural := 16#8A#;

    -- Session register blocks, relative to their base
    constant RGO_STATUS : natural := 0;
    constant RGO_CONFIG : natural := 1;
    constant RGO_SYNC   : natural := 2;
    constant RGO_PWMGP  : natural := 3;
    constant RGO_PWM0   : natural := 4;
    constant RGO_PWM1   : natural := 5;
    constant RGO_WDT    : natural := 6;
    constant RGO_EH     : natural := 7;
    constant RGO_ED     : natural := 8;
    constant RGO_I2CSLV : natural := 9;
    constant RGO_RESET  : natural := 10;
    constant RGO_EDCLR  : natural := 11;

    -- Byte storage for the memories
    type byte_arr_t is array (natural range <>) of std_logic_vector(7 downto 0);

    -- Bits of each session register that the I2C side can write
    constant REG_I2C_WMASK : byte_arr_t(0 to REG_BLOCKS*4 - 1) := (
        -- Status
        0      => x"58",
        1      => x"02",

        -- Configuration
        4      => x"21",
        5      => x"0D",
        6      => x"00",

        -- Synchronization block
        8      => x"FF",
        9      => x"FF",
        10     => x"FF",

        -- PWM and GPIO
        12     => x"FF",
        13     => x"FF",
        14     => x"FF",
        16     => x"FF",
        17     => x"FF",
        18     => x"FF",
        19     => x"FF",
        20     => x"FF",
        21     => x"FF",
        22     => x"FF",
        23     => x"FF",

        -- Watchdog
        24     => x"FF",
        25     => x"FF",
        26     => x"FF",

        -- Energy harvesting, read only from I2C
        28     => x"00",

        -- Event detection
        32     => x"0F",

        -- I2C slave
        36     => x"00",
        37     => x"0C",

        -- Reset and event clear
        40     => x"FF",
        44     => x"01",

        -- I2C master
        48     => x"FF",
        49     => x"FF",
        52     => x"00",
        others => x"00"
    );

    -- === Reset contents and helpers ===
    -- User memory as delivered; the rest is 0 so that runs repeat
    function eep_init return byte_arr_t is
        variable e : byte_arr_t(0 to EEP_BYTES - 1) := (others => x"00");
    begin
        -- Capability container
        e(0)  := x"E1";
        e(1)  := x"40";
        e(2)  := x"80";
        e(3)  := x"09";

        -- NDEF message
        e(4)  := x"03";
        e(5)  := x"10";
        e(6)  := x"D1";
        e(7)  := x"01";
        e(8)  := x"0C";
        e(9)  := x"55";
        e(10) := x"01";
        e(11) := x"6E";
        e(12) := x"78";
        e(13) := x"70";
        e(14) := x"2E";
        e(15) := x"63";
        e(16) := x"6F";
        e(17) := x"6D";
        e(18) := x"2F";
        e(19) := x"6E";
        e(20) := x"66";
        e(21) := x"63";
        e(22) := x"FE";
        e(23) := x"00";
        return e;
    end function;

    -- Configuration memory as delivered
    function cfg_init return byte_arr_t is
        variable c : byte_arr_t(0 to CFG_BLOCKS*4 - 1) := (others => x"00");
    begin
        -- Harvesting mode
        c(CFO_CONFIG*4 + 0) := x"08";
        c(CFO_CONFIG*4 + 1) := x"00";

        -- Extended commands and slew rates
        c(CFO_CONFIG*4 + 2) := x"0F";

        -- Watchdog enabled
        c(CFO_WDT*4 + 2) := x"01";

        -- Energy harvesting and event detection off
        c(CFO_EHED*4 + 0) := x"00";
        c(CFO_EHED*4 + 2) := x"00";

        -- Slave address
        c(CFO_I2CSLV*4 + 0) := '0' & I2C_ADDR;
        c(CFO_I2CSLV*4 + 1) := x"00";
        return c;
    end function;

    -- Copies the configuration into the session registers, as after power-up
    function reg_init(c : byte_arr_t) return byte_arr_t is
        variable r : byte_arr_t(0 to REG_BLOCKS*4 - 1) := (others => x"00");
    begin
        for i in 0 to 2 loop
            r(RGO_CONFIG*4 + i) := c(CFO_CONFIG*4  + i);
            r(RGO_SYNC*4   + i) := c(CFO_SYNC*4    + i);
            r(RGO_PWMGP*4  + i) := c(CFO_PWMGPIO*4 + i);
            r(RGO_WDT*4    + i) := c(CFO_WDT*4     + i);
        end loop;
        for i in 0 to 3 loop
            r(RGO_PWM0*4 + i) := c(CFO_PWM0*4 + i);
            r(RGO_PWM1*4 + i) := c(CFO_PWM1*4 + i);
        end loop;
        r(RGO_ED*4     + 0) := c(CFO_EHED*4   + 2);
        r(RGO_I2CSLV*4 + 0) := c(CFO_I2CSLV*4 + 0);
        r(RGO_I2CSLV*4 + 1) := c(CFO_I2CSLV*4 + 1);
        return r;
    end function;

    -- True for a reserved configuration block; only the known ranges are listed
    function cfg_block_is_rfu(blk : natural) return boolean is
    begin
        if blk = 16#100A# or blk = 16#100B# or blk = 16#100F# then
            return true;
        elsif blk >= 16#1018# and blk <= 16#101F# then
            return true;
        elsif blk >= 16#1040# and blk <= 16#1044# then
            return true;
        elsif blk >= 16#1059# and blk <= 16#1069# then
            return true;
        elsif blk >= 16#109A# and blk <= 16#109F# then
            return true;
        end if;
        return false;
    end function;

    -- Boolean to std_logic
    function to_sl(cond : boolean) return std_logic is
    begin
        if cond then
            return '1';
        else
            return '0';
        end if;
    end function;

    -- True for the two tag types this model covers
    function variant_known(v : string) return boolean is
    begin
        if v'length /= 7 then
            return false;
        end if;
        return v = "NTP5332" or v = "NTA5332";
    end function;

    -- === Signal declarations ===
    -- Write cycle in progress
    signal eep_busy : std_logic := '0';

begin

    -- === Bus clock drive and settings check ===
    -- Never drives the clock, and only pulls the data low
    scl_out <= '0';
    scl_oe  <= '0';
    sda_out <= '0';

    -- Static observations
    obs_variant_ok <= to_sl(variant_known(VARIANT));
    obs_eep_busy   <= eep_busy;

    assert variant_known(VARIANT)
        report "ntag5_model: unknown VARIANT """ & VARIANT &
               """ (expected NTP5332 or NTA5332); I2C behavior is identical " &
               "for both, so the model still runs."
        severity warning;

    -- === Tag behavior ===
    -- Bus frames, memories, RF inputs and all outputs
    slave : process (
        scl,
        sda_in,
        rf_field,
        rf_power_ok,
        rf_write_sram,
        rf_read_sram,
        rf_disable_i2c)

        -- Memories
        variable eep  : byte_arr_t(0 to EEP_BYTES - 1)      := eep_init;
        variable cfg  : byte_arr_t(0 to CFG_BLOCKS*4 - 1)   := cfg_init;
        variable regs : byte_arr_t(0 to REG_BLOCKS*4 - 1)   := reg_init(cfg_init);
        variable sram : byte_arr_t(0 to SRAM_BYTES - 1)     := (others => x"00");

        -- Frame state; edge counts the clock rises since the START
        variable active     : boolean := false;
        variable edge       : natural := 0;
        variable shift      : std_logic_vector(7 downto 0) := (others => '0');
        variable is_read    : boolean := false;
        variable addr_ok    : boolean := false;
        variable read_done  : boolean := false;
        variable frame_dead : boolean := false;

        -- Address pointer, which survives a STOP so that a read can use it
        variable ptr_valid : boolean := false;
        variable ptr_blk   : natural := 0;
        variable ptr_byt   : natural := 0;
        variable is_reg    : boolean := false;
        variable reg_rega  : natural := 0;
        variable reg_mask  : std_logic_vector(7 downto 0) := x"00";

        -- Block write, committed at the STOP
        variable stg      : byte_arr_t(0 to 3) := (others => x"00");
        variable stg_blk  : natural := 0;
        variable stg_pend : boolean := false;

        -- Status bits and the latches of the event sources
        variable eep_err  : std_logic := '0';
        variable sram_rdy : std_logic := '0';
        variable ed_i2c   : std_logic := '0';
        variable ed_nfc   : std_logic := '0';
        variable ed_swi   : std_logic := '0';

        -- Counters
        variable txn_v   : natural := 0;
        variable nack_v  : natural := 0;
        variable wcnt_v  : natural := 0;
        variable rcnt_v  : natural := 0;

        -- Scratch variables
        variable g         : natural;
        variable bp        : natural;
        variable n         : natural;
        variable d         : natural;
        variable blk_v     : natural;
        variable idx       : natural;
        variable rd_v      : std_logic_vector(7 downto 0) := x"FF";
        variable ack_v     : boolean;
        variable ehb       : std_logic_vector(7 downto 0);
        variable cfg1      : std_logic_vector(7 downto 0);
        variable st0       : std_logic_vector(7 downto 0);
        variable st1       : std_logic_vector(7 downto 0);
        variable eh_en_v   : std_logic;
        variable ed_src    : natural;
        variable ed_on     : std_logic;
        variable lock_bit  : natural;
        variable lock_byte : natural;
        variable wmask     : std_logic_vector(7 downto 0);
        variable oldb      : std_logic_vector(7 downto 0);
        variable newb      : std_logic_vector(7 downto 0);
        variable nfill     : natural;

        -- Reads one memory byte; a block that is not accessible reads FFh
        procedure mem_read(
            blk : in  natural;
            byt : in  natural;
            val : out std_logic_vector(7 downto 0)) is
        begin
            if blk <= BLK_USER_LAST_RW then
                val := eep(blk*4 + byt);
            elsif blk = BLK_COUNTER then
                val := x"FF";
            elsif blk >= BLK_CFG_BASE and blk <= BLK_CFG_LAST then
                val := cfg((blk - BLK_CFG_BASE)*4 + byt);
            elsif blk >= BLK_SRAM_BASE and blk <= BLK_SRAM_TERM then
                if regs(RGO_CONFIG*4 + 1)(1) = '1' then
                    val := sram((blk - BLK_SRAM_BASE)*4 + byt);
                else
                    val := x"FF";
                end if;
            else
                val := x"FF";
            end if;
        end procedure;

    begin
        -- The reader wrote the SRAM
        if rf_write_sram'event and to_X01(rf_write_sram) = '1' then
            nfill := rf_sram_len;
            if nfill > SRAM_BYTES then
                nfill := SRAM_BYTES;
            end if;
            for i in 0 to SRAM_BYTES - 1 loop
                if i < nfill then
                    sram(i) := std_logic_vector(unsigned(rf_data) +
                                                to_unsigned(i mod 256, 8));
                end if;
            end loop;

            -- In the direction NFC to I2C this hands the buffer to the host
            if regs(RGO_CONFIG*4 + 1)(0) = '1' then
                sram_rdy := '1';
                ed_nfc   := '1';
            end if;
        end if;

        -- The reader has read the SRAM
        if rf_read_sram'event and to_X01(rf_read_sram) = '1' then
            if regs(RGO_CONFIG*4 + 1)(0) = '0' then
                sram_rdy := '0';
                ed_i2c   := '1';
            end if;
        end if;

        -- The field is lost
        if rf_field'event and to_X01(rf_field) = '0' then
            ed_i2c := '0';
            ed_nfc := '0';
        end if;

        -- START, repeated START or STOP
        if sda_in'event and to_X01(scl) = '1' then
            if to_X01(sda_in) = '0' then
                -- A repeated START can drop the address pointer; this effect is assumed
                if active and regs(RGO_I2CSLV*4 + 1)(2) = '1' then
                    ptr_valid := false;
                end if;
                edge       := 0;
                shift      := (others => '0');
                is_read    := false;
                addr_ok    := false;
                read_done  := false;
                frame_dead := false;
                active     := true;
                sda_oe <= '0';
            else
                -- STOP: commit a staged block write
                if active then
                    if stg_pend then
                        if stg_blk <= BLK_USER_LAST_RW then
                            for i in 0 to 3 loop
                                eep(stg_blk*4 + i) := stg(i);
                            end loop;
                        elsif stg_blk >= BLK_CFG_BASE and stg_blk <= BLK_CFG_LAST then
                            for i in 0 to 3 loop
                                idx := (stg_blk - BLK_CFG_BASE)*4 + i;

                                -- Lock bits can only be set
                                if stg_blk >= 16#108A# and stg_blk <= 16#1091#
                                   and i <= 1 then
                                    cfg(idx) := cfg(idx) or stg(i);
                                else
                                    cfg(idx) := stg(i);
                                end if;
                            end loop;

                            -- Writing this code raises the software event
                            if stg_blk = BLK_CFG_BASE + CFO_EHED then
                                if stg(2)(3 downto 0) = "1101" then
                                    ed_swi := '1';
                                end if;
                            end if;
                        end if;
                        stg_pend := false;

                        -- Start the write cycle
                        eep_busy <= '1', '0' after EEPROM_PROG_TIME;
                    end if;
                    txn_v := txn_v + 1;
                    obs_txn_count   <= txn_v;
                    obs_wbyte_count <= wcnt_v;
                    obs_rbyte_count <= rcnt_v;
                end if;
                active := false;
                sda_oe <= '0';
            end if;
        elsif active and scl'event and to_X01(scl) = '1' then
            -- Rising clock edge: sample
            g  := edge / 9;
            bp := edge mod 9;
            if bp < 8 then
                if g = 0 or (not is_read) then
                    shift := shift(6 downto 0) & to_X01(sda_in);
                end if;
            else
                -- A NACK from the host ends a read
                if g > 0 and is_read then
                    if to_X01(sda_in) = '1' then
                        read_done := true;
                    end if;
                end if;
            end if;
            edge := edge + 1;
        elsif active and scl'event and to_X01(scl) = '0' then
            -- Falling clock edge: act on the last bit and drive the next one
            g  := edge / 9;
            bp := edge mod 9;

            -- Silent for the rest of the frame
            if read_done or frame_dead then
                sda_oe <= '0';
            elsif g = 0 then
                if bp = 8 then
                    -- Address byte
                    -- Compare the address in the acknowledge slot
                    is_read := (shift(0) = '1');
                    addr_ok := (shift(7 downto 1) = regs(RGO_I2CSLV*4 + 0)(6 downto 0));
                    obs_last_addr <= shift(7 downto 1);
                    obs_last_rnw  <= shift(0);
                    wcnt_v := 0;
                    rcnt_v := 0;
                    if addr_ok then
                        obs_addr_acked <= '1';
                        sda_oe <= '1';
                    else
                        obs_addr_acked <= '0';
                        nack_v := nack_v + 1;
                        obs_nack_count <= nack_v;
                        frame_dead := true;
                        sda_oe <= '0';
                    end if;
                else
                    -- Address bits: the master drives
                    sda_oe <= '0';
                end if;
            else
                -- Data bytes
                n := g - 1;

                if is_read then
                    -- Read: fetch the next byte, then shift it out
                    if bp = 0 then
                        if not ptr_valid then
                            rd_v := x"FF";
                        elsif is_reg then
                            -- A register read; further reads repeat the byte, which is assumed
                            idx := (ptr_blk - BLK_REG_BASE)*4 + reg_rega;

                            -- Status 0 is computed live
                            if ptr_blk = BLK_REG_BASE and reg_rega = 0 then
                                st0 := (others => '0');
                                st0(7) := eep_busy;
                                st0(6) := eep_err;
                                st0(5) := sram_rdy;
                                st0(4) := regs(RGO_STATUS*4 + 0)(4);
                                st0(3) := regs(RGO_STATUS*4 + 0)(3);
                                st0(2) := regs(RGO_CONFIG*4 + 1)(0);
                                st0(1) := '1';
                                st0(0) := to_X01(rf_field);
                                rd_v := st0;
                            elsif ptr_blk = BLK_REG_BASE and reg_rega = 1 then
                                -- Status 1
                                st1 := (others => '0');
                                st1(7) := '1';
                                st1(6) := to_X01(rf_field);
                                st1(1) := regs(RGO_STATUS*4 + 1)(1);
                                rd_v := st1;
                            elsif ptr_blk = BLK_REG_BASE + RGO_EH and reg_rega = 0 then
                                -- Harvesting status; the load check is reported without its trigger
                                ehb := (others => '0');
                                ehb(0) := regs(RGO_EH*4 + 0)(0);
                                if ehb(0) = '0' then
                                    ehb(7) := to_X01(rf_field) and to_X01(rf_power_ok);
                                end if;
                                rd_v := ehb;
                            else
                                -- Any other register
                                rd_v := regs(idx);
                            end if;
                        else
                            -- A memory read moves on to the next byte
                            mem_read(ptr_blk, ptr_byt, rd_v);
                            if ptr_byt = 3 then
                                ptr_byt := 0;
                                ptr_blk := ptr_blk + 1;
                            else
                                ptr_byt := ptr_byt + 1;
                            end if;

                            -- Reading the last block empties the pass-through buffer; assumed handshake
                            if ptr_blk = BLK_SRAM_TERM + 1 and ptr_byt = 0
                               and regs(RGO_CONFIG*4 + 1)(0) = '1' then
                                sram_rdy := '0';
                                ed_nfc   := '0';
                            end if;
                        end if;
                        rcnt_v := rcnt_v + 1;
                        sda_oe  <= not rd_v(7);
                    elsif bp < 8 then
                        sda_oe  <= not rd_v(7 - bp);
                    else
                        -- Acknowledge slot: the master drives
                        sda_oe <= '0';
                    end if;
                else
                    -- Write: act on each byte in its acknowledge slot
                    if bp /= 8 then
                        sda_oe <= '0';
                    else
                        ack_v := true;

                        -- Block address, high byte
                        if n = 0 then
                            ptr_blk := to_integer(unsigned(shift)) * 256;
                        elsif n = 1 then
                            -- Block address, low byte
                            blk_v   := ptr_blk + to_integer(unsigned(shift));
                            ptr_blk := blk_v;
                            ptr_byt := 0;
                            is_reg  := (blk_v >= BLK_REG_BASE and blk_v <= BLK_REG_LAST);
                            ptr_valid := true;
                            obs_last_block <= blk_v;

                            -- Refused while I2C is disabled or a write cycle runs
                            if to_X01(rf_disable_i2c) = '1' then
                                ack_v := false;
                            elsif (not is_reg) and eep_busy = '1' then
                                ack_v := false;
                            end if;
                        elsif is_reg then
                            if n = 2 then
                                -- Register write: register, mask, data
                                reg_rega := to_integer(unsigned(shift(1 downto 0)));
                            elsif n = 3 then
                                reg_mask := shift;
                            elsif n = 4 then
                                idx   := (ptr_blk - BLK_REG_BASE)*4 + reg_rega;
                                wmask := reg_mask and REG_I2C_WMASK(idx);
                                oldb  := regs(idx);
                                newb  := (oldb and (not wmask)) or (shift and wmask);

                                -- System reset: refuse the byte and reload the registers
                                if ptr_blk = BLK_REG_BASE + RGO_RESET
                                   and reg_rega = 0 and shift = x"E7" then
                                    ack_v    := false;
                                    regs     := reg_init(cfg);
                                    ed_i2c   := '0';
                                    ed_nfc   := '0';
                                    ed_swi   := '0';
                                    sram_rdy := '0';
                                    eep_err  := '0';
                                    ptr_valid := false;
                                else
                                    -- Masked write and its side effects
                                    regs(idx) := newb;

                                    -- Event clear
                                    if ptr_blk = BLK_REG_BASE + RGO_EDCLR
                                       and reg_rega = 0 and newb(0) = '1' then
                                        ed_i2c := '0';
                                        ed_nfc := '0';
                                        ed_swi := '0';
                                        regs(idx)(0) := '0';
                                    end if;

                                    -- Software event
                                    if ptr_blk = BLK_REG_BASE + RGO_ED
                                       and reg_rega = 0
                                       and newb(3 downto 0) = "1101" then
                                        ed_swi := '1';
                                    end if;

                                    -- The soft reset bit clears itself
                                    if ptr_blk = BLK_REG_BASE + RGO_I2CSLV
                                       and reg_rega = 1 and newb(3) = '1' then
                                        regs(idx)(3) := '0';
                                    end if;
                                end if;
                                wcnt_v := wcnt_v + 1;
                            else
                                -- Extra bytes are refused
                                ack_v := false;
                            end if;
                        else
                            -- Memory write
                            d := n - 2;

                            -- SRAM: written byte by byte, if enabled
                            if ptr_blk >= BLK_SRAM_BASE and ptr_blk <= BLK_SRAM_TERM then
                                if regs(RGO_CONFIG*4 + 1)(1) = '0' then
                                    ack_v := false;
                                elsif d >= SRAM_BYTES then
                                    ack_v := false;
                                else
                                    idx := (ptr_blk - BLK_SRAM_BASE)*4 + ptr_byt;
                                    sram(idx) := shift;

                                    -- In the direction I2C to NFC the last block hands the buffer to the reader
                                    if ptr_blk = BLK_SRAM_TERM and ptr_byt = 3
                                       and regs(RGO_CONFIG*4 + 1)(0) = '0' then
                                        sram_rdy := '1';
                                        ed_i2c   := '0';
                                    end if;
                                    if ptr_byt = 3 then
                                        ptr_byt := 0;
                                        ptr_blk := ptr_blk + 1;
                                    else
                                        ptr_byt := ptr_byt + 1;
                                    end if;
                                    wcnt_v := wcnt_v + 1;
                                end if;
                            elsif (ptr_blk <= BLK_USER_LAST_RW) or
                                  (ptr_blk >= BLK_CFG_BASE and ptr_blk <= BLK_CFG_LAST) then
                                -- User and configuration memory: one block for each frame
                                if d > 3 then
                                    ack_v := false;
                                else
                                    stg(d) := shift;

                                    -- The last byte decides whether the block is writable
                                    if d = 3 then
                                        ack_v := true;

                                        -- One lock bit covers four user blocks
                                        if ptr_blk <= BLK_USER_LAST_RW then
                                            lock_bit  := ptr_blk / 4;
                                            lock_byte := lock_bit / 8;
                                            idx := (CFO_LOCK_BL + lock_byte/2)*4
                                                   + (lock_byte mod 2);
                                            if cfg(idx)(lock_bit mod 8) = '1' then
                                                ack_v   := false;
                                                eep_err := '1';
                                            end if;
                                        elsif cfg_block_is_rfu(ptr_blk) then
                                            -- Reserved block
                                            ack_v   := false;
                                            eep_err := '1';
                                        end if;
                                        if ack_v then
                                            stg_blk  := ptr_blk;
                                            stg_pend := true;
                                        end if;
                                    end if;
                                    if ack_v then
                                        wcnt_v := wcnt_v + 1;
                                    end if;
                                end if;
                            else
                                -- An unmapped block is refused, which is assumed
                                ack_v := false;
                            end if;
                        end if;

                        -- Drive the acknowledge
                        if ack_v then
                            sda_oe <= '1';
                        else
                            sda_oe <= '0';
                            nack_v := nack_v + 1;
                            obs_nack_count <= nack_v;
                            frame_dead := true;
                        end if;
                    end if;
                end if;
            end if;
        end if;

        -- === Derived outputs ===
        -- Settings that the outputs depend on
        ehb  := cfg(CFO_EHED*4 + 0);
        cfg1 := regs(RGO_CONFIG*4 + 1);

        -- Smallest harvesting current of each setting, in microamps
        case ehb(6 downto 4) is
            when "000"  => eh_iout_ua <= 400;
            when "001"  => eh_iout_ua <= 600;
            when "010"  => eh_iout_ua <= 1400;
            when "011"  => eh_iout_ua <= 2700;
            when "100"  => eh_iout_ua <= 4000;
            when "101"  => eh_iout_ua <= 6500;
            when "110"  => eh_iout_ua <= 9000;
            when others => eh_iout_ua <= 12500;
        end case;

        -- Harvesting voltage in millivolts; the reserved code gives 0
        case ehb(2 downto 1) is
            when "00"   =>
                eh_vout_mv <= 1800;
                eh_vout_rfu_v <= '0';
            when "01"   =>
                eh_vout_mv <= 2400;
                eh_vout_rfu_v <= '0';
            when "10"   =>
                eh_vout_mv <= 3000;
                eh_vout_rfu_v <= '0';
            when others =>
                eh_vout_mv <= 0;
                eh_vout_rfu_v <= '1';
        end case;

        -- The output needs the field and enough power
        eh_en_v := ehb(0) or regs(RGO_EH*4 + 0)(0);
        eh_enabled <= eh_en_v;
        if eh_en_v = '1' and to_X01(rf_field) = '1' and
           (ehb(3) = '1' or to_X01(rf_power_ok) = '1') then
            eh_vout_on <= '1';
        else
            eh_vout_on <= '0';
        end if;

        -- Event detection pin: field, SRAM read, SRAM written, or software event
        ed_src := to_integer(unsigned(regs(RGO_ED*4 + 0)(3 downto 0)));
        case ed_src is
            when 1      => ed_on := to_X01(rf_field);
            when 3      => ed_on := ed_i2c and to_X01(rf_field);
            when 4      => ed_on := ed_nfc and to_X01(rf_field);
            when 13     => ed_on := ed_swi;
            when others => ed_on := '0';
        end case;
        ed_n_oe <= ed_on;

        -- Pass-through status
        obs_sram_data_ready <= sram_rdy;
        obs_pt_dir          <= cfg1(0);
    end process slave;

end architecture behavioral;
