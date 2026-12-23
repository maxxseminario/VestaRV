-- Power controller: one gate bit and one MTCMOS sequencer per tile hart, plus the field-power boot gate. Hart 0 is
-- always on.
-- Gating is isolate, reset, switch off; waking is switch on, wait T_RAIL, un-isolate, release reset. A gated tile loses
-- all state.
-- PWRSR reports the sequencer state one nibble per hart.

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;
use work.pwr_ctrl_regs_pkg.all;

entity pwr_ctrl is
    generic (
        NHARTS : natural := 4;

        -- Sequencer and strap wait times
        T_SEQ  : natural := 4;
        T_RAIL : natural := 256;
        STRAP_SETTLE : natural := 8
    );
    port (
        clk          : in  std_logic;
        resetn       : in  std_logic;

        -- Shared bus access
        en           : in  std_logic;
        we           : in  std_logic_vector(3 downto 0);
        addr         : in  std_logic_vector(3 downto 0);
        wdata        : in  std_logic_vector(31 downto 0);
        rdata        : out std_logic_vector(31 downto 0);

        -- Power controls of each tile
        pd_iso_en    : out std_logic_vector(maximum(NHARTS-1, 1) downto 1);
        pd_sleep     : out std_logic_vector(maximum(NHARTS-1, 1) downto 1);
        pd_rstn      : out std_logic_vector(maximum(NHARTS-1, 1) downto 1);

        -- Field power inputs
        pgood_pad    : in  std_logic;
        strap_pad    : in  std_logic;
        field_detect : in  std_logic;

        -- Boot gate
        pgood_rstn   : out std_logic;

        -- Wake request from hardware
        task_wake    : in  std_logic := '0'
    );
end entity;

architecture behav of pwr_ctrl is
    -- === Constants and types ===
    -- Number of status words
    constant NSRW : natural := (NHARTS + 7) / 8;
    -- Floored at 1: a null range at NHARTS = 1 simulates but does not synthesize.
    constant PD_HI : natural := maximum(NHARTS-1, 1);

    -- Sequencer states
    constant S_ON     : std_logic_vector(3 downto 0) := x"0";
    constant S_ISO    : std_logic_vector(3 downto 0) := x"1";
    constant S_RSTOFF : std_logic_vector(3 downto 0) := x"2";
    constant S_OFF    : std_logic_vector(3 downto 0) := x"3";
    constant S_RAIL   : std_logic_vector(3 downto 0) := x"4";
    constant S_UNISO  : std_logic_vector(3 downto 0) := x"5";

    -- Sequencer state and counter of each tile
    type state_arr_t is array(1 to PD_HI) of std_logic_vector(3 downto 0);
    type cnt_arr_t   is array(1 to PD_HI) of natural range 0 to 65535;

    -- Register layout and synchronizer reset value
    constant NW : natural := NWORDS(NHARTS);
    subtype  reg_arr_t is word_array(0 to NW-1);
    constant PAD_RST : std_logic_vector(2 downto 0) := "100";

    -- === Signal declarations ===
    -- Register file and bus
    signal regs_q        : reg_arr_t;
    signal hw_rd_s       : reg_arr_t;
    signal hw_clr_s      : reg_arr_t;
    signal inhib_s       : std_logic_vector(0 to NW-1);
    signal sr_words      : reg_arr_t;
    signal en_n          : std_logic;
    signal wen_n         : std_logic_vector(3 downto 0);
    signal mab           : std_logic_vector(7 downto 2);

    -- Tile sequencers
    signal state         : state_arr_t;
    signal cnt           : cnt_arr_t;
    signal gate_req      : std_logic_vector(PD_HI downto 1);
    signal iso_r         : std_logic_vector(PD_HI downto 1);
    signal sleep_r       : std_logic_vector(PD_HI downto 1);
    signal rstn_r        : std_logic_vector(PD_HI downto 1);

    -- Synchronized pads
    signal pad_sync_d    : std_logic_vector(2 downto 0);
    signal pad_sync_q    : std_logic_vector(2 downto 0);
    signal pgood_s2      : std_logic;
    signal field_s2      : std_logic;
    signal strap_s2      : std_logic;

    -- Boot gate and wake control
    signal strap_sampled : std_logic;
    signal strap_valid   : std_logic;
    signal strap_cnt     : natural range 0 to 65535;
    signal wake_cr       : std_logic_vector(4 downto 0);
    signal task_wkm      : std_logic_vector(PD_HI downto 1);
    signal rls_latch     : std_logic;
    signal boot_hold_r   : std_logic;
begin
    -- === Checks ===
    -- Checks the hart count and the register layout
    assert NHARTS >= 1 and NHARTS <= 32
        report "pwr_ctrl: NHARTS out of range (PWRCR is one 32-bit word)"
        severity failure;
    assert 1 + NSRW <= NW
        report "pwr_ctrl: PWRSR array outgrows the register file"
        severity failure;
    assert NSRW < 5
        report "pwr_ctrl: PWRSR array collides with PWRWAKE/PWRSTS (words 5/6)"
        severity failure;

    -- === Outputs ===
    -- Power controls and boot gate
    pd_iso_en  <= iso_r;
    pd_sleep   <= sleep_r;
    pd_rstn    <= rstn_r;
    pgood_rstn <= not boot_hold_r;

    -- === Registers ===
    -- Bus signals for the register file
    en_n    <= not en;
    wen_n   <= not we;
    mab     <= "00" & addr;
    inhib_s <= (others => not we(0));

    -- Sequencer state of each hart
    sr_proc: process (state)
    begin
        sr_words <= (others => (others => '0'));
        for h in 1 to NHARTS-1 loop
            sr_words(1 + h/8)(4*(h mod 8) + 3 downto 4*(h mod 8)) <= state(h);
        end loop;
    end process;

    -- Status read by software
    rd_proc: process (
        sr_words,
        pgood_s2,
        field_s2,
        strap_sampled,
        strap_valid,
        boot_hold_r,
        rls_latch)
    begin
        hw_rd_s <= (others => (others => '0'));
        for w in 1 to NSRW loop
            hw_rd_s(w) <= sr_words(w);
        end loop;
        hw_rd_s(W_PWRSTS)(PWPGOODLIV_LSB)  <= pgood_s2;
        hw_rd_s(W_PWRSTS)(PWFIELDLIV_LSB)  <= field_s2;
        hw_rd_s(W_PWRSTS)(PWSTRAP_LSB)     <= strap_sampled;
        hw_rd_s(W_PWRSTS)(PWSTRAPVLD_LSB)  <= strap_valid;
        hw_rd_s(W_PWRSTS)(PWBOOTHOLD_LSB)  <= boot_hold_r;
        hw_rd_s(W_PWRSTS)(PWRRLSLATCH_LSB) <= rls_latch;
    end process;

    -- A hardware wake clears the selected gate bits
    clr_proc: process (task_wake, task_wkm)
    begin
        hw_clr_s <= (others => (others => '0'));
        if task_wake = '1' then
            hw_clr_s(PWRCR_WORD)(PD_HI downto 1) <= task_wkm;
        end if;
    end process;

    -- Stores the control registers
    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NW,
            RSTVAL      => RSTVAL(NHARTS),
            IMPL        => IMPL(NHARTS),
            W1C         => W1C(NHARTS),
            WOSET       => WOSET(NHARTS),
            WOT         => WOT(NHARTS),
            PULSE       => PULSE(NHARTS),
            RCLR        => RCLR(NHARTS),
            HWOWN       => HWOWN(NHARTS),
            WIDEWR      => "10000101"
        )
        port map (
            ClkMem      => clk,
            resetn      => resetn,
            EnMemPeriph => en_n,
            WEn         => wen_n,
            MABPart     => mab,
            wdata       => wdata,
            rdata_out   => rdata,
            regs        => regs_q,
            wr_inhibit  => inhib_s,
            hw_rd       => hw_rd_s,
            hw_clr      => hw_clr_s
        );

    -- Control fields
    gate_req <= regs_q(PWRCR_WORD)(PD_HI downto 1);
    task_wkm <= regs_q(W_TASKWKM)(PD_HI downto 1);
    wake_cr  <= regs_q(W_PWRWAKE)(PWREHOLD_MSB downto PWGATEEN_LSB);

    -- === Pad synchronizer ===
    -- Brings the pads into the clock domain
    pad_sync_d <= pgood_pad & field_detect & strap_pad;
    u_sync_pads : entity work.sync
        generic map (
            WIDTH   => 3,
            DEPTH   => 2,
            RST_VAL => PAD_RST
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => pad_sync_d,
            q      => pad_sync_q
        );
    pgood_s2 <= pad_sync_q(2);
    field_s2 <= pad_sync_q(1);
    strap_s2 <= pad_sync_q(0);

    -- === Power sequencing ===
    -- Tile sequencers and boot gate
    pwr_proc: process (clk, resetn)
        variable strap_harvest : std_logic;
        variable eff_arm       : std_logic;
        variable eff_pgood     : std_logic;
        variable eff_field     : std_logic;
        variable eff_rehold    : std_logic;
        variable rls_now       : std_logic;
    begin
        if resetn = '0' then
            iso_r         <= (others => '0');
            sleep_r       <= (others => '0');
            rstn_r        <= (others => '1');
            state         <= (others => S_ON);
            cnt           <= (others => 0);
            strap_sampled <= '0';
            strap_valid   <= '0';
            strap_cnt     <= 0;
            rls_latch     <= '0';
            boot_hold_r   <= '0';
        elsif rising_edge(clk) then
            -- One sequencer per tile
            for h in 1 to NHARTS-1 loop
                case state(h) is
                    -- On: waits for a gate request
                    when S_ON =>
                        if gate_req(h) = '1' then
                            iso_r(h) <= '1';
                            cnt(h)   <= T_SEQ;
                            state(h) <= S_ISO;
                        end if;

                    -- Isolated: reset comes next
                    when S_ISO =>
                        if cnt(h) = 0 then
                            rstn_r(h) <= '0';
                            cnt(h)    <= T_SEQ;
                            state(h)  <= S_RSTOFF;
                        else
                            cnt(h) <= cnt(h) - 1;
                        end if;

                    -- In reset: power off comes next
                    when S_RSTOFF =>
                        if cnt(h) = 0 then
                            sleep_r(h) <= '1';
                            state(h)   <= S_OFF;
                        else
                            cnt(h) <= cnt(h) - 1;
                        end if;

                    -- Off: waits for the gate request to end
                    when S_OFF =>
                        if gate_req(h) = '0' then
                            sleep_r(h) <= '0';
                            cnt(h)     <= T_RAIL;
                            state(h)   <= S_RAIL;
                        end if;

                    -- Power on: waits for the supply
                    when S_RAIL =>
                        if cnt(h) = 0 then
                            iso_r(h) <= '0';
                            cnt(h)   <= T_SEQ;
                            state(h) <= S_UNISO;
                        else
                            cnt(h) <= cnt(h) - 1;
                        end if;

                    -- Isolation off: leaves reset next
                    when S_UNISO =>
                        if cnt(h) = 0 then
                            rstn_r(h) <= '1';
                            state(h)  <= S_ON;
                        else
                            cnt(h) <= cnt(h) - 1;
                        end if;
                    when others =>
                        state(h) <= S_ON;
                end case;
            end loop;

            -- Samples the strap once after reset
            if strap_valid = '0' then
                if strap_cnt = STRAP_SETTLE then
                    strap_sampled <= strap_s2;
                    strap_valid   <= '1';
                else
                    strap_cnt <= strap_cnt + 1;
                end if;
            end if;

            -- Boot gate settings, from the register or the strap
            strap_harvest := strap_valid and strap_sampled;

            eff_arm    := wake_cr(0) or strap_harvest;
            eff_pgood  := wake_cr(1) or strap_harvest;
            eff_field  := wake_cr(2);
            eff_rehold := wake_cr(4) or strap_harvest;

            -- Release by software, power good or field detect
            rls_now := wake_cr(3)
                       or (eff_pgood and pgood_s2)
                       or (eff_field and field_s2);
            rls_latch <= rls_latch or rls_now;

            -- Holds the boot until it is released
            if eff_rehold = '1' then
                boot_hold_r <= eff_arm and not rls_now;
            else
                boot_hold_r <= eff_arm and not (rls_latch or rls_now);
            end if;
        end if;
    end process;
end architecture;
