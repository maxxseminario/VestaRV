-- VestaRV: model of a 1-Wire target
-- Measures the low pulses of the master, answers them and never drives a high
-- Its settings are taken at a rising edge of cfg_arm, just before each operation

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.onewire_bfm_pkg.all;

entity OneWire_target_model is
    port (
        -- Drive enable of the master, high while it pulls the line low
        mon_dir : in std_logic;

        -- Drive of this model, active when dq_oe is high
        dq_out : out std_logic := '0';
        dq_oe  : out std_logic := '0';

        -- Settings of the next operation
        cfg_op             : in std_logic_vector(2 downto 0) := OW_OP_RESET;
        cfg_ods            : in std_logic                    := '0';
        cfg_present        : in boolean                       := true;
        -- Hold the line low after a reset, to look like a short
        cfg_stuck_low      : in boolean                       := false;
        -- Byte to send, lowest bit first, and the tick length of the bench
        cfg_rd_pattern     : in std_logic_vector(7 downto 0)  := x"A5";
        cfg_tick_period    : in time                          := 20 ns;
        -- Marks each pulse as wrong, to test the check itself
        cfg_corrupt_window : in boolean                       := false;
        cfg_arm            : in std_logic                     := '0';

        -- Received bits, and pulses outside their window
        obs_wbyte     : out std_logic_vector(7 downto 0) := (others => '0');
        obs_wbits     : out natural                       := 0;
        obs_viol_rstl : out std_logic                     := '0';
        obs_viol_w0l  : out std_logic                     := '0';
        obs_viol_w1l  : out std_logic                     := '0';
        obs_viol_rl   : out std_logic                     := '0'
    );
end entity OneWire_target_model;

architecture behavioral of OneWire_target_model is

    -- === Constants ===
    -- Operation in progress
    constant M_IDLE  : natural := 0;
    constant M_RESET : natural := 1;
    constant M_WRITE : natural := 2;
    constant M_READ  : natural := 3;

begin

    -- The line is only ever pulled low
    dq_out <= '0';

    -- === Target response ===
    -- Follows the arm strobe and the drive enable of the master
    resp : process (mon_dir, cfg_arm)
        variable mode     : natural := M_IDLE;
        variable nbits    : natural := 0;
        variable bit_idx  : natural := 0;
        variable t_fall   : time    := 0 ns;
        variable low_dur  : time    := 0 ns;
        variable wbyte    : std_logic_vector(7 downto 0) := (others => '0');

        -- Settings taken at the arm strobe
        variable ods_v     : std_logic := '0';
        variable present_v : boolean   := true;
        variable stuck_v   : boolean   := false;
        variable pattern_v : std_logic_vector(7 downto 0) := (others => '0');
        variable corrupt_v : boolean   := false;
        variable tickp     : time      := 20 ns;

        variable bitv   : std_logic;
        variable thresh : time;
        variable phold  : time;
        variable rhold  : time;
        variable sdelay : time;
    begin
        -- Arm: take the settings and release the line
        if cfg_arm'event and to_X01(cfg_arm) = '1' then
            case cfg_op is
                when OW_OP_RESET  =>
                    mode := M_RESET;
                    nbits := 1;
                when OW_OP_WRBIT  =>
                    mode := M_WRITE;
                    nbits := 1;
                when OW_OP_WRBYTE =>
                    mode := M_WRITE;
                    nbits := 8;
                when OW_OP_RDBIT  =>
                    mode := M_READ;
                    nbits := 1;
                when OW_OP_RDBYTE =>
                    mode := M_READ;
                    nbits := 8;
                when others       =>
                    mode := M_IDLE;
                    nbits := 0;
            end case;
            bit_idx    := 0;
            wbyte      := (others => '0');
            ods_v      := cfg_ods;
            present_v  := cfg_present;
            stuck_v    := cfg_stuck_low;
            pattern_v  := cfg_rd_pattern;
            corrupt_v  := cfg_corrupt_window;
            tickp      := cfg_tick_period;
            obs_wbyte     <= (others => '0');
            obs_wbits     <= 0;
            obs_viol_rstl <= '0';
            obs_viol_w0l  <= '0';
            obs_viol_w1l  <= '0';
            obs_viol_rl   <= '0';
            dq_oe <= '0';

        -- The master starts a pulse
        elsif mon_dir'event and to_X01(mon_dir) = '1' then
            t_fall := now;

        -- The master ends its pulse: check it and answer
        elsif mon_dir'event and to_X01(mon_dir) = '0' then
            low_dur := now - t_fall;

            case mode is

                -- Reset: answer with presence, a stuck line or nothing
                when M_RESET =>
                    if ods_v = '0' then
                        obs_viol_rstl <= ow_win_violation(
                            low_dur,
                            OW_T_RSTL_STD_MIN,
                            OW_T_RSTL_STD_MAX,
                            tickp,
                            corrupt_v);
                    else
                        obs_viol_rstl <= ow_win_violation(
                            low_dur,
                            OW_T_RSTL_OD_MIN,
                            OW_T_RSTL_OD_MAX,
                            tickp,
                            corrupt_v);
                    end if;

                    if stuck_v then
                        if ods_v = '0' then sdelay := OW_STUCK_DELAY_STD * tickp;
                        else                sdelay := OW_STUCK_DELAY_OD * tickp; end if;
                        dq_oe <= '1' after sdelay;
                    elsif present_v then
                        if ods_v = '0' then phold := OW_PRES_HOLD_STD * tickp;
                        else                phold := OW_PRES_HOLD_OD * tickp; end if;
                        dq_oe <= '1', '0' after phold;
                    end if;
                    mode := M_IDLE;

                -- Write: short pulse is a 1, long pulse is a 0
                when M_WRITE =>
                    if ods_v = '0' then thresh := OW_WBIT_THRESH_STD * tickp;
                    else                thresh := OW_WBIT_THRESH_OD * tickp; end if;

                    if low_dur <= thresh then
                        bitv := '1';
                        if ods_v = '0' then
                            obs_viol_w1l <= ow_win_violation(
                                low_dur,
                                OW_T_W1L_STD_MIN,
                                OW_T_W1L_STD_MAX,
                                tickp,
                                corrupt_v);
                        else
                            obs_viol_w1l <= ow_win_violation(
                                low_dur,
                                OW_T_W1L_OD_MIN,
                                OW_T_W1L_OD_MAX,
                                tickp,
                                corrupt_v);
                        end if;
                    else
                        bitv := '0';
                        if ods_v = '0' then
                            obs_viol_w0l <= ow_win_violation(
                                low_dur,
                                OW_T_W0L_STD_MIN,
                                OW_T_W0L_STD_MAX,
                                tickp,
                                corrupt_v);
                        else
                            obs_viol_w0l <= ow_win_violation(
                                low_dur,
                                OW_T_W0L_OD_MIN,
                                OW_T_W0L_OD_MAX,
                                tickp,
                                corrupt_v);
                        end if;
                    end if;

                    wbyte(bit_idx) := bitv;
                    bit_idx := bit_idx + 1;
                    if bit_idx = nbits then
                        obs_wbyte <= wbyte;
                        obs_wbits <= nbits;
                        mode := M_IDLE;
                    end if;

                -- Read: hold the line low to send a 0
                when M_READ =>
                    if ods_v = '0' then
                        obs_viol_rl <= ow_win_violation(
                            low_dur,
                            OW_T_RL_STD_MIN,
                            OW_T_RL_STD_MAX,
                            tickp,
                            corrupt_v);
                    else
                        obs_viol_rl <= ow_win_violation(
                            low_dur,
                            OW_T_RL_OD_MIN,
                            OW_T_RL_OD_MAX,
                            tickp,
                            corrupt_v);
                    end if;

                    if pattern_v(bit_idx) = '0' then
                        if ods_v = '0' then rhold := OW_RD_HOLD_STD * tickp;
                        else                rhold := OW_RD_HOLD_OD * tickp; end if;
                        dq_oe <= '1', '0' after rhold;
                    end if;
                    bit_idx := bit_idx + 1;
                    if bit_idx = nbits then
                        mode := M_IDLE;
                    end if;

                -- Not armed: ignore the pulse
                when others => null;

            end case;
        end if;
    end process resp;

end architecture behavioral;