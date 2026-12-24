-- VestaRV: NFC frame length testbench
-- Reader frames of every length class, intact and with CRC or parity errors,
-- then every reply length the tag can send

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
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

    -- Bytes of the payload window
    function window_bytes return nfc_byte_array is
        variable w : nfc_byte_array(0 to 63);
    begin
        for i in w'range loop
            w(i) := std_logic_vector(to_unsigned(16#40# + 3 * i, 8));
        end loop;
        return w;
    end function;
    constant PAYLOAD : nfc_byte_array(0 to 63) := window_bytes;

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

    -- Reader model: field, frame to send, start and reply
    signal field : std_logic     := '0';
    signal go    : std_logic     := '0';
    signal req   : nfc_request_t := NFC_REQUEST_IDLE;
    signal rsp   : nfc_reply_t;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clock and time limit ===
    clock_gen(clk, PERIOD);
    time_limit("NFC_LEN_TB", 200 ms);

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
            cfg_short          => req.short,
            cfg_bytes          => req.bytes,
            cfg_nbytes         => req.nbytes,
            cfg_partial_bits   => req.partial_bits,
            cfg_append_crc     => req.append_crc,
            cfg_corrupt_parity => req.bad_parity,
            cfg_parity_at      => req.parity_at,
            cfg_corrupt_crc    => req.bad_crc,
            cfg_resp_parity    => req.resp_parity,
            cfg_etu            => ETU,
            cfg_half           => ETU / 2,
            obs_txn_count      => rsp.txn_count,
            obs_saw_response   => rsp.seen,
            obs_fdt_ticks      => rsp.fdt_ticks,
            obs_sof_ok         => rsp.sof_ok,
            obs_nbytes         => rsp.nbytes,
            obs_bytes          => rsp.bytes,
            obs_first_bit      => rsp.first_bit,
            obs_parity_ok      => rsp.parity_ok,
            obs_crc_ok         => rsp.crc_ok
        );

    -- === Test sequence ===
    stim : process
        -- Last value read, and the frame sent or expected
        variable rdw : std_logic_vector(31 downto 0);
        variable b   : nfc_byte_array(0 to NFC_MAX_BYTES - 1);

        -- === Helper procedures ===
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
            crc     : boolean := false;
            par_err : integer := -1;
            is_7bit : boolean := false) is
            variable t : natural;
        begin
            wr(SlotNFCxSR, SR_ALL_FLAGS);
            t := rsp.txn_count;
            nfc_start(
                req,
                go,
                b(0 to n - 1),
                short      => is_7bit,
                crc        => crc,
                bad_parity => par_err >= 0,
                parity_at  => maximum(par_err, 0)
            );
            wait until rsp.txn_count = t + 1 for 5 ms;
            sb.check(rsp.txn_count = t + 1, "the exchange never ends");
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
                sb.check(rdw = x"000000" & want, msg & ": byte " & integer'image(i) & " reads " & img(rdw));
            end loop;
        end procedure;

        -- Checks status, flags and receive window after a frame of n bytes
        procedure check_rx(
            n     : positive;
            crcok : std_logic;
            parok : std_logic;
            msg   : string) is
        begin
            rd(SlotNFCxRXST);
            sb.check(rdw(15 downto 8) = std_logic_vector(to_unsigned(minimum(n, 255), 8)),
                     msg & ": length " & img(rdw(15 downto 8)));
            sb.check(rdw(16) = crcok, msg & ": CRCOK " & std_logic'image(rdw(16)));
            sb.check(rdw(17) = parok, msg & ": PAROK " & std_logic'image(rdw(17)));
            sb.check(rdw(7 downto 0) = b(0), msg & ": command byte");
            rd(SlotNFCxSR);
            sb.check(rdw(5 downto 2) = (not parok) & "001", msg & ": flags " & bin(rdw(5 downto 2)));
            sb.check(rdw(SrBitBUSY) = '0', msg & ": BUSY stuck");
            check_window(n, msg);
        end procedure;

        -- Checks a reply of n bytes against b
        procedure check_reply(
            n   : positive;
            crc : std_logic;
            msg : string) is
        begin
            sb.check(rsp.seen = '1' and rsp.sof_ok = '1', msg & ": no reply");
            sb.check(rsp.nbytes = n, msg & ": reply of " & integer'image(rsp.nbytes) & " bytes");
            sb.check(rsp.parity_ok = '1', msg & ": reply parity");
            sb.check(rsp.crc_ok = '1' or crc = '0', msg & ": reply CRC");
            for i in 0 to n - 1 loop
                sb.check(rsp.bytes(i) = b(i), msg & ": reply byte " & integer'image(i));
            end loop;
            rd(SlotNFCxSR);
            sb.check(rdw(5 downto 2) = "0011", msg & ": flags " & bin(rdw(5 downto 2)));
        end procedure;

        -- Checks the tag state
        procedure check_state(
            s   : natural;
            msg : string) is
        begin
            rd(SlotNFCxSR);
            sb.check(nfc_sr_state(rdw) = s, msg & ": state");
        end procedure;

        -- === Receive ===
        -- One byte, too short for a CRC
        procedure test_single_byte is
        begin
            send(1);
            check_rx(1, '0', '1', "1 byte");
            send(1, par_err => 0);
            check_rx(1, '0', '0', "1 byte, parity error");
        end procedure;

        -- One wrong bit in byte i, which must show as a CRC error
        procedure test_bit_error(
            n   : positive;
            i   : natural;
            bit : natural;
            msg : string) is
        begin
            b(i)(bit) := not b(i)(bit);
            send(n);
            check_rx(n, '0', '1', msg);
            b(i)(bit) := not b(i)(bit);
        end procedure;

        -- One wrong parity bit, in the first and last bytes and around the ninth
        procedure test_parity_errors(n : positive) is
            variable pos : integer;
        begin
            for p in 0 to 4 loop
                case p is
                    when 0      => pos := 0;
                    when 1      => pos := 8;
                    when 2      => pos := 9;
                    when 3      => pos := n - 2;
                    when others => pos := n - 1;
                end case;
                if pos < n and (p < 3 or pos > 9) then
                    send(n, par_err => pos);
                    check_rx(
                        n,
                        '1',
                        '0',
                        integer'image(n) & " bytes, parity error in byte " & integer'image(pos));
                end if;
            end loop;
        end procedure;

        -- A frame of each length, intact and with errors; the data differ from frame to frame
        procedure test_receive(
            n      : positive;
            offset : natural) is
            constant LEN : string := integer'image(n) & " bytes";
        begin
            for i in b'range loop
                b(i) := std_logic_vector(to_unsigned((16#A5# + 29 * i + offset * minimum(i, 1)) mod 256, 8));
            end loop;
            if n = 1 then
                test_single_byte;
                return;
            end if;
            b(0 to n - 1) := nfc_add_crc(b(0 to n - 3));
            send(n);
            check_rx(n, '1', '1', LEN);
            sb.check(rsp.seen = '0', LEN & ": unexpected reply");
            test_bit_error(n, n - 1, 3, LEN & ", bad CRC");
            if n > 3 then
                test_bit_error(n, n - 3, 6, LEN & ", bad data");
            end if;
            test_parity_errors(n);
        end procedure;

        -- === Transmit ===
        -- Answer to request, two bytes
        procedure test_atqa is
        begin
            b(0) := x"26";
            send(1, is_7bit => true);
            b(0 to 1) := (ATQA(7 downto 0), ATQA(15 downto 8));
            check_reply(2, '0', "REQA");
            check_window(0, "REQA");
        end procedure;

        -- Rest of the identity, five bytes down to one
        procedure test_uid is
        begin
            for k in 0 to 4 loop
                b(0 to 6) := nfc_select(UID);
                b(1)      := std_logic_vector(to_unsigned(2 + k, 4)) & x"0";
                send(2 + k);
                b(0 to 4 - k) := b(2 + k to 6);
                check_reply(5 - k, '0', "anticollision with " & integer'image(k) & " bytes known");
            end loop;
        end procedure;

        -- A select command that is too long is not a select command
        procedure test_long_select is
        begin
            b(0 to 6) := nfc_select(UID);
            b(7 to 9) := (others => x"00");
            send(10, crc => true);
            sb.check(rsp.seen = '0', "long SELECT answered");
            check_state(StREADY, "long SELECT");
        end procedure;

        -- Select acknowledge, one byte and its CRC
        procedure test_select is
        begin
            b(0 to 6) := nfc_select(UID);
            send(7, crc => true);
            b(0 to 2) := nfc_add_crc((0 => SAK));
            check_reply(3, '1', "SELECT");
            check_state(StACTIVE, "SELECT");
        end procedure;

        -- The firmware reply is inert
        procedure test_txctl is
        begin
            wr(SlotNFCxTXCTL, x"00000310");
            for i in 1 to 40 * ETU loop
                wait until rising_edge(rf_clk);
                sb.check(rf_tx_en = '0', "TXGO sends a frame");
                exit when rf_tx_en /= '0';
            end loop;
            wr(SlotNFCxTXCTL, x"00000000");
        end procedure;

        -- Payload block, sixteen bytes and their CRC, the longest reply
        procedure test_blocks is
        begin
            for blk in 0 to 15 loop
                b(0 to 1) := (x"30", std_logic_vector(to_unsigned(blk, 8)));
                send(2, crc => true);
                for i in 0 to 15 loop
                    b(i) := PAYLOAD((4 * blk + i) mod 64);
                end loop;
                b(0 to 17) := nfc_add_crc(b(0 to 15));
                check_reply(18, '1', "READ of block " & integer'image(blk));
            end loop;
        end procedure;

    begin
        -- Set the tag up
        reset_pulse(resetn, PERIOD, 6, 6);
        nfc_configure(clk, pbus, UID, ATQA, SAK, FDT, ETU, SUBC);
        nfc_load_window(clk, pbus, PAYLOAD);
        wr(SlotNFCxCR, nfc_mk_cr('1', '1', '1', '1', '1', '1', '1'));
        field <= '1';
        wait for 40 * PERIOD;

        -- Longest first, so that bytes left by a longer frame would show
        for l in LENS'reverse_range loop
            test_receive(LENS(l), 64 * l);
        end loop;

        test_atqa;
        test_uid;
        test_long_select;
        test_select;
        test_txctl;
        test_blocks;
        sb.finish("NFC_LEN_TB");
        wait;
    end process;

end architecture sim;
