-- VestaRV: receiver of the NFC controller
-- Decodes the reader's modified Miller code into bytes and checks parity and CRC, all on rf_clk.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.nfc_pkg.all;

entity nfc_rx is
    port (
        -- Clock, reset, enable and field, in the RF clock
        rf_clk      : in  std_logic;
        resetn      : in  std_logic;
        nfcen_r2    : in  std_logic;
        field_r2    : in  std_logic;

        -- Demodulated input and bit period
        rf_rx       : in  std_logic;
        cfg_etu     : in  std_logic_vector(7 downto 0);

        -- Frame progress, and half the bit period of this frame
        rx_active   : out std_logic;
        rx_soc      : out std_logic;
        rx_eoc      : out std_logic;
        t_etu_half  : out std_logic_vector(15 downto 0);

        -- Received bytes, the bits after the last whole byte, and the last bit
        rxbuf_mem   : out nfc_bytes_t(0 to 8);
        rx_nbytes   : out natural range 0 to 255;
        rx_win      : out std_logic_vector(8 downto 0);
        last_rx_bit : out std_logic;

        -- Result of the frame
        is_short    : out std_logic;
        shortval    : out std_logic_vector(6 downto 0);
        rx_cmd      : out std_logic_vector(7 downto 0);
        rx_len      : out std_logic_vector(7 downto 0);
        rx_crcok    : out std_logic;
        rx_parok    : out std_logic
    );
end entity nfc_rx;

architecture rtl of nfc_rx is

    -- === Signal declarations ===
    -- Input samples and reset
    signal rx_rstn : std_logic;
    signal rx_s2   : std_logic_vector(0 downto 0);
    signal rx_prev : std_logic;

    -- Bit timing
    signal soc_period   : std_logic;
    signal pause_seen   : std_logic;
    signal pause_second : std_logic;
    signal prev_nopause : std_logic;
    signal etu_cnt      : std_logic_vector(15 downto 0);
    signal t_etu        : std_logic_vector(15 downto 0);
    signal since_pause  : std_logic_vector(16 downto 0);
    signal t_eoc_thresh : std_logic_vector(16 downto 0);

    -- Decoder events
    signal rx_pause : std_logic;
    signal rx_open  : std_logic;
    signal rx_bound : std_logic;
    signal rx_defer : std_logic;
    signal rx_bit   : std_logic;
    signal rx_close : std_logic;

    -- Bit counts, running parity and checksum, with the last two bytes and their checksums
    signal rx_wn      : natural range 0 to 8;
    signal rx_nbits   : natural range 0 to 9;
    signal rx_par_acc : std_logic;
    signal crc_run    : std_logic_vector(15 downto 0);
    signal crc_m1     : std_logic_vector(15 downto 0);
    signal crc_m2     : std_logic_vector(15 downto 0);
    signal rxb_m1     : std_logic_vector(7 downto 0);
    signal rxb_m2     : std_logic_vector(7 downto 0);

begin

    -- === Bit timing ===
    -- Receiver is held in reset while the block is off
    rx_rstn <= resetn and nfcen_r2;

    -- Synchronizes the received signal
    u_sync_rf_rx : entity work.sync
        generic map (
            WIDTH   => 1,
            DEPTH   => 2,
            RST_VAL => "1"
        )
        port map (
            clk    => rf_clk,
            areset => rx_rstn,
            d(0)   => rf_rx,
            q      => rx_s2
        );

    -- Miller decoder: a pause in the second half of a bit period is a 1, in the first half a 0. A period without a
    -- pause is a 0 deferred by one period, and two of them in a row end the frame.
    rx_pause <= rx_prev and not rx_s2(0);
    rx_open  <= field_r2 and not rx_active and rx_pause;
    rx_bound <= field_r2 and rx_active and bool2sl(unsigned(etu_cnt) = unsigned(t_etu) - 1);
    rx_defer <= rx_bound and not soc_period and prev_nopause;
    rx_bit   <= rx_bound and not soc_period and pause_seen;
    rx_close <= (rx_defer and not pause_seen) or
                (field_r2 and rx_active and bool2sl(unsigned(since_pause) >= unsigned(t_eoc_thresh)));

    -- Times the bit periods and finds the start and end of a frame
    rx_timing: process(
        rf_clk,
        resetn,
        nfcen_r2)
        variable etu16 : std_logic_vector(15 downto 0);
        variable half  : std_logic_vector(15 downto 0);
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            rx_prev      <= '1';
            rx_soc       <= '0';
            rx_eoc       <= '0';
            rx_active    <= '0';
            soc_period   <= '0';
            prev_nopause <= '0';
            etu_cnt      <= (others => '0');
            pause_seen   <= '0';
            pause_second <= '0';
            since_pause  <= (others => '0');
            t_etu        <= x"0080";
            t_etu_half   <= x"0040";
            t_eoc_thresh <= '0' & x"0140";
        elsif rising_edge(rf_clk) then
            rx_prev <= rx_s2(0);
            rx_soc  <= rx_open;
            rx_eoc  <= rx_close;

            if field_r2 = '0' or rx_open = '1' then
                rx_active    <= rx_open;
                soc_period   <= rx_open;
                prev_nopause <= '0';
                etu_cnt      <= (others => '0');
                pause_seen   <= '0';
                pause_second <= '0';
                since_pause  <= (others => '0');
            elsif rx_active = '1' then
                rx_active <= not rx_close;
                if rx_pause = '1' then
                    pause_seen   <= '1';
                    pause_second <= bool2sl(unsigned(etu_cnt) >= unsigned(t_etu_half));
                    since_pause  <= (others => '0');
                else
                    since_pause <= std_logic_vector(unsigned(since_pause) + 1);
                end if;
                if rx_bound = '1' then
                    etu_cnt      <= (others => '0');
                    soc_period   <= '0';
                    prev_nopause <= not (soc_period or pause_seen or prev_nopause);
                    pause_seen   <= '0';
                    pause_second <= '0';
                else
                    etu_cnt <= std_logic_vector(unsigned(etu_cnt) + 1);
                end if;
            end if;

            if rx_open = '1' then
                etu16 := x"00" & cfg_etu;
                half  := '0' & etu16(15 downto 1);
                -- start at 4, not 0, so the bit boundary falls clear of a first-half pause
                etu_cnt      <= x"0004";
                t_etu        <= etu16;
                t_etu_half   <= half;
                t_eoc_thresh <= std_logic_vector(resize(unsigned(etu16), 17) + unsigned(etu16) + unsigned(half));
            end if;
        end if;
    end process;

    -- === Bytes and checks ===
    -- Collects the bits into bytes, checks parity and CRC as they arrive, and gives the verdict on the closing edge.
    rx_decode: process(
        rf_clk,
        resetn,
        nfcen_r2)
        variable w     : std_logic_vector(8 downto 0);
        variable wn    : natural range 0 to 8;
        variable wk    : natural range 0 to 8;
        variable nbits : natural range 0 to 9;
        variable nby   : natural range 0 to 255;
        variable bb    : std_logic_vector(7 downto 0);
        variable bm1   : std_logic_vector(7 downto 0);
        variable bm2   : std_logic_vector(7 downto 0);
        variable cv    : std_logic_vector(15 downto 0);
        variable cv1   : std_logic_vector(15 downto 0);
        variable cv2   : std_logic_vector(15 downto 0);
        variable par   : std_logic;
        variable lastb : std_logic;

        -- Clears the collected frame
        procedure open_frame is
        begin
            w     := (others => '0');
            wn    := 0;
            nbits := 0;
            nby   := 0;
            cv    := x"6363";
            cv1   := x"6363";
            cv2   := x"6363";
            bm1   := (others => '0');
            bm2   := (others => '0');
            par   := '1';
            lastb := '0';
        end procedure;

        -- Bytes past the receive buffer are counted and checked, but not stored
        procedure close_byte is
        begin
            bb := w(7 downto 0);
            -- The first byte clears what the previous frame left
            if nby = 0 then
                rxbuf_mem <= (others => (others => '0'));
            end if;
            if nby <= 8 then
                wk := nby;
                rxbuf_mem(wk) <= bb;
            end if;
            if odd_parity(bb) /= w(8) then
                par := '0';
            end if;
            cv2 := cv1;
            cv1 := cv;
            cv  := crc_a_byte(cv, bb);
            bm2 := bm1;
            bm1 := bb;
            if nby < 255 then
                nby := nby + 1;
            end if;
            w  := (others => '0');
            wn := 0;
        end procedure;

        -- Adds a bit and closes the byte when it is full
        procedure insert_bit(b : std_logic) is
        begin
            w(wn) := b;
            lastb := b;
            if nbits < 9 then
                nbits := nbits + 1;
            end if;
            if wn = 8 then
                close_byte;
            else
                wn := wn + 1;
            end if;
        end procedure;
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            rx_win      <= (others => '0');
            rx_wn       <= 0;
            rx_nbits    <= 0;
            rx_nbytes   <= 0;
            crc_run     <= (others => '0');
            crc_m1      <= (others => '0');
            crc_m2      <= (others => '0');
            rxb_m1      <= (others => '0');
            rxb_m2      <= (others => '0');
            rx_par_acc  <= '1';
            last_rx_bit <= '0';
            rx_cmd      <= (others => '0');
            rx_len      <= (others => '0');
            rx_crcok    <= '0';
            rx_parok    <= '0';
            is_short    <= '0';
            shortval    <= (others => '0');
            rxbuf_mem   <= (others => (others => '0'));
        elsif rising_edge(rf_clk) then
            w     := rx_win;
            wn    := rx_wn;
            nbits := rx_nbits;
            nby   := rx_nbytes;
            cv    := crc_run;
            cv1   := crc_m1;
            cv2   := crc_m2;
            bm1   := rxb_m1;
            bm2   := rxb_m2;
            par   := rx_par_acc;
            lastb := last_rx_bit;

            if rx_open = '1' then
                open_frame;
            end if;
            if rx_defer = '1' then
                insert_bit('0');
            end if;
            if rx_bit = '1' then
                insert_bit(pause_second);
            end if;

            rx_win      <= w;
            rx_wn       <= wn;
            rx_nbits    <= nbits;
            rx_nbytes   <= nby;
            crc_run     <= cv;
            crc_m1      <= cv1;
            crc_m2      <= cv2;
            rxb_m1      <= bm1;
            rxb_m2      <= bm2;
            rx_par_acc  <= par;
            last_rx_bit <= lastb;

            -- Result of the frame, short or standard
            if rx_close = '1' then
                if nbits <= 8 then
                    is_short  <= '1';
                    shortval  <= w(6 downto 0);
                    rx_cmd    <= '0' & w(6 downto 0);
                    rx_len    <= x"00";
                    rx_parok  <= '1';
                    rx_crcok  <= '0';
                    rxbuf_mem <= (others => (others => '0'));
                else
                    is_short <= '0';
                    shortval <= (others => '0');
                    rx_cmd   <= rxbuf_mem(0);
                    rx_len   <= uint2slv(nby, 8);
                    rx_parok <= par;
                    rx_crcok <= bool2sl(nby >= 2 and cv2 = bm1 & bm2);
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
