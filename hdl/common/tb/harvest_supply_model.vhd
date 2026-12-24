-- VestaRV: energy-harvesting supply model
-- Models a power chip of the bq25570 class with one storage node and two rails, by energy only
-- Give the loads of both rails to one instance, since a second would count the storage twice

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- === Harvesting power chip ===
entity harvest_supply_model is
    generic (
        -- Time step, storage capacitor and its first voltage
        TICK_PERIOD       : time    := 10 us;
        CAP_UF            : real    := 1000.0;
        V_INIT_MV         : natural := 0;

        -- Cold start and boost charger; both efficiencies are assumed
        VIN_CS_MV         : natural := 600;
        VIN_DC_MIN_MV     : natural := 100;
        PIN_CS_UW         : natural := 15;
        VSTOR_CHGEN_MV    : natural := 1730;
        ICHG_LIM_UA       : natural := 230000;
        COLDSTART_EFF_PCT : natural := 5;
        BOOST_EFF_PCT     : natural := 80;

        -- Limits of the storage voltage; VBAT_OK rises at HYST and falls at PROG
        VBAT_OV_MV        : natural := 4200;
        VBAT_OV_HYST_MV   : natural := 24;
        VBAT_UV_MV        : natural := 1950;
        VBAT_UV_HYST_MV   : natural := 15;
        VBAT_OK_PROG_MV   : natural := 2400;
        VBAT_OK_HYST_MV   : natural := 2800;

        -- Series resistor and load of the flag pin, which make its edge slow
        OK_RSER_OHM       : natural := 20000;
        OK_CLOAD_PF       : natural := 10000;

        -- Rail A, the buck converter, with an assumed efficiency
        VOUT_A_MV         : natural := 1800;
        VDROP_MV          : natural := 200;
        BUCK_EFF_PCT      : natural := 80;
        IOUT_A_LIM_UA     : natural := 110000;

        -- Rail B, a separate regulator on the board, linear or switched
        VOUT_B_MV         : natural := 1000;
        AUX_IS_LDO        : boolean := true;
        AUX_EFF_PCT       : natural := 85;

        -- Quiescent current, and ripple that is only reported
        IQ_NA             : natural := 488;
        RIPPLE_MV         : natural := 0
    );
    port (
        -- Enable of the chip, inverted from the real pin, and of rail A
        enable      : in  std_logic := '1';
        vout_en     : in  std_logic := '1';

        -- Harvester voltage and the current available at it
        vin_mv      : in  natural   := 0;
        iin_ua      : in  natural   := 0;

        -- Load current of each rail in microamps
        load_ua     : in  natural   := 0;
        load_aux_ua : in  natural   := 0;

        -- Storage voltage
        vstor_mv    : out natural;

        -- Rail voltages
        vout_mv     : out natural;
        vout_aux_mv : out natural;

        -- Storage-good flag, ideal and as the slow pin voltage; a supervisor needs the pin
        vbat_ok     : out std_logic;
        vbat_ok_mv  : out natural;

        -- Status: cold start, charging, overvoltage, undervoltage and rail A current limit
        cold_start  : out std_logic;
        charging    : out std_logic;
        ov          : out std_logic;
        uv          : out std_logic;
        ilim        : out std_logic;

        -- Energy in microjoules: into storage, to the loads, and out of storage
        e_in_uj     : out natural;
        e_load_uj   : out natural;
        e_stor_uj   : out natural
    );
end entity harvest_supply_model;

architecture behavioral of harvest_supply_model is

    -- === Constants and helper functions ===
    -- Time step, capacitor, smallest divisor voltage and time constant of the flag pin
    constant DT_NS   : integer := TICK_PERIOD / 1 ns;
    constant DT_S    : real    := real(DT_NS) * 1.0e-9;
    constant CAP_F   : real    := CAP_UF * 1.0e-6;

    -- Floor used only as a divisor guard for P/V near zero volts
    constant V_FLOOR : real    := 0.05;
    constant TAU_S   : real    := real(OK_RSER_OHM) * real(OK_CLOAD_PF) * 1.0e-12;

    -- Smaller and larger of two reals
    function rmin(
        a : real;
        b : real) return real is
    begin
        if a < b then
            return a;
        else
            return b;
        end if;
    end function;

    function rmax(
        a : real;
        b : real) return real is
    begin
        if a > b then
            return a;
        else
            return b;
        end if;
    end function;

    -- Volts to millivolts, not below zero
    function mv(v : real) return natural is
        variable i : integer;
    begin
        i := integer(v * 1000.0);
        if i < 0 then
            return 0;
        else
            return i;
        end if;
    end function;

    -- Joules to microjoules, not below zero
    function uj(e : real) return natural is
        variable i : integer;
    begin
        i := integer(e * 1.0e6);
        if i < 0 then
            return 0;
        else
            return i;
        end if;
    end function;

    -- Boolean to std_logic
    function to_sl(c : boolean) return std_logic is
    begin
        if c then
            return '1';
        else
            return '0';
        end if;
    end function;

begin

    -- === Parameter checks ===
    -- Warnings for settings that the real chip does not allow
    assert VOUT_A_MV >= 1300
        report "harvest_supply_model: VOUT_A_MV below the bq25570 buck minimum "
             & "of 1.3 V (Table 6.6) -- not realizable with this part"
        severity warning;
    assert VBAT_OK_PROG_MV >= VBAT_UV_MV
        report "harvest_supply_model: VBAT_OK_PROG_MV below VBAT_UV -- section "
             & "7.3.4 requires the OK threshold to be >= the UV threshold"
        severity warning;
    assert VBAT_OK_HYST_MV >= VBAT_OK_PROG_MV
        report "harvest_supply_model: VBAT_OK_HYST_MV (rising) must be >= "
             & "VBAT_OK_PROG_MV (falling)"
        severity warning;
    assert VBAT_OV_MV >= 2200 and VBAT_OV_MV <= 5500
        report "harvest_supply_model: VBAT_OV_MV outside the 2.2-5.5 V "
             & "programmable range (Table 6.5)"
        severity warning;

    -- === Supply model ===
    -- Integrates the storage node and drives every output, once in each time step
    supply : process

        -- Storage and pin voltage, and energy totals
        variable v      : real;
        variable pin_v  : real;
        variable e_in   : real;
        variable e_load : real;
        variable e_stor : real;

        -- Threshold flags
        variable cold    : boolean;
        variable ovs     : boolean;
        variable uvs     : boolean;
        variable oks     : boolean;
        variable rip_sgn : integer;

        -- Values of the current step
        variable rip     : real;
        variable va      : real;
        variable vb      : real;
        variable la_ua   : natural;
        variable ilim_v  : boolean;
        variable p_in    : real;
        variable p_chg   : real;
        variable p_a     : real;
        variable p_b     : real;
        variable i_in    : real;
        variable i_a     : real;
        variable i_b     : real;
        variable i_q     : real;
        variable i_out   : real;
        variable pin_tgt : real;
        variable k       : real;
        variable rails   : boolean;
    begin
        -- Initial state
        v       := real(V_INIT_MV) / 1000.0;
        pin_v   := 0.0;
        e_in    := 0.0;
        e_load  := 0.0;
        e_stor  := 0.0;
        cold    := v < (real(VSTOR_CHGEN_MV) / 1000.0);
        ovs     := v >= (real(VBAT_OV_MV) / 1000.0);
        uvs     := v <  (real(VBAT_UV_MV) / 1000.0);
        oks     := false;
        rip_sgn := 1;

        loop
            -- Cold start, overvoltage, undervoltage and storage-good flags
            if v >= (real(VSTOR_CHGEN_MV) / 1000.0) then
                cold := false;
            elsif v < 0.1 then
                cold := true;
            end if;

            if v >= (real(VBAT_OV_MV) / 1000.0) then
                ovs := true;
            elsif v <= (real(VBAT_OV_MV) - real(VBAT_OV_HYST_MV)) / 1000.0 then
                ovs := false;
            end if;

            if v < (real(VBAT_UV_MV) / 1000.0) then
                uvs := true;
            elsif v >= (real(VBAT_UV_MV) + real(VBAT_UV_HYST_MV)) / 1000.0 then
                uvs := false;
            end if;

            if uvs or cold then
                oks := false;
            elsif v >= (real(VBAT_OK_HYST_MV) / 1000.0) then
                oks := true;
            elsif v < (real(VBAT_OK_PROG_MV) / 1000.0) then
                oks := false;
            end if;

            -- Rail voltages and the current that each takes from storage
            rails  := (enable = '1') and (not uvs);
            ilim_v := false;

            if rails and vout_en = '1' then
                va := rmin(real(VOUT_A_MV) / 1000.0,
                           rmax(v - real(VDROP_MV) / 1000.0, 0.0));
            else
                va := 0.0;
            end if;

            la_ua := load_ua;
            if la_ua > IOUT_A_LIM_UA then
                la_ua  := IOUT_A_LIM_UA;
                ilim_v := true;
            end if;

            p_a := va * real(la_ua) * 1.0e-6;
            if p_a > 0.0 then
                i_a := (p_a / (real(BUCK_EFF_PCT) / 100.0)) / rmax(v, V_FLOOR);
            else
                i_a := 0.0;
            end if;

            if rails then
                vb := rmin(real(VOUT_B_MV) / 1000.0, v);
            else
                vb := 0.0;
            end if;
            p_b := vb * real(load_aux_ua) * 1.0e-6;
            if not rails then
                i_b := 0.0;
            elsif AUX_IS_LDO then
                i_b := real(load_aux_ua) * 1.0e-6;
            elsif p_b > 0.0 then
                i_b := (p_b / (real(AUX_EFF_PCT) / 100.0)) / rmax(v, V_FLOOR);
            else
                i_b := 0.0;
            end if;

            -- Quiescent current
            if enable = '1' then
                i_q := real(IQ_NA) * 1.0e-9;
            else
                i_q := 0.0;
            end if;

            i_out := i_a + i_b + i_q;

            -- Harvested power, through the cold-start or the boost path
            p_in  := real(vin_mv) * real(iin_ua) * 1.0e-9;
            p_chg := 0.0;
            if enable = '1' and not ovs then
                if cold then
                    -- Cold start needs both a minimum voltage and a minimum power
                    if vin_mv >= VIN_CS_MV and p_in >= real(PIN_CS_UW) * 1.0e-6 then
                        p_chg := p_in * real(COLDSTART_EFF_PCT) / 100.0;
                    end if;
                else
                    if vin_mv >= VIN_DC_MIN_MV then
                        p_chg := p_in * real(BOOST_EFF_PCT) / 100.0;
                    end if;
                end if;
            end if;
            i_in := p_chg / rmax(v, V_FLOOR);
            if i_in > real(ICHG_LIM_UA) * 1.0e-6 then
                i_in  := real(ICHG_LIM_UA) * 1.0e-6;
                p_chg := i_in * v;
            end if;

            -- Energy totals, with the voltage before this step
            e_in   := e_in   + p_chg * DT_S;
            e_load := e_load + (p_a + p_b) * DT_S;
            e_stor := e_stor + i_out * v * DT_S;

            -- New storage voltage; check the energy balance before using a longer step
            v := v + (i_in - i_out) * DT_S / CAP_F;
            if v < 0.0 then
                v := 0.0;
            end if;
            if v > (real(VBAT_OV_MV) / 1000.0) + 0.1 then
                v := (real(VBAT_OV_MV) / 1000.0) + 0.1;
            end if;

            -- Reported ripple and the slow flag pin
            rip := real(rip_sgn) * real(RIPPLE_MV) / 2000.0;

            if oks then
                pin_tgt := rmax(v + rip, 0.0);
            else
                pin_tgt := 0.0;
            end if;
            if TAU_S <= 0.0 then
                pin_v := pin_tgt;
            else
                k := DT_S / TAU_S;
                if k > 1.0 then
                    k := 1.0;
                end if;
                pin_v := pin_v + (pin_tgt - pin_v) * k;
            end if;

            -- Outputs
            vstor_mv    <= mv(rmax(v + rip, 0.0));
            vout_mv     <= mv(va);
            vout_aux_mv <= mv(vb);
            vbat_ok     <= to_sl(oks);
            vbat_ok_mv  <= mv(pin_v);
            cold_start  <= to_sl(cold);
            charging    <= to_sl(p_chg > 0.0);
            ov          <= to_sl(ovs);
            uv          <= to_sl(uvs);
            ilim        <= to_sl(ilim_v);
            e_in_uj     <= uj(e_in);
            e_load_uj   <= uj(e_load);
            e_stor_uj   <= uj(e_stor);

            rip_sgn := -rip_sgn;
            wait for TICK_PERIOD;
        end loop;
    end process supply;

end architecture behavioral;

-- === Supply supervisor ===
-- Turns a rail voltage into a power-good signal, with hysteresis, delays and input noise
-- Without hysteresis it behaves like a plain input, the worst case for a slow ramp
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity supply_supervisor is
    generic (
        -- Rising threshold and hysteresis in millivolts
        V_RISE_MV    : natural := 2000;
        V_HYST_MV    : natural := 0;

        -- Time that a new level must last
        T_ASSERT     : time    := 0 ns;
        T_DEASSERT   : time    := 0 ns;

        -- Input noise, repeatable for a given seed
        VNOISE_MV    : natural := 0;
        NOISE_PERIOD : time    := 10 us;
        NOISE_SEED   : natural := 16#ACE1#;

        -- Polarity of the output
        ACTIVE_HIGH  : boolean := true
    );
    port (
        vsense_mv : in  natural := 0;
        pgood     : out std_logic := '0'
    );
end entity supply_supervisor;

architecture behavioral of supply_supervisor is

    -- Comparator output before and after the delay
    signal raw : std_logic := '0';
    signal lvl : std_logic := '0';

begin

    -- Parameter check
    assert V_HYST_MV <= V_RISE_MV
        report "supply_supervisor: V_HYST_MV exceeds V_RISE_MV -- the falling "
             & "threshold would be negative"
        severity warning;

    -- Comparator with hysteresis and optional noise
    cmp : process
        variable lfsr : unsigned(15 downto 0);
        variable fb   : std_logic;
        variable s    : integer;
        variable dith : integer;
        variable out_v: std_logic := '0';
        variable v_fall : integer;
    begin
        if NOISE_SEED = 0 then
            lfsr := to_unsigned(16#ACE1#, 16);
        else
            lfsr := to_unsigned(NOISE_SEED mod 65536, 16);
        end if;
        if V_HYST_MV <= V_RISE_MV then
            v_fall := V_RISE_MV - V_HYST_MV;
        else
            v_fall := 0;
        end if;

        loop
            if VNOISE_MV = 0 then
                s := vsense_mv;
            else
                lfsr := lfsr(14 downto 0) &
                        (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
                dith := (to_integer(lfsr) mod (VNOISE_MV + 1)) - (VNOISE_MV / 2);
                s    := vsense_mv + dith;
            end if;

            -- Between the thresholds the output holds
            if s >= V_RISE_MV then
                out_v := '1';
            elsif s < v_fall then
                out_v := '0';
            end if;
            raw <= out_v;

            if VNOISE_MV = 0 then
                wait on vsense_mv;
            else
                wait for NOISE_PERIOD;
            end if;
        end loop;
    end process cmp;

    -- Passes a new level only after it has lasted long enough
    dgl : process
        variable out_v : std_logic := '0';
    begin
        loop
            if raw = out_v then
                wait on raw;
            else
                if raw = '1' then
                    if T_ASSERT > 0 ns then
                        wait on raw for T_ASSERT;
                    end if;
                else
                    if T_DEASSERT > 0 ns then
                        wait on raw for T_DEASSERT;
                    end if;
                end if;
                if raw /= out_v then
                    out_v := raw;
                    lvl   <= out_v;
                end if;
            end if;
        end loop;
    end process dgl;

    -- Output polarity
    pgood <= lvl when ACTIVE_HIGH else not lvl;

end architecture behavioral;
