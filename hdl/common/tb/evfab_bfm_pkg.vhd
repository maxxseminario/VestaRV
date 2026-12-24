-- VestaRV: helpers and shadow model for the event fabric testbench
-- The shadow model works only from what the bench drives, never from inside the design
-- Call evfab_shadow_tick once a clock, after the rising edge, with the inputs held then

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package evfab_bfm_pkg is

    -- === Register map ===
    -- Register slots
    constant EVFAB_SLOT_CR       : natural := 0;
    constant EVFAB_SLOT_SR       : natural := 1;
    constant EVFAB_SLOT_IE       : natural := 2;
    constant EVFAB_SLOT_CAP      : natural := 3;
    constant EVFAB_SLOT_CHEN     : natural := 4;
    constant EVFAB_SLOT_CHENSET  : natural := 5;
    constant EVFAB_SLOT_CHENCLR  : natural := 6;
    -- Writes that start a channel, and flags cleared by writing ones
    constant EVFAB_SLOT_CHTRIG   : natural := 7;
    constant EVFAB_SLOT_FIRED    : natural := 8;
    constant EVFAB_SLOT_OVR      : natural := 9;
    constant EVFAB_SLOT_EVSTAT   : natural := 10;
    constant EVFAB_SLOT_EVTRIG   : natural := 11;
    -- Reserved, read 0
    constant EVFAB_SLOT_RSVD12   : natural := 12;
    constant EVFAB_SLOT_RSVD13   : natural := 13;
    constant EVFAB_SLOT_RSVD14   : natural := 14;
    constant EVFAB_SLOT_GPIOMASK : natural := 15;
    constant EVFAB_SLOT_CH0CFG   : natural := 16;
    -- Channel slots in the map; those without a channel read 0
    constant EVFAB_CHCFG_SLOTS   : natural := 16;

    -- Slot of a channel setting
    function evfab_slot_ch(n : natural) return natural;

    -- Control bit
    constant EVFAB_CR_EN : natural := 0;

    -- Status bits
    constant EVFAB_SR_FIREDIF : natural := 0;
    constant EVFAB_SR_OVRIF   : natural := 1;

    -- Lowest bits of the capability fields
    constant EVFAB_CAP_NCH_LO   : natural := 0;
    constant EVFAB_CAP_NEV_LO   : natural := 8;
    constant EVFAB_CAP_NTASK_LO : natural := 16;
    constant EVFAB_CAP_VER_LO   : natural := 24;

    -- Bits of a channel setting; the enable bit is a read-only copy
    constant EVFAB_CHCFG_EVSEL_LO   : natural := 0;
    constant EVFAB_CHCFG_TASKSEL_LO : natural := 8;
    constant EVFAB_CHCFG_ENR        : natural := 31;

    -- === Fabric shape ===
    -- Channels, events and tasks
    constant EVFAB_N_CH        : natural := 8;
    constant EVFAB_N_EV        : natural := 16;
    constant EVFAB_N_TASK      : natural := 10;
    constant EVFAB_EV_GPIO_IDX : natural := 15;
    constant EVFAB_VER         : natural := 1;

    -- Expected capability word
    constant EVFAB_CAP_EXPECT : std_logic_vector(31 downto 0) := x"010A1008";

    -- Events that signal by toggle, and by level
    constant EVFAB_MODE_TGL : std_logic_vector(31 downto 0) := x"00000370";
    constant EVFAB_MODE_LVL : std_logic_vector(31 downto 0) := x"00002000";

    -- Whether an event line is a toggle or a level line
    function evfab_ev_is_tgl(e : natural) return boolean;
    function evfab_ev_is_lvl(e : natural) return boolean;

    -- === Bus helpers ===
    -- Longest register poll
    constant EVFAB_POLL_GUARD : natural := 20000;
    -- Longest wait for a task pulse, in clocks
    constant EVFAB_PULSE_GUARD : natural := 4096;

    -- Channel setting word
    function evfab_mk_cfg(
        evsel   : natural range 0 to 31;
        tasksel : natural range 0 to 15)
        return std_logic_vector;

    -- Waits until the effect of a write can be read
    procedure evfab_settle(signal clk : in std_logic);

    -- Polls one register bit until it has the expected value
    procedure evfab_wait_reg_bit(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        slot             : in    natural;
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean);

    -- Waits for a task pulse and counts the clocks it took
    procedure evfab_wait_task_pulse(
        signal clk : in  std_logic;
        signal tp  : in  std_logic_vector;
        idx        : in  natural;
        max_cyc    : in  natural;
        cyc_taken  : out natural;
        done_ok    : out boolean);

    -- === Shadow model ===

    -- Input stage of one event; raw_prev is a lag of the call rule, not a real flop
    type evfab_fe_t is record
        raw_prev : std_logic;
        s1       : std_logic;
        s2       : std_logic;
        prv      : std_logic;
    end record;
    constant EVFAB_FE_ZERO : evfab_fe_t := (
        raw_prev => '0',
        s1       => '0',
        s2       => '0',
        prv      => '0'
    );

    type evfab_ev_fe_arr_t is array (0 to EVFAB_N_EV - 1) of evfab_fe_t;
    type evfab_gp_fe_arr_t is array (0 to 7) of evfab_fe_t;

    -- Setting of one channel
    type evfab_ch_cfg_t is record
        evsel   : natural range 0 to 31;
        tasksel : natural range 0 to 15;
    end record;

    -- A channel config with every field zero
    constant EVFAB_CH_CFG_ZERO : evfab_ch_cfg_t := (
        evsel   => 0,
        tasksel => 0
    );
    type evfab_ch_cfg_arr_t is array (0 to EVFAB_N_CH - 1) of evfab_ch_cfg_t;

    -- Channels that hit each task in the same clock
    type evfab_taskcnt_arr_t is array (0 to EVFAB_N_TASK - 1) of natural;

    -- Settings, input stages and sticky flags of the whole fabric
    type evfab_shadow_t is record
        cr_en     : std_logic;
        chen      : std_logic_vector(EVFAB_N_CH - 1 downto 0);
        cfg       : evfab_ch_cfg_arr_t;
        gpiomask  : std_logic_vector(7 downto 0);
        ev_fe     : evfab_ev_fe_arr_t;
        gp_fe     : evfab_gp_fe_arr_t;
        fired     : std_logic_vector(EVFAB_N_CH - 1 downto 0);
        ovr       : std_logic_vector(EVFAB_N_CH - 1 downto 0);
        evstat    : std_logic_vector(EVFAB_N_EV - 1 downto 0);
        -- Output register
        pend_task : std_logic_vector(EVFAB_N_TASK - 1 downto 0);
    end record;

    -- Shadow counterparts of reset and the register writes
    procedure evfab_shadow_reset(variable sh : inout evfab_shadow_t);

    procedure evfab_shadow_set_cr_en(
        variable sh : inout evfab_shadow_t;
        val         : in    std_logic);

    procedure evfab_shadow_set_chen(
        variable sh : inout evfab_shadow_t;
        val         : in    std_logic_vector(EVFAB_N_CH - 1 downto 0));

    procedure evfab_shadow_set_cfg(
        variable sh : inout evfab_shadow_t;
        ch          : in    natural;
        evsel       : in    natural;
        tasksel     : in    natural);

    procedure evfab_shadow_set_gpiomask(
        variable sh : inout evfab_shadow_t;
        val         : in    std_logic_vector(7 downto 0));

    -- One clock: returns the expected task pulses and updates the sticky flags
    procedure evfab_shadow_tick(
        variable sh    : inout evfab_shadow_t;
        ev_in          : in    std_logic_vector(EVFAB_N_EV - 1 downto 0);
        gpio0_evin     : in    std_logic_vector(7 downto 0);
        task_busy      : in    std_logic_vector(EVFAB_N_TASK - 1 downto 0);
        task_pulse_exp : out   std_logic_vector(EVFAB_N_TASK - 1 downto 0));

end package evfab_bfm_pkg;


package body evfab_bfm_pkg is

    -- === Package body ===
    function evfab_slot_ch(n : natural) return natural is
    begin
        return EVFAB_SLOT_CH0CFG + n;
    end function;

    function evfab_ev_is_tgl(e : natural) return boolean is
    begin
        return EVFAB_MODE_TGL(e) = '1';
    end function;

    function evfab_ev_is_lvl(e : natural) return boolean is
    begin
        return EVFAB_MODE_LVL(e) = '1';
    end function;

    function evfab_mk_cfg(
        evsel   : natural range 0 to 31;
        tasksel : natural range 0 to 15)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(EVFAB_CHCFG_EVSEL_LO + 4 downto EVFAB_CHCFG_EVSEL_LO) :=
            std_logic_vector(to_unsigned(evsel, 5));
        v(EVFAB_CHCFG_TASKSEL_LO + 3 downto EVFAB_CHCFG_TASKSEL_LO) :=
            std_logic_vector(to_unsigned(tasksel, 4));
        return v;
    end function;

    procedure evfab_settle(signal clk : in std_logic) is
    begin
        for i in 1 to 4 loop
            wait until clk = '1';
        end loop;
    end procedure;

    procedure evfab_wait_reg_bit(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        slot             : in    natural;
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, slot, s);
            if to_X01(s(bit_idx)) = exp_val then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > EVFAB_POLL_GUARD;
        end loop;
    end procedure;

    procedure evfab_wait_task_pulse(
        signal clk : in  std_logic;
        signal tp  : in  std_logic_vector;
        idx        : in  natural;
        max_cyc    : in  natural;
        cyc_taken  : out natural;
        done_ok    : out boolean) is
    begin
        done_ok   := false;
        cyc_taken := 0;
        for i in 1 to max_cyc loop
            wait until clk = '1';
            cyc_taken := i;
            if to_X01(tp(idx)) = '1' then
                done_ok := true;
                exit;
            end if;
        end loop;
    end procedure;

    -- Reset state of the shadow model
    procedure evfab_shadow_reset(variable sh : inout evfab_shadow_t) is
    begin
        sh.cr_en     := '0';
        sh.chen      := (others => '0');
        sh.gpiomask  := (others => '0');
        sh.fired     := (others => '0');
        sh.ovr       := (others => '0');
        sh.evstat    := (others => '0');
        sh.pend_task := (others => '0');
        for e in 0 to EVFAB_N_EV - 1 loop
            sh.ev_fe(e) := EVFAB_FE_ZERO;
        end loop;
        for g in 0 to 7 loop
            sh.gp_fe(g) := EVFAB_FE_ZERO;
        end loop;
        for n in 0 to EVFAB_N_CH - 1 loop
            sh.cfg(n) := EVFAB_CH_CFG_ZERO;
        end loop;
    end procedure;

    procedure evfab_shadow_set_cr_en(
        variable sh : inout evfab_shadow_t;
        val         : in    std_logic) is
    begin
        sh.cr_en := val;
    end procedure;

    procedure evfab_shadow_set_chen(
        variable sh : inout evfab_shadow_t;
        val         : in    std_logic_vector(EVFAB_N_CH - 1 downto 0)) is
    begin
        sh.chen := val;
    end procedure;

    procedure evfab_shadow_set_cfg(
        variable sh : inout evfab_shadow_t;
        ch          : in    natural;
        evsel       : in    natural;
        tasksel     : in    natural) is
    begin
        sh.cfg(ch).evsel   := evsel;
        sh.cfg(ch).tasksel := tasksel;
    end procedure;

    procedure evfab_shadow_set_gpiomask(
        variable sh : inout evfab_shadow_t;
        val         : in    std_logic_vector(7 downto 0)) is
    begin
        sh.gpiomask := val;
    end procedure;

    procedure evfab_shadow_tick(
        variable sh    : inout evfab_shadow_t;
        ev_in          : in    std_logic_vector(EVFAB_N_EV - 1 downto 0);
        gpio0_evin     : in    std_logic_vector(7 downto 0);
        task_busy      : in    std_logic_vector(EVFAB_N_TASK - 1 downto 0);
        task_pulse_exp : out   std_logic_vector(EVFAB_N_TASK - 1 downto 0)) is
        variable ev_front : std_logic_vector(EVFAB_N_EV - 1 downto 0) := (others => '0');
        variable gp_front : std_logic_vector(7 downto 0)              := (others => '0');
        variable gp15     : std_logic;
        variable ch_fire  : std_logic_vector(EVFAB_N_CH - 1 downto 0) := (others => '0');
        variable ev_hit   : std_logic;
        variable task_hit : std_logic_vector(EVFAB_N_TASK - 1 downto 0) := (others => '0');
        variable cnt      : evfab_taskcnt_arr_t := (others => 0);
        variable ovr_this : std_logic_vector(EVFAB_N_CH - 1 downto 0) := (others => '0');
        variable ns1      : std_logic;
        variable ns2      : std_logic;
        variable nprv     : std_logic;
    begin
        -- Input stages of the events
        for e in 0 to EVFAB_N_EV - 1 loop
            ns1  := sh.ev_fe(e).raw_prev;
            ns2  := sh.ev_fe(e).s1;
            nprv := sh.ev_fe(e).s2;
            if evfab_ev_is_tgl(e) then
                ev_front(e) := ns2 xor nprv;
            elsif evfab_ev_is_lvl(e) then
                ev_front(e) := ns2 and (not nprv);
            else
                -- Pulse events pass straight through
                ev_front(e) := ev_in(e);
            end if;
            sh.ev_fe(e).s1       := ns1;
            sh.ev_fe(e).s2       := ns2;
            sh.ev_fe(e).prv      := nprv;
            sh.ev_fe(e).raw_prev := ev_in(e);
        end loop;

        -- GPIO edges, masked and joined into the last event
        gp15 := '0';
        for g in 0 to 7 loop
            ns1  := sh.gp_fe(g).raw_prev;
            ns2  := sh.gp_fe(g).s1;
            nprv := sh.gp_fe(g).s2;
            gp_front(g) := (ns2 and (not nprv)) and sh.gpiomask(g);
            gp15 := gp15 or gp_front(g);
            sh.gp_fe(g).s1       := ns1;
            sh.gp_fe(g).s2       := ns2;
            sh.gp_fe(g).prv      := nprv;
            sh.gp_fe(g).raw_prev := gpio0_evin(g);
        end loop;
        ev_front(EVFAB_EV_GPIO_IDX) := gp15;

        -- Channels whose event fired
        for n in 0 to EVFAB_N_CH - 1 loop
            ev_hit := '0';
            for e in 0 to EVFAB_N_EV - 1 loop
                if sh.cfg(n).evsel = e then
                    ev_hit := ev_hit or ev_front(e);
                end if;
            end loop;
            ch_fire(n) := (sh.cr_en and sh.chen(n)) and ev_hit;
        end loop;

        -- Tasks hit, and how many channels hit each
        for t in 0 to EVFAB_N_TASK - 1 loop
            cnt(t) := 0;
            for n in 0 to EVFAB_N_CH - 1 loop
                if ch_fire(n) = '1' and sh.cfg(n).tasksel = t then
                    cnt(t) := cnt(t) + 1;
                end if;
            end loop;
            if cnt(t) > 0 then
                task_hit(t) := '1';
            else
                task_hit(t) := '0';
            end if;
        end loop;

        -- Overrun: the task is busy, or two channels hit it at once
        for n in 0 to EVFAB_N_CH - 1 loop
            if ch_fire(n) = '1' and sh.cfg(n).tasksel < EVFAB_N_TASK then
                if task_busy(sh.cfg(n).tasksel) = '1' or cnt(sh.cfg(n).tasksel) >= 2 then
                    ovr_this(n) := '1';
                end if;
            end if;
        end loop;

        -- Output register: a hit shows at the next call
        task_pulse_exp := sh.pend_task;
        sh.pend_task    := task_hit;

        -- Sticky flags; clearing them is checked on the design itself
        sh.fired  := sh.fired or ch_fire;
        sh.ovr    := sh.ovr or ovr_this;
        sh.evstat := sh.evstat or ev_front;
    end procedure;

end package body evfab_bfm_pkg;