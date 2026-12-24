-- VestaRV: model of an I3C or legacy I2C target
-- Samples on the rising edge of SCL, drives on the falling edge and never drives a high
-- Handles address assignment and in-band interrupts (IBIs), but no HDR modes

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.i3c_bfm_pkg.all;

entity I3C_target_model is
    port (
        -- Bus lines as the controller sees them
        scl    : in std_logic;
        sda_in : in std_logic;

        -- Drive of this model, active when xx_oe is high
        sda_out : out std_logic := '0';
        sda_oe  : out std_logic := '0';
        scl_out : out std_logic := '0';
        scl_oe  : out std_logic := '0';

        -- Settings, held stable for a whole frame
        cfg_target_addr     : in std_logic_vector(6 downto 0) := "1010000";
        cfg_legacy_mode     : in boolean                      := false;
        cfg_legacy_stretch  : in boolean                      := false;
        -- Bytes the target has to send, and the seed of their pattern
        cfg_num_read_bytes  : in natural                      := 1;
        cfg_read_seed       : in std_logic_vector(7 downto 0) := x"A5";
        -- Corrupts the expected write parity, to test the check itself
        cfg_corrupt_wparity : in boolean                      := false;

        -- Address assignment: enable, and the identity sent during arbitration
        cfg_daa_enable : in boolean                       := false;
        cfg_pid        : in std_logic_vector(47 downto 0) := (others => '0');
        cfg_bcr        : in std_logic_vector(7 downto 0)  := (others => '0');
        cfg_dcr        : in std_logic_vector(7 downto 0)  := (others => '0');

        -- A rising edge starts an IBI; use it only when the bus is idle
        cfg_ibi_trigger  : in std_logic                     := '0';
        cfg_ibi_mdb      : in std_logic_vector(7 downto 0)  := (others => '0');
        cfg_ibi_has_data : in boolean                       := true;

        -- Drops the frame, and with cfg_forget also the assigned address
        cfg_abort  : in std_logic := '0';
        cfg_forget : in std_logic := '0';

        -- Results of a frame, held until the next one
        obs_addr       : out std_logic_vector(6 downto 0) := (others => '0');
        obs_rnw        : out std_logic                    := '0';
        obs_addr_acked : out std_logic                    := '0';
        obs_wdata      : out i3c_byte_array(0 to I3C_MODEL_MAX_BYTES - 1) := (others => (others => '0'));
        obs_wparity_ok : out std_logic_vector(0 to I3C_MODEL_MAX_BYTES - 1) := (others => '1');
        obs_wcount     : out natural := 0;
        obs_rcount     : out natural := 0;
        obs_txn_count  : out natural := 0;

        -- Results of the address assignment
        obs_daa_assigned  : out std_logic                    := '0';
        obs_daa_dynaddr   : out std_logic_vector(6 downto 0) := (others => '0');
        obs_daa_parity_ok : out std_logic                    := '0';

        -- Whether the last IBI was accepted, and the number of finished IBIs
        obs_ibi_acked : out std_logic := '0';
        obs_ibi_count : out natural   := 0
    );
end entity I3C_target_model;

architecture behavioral of I3C_target_model is

    -- Length of the legacy clock stretch
    constant LEGACY_STRETCH_TIME : time := 200 ns;

    -- === Normalized bus lines ===
    -- A change from a released to a driven high is not an edge here
    signal scl_x : std_logic;
    signal sda_x : std_logic;

begin

    scl_x <= to_X01(scl);
    sda_x <= to_X01(sda_in);

    -- === Target responder ===
    -- Follows the bus lines and the IBI trigger
    resp : process (
        scl_x,
        sda_x,
        cfg_ibi_trigger,
        cfg_abort)
        -- State of the frame; edge counts SCL rising edges since START
        variable active   : boolean := false;
        variable edge     : natural := 0;
        variable shift    : std_logic_vector(7 downto 0) := (others => '0');
        variable is_read  : boolean := false;
        variable addr_ok  : boolean := false;
        variable legacy_l : boolean := false;
        -- After its last read byte the model releases SDA until the next START
        variable read_done : boolean := false;

        variable wdata_v  : i3c_byte_array(0 to I3C_MODEL_MAX_BYTES - 1) := (others => (others => '0'));
        variable wpok_v   : std_logic_vector(0 to I3C_MODEL_MAX_BYTES - 1) := (others => '1');
        variable wcount_v : natural := 0;
        variable rcount_v : natural := 0;
        variable txn_v    : natural := 0;

        -- Expected parity, position in the frame and read data
        variable exp_t    : std_logic;
        variable g        : natural;
        variable bp       : natural;
        variable byte_idx : natural;
        variable pat      : std_logic_vector(7 downto 0);

        -- Address assignment; an assigned address lasts across frames
        variable assigned    : boolean := false;
        variable daa_dynaddr : std_logic_vector(6 downto 0) := (others => '0');
        variable daa_round   : boolean := false;
        variable daa_lost    : boolean := false;
        variable daa_id      : std_logic_vector(63 downto 0) := (others => '0');
        -- Address and parity sent by the controller
        variable daa_rx_addr : std_logic_vector(6 downto 0) := (others => '0');
        variable daa_rx_par  : std_logic := '0';

        -- IBI sent by this model; ibi_fall counts SCL falling edges since its START
        variable in_ibi      : boolean := false;
        variable ibi_fall    : natural := 0;
        variable ibi_acked_v : boolean := false;
        variable ibi_cnt     : natural := 0;

        -- Drives SDA to one level
        procedure drive_sda(level : std_logic) is
        begin
            sda_oe  <= '1';
            sda_out <= level;
        end procedure;

        -- Lets go of both lines
        procedure release_bus is
        begin
            sda_oe  <= '0';
            sda_out <= '0';
            scl_oe  <= '0';
            scl_out <= '0';
        end procedure;
    begin
        -- IBIs come first, so that the START of this model is not taken for a frame
        if cfg_abort = '1' then
            active := false;
            in_ibi := false;
            release_bus;
            if cfg_forget = '1' then
                assigned := false;
                obs_daa_assigned <= '0';
            end if;
        elsif cfg_ibi_trigger'event and to_X01(cfg_ibi_trigger) = '1'
           and (not active) and (not in_ibi) and scl_x = '1' then
            in_ibi      := true;
            ibi_fall    := 0;
            ibi_acked_v := false;
            shift       := (others => '0');
            is_read     := false;
            addr_ok     := false;
            read_done   := false;
            daa_round   := false;
            legacy_l    := cfg_legacy_mode;
            wcount_v    := 0;
            rcount_v    := 0;
            -- START
            drive_sda('0');
            scl_oe <= '0';
        elsif in_ibi then
            if scl_x'event and scl_x = '0' then
                -- Set up the next bit: address, read bit, acknowledge slot, then the data byte
                sda_oe <= '0';
                if ibi_fall <= 6 and daa_dynaddr(6 - ibi_fall) = '0' then
                    drive_sda('0');
                elsif ibi_fall >= 9 and ibi_fall <= 16 and ibi_acked_v and cfg_ibi_has_data then
                    drive_sda(cfg_ibi_mdb(16 - ibi_fall));
                end if;
                ibi_fall := ibi_fall + 1;
            elsif scl_x'event and scl_x = '1' then
                -- Sample the address and the acknowledge
                if ibi_fall >= 1 and ibi_fall <= 8 then
                    shift := shift(6 downto 0) & sda_x;
                    -- A lower address of the controller won, so carry on as its target
                    if sda_x = '0' and (ibi_fall = 8 or daa_dynaddr(7 - ibi_fall) = '1') then
                        in_ibi := false;
                        active := true;
                        edge   := ibi_fall;
                    end if;
                elsif ibi_fall = 9 then
                    ibi_acked_v := (sda_x = '0');
                    obs_ibi_acked <= to_sl(ibi_acked_v);
                end if;
            elsif sda_x'event and scl_x = '1' and sda_x = '1' then
                -- STOP ends the IBI
                in_ibi   := false;
                ibi_fall := 0;
                ibi_cnt  := ibi_cnt + 1;
                obs_ibi_count <= ibi_cnt;
                release_bus;
            end if;

        -- START or STOP: SDA moves while SCL is high
        elsif sda_x'event and scl_x = '1' then
            if sda_x = '0' then
                -- START begins a new frame
                edge      := 0;
                shift     := (others => '0');
                is_read   := false;
                addr_ok   := false;
                legacy_l  := cfg_legacy_mode;
                read_done := false;
                wcount_v := 0;
                rcount_v := 0;
                -- New assignment round, but keep an assigned address
                daa_round   := false;
                daa_lost    := false;
                daa_rx_addr := (others => '0');
                daa_id      := cfg_pid & cfg_bcr & cfg_dcr;
                active   := true;
                release_bus;
            else
                -- STOP: show the results of the frame
                if active then
                    txn_v := txn_v + 1;
                    obs_txn_count  <= txn_v;
                    -- Not for a frame between other parties
                    if addr_ok or wcount_v > 0 then
                        obs_wdata      <= wdata_v;
                        obs_wparity_ok <= wpok_v;
                        obs_wcount     <= wcount_v;
                        obs_rcount     <= rcount_v;
                    end if;
                end if;
                active := false;
                release_bus;
            end if;

        -- SCL rises: sample
        elsif active and scl_x'event and scl_x = '1' and daa_round then
            -- Assignment round: identity, then the new address, its parity and the acknowledge
            if edge >= 9 and edge <= 72 then
                -- A lower identity won this bit, so back off for the rest of the round
                if daa_id(72 - edge) = '1' and sda_x = '0' then
                    daa_lost := true;
                end if;
            elsif edge >= 73 and edge <= 79 then
                daa_rx_addr := daa_rx_addr(5 downto 0) & sda_x;
            elsif edge = 80 then
                daa_rx_par := sda_x;
            elsif edge = 81 then
                -- The winner takes the address
                if not daa_lost then
                    assigned    := true;
                    daa_dynaddr := daa_rx_addr;
                    obs_daa_assigned  <= '1';
                    obs_daa_dynaddr   <= daa_rx_addr;
                    obs_daa_parity_ok <= to_sl(daa_rx_par = i3c_parity('0' & daa_rx_addr));
                end if;
            end if;
            edge := edge + 1;

        -- Address and data bytes
        elsif active and scl_x'event and scl_x = '1' then
            g  := edge / 9;
            bp := edge mod 9;

            if bp < 8 then
                -- The model drives read data itself
                if g = 0 or not is_read then
                    shift := shift(6 downto 0) & sda_x;
                end if;
            elsif g > 0 and not is_read then
                -- Byte written: keep it and check its parity, which legacy mode does not have
                if wcount_v < I3C_MODEL_MAX_BYTES then
                    exp_t := i3c_parity(shift);
                    if cfg_corrupt_wparity then
                        exp_t := not exp_t;
                    end if;
                    wdata_v(wcount_v) := shift;
                    wpok_v(wcount_v)  := to_sl(legacy_l or sda_x = exp_t);
                end if;
                wcount_v := wcount_v + 1;
            elsif g > 0 then
                -- Byte read: a legacy target sends until the controller refuses a byte
                if legacy_l and sda_x /= '0' then
                    read_done := true;
                end if;
                rcount_v := rcount_v + 1;
            end if;

            edge := edge + 1;

        -- SCL falls: set up the next bit; SDA is released unless this target has to drive it
        elsif active and scl_x'event and scl_x = '0' then
            g  := edge / 9;
            bp := edge mod 9;
            sda_oe <= '0';

            if read_done then
                -- Released until the next START
                null;

            elsif daa_round and edge >= 9 then
                -- Assignment round: send the identity until it loses, then acknowledge as winner
                if not daa_lost and ((edge <= 72 and daa_id(72 - edge) = '0') or edge = 81) then
                    drive_sda('0');
                end if;

            elsif g = 0 and bp = 8 then
                -- Answer to the address; the broadcast address only while not yet assigned
                is_read := (shift(0) = '1');
                addr_ok := (shift(7 downto 1) = cfg_target_addr) or
                           (assigned and shift(7 downto 1) = daa_dynaddr);
                obs_addr <= shift(7 downto 1);
                obs_rnw  <= shift(0);
                if cfg_daa_enable and shift(7 downto 1) = "1111110" then
                    obs_addr_acked <= to_sl(not assigned);
                    scl_oe         <= '0';
                    if not assigned then
                        drive_sda('0');
                        -- A broadcast read starts an assignment round
                        if is_read then
                            daa_round := true;
                            daa_lost  := false;
                            daa_id    := cfg_pid & cfg_bcr & cfg_dcr;
                        end if;
                    end if;
                elsif addr_ok then
                    obs_addr_acked <= '1';
                    drive_sda('0');
                    if legacy_l and cfg_legacy_stretch then
                        -- Legacy clock stretch
                        scl_oe  <= '1', '0' after LEGACY_STRETCH_TIME;
                        scl_out <= '0';
                    else
                        scl_oe <= '0';
                    end if;
                else
                    obs_addr_acked <= '0';
                end if;

            elsif g > 0 and addr_ok and is_read then
                -- Read data, and the end of the read after the last byte in I3C mode
                byte_idx := g - 1;
                if bp < 8 and (legacy_l or byte_idx < cfg_num_read_bytes) then
                    pat := i3c_read_pattern(cfg_target_addr, cfg_read_seed, byte_idx);
                    drive_sda(pat(7 - bp));
                elsif bp = 8 and not legacy_l and byte_idx = cfg_num_read_bytes - 1 then
                    drive_sda('0');
                    read_done := true;
                end if;

            elsif g > 0 and addr_ok and legacy_l and bp = 8 then
                -- Acknowledge of a legacy write
                drive_sda('0');
            end if;
        end if;
    end process resp;

end architecture behavioral;