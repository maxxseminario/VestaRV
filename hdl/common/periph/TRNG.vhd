-- VestaRV: true random number generator
-- Samples a ring-oscillator tap, assembles 32-bit words and runs a repetition-count health test; one combined
-- data-ready and alarm IRQ. EnMemPeriph and WEn are active-low.
-- The harvest engine runs on clk and the registers on the gated ClkMem; ro_raw is asynchronous data and must never be
-- used as a clock.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.trng_regs_pkg.all;

entity TRNG is
    generic (
        -- Number of ring oscillators
        NRO : natural := 8
    );
    port (
        -- Clock, reset and interrupt
        clk         : in  std_logic;
        resetn      : in  std_logic;
        irq_trng    : out std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Ring-oscillator ensemble
        ro_enable   : out std_logic;
        ro_sel      : out std_logic_vector(3 downto 0);
        ro_sclk     : out std_logic;
        ro_raw      : in  std_logic;

        -- Event fabric
        evt_drdy    : out std_logic
    );
end TRNG;

architecture behavioral of TRNG is

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal rdh_s   : std_logic_vector(0 to NWORDS-1);
    signal sr_rd   : std_logic_vector(31 downto 0);
    signal dr_rd   : std_logic_vector(31 downto 0);
    signal ht_rd   : std_logic_vector(31 downto 0);

    -- Register fields
    signal en_cr      : std_logic;
    signal drdyie_cr  : std_logic;
    signal almie_cr   : std_logic;
    signal rosel_cr   : std_logic_vector(3 downto 0);
    signal decim_cr   : std_logic_vector(3 downto 0);
    signal rct_cutoff : unsigned(7 downto 0);
    signal cutoff_eff : unsigned(7 downto 0);

    -- Data-read and flag-clear requests
    signal dr_read_acc        : std_logic;
    signal dr_consume_pending : std_logic;
    signal dr_consume_tgl     : std_logic;
    signal clr_almf_tgl       : std_logic;

    -- Synchronizers and edge detection
    signal ro_s2          : std_logic_vector(0 downto 0);
    signal req_tgl_d      : std_logic_vector(1 downto 0);
    signal req_tgl_q      : std_logic_vector(1 downto 0);
    signal cnstgl_prev    : std_logic;
    signal clralm_prev    : std_logic;
    signal consume_pulse  : std_logic;
    signal clr_almf_pulse : std_logic;

    -- Sample timer
    signal decim_reload : unsigned(15 downto 0);
    signal samp_cnt     : unsigned(15 downto 0);
    signal sample_tick  : std_logic;

    -- Word assembly
    signal asm_reg    : std_logic_vector(31 downto 0);
    signal asm_next   : std_logic_vector(31 downto 0);
    signal dr_word    : std_logic_vector(31 downto 0);
    signal asm_cnt    : natural range 0 to 32;
    signal word_valid : std_logic;

    -- Health test
    signal have_prev   : std_logic;
    signal prev_sample : std_logic;
    signal run_len     : unsigned(7 downto 0);
    signal runlen_diag : std_logic_vector(5 downto 0);
    signal almf_flag   : std_logic;

    -- Run and data-ready levels
    signal run_level  : std_logic;
    signal drdy_level : std_logic;

begin

    -- === Registers and outputs ===
    -- Register fields
    en_cr      <= regs_q(SLOT_CR)(TRNGEN_LSB);
    drdyie_cr  <= regs_q(SLOT_CR)(TRNGDRDYIE_LSB);
    almie_cr   <= regs_q(SLOT_CR)(TRNGALMIE_LSB);
    rosel_cr   <= regs_q(SLOT_CR)(TRNGROSEL_MSB downto TRNGROSEL_LSB);
    decim_cr   <= regs_q(SLOT_CR)(TRNGDECIM_MSB downto TRNGDECIM_LSB);
    rct_cutoff <= unsigned(regs_q(SLOT_HT)(TRNGRCTC_MSB downto TRNGRCTC_LSB));

    -- Default alarm limit when none is set
    cutoff_eff <= rct_cutoff when rct_cutoff /= x"00" else x"20";

    -- Run and data-ready levels, interrupt and event
    run_level  <= en_cr and not almf_flag;
    drdy_level <= word_valid and not dr_consume_pending;
    irq_trng   <= (drdy_level and drdyie_cr) or (almf_flag and almie_cr);
    evt_drdy   <= drdy_level;

    -- Ring-oscillator control
    ro_enable <= run_level;
    ro_sel    <= rosel_cr;
    ro_sclk   <= clk;

    -- Hardware status for register reads
    hw_rd_s <= (
        SLOT_SR => sr_rd,
        SLOT_DR => dr_rd,
        SLOT_HT => ht_rd,
        others  => (others => '0')
    );

    sr_rd <= (31 downto TRNGRUN_MSB + 1 => '0') & run_level & almf_flag & drdy_level;

    -- Random word, zero when none is ready
    dr_rd <= dr_word when word_valid = '1' and dr_consume_pending = '0'
             else (others => '0');

    -- Current run length
    ht_rd <= (31 downto TRNGRUNLEN_MSB + 1 => '0') & runlen_diag
             & (TRNGRUNLEN_LSB - 1 downto 0 => '0');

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
            WIDEWR      => "1000",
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
            rd_hit      => rdh_s,
            acc_hit     => acc_s
        );

    -- === Bus-side requests ===
    dr_read_acc <= rdh_s(SLOT_DR);

    -- Turns data reads and flag clears into toggles
    reg_side: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            dr_consume_pending <= '0';
            dr_consume_tgl     <= '0';
            clr_almf_tgl       <= '0';
        elsif rising_edge(ClkMem) then
            if dr_consume_pending = '1' and word_valid = '0' then
                dr_consume_pending <= '0';
            elsif dr_read_acc = '1' and word_valid = '1' and dr_consume_pending = '0' then
                dr_consume_pending <= '1';
                dr_consume_tgl     <= not dr_consume_tgl;
            end if;

            if acc_s(SLOT_SR) = '1' and WEn(0) = '0'
               and wdata(TRNGALMF_LSB) = '1' then
                clr_almf_tgl <= not clr_almf_tgl;
            end if;
        end if;
    end process reg_side;

    -- === Clock domain crossing ===
    -- Raw random bit
    u_sync_ro_raw : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => ro_raw,
            q      => ro_s2
        );

    -- Request toggles
    req_tgl_d <= clr_almf_tgl & dr_consume_tgl;

    u_sync_req_tgl : entity work.sync
        generic map (
            WIDTH => 2,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => req_tgl_d,
            q      => req_tgl_q
        );

    -- Remembers the last toggles to find changes
    clk_cdc: process(resetn, clk)
    begin
        if resetn = '0' then
            cnstgl_prev <= '0';
            clralm_prev <= '0';
        elsif rising_edge(clk) then
            cnstgl_prev <= req_tgl_q(0);
            clralm_prev <= req_tgl_q(1);
        end if;
    end process clk_cdc;

    -- Request pulses
    consume_pulse  <= '1' when req_tgl_q(0) /= cnstgl_prev else '0';
    clr_almf_pulse <= '1' when req_tgl_q(1) /= clralm_prev else '0';

    -- === Sampling ===
    -- Decodes the sample interval
    decim_lut: process(decim_cr)
    begin
        decim_reload <= (others => '0');
        for i in 0 to 14 loop
            if unsigned(decim_cr) > i then
                decim_reload(i) <= '1';
            end if;
        end loop;
    end process decim_lut;

    -- Sample timer
    decimator: process(resetn, clk)
    begin
        if resetn = '0' then
            samp_cnt    <= (others => '0');
            sample_tick <= '0';
        elsif rising_edge(clk) then
            sample_tick <= '0';
            if run_level = '0' then
                samp_cnt <= decim_reload;
            elsif samp_cnt = x"0000" then
                samp_cnt    <= decim_reload;
                sample_tick <= '1';
            else
                samp_cnt <= samp_cnt - 1;
            end if;
        end if;
    end process decimator;

    -- Shifts in the newest sample
    asm_next <= asm_reg(30 downto 0) & ro_s2(0);

    -- Builds words and holds one until it is read
    assembler: process(resetn, clk)
    begin
        if resetn = '0' then
            asm_reg    <= (others => '0');
            asm_cnt    <= 0;
            dr_word    <= (others => '0');
            word_valid <= '0';
        elsif rising_edge(clk) then
            if asm_cnt = 32 then
                if word_valid = '0' then
                    dr_word    <= asm_reg;
                    word_valid <= '1';
                    asm_cnt    <= 0;
                end if;
            elsif sample_tick = '1' then
                if asm_cnt = 31 and word_valid = '0' then
                    dr_word    <= asm_next;
                    word_valid <= '1';
                    asm_cnt    <= 0;
                else
                    asm_reg <= asm_next;
                    asm_cnt <= asm_cnt + 1;
                end if;
            end if;

            if consume_pulse = '1' then
                word_valid <= '0';
            end if;
        end if;
    end process assembler;

    -- === Health test ===
    -- Raises the alarm when one value repeats too long
    health: process(resetn, clk)
        variable new_run : unsigned(7 downto 0);
    begin
        if resetn = '0' then
            have_prev   <= '0';
            prev_sample <= '0';
            run_len     <= (others => '0');
            almf_flag   <= '0';
        elsif rising_edge(clk) then
            if clr_almf_pulse = '1' then
                almf_flag <= '0';
            end if;

            if sample_tick = '1' then
                new_run := x"01";
                if have_prev = '1' and ro_s2(0) = prev_sample then
                    new_run := run_len;
                    if run_len /= x"FF" then
                        new_run := run_len + 1;
                    end if;
                end if;
                have_prev   <= '1';
                run_len     <= new_run;
                prev_sample <= ro_s2(0);

                -- set wins over a same-cycle software clear
                if new_run >= cutoff_eff then
                    almf_flag <= '1';
                end if;
            end if;
        end if;
    end process health;

    -- Run length for register reads, held at its maximum
    runlen_diag <= std_logic_vector(run_len(5 downto 0)) when run_len(7 downto 6) = "00" else "111111";

end architecture behavioral;
