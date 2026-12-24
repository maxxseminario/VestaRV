-- VestaRV: model of the PTX30W wireless-power chip on I2C
-- The power path is a simple tick model in whole mV, uA and mW, not an electrical one
-- Several ports are bench stimulus, not device pins

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- === Shared package ===
package ptx30w_pkg is

    type ptx_byte_array is array (natural range <>) of std_logic_vector(7 downto 0);

    -- Buffer sizes in bytes
    constant PTX_TDC_BUF_SIZE : natural := 64;
    constant PTX_NSC_DATA_MAX : natural := 63;
    constant PTX_MSG_MAX      : natural := 264;
    -- Longest host frame and the length of the status block
    constant PTX_FRAME_MAX    : natural := 300;
    constant PTX_RSS_LEN      : natural := 21;

    subtype ptx_msg_t   is ptx_byte_array(0 to PTX_MSG_MAX - 1);
    subtype ptx_buf64_t is ptx_byte_array(0 to PTX_TDC_BUF_SIZE - 1);

    -- Host opcodes: reset, read status, write message, read message, read length
    constant PTX_OP_RST  : natural := 16#1#;
    constant PTX_OP_RSS  : natural := 16#2#;
    constant PTX_OP_WMSG : natural := 16#7#;
    constant PTX_OP_RMSG : natural := 16#8#;
    constant PTX_OP_RML  : natural := 16#9#;

    -- Error codes of a command, read back as the first byte of the next status
    constant PTX_NAK_NONE  : std_logic_vector(7 downto 0) := x"00";
    constant PTX_NAK_CMD   : std_logic_vector(7 downto 0) := x"01";
    constant PTX_NAK_LEN   : std_logic_vector(7 downto 0) := x"02";
    constant PTX_NAK_CRC   : std_logic_vector(7 downto 0) := x"03";
    constant PTX_NAK_PARAM : std_logic_vector(7 downto 0) := x"04";
    constant PTX_NAK_FULL  : std_logic_vector(7 downto 0) := x"05";

    -- NSC opcodes; 0x80 plus a length is a data message, and 0x80 alone its acknowledge
    constant PTX_NSC_CONFIG    : std_logic_vector(7 downto 0) := x"01";
    constant PTX_NSC_SET_PARAM : std_logic_vector(7 downto 0) := x"02";
    constant PTX_NSC_GET_PARAM : std_logic_vector(7 downto 0) := x"03";

    -- NSC error codes
    constant PTX_EC_NONE  : std_logic_vector(7 downto 0) := x"00";
    constant PTX_EC_CMD   : std_logic_vector(7 downto 0) := x"01";
    constant PTX_EC_PARAM : std_logic_vector(7 downto 0) := x"02";
    constant PTX_EC_NVM   : std_logic_vector(7 downto 0) := x"03";

    -- BC_STATUS (charger phase) values
    constant PTX_BC_DISABLED : natural := 0;
    constant PTX_BC_TCM      : natural := 1;
    constant PTX_BC_CCM      : natural := 2;
    constant PTX_BC_CVM      : natural := 3;
    constant PTX_BC_DONE     : natural := 4;

    -- NTC_STATUS values
    constant PTX_NTC_NORMAL : natural := 16#00#;
    constant PTX_NTC_COLD   : natural := 16#02#;
    constant PTX_NTC_ECOLD  : natural := 16#03#;
    constant PTX_NTC_HOT    : natural := 16#04#;
    constant PTX_NTC_EHOT   : natural := 16#0C#;

    -- Error status: one value at a time, not a set of bits
    constant PTX_ERR_NONE    : natural := 16#00#;
    constant PTX_ERR_ICTEMP  : natural := 16#01#;
    constant PTX_ERR_NOBAT   : natural := 16#04#;
    constant PTX_ERR_BATTEMP : natural := 16#08#;

    -- NSC WR parameter IDs
    constant PTX_ID_ICHG      : natural := 16#01#;
    constant PTX_ID_VTERM     : natural := 16#02#;
    constant PTX_ID_VTRK      : natural := 16#03#;
    constant PTX_ID_VRCHG     : natural := 16#04#;
    constant PTX_ID_BC_EN     : natural := 16#05#;
    constant PTX_ID_HOST_WPT  : natural := 16#06#;
    constant PTX_ID_NDEF      : natural := 16#07#;
    constant PTX_ID_SHIP      : natural := 16#08#;
    constant PTX_ID_WPT_REQ   : natural := 16#09#;
    constant PTX_ID_DETUNE    : natural := 16#0A#;
    constant PTX_ID_NFC_EN    : natural := 16#0B#;
    constant PTX_ID_LIM_TH    : natural := 16#0C#;

    -- Frame checksum: ISO 14443-3 CRC_B
    function ptx_crc_b(d : ptx_byte_array) return std_logic_vector;

    -- Charger settings as voltages, currents and percent
    function ptx_vterm_mv(code : natural) return natural;
    function ptx_vtrk_mv (code : natural) return natural;
    function ptx_vrchg_mv(code : natural) return natural;
    function ptx_limth_mv(code : natural) return natural;
    function ptx_ichg_ua (code : natural) return natural;
    function ptx_iterm_ua(code : natural) return natural;
    function ptx_ichg_pct(code : natural) return natural;

end package ptx30w_pkg;


package body ptx30w_pkg is

    -- CRC of a frame
    function ptx_crc_b(d : ptx_byte_array) return std_logic_vector is
        variable crc : std_logic_vector(15 downto 0) := x"FFFF";
    begin
        for i in d'range loop
            crc := crc xor (x"00" & d(i));
            for b in 0 to 7 loop
                if crc(0) = '1' then
                    crc := ('0' & crc(15 downto 1)) xor x"8408";
                else
                    crc := '0' & crc(15 downto 1);
                end if;
            end loop;
        end loop;
        return not crc;
    end function;

    -- Termination voltages in mV
    type mv_tbl32 is array (0 to 31) of natural;
    constant VTERM_TBL : mv_tbl32 :=
        (3590, 3620, 3650, 3670, 3700, 3730, 3750, 3810,
         3830, 3860, 3910, 3940, 3970, 4020, 4080, 4130,
         4160, 4180, 4240, 4260, 4290, 4320, 4340, 4400,
         4420, 4450, 4510, 4530, 4560, 4590, 4610, 4650);

    type mv_tbl8 is array (0 to 7) of natural;
    -- Trickle voltages in mV, not in rising order
    constant VTRK_TBL : mv_tbl8 := (3000, 2500, 2600, 2700, 2800, 2900, 3100, 3200);

    type mv_tbl16 is array (0 to 15) of natural;
    -- Recharge voltages in mV
    constant VRCHG_TBL : mv_tbl16 :=
        (2910, 3020, 3130, 3230, 3340, 3440, 3550, 3660,
         3730, 3770, 3820, 3870, 4040, 4200, 4300, 4420);
    -- Limiter voltages in mV; the unused codes read as the default
    constant LIMTH_TBL : mv_tbl16 :=
        (5200, 5200, 5200, 3400, 3600, 3800, 4000, 4200,
         4400, 4600, 4800, 5000, 5200, 5200, 5200, 5200);

    -- Termination voltage; a code out of range reads as a defined entry, here and below
    function ptx_vterm_mv(code : natural) return natural is
    begin
        if code > 31 then return VTERM_TBL(31); end if;
        return VTERM_TBL(code);
    end function;

    -- Trickle threshold in millivolts
    function ptx_vtrk_mv(code : natural) return natural is
    begin
        if code > 7 then return VTRK_TBL(0); end if;
        return VTRK_TBL(code);
    end function;

    -- Recharge threshold in millivolts
    function ptx_vrchg_mv(code : natural) return natural is
    begin
        if code > 15 then return VRCHG_TBL(11); end if;
        return VRCHG_TBL(code);
    end function;

    -- Limiter threshold in millivolts
    function ptx_limth_mv(code : natural) return natural is
    begin
        if code > 15 then return LIMTH_TBL(12); end if;
        return LIMTH_TBL(code);
    end function;

    -- Charge current in uA
    function ptx_ichg_ua(code : natural) return natural is
        variable c : natural := code;
    begin
        if c < 2 then c := 2; end if;
        if c > 127 then c := 127; end if;
        return 1960 * c + 1920;
    end function;

    -- Termination current in uA
    function ptx_iterm_ua(code : natural) return natural is
        variable c : natural := code;
    begin
        if c < 4 then c := 4; end if;
        if c > 59 then c := 59; end if;
        return 1390 * c - 340;
    end function;

    -- Current percentage when cold or hot; an unknown code reads as 0
    function ptx_ichg_pct(code : natural) return natural is
    begin
        case code is
            when 0      => return 100;
            when 1      => return 75;
            when 2      => return 50;
            when 3      => return 25;
            when others => return 0;
        end case;
    end function;

end package body ptx30w_pkg;


-- === Model ===

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.ptx30w_pkg.all;

entity ptx30w_model is
    generic (
        -- Bus address, interrupt level and identity
        G_I2C_ADDR        : std_logic_vector(6 downto 0) := "1001011";
        G_IRQ_ACTIVE_HIGH : boolean := true;
        -- Byte order of the CRC in a frame
        G_CRC_MSB_FIRST   : boolean := false;
        G_HW_VERSION      : std_logic_vector(7 downto 0)  := x"30";
        G_FW_VERSION      : std_logic_vector(15 downto 0) := x"148B";
        -- First byte of the die information
        G_DIE_INFO_SEED   : std_logic_vector(7 downto 0)  := x"D0";
        G_OEM_VALID       : boolean := true;

        -- Standby and wake-up
        G_STANDBY_EN      : boolean := true;
        G_WAKE_HOLD       : time    := 100 ms;

        -- Power model step and battery
        G_PWR_TICK        : time    := 100 us;
        -- Make this small in a bench that needs a full charge
        G_BAT_CAP_MAH     : real    := 40.0;
        G_VBAT_INIT_MV    : natural := 2800;
        -- Battery voltage when empty and full
        G_VBAT_EMPTY_MV   : natural := 2400;
        G_VBAT_FULL_MV    : natural := 4400;
        -- Current left after each step at constant voltage
        G_CV_DECAY        : real    := 0.97;

        -- Supply rails
        G_VDDC_BOD_SET_MV : natural := 2500;
        G_VDDC_BOD_RST_MV : natural := 2800;
        G_LDO_DROPOUT_MV  : natural := 200;
        G_VDMCU_ILIM_MA   : natural := 50;

        -- Reset values of settings
        G_VDMCU_MODE      : std_logic_vector(1 downto 0) := "10";
        G_GPO0_CONFIG     : natural := 6;
        G_GPO1_CONFIG     : natural := 0;
        -- Press time of the shipping-mode button
        G_SM_HOLD         : time    := 5 sec
    );
    port (
        -- I2C pins: xx_oe high pulls the line low, and the bench adds the pull-ups
        scl     : in  std_logic;
        sda_in  : in  std_logic;
        sda_out : out std_logic := '0';
        sda_oe  : out std_logic := '0';
        scl_out : out std_logic := '0';
        scl_oe  : out std_logic := '0';

        -- Interrupt, open-drain outputs and the shipping-mode button
        irq     : out std_logic;
        gpo0_oe : out std_logic := '0';
        gpo1_oe : out std_logic := '0';
        sm_n    : in  std_logic := '1';

        -- Surroundings set by the bench, not device pins
        rf_field_present : in boolean := false;
        -- Power from the field, and loads on the rails
        rf_available_mw  : in natural := 0;
        vddc_load_ma     : in natural := 0;
        vdmcu_load_ma    : in natural := 0;
        -- Used only when the MCU supply is an input
        vdmcu_ext_mv     : in natural := 0;
        ntc_mv           : in natural := 1400;
        -- Junction temperature, battery and the output level chosen by the poller
        tj_degc          : in natural := 25;
        bat_connected    : in boolean := true;
        gpo_poller_ctl   : in std_logic := '0';

        -- Power and charger state; vdmcu_good is a model flag for a bench power-on reset
        vdmcu_good   : out std_logic := '0';
        vdmcu_mv     : out natural := 0;
        vddc_mv      : out natural := 0;
        vbat_mv      : out natural := 0;
        -- Charge current into the battery
        ibat_ua      : out natural := 0;
        charge_state : out natural := PTX_BC_DISABLED;
        ntc_state    : out natural := PTX_NTC_NORMAL;
        error_state  : out natural := PTX_ERR_NONE;
        -- Supply below the brownout level
        bod_reset    : out std_logic := '0';
        shipping     : out std_logic := '0';

        -- Poller side of the data channel; both go inputs act on a rising edge
        tdc_pol_go    : in  std_logic := '0';
        tdc_pol_len   : in  natural   := 0;
        tdc_pol_data  : in  ptx_msg_t := (others => (others => '0'));
        tdc_lis_rd_go : in  std_logic := '0';
        obs_lis_valid : out std_logic := '0';
        obs_lis_len   : out natural   := 0;
        obs_lis_data  : out ptx_buf64_t := (others => (others => '0'));
        -- Messages to the poller that were read
        obs_lis_msgs  : out natural   := 0;

        -- Counts for the checks of the bench
        obs_frames     : out natural := 0;
        obs_last_nak   : out std_logic_vector(7 downto 0) := PTX_NAK_NONE;
        -- Address refusals, and messages read by the host
        obs_addr_nack  : out natural := 0;
        obs_msg_out    : out natural := 0
    );
end entity ptx30w_model;


architecture behavioral of ptx30w_model is

    -- === Signal declarations ===
    -- Settings, written by the host interface and read by the power model
    signal s_bc_enable   : std_logic := '1';
    signal s_ichg_code   : natural := 16#02#;
    signal s_iterm_code  : natural := 16#0E#;
    signal s_vterm_code  : natural := 16#11#;
    signal s_vtrk_code   : natural := 0;
    signal s_vrchg_code  : natural := 16#0B#;
    signal s_pct_cold    : natural := 0;
    signal s_pct_hot     : natural := 0;
    signal s_voff_cold   : natural := 0;
    signal s_voff_hot    : natural := 0;
    signal s_vdmcu_mode  : std_logic_vector(1 downto 0) := G_VDMCU_MODE;
    signal s_limth_code  : natural := 12;
    signal s_vdbat_off_h : natural := 16#40#;
    signal s_vddc_th_low : natural := 16#60#;
    signal s_ship_req    : std_logic := '0';
    signal s_batoff_en   : std_logic := '0';
    signal s_gpo0_cfg    : natural := G_GPO0_CONFIG;
    signal s_gpo1_cfg    : natural := G_GPO1_CONFIG;
    -- Toggle on a read of the error status and on a host reset
    signal s_err_ack     : std_logic := '0';
    signal s_rst_tog     : std_logic := '0';

    -- State of the power model, read by the host interface
    signal s_bc_status : natural := PTX_BC_DISABLED;
    signal s_ntc_stat  : natural := PTX_NTC_NORMAL;
    signal s_err_stat  : natural := PTX_ERR_NONE;
    signal s_vbat_mv   : natural := G_VBAT_INIT_MV;
    signal s_vddc_mv   : natural := 0;
    signal s_bod       : std_logic := '0';
    signal s_ship      : std_logic := '0';
    signal s_wlcp      : natural := 0;

    -- Copy of the interrupt level
    signal s_irq : std_logic := '0';

    -- === Helper functions ===
    -- Condition as a bit
    function to_sl(c : boolean) return std_logic is
    begin
        if c then
            return '1';
        else
            return '0';
        end if;
    end function;

    -- Number as one byte
    function u8(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n mod 256, 8));
    end function;

    -- Voltage as an ADC code, 0 when too low to measure
    function adc_code(mv : natural) return natural is
        variable c : natural;
    begin
        if mv < 2400 then return 0; end if;
        c := ((mv - 2400) * 10) / 125;
        if c > 255 then return 255; end if;
        return c;
    end function;

begin

    -- === Pin drive ===
    -- I2C outputs only pull low, and the clock is never stretched
    sda_out <= '0';
    scl_out <= '0';
    scl_oe  <= '0';

    irq <= s_irq when G_IRQ_ACTIVE_HIGH else not s_irq;

    shipping  <= s_ship;
    bod_reset <= s_bod;

    -- General outputs: pulled low when the selected condition is true
    gpo_proc : process (
        s_gpo0_cfg,
        s_gpo1_cfg,
        s_err_stat,
        s_bc_status,
        s_wlcp,
        s_ship,
        gpo_poller_ctl,
        rf_field_present)

        -- Level of a pin for its selected function
        function gpo_level(
            cfg    : natural;
            err    : natural;
            bc     : natural;
            wlcp   : natural;
            ship   : std_logic;
            poller : std_logic;
            field  : boolean) return std_logic is
        begin
            case cfg is
                when 1      => return to_sl(err /= PTX_ERR_NONE);
                when 2      => return to_sl(bc = PTX_BC_TCM or bc = PTX_BC_CCM
                                            or bc = PTX_BC_CVM);
                when 3      => return to_sl(field);
                when 4      => return to_sl(wlcp /= 0);
                when 5      => return poller;
                when 6      => return not ship;
                when others => return '0';
            end case;
        end function;
    begin
        gpo0_oe <= gpo_level(
            s_gpo0_cfg,
            s_err_stat,
            s_bc_status,
            s_wlcp,
            s_ship,
            gpo_poller_ctl,
            rf_field_present);
        -- The second output has no startup function
        if s_gpo1_cfg = 6 then
            gpo1_oe <= '0';
        else
            gpo1_oe <= gpo_level(
                s_gpo1_cfg,
                s_err_stat,
                s_bc_status,
                s_wlcp,
                s_ship,
                gpo_poller_ctl,
                rf_field_present);
        end if;
    end process gpo_proc;


    -- === Power and charger model ===
    -- One step of the battery, rails and charger at each tick
    pwr : process
        -- Tick in hours
        constant TICK_H : real := real(G_PWR_TICK / 1 ns) / 3.6e12;

        variable soc      : real := 0.0;
        variable vbat     : natural := G_VBAT_INIT_MV;
        variable vddc     : natural := 0;
        variable vddc_tgt : natural := 0;
        variable vdmcu_t  : natural := 0;
        variable vdmcu    : natural := 0;
        variable good     : std_logic := '0';
        variable bod      : std_logic := '0';
        variable ship     : std_logic := '0';
        variable overtemp : boolean := false;

        variable bc       : natural := PTX_BC_DISABLED;
        variable i_cv_ua  : real := 0.0;
        -- Currents in uA: into and out of the battery, from the field, and to the host
        variable i_chg    : natural := 0;
        variable i_out    : natural := 0;
        variable i_avail  : natural := 0;
        variable i_load   : natural := 0;
        variable i_budget : natural := 0;
        variable i_target : natural := 0;

        variable ichg_ua  : natural;
        variable iterm_ua : natural;
        variable vterm    : natural;
        variable vtrk     : natural;
        variable vrchg    : natural;
        variable limth    : natural;
        variable pct      : natural;

        variable ecold : boolean := false;
        variable cold  : boolean := false;
        variable hot   : boolean := false;
        variable ehot  : boolean := false;
        variable ntc   : natural := PTX_NTC_NORMAL;
        variable err   : natural := PTX_ERR_NONE;

        variable sm_ticks   : natural := 0;
        variable sm_armed   : boolean := true;
        variable err_ack_l  : std_logic := '0';
        variable rst_tog_l  : std_logic := '0';
        variable wlcp       : natural := 0;
        variable started    : boolean := false;

        constant SM_TICKS_REQ : natural := (G_SM_HOLD / G_PWR_TICK);

        -- Battery voltage from its charge
        function v_of_soc(s : real) return natural is
            variable v : real;
        begin
            v := real(G_VBAT_EMPTY_MV)
                 + s * real(G_VBAT_FULL_MV - G_VBAT_EMPTY_MV);
            if v < 0.0 then return 0; end if;
            return natural(v);
        end function;

        -- Battery charge from its voltage
        function soc_of_v(mv : natural) return real is
        begin
            return (real(mv) - real(G_VBAT_EMPTY_MV))
                   / real(G_VBAT_FULL_MV - G_VBAT_EMPTY_MV);
        end function;
    begin
        -- Starting charge
        soc  := soc_of_v(G_VBAT_INIT_MV);
        if soc < 0.0 then soc := 0.0; end if;
        if soc > 1.0 then soc := 1.0; end if;

        loop
            wait for G_PWR_TICK;

            -- Host reset
            if s_rst_tog /= rst_tog_l then
                rst_tog_l := s_rst_tog;
                bc        := PTX_BC_DISABLED;
                i_cv_ua   := 0.0;
                err       := PTX_ERR_NONE;
                started   := false;
            end if;

            -- Battery temperature with hysteresis; the sense voltage falls as it gets hotter
            if ntc_mv >= 1785 then
                ecold := true;
            elsif ntc_mv <  1717 then
                ecold := false;
            end if;
            if ntc_mv >= 1175 then
                cold  := true;
            elsif ntc_mv <  1115 then
                cold  := false;
            end if;
            if ntc_mv <=  377 then
                hot   := true;
            elsif ntc_mv >   437 then
                hot   := false;
            end if;
            if ntc_mv <=  247 then
                ehot  := true;
            elsif ntc_mv >   305 then
                ehot  := false;
            end if;

            if    ehot  then ntc := PTX_NTC_EHOT;
            elsif hot   then ntc := PTX_NTC_HOT;
            elsif ecold then ntc := PTX_NTC_ECOLD;
            elsif cold  then ntc := PTX_NTC_COLD;
            else             ntc := PTX_NTC_NORMAL;
            end if;

            -- Too hot: no power from the field
            if tj_degc >= 120 then overtemp := true;
            elsif tj_degc < 100 then overtemp := false; end if;

            -- Shipping mode: entered by the host or a long press, left by the field or a long press
            if to_X01(sm_n) = '0' then
                if sm_ticks < SM_TICKS_REQ then sm_ticks := sm_ticks + 1; end if;
                if sm_ticks >= SM_TICKS_REQ and sm_armed then
                    ship     := not ship;
                    sm_armed := false;
                end if;
            else
                sm_ticks := 0;
                sm_armed := true;
            end if;
            if s_ship_req = '1' then ship := '1'; end if;
            if rf_field_present and not overtemp then ship := '0'; end if;

            -- Charger settings
            ichg_ua  := ptx_ichg_ua(s_ichg_code);
            iterm_ua := ptx_iterm_ua(s_iterm_code);
            limth    := ptx_limth_mv(s_limth_code);
            vtrk     := ptx_vtrk_mv(s_vtrk_code);
            vrchg    := ptx_vrchg_mv(s_vrchg_code);
            if cold and not ecold then
                if s_voff_cold >= s_vterm_code then vterm := ptx_vterm_mv(0);
                else vterm := ptx_vterm_mv(s_vterm_code - s_voff_cold); end if;
                pct := ptx_ichg_pct(s_pct_cold);
            elsif hot and not ehot then
                if s_voff_hot >= s_vterm_code then vterm := ptx_vterm_mv(0);
                else vterm := ptx_vterm_mv(s_vterm_code - s_voff_hot); end if;
                pct := ptx_ichg_pct(s_pct_hot);
            else
                vterm := ptx_vterm_mv(s_vterm_code);
                pct   := 100;
            end if;

            -- Error status by priority, cleared when read
            if s_err_ack /= err_ack_l then
                err_ack_l := s_err_ack;
                err := PTX_ERR_NONE;
            end if;
            if ecold or ehot or (pct = 0 and (cold or hot)) then
                err := PTX_ERR_BATTEMP;
            elsif (not bat_connected) and s_batoff_en = '0' then
                err := PTX_ERR_NOBAT;
            elsif overtemp then
                err := PTX_ERR_ICTEMP;
            end if;

            -- The field feeds the host first; the battery gets the rest or fills the gap
            i_load := (vddc_load_ma + vdmcu_load_ma) * 1000;

            if rf_field_present and not overtemp then
                vddc_tgt := vbat + (s_vdbat_off_h * 125) / 10;
                if vddc_tgt < (s_vddc_th_low * 125) / 10 + 2400 then
                    vddc_tgt := (s_vddc_th_low * 125) / 10 + 2400;
                end if;
                if vddc_tgt > limth then vddc_tgt := limth; end if;
                if vddc_tgt < 1 then vddc_tgt := 1; end if;
                i_avail := (rf_available_mw * 1000000) / vddc_tgt;
            else
                vddc_tgt := vbat;
                i_avail  := 0;
            end if;

            if i_avail >= i_load then
                -- The field covers the load
                i_budget := i_avail - i_load;
                i_out    := 0;
                vddc     := vddc_tgt;
            elsif bat_connected and ship = '0' and vbat > 0 then
                -- The battery helps
                i_budget := 0;
                i_out    := i_load - i_avail;
                if vddc_tgt > vbat then
                    vddc := vbat;
                else
                    vddc := vddc_tgt;
                end if;
            else
                -- No battery: the rail drops
                i_budget := 0;
                i_out    := 0;
                if i_load = 0 then
                    vddc := vddc_tgt;
                else
                    vddc := (vddc_tgt * i_avail) / i_load;
                end if;
            end if;

            -- Charger phases: trickle, constant current, constant voltage, done
            if s_bc_enable = '0' or (not rf_field_present) or overtemp
               or ship = '1' or pct = 0 or ecold or ehot
               or ((not bat_connected) and s_batoff_en = '0') then
                -- A full battery still reads as done
                if bc /= PTX_BC_DONE then bc := PTX_BC_DISABLED; end if;
                i_target := 0;
                i_cv_ua  := 0.0;
            else
                case bc is
                    when PTX_BC_DISABLED =>
                        -- Start in the phase that fits the battery voltage
                        if vbat < vtrk then
                            bc := PTX_BC_TCM;
                        elsif vbat < vterm then
                            bc := PTX_BC_CCM;
                        else
                            bc := PTX_BC_CVM;
                            i_cv_ua := real(ichg_ua * pct / 100);
                        end if;
                        i_target := 0;

                    when PTX_BC_TCM =>
                        -- Trickle charge
                        i_target := (ichg_ua * pct / 100) / 10;
                        if vbat >= vtrk then bc := PTX_BC_CCM; end if;

                    when PTX_BC_CCM =>
                        -- Constant current until the termination voltage
                        i_target := ichg_ua * pct / 100;
                        if vbat >= vterm then
                            bc      := PTX_BC_CVM;
                            i_cv_ua := real(i_target);
                        end if;

                    when PTX_BC_CVM =>
                        -- Constant voltage: the current falls until it is low enough
                        i_cv_ua  := i_cv_ua * G_CV_DECAY;
                        i_target := natural(i_cv_ua);
                        if i_target < iterm_ua then
                            bc       := PTX_BC_DONE;
                            i_target := 0;
                        end if;

                    -- Done until the battery drops to the recharge voltage
                    when others =>
                        i_target := 0;
                        if vbat < vrchg then
                            if vbat < vtrk then bc := PTX_BC_TCM;
                            else                bc := PTX_BC_CCM; end if;
                        end if;
                end case;
                if bc /= PTX_BC_DISABLED and bc /= PTX_BC_DONE then
                    started := true;
                end if;
            end if;

            -- No more current than the field has left
            if i_target > i_budget then
                i_chg := i_budget;
            else
                i_chg := i_target;
            end if;

            -- Battery charge
            if bc = PTX_BC_CVM or bc = PTX_BC_DONE then
                -- Hold the termination voltage, which the linear model would pass
                if i_out = 0 then
                    soc := soc_of_v(vterm);
                else
                    soc := soc - (real(i_out) / 1000.0) * TICK_H / G_BAT_CAP_MAH;
                end if;
            else
                soc := soc + ((real(i_chg) - real(i_out)) / 1000.0) * TICK_H / G_BAT_CAP_MAH;
            end if;
            if soc < 0.0 then soc := 0.0; end if;
            if soc > 1.0 then soc := 1.0; end if;
            if bat_connected then
                vbat := v_of_soc(soc);
            else
                vbat := 0;
            end if;

            -- Brownout with hysteresis; the I2C side does not answer during one
            if vddc < G_VDDC_BOD_SET_MV then
                bod := '1';
            elsif vddc >= G_VDDC_BOD_RST_MV then
                bod := '0';
            end if;

            -- MCU supply: a fixed output, or an input from the board
            case s_vdmcu_mode is
                when "01"   => vdmcu_t := 1800;
                when "10"   => vdmcu_t := 3300;
                when others => vdmcu_t := 0;
            end case;

            if vdmcu_t = 0 then
                vdmcu := vdmcu_ext_mv;
                good  := to_sl(vdmcu_ext_mv >= 1600 and vdmcu_ext_mv <= 3600);
            elsif bod = '1' or vddc < vdmcu_t + G_LDO_DROPOUT_MV then
                if vddc > G_LDO_DROPOUT_MV then vdmcu := vddc - G_LDO_DROPOUT_MV;
                else                            vdmcu := 0; end if;
                if vdmcu > vdmcu_t then vdmcu := vdmcu_t; end if;
                good := '0';
            elsif vdmcu_load_ma > G_VDMCU_ILIM_MA then
                -- Overload: the rail drops
                vdmcu := (vdmcu_t * G_VDMCU_ILIM_MA) / vdmcu_load_ma;
                good  := '0';
            else
                vdmcu := vdmcu_t;
                good  := '1';
            end if;

            -- Link state: 0 no field, 1 field, 3 charging has started
            if not rf_field_present then
                wlcp    := 0;
                started := false;
            elsif started then
                wlcp := 3;
            else
                wlcp := 1;
            end if;

            -- Results
            s_vbat_mv   <= vbat;
            s_vddc_mv   <= vddc;
            s_bc_status <= bc;
            s_ntc_stat  <= ntc;
            s_err_stat  <= err;
            s_bod       <= bod;
            s_ship      <= ship;
            s_wlcp      <= wlcp;

            vbat_mv      <= vbat;
            vddc_mv      <= vddc;
            vdmcu_mv     <= vdmcu;
            vdmcu_good   <= good;
            ibat_ua      <= i_chg;
            charge_state <= bc;
            ntc_state    <= ntc;
            error_state  <= err;
        end loop;
    end process pwr;


    -- === Host interface ===
    -- I2C target, host frames and messages
    -- edge counts SCL edges since START, nine to a byte with its acknowledge
    hip : process (
        scl,
        sda_in,
        tdc_pol_go,
        tdc_lis_rd_go)

        -- I2C state
        variable active   : boolean := false;
        variable edge     : natural := 0;
        variable shift    : std_logic_vector(7 downto 0) := (others => '0');
        variable is_read  : boolean := false;
        variable addr_ok  : boolean := false;
        variable rd_bytes : natural := 0;
        -- After the last read byte the model must release SDA, or the STOP is lost
        variable read_done : boolean := false;
        variable g         : natural;
        variable bp        : natural;
        variable bidx      : natural;
        variable bitv      : std_logic;

        -- Wake-up window
        variable wake_deadline : time    := 0 ns;
        variable nack_cnt      : natural := 0;

        -- Host frames
        variable rx_buf  : ptx_byte_array(0 to PTX_FRAME_MAX - 1) := (others => (others => '0'));
        variable rx_len  : natural := 0;
        variable tx_buf  : ptx_byte_array(0 to PTX_FRAME_MAX - 1) := (others => (others => '0'));
        variable tx_len  : natural := 0;
        variable tx_ptr  : natural := 0;
        variable crc_en  : boolean := false;
        variable last_nak : std_logic_vector(7 downto 0) := PTX_NAK_NONE;
        variable frames   : natural := 0;
        variable pend_consume : boolean := false;

        -- Message waiting for the host
        variable out_buf   : ptx_msg_t := (others => (others => '0'));
        variable out_len   : natural := 0;
        variable out_valid : boolean := false;
        variable msg_out   : natural := 0;

        -- Data channel in both directions
        variable pol_msg : ptx_msg_t := (others => (others => '0'));
        variable pol_len : natural := 0;
        variable pol_ptr : natural := 0;
        variable ack_pend : boolean := false;
        variable lis_buf : ptx_buf64_t := (others => (others => '0'));
        variable lis_len : natural := 0;
        variable lis_valid : boolean := false;
        variable lis_msgs  : natural := 0;
        variable pol_go_l  : std_logic := '0';
        variable lis_rd_l  : std_logic := '0';

        -- Device state
        variable oem_done : boolean := false;
        variable n        : natural := 0;
        -- Copy that starts at index 0, because a slice would keep its own range
        variable nsc_tmp  : ptx_msg_t := (others => (others => '0'));

        -- Empties the output message
        procedure out_clear is
        begin
            out_len := 0;
        end procedure;

        -- Adds one byte to the output message
        procedure out_put(b : std_logic_vector(7 downto 0)) is
        begin
            if out_len < PTX_MSG_MAX then
                out_buf(out_len) := b;
                out_len := out_len + 1;
            end if;
        end procedure;

        -- Offers the message to the host, which raises the interrupt
        procedure out_commit is
        begin
            out_valid := true;
        end procedure;

        -- Takes the next part of a poller message, which may need several
        procedure stage_pol_chunk is
            variable c : natural;
        begin
            c := pol_len - pol_ptr;
            if c > PTX_NSC_DATA_MAX then c := PTX_NSC_DATA_MAX; end if;
            out_clear;
            out_put(std_logic_vector(to_unsigned(16#80# + c, 8)));
            for i in 0 to c - 1 loop
                out_put(pol_msg(pol_ptr + i));
            end loop;
            pol_ptr := pol_ptr + c;
            out_commit;
        end procedure;

        -- Frees the output message and offers whatever waits behind it
        procedure retire_out_msg is
        begin
            out_valid := false;
            out_len   := 0;
            msg_out   := msg_out + 1;
            if ack_pend then
                ack_pend := false;
                out_clear;
                -- Data acknowledge
                out_put(x"80");
                out_commit;
            elsif pol_ptr < pol_len then
                stage_pol_chunk;
            end if;
        end procedure;

        -- Starts a response; its length is filled in at the end
        procedure resp_begin(
            op  : natural;
            ack : boolean) is
            variable fcb : std_logic_vector(7 downto 0);
        begin
            -- Opcode, acknowledge and CRC bits
            fcb := std_logic_vector(to_unsigned(op * 16, 8));
            if ack    then fcb(2) := '1'; end if;
            if crc_en then fcb(1) := '1'; end if;
            tx_buf(2) := fcb;
            tx_ptr    := 3;
        end procedure;

        -- Adds one byte to the response
        procedure resp_put(b : std_logic_vector(7 downto 0)) is
        begin
            if tx_ptr < PTX_FRAME_MAX then
                tx_buf(tx_ptr) := b;
                tx_ptr := tx_ptr + 1;
            end if;
        end procedure;

        -- Ends the response with its length and CRC
        procedure resp_end is
            variable lf : natural;
            variable c  : std_logic_vector(15 downto 0);
        begin
            lf := tx_ptr - 2;
            if crc_en then lf := lf + 2; end if;
            tx_buf(0) := u8(lf / 256);
            tx_buf(1) := u8(lf mod 256);
            if crc_en then
                c := ptx_crc_b(tx_buf(0 to tx_ptr - 1));
                if G_CRC_MSB_FIRST then
                    resp_put(c(15 downto 8));
                    resp_put(c(7 downto 0));
                else
                    resp_put(c(7 downto 0));
                    resp_put(c(15 downto 8));
                end if;
            end if;
            tx_len := tx_ptr;
        end procedure;

        -- Carries out one message from the host
        procedure nsc_handle(
            d  : ptx_byte_array;
            dn : natural) is
            variable op   : std_logic_vector(7 downto 0);
            variable ec   : std_logic_vector(7 downto 0);
            variable idx  : natural;
            variable id   : natural;
            variable val  : std_logic_vector(7 downto 0);
            variable dlen : natural;
        begin
            if dn = 0 then return; end if;
            op := d(0);

            if op(7 downto 6) = "10" then
                -- Data for the poller; the buffer stays full until the poller reads it
                dlen := to_integer(unsigned(op(5 downto 0)));
                if dlen = 0 then
                    return;
                end if;
                if dlen > dn - 1 then dlen := dn - 1; end if;
                lis_buf := (others => (others => '0'));
                lis_buf(0) := std_logic_vector(to_unsigned(16#80# + dlen, 8));
                for i in 0 to dlen - 1 loop
                    lis_buf(i + 1) := d(i + 1);
                end loop;
                lis_len   := dlen;
                lis_valid := true;
                return;

            elsif op = PTX_NSC_CONFIG then
                -- Factory settings, accepted only once
                if oem_done then
                    ec := PTX_EC_CMD;
                else
                    ec := PTX_EC_NONE;
                    oem_done := true;
                    -- Settings that the model uses; the rest have no effect
                    if dn > 3  then s_vdbat_off_h <= to_integer(unsigned(d(3))); end if;
                    if dn > 10 then s_bc_enable   <= d(10)(0); end if;
                    if dn > 11 then s_voff_cold   <= to_integer(unsigned(d(11)(2 downto 0))); end if;
                    if dn > 12 then s_voff_hot    <= to_integer(unsigned(d(12)(2 downto 0))); end if;
                    if dn > 13 then s_pct_cold    <= to_integer(unsigned(d(13)(2 downto 0))); end if;
                    if dn > 14 then s_pct_hot     <= to_integer(unsigned(d(14)(2 downto 0))); end if;
                    if dn > 15 then s_iterm_code  <= to_integer(unsigned(d(15)(5 downto 0))); end if;
                    if dn > 16 then
                        s_vtrk_code  <= to_integer(unsigned(d(16)(7 downto 5)));
                        s_vterm_code <= to_integer(unsigned(d(16)(4 downto 0)));
                    end if;
                    if dn > 17 then s_vrchg_code  <= to_integer(unsigned(d(17)(3 downto 0))); end if;
                    if dn > 18 then s_ichg_code   <= to_integer(unsigned(d(18)(6 downto 0))); end if;
                    if dn > 21 then s_vdmcu_mode  <= d(21)(1 downto 0); end if;
                    if dn > 23 then s_gpo1_cfg    <= to_integer(unsigned(d(23)(3 downto 0))); end if;
                    if dn > 24 then s_gpo0_cfg    <= to_integer(unsigned(d(24)(3 downto 0))); end if;
                    if dn > 25 then s_vddc_th_low <= to_integer(unsigned(d(25))); end if;
                end if;
                out_clear;
                out_put(PTX_NSC_CONFIG);
                out_put(ec);
                out_commit;

            elsif op = PTX_NSC_SET_PARAM then
                -- Pairs of parameter and value, ended by 0
                ec  := PTX_EC_NONE;
                idx := 1;
                while idx < dn loop
                    id := to_integer(unsigned(d(idx)));
                    exit when id = 0;
                    if idx + 1 >= dn then
                        ec := PTX_EC_PARAM;
                        exit;
                    end if;
                    val := d(idx + 1);
                    case id is
                        when PTX_ID_ICHG     => s_ichg_code  <= to_integer(unsigned(val(6 downto 0)));
                        when PTX_ID_VTERM    => s_vterm_code <= to_integer(unsigned(val(4 downto 0)));
                        when PTX_ID_VTRK     => s_vtrk_code  <= to_integer(unsigned(val(7 downto 5)));
                        when PTX_ID_VRCHG    => s_vrchg_code <= to_integer(unsigned(val(3 downto 0)));
                        when PTX_ID_BC_EN    => s_bc_enable  <= val(0);
                        -- Accepted without effect
                        when PTX_ID_HOST_WPT => null;
                        when PTX_ID_SHIP     => s_ship_req   <= val(0);
                        when PTX_ID_WPT_REQ  => null;
                        when PTX_ID_DETUNE   => null;
                        when PTX_ID_NFC_EN   => null;
                        when PTX_ID_LIM_TH   => s_limth_code <= to_integer(unsigned(val(3 downto 0)));
                        when PTX_ID_NDEF     =>
                            -- A length byte and that many payload bytes
                            idx := idx + to_integer(unsigned(val));
                        when others          => ec := PTX_EC_PARAM;
                    end case;
                    exit when ec /= PTX_EC_NONE;
                    idx := idx + 2;
                end loop;
                out_clear;
                out_put(PTX_NSC_SET_PARAM);
                out_put(ec);
                out_commit;

            elsif op = PTX_NSC_GET_PARAM then
                -- Reads all eight status parameters in order
                out_clear;
                out_put(PTX_NSC_GET_PARAM);
                out_put(PTX_EC_NONE);
                out_put("0000000" & s_bc_enable);
                out_put("0000000" & to_sl(rf_field_present));
                out_put(u8(s_err_stat));
                out_put(u8(s_bc_status));
                out_put(u8(adc_code(s_vbat_mv)));
                out_put(u8(adc_code(s_vddc_mv)));
                out_put(u8(s_ntc_stat));
                out_put(u8(s_wlcp));
                out_commit;
                -- Reading clears the error status
                s_err_ack <= not s_err_ack;

            else
                -- Unknown opcode
                out_clear;
                out_put(op);
                out_put(PTX_EC_CMD);
                out_commit;
            end if;
        end procedure;

        -- Checks and runs one host frame: length, control byte, payload and optional CRC
        procedure process_frame is
            variable lenf   : natural;
            variable opcode : natural;
            variable np     : natural;
            variable fcb    : std_logic_vector(7 downto 0);
            variable rak    : boolean;
            variable plen   : natural;
            variable p0     : natural;
            variable rxc    : std_logic_vector(15 downto 0);
            variable status : ptx_byte_array(0 to PTX_RSS_LEN - 1);
        begin
            tx_len       := 0;
            pend_consume := false;
            crc_en       := false;

            -- Shortest frame
            if rx_len < 3 then
                last_nak := PTX_NAK_LEN;
                return;
            end if;
            lenf := to_integer(unsigned(rx_buf(0))) * 256 + to_integer(unsigned(rx_buf(1)));
            if lenf < 1 or lenf > 4095 or rx_len < lenf + 2 or lenf + 2 > PTX_FRAME_MAX then
                last_nak := PTX_NAK_LEN;
                return;
            end if;

            fcb    := rx_buf(2);
            crc_en := (fcb(1) = '1');
            rak    := (fcb(2) = '1');
            opcode := to_integer(unsigned(fcb(7 downto 4)));
            plen   := lenf - 1;
            p0     := 3;

            if crc_en then
                if plen < 2 then
                    last_nak := PTX_NAK_LEN;
                    return;
                end if;
                plen := plen - 2;
                -- Checksum over all but the padding
                if G_CRC_MSB_FIRST then
                    rxc := rx_buf(lenf) & rx_buf(lenf + 1);
                else
                    rxc := rx_buf(lenf + 1) & rx_buf(lenf);
                end if;
                if ptx_crc_b(rx_buf(0 to lenf - 1)) /= rxc then
                    last_nak := PTX_NAK_CRC;
                    crc_en   := false;
                    return;
                end if;
            end if;

            case opcode is
                -- Reset
                when PTX_OP_RST =>
                    if plen /= 1 or rx_buf(p0) /= x"01" then
                        last_nak := PTX_NAK_PARAM;
                        return;
                    end if;
                    last_nak := PTX_NAK_NONE;
                    frames   := frames + 1;
                    if rak then
                        resp_begin(PTX_OP_RST, true);
                        resp_put(x"00");
                        resp_end;
                    end if;
                    -- The acknowledge is already staged, so the state can be cleared
                    out_valid := false;
                    out_len := 0;
                    pol_len := 0;
                    pol_ptr := 0;
                    ack_pend := false;
                    lis_valid := false;
                    lis_len := 0;
                    s_ship_req <= '0';
                    s_rst_tog  <= not s_rst_tog;

                -- Read status, cut or padded to the length asked for
                when PTX_OP_RSS =>
                    if plen /= 1 then
                        last_nak := PTX_NAK_LEN;
                        return;
                    end if;
                    np := to_integer(unsigned(rx_buf(p0)));
                    if np = 0 then
                        last_nak := PTX_NAK_PARAM;
                        return;
                    end if;
                    -- Error code of the previous command
                    status(0) := last_nak;
                    status(1) := G_HW_VERSION;
                    status(2) := G_FW_VERSION(15 downto 8);
                    status(3) := G_FW_VERSION(7 downto 0);
                    for i in 0 to 15 loop
                        status(4 + i) := std_logic_vector(
                            unsigned(G_DIE_INFO_SEED) + to_unsigned(i, 8));
                    end loop;
                    if G_OEM_VALID then
                        status(20) := x"01";
                    else
                        status(20) := x"00";
                    end if;
                    resp_begin(PTX_OP_RSS, false);
                    for i in 0 to np - 1 loop
                        if i < PTX_RSS_LEN then resp_put(status(i));
                        else                    resp_put(x"00");
                        end if;
                    end loop;
                    resp_end;
                    last_nak := PTX_NAK_NONE;
                    frames   := frames + 1;

                -- Write message: buffer address, then data
                when PTX_OP_WMSG =>
                    if plen < 1 then
                        last_nak := PTX_NAK_LEN;
                        return;
                    end if;
                    if rx_buf(p0) /= x"00" then
                        last_nak := PTX_NAK_PARAM;
                        return;
                    end if;
                    n := plen - 1;
                    if n > PTX_MSG_MAX then
                        last_nak := PTX_NAK_LEN;
                        return;
                    end if;
                    -- A data message is refused while the last one is unread
                    if n >= 1 and lis_valid then
                        if rx_buf(p0 + 1)(7 downto 6) = "10"
                           and rx_buf(p0 + 1)(5 downto 0) /= "000000" then
                            last_nak := PTX_NAK_FULL;
                            return;
                        end if;
                    end if;
                    last_nak := PTX_NAK_NONE;
                    frames   := frames + 1;
                    if rak then
                        resp_begin(PTX_OP_WMSG, true);
                        resp_put(x"00");
                        resp_end;
                    end if;
                    nsc_tmp := (others => (others => '0'));
                    for i in 0 to n - 1 loop
                        nsc_tmp(i) := rx_buf(p0 + 1 + i);
                    end loop;
                    nsc_handle(nsc_tmp, n);

                -- Read message length, 0 when nothing waits
                when PTX_OP_RML =>
                    if plen /= 0 then
                        last_nak := PTX_NAK_LEN;
                        return;
                    end if;
                    resp_begin(PTX_OP_RML, false);
                    if out_valid then
                        resp_put(u8(out_len / 256));
                        resp_put(u8(out_len mod 256));
                    else
                        resp_put(x"00");
                        resp_put(x"00");
                    end if;
                    resp_end;
                    last_nak := PTX_NAK_NONE;
                    frames   := frames + 1;

                -- Read message, padded with zeros
                when PTX_OP_RMSG =>
                    if plen /= 2 then
                        last_nak := PTX_NAK_LEN;
                        return;
                    end if;
                    np := to_integer(unsigned(rx_buf(p0))) * 256
                          + to_integer(unsigned(rx_buf(p0 + 1)));
                    -- A length of 0 asks for the whole message
                    if np = 0 then np := out_len; end if;
                    resp_begin(PTX_OP_RMSG, false);
                    for i in 0 to np - 1 loop
                        if out_valid and i < out_len then resp_put(out_buf(i));
                        else                              resp_put(x"00");
                        end if;
                    end loop;
                    resp_end;
                    -- Only a full read retires the message
                    pend_consume := out_valid and (np >= out_len);
                    last_nak := PTX_NAK_NONE;
                    frames   := frames + 1;

                when others =>
                    -- Unknown opcode
                    last_nak := PTX_NAK_CMD;
            end case;
        end procedure;

        -- Runs the frame at the end of a write
        procedure end_write_phase is
        begin
            if rx_len > 0 then
                process_frame;
                obs_frames   <= frames;
                obs_last_nak <= last_nak;
            end if;
            rx_len := 0;
        end procedure;

        -- Retires the message after a full read
        procedure end_read_phase is
        begin
            if pend_consume and rd_bytes >= tx_len then
                retire_out_msg;
                obs_msg_out <= msg_out;
            end if;
            pend_consume := false;
        end procedure;

        -- Shows the data channel on the observation ports
        procedure publish_tdc is
        begin
            obs_lis_valid <= to_sl(lis_valid);
            obs_lis_len   <= lis_len;
            obs_lis_data  <= lis_buf;
            obs_lis_msgs  <= lis_msgs;
        end procedure;

        -- True when the I2C side can answer
        impure function awake return boolean is
        begin
            if s_bod = '1' then return false; end if;
            if s_ship = '1' and not rf_field_present then return false; end if;
            if not G_STANDBY_EN then return true; end if;
            if rf_field_present then return true; end if;
            return now < wake_deadline;
        end function;

    begin
        -- === Poller side ===
        -- The poller wrote a message
        if tdc_pol_go'event and to_X01(tdc_pol_go) = '1' and pol_go_l = '0' then
            pol_go_l := '1';
            pol_msg  := tdc_pol_data;
            pol_len  := tdc_pol_len;
            pol_ptr  := 0;
            if pol_len > 0 and not out_valid then
                stage_pol_chunk;
            end if;
        elsif tdc_pol_go'event and to_X01(tdc_pol_go) = '0' then
            pol_go_l := '0';

        -- The poller read the buffer: free it and tell the host
        elsif tdc_lis_rd_go'event and to_X01(tdc_lis_rd_go) = '1' and lis_rd_l = '0' then
            lis_rd_l := '1';
            if lis_valid then
                lis_valid  := false;
                lis_buf(0) := lis_buf(0) and x"7F";
                lis_msgs   := lis_msgs + 1;
                if out_valid then
                    -- Sent when the output message is free
                    ack_pend := true;
                else
                    out_clear;
                    out_put(x"80");
                    out_commit;
                end if;
            end if;
            publish_tdc;
        elsif tdc_lis_rd_go'event and to_X01(tdc_lis_rd_go) = '0' then
            lis_rd_l := '0';

        -- START or STOP: SDA moves while SCL is high
        elsif sda_in'event and to_X01(scl) = '1' then
            if to_X01(sda_in) = '0' then
                -- START ends the phase before it
                if active then
                    if is_read then
                        end_read_phase;
                    else
                        end_write_phase;
                    end if;
                end if;
                active    := true;
                edge      := 0;
                shift     := (others => '0');
                is_read   := false;
                addr_ok   := false;
                rd_bytes  := 0;
                read_done := false;
                sda_oe    <= '0';
            else
                -- STOP
                if active then
                    if is_read then
                        end_read_phase;
                    else
                        end_write_phase;
                    end if;
                end if;
                active := false;
                sda_oe <= '0';
            end if;

        -- SCL rises: sample
        elsif active and scl'event and to_X01(scl) = '1' then
            g  := edge / 9;
            bp := edge mod 9;
            if bp < 8 then
                if g = 0 or not is_read then
                    shift := shift(6 downto 0) & to_X01(sda_in);
                end if;
            else
                if g = 0 then
                    null;
                elsif not is_read then
                    if addr_ok and rx_len < PTX_FRAME_MAX then
                        rx_buf(rx_len) := shift;
                        rx_len := rx_len + 1;
                    end if;
                else
                    -- Acknowledge from the master; a refusal ends the read
                    rd_bytes := rd_bytes + 1;
                    if to_X01(sda_in) = '1' then
                        read_done := true;
                    end if;
                end if;
            end if;
            edge := edge + 1;

        -- SCL falls: drive the next bit
        elsif active and scl'event and to_X01(scl) = '0' then
            g  := edge / 9;
            bp := edge mod 9;

            if read_done then
                sda_oe <= '0';

            elsif g = 0 then
                if bp = 8 then
                    -- Own address?
                    is_read := (shift(0) = '1');
                    addr_ok := (shift(7 downto 1) = G_I2C_ADDR) and awake;
                    if shift(7 downto 1) = G_I2C_ADDR then
                        -- Even a refused transfer wakes the device for a while
                        wake_deadline := now + G_WAKE_HOLD;
                        if not addr_ok then
                            nack_cnt := nack_cnt + 1;
                            obs_addr_nack <= nack_cnt;
                        end if;
                    end if;
                    if addr_ok then
                        sda_oe <= '1';
                        if is_read then rd_bytes := 0; end if;
                    else
                        sda_oe <= '0';
                    end if;
                else
                    -- The master drives the address
                    sda_oe <= '0';
                end if;

            else
                bidx := g - 1;
                if bp < 8 then
                    if is_read and addr_ok then
                        -- Past the end of the response the model sends ones
                        if bidx < tx_len then bitv := tx_buf(bidx)(7 - bp);
                        else                  bitv := '1';
                        end if;
                        if bitv = '0' then sda_oe <= '1';
                        else               sda_oe <= '0';
                        end if;
                    else
                        sda_oe <= '0';
                    end if;
                else
                    -- Acknowledge each byte that the master writes
                    if is_read then
                        sda_oe <= '0';
                    elsif addr_ok then
                        sda_oe <= '1';
                    else
                        sda_oe <= '0';
                    end if;
                end if;
            end if;
        end if;

        -- The interrupt stays high while a message waits
        s_irq <= to_sl(out_valid);
        obs_lis_valid <= to_sl(lis_valid);
        obs_lis_len   <= lis_len;
        obs_lis_data  <= lis_buf;
        obs_lis_msgs  <= lis_msgs;
    end process hip;

end architecture behavioral;
