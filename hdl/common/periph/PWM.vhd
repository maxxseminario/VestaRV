-- VestaRV: PWM generator
-- Two buffered channels with a software fault trip and a period-event tick. EnMemPeriph and WEn are active-low.
-- The engine runs on clk, the registers on the gated ClkMem; both are mclk at integration, so toggles cross
-- unsynchronized.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pwm_regs_pkg.all;

entity PWM is
    port (
        -- Clock and reset
        clk         : in  std_logic;
        resetn      : in  std_logic;

        -- Interrupts and PWM outputs
        irq_fault   : out std_logic;
        irq_evt     : out std_logic;
        pwm_out     : out std_logic_vector(1 downto 0);

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Event fabric
        evt_period   : out std_logic;
        evt_fault    : out std_logic;
        task_flttrig : in  std_logic := '0'
    );
end PWM;

architecture behavioral of PWM is

    -- === Signal declarations ===
    -- Register file
    signal regs_q   : reg_arr_t;
    signal hw_rd_s  : reg_arr_t;
    signal acc_s    : std_logic_vector(0 to NWORDS-1);
    signal sr_rd    : std_logic_vector(31 downto 0);
    signal cr       : std_logic_vector(31 downto 0);
    signal pol      : std_logic_vector(31 downto 0);
    signal wr_stage : std_logic;

    -- Staged settings and request toggles
    signal stage_per   : unsigned(15 downto 0);
    signal stage_dty0  : unsigned(15 downto 0);
    signal stage_dty1  : unsigned(15 downto 0);
    signal upd_req_tgl : std_logic;
    signal flt_req_tgl : std_logic;
    signal clr_flt_tgl : std_logic;
    signal clr_pev_tgl : std_logic;

    -- Prescaler
    signal psc_cnt         : unsigned(14 downto 0);
    signal psc_top         : unsigned(14 downto 0);
    signal psc_tick        : std_logic;
    signal period_boundary : std_logic;

    -- Period counter and active settings
    signal pwm_cnt     : unsigned(15 downto 0);
    signal per_active  : unsigned(15 downto 0);
    signal dty0_active : unsigned(15 downto 0);
    signal dty1_active : unsigned(15 downto 0);

    -- Channel levels
    signal raw0      : std_logic;
    signal raw1      : std_logic;
    signal disabled0 : std_logic;
    signal disabled1 : std_logic;

    -- Request edge detection and status flags
    signal upd_req_prev : std_logic;
    signal flt_req_prev : std_logic;
    signal clr_flt_prev : std_logic;
    signal clr_pev_prev : std_logic;
    signal upd_pending  : std_logic;
    signal fltf_flag    : std_logic;
    signal pevf_flag    : std_logic;
    signal flt_set      : std_logic;

begin

    -- === Registers and outputs ===
    -- Register fields
    cr         <= regs_q(SLOT_CR);
    pol        <= regs_q(SLOT_POL);
    stage_per  <= unsigned(regs_q(SLOT_PER)(PWMPER_MSB downto PWMPER_LSB));
    stage_dty0 <= unsigned(regs_q(SLOT_DTY0)(PWMDTY0_MSB downto PWMDTY0_LSB));
    stage_dty1 <= unsigned(regs_q(SLOT_DTY1)(PWMDTY1_MSB downto PWMDTY1_LSB));

    -- Decodes the prescaler setting
    psc_dec: for i in psc_top'range generate
        psc_top(i) <= '1' when unsigned(cr(PSC_MSB downto PSC_LSB)) > i else '0';
    end generate;

    -- Prescaler tick and end of period
    psc_tick        <= '1' when cr(PWMEN_LSB) = '1' and psc_cnt = psc_top else '0';
    period_boundary <= '1' when psc_tick = '1' and pwm_cnt = per_active else '0';

    -- Channel outputs, held at the safe level when disabled or faulted
    disabled0  <= '1' when cr(PWMEN_LSB) = '0' or cr(CH0EN_LSB) = '0' or fltf_flag = '1' else '0';
    disabled1  <= '1' when cr(PWMEN_LSB) = '0' or cr(CH1EN_LSB) = '0' or fltf_flag = '1' else '0';
    pwm_out(0) <= pol(SAFE0_LSB) when disabled0 = '1' else raw0 xor pol(POL0_LSB);
    pwm_out(1) <= pol(SAFE1_LSB) when disabled1 = '1' else raw1 xor pol(POL1_LSB);

    -- Interrupts
    irq_fault <= fltf_flag and cr(FLTIE_LSB);
    irq_evt   <= pevf_flag and cr(PEVIE_LSB);

    -- Fault trip and event outputs
    flt_set <= '1' when (flt_req_tgl /= flt_req_prev or task_flttrig = '1')
                        and cr(FLTEN_LSB) = '1' else '0';
    evt_period <= period_boundary;
    evt_fault  <= flt_set;

    -- Status for register reads
    sr_rd   <= (31 downto UPDF_MSB + 1 => '0') & upd_pending & pevf_flag & fltf_flag;
    hw_rd_s <= (
        SLOT_SR => sr_rd,
        others  => (others => '0')
    );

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
            hw_rd       => hw_rd_s,
            acc_hit     => acc_s
        );

    -- ClkMem gives one edge per access, so requests use the combinational acc_hit, never a registered strobe.
    wr_stage <= '1' when (acc_s(SLOT_PER) = '1' or acc_s(SLOT_DTY0) = '1' or acc_s(SLOT_DTY1) = '1')
                         and (WEn(0) = '0' or WEn(1) = '0') else '0';

    -- === Bus-side requests ===
    -- Turns update, fault and flag-clear writes into toggles
    reg_req: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            upd_req_tgl <= '0';
            flt_req_tgl <= '0';
            clr_flt_tgl <= '0';
            clr_pev_tgl <= '0';
        elsif rising_edge(ClkMem) then
            if wr_stage = '1' then
                upd_req_tgl <= not upd_req_tgl;
            end if;
            if acc_s(SLOT_CR) = '1' and WEn(1) = '0' and wdata(FLTTRIG_LSB) = '1' then
                flt_req_tgl <= not flt_req_tgl;
            end if;
            if acc_s(SLOT_SR) = '1' and WEn(0) = '0' then
                if wdata(FLTF_LSB) = '1' then clr_flt_tgl <= not clr_flt_tgl; end if;
                if wdata(PEVF_LSB) = '1' then clr_pev_tgl <= not clr_pev_tgl; end if;
            end if;
        end if;
    end process;

    -- === PWM engine ===
    -- Divides clk by the prescaler setting
    prescaler: process(resetn, clk)
    begin
        if resetn = '0' then
            psc_cnt <= (others => '0');
        elsif rising_edge(clk) then
            if cr(PWMEN_LSB) = '0' or psc_cnt = psc_top then
                psc_cnt <= (others => '0');
            else
                psc_cnt <= psc_cnt + 1;
            end if;
        end if;
    end process;

    -- Counts the period and loads staged settings at its end
    counter_commit: process(resetn, clk)
    begin
        if resetn = '0' then
            pwm_cnt     <= (others => '0');
            per_active  <= (others => '0');
            dty0_active <= (others => '0');
            dty1_active <= (others => '0');
        elsif rising_edge(clk) then
            if cr(PWMEN_LSB) = '0' or period_boundary = '1' then
                pwm_cnt <= (others => '0');
            elsif psc_tick = '1' then
                pwm_cnt <= pwm_cnt + 1;
            end if;
            if period_boundary = '1' then
                per_active  <= stage_per;
                dty0_active <= stage_dty0;
                dty1_active <= stage_dty1;
            end if;
        end if;
    end process;

    -- Compares the next count, against the staged duty at a boundary, so a new duty starts with its period.
    compare_stage: process(resetn, clk)
        variable next_cnt : unsigned(15 downto 0);
        variable d0       : unsigned(15 downto 0);
        variable d1       : unsigned(15 downto 0);
    begin
        if resetn = '0' then
            raw0 <= '0';
            raw1 <= '0';
        elsif rising_edge(clk) then
            if cr(PWMEN_LSB) = '0' then
                raw0 <= '0';
                raw1 <= '0';
            elsif psc_tick = '1' then
                if period_boundary = '1' then
                    next_cnt := (others => '0');
                    d0       := stage_dty0;
                    d1       := stage_dty1;
                else
                    next_cnt := pwm_cnt + 1;
                    d0       := dty0_active;
                    d1       := dty1_active;
                end if;
                if next_cnt < d0 then
                    raw0 <= '1';
                else
                    raw0 <= '0';
                end if;
                if next_cnt < d1 then
                    raw1 <= '1';
                else
                    raw1 <= '0';
                end if;
            end if;
        end if;
    end process;

    -- Set wins over a coincident clear on every flag.
    flags: process(resetn, clk)
    begin
        if resetn = '0' then
            upd_req_prev <= '0';
            flt_req_prev <= '0';
            clr_flt_prev <= '0';
            clr_pev_prev <= '0';
            upd_pending  <= '0';
            fltf_flag    <= '0';
            pevf_flag    <= '0';
        elsif rising_edge(clk) then
            upd_req_prev <= upd_req_tgl;
            flt_req_prev <= flt_req_tgl;
            clr_flt_prev <= clr_flt_tgl;
            clr_pev_prev <= clr_pev_tgl;

            -- Update pending
            if upd_req_tgl /= upd_req_prev then
                upd_pending <= '1';
            elsif period_boundary = '1' then
                upd_pending <= '0';
            end if;

            -- Fault flag
            if flt_set = '1' then
                fltf_flag <= '1';
            elsif clr_flt_tgl /= clr_flt_prev then
                fltf_flag <= '0';
            end if;

            -- Period flag
            if period_boundary = '1' then
                pevf_flag <= '1';
            elsif clr_pev_tgl /= clr_pev_prev then
                pevf_flag <= '0';
            end if;
        end if;
    end process;

end behavioral;
