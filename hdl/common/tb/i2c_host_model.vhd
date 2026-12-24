-- I2C host model for the tests of the I2C target peripheral
-- Each rising edge of cfg_go runs one segment, and obs_count steps when it ends
-- Timing and sample points never depend on signals inside the device under test

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.i2ct_bfm_pkg.all;

entity i2c_host_model is
    port (
        -- Resolved bus
        scl_in : in std_logic;
        sda_in : in std_logic;

        -- Open-drain outputs; a one on an enable pulls the line low
        sda_out : out std_logic := '0';
        sda_oe  : out std_logic := '0';
        scl_out : out std_logic := '0';
        scl_oe  : out std_logic := '0';

        -- Settings, stable during a segment
        -- A segment can begin with a repeated START, and can end without a STOP
        cfg_go          : in std_logic := '0';
        cfg_op          : in natural   := I2CT_OP_XFER;
        cfg_sr          : in boolean   := false;
        cfg_stop        : in boolean   := true;

        -- Address, direction (one means read) and data
        cfg_addr        : in std_logic_vector(6 downto 0) := (others => '0');
        cfg_rnw         : in std_logic := '0';
        cfg_nbytes      : in natural   := 0;
        cfg_wdata       : in i2ct_byte_array(0 to I2CT_MODEL_MAX_BYTES-1) := (others => (others => '0'));

        -- Acknowledge for each byte read; a one means ACK
        cfg_rd_ack      : in std_logic_vector(0 to I2CT_MODEL_MAX_BYTES-1) := (others => '0');

        -- Watchdog test: how long to hold the clock low
        cfg_hold        : in natural   := 0;

        -- Forces obs_viol, to test the check itself
        cfg_corrupt     : in boolean   := false;

        -- Clock period of the bench
        cfg_tick_period : in time      := 40 ns;

        -- Results, held until the next segment
        obs_count     : out natural := 0;

        -- Acknowledges from the device; a one means ACK
        obs_addr_ack  : out std_logic := '0';
        obs_wr_ack    : out std_logic_vector(0 to I2CT_MODEL_MAX_BYTES-1) := (others => '0');

        -- Data read
        obs_rdata     : out i2ct_byte_array(0 to I2CT_MODEL_MAX_BYTES-1) := (others => (others => '0'));

        -- The device stretches the clock now, did so in this segment, or never let go
        obs_wait_scl  : out std_logic := '0';
        obs_stretched : out std_logic := '0';
        obs_timeout   : out std_logic := '0';

        -- The data line changed while the clock was high
        obs_viol      : out std_logic := '0'
    );
end entity i2c_host_model;

architecture behavioral of i2c_host_model is
    -- === Constants ===
    -- Ticks after the release of SCL before a low level counts as a stretch
    constant STRETCH_THRESH : natural := 4;
begin

    -- === Bus drive ===
    -- The model never drives a line high
    sda_out <= '0';
    scl_out <= '0';

    -- === Bus controller ===
    -- Runs one segment for each rising edge of cfg_go
    ctrl : process
        variable tickp       : time := 40 ns;
        variable addr_byte   : std_logic_vector(7 downto 0);
        variable wb          : std_logic_vector(7 downto 0);
        variable rb          : std_logic_vector(7 downto 0);
        variable got         : std_logic;
        variable stretched_v : std_logic := '0';
        variable timeout_v   : std_logic := '0';
        variable cnt         : natural   := 0;

        -- Waits n ticks
        procedure tk(n : natural) is
        begin
            if n > 0 then wait for n * tickp; end if;
        end procedure;

        -- Pull or release a line
        procedure sda_low is begin sda_oe <= '1'; end procedure;
        procedure sda_rel is begin sda_oe <= '0'; end procedure;
        procedure scl_low is begin scl_oe <= '1'; end procedure;

        -- Releases SCL and waits until it is high, with a limit
        procedure scl_release_wait is
            variable g : natural := 0;
        begin
            scl_oe <= '0';
            loop
                exit when to_X01(scl_in) = '1';
                g := g + 1;
                if g = STRETCH_THRESH then
                    stretched_v  := '1';
                    obs_wait_scl <= '1';
                end if;
                wait for tickp;
                exit when g > I2CT_STRETCH_GUARD;
            end loop;
            if g > I2CT_STRETCH_GUARD then timeout_v := '1'; end if;
            obs_wait_scl <= '0';
        end procedure;

        -- Sends one bit
        procedure wr_bit(level : std_logic) is
        begin
            if level = '1' then
                sda_rel;
            else
                sda_low;
            end if;
            tk(I2CT_SCL_HALF_TICKS);
            scl_release_wait;
            tk(I2CT_SCL_HALF_TICKS);
            scl_low;
        end procedure;

        -- Reads one bit in the middle of the high phase, and again at its end
        procedure rd_bit(bitval : out std_logic) is
            variable s1 : std_logic;
            variable s2 : std_logic;
        begin
            sda_rel;
            tk(I2CT_SCL_HALF_TICKS);
            scl_release_wait;
            tk(I2CT_SCL_SAMPLE_TICKS);
            s1 := to_X01(sda_in);
            tk(I2CT_SCL_HALF_TICKS - I2CT_SCL_SAMPLE_TICKS);
            s2 := to_X01(sda_in);
            if cfg_corrupt then
                obs_viol <= '1';
            elsif s1 /= s2 then
                obs_viol <= '1';
            end if;
            scl_low;
            bitval := s1;
        end procedure;

        -- START
        procedure do_start is
        begin
            sda_rel;
            scl_release_wait;
            tk(I2CT_SCL_HALF_TICKS);
            sda_low;
            tk(I2CT_SCL_HALF_TICKS);
            scl_low;
        end procedure;

        -- Repeated START, with SCL still low from the last segment
        procedure do_rstart is
        begin
            sda_rel;
            tk(I2CT_SCL_HALF_TICKS);
            scl_release_wait;
            tk(I2CT_SCL_HALF_TICKS);
            sda_low;
            tk(I2CT_SCL_HALF_TICKS);
            scl_low;
        end procedure;

        -- STOP
        procedure do_stop is
        begin
            sda_low;
            tk(I2CT_SCL_HALF_TICKS);
            scl_release_wait;
            tk(I2CT_SCL_HALF_TICKS);
            sda_rel;
            tk(I2CT_SCL_HALF_TICKS);
        end procedure;

    begin
        -- Wait for the next segment
        wait until cfg_go'event and to_X01(cfg_go) = '1';

        -- Clear the results
        tickp        := cfg_tick_period;
        stretched_v  := '0';
        timeout_v    := '0';
        obs_stretched <= '0';
        obs_timeout   <= '0';
        obs_viol      <= '0';
        obs_addr_ack  <= '0';
        obs_wr_ack    <= (others => '0');
        obs_rdata     <= (others => (others => '0'));

        if cfg_op = I2CT_OP_WDOG then
            -- Watchdog test: address the device, then hold SCL low past its time limit
            do_start;
            addr_byte := cfg_addr & '0';
            for i in 7 downto 0 loop wr_bit(addr_byte(i)); end loop;
            rd_bit(got);
            obs_addr_ack <= not got;
            scl_low;
            tk(cfg_hold);
            do_stop;

        else
            -- Normal segment: START and address
            if cfg_sr then
                do_rstart;
            else
                do_start;
            end if;
            addr_byte := cfg_addr & cfg_rnw;
            for i in 7 downto 0 loop wr_bit(addr_byte(i)); end loop;
            rd_bit(got);
            obs_addr_ack <= not got;

            if cfg_rnw = '0' then
                -- Write bytes, high bit first, and note each acknowledge
                for k in 0 to cfg_nbytes - 1 loop
                    wb := cfg_wdata(k);
                    for i in 7 downto 0 loop wr_bit(wb(i)); end loop;
                    rd_bit(got);
                    obs_wr_ack(k) <= not got;
                end loop;
            else
                -- Read bytes, high bit first, and answer each one
                for k in 0 to cfg_nbytes - 1 loop
                    rb := (others => '0');
                    for i in 7 downto 0 loop
                        rd_bit(got);
                        rb(i) := got;
                    end loop;
                    obs_rdata(k) <= rb;
                    wr_bit(not cfg_rd_ack(k));
                end loop;
            end if;

            if cfg_stop then
                do_stop;
            else
                -- Without a STOP, hold SCL low for the repeated START
                sda_rel;
                scl_low;
            end if;
        end if;

        -- Report the segment
        obs_stretched <= stretched_v;
        obs_timeout   <= timeout_v;
        cnt := cnt + 1;
        obs_count <= cnt;
    end process ctrl;

end architecture behavioral;
