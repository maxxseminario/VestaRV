-- VestaRV: system controller
-- Clock selection and division, system reset, watchdog, CRC, DCO bias trim and memory power gating.
-- en_mem and wen are active-low.
-- A gated memory bank loses its contents: running software must keep its stack and code banks on.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library work;
use work.constants.all;
use work.system_regs_pkg.all;

entity SYSTEM is
    port (
        -- Clock sources
        clk_lfxt_in      : in  std_logic;
        clk_hfxt_in      : in  std_logic;
        clk_dco0_in      : in  std_logic;
        clk_dco1_in      : in  std_logic;

        -- Resets
        resetn_in        : in  std_logic;
        resetn_por       : in  std_logic;
        resetn_sys       : out std_logic;

        -- Watchdog
        irq_sys_wdt      : out std_logic;

        wdt_irq_routed   : in  std_logic := '0';
        wdt_irq_complete : in  std_logic := '0';

        -- Register bus
        clk_mem          : in  std_logic;
        en_mem           : in  std_logic;
        wen              : in  std_logic_vector(3 downto 0);
        addr_periph      : in  std_logic_vector(7 downto 2);
        write_data       : in  std_logic_vector(31 downto 0);
        read_data        : out std_logic_vector(31 downto 0);

        -- Clock outputs
        mclk_out         : out std_logic;
        smclk_out        : out std_logic;
        clk_lfxt_out     : out std_logic;
        clk_hfxt_out     : out std_logic;

        -- DCO enables and bias trims
        en_dco0_out      : out std_logic;
        DCO0_BIAS        : out std_logic_vector(11 downto 0);
        en_dco1_out      : out std_logic;
        DCO1_BIAS        : out std_logic_vector(11 downto 0);

        -- Memory power gating
        PGEN_mem         : out std_logic_vector(6 downto 0);

        -- Clocks each timer still needs: (2) HFXT, (1) LFXT, (0) SMCLK
        tim0_clk_req     : in  std_logic_vector(2 downto 0) := "000";
        tim1_clk_req     : in  std_logic_vector(2 downto 0) := "000"
    );
end SYSTEM;

architecture rtl of SYSTEM is

    -- === Signal declarations ===
    -- Register values
    signal SYS_CLK_CR     : std_logic_vector(8 downto 0);
    signal SYS_CLK_DIV_CR : std_logic_vector(5 downto 0);
    signal SYS_BLOCK_PWR  : std_logic_vector(6 downto 0);
    signal SYS_CRC_DATA   : std_logic_vector(7 downto 0);
    signal SYS_CRC_STATE  : std_logic_vector(15 downto 0);
    signal SYS_WDT_CR     : std_logic_vector(7 downto 0);
    signal SYS_WDT_SR     : std_logic_vector(1 downto 0);
    signal SYS_WDT_VAL    : unsigned(23 downto 0);

    -- Clock control fields
    signal smclk_off    : std_logic;
    signal clk_hfxt_off : std_logic;
    signal clk_lfxt_off : std_logic;
    signal dco0_on      : std_logic;
    signal dco1_on      : std_logic;
    signal smclk_sel    : std_logic_vector(1 downto 0);
    signal mclk_sel     : std_logic_vector(1 downto 0);
    signal smclk_div    : std_logic_vector(2 downto 0);
    signal mclk_div     : std_logic_vector(2 downto 0);

    -- Watchdog control fields and flags
    signal wdt_en    : std_logic;
    signal wdt_ie    : std_logic;
    signal wdt_hwrst : std_logic;
    signal wdt_rf    : std_logic;
    signal wdt_if    : std_logic;
    signal wdt_cdiv  : std_logic_vector(3 downto 0);

    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal w1c_s   : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal wr_str  : std_logic_vector(0 to NWORDS-1);
    signal wr_inh  : std_logic_vector(0 to NWORDS-1);

    -- Reset synchronizer
    signal resetn_sync : std_logic;

    -- Clock tree
    signal mclk_undiv    : std_logic;
    signal smclk_undiv   : std_logic;
    signal mclk          : std_logic;
    signal smclk         : std_logic;
    signal mclk_divider  : unsigned(6 downto 0);
    signal smclk_divider : unsigned(6 downto 0);
    signal clk_dco0      : std_logic;
    signal clk_dco1      : std_logic;
    signal clk_lfxt      : std_logic;
    signal clk_hfxt      : std_logic;

    -- Clock enables and requests
    signal en_clk_lfxt   : std_logic_vector(0 downto 0);
    signal en_clk_hfxt   : std_logic_vector(0 downto 0);
    signal en_smclk      : std_logic_vector(0 downto 0);
    signal tim_clk_req   : std_logic_vector(2 downto 0);
    signal en_clk_lfxt_s : std_logic_vector(0 downto 0);
    signal en_clk_hfxt_s : std_logic_vector(0 downto 0);
    signal en_smclk_s    : std_logic_vector(0 downto 0);
    signal en_clk_dco0   : std_logic;
    signal en_clk_dco1   : std_logic;

    -- Clock selections in use
    signal sel_hfxt_as_mclk  : std_logic;
    signal sel_dco0_as_mclk  : std_logic;
    signal sel_dco1_as_mclk  : std_logic;
    signal sel_hfxt_as_smclk : std_logic;
    signal sel_lfxt_as_smclk : std_logic;
    signal sel_dco0_as_smclk : std_logic;
    signal sel_dco1_as_smclk : std_logic;

    -- CRC
    signal crc_prev       : std_logic_vector(15 downto 0);
    signal first_crc_flag : std_logic;

    -- Watchdog
    signal resetn_wdt        : std_logic;
    signal wdt_rst_cond      : std_logic;
    signal wdt_rst_req       : std_logic;
    signal en_clk_wdt        : std_logic;
    signal clk_wdt           : std_logic;
    signal wdt_trigger       : std_logic;
    signal wdt_interrupt_ret : std_logic;
    signal clr_wdt           : std_logic;
    signal clr_wdt_rf        : std_logic;
    signal clr_wdt_if        : std_logic;

    -- Watchdog register unlock
    signal clk_unlock   : std_logic;
    signal unlock       : std_logic;
    signal unlocked     : std_logic;
    signal unlock_timer : unsigned(5 downto 0);

    -- These levels leave the clk_mem domain, where the held strobe alone could be a runt; two clk_mem stages widen
    -- each.
    constant LVL_UNLOCK : natural := 0;
    constant LVL_CLRWDT : natural := 1;
    constant LVL_WDTRF  : natural := 2;
    constant LVL_WDTIF  : natural := 3;
    signal lvl_now   : std_logic_vector(3 downto 0);
    signal lvl_pipe0 : std_logic_vector(3 downto 0);
    signal lvl_pipe1 : std_logic_vector(3 downto 0);

begin

    -- === Registers and outputs ===
    -- Register values
    SYS_CLK_CR     <= regs_q(RegSlotSYS_CLK_CR)(SYS_CLK_CR'range);
    SYS_CLK_DIV_CR <= regs_q(RegSlotSYS_CLK_DIV_CR)(SYS_CLK_DIV_CR'range);
    SYS_BLOCK_PWR  <= regs_q(RegSlotSYS_BLOCK_PWR)(SYS_BLOCK_PWR'range);
    SYS_CRC_DATA   <= regs_q(RegSlotSYS_CRC_DATA)(SYS_CRC_DATA'range);
    SYS_WDT_CR     <= regs_q(RegSlotSYS_WDT_CR)(SYS_WDT_CR'range);
    DCO0_BIAS      <= regs_q(RegSlotDCO0_BIAS)(SYSDCO0BIAS_MSB downto SYSDCO0BIAS_LSB);
    DCO1_BIAS      <= regs_q(RegSlotDCO1_BIAS)(SYSDCO1BIAS_MSB downto SYSDCO1BIAS_LSB);

    -- Clock control fields
    dco1_on      <= SYS_CLK_CR(DCO1ON_LSB);
    dco0_on      <= SYS_CLK_CR(DCO0ON_LSB);
    clk_hfxt_off <= SYS_CLK_CR(HFXTOFF_LSB);
    clk_lfxt_off <= SYS_CLK_CR(LFXTOFF_LSB);
    smclk_off    <= SYS_CLK_CR(SMCLKOFF_LSB);
    smclk_sel    <= SYS_CLK_CR(SMCLKSEL_MSB downto SMCLKSEL_LSB);
    mclk_sel     <= SYS_CLK_CR(MCLKSEL_MSB downto MCLKSEL_LSB);
    smclk_div    <= SYS_CLK_DIV_CR(SYSSMCLKDIV_MSB downto SYSSMCLKDIV_LSB);
    mclk_div     <= SYS_CLK_DIV_CR(SYSMCLKDIV_MSB downto SYSMCLKDIV_LSB);

    -- Watchdog control fields and flags
    wdt_en     <= SYS_WDT_CR(SYSWDTEN_LSB);
    wdt_cdiv   <= SYS_WDT_CR(SYSWDTCDIV_MSB downto SYSWDTCDIV_LSB);
    wdt_ie     <= SYS_WDT_CR(SYSWDTIE_LSB);
    wdt_hwrst  <= SYS_WDT_CR(SYSWDTHWRST_LSB);
    SYS_WDT_SR <= (
        SYSWDTRF_LSB => wdt_rf,
        SYSWDTIF_LSB => wdt_if
    );

    -- Clock, power and interrupt outputs
    clk_lfxt_out <= clk_lfxt;
    clk_hfxt_out <= clk_hfxt;
    mclk_out     <= mclk;
    PGEN_mem     <= SYS_BLOCK_PWR;
    irq_sys_wdt  <= wdt_if and wdt_ie;

    -- === System reset ===
    -- Asserts the system reset at once and releases it in step with mclk
    sync_proc: process(
        resetn_por,
        resetn_wdt,
        mclk,
        wdt_hwrst)
    begin
        if resetn_por = '0' or resetn_wdt = '0' or wdt_hwrst = '1' then
            resetn_sync <= '0';
            resetn_sys  <= '0';
        elsif falling_edge(mclk) then
            resetn_sync <= resetn_por;
            resetn_sys  <= resetn_sync;
        end if;
    end process;

    -- === Watchdog ===
    -- Watchdog clock
    en_clk_wdt <= '1' when wdt_en = '1' or wdt_ie = '1' else '0';

    cg_wdt_clk: entity work.ClkGate
        port map (
            ClkIn  => mclk,
            En     => en_clk_wdt,
            ClkOut => clk_wdt
        );

    -- Watchdog counter
    wdt_counter_proc: process(
        clk_wdt,
        resetn_sys,
        clr_wdt)
    begin
        if resetn_sys = '0' or clr_wdt = '1' then
            SYS_WDT_VAL <= (others => '0');
        elsif rising_edge(clk_wdt) then
            if wdt_en = '1' then
                SYS_WDT_VAL <= SYS_WDT_VAL + 1;
            else
                SYS_WDT_VAL <= (others => '0');
            end if;
        end if;
    end process;

    -- Finds a timeout and sets the interrupt flag
    wdt_event_proc: process(clk_wdt, resetn_sys)
        variable wdt_bit_prev : std_logic;
    begin
        if resetn_sys = '0' then
            wdt_if       <= '0';
            wdt_trigger  <= '0';
            wdt_bit_prev := '0';
        elsif rising_edge(clk_wdt) then
            wdt_trigger <= '0';
            if wdt_bit_prev = '0' and SYS_WDT_VAL(slv2uint(wdt_cdiv)) = '1' then
                wdt_if      <= '1';
                wdt_trigger <= '1';
            end if;
            wdt_bit_prev := SYS_WDT_VAL(slv2uint(wdt_cdiv));

            if clr_wdt_if = '1' then
                wdt_if <= '0';
            end if;
            if wdt_en = '0' then
                wdt_if       <= '0';
                wdt_trigger  <= '0';
                wdt_bit_prev := '0';
            end if;
        end if;
    end process;

    -- Remembers an interrupt completed without clearing its flag
    wdt_eoi_proc: process(resetn_sys, mclk)
    begin
        if resetn_sys = '0' then
            wdt_interrupt_ret <= '0';
        elsif rising_edge(mclk) then
            if wdt_irq_complete = '1' and wdt_if = '1' then
                wdt_interrupt_ret <= '1';
            end if;
        end if;
    end process;

    -- Timeout that must reset the system
    wdt_rst_cond <= '1' when wdt_en = '1' and wdt_trigger = '1' and
                    (wdt_ie = '0' or wdt_irq_routed = '0' or wdt_interrupt_ret = '1') else '0';

    -- Registered, and reset by resetn_por only: the reset it requests must not retire the request.
    wdt_rst_req_proc: process(resetn_por, mclk)
    begin
        if resetn_por = '0' then
            wdt_rst_req <= '0';
        elsif rising_edge(mclk) then
            wdt_rst_req <= wdt_rst_cond;
        end if;
    end process;

    -- Watchdog reset
    resetn_wdt <= not wdt_rst_req;

    -- Records that the watchdog caused a reset
    wdt_rf_proc: process(
        resetn_por,
        clr_wdt_rf,
        mclk)
    begin
        if resetn_por = '0' or clr_wdt_rf = '1' then
            wdt_rf <= '0';
        elsif rising_edge(mclk) then
            if wdt_rst_req = '1' then
                wdt_rf <= '1';
            end if;
        end if;
    end process;

    -- === Watchdog unlock ===
    unlocked <= '1' when unlock_timer /= "000000" else '0';

    -- Unlock timer clock
    cg_unlock: entity work.ClkGate
        port map (
            ClkIn  => mclk,
            En     => unlocked,
            ClkOut => clk_unlock
        );

    -- Keeps the control register writable for a short time
    unlock_timer_proc: process(
        resetn_sys,
        clk_unlock,
        unlock)
    begin
        if resetn_sys = '0' then
            unlock_timer <= (others => '0');
        elsif unlock = '1' then
            unlock_timer <= (others => '1');
        elsif rising_edge(clk_unlock) then
            unlock_timer <= unlock_timer - 1;
        end if;
    end process;

    -- === Clock enables ===
    -- A clock runs while it is enabled, selected or requested
    tim_clk_req    <= tim0_clk_req or tim1_clk_req;
    en_clk_hfxt(0) <= not clk_hfxt_off or sel_hfxt_as_mclk or sel_hfxt_as_smclk or tim_clk_req(2);
    en_clk_lfxt(0) <= not clk_lfxt_off or sel_lfxt_as_smclk or tim_clk_req(1);
    en_smclk(0)    <= not smclk_off or tim_clk_req(0);

    -- Each enable crosses onto the clock it gates. A DCO cannot do this: it is stopped while its enable is low.
    u_sync_en_clk_hfxt : entity work.sync
        generic map (
            WIDTH   => 1,
            DEPTH   => 2,
            RST_VAL => "1"
        )
        port map (
            clk    => clk_hfxt_in,
            areset => resetn_sys,
            d      => en_clk_hfxt,
            q      => en_clk_hfxt_s
        );

    -- LFXT enable
    u_sync_en_clk_lfxt : entity work.sync
        generic map (
            WIDTH   => 1,
            DEPTH   => 2,
            RST_VAL => "1"
        )
        port map (
            clk    => clk_lfxt_in,
            areset => resetn_sys,
            d      => en_clk_lfxt,
            q      => en_clk_lfxt_s
        );

    -- SMCLK enable
    u_sync_en_smclk : entity work.sync
        generic map (
            WIDTH   => 1,
            DEPTH   => 2,
            RST_VAL => "1"
        )
        port map (
            clk    => smclk,
            areset => resetn_sys,
            d      => en_smclk,
            q      => en_smclk_s
        );

    -- DCO enables
    en_clk_dco0 <= dco0_on or sel_dco0_as_mclk or sel_dco0_as_smclk;
    en_clk_dco1 <= dco1_on or sel_dco1_as_mclk or sel_dco1_as_smclk;
    en_dco0_out <= en_clk_dco0;
    en_dco1_out <= en_clk_dco1;

    -- Gated clock sources
    cg_clk_hfxt: entity work.ClkGate
        port map (
            ClkIn  => clk_hfxt_in,
            En     => en_clk_hfxt_s(0),
            ClkOut => clk_hfxt
        );

    cg_clk_lfxt: entity work.ClkGate
        port map (
            ClkIn  => clk_lfxt_in,
            En     => en_clk_lfxt_s(0),
            ClkOut => clk_lfxt
        );

    cg_clk_dco0: entity work.ClkGate
        port map (
            ClkIn  => clk_dco0_in,
            En     => en_clk_dco0,
            ClkOut => clk_dco0
        );

    cg_clk_dco1: entity work.ClkGate
        port map (
            ClkIn  => clk_dco1_in,
            En     => en_clk_dco1,
            ClkOut => clk_dco1
        );

    -- === SMCLK ===
    -- Source select
    smclk_mux: entity work.ClockMuxGlitchFree
        generic map (
            CLK_COUNT   => 4,
            SEL_WIDTH   => 2,
            CLK_DEFAULT => 0
        )
        port map (
            resetn   => resetn_sys,
            Sel      => smclk_sel,
            ClkIn(0) => clk_hfxt,
            ClkIn(1) => clk_lfxt,
            ClkIn(2) => clk_dco0,
            ClkIn(3) => clk_dco1,
            ClkEn(0) => sel_hfxt_as_smclk,
            ClkEn(1) => sel_lfxt_as_smclk,
            ClkEn(2) => sel_dco0_as_smclk,
            ClkEn(3) => sel_dco1_as_smclk,
            ClkOut   => smclk_undiv
        );

    -- Counts on the falling edge so its outputs never toggle as smclk_div changes the mux select.
    -- It never stops: the divider mux needs the old output for three more edges to leave it.
    smclk_div_proc: process(resetn_sys, smclk_undiv)
    begin
        if resetn_sys = '0' then
            smclk_divider <= (others => '0');
        elsif falling_edge(smclk_undiv) then
            smclk_divider <= smclk_divider + 1;
        end if;
    end process;

    -- Divider select
    smclk_divider_mux: entity work.ClockMuxGlitchFree
        generic map (
            CLK_COUNT   => 8,
            SEL_WIDTH   => 3,
            CLK_DEFAULT => 0
        )
        port map (
            resetn   => resetn_sys,
            Sel      => smclk_div,
            ClkIn(0) => smclk_undiv,
            ClkIn(1) => smclk_divider(0),
            ClkIn(2) => smclk_divider(1),
            ClkIn(3) => smclk_divider(2),
            ClkIn(4) => smclk_divider(3),
            ClkIn(5) => smclk_divider(4),
            ClkIn(6) => smclk_divider(5),
            ClkIn(7) => smclk_divider(6),
            ClkEn    => open,
            ClkOut   => smclk
        );

    -- Output gate
    cg_smclk: entity work.ClkGate
        port map (
            ClkIn  => smclk,
            En     => en_smclk_s(0),
            ClkOut => smclk_out
        );

    -- === MCLK ===
    -- Source select
    mclk_mux: entity work.ClockMuxGlitchFree
        generic map (
            CLK_COUNT   => 4,
            SEL_WIDTH   => 2,
            CLK_DEFAULT => 0
        )
        port map (
            resetn   => resetn_sys,
            Sel      => mclk_sel,
            ClkIn(0) => clk_hfxt,
            ClkIn(1) => smclk,
            ClkIn(2) => clk_dco0,
            ClkIn(3) => clk_dco1,
            ClkEn(0) => sel_hfxt_as_mclk,
            ClkEn(1) => open,
            ClkEn(2) => sel_dco0_as_mclk,
            ClkEn(3) => sel_dco1_as_mclk,
            ClkOut   => mclk_undiv
        );

    -- Divider
    mclk_div_proc: process(resetn_sys, mclk_undiv)
    begin
        if resetn_sys = '0' then
            mclk_divider <= (others => '0');
        elsif rising_edge(mclk_undiv) then
            mclk_divider <= mclk_divider + 1;
        end if;
    end process;

    -- Divider select
    mclk_div_mux: entity work.ClockMuxGlitchFree
        generic map (
            CLK_COUNT   => 8,
            SEL_WIDTH   => 3,
            CLK_DEFAULT => 0
        )
        port map (
            resetn   => resetn_sys,
            Sel      => mclk_div,
            ClkIn(0) => mclk_undiv,
            ClkIn(1) => mclk_divider(0),
            ClkIn(2) => mclk_divider(1),
            ClkIn(3) => mclk_divider(2),
            ClkIn(4) => mclk_divider(3),
            ClkIn(5) => mclk_divider(4),
            ClkIn(6) => mclk_divider(5),
            ClkIn(7) => mclk_divider(6),
            ClkEn    => open,
            ClkOut   => mclk
        );

    -- === CRC ===
    CRC0: entity work.CRC16
        generic map (POLYNOMIAL => X"C857")
        port map (
            DataIn => SYS_CRC_DATA,
            CrcOld => crc_prev,
            CrcOut => SYS_CRC_STATE
        );

    -- === Registers ===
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
            RDTHRU      => "000010000000100000",
            FULLWR      => "000000000000100000",
            STROBE_HOLD => true
        )
        port map (
            ClkMem      => clk_mem,
            resetn      => resetn_sys,
            EnMemPeriph => en_mem,
            WEn         => wen,
            MABPart     => addr_periph,
            wdata       => write_data,
            rdata_out   => read_data,
            regs        => regs_q,
            wr_inhibit  => wr_inh,
            hw_rd       => hw_rd_s,
            acc_hit     => acc_s,
            wr_strobe   => wr_str,
            w1c_hit     => w1c_s
        );

    -- Hardware status for register reads
    hw_rd_s <= (
        RegSlotSYS_CRC_STATE => pad(SYS_CRC_STATE),
        RegSlotSYS_WDT_SR    => pad(SYS_WDT_SR),
        RegSlotSYS_WDT_VAL   => pad(slv(SYS_WDT_VAL)),
        others               => (others => '0')
    );

    -- Blocks watchdog control writes while locked
    wr_inh <= (
        RegSlotSYS_WDT_CR => not unlocked,
        others            => '0'
    );

    -- === Watchdog and flag requests ===
    -- Password and flag-clear writes on the bus now
    lvl_now(LVL_UNLOCK) <= '1' when acc_s(RegSlotSYS_WDT_PASS) = '1' and wen = "0000"
                                and write_data = WDT_UNLCK_PASSWD else '0';
    lvl_now(LVL_CLRWDT) <= '1' when acc_s(RegSlotSYS_WDT_PASS) = '1' and wen = "0000"
                                and write_data = WDT_CLR_PASSWD   else '0';
    lvl_now(LVL_WDTRF)  <= '1' when acc_s(RegSlotSYS_WDT_SR) = '1' and wen(0) = '0'
                                and write_data(SYSWDTRF_LSB) = '1' else '0';
    lvl_now(LVL_WDTIF)  <= '1' when acc_s(RegSlotSYS_WDT_SR) = '1' and wen(0) = '0'
                                and write_data(SYSWDTIF_LSB) = '1' else '0';

    -- Delays the requests to widen them
    bus_lvl_proc: process(resetn_sys, clk_mem)
    begin
        if resetn_sys = '0' then
            lvl_pipe0 <= (others => '0');
            lvl_pipe1 <= (others => '0');
        elsif rising_edge(clk_mem) then
            lvl_pipe0 <= lvl_now;
            lvl_pipe1 <= lvl_pipe0;
        end if;
    end process;

    -- Unlock and counter-clear requests
    unlock  <= '1' when (wr_str(RegSlotSYS_WDT_PASS) = '1' and write_data = WDT_UNLCK_PASSWD)
                     or (lvl_now(LVL_UNLOCK) or lvl_pipe0(LVL_UNLOCK) or lvl_pipe1(LVL_UNLOCK)) = '1' else '0';
    clr_wdt <= '1' when (wr_str(RegSlotSYS_WDT_PASS) = '1' and write_data = WDT_CLR_PASSWD)
                     or (lvl_now(LVL_CLRWDT) or lvl_pipe0(LVL_CLRWDT) or lvl_pipe1(LVL_CLRWDT)) = '1' else '0';

    -- Flag-clear requests
    clr_wdt_rf <= w1c_s(RegSlotSYS_WDT_SR)(SYSWDTRF_LSB)
                  or lvl_now(LVL_WDTRF) or lvl_pipe0(LVL_WDTRF) or lvl_pipe1(LVL_WDTRF);
    clr_wdt_if <= w1c_s(RegSlotSYS_WDT_SR)(SYSWDTIF_LSB)
                  or lvl_now(LVL_WDTIF) or lvl_pipe0(LVL_WDTIF) or lvl_pipe1(LVL_WDTIF);

    -- === CRC state ===
    -- Keeps the running CRC and loads a new seed
    crc_proc: process(resetn_sys, clk_mem)
    begin
        if resetn_sys = '0' then
            crc_prev       <= (others => '1');
            first_crc_flag <= '1';
        elsif rising_edge(clk_mem) then
            if acc_s(RegSlotSYS_CRC_DATA) = '1' and wen(0) = '0' then
                if first_crc_flag = '0' then
                    crc_prev <= SYS_CRC_STATE;
                end if;
                first_crc_flag <= '0';
            end if;
            if acc_s(RegSlotSYS_CRC_STATE) = '1' then
                if wen(0) = '0' then
                    crc_prev(7 downto 0) <= write_data(7 downto 0);
                    first_crc_flag       <= '1';
                end if;
                if wen(1) = '0' then
                    crc_prev(15 downto 8) <= write_data(15 downto 8);
                    first_crc_flag        <= '1';
                end if;
            end if;
        end if;
    end process;

end rtl;
