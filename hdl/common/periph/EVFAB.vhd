-- VestaRV: event and trigger fabric
-- N_CH channels each route one of N_EV events to one of N_TASK task pulses, with fired, overrun and event sticky flags.
-- EnMemPeriph and WEn are active-low.
-- The fabric runs on the free-running clk and the registers on ClkMem, a gated copy of the same clock.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.evfab_regs_pkg.all;

entity EVFAB is
    generic (
        -- Number of channels, events and tasks
        N_CH        : natural := 8;
        N_EV        : natural := 16;
        N_TASK      : natural := 10;

        -- Kind of each event input
        EV_GPIO_IDX : natural := 15;
        EV_MODE_TGL : std_logic_vector(31 downto 0) := X"00000370";
        EV_MODE_LVL : std_logic_vector(31 downto 0) := X"00002000";

        -- Version shown in the capability register
        VER         : natural := 1
    );
    port (
        -- Clock, reset and interrupt
        clk         : in  std_logic;
        resetn      : in  std_logic;
        irq_evfab   : out std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Event inputs
        ev_in       : in  std_logic_vector(N_EV-1 downto 0)   := (others => '0');
        gpio0_evin  : in  std_logic_vector(7 downto 0)        := (others => '0');

        -- Tasks
        task_busy   : in  std_logic_vector(N_TASK-1 downto 0) := (others => '0');
        task_pulse  : out std_logic_vector(N_TASK-1 downto 0)
    );
end EVFAB;

architecture behavioral of EVFAB is

    -- === Constants and types ===
    -- Selector widths and configuration slots
    constant EVSEL_W     : natural := 5;
    constant TASKSEL_W   : natural := 4;
    constant CHCFG_SLOTS : natural := 16;

    -- Capability register
    constant CAP_CONST : std_logic_vector(31 downto 0) :=
        uint2slv(VER, 8) & uint2slv(N_TASK, 8) & uint2slv(N_EV, 8) & uint2slv(N_CH, 8);

    -- Event and task choice of each channel
    type evsel_arr_t   is array (0 to N_CH-1) of std_logic_vector(EVSEL_W-1   downto 0);
    type tasksel_arr_t is array (0 to N_CH-1) of std_logic_vector(TASKSEL_W-1 downto 0);

    -- === Signal declarations ===
    -- Register fields
    signal cr_en       : std_logic;
    signal chen        : std_logic_vector(N_CH-1 downto 0);
    signal gpiomask    : std_logic_vector(7 downto 0);
    signal cfg_evsel   : evsel_arr_t;
    signal cfg_tasksel : tasksel_arr_t;

    -- Register file
    signal regs_q   : reg_arr_t;
    signal hw_rd_s  : reg_arr_t;
    signal hw_set_s : reg_arr_t;
    signal hw_clr_s : reg_arr_t;
    signal wrh_s    : std_logic_vector(0 to NWORDS-1);
    signal wr_inh   : std_logic_vector(0 to NWORDS-1);
    signal set_word : word;
    signal clr_word : word;

    -- Enable bits that the set and clear registers change
    constant HWALIAS_EVF : reg_arr_t := (
        SLOT_CHEN => IMPL(SLOT_CHEN),
        others    => (others => '0')
    );

    -- Words written whole, whatever the byte enables
    constant WIDEWR_EVF : std_logic_vector(0 to NWORDS-1) := (others => '1');

    -- Trigger registers read as zero
    constant RDTHRU_EVF : std_logic_vector(0 to NWORDS-1) := (
        SLOT_CHTRIG => '1',
        SLOT_EVTRIG => '1',
        others      => '0'
    );

    -- Bus write seen by the fabric clock
    signal bus_wr_lvl  : std_logic;
    signal wr_s2       : std_logic;
    signal wr_prev     : std_logic;
    signal wr_pulse    : std_logic;
    signal bus_wdata_q : word;
    signal bus_slot_q  : std_logic_vector(7 downto 2);

    -- Actions of a bus write
    signal act_chtrig   : std_logic;
    signal act_evtrig   : std_logic;
    signal act_fired    : std_logic;
    signal act_ovr      : std_logic;
    signal act_evstat   : std_logic;
    signal chtrig_pulse : std_logic_vector(N_CH-1 downto 0);
    signal clr_fired    : std_logic_vector(N_CH-1 downto 0);
    signal clr_ovr      : std_logic_vector(N_CH-1 downto 0);
    signal ev_inject    : std_logic_vector(N_EV-1 downto 0);
    signal clr_evstat   : std_logic_vector(N_EV-1 downto 0);

    -- Event inputs after synchronizing and edge detection
    signal ev_s2     : std_logic_vector(N_EV-1 downto 0);
    signal ev_prev   : std_logic_vector(N_EV-1 downto 0);
    signal ev_front  : std_logic_vector(N_EV-1 downto 0);
    signal ev_eff    : std_logic_vector(N_EV-1 downto 0);
    signal gp_s2     : std_logic_vector(7 downto 0);
    signal gp_prev   : std_logic_vector(7 downto 0);
    signal gp_masked : std_logic_vector(7 downto 0);

    -- Channel results and sticky flags
    signal ch_fire  : std_logic_vector(N_CH-1 downto 0);
    signal ovr_set  : std_logic_vector(N_CH-1 downto 0);
    signal fired    : std_logic_vector(N_CH-1 downto 0);
    signal ovr      : std_logic_vector(N_CH-1 downto 0);
    signal task_hit : std_logic_vector(N_TASK-1 downto 0);
    signal evstat   : std_logic_vector(N_EV-1 downto 0);

begin

    -- === Registers ===
    -- Interrupt is not used
    irq_evfab <= '0';

    assert N_CH = 8 and N_EV = 16
        report "EVFAB: the register description (hdl/common/regs/rdl/evfab.rdl) is the "
             & "8-channel, 16-event elaboration; N_CH must be 8 and N_EV 16"
        severity failure;

    -- Register file
    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NWORDS,
            RSTVAL      => RSTVAL,
            IMPL        => IMPL,
            W1C         => W1C,
            WOSET       => WOSET,
            WOT         => WOT,
            PULSE       => PULSE,
            RCLR        => RCLR,
            HWOWN       => HWOWN,
            HWALIAS     => HWALIAS_EVF,
            RDTHRU      => RDTHRU_EVF,
            WIDEWR      => WIDEWR_EVF,
            STROBE_HOLD => false
        )
        port map (
            ClkMem      => ClkMem,
            resetn      => resetn,
            EnMemPeriph => EnMemPeriph,
            WEn         => WEn,
            MABPart     => MABPart,
            wdata       => wdata,
            rdata_out   => rdata_out,
            regs        => regs_q,
            wr_inhibit  => wr_inh,
            hw_rd       => hw_rd_s,
            hw_set      => hw_set_s,
            hw_clr      => hw_clr_s,
            wr_hit      => wrh_s
        );

    -- Writes count only when they include the lowest byte
    wr_inh <= (others => WEn(0));

    -- Register fields
    cr_en    <= regs_q(SLOT_CR)(EVFEN_LSB);
    chen     <= regs_q(SLOT_CHEN)(N_CH-1 downto 0);
    gpiomask <= regs_q(SLOT_GPIOMASK)(EVFNCH_MSB downto EVFNCH_LSB);

    -- Event and task choice of each channel
    gen_cfg : for n in 0 to N_CH-1 generate
        cfg_evsel(n)   <= regs_q(SLOT_CH0CFG + n)(EVSEL_W-1 downto 0);
        cfg_tasksel(n) <= regs_q(SLOT_CH0CFG + n)(8+TASKSEL_W-1 downto 8);
    end generate;

    -- Status read values
    hw_rd_s(0 to SLOT_CH0CFG - 1) <= (
        SLOT_SR      => (EVFFIREDIF_LSB => or_reduct(fired), EVFOVRIF_LSB => or_reduct(ovr), others => '0'),
        SLOT_CAP     => CAP_CONST,
        SLOT_CHENSET => pad(chen),
        SLOT_CHENCLR => pad(chen),
        SLOT_FIRED   => pad(fired),
        SLOT_OVR     => pad(ovr),
        SLOT_EVSTAT  => pad(evstat),
        others       => (others => '0')
    );

    -- Channel enable, shown in each configuration register
    gen_cfg_rd : for n in 0 to CHCFG_SLOTS-1 generate
        live : if n < N_CH generate
            hw_rd_s(SLOT_CH0CFG + n) <= (
                31     => chen(n),
                others => '0'
            );
        end generate live;
        dead : if n >= N_CH generate
            hw_rd_s(SLOT_CH0CFG + n) <= (others => '0');
        end generate dead;
    end generate;

    -- Set and clear registers of the channel enables
    set_word <= wdata and IMPL(SLOT_CHEN)
                when wrh_s(SLOT_CHENSET) = '1' else (others => '0');
    clr_word <= wdata and IMPL(SLOT_CHEN)
                when wrh_s(SLOT_CHENCLR) = '1' else (others => '0');

    hw_set_s <= (
        SLOT_CHEN => set_word,
        others    => (others => '0')
    );
    hw_clr_s <= (
        SLOT_CHEN => clr_word,
        others    => (others => '0')
    );

    -- === Bus actions ===
    -- High during a bus write
    bus_wr_lvl <= '1' when EnMemPeriph = '0' and WEn(0) = '0' else '0';

    -- Holds the write data and address for the fabric clock
    action_path : process(resetn, clk)
    begin
        if resetn = '0' then
            bus_wdata_q <= (others => '0');
            bus_slot_q  <= (others => '0');
            wr_prev     <= '0';
        elsif rising_edge(clk) then
            if bus_wr_lvl = '1' then
                bus_wdata_q <= wdata;
                bus_slot_q  <= MABPart;
            end if;
            wr_prev <= wr_s2;
        end if;
    end process action_path;

    -- Brings the write level to the fabric clock
    u_sync_bus_wr_lvl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => bus_wr_lvl,
            q(0)   => wr_s2
        );

    -- One pulse per bus write
    wr_pulse <= wr_s2 and not wr_prev;

    -- Register that the write goes to
    act_chtrig <= wr_pulse when bus_slot_q = uint2slv(SLOT_CHTRIG, 6) else '0';
    act_fired  <= wr_pulse when bus_slot_q = uint2slv(SLOT_FIRED, 6) else '0';
    act_ovr    <= wr_pulse when bus_slot_q = uint2slv(SLOT_OVR, 6) else '0';
    act_evstat <= wr_pulse when bus_slot_q = uint2slv(SLOT_EVSTAT, 6) else '0';
    act_evtrig <= wr_pulse when bus_slot_q = uint2slv(SLOT_EVTRIG, 6) else '0';

    -- Software triggers and flag clears of each channel
    gen_act_ch : for n in 0 to N_CH-1 generate
        chtrig_pulse(n) <= act_chtrig and bus_wdata_q(n);
        clr_fired(n)    <= act_fired  and bus_wdata_q(n);
        clr_ovr(n)      <= act_ovr    and bus_wdata_q(n);
    end generate gen_act_ch;

    -- Software events and event flag clears
    gen_act_ev : for e in 0 to N_EV-1 generate
        ev_inject(e)  <= act_evtrig and bus_wdata_q(e);
        clr_evstat(e) <= act_evstat and bus_wdata_q(e);
    end generate gen_act_ev;

    -- === Event inputs ===
    -- Synchronizes the peripheral events
    u_sync_ev_in : entity work.sync
        generic map (
            WIDTH => N_EV,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => ev_in,
            q      => ev_s2
        );

    -- Synchronizes the GPIO0 pin events
    u_sync_gpio0_evin : entity work.sync
        generic map (
            WIDTH => 8,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => gpio0_evin,
            q      => gp_s2
        );

    -- Previous values for the edge detectors
    front_end : process(resetn, clk)
    begin
        if resetn = '0' then
            ev_prev <= (others => '0');
            gp_prev <= (others => '0');
        elsif rising_edge(clk) then
            ev_prev <= ev_s2;
            gp_prev <= gp_s2;
        end if;
    end process front_end;

    -- Rising edges of the enabled pins
    gen_gpio_edge : for g in 0 to 7 generate
        gp_masked(g) <= gp_s2(g) and not gp_prev(g) and gpiomask(g);
    end generate gen_gpio_edge;

    -- One pulse per event, from a pin, toggle, level or pulse input
    gen_front : for e in 0 to N_EV-1 generate
        gen_gpio_ev : if e = EV_GPIO_IDX generate
            ev_front(e) <= or_reduct(gp_masked);
        end generate gen_gpio_ev;
        gen_tap_ev : if e /= EV_GPIO_IDX generate
            ev_front(e) <= (ev_s2(e) xor ev_prev(e))     when EV_MODE_TGL(e) = '1' else
                           (ev_s2(e) and not ev_prev(e)) when EV_MODE_LVL(e) = '1' else
                           ev_in(e);
        end generate gen_tap_ev;
    end generate gen_front;

    -- Hardware and software events joined
    ev_eff <= ev_front or ev_inject;

    -- === Channels ===
    -- Links events to tasks through the enabled channels
    crossbar : process(
        cr_en,
        chen,
        cfg_evsel,
        cfg_tasksel,
        ev_eff,
        chtrig_pulse,
        task_busy)
        variable ev_hit_v  : std_logic;
        variable fire_v    : std_logic_vector(N_CH-1 downto 0);
        variable hit_v     : std_logic_vector(N_TASK-1 downto 0);
        variable inrange_v : std_logic;
        variable busy_v    : std_logic;
        variable merge_v   : std_logic;
    begin
        -- Channels that fire
        for n in 0 to N_CH-1 loop
            ev_hit_v := '0';
            for e in 0 to N_EV-1 loop
                if cfg_evsel(n) = uint2slv(e, EVSEL_W) then
                    ev_hit_v := ev_hit_v or ev_eff(e);
                end if;
            end loop;
            fire_v(n) := cr_en and chen(n) and (ev_hit_v or chtrig_pulse(n));
        end loop;

        -- Tasks that are hit
        for t in 0 to N_TASK-1 loop
            hit_v(t) := '0';
            for n in 0 to N_CH-1 loop
                if cfg_tasksel(n) = uint2slv(t, TASKSEL_W) then
                    hit_v(t) := hit_v(t) or fire_v(n);
                end if;
            end loop;
        end loop;

        -- Overrun: the task is busy or another channel hits it too
        for n in 0 to N_CH-1 loop
            inrange_v := '0';
            busy_v    := '0';
            for t in 0 to N_TASK-1 loop
                if cfg_tasksel(n) = uint2slv(t, TASKSEL_W) then
                    inrange_v := '1';
                    busy_v    := busy_v or task_busy(t);
                end if;
            end loop;
            merge_v := '0';
            for m in 0 to N_CH-1 loop
                if m /= n and cfg_tasksel(m) = cfg_tasksel(n) then
                    merge_v := merge_v or fire_v(m);
                end if;
            end loop;
            ovr_set(n) <= fire_v(n) and inrange_v and (busy_v or merge_v);
        end loop;

        ch_fire  <= fire_v;
        task_hit <= hit_v;
    end process crossbar;

    -- Registers the task pulses
    out_reg : process(resetn, clk)
    begin
        if resetn = '0' then
            task_pulse <= (others => '0');
        elsif rising_edge(clk) then
            task_pulse <= task_hit;
        end if;
    end process out_reg;

    -- Fired, overrun and event flags
    stickies : process(resetn, clk)
    begin
        if resetn = '0' then
            fired  <= (others => '0');
            ovr    <= (others => '0');
            evstat <= (others => '0');
        elsif rising_edge(clk) then
            -- set wins over a same-cycle clear
            for n in 0 to N_CH-1 loop
                if ch_fire(n) = '1' then
                    fired(n) <= '1';
                elsif clr_fired(n) = '1' then
                    fired(n) <= '0';
                end if;
                if ovr_set(n) = '1' then
                    ovr(n) <= '1';
                elsif clr_ovr(n) = '1' then
                    ovr(n) <= '0';
                end if;
            end loop;
            for e in 0 to N_EV-1 loop
                if ev_eff(e) = '1' then
                    evstat(e) <= '1';
                elsif clr_evstat(e) = '1' then
                    evstat(e) <= '0';
                end if;
            end loop;
        end if;
    end process stickies;

end architecture behavioral;
