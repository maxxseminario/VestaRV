-- VestaRV: ST25R3916 reader model
-- Models the SPI registers, the FIFO and the transparent mode of the NFC front end
-- The RF protocol is not modelled here

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity st25r3916_model is
    generic (
        -- Half period of the slow clock, shorter than on the real part
        LF_HALF    : time    := 500 ns;

        -- FIFO depth
        FIFO_DEPTH : natural := 512
    );
    port (
        -- Shared pins: SPI in normal mode, RF signals in transparent mode
        -- Transparent mode: SCLK is receiver enable, MOSI is modulation, MISO is received data
        pin_bss_n   : in  std_logic := '1';
        pin_sclk    : in  std_logic := '0';
        pin_mosi    : in  std_logic := '0';
        pin_miso    : out std_logic := '0';
        pin_miso_oe : out std_logic := '0';
        pin_mcu_clk : out std_logic := '0';
        pin_irq     : out std_logic := '0';
        pin_ext_lm  : out std_logic := '0';

        -- Antenna side
        rf_field_in    : in  std_logic := '0';
        rf_env_in      : in  std_logic := '1';
        rf_clk_in      : in  std_logic := '0';
        rf_loadmod_out : out std_logic := '0';
        rf_loadmod_en  : out std_logic := '0';

        -- Transmit enable from the NFC block, which has no pin on the real part
        mcu_rf_tx_en   : in  std_logic := '0';

        -- Test configuration
        cfg_rx_invert      : in boolean := false;
        cfg_sclk_is_afe_en : in boolean := true;

        -- A rising edge sets the given interrupt bits
        cfg_irq_trigger    : in std_logic                    := '0';
        cfg_irq_bits       : in std_logic_vector(7 downto 0) := (others => '0');

        -- Observations
        transparent_mode      : out std_logic := '0';
        obs_frame_count       : out natural := 0;
        obs_cmd_count         : out natural := 0;
        obs_last_cmd          : out std_logic_vector(7 downto 0) := (others => '0');
        obs_last_mode         : out std_logic_vector(7 downto 0) := (others => '0');
        obs_last_addr         : out std_logic_vector(5 downto 0) := (others => '0');
        obs_space_b           : out std_logic := '0';
        obs_reg_writes        : out natural := 0;
        obs_reg_reads         : out natural := 0;
        obs_reject_count      : out natural := 0;
        obs_fifo_level        : out natural := 0;

        -- Edges ignored by the SPI and RF gating
        obs_spi_ignored_edges : out natural := 0;
        obs_rf_blocked_edges  : out natural := 0
    );
end entity st25r3916_model;

architecture behavioral of st25r3916_model is

    -- === Types and constants ===
    constant NREG : natural := 64;
    type reg_array  is array (0 to NREG - 1) of std_logic_vector(7 downto 0);
    type fifo_array is array (0 to FIFO_DEPTH - 1) of std_logic_vector(7 downto 0);

    -- Register addresses
    constant R_IO_CONF1  : natural := 16#00#;
    constant R_IO_CONF2  : natural := 16#01#;
    constant R_OP_CTRL   : natural := 16#02#;
    constant R_MODE      : natural := 16#03#;
    constant R_BIT_RATE  : natural := 16#04#;
    constant R_ISO14443A : natural := 16#05#;
    constant R_STREAM    : natural := 16#09#;
    constant R_AUX       : natural := 16#0A#;
    constant R_MASK_MAIN : natural := 16#16#;
    constant R_IRQ_MAIN  : natural := 16#1A#;
    constant R_IRQ_LAST  : natural := 16#1D#;
    constant R_IC_ID     : natural := 16#3F#;

    -- Direct commands
    constant CMD_SET_DEFAULT : std_logic_vector(7 downto 0) := x"C1";
    constant CMD_STOP        : std_logic_vector(7 downto 0) := x"C2";
    constant CMD_CLEAR_FIFO  : std_logic_vector(7 downto 0) := x"DB";
    constant CMD_TRANSPARENT : std_logic_vector(7 downto 0) := x"DC";
    constant CMD_SPACE_B     : std_logic_vector(7 downto 0) := x"FB";

    -- First bytes of FIFO accesses
    constant MB_FIFO_LOAD : std_logic_vector(7 downto 0) := x"80";
    constant MB_FIFO_READ : std_logic_vector(7 downto 0) := x"9F";

    -- SPI frame parser states
    constant ST_MODE   : natural := 0;
    constant ST_WDATA  : natural := 1;
    constant ST_RDATA  : natural := 2;
    constant ST_FIFO_W : natural := 3;
    constant ST_FIFO_R : natural := 4;
    constant ST_IGN    : natural := 5;

    -- Idle level of the received data
    constant RX_IDLE : std_logic := '1';

    -- === Signal declarations ===
    -- Published registers and mode flag
    signal s_regs_a : reg_array := (others => (others => '0'));
    signal s_tp     : std_logic := '0';

    -- MISO sources
    signal miso_spi    : std_logic := '0';
    signal miso_spi_oe : std_logic := '0';
    signal miso_tp     : std_logic := RX_IDLE;

    -- Register bits used by the pin paths
    signal s_en     : std_logic := '0';
    signal s_rx_en  : std_logic := '0';
    signal s_fd     : std_logic_vector(1 downto 0) := "00";
    signal s_outcl  : std_logic_vector(1 downto 0) := "00";
    signal s_lfoff  : std_logic := '0';

    -- Signals of the pin paths
    signal rx_gate  : std_logic := '0';
    signal env_dig  : std_logic := RX_IDLE;
    signal irq_spi  : std_logic := '0';
    signal lf_clk   : std_logic := '0';

    -- === Helper functions ===
    -- Boolean to logic level
    function to_sl(b : boolean) return std_logic is
    begin
        if b then
            return '1';
        else
            return '0';
        end if;
    end function;

    -- Reset values of register space A
    function defaults_a return reg_array is
        variable r : reg_array := (others => (others => '0'));
    begin
        r(R_MODE)  := x"08";
        r(R_IC_ID) := x"2A";
        return r;
    end function;

    -- Reset values of register space B
    function defaults_b return reg_array is
        variable r : reg_array := (others => (others => '0'));
    begin
        return r;
    end function;

    -- Read-only addresses of space A
    function is_ro_a(a : natural) return boolean is
    begin
        if a >= 16#1A# and a <= 16#21# then return true; end if;
        if a = 16#24# or a = 16#25# then return true; end if;
        if a = 16#2D# or a = 16#2E# then return true; end if;
        if a = 16#30# or a = 16#31# then return true; end if;
        if a = 16#35# or a = 16#36# then return true; end if;
        if a = 16#39# or a = 16#3A# then return true; end if;
        if a = 16#3D# or a = 16#3E# then return true; end if;
        if a = R_IC_ID then return true; end if;
        return false;
    end function;

    -- Addresses that exist in space B
    function exists_b(a : natural) return boolean is
    begin
        case a is
            when 16#05# | 16#06# | 16#0B# | 16#0C# | 16#0D# | 16#0F# | 16#15# |
                 16#28# | 16#29# | 16#2A# | 16#2B# | 16#2C# |
                 16#30# | 16#31# | 16#32# | 16#33# => return true;
            when others => return false;
        end case;
    end function;

    -- Read-only addresses of space B
    function is_ro_b(a : natural) return boolean is
    begin
        if a = 16#2B# or a = 16#2C# then return true; end if;
        return false;
    end function;

begin

    -- === SPI slave and registers ===
    -- SPI slave, registers and transparent mode
    -- Samples MOSI on the falling clock edge and updates MISO on the rising edge
    spi_proc : process (
        pin_bss_n,
        pin_sclk,
        cfg_irq_trigger)

        -- Registers and FIFO
        variable rega    : reg_array  := defaults_a;
        variable regb    : reg_array  := defaults_b;
        variable fifo    : fifo_array := (others => (others => '0'));
        variable fifo_wp : natural := 0;
        variable fifo_rp : natural := 0;
        variable fifo_lv : natural := 0;

        -- Transparent mode, now or pending, and the space B prefix
        variable tp      : std_logic := '0';
        variable pend_tp : boolean   := false;
        variable spb     : boolean   := false;

        -- Parser state and shift registers
        variable st      : natural := ST_MODE;
        variable bitpos  : natural := 0;
        variable shift   : std_logic_vector(7 downto 0) := (others => '0');
        variable rdbyte  : std_logic_vector(7 downto 0) := (others => '0');
        variable cur     : natural := 0;

        -- Observation counters
        variable frames  : natural := 0;
        variable cmds    : natural := 0;
        variable wrs     : natural := 0;
        variable rds     : natural := 0;
        variable rejs    : natural := 0;
        variable ign     : natural := 0;

        -- Empty the FIFO
        procedure fifo_clear is
        begin
            fifo_wp := 0;
            fifo_rp := 0;
            fifo_lv := 0;
        end procedure;

        -- Store one byte in the FIFO
        procedure fifo_push(d : std_logic_vector(7 downto 0)) is
        begin
            if fifo_wp < FIFO_DEPTH then
                fifo(fifo_wp) := d;
                fifo_wp := fifo_wp + 1;
                fifo_lv := fifo_wp - fifo_rp;
            else
                rejs := rejs + 1;
            end if;
        end procedure;

        -- Take one byte from the FIFO, 0 when empty
        procedure fifo_pop(d : out std_logic_vector(7 downto 0)) is
        begin
            if fifo_rp < fifo_wp then
                d := fifo(fifo_rp);
                fifo_rp := fifo_rp + 1;
                fifo_lv := fifo_wp - fifo_rp;
            else
                d := x"00";
            end if;
        end procedure;

        -- Clear the interrupt status
        procedure irq_clear is
        begin
            for a in R_IRQ_MAIN to R_IRQ_LAST loop
                rega(a) := x"00";
            end loop;
        end procedure;

        -- Write one register, or count the write as refused
        procedure do_write(
            a : natural;
            d : std_logic_vector(7 downto 0)) is
        begin
            if spb then
                if exists_b(a) and not is_ro_b(a) then
                    regb(a) := d;
                    wrs := wrs + 1;
                else
                    rejs := rejs + 1;
                end if;
            else
                if is_ro_a(a) then
                    rejs := rejs + 1;
                else
                    rega(a) := d;
                    wrs := wrs + 1;
                end if;
            end if;
        end procedure;

        -- Read one register, clearing it if it is an interrupt status
        procedure reg_fetch(
            a : natural;
            d : out std_logic_vector(7 downto 0)) is
        begin
            if spb then
                if exists_b(a) then
                    d := regb(a);
                else
                    d := x"00";
                end if;
            else
                d := rega(a);
                if a >= R_IRQ_MAIN and a <= R_IRQ_LAST then
                    rega(a) := x"00";
                end if;
            end if;
            rds := rds + 1;
        end procedure;

        -- Run one direct command, counting unknown ones too
        procedure do_cmd(c : std_logic_vector(7 downto 0)) is
        begin
            cmds := cmds + 1;
            obs_last_cmd <= c;
            if c = CMD_SET_DEFAULT then
                rega := defaults_a;
                regb := defaults_b;
                fifo_clear;
            elsif c = CMD_STOP then
                fifo_clear;
                irq_clear;
            elsif c = CMD_CLEAR_FIFO then
                fifo_clear;
                irq_clear;
            elsif c = CMD_SPACE_B then
                spb := true;
            elsif c = CMD_TRANSPARENT then
                -- Needs the oscillator, and takes effect only at the end of this frame
                if rega(R_OP_CTRL)(7) = '1' then
                    pend_tp := true;
                else
                    rejs := rejs + 1;
                end if;
                st := ST_IGN;
            else
                null;
            end if;
        end procedure;

        -- Handle one received byte
        procedure consume_byte(b : std_logic_vector(7 downto 0)) is
            variable dummy : std_logic_vector(7 downto 0);
        begin
            if st = ST_MODE then
                obs_last_mode <= b;

                -- Register write
                if b(7 downto 6) = "00" then
                    cur := to_integer(unsigned(b(5 downto 0)));
                    obs_last_addr <= b(5 downto 0);
                    st := ST_WDATA;

                -- Register read
                elsif b(7 downto 6) = "01" then
                    cur := to_integer(unsigned(b(5 downto 0)));
                    obs_last_addr <= b(5 downto 0);
                    st := ST_RDATA;

                -- FIFO accesses need the oscillator
                elsif b = MB_FIFO_LOAD then
                    if rega(R_OP_CTRL)(7) = '1' then
                        st := ST_FIFO_W;
                    else
                        st := ST_IGN;
                        rejs := rejs + 1;
                    end if;
                elsif b = MB_FIFO_READ then
                    if rega(R_OP_CTRL)(7) = '1' then
                        st := ST_FIFO_R;
                    else
                        st := ST_IGN;
                        rejs := rejs + 1;
                    end if;

                -- Protected memory is not modelled
                elsif b(7 downto 6) = "10" then
                    st := ST_IGN;

                -- Direct commands can follow each other in one frame
                else
                    do_cmd(b);
                    if st /= ST_IGN then
                        st := ST_MODE;
                    end if;
                end if;
            elsif st = ST_WDATA then
                do_write(cur, b);
                cur := (cur + 1) mod NREG;
            elsif st = ST_FIFO_W then
                fifo_push(b);
            else
                null;
            end if;
        end procedure;

    begin
        -- Interrupt injected by the bench
        if cfg_irq_trigger'event and to_X01(cfg_irq_trigger) = '1' then
            rega(R_IRQ_MAIN) := rega(R_IRQ_MAIN) or cfg_irq_bits;
        end if;

        if pin_bss_n'event and to_X01(pin_bss_n) = '0' then
            -- Start of a frame, which also ends transparent mode
            tp      := '0';
            pend_tp := false;
            spb     := false;
            st      := ST_MODE;
            bitpos  := 0;
            shift   := (others => '0');
            miso_spi_oe <= '0';

        elsif pin_bss_n'event and to_X01(pin_bss_n) = '1' then
            -- End of a frame: a pending transparent mode starts here
            frames := frames + 1;
            if pend_tp then
                tp := '1';
                pend_tp := false;
            end if;
            spb    := false;
            st     := ST_MODE;
            bitpos := 0;
            miso_spi_oe <= '0';

        elsif pin_sclk'event and tp = '1' then
            -- In transparent mode SCLK is the receiver enable, not a clock
            ign := ign + 1;

        elsif pin_sclk'event and to_X01(pin_bss_n) = '0' and to_X01(pin_sclk) = '1' then
            -- Rising clock edge: update MISO
            if bitpos = 0 then
                if st = ST_RDATA then
                    reg_fetch(cur, rdbyte);
                    cur := (cur + 1) mod NREG;
                elsif st = ST_FIFO_R then
                    fifo_pop(rdbyte);
                else
                    rdbyte := (others => '0');
                end if;
            end if;
            if st = ST_RDATA or st = ST_FIFO_R then
                miso_spi    <= rdbyte(7 - bitpos);
                miso_spi_oe <= '1';
            else
                miso_spi_oe <= '0';
            end if;

        elsif pin_sclk'event and to_X01(pin_bss_n) = '0' and to_X01(pin_sclk) = '0' then
            -- Falling clock edge: sample MOSI
            shift := shift(6 downto 0) & to_X01(pin_mosi);
            if bitpos = 7 then
                consume_byte(shift);
                bitpos := 0;
            else
                bitpos := bitpos + 1;
            end if;
        end if;

        -- Publish the state
        s_regs_a              <= rega;
        s_tp                  <= tp;
        transparent_mode      <= tp;
        obs_frame_count       <= frames;
        obs_cmd_count         <= cmds;
        obs_space_b           <= to_sl(spb);
        obs_reg_writes        <= wrs;
        obs_reg_reads         <= rds;
        obs_reject_count      <= rejs;
        obs_fifo_level        <= fifo_lv;
        obs_spi_ignored_edges <= ign;
    end process spi_proc;

    -- === Pin paths ===
    -- Register bits used by the pin paths
    s_en    <= s_regs_a(R_OP_CTRL)(7);
    s_rx_en <= s_regs_a(R_OP_CTRL)(6);
    s_fd    <= s_regs_a(R_OP_CTRL)(1 downto 0);
    s_outcl <= s_regs_a(R_IO_CONF1)(2 downto 1);
    s_lfoff <= s_regs_a(R_IO_CONF1)(0);

    -- Receive path, open only in transparent mode with the receiver enabled
    env_dig <= (not to_X01(rf_env_in)) when cfg_rx_invert else to_X01(rf_env_in);

    rx_gate <= '1' when (s_tp = '1' and s_rx_en = '1' and
                         ((not cfg_sclk_is_afe_en) or to_X01(pin_sclk) = '1'))
                    else '0';

    miso_tp <= env_dig when rx_gate = '1' else RX_IDLE;

    -- MISO carries SPI data or received data
    pin_miso    <= miso_tp when s_tp = '1' else miso_spi;
    pin_miso_oe <= '1'     when s_tp = '1' else miso_spi_oe;

    -- Transmit path, open only in transparent mode
    rf_loadmod_out <= to_X01(pin_mosi)     when (s_tp = '1' and s_en = '1') else '0';
    rf_loadmod_en  <= to_X01(mcu_rf_tx_en) when (s_tp = '1' and s_en = '1') else '0';

    -- Field detector output
    pin_ext_lm <= to_X01(rf_field_in) when s_fd /= "00" else '0';

    -- Slow clock for the clock output pin
    lfgen : process
    begin
        lf_clk <= '0';
        wait for LF_HALF;
        lf_clk <= '1';
        wait for LF_HALF;
    end process lfgen;

    -- Clock output: low, carrier clock or slow clock
    pin_mcu_clk <= '0'               when s_outcl = "11" else
                   to_X01(rf_clk_in) when s_en    = '1'  else
                   lf_clk            when s_lfoff = '0'  else
                   '0';

    -- Interrupt pin, or a second received data output in transparent mode
    irq_spi <= '1' when (s_regs_a(R_IRQ_MAIN) and (not s_regs_a(R_MASK_MAIN))) /= x"00"
                   else '0';

    pin_irq <= miso_tp when s_tp = '1' else irq_spi;

    -- Counts envelope edges that were not passed on
    blocked_proc : process (rf_env_in)
        variable n : natural := 0;
    begin
        if rf_env_in'event then
            if s_tp = '0' or rx_gate = '0' then
                n := n + 1;
                obs_rf_blocked_edges <= n;
            end if;
        end if;
    end process blocked_proc;

end architecture behavioral;
