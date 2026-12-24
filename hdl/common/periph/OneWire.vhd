-- VestaRV: 1-Wire master
-- Reset/presence, bit and byte slots at standard and overdrive speed on one open-drain DQ pin.
-- EnMemPeriph and WEn are active-low.
-- The protocol runs on the free-running clk, the registers on the gated ClkMem; hand-offs are toggles or held levels.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.onewire_regs_pkg.all;

entity OneWire is
    port (
        -- Clock, reset and interrupt
        clk         : in  std_logic;
        resetn      : in  std_logic;
        irq_ow      : out std_logic;

        -- Register bus
        ClkMem      : in  std_logic;
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  std_logic_vector(31 downto 0);
        rdata_out   : out std_logic_vector(31 downto 0);

        -- Open-drain DQ pin
        OW_DQ_IN    : in  std_logic;
        OW_DQ_OUT   : out std_logic;
        OW_DQ_DIR   : out std_logic
    );
end OneWire;

architecture behavioral of OneWire is

    -- === Constants ===
    -- Operation codes
    constant OP_RESET  : std_logic_vector(2 downto 0) := "000";
    constant OP_WRBIT  : std_logic_vector(2 downto 0) := "001";
    constant OP_RDBIT  : std_logic_vector(2 downto 0) := "010";
    constant OP_WRBYTE : std_logic_vector(2 downto 0) := "011";
    constant OP_RDBYTE : std_logic_vector(2 downto 0) := "100";

    -- Phase lengths in 0.5 us ticks, (standard, overdrive). Overdrive samples at tick 3; 4 would hit the tRDV edge.
    type ticks_t is array (0 to 1) of natural;
    constant T_RST_LOW  : ticks_t := (
        960,
        96
    );
    constant T_PRESENCE : ticks_t := (
        140,
        18
    );
    constant T_RST_HIGH : ticks_t := (
        960,
        96
    );
    constant T_W1_LOW   : ticks_t := (
        12,
        2
    );
    constant T_W1_REL   : ticks_t := (
        140 - 12,
        20 - 2
    );
    constant T_W0_LOW   : ticks_t := (
        120,
        16
    );
    constant T_W0_REL   : ticks_t := (
        140 - 120,
        20 - 16
    );
    constant T_RD_LOW   : ticks_t := (
        12,
        2
    );
    constant T_RD_REL   : ticks_t := (
        26 - 12,
        3 - 2
    );
    constant T_RD_FILL  : ticks_t := (
        140 - 26,
        20 - 3
    );
    constant T_REC      : ticks_t := (
        4,
        4
    );

    -- === Functions ===
    -- Picks the standard or overdrive length
    function pick(
        t   : ticks_t;
        ods : std_logic) return natural is
    begin
        if ods = '0' then
            return t(0);
        end if;
        return t(1);
    end function;

    -- === Types ===
    -- Protocol state machine
    type t_ow_state is (
        OW_IDLE,
        R_LOW,
        R_REL,
        R_SAMPLE,
        R_HIGH,
        W_LOW,
        W_REL,
        W_REC,
        RD_LOW,
        RD_REL,
        RD_SAMPLE,
        RD_FILL,
        RD_REC,
        OW_DONE
    );
    signal ow_state : t_ow_state;

    -- === Signal declarations ===
    -- Register file
    signal regs_q  : reg_arr_t;
    signal hw_rd_s : reg_arr_t;
    signal acc_s   : std_logic_vector(0 to NWORDS-1);
    signal sr_rd   : std_logic_vector(31 downto 0);
    signal ow_cr   : std_logic_vector(4 downto 0);
    signal ow_div  : unsigned(15 downto 0);

    -- Command launch and flag-clear requests
    signal cmd_wr         : std_logic;
    signal launch_tgl     : std_logic;
    signal desc_op        : std_logic_vector(2 downto 0);
    signal desc_ods       : std_logic;
    signal desc_tx        : std_logic_vector(7 downto 0);
    signal clr_tcif_tgl   : std_logic;
    signal clr_nopres_tgl : std_logic;
    signal clr_short_tgl  : std_logic;

    -- Synchronizers and edge detection
    signal busy_c2        : std_logic_vector(0 downto 0);
    signal dq_s2          : std_logic_vector(0 downto 0);
    signal req_tgl_d      : std_logic_vector(3 downto 0);
    signal req_tgl_q      : std_logic_vector(3 downto 0);
    signal lnch_prev      : std_logic;
    signal clrtcif_prev   : std_logic;
    signal clrnopres_prev : std_logic;
    signal clrshort_prev  : std_logic;
    signal launch_pulse   : std_logic;
    signal launch_pending : std_logic;
    signal dq_sync        : std_logic;

    -- Tick generator
    signal div_cnt : unsigned(15 downto 0);
    signal tick    : std_logic;

    -- Protocol engine state
    signal phase_cnt      : natural range 0 to 4095;
    signal phase_len      : natural range 0 to 4095;
    signal phase_end      : boolean;
    signal bit_idx        : natural range 0 to 7;
    signal bit_total      : natural range 0 to 8;
    signal latched_op     : std_logic_vector(2 downto 0);
    signal latched_bitval : std_logic;
    signal latched_ods    : std_logic;
    signal latched_tx     : std_logic_vector(7 downto 0);
    signal rx_shift       : std_logic_vector(7 downto 0);
    signal wr_bit_val     : std_logic;
    signal dq_drive_low   : std_logic;
    signal busy           : std_logic;

    -- Status flags
    signal tcif_flag      : std_logic;
    signal pres_flag      : std_logic;
    signal nopres_flag    : std_logic;
    signal short_flag     : std_logic;
    signal nopres_pending : std_logic;

begin

    -- === Registers and outputs ===
    -- Register fields
    ow_cr   <= regs_q(SLOT_CR)(OWERRIE_MSB downto OWEN_LSB);
    ow_div  <= unsigned(regs_q(SLOT_DIV)(OWDIV_MSB downto OWDIV_LSB));
    desc_op <= regs_q(SLOT_CMD)(OWOP_MSB downto OWOP_LSB);

    -- Bit value for the current write slot
    wr_bit_val <= latched_bitval when latched_op = OP_WRBIT else latched_tx(bit_idx);

    -- Combined interrupt
    irq_ow <= (tcif_flag and ow_cr(OWTCIE_LSB)) or ((nopres_flag or short_flag) and ow_cr(OWERRIE_LSB));

    -- DQ is only ever driven low
    OW_DQ_OUT <= '0';
    OW_DQ_DIR <= dq_drive_low;

    -- BUSY reads the raw level: busy_c2 only shifts on bus accesses and would be stale after a launch.
    sr_rd   <= (31 downto OWSHORT_MSB + 1 => '0') & short_flag & nopres_flag &
               pres_flag & tcif_flag & (busy or launch_pending);
    hw_rd_s <= (
        SLOT_RX => (31 downto OWRX_MSB + 1 => '0') & rx_shift,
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
            WIDEWR      => "0100100",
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

    -- === Bus-side requests ===
    -- Turns command and flag-clear writes into toggles
    cmd_wr <= '1' when (acc_s(SLOT_CMD) = '1' and WEn(0) = '0') else '0';

    reg_req: process(resetn, ClkMem)
    begin
        if resetn = '0' then
            desc_ods       <= '0';
            desc_tx        <= (others => '0');
            launch_tgl     <= '0';
            clr_tcif_tgl   <= '0';
            clr_nopres_tgl <= '0';
            clr_short_tgl  <= '0';
        elsif rising_edge(ClkMem) then
            if cmd_wr = '1' then
                desc_ods <= ow_cr(OWODS_LSB);
                desc_tx  <= regs_q(SLOT_TX)(OWTX_MSB downto OWTX_LSB);
                if ow_cr(OWEN_LSB) = '1' and busy_c2(0) = '0' then
                    launch_tgl <= not launch_tgl;
                end if;
            end if;
            if acc_s(SLOT_SR) = '1' and WEn(0) = '0' then
                if wdata(OWTCIF_LSB)   = '1' then clr_tcif_tgl   <= not clr_tcif_tgl;   end if;
                if wdata(OWNOPRES_LSB) = '1' then clr_nopres_tgl <= not clr_nopres_tgl; end if;
                if wdata(OWSHORT_LSB)  = '1' then clr_short_tgl  <= not clr_short_tgl;  end if;
            end if;
        end if;
    end process;

    -- === Clock domain crossing ===
    -- Busy level into the bus domain
    u_sync_busy : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => ClkMem,
            areset => resetn,
            d(0)   => busy,
            q      => busy_c2
        );

    -- Request toggles into the engine domain
    req_tgl_d <= clr_short_tgl & clr_nopres_tgl & clr_tcif_tgl & launch_tgl;

    u_sync_req_tgl : entity work.sync
        generic map (
            WIDTH => 4,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d      => req_tgl_d,
            q      => req_tgl_q
        );

    -- DQ input
    u_sync_ow_dq_in : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => clk,
            areset => resetn,
            d(0)   => OW_DQ_IN,
            q      => dq_s2
        );
    dq_sync <= dq_s2(0);

    -- Remembers the last toggles to find changes
    clk_cdc: process(resetn, clk)
    begin
        if resetn = '0' then
            lnch_prev      <= '0';
            clrtcif_prev   <= '0';
            clrnopres_prev <= '0';
            clrshort_prev  <= '0';
        elsif rising_edge(clk) then
            lnch_prev      <= req_tgl_q(0);
            clrtcif_prev   <= req_tgl_q(1);
            clrnopres_prev <= req_tgl_q(2);
            clrshort_prev  <= req_tgl_q(3);
        end if;
    end process;

    -- New command seen, and command not yet taken
    launch_pulse   <= '1' when req_tgl_q(0) /= lnch_prev else '0';
    launch_pending <= '1' when launch_tgl /= lnch_prev else '0';

    -- === Tick generator ===
    -- Divides clk down to the protocol tick
    timebase: process(resetn, clk)
    begin
        if resetn = '0' then
            div_cnt <= (others => '0');
            tick    <= '0';
        elsif rising_edge(clk) then
            if div_cnt = 0 then
                div_cnt <= ow_div;
                tick    <= '1';
            else
                div_cnt <= div_cnt - 1;
                tick    <= '0';
            end if;
        end if;
    end process;

    -- === Protocol engine ===
    -- Length of the current phase
    phase_length: process(all)
    begin
        case ow_state is
            when R_LOW          => phase_len <= pick(T_RST_LOW, latched_ods);
            when R_REL          => phase_len <= pick(T_PRESENCE, latched_ods);
            when R_HIGH         => phase_len <= pick(T_RST_HIGH, latched_ods);
            when W_LOW =>
                if wr_bit_val = '1' then
                    phase_len <= pick(T_W1_LOW, latched_ods);
                else
                    phase_len <= pick(T_W0_LOW, latched_ods);
                end if;
            when W_REL =>
                if wr_bit_val = '1' then
                    phase_len <= pick(T_W1_REL, latched_ods);
                else
                    phase_len <= pick(T_W0_REL, latched_ods);
                end if;
            when RD_LOW         => phase_len <= pick(T_RD_LOW, latched_ods);
            when RD_REL         => phase_len <= pick(T_RD_REL, latched_ods);
            when RD_FILL        => phase_len <= pick(T_RD_FILL, latched_ods);
            when W_REC | RD_REC => phase_len <= pick(T_REC, latched_ods);
            when others         => phase_len <= 1;
        end case;
    end process;

    -- The phase ends on its last tick
    phase_end <= tick = '1' and phase_cnt = phase_len - 1;

    -- Counts the ticks of a phase
    phase_timer: process(resetn, clk)
    begin
        if resetn = '0' then
            phase_cnt <= 0;
        elsif rising_edge(clk) then
            if phase_end then
                phase_cnt <= 0;
            elsif tick = '1' then
                phase_cnt <= phase_cnt + 1;
            end if;
        end if;
    end process;

    -- Runs reset, write and read slots on DQ
    fsm: process(resetn, clk)
    begin
        if resetn = '0' then
            ow_state       <= OW_IDLE;
            bit_idx        <= 0;
            bit_total      <= 0;
            latched_op     <= (others => '0');
            latched_bitval <= '0';
            latched_ods    <= '0';
            latched_tx     <= (others => '0');
            rx_shift       <= (others => '0');
            dq_drive_low   <= '0';
            busy           <= '0';
            tcif_flag      <= '0';
            pres_flag      <= '0';
            nopres_flag    <= '0';
            short_flag     <= '0';
            nopres_pending <= '0';
        elsif rising_edge(clk) then

            -- The clears come first so a coincident set below wins.
            if req_tgl_q(1) /= clrtcif_prev   then tcif_flag   <= '0'; end if;
            if req_tgl_q(2) /= clrnopres_prev then nopres_flag <= '0'; end if;
            if req_tgl_q(3) /= clrshort_prev  then short_flag  <= '0'; end if;

            case ow_state is

                -- Latch a command and start its first slot
                when OW_IDLE =>
                    if launch_pulse = '1' then
                        latched_op     <= desc_op;
                        latched_bitval <= regs_q(SLOT_CMD)(OWBITVAL_LSB);
                        latched_ods    <= desc_ods;
                        latched_tx     <= desc_tx;
                        bit_idx        <= 0;
                        busy           <= '1';
                        dq_drive_low   <= '1';
                        case desc_op is
                            when OP_RESET =>
                                ow_state <= R_LOW;
                            when OP_WRBIT =>
                                bit_total <= 1;
                                ow_state  <= W_LOW;
                            when OP_WRBYTE =>
                                bit_total <= 8;
                                ow_state  <= W_LOW;
                            when OP_RDBIT =>
                                bit_total <= 1;
                                ow_state  <= RD_LOW;
                            when OP_RDBYTE =>
                                bit_total <= 8;
                                ow_state  <= RD_LOW;
                            when others =>
                                busy         <= '0';
                                dq_drive_low <= '0';
                        end case;
                    end if;

                -- Reset pulse and presence detect
                when R_LOW =>
                    if phase_end then
                        dq_drive_low <= '0';
                        ow_state     <= R_REL;
                    end if;

                when R_REL =>
                    if phase_end then
                        ow_state <= R_SAMPLE;
                    end if;

                when R_SAMPLE =>
                    if dq_sync = '0' then
                        pres_flag      <= '1';
                        nopres_pending <= '0';
                    else
                        pres_flag      <= '0';
                        nopres_pending <= '1';
                    end if;
                    ow_state <= R_HIGH;

                -- Wait out the reset and check for a stuck-low line
                when R_HIGH =>
                    if phase_end then
                        if dq_sync = '0' then
                            short_flag <= '1';
                        elsif nopres_pending = '1' then
                            nopres_flag <= '1';
                        end if;
                        ow_state <= OW_DONE;
                    end if;

                -- Write slot
                when W_LOW =>
                    if phase_end then
                        dq_drive_low <= '0';
                        ow_state     <= W_REL;
                    end if;

                when W_REL =>
                    if phase_end then
                        ow_state <= W_REC;
                    end if;

                -- Read slot
                when RD_LOW =>
                    if phase_end then
                        dq_drive_low <= '0';
                        ow_state     <= RD_REL;
                    end if;

                when RD_REL =>
                    if phase_end then
                        ow_state <= RD_SAMPLE;
                    end if;

                when RD_SAMPLE =>
                    rx_shift(bit_idx) <= dq_sync;
                    ow_state          <= RD_FILL;

                when RD_FILL =>
                    if phase_end then
                        ow_state <= RD_REC;
                    end if;

                -- Recovery time, then the next bit
                when W_REC | RD_REC =>
                    if phase_end then
                        if dq_sync = '0' then
                            short_flag <= '1';
                        end if;
                        if bit_idx = bit_total - 1 then
                            ow_state <= OW_DONE;
                        else
                            bit_idx      <= bit_idx + 1;
                            dq_drive_low <= '1';
                            if ow_state = W_REC then
                                ow_state <= W_LOW;
                            else
                                ow_state <= RD_LOW;
                            end if;
                        end if;
                    end if;

                -- Report completion
                when OW_DONE =>
                    busy         <= '0';
                    tcif_flag    <= '1';
                    dq_drive_low <= '0';
                    ow_state     <= OW_IDLE;

                when others =>
                    ow_state <= OW_IDLE;

            end case;
        end if;
    end process;

end behavioral;
