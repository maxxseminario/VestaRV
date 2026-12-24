-- VestaRV: energy-harvesting supply testbench
-- Checks the harvesting supply model and its supervisor against closed-form energy budgets
-- With NEGCTRL set, one check fails on purpose and a pass means exactly one failure

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity harvest_supply_model_tb is
    generic (
        -- Adds the check that must fail
        NEGCTRL : boolean := true
    );
end entity harvest_supply_model_tb;

architecture tb of harvest_supply_model_tb is

    -- === Signal declarations ===
    -- Check counter shared by all groups
    shared variable sb : scoreboard;

    -- Integer to text
    function n2s(n : integer) return string is
    begin
        return integer'image(n);
    end function;

    -- Counts the edges of a signal while arm is high
    procedure count_edges(
        signal s   : in    std_logic;
        signal arm : in    std_logic;
        signal n   : inout natural) is
    begin
        if arm = '0' then
            n <= 0;
        elsif s'event then
            n <= n + 1;
        end if;
    end procedure;

    -- Cold-start board: small storage capacitor, 3.3 V and 1.0 V rails
    signal cd_vin   : natural := 0;
    signal cd_iin   : natural := 0;
    signal cd_la    : natural := 0;
    signal cd_lb    : natural := 0;
    signal cd_vstor : natural;
    signal cd_vout  : natural;
    signal cd_vaux  : natural;
    signal cd_okmv  : natural;
    signal cd_ok    : std_logic;
    signal cd_cs    : std_logic;
    signal cd_chg   : std_logic;
    signal cd_ov    : std_logic;
    signal cd_ilim  : std_logic;
    signal cd_pgood : std_logic;

    -- Sizing boards: ideal converters, so that the result matches plain arithmetic
    signal sz_la    : natural := 0;
    signal s1_vstor : natural;
    signal s1_estor : natural;
    signal s1_eload : natural;
    signal s2_vstor : natural;

    -- Brownout board: 100 uF buffer and a 1.8 V rail
    signal br_vin   : natural := 0;
    signal br_iin   : natural := 0;
    signal br_la    : natural := 0;
    signal br_lb    : natural := 0;
    signal br_vstor : natural;
    signal br_okmv  : natural;
    signal br_vout  : natural;
    signal br_vaux  : natural;
    signal br_ok    : std_logic;
    signal br_uv    : std_logic;
    signal br_pgood : std_logic;

    -- Ramp board: storage charged slowly past a threshold, watched by three supervisors
    signal rp_vin   : natural := 0;
    signal rp_iin   : natural := 0;
    signal rp_vstor : natural;
    signal pg_a     : std_logic;
    signal pg_b     : std_logic;
    signal pg_c     : std_logic;

    -- Linear board: rail B from a linear regulator, and the chip enable
    signal ln_en    : std_logic := '1';
    signal ln_vin   : natural := 0;
    signal ln_iin   : natural := 0;
    signal ln_la    : natural := 0;
    signal ln_lb    : natural := 0;
    signal ln_vstor : natural;
    signal ln_vout  : natural;
    signal ln_vaux  : natural;
    signal ln_chg   : std_logic;
    signal ln_uv    : std_logic;

    -- Edge counters of the supervisor outputs and their enables
    signal ramp_arm : std_logic := '0';
    signal br_arm   : std_logic := '0';
    signal n_a      : natural := 0;
    signal n_b      : natural := 0;
    signal n_c      : natural := 0;
    signal n_br     : natural := 0;

    -- === Constants ===
    -- Supervisor settings shared by the three, so that they differ only in the fix under test
    constant RAMP_VTH   : natural := 2550;
    constant RAMP_NOISE : natural := 20;
    constant RAMP_SEED  : natural := 16#BEEF#;

begin

    -- === Supply models and supervisors ===
    -- Cold-start board
    u_cold : entity work.harvest_supply_model
        generic map (
            TICK_PERIOD     => 10 us,
            CAP_UF          => 4.7,
            V_INIT_MV       => 0,
            VOUT_A_MV       => 3300,
            VOUT_B_MV       => 1000,
            AUX_IS_LDO      => false,
            AUX_EFF_PCT     => 85,
            VBAT_OV_MV      => 4200,
            VBAT_OK_PROG_MV => 2400,
            VBAT_OK_HYST_MV => 2800
        )
        port map (
            vin_mv      => cd_vin,
            iin_ua      => cd_iin,
            load_ua     => cd_la,
            load_aux_ua => cd_lb,
            vstor_mv    => cd_vstor,
            vout_mv     => cd_vout,
            vout_aux_mv => cd_vaux,
            vbat_ok     => cd_ok,
            vbat_ok_mv  => cd_okmv,
            cold_start  => cd_cs,
            charging    => cd_chg,
            ov          => cd_ov,
            ilim        => cd_ilim
        );

    -- Supervisor with a plain input and no filter
    sup_cold : entity work.supply_supervisor
        generic map (
            V_RISE_MV => 2000,
            V_HYST_MV => 0
        )
        port map (
            vsense_mv => cd_okmv,
            pgood     => cd_pgood
        );

    -- Sizing board with 1 mF
    u_size1 : entity work.harvest_supply_model
        generic map (
            TICK_PERIOD     => 10 us,
            CAP_UF          => 1000.0,
            V_INIT_MV       => 2500,
            VOUT_A_MV       => 1800,
            VDROP_MV        => 0,
            BUCK_EFF_PCT    => 80,
            VBAT_UV_MV      => 1000,
            VBAT_OK_PROG_MV => 1000,
            VBAT_OK_HYST_MV => 1100,
            VBAT_OV_MV      => 5000,
            IQ_NA           => 0
        )
        port map (
            load_ua     => sz_la,
            vstor_mv    => s1_vstor,
            e_load_uj   => s1_eload,
            e_stor_uj   => s1_estor
        );

    -- Sizing board with the smallest storage that should work
    u_size2 : entity work.harvest_supply_model
        generic map (
            TICK_PERIOD     => 10 us,
            CAP_UF          => 500.0,
            V_INIT_MV       => 2500,
            VOUT_A_MV       => 1800,
            VDROP_MV        => 0,
            BUCK_EFF_PCT    => 80,
            VBAT_UV_MV      => 1000,
            VBAT_OK_PROG_MV => 1000,
            VBAT_OK_HYST_MV => 1100,
            VBAT_OV_MV      => 5000,
            IQ_NA           => 0
        )
        port map (
            load_ua     => sz_la,
            vstor_mv    => s2_vstor
        );

    -- Brownout board
    u_brown : entity work.harvest_supply_model
        generic map (
            TICK_PERIOD     => 10 us,
            CAP_UF          => 100.0,
            V_INIT_MV       => 3000,
            VOUT_A_MV       => 1800,
            VOUT_B_MV       => 1000,
            AUX_IS_LDO      => false,
            VBAT_OV_MV      => 4200,
            VBAT_OK_PROG_MV => 2400,
            VBAT_OK_HYST_MV => 2800
        )
        port map (
            vin_mv      => br_vin,
            iin_ua      => br_iin,
            load_ua     => br_la,
            load_aux_ua => br_lb,
            vstor_mv    => br_vstor,
            vout_mv     => br_vout,
            vout_aux_mv => br_vaux,
            vbat_ok     => br_ok,
            vbat_ok_mv  => br_okmv,
            uv          => br_uv
        );

    -- Supervisor with 200 mV of hysteresis
    sup_brown : entity work.supply_supervisor
        generic map (
            V_RISE_MV => 2000,
            V_HYST_MV => 200
        )
        port map (
            vsense_mv => br_okmv,
            pgood     => br_pgood
        );

    -- Ramp board with converter ripple
    u_ramp : entity work.harvest_supply_model
        generic map (
            TICK_PERIOD     => 10 us,
            CAP_UF          => 10.0,
            V_INIT_MV       => 2400,
            RIPPLE_MV       => 30,
            VOUT_A_MV       => 1800,
            VBAT_UV_MV      => 1000,
            VBAT_OK_PROG_MV => 1000,
            VBAT_OK_HYST_MV => 1100,
            VBAT_OV_MV      => 5000
        )
        port map (
            vin_mv      => rp_vin,
            iin_ua      => rp_iin,
            vstor_mv    => rp_vstor
        );

    -- Linear board
    u_linear : entity work.harvest_supply_model
        generic map (
            TICK_PERIOD => 10 us,
            CAP_UF      => 100.0,
            V_INIT_MV   => 2100,
            VOUT_A_MV   => 1800,
            VOUT_B_MV   => 1000,
            AUX_IS_LDO  => true,
            IQ_NA       => 0
        )
        port map (
            enable      => ln_en,
            vin_mv      => ln_vin,
            iin_ua      => ln_iin,
            load_ua     => ln_la,
            load_aux_ua => ln_lb,
            vstor_mv    => ln_vstor,
            vout_mv     => ln_vout,
            vout_aux_mv => ln_vaux,
            charging    => ln_chg,
            uv          => ln_uv
        );

    -- A: no hysteresis and no filter
    sup_a : entity work.supply_supervisor
        generic map (
            V_RISE_MV  => RAMP_VTH,
            V_HYST_MV  => 0,
            VNOISE_MV  => RAMP_NOISE,
            NOISE_SEED => RAMP_SEED
        )
        port map (
            vsense_mv => rp_vstor,
            pgood     => pg_a
        );

    -- B: hysteresis wider than ripple and noise together
    sup_b : entity work.supply_supervisor
        generic map (
            V_RISE_MV  => RAMP_VTH,
            V_HYST_MV  => 100,
            VNOISE_MV  => RAMP_NOISE,
            NOISE_SEED => RAMP_SEED
        )
        port map (
            vsense_mv => rp_vstor,
            pgood     => pg_b
        );

    -- C: filter longer than the time of the crossing
    sup_c : entity work.supply_supervisor
        generic map (
            V_RISE_MV  => RAMP_VTH,
            V_HYST_MV  => 0,
            T_ASSERT   => 3 ms,
            T_DEASSERT => 3 ms,
            VNOISE_MV  => RAMP_NOISE,
            NOISE_SEED => RAMP_SEED
        )
        port map (
            vsense_mv => rp_vstor,
            pgood     => pg_c
        );

    -- === Edge counters ===
    -- Edges of each supervisor, counted while armed
    count_edges(pg_a, ramp_arm, n_a);
    count_edges(pg_b, ramp_arm, n_b);
    count_edges(pg_c, ramp_arm, n_c);
    count_edges(br_pgood, br_arm, n_br);

    -- === Tests ===
    -- Runs every test group in order
    stim : process
        variable ok : boolean;

        -- Wait for a level, with a limit
        procedure wait_level(
            signal s : in  std_logic;
            level    : in  std_logic;
            limit    : in  time;
            ok       : out boolean) is
        begin
            if s /= level then
                wait until s = level for limit;
            end if;
            ok := s = level;
        end procedure;

        -- G-INIT: discharged board
        procedure test_discharged is
        begin
            report "G-INIT: discharged board";
            wait for 100 us;
            sb.check_true("G-INIT u_cold cold_start asserted (VSTOR = 0)", cd_cs = '1');
            sb.check_true("G-INIT u_cold vstor = 0 mV, got " & n2s(cd_vstor),
                          cd_vstor = 0);
            sb.check_true("G-INIT u_cold vbat_ok deasserted", cd_ok = '0');
            sb.check_true("G-INIT u_cold PGOOD deasserted", cd_pgood = '0');
        end procedure;

        -- G-COLD: cold start up to the storage-good flag
        procedure test_cold_start is
            variable t0     : time;
            variable t1     : time;
            variable lag_us : integer;
        begin
            report "G-COLD: cold start, boost takeover, VBAT_OK, rails, OV, ilim";

            -- The voltage is too low for cold start although the power is enough
            cd_vin <= 500;
            cd_iin <= 5000;
            wait for 5 ms;
            sb.check_true(
                "G-COLD no charge below VIN(CS) despite 2.5 mW offered, " & "vstor = " & n2s(cd_vstor) & " mV",
                cd_vstor = 0);
            sb.check_true("G-COLD charging deasserted below VIN(CS)", cd_chg = '0');

            -- Cold start begins at its minimum voltage
            t0 := now;
            cd_vin <= 600;
            wait for 100 us;
            sb.check_true("G-COLD charging asserted at VIN(CS) = 600 mV", cd_chg = '1');
            sb.check_true("G-COLD still in cold start", cd_cs = '1');

            -- Cold start ends at 1730 mV, after about 47 ms from the energy budget
            wait_level(cd_cs, '0', 120 ms, ok);
            t1 := now;
            sb.check_true("G-COLD cold start completes (VSTOR reaches VSTOR_CHGEN)", ok);
            lag_us := (t1 - t0) / 1 us;
            sb.check_true("G-COLD cold-start duration " & n2s(lag_us)
                          & " us within the 7.03 uJ / 150 uW budget [30000,60000]",
                          lag_us >= 30000 and lag_us <= 60000);
            sb.check_true(
                "G-COLD VSTOR at cold-start exit >= 1730 mV, got " & n2s(cd_vstor),
                cd_vstor >= 1730);

            -- The main charger runs until the storage-good flag rises
            wait_level(cd_ok, '1', 50 ms, ok);
            t0 := now;
            sb.check_true("G-COLD VBAT_OK asserts at the rising threshold", ok);
            sb.check_true("G-COLD VSTOR at VBAT_OK >= 2800 mV, got " & n2s(cd_vstor),
                          cd_vstor >= 2800);

            -- The flag pin follows later, through its series resistor
            wait_level(cd_pgood, '1', 5 ms, ok);
            t1 := now;
            lag_us := (t1 - t0) / 1 us;
            sb.check_true("G-COLD PGOOD follows VBAT_OK", ok);
            sb.check_true("G-COLD PGOOD lags VBAT_OK by " & n2s(lag_us)
                          & " us -- the 20 k / 10 nF flag-pin RC, expect [100,1000]",
                          lag_us >= 100 and lag_us <= 1000);
        end procedure;

        -- G-COLD: overvoltage limit, rails and current limit
        procedure test_full_storage is
        begin
            wait_level(cd_ov, '1', 50 ms, ok);
            sb.check_true("G-COLD overvoltage clamp engages at VBAT_OV", ok);
            wait for 100 us;
            sb.check_true("G-COLD charger stops under OV", cd_chg = '0');
            sb.check_true("G-COLD buck rail regulates at 3300 mV, got " & n2s(cd_vout),
                          cd_vout >= 3295 and cd_vout <= 3305);
            sb.check_true(
                "G-COLD companion rail regulates at 1000 mV, got " & n2s(cd_vaux),
                cd_vaux >= 995 and cd_vaux <= 1005);

            -- Draw more than the current limit of the rail
            cd_la <= 200000;
            wait for 30 us;
            sb.check_true("G-COLD ilim flags a 200 mA demand on a 110 mA buck",
                          cd_ilim = '1');
            cd_la <= 0;
            wait for 50 us;
            sb.check_true("G-COLD ilim clears when the demand goes away", cd_ilim = '0');
        end procedure;

        -- G-SIZE: a fixed energy drawn from two storage sizes, compared with the closed form
        procedure test_sizing is
            variable e_j     : real;
            variable c_ideal : real;
            variable c_real  : real;
        begin
            -- The smaller one must end exactly at the 1800 mV floor
            report "G-SIZE: supercap sizing";
            sz_la <= 3333;
            wait for 100 ms;
            sz_la <= 0;
            wait for 100 us;

            sb.check_true("G-SIZE energy out of storage = " & n2s(s1_estor)
                          & " uJ (documented 750 uJ)",
                          s1_estor >= 745 and s1_estor <= 755);
            sb.check_true("G-SIZE energy delivered to the load = " & n2s(s1_eload)
                          & " uJ (6.00 mW x 100 ms = 600 uJ)",
                          s1_eload >= 595 and s1_eload <= 605);
            sb.check_true("G-SIZE 1 mF ends at " & n2s(s1_vstor)
                          & " mV (closed form 2179 mV), well clear of the 1800 mV floor",
                          s1_vstor >= 2174 and s1_vstor <= 2184);
            sb.check_true("G-SIZE 500 uF ends at " & n2s(s2_vstor)
                          & " mV -- the analytic minimum lands ON the 1800 mV floor",
                          s2_vstor >= 1798 and s2_vstor <= 1808);

            -- Smallest capacitor for a floor of 1.8 V and of 2.0 V
            e_j     := 0.75e-3;
            c_ideal := 2.0 * e_j / (2.5 * 2.5 - 1.8 * 1.8);
            c_real  := 2.0 * e_j / (2.5 * 2.5 - 2.0 * 2.0);
            report "G-SIZE closed form: C_min(2.5 V -> 1.8 V) = "
                   & n2s(integer(c_ideal * 1.0e6)) & " uF; "
                   & "C_min(2.5 V -> 2.0 V, the bq25570 floor) = "
                   & n2s(integer(c_real * 1.0e6)) & " uF";
            sb.check_true("G-SIZE closed-form C_min for the documented 2.5->1.8 V "
                          & "droop is " & n2s(integer(c_ideal * 1.0e6))
                          & " uF, matching the simulated 500 uF result",
                          c_ideal >= 490.0e-6 and c_ideal <= 510.0e-6);

            -- The real chip stops at 2.0 V, so the target size must cover that floor as well
            sb.check_true("G-SIZE 1 mF still covers the bq25570's REAL floor "
                          & "(2.0 V, needing " & n2s(integer(c_real * 1.0e6))
                          & " uF) -- but at 1.5x margin, not 2x",
                          1000.0e-6 >= c_real);
        end procedure;

        -- G-BROWN: brownout and recovery
        procedure test_brownout is
        begin
            report "G-BROWN: brownout and recover";
            br_arm <= '1';
            wait for 100 us;
            sb.check_true("G-BROWN precondition: PGOOD up on a charged buffer",
                          br_pgood = '1');
            sb.check_true("G-BROWN precondition: not in undervoltage", br_uv = '0');

            -- Full load without harvest
            br_la <= 6833;
            wait_level(br_pgood, '0', 60 ms, ok);
            sb.check_true("G-BROWN PGOOD deasserts when the buffer droops", ok);
            sb.check_true("G-BROWN VBAT_OK deasserted at the falling threshold, "
                          & "vstor = " & n2s(br_vstor) & " mV (threshold 2400)",
                          br_ok = '0' and br_vstor <= 2450);

            -- Harvest returns and the load drops
            br_la  <= 3028;
            br_vin <= 2000;
            br_iin <= 10000;
            wait_level(br_pgood, '1', 80 ms, ok);
            sb.check_true("G-BROWN PGOOD re-asserts once the buffer recovers", ok);
            sb.check_true(
                "G-BROWN VSTOR back above the rising threshold, got " & n2s(br_vstor),
                br_vstor >= 2800);
            wait for 1 ms;
            sb.check_true("G-BROWN exactly 2 PGOOD edges over the cycle, got "
                          & n2s(n_br) & " -- no chatter at either crossing",
                          n_br = 2);
            br_la <= 0;
        end procedure;

        -- G-UV: load shed at undervoltage, and its hysteresis
        procedure test_undervoltage is
            variable v_hold : natural;
        begin
            report "G-UV: VBAT_UV load shed and its 15 mV rising hysteresis";
            br_vin <= 0;
            br_iin <= 0;
            br_la  <= 6833;

            -- Above the threshold the rail is still up
            wait until br_vstor <= 2150 for 60 ms;
            sb.check_true("G-UV at " & n2s(br_vstor) & " mV (above VBAT_UV = 1950) "
                          & "the rails are still up and UV is clear, vout = "
                          & n2s(br_vout) & " mV",
                          br_uv = '0' and br_vout >= 1795 and br_vout <= 1805);

            -- Undervoltage switches the rail off
            wait_level(br_uv, '1', 40 ms, ok);
            sb.check_true("G-UV undervoltage asserts on the way down", ok);
            sb.check_true("G-UV UV asserted at " & n2s(br_vstor)
                          & " mV -- the internally-set 1950 mV threshold, "
                          & "expect [1900,1965]",
                          br_vstor >= 1900 and br_vstor <= 1965);
            sb.check_true(
                "G-UV rail A is shed at UV, vout = " & n2s(br_vout) & " mV",
                br_vout = 0);

            -- With the load still requested, the storage voltage must stop falling
            v_hold := br_vstor;
            wait for 5 ms;
            sb.check_true("G-UV the shed really removes the load: VSTOR held at "
                          & n2s(br_vstor) & " mV across 5 ms of continued 12.3 mW "
                          & "demand (was " & n2s(v_hold) & " mV)",
                          br_vstor >= v_hold - 2 and br_vstor <= v_hold);

            -- The flag clears only above the threshold plus its hysteresis
            br_la  <= 0;
            br_vin <= 2000;
            br_iin <= 10000;
            wait_level(br_uv, '0', 40 ms, ok);
            sb.check_true("G-UV undervoltage clears once the harvester returns", ok);
            sb.check_true("G-UV UV released at " & n2s(br_vstor)
                          & " mV -- above the 1950 mV falling threshold by the "
                          & "15 mV internal hysteresis, expect [1963,1980]",
                          br_vstor >= 1963 and br_vstor <= 1980);
            wait until br_vstor >= 2100 for 40 ms;
            sb.check_true(
                "G-UV rail A regulates again, vout = " & n2s(br_vout) & " mV",
                br_vout >= 1795 and br_vout <= 1805);
            br_vin <= 0;
            br_iin <= 0;
        end procedure;

        -- G-RAMP: slow ramp through the threshold, with ripple
        procedure test_slow_ramp is
        begin
            -- All three supervisors see the same noise
            report "G-RAMP: slow ramp through the PGOOD threshold";
            ramp_arm <= '1';
            wait for 100 us;
            sb.check_true("G-RAMP precondition: all three supervisors start low",
                          pg_a = '0' and pg_b = '0' and pg_c = '0');
            sb.check_true("G-RAMP precondition: node starts below the threshold, "
                          & n2s(rp_vstor) & " mV < " & n2s(RAMP_VTH),
                          rp_vstor < RAMP_VTH);

            rp_vin <= 1000;
            rp_iin <= 800;
            wait for 25 ms;
            rp_vin <= 0;
            rp_iin <= 0;
            wait for 100 us;

            report "G-RAMP edge counts: A(no hyst, no filter) = " & n2s(n_a)
                   & "  B(hyst 100 mV) = " & n2s(n_b)
                   & "  C(de-glitch 3 ms) = " & n2s(n_c);

            sb.check_true(
                "G-RAMP node crossed the threshold, ended at " & n2s(rp_vstor) & " mV",
                rp_vstor > RAMP_VTH + 100);
            sb.check_true("G-RAMP A CHATTERS: " & n2s(n_a)
                          & " PGOOD edges with zero hysteresis and no filter",
                          n_a >= 10);
            sb.check_true(
                "G-RAMP B is CLEAN: " & n2s(n_b) & " edge with 100 mV of hysteresis",
                n_b = 1);
            sb.check_true(
                "G-RAMP C is CLEAN: " & n2s(n_c) & " edge with a 3 ms de-glitch",
                n_c = 1);
            sb.check_true("G-RAMP all three end asserted",
                          pg_a = '1' and pg_b = '1' and pg_c = '1');
        end procedure;

        -- G-OV: overvoltage stops the charger until the voltage has fallen by the hysteresis
        procedure test_overvoltage_release is
            constant OV_SET_MV     : natural := 4200;
            constant OV_RELEASE_MV : natural := 4176;
            constant MID_BAND_MV   : natural := 4188;
            constant TOL_MV        : natural := 2;
        begin
            report "G-OV: overvoltage hysteresis";

            -- A small load lets the full storage fall and rise in turn
            cd_la <= 100;
            wait_level(cd_ov, '0', 20 ms, ok);
            wait_level(cd_ov, '1', 20 ms, ok);
            sb.check_true("G-OV overvoltage asserts at " & n2s(cd_vstor) & " mV",
                          ok and abs (cd_vstor - OV_SET_MV) <= TOL_MV);

            -- Falling inside the band, the charger stays off
            wait until cd_vstor <= MID_BAND_MV for 20 ms;
            sb.check_true("G-OV charger still off on the way down at " & n2s(cd_vstor) & " mV",
                          cd_ov = '1' and cd_chg = '0' and abs (cd_vstor - MID_BAND_MV) <= TOL_MV);

            -- The charger starts again at the release threshold
            wait_level(cd_ov, '0', 20 ms, ok);
            sb.check_true("G-OV overvoltage releases at " & n2s(cd_vstor) & " mV",
                          ok and abs (cd_vstor - OV_RELEASE_MV) <= TOL_MV);
            sb.check_true("G-OV charger resumes at the release", cd_chg = '1');

            -- Rising inside the band, the charger stays on
            wait until cd_vstor >= MID_BAND_MV for 20 ms;
            sb.check_true("G-OV charger still on on the way up at " & n2s(cd_vstor) & " mV",
                          cd_ov = '0' and cd_chg = '1' and abs (cd_vstor - MID_BAND_MV) <= TOL_MV);
            cd_la <= 0;
        end procedure;

        -- G-SHED: undervoltage removes the load of rail B too, until the voltage has recovered
        procedure test_load_shed is
            constant UV_SET_MV     : natural := 1950;
            constant UV_RELEASE_MV : natural := 1965;
            constant MID_BAND_MV   : natural := 1957;
            constant VOUT_B_MV     : natural := 1000;
            constant TOL_MV        : natural := 2;
            variable v_hold : natural;
        begin
            report "G-SHED: load shed of both rails";
            br_lb <= 10000;
            wait for 100 us;
            sb.check_true("G-SHED rail B is up under load, " & n2s(br_vaux) & " mV",
                          br_uv = '0' and br_vaux = VOUT_B_MV);

            -- Both rails go off at the threshold, and the storage voltage stops falling
            wait_level(br_uv, '1', 40 ms, ok);
            sb.check_true("G-SHED undervoltage asserts at " & n2s(br_vstor) & " mV",
                          ok and abs (br_vstor - UV_SET_MV) <= TOL_MV);
            sb.check_true("G-SHED both rails are off", br_vout = 0 and br_vaux = 0);
            v_hold := br_vstor;
            wait for 5 ms;
            sb.check_true("G-SHED storage held at " & n2s(br_vstor) & " mV with the load requested",
                          br_vstor = v_hold);

            -- Rising inside the hysteresis band, the rails stay off
            br_vin <= 2000;
            br_iin <= 10000;
            wait until br_vstor >= MID_BAND_MV for 20 ms;
            sb.check_true("G-SHED rails still off on the way up at " & n2s(br_vstor) & " mV",
                          br_uv = '1' and br_vout = 0 and br_vaux = 0
                          and abs (br_vstor - MID_BAND_MV) <= TOL_MV);

            -- Rail B returns at the release threshold
            wait_level(br_uv, '0', 20 ms, ok);
            sb.check_true("G-SHED undervoltage releases at " & n2s(br_vstor) & " mV",
                          ok and abs (br_vstor - UV_RELEASE_MV) <= TOL_MV);
            sb.check_true("G-SHED rail B is back, " & n2s(br_vaux) & " mV", br_vaux = VOUT_B_MV);
            br_lb  <= 0;
            br_vin <= 0;
            br_iin <= 0;
        end procedure;

        -- G-EN: a disabled chip neither charges nor supplies rail A
        procedure test_enable is
            constant VOUT_A_MV : natural := 1800;
            variable v_hold : natural;
        begin
            report "G-EN: chip enable";
            ln_vin <= 2000;
            ln_iin <= 10000;
            ln_la  <= 5000;
            wait for 100 us;
            sb.check_true("G-EN enabled: charging, rail A at " & n2s(ln_vout) & " mV",
                          ln_chg = '1' and ln_vout = VOUT_A_MV);

            -- With harvest and load still there, the storage voltage must not move
            ln_en <= '0';
            wait for 100 us;
            sb.check_true("G-EN disabled: no charging, rail A at " & n2s(ln_vout) & " mV",
                          ln_chg = '0' and ln_vout = 0);
            v_hold := ln_vstor;
            wait for 5 ms;
            sb.check_true("G-EN disabled: storage held at " & n2s(ln_vstor) & " mV",
                          ln_vstor = v_hold);

            -- Enabled again
            ln_en <= '1';
            wait for 100 us;
            sb.check_true("G-EN enabled again: rail A at " & n2s(ln_vout) & " mV",
                          ln_chg = '1' and ln_vout = VOUT_A_MV);
            ln_vin <= 0;
            ln_iin <= 0;
            ln_la  <= 0;
            wait for 100 us;
        end procedure;

        -- G-LDO: a linear rail B takes its load current from storage until undervoltage
        procedure test_linear_shed is
            constant DROP_MV : natural := 50;
            constant TOL_MV  : natural := 2;
            variable v_hold : natural;
        begin
            report "G-LDO: load shed of a linear rail B";
            v_hold := ln_vstor;
            ln_lb  <= 5000;
            wait for 1 ms;
            sb.check_true("G-LDO storage falls by the load current, " & n2s(v_hold - ln_vstor) & " mV",
                          abs (v_hold - ln_vstor - DROP_MV) <= TOL_MV);

            -- The load is still requested, but nothing may be drawn
            wait_level(ln_uv, '1', 20 ms, ok);
            sb.check_true("G-LDO rail B is off at undervoltage", ok and ln_vaux = 0);
            v_hold := ln_vstor;
            wait for 5 ms;
            sb.check_true("G-LDO storage held at " & n2s(ln_vstor) & " mV with the load requested",
                          ln_vstor = v_hold);
            ln_lb <= 0;
        end procedure;

        -- G-NEG: negative control, which must fail
        procedure test_negative_control is
        begin
            report "G-NEG: negative control (this failure is EXPECTED)";
            if NEGCTRL then
                sb.check_true(
                    "G-NEG (EXPECTED FAILURE) 1 mF ends at 9999 mV, got " & n2s(s1_vstor),
                    s1_vstor = 9999);
            end if;
        end procedure;

    begin
        test_discharged;
        test_cold_start;
        test_full_storage;
        test_sizing;
        test_brownout;
        test_undervoltage;
        test_slow_ramp;
        test_overvoltage_release;
        test_load_shed;
        test_enable;
        test_linear_shed;
        test_negative_control;

        -- Only the negative control may fail
        sb.finish("HARVEST_SUPPLY_MODEL_TB", boolean'pos(NEGCTRL), "ALL TESTS PASSED, ALL CHECKS PASSED");
        wait;
    end process stim;

end architecture tb;
