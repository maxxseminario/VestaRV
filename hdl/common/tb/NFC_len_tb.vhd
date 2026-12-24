-- VestaRV: NFC frame length testbench
-- Reader frames of every length class, intact and with CRC or parity errors,
-- then every reply length the tag can send

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.nfc_bfm_pkg.all;

entity NFC_len_tb is
end entity NFC_len_tb;

architecture sim of NFC_len_tb is

    -- === Constants ===
    -- Clock periods and compressed protocol timing
    constant PERIOD : time    := 40 ns;
    constant ETU    : natural := 16;
    constant SUBC   : natural := 2;
    constant FDT    : natural := 20;

    -- Frame lengths on air, CRC included
    type len_arr is array (natural range <>) of positive;
    constant LENS : len_arr := (
        1,
        2,
        3,
        8,
        9,
        10,
        11,
        16,
        27,
        28,
        29,
        32,
        33,
        63,
        64,
        65,
        255,
        256
    );

    -- Bytes of a frame that the receive buffer keeps
    constant STORED : positive := 9;

    -- Tag identity
    constant UID  : std_logic_vector(31 downto 0) := x"C4A35271";
    constant ATQA : std_logic_vector(15 downto 0) := x"0344";
    constant SAK  : std_logic_vector(7 downto 0)  := x"20";

    -- === Signal declarations ===
    -- Device under test
    signal clk          : std_logic    := '0';
    signal resetn       : std_logic    := '0';
    signal pbus         : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out    : std_logic_vector(31 downto 0);
    signal irq          : std_logic_vector(4 downto 1);
    signal rf_clk       : std_logic;
    signal rf_rx        : std_logic;
    signal rf_txmod     : std_logic;
    signal rf_tx_en     : std_logic;
    signal field_detect : std_logic;

    -- Frame handed to the reader
    signal field   : std_logic := '0';
    signal go      : std_logic := '0';
    signal short   : boolean   := false;
    signal app_crc : boolean   := false;
    signal bad_par : boolean   := false;
    signal bad_crc : boolean   := false;
    signal nbytes  : natural   := 0;
    signal par_at  : natural   := 0;
    signal frame   : nfc_byte_array(0 to NFC_MAX_BYTES - 1) := (others => (others => '0'));

    -- What the reader saw of the reply
    signal txn_count : natural;
    signal reply_n   : natural;
    signal reply     : nfc_byte_array(0 to NFC_MAX_BYTES - 1);
    signal replied   : std_logic;
    signal sof_ok    : std_logic;
    signal reply_par : std_logic;
    signal reply_crc : std_logic;

begin

    -- === Clock and watchdog ===
    clk <= not clk after PERIOD / 2;

    -- Ends a run that hangs
    watchdog : process
    begin
        wait for 200 ms;
        report "NFC_LEN_TB FAILED: watchdog" severity failure;
        wait;
    end process;

    -- === Device under test ===
    -- NFC peripheral
    dut : entity work.NFC
        port map (
            clk          => clk,
            resetn       => resetn,
            irq_field    => irq(1),
            irq_rxf      => irq(2),
            irq_txdone   => irq(3),
            irq_crcerr   => irq(4),
            ClkMem       => clk,
            EnMemPeriph  => pbus.en_mem,
            WEn          => pbus.wen,
            MABPart      => pbus.addr_periph,
            wdata        => pbus.write_data,
            rdata_out    => rdata_out,
            rf_clk       => rf_clk,
            field_detect => field_detect,
            rf_rx        => rf_rx,
            rf_txmod     => rf_txmod,
            rf_tx_en     => rf_tx_en,
            afe_en       => open,
            evt_field    => open,
            evt_rxframe  => open
        );

    -- Reader
    reader : entity work.nfc_reader_model
        port map (
            rf_clk             => rf_clk,
            rf_rx              => rf_rx,
            field_detect       => field_detect,
            rf_txmod           => rf_txmod,
            rf_tx_en           => rf_tx_en,
            cfg_field          => field,
            cfg_go             => go,
            cfg_short          => short,
            cfg_bytes          => frame,
            cfg_nbytes         => nbytes,
            cfg_append_crc     => app_crc,
            cfg_corrupt_parity => bad_par,
            cfg_parity_at      => par_at,
            cfg_corrupt_crc    => bad_crc,
            cfg_etu            => ETU,
            cfg_half           => ETU / 2,
            obs_txn_count      => txn_count,
            obs_saw_response   => replied,
            obs_sof_ok         => sof_ok,
            obs_nbytes         => reply_n,
            obs_bytes          => reply,
            obs_parity_ok      => reply_par,
            obs_crc_ok         => reply_crc
        );

    -- === Test sequence ===
    stim : process
        variable rdw    : std_logic_vector(31 downto 0);
        variable errs   : natural := 0;
        variable checks : natural := 0;
        variable b      : nfc_byte_array(0 to NFC_MAX_BYTES - 1);
        variable c      : std_logic_vector(15 downto 0);
        variable len    : std_logic_vector(7 downto 0);
        variable pos    : integer;

        -- === Helper procedures ===
        -- Counts a failure and prints it
        procedure check(
            ok  : boolean;
            msg : string) is
        begin
            checks := checks + 1;
            if not ok then
                errs := errs + 1;
                report "NFC_LEN_TB: " & msg severity warning;
            end if;
        end procedure;

        -- Register write
        procedure wr(
            slot : natural;
            d    : std_logic_vector(31 downto 0)) is
        begin
            bus_write(clk, pbus, slot, d);
        end procedure;

        -- Register read into rdw
        procedure rd(slot : natural) is
        begin
            bus_read(clk, pbus, rdata_out, slot, rdw);
        end procedure;

        -- Sends the first n bytes of b and waits for the end of the exchange
        procedure send(
            n       : natural;
            crc     : boolean := true;
            crc_bad : boolean := false;
            par_err : integer := -1;
            is_7bit : boolean := false) is
            variable t : natural;
        begin
            wr(SlotNFCxSR, x"0000003E");
            t       := txn_count;
            frame   <= b;
            nbytes  <= n;
            app_crc <= crc;
            bad_crc <= crc_bad;
            bad_par <= par_err >= 0;
            par_at  <= maximum(par_err, 0);
            short   <= is_7bit;
            wait for 1 ns;
            go <= '1';
            wait for 1 ns;
            go <= '0';
            wait until txn_count = t + 1 for 5 ms;
            check(txn_count = t + 1, "the exchange never ends");
            wait for 20 * PERIOD;
        end procedure;

        -- Checks the stored bytes of a frame, then zeros to the end of the window
        procedure check_window(
            n   : natural;
            msg : string) is
            variable want : std_logic_vector(7 downto 0);
        begin
            wr(SlotNFCxIDX, nfc_mk_idx(0, '1', '1'));
            for i in 0 to 63 loop
                want := x"00";
                if i < minimum(n, STORED) then
                    want := b(i);
                end if;
                rd(SlotNFCxDATA);
                check(rdw = x"000000" & want,
                      msg & ": byte " & integer'image(i) & " reads " & integer'image(to_integer(signed(rdw))));
            end loop;
        end procedure;

        -- Checks status, flags and receive window after a frame of n bytes
        procedure check_rx(
            n     : positive;
            crcok : std_logic;
            parok : std_logic;
            msg   : string) is
        begin
            len := std_logic_vector(to_unsigned(minimum(n, 255), 8));
            rd(SlotNFCxRXST);
            check(rdw(15 downto 8) = len, msg & ": length " & integer'image(to_integer(unsigned(rdw(15 downto 8)))));
            check(rdw(16) = crcok, msg & ": CRCOK " & std_logic'image(rdw(16)));
            check(rdw(17) = parok, msg & ": PAROK " & std_logic'image(rdw(17)));
            check(rdw(7 downto 0) = b(0), msg & ": command byte");
            rd(SlotNFCxSR);
            check(rdw(5 downto 2) = (not parok) & "001",
                  msg & ": flags " & integer'image(to_integer(unsigned(rdw(5 downto 2)))));
            check(rdw(SrBitBUSY) = '0', msg & ": BUSY stuck");
            check_window(n, msg);
        end procedure;

        -- Checks a reply of n bytes against b
        procedure check_reply(
            n   : positive;
            crc : std_logic;
            msg : string) is
        begin
            check(replied = '1' and sof_ok = '1', msg & ": no reply");
            check(reply_n = n, msg & ": reply of " & integer'image(reply_n) & " bytes");
            check(reply_par = '1', msg & ": reply parity");
            check(reply_crc = '1' or crc = '0', msg & ": reply CRC");
            for i in 0 to n - 1 loop
                check(reply(i) = b(i), msg & ": reply byte " & integer'image(i));
            end loop;
            rd(SlotNFCxSR);
            check(rdw(5 downto 2) = "0011", msg & ": flags " & integer'image(to_integer(unsigned(rdw(5 downto 2)))));
        end procedure;

        -- Checks the tag state
        procedure check_state(
            s   : natural;
            msg : string) is
        begin
            rd(SlotNFCxSR);
            check(to_integer(unsigned(rdw(11 downto 8))) = s, msg & ": state");
        end procedure;

        -- Loads a select command for this tag
        procedure mk_select is
        begin
            b(0) := x"93";
            b(1) := x"70";
            for i in 0 to 3 loop
                b(2 + i) := UID(8 * i + 7 downto 8 * i);
            end loop;
            b(6) := nfc_bcc(b(2), b(3), b(4), b(5));
        end procedure;

    begin
        -- Set the tag up
        wait for 6 * PERIOD + 1 ns;
        resetn <= '1';
        wait for 6 * PERIOD;
        wr(SlotNFCxUID, UID);
        wr(SlotNFCxCFG, nfc_mk_cfg(ATQA, SAK));
        wr(SlotNFCxTIM, nfc_mk_tim(FDT, ETU, SUBC));
        wr(SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
        for i in 0 to 63 loop
            wr(SlotNFCxDATA, std_logic_vector(to_unsigned(16#40# + 3 * i, 32)));
        end loop;
        wr(SlotNFCxCR, nfc_mk_cr('1', '1', '1', '1', '1', '1', '1'));
        field <= '1';
        wait for 40 * PERIOD;

        -- === Receive ===
        -- Longest first, so that bytes left by a longer frame would show
        for l in LENS'reverse_range loop
            -- Bytes that differ from frame to frame, the CRC last
            for i in b'range loop
                b(i) := std_logic_vector(to_unsigned((16#A5# + 29 * i + 64 * l * minimum(i, 1)) mod 256, 8));
            end loop;
            if LENS(l) = 1 then
                send(1, false);
                check_rx(1, '0', '1', "1 byte");
                send(1, false, false, 0);
                check_rx(1, '0', '0', "1 byte, parity error");
                next;
            end if;
            c                := nfc_crc_a(b, LENS(l) - 2);
            b(LENS(l) - 2)   := c(7 downto 0);
            b(LENS(l) - 1)   := c(15 downto 8);
            send(LENS(l), false);
            check_rx(LENS(l), '1', '1', integer'image(LENS(l)) & " bytes");
            check(replied = '0', integer'image(LENS(l)) & " bytes: unexpected reply");

            -- One wrong bit in the CRC, then in a data byte
            b(LENS(l) - 1)(3) := not b(LENS(l) - 1)(3);
            send(LENS(l), false);
            check_rx(LENS(l), '0', '1', integer'image(LENS(l)) & " bytes, bad CRC");
            b(LENS(l) - 1)(3) := not b(LENS(l) - 1)(3);
            if LENS(l) > 3 then
                b(LENS(l) - 3)(6) := not b(LENS(l) - 3)(6);
                send(LENS(l), false);
                check_rx(LENS(l), '0', '1', integer'image(LENS(l)) & " bytes, bad data");
                b(LENS(l) - 3)(6) := not b(LENS(l) - 3)(6);
            end if;

            -- One wrong parity bit, in the first and last bytes and around the ninth
            for p in 0 to 4 loop
                case p is
                    when 0      => pos := 0;
                    when 1      => pos := 8;
                    when 2      => pos := 9;
                    when 3      => pos := LENS(l) - 2;
                    when others => pos := LENS(l) - 1;
                end case;
                if pos < LENS(l) and (p < 3 or pos > 9) then
                    send(LENS(l), false, false, pos);
                    check_rx(
                        LENS(l),
                        '1',
                        '0',
                        integer'image(LENS(l)) & " bytes, parity error in byte " & integer'image(pos));
                end if;
            end loop;
        end loop;

        -- === Transmit ===
        -- Answer to request, two bytes
        b(0) := x"26";
        send(1, false, false, -1, true);
        b(0 to 1) := (ATQA(7 downto 0), ATQA(15 downto 8));
        check_reply(2, '0', "REQA");
        check_window(0, "REQA");

        -- Rest of the identity, five bytes down to one
        for k in 0 to 4 loop
            mk_select;
            b(1) := std_logic_vector(to_unsigned(2 + k, 4)) & x"0";
            send(2 + k, false);
            b(0 to 4 - k) := b(2 + k to 6);
            if k = 0 then
                mk_select;
                b(0 to 4) := b(2 to 6);
            end if;
            check_reply(5 - k, '0', "anticollision with " & integer'image(k) & " bytes known");
        end loop;

        -- A select command that is too long is not a select command
        mk_select;
        b(7 to 9) := (others => x"00");
        send(10);
        check(replied = '0', "long SELECT answered");
        check_state(StREADY, "long SELECT");

        -- Select acknowledge, one byte and its CRC
        mk_select;
        send(7);
        c         := nfc_crc_a((0 => SAK), 1);
        b(0 to 2) := (SAK, c(7 downto 0), c(15 downto 8));
        check_reply(3, '1', "SELECT");
        check_state(StACTIVE, "SELECT");

        -- The firmware reply is inert
        wr(SlotNFCxTXCTL, x"00000310");
        for i in 1 to 40 * ETU loop
            wait until rising_edge(rf_clk);
            check(rf_tx_en = '0', "TXGO sends a frame");
            exit when rf_tx_en /= '0';
        end loop;
        wr(SlotNFCxTXCTL, x"00000000");

        -- Payload block, sixteen bytes and their CRC, the longest reply
        for blk in 0 to 15 loop
            b(0 to 1) := (x"30", std_logic_vector(to_unsigned(blk, 8)));
            send(2);
            for i in 0 to 15 loop
                b(i) := std_logic_vector(to_unsigned((16#40# + 3 * ((4 * blk + i) mod 64)) mod 256, 8));
            end loop;
            c           := nfc_crc_a(b, 16);
            b(16 to 17) := (c(7 downto 0), c(15 downto 8));
            check_reply(18, '1', "READ of block " & integer'image(blk));
        end loop;

        -- Final verdict
        if errs = 0 then
            report "NFC_LEN_TB PASS, " & integer'image(checks) & " checks" severity note;
        else
            report "NFC_LEN_TB FAILED, " & integer'image(errs) & " of " & integer'image(checks) & " checks"
                severity error;
        end if;
        stop;
        wait;
    end process;

end architecture sim;