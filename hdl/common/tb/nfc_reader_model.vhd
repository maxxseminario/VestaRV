-- VestaRV: NFC reader model
-- Models an ISO 14443A reader: sends commands and decodes the answer of the tag
-- Shares only the CRC and parity helpers with the bench, no logic with the DUT

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.nfc_bfm_pkg.all;

entity nfc_reader_model is
    generic (
        -- Half period of the RF clock
        RF_HALF : time := 25 ns
    );
    port (
        -- Driven by the reader; a low rf_rx is a pause in the field
        rf_clk       : out std_logic := '0';
        rf_rx        : out std_logic := '1';
        field_detect : out std_logic := '0';

        -- Answer of the tag
        rf_txmod : in std_logic;
        rf_tx_en : in std_logic;

        -- Settings of one transaction, to be held stable; cfg_go starts it
        cfg_field          : in std_logic := '0';
        cfg_go             : in std_logic := '0';

        -- Frame to send: short frame, bytes, extra bits and CRC
        cfg_short          : in boolean   := false;
        cfg_bytes          : in nfc_byte_array(0 to NFC_MAX_BYTES - 1) := (others => (others => '0'));
        cfg_nbytes         : in natural := 0;
        cfg_partial_bits   : in natural := 0;
        cfg_append_crc     : in boolean := false;

        -- Error injection: parity of one byte, or the CRC
        cfg_corrupt_parity : in boolean := false;
        cfg_parity_at      : in natural := 0;
        cfg_corrupt_crc    : in boolean := false;

        -- Parity in the answer
        cfg_resp_parity    : in boolean := true;

        -- Bit timing in RF clocks
        cfg_etu            : in natural := 16;
        cfg_half           : in natural := 8;
        cfg_pause          : in natural := 3;

        -- Results, held until the next start
        obs_busy         : out std_logic := '0';
        obs_txn_count    : out natural   := 0;
        obs_saw_response : out std_logic := '0';
        obs_fdt_ticks    : out natural   := 0;
        obs_sof_ok       : out std_logic := '0';
        obs_nbytes       : out natural   := 0;
        obs_bytes        : out nfc_byte_array(0 to NFC_MAX_BYTES - 1) := (others => (others => '0'));
        obs_nbits        : out natural   := 0;
        obs_first_bit    : out std_logic := '0';
        obs_parity_ok    : out std_logic := '0';
        obs_crc_ok       : out std_logic := '0'
    );
end entity nfc_reader_model;

architecture behavioral of nfc_reader_model is

    -- === Constants and signals ===
    -- Kinds of answer cell: one or start, zero, end
    constant DCELL : natural := 1;
    constant ECELL : natural := 0;
    constant FCELL : natural := 2;

    -- Modulation changes that count as modulated, and the limit on waiting for an answer
    constant EDGE_THRESH : natural := 2;
    constant FDT_GUARD   : natural := 4000;

    -- Internal copy of the generated clock
    signal rf_clk_i : std_logic := '0';

    -- === Helper functions ===
    -- Boolean to logic level
    function to_sl(b : boolean) return std_logic is
    begin
        if b then
            return '1';
        else
            return '0';
        end if;
    end function;

begin

    -- === Clock and field ===
    -- RF clock, which runs even without a field
    rfgen : process
    begin
        rf_clk_i <= '0';
        wait for RF_HALF;
        rf_clk_i <= '1';
        wait for RF_HALF;
    end process;
    rf_clk <= rf_clk_i;

    -- Field level
    field_detect <= cfg_field;

    -- === Reader engine ===
    -- Sends one command and decodes the answer each time cfg_go rises
    reader : process
        -- Timing and coding state
        variable etu_v    : natural;
        variable half_v   : natural;
        variable pause_v  : natural;
        variable prev_one : boolean;
        variable sent_v   : natural;
        variable txn_v    : natural := 0;

        -- Wait n RF clocks
        procedure rf_ticks(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(rf_clk_i);
            end loop;
        end procedure;

        -- Pause in the first half: start, or a 0 after a 0
        procedure send_Z is
        begin
            rf_rx <= '0';
            rf_ticks(pause_v);
            rf_rx <= '1';
            rf_ticks(etu_v - pause_v);
        end procedure;

        -- Pause in the second half: a 1
        procedure send_X is
        begin
            rf_rx <= '1';
            rf_ticks(half_v);
            rf_rx <= '0';
            rf_ticks(pause_v);
            rf_rx <= '1';
            rf_ticks(etu_v - half_v - pause_v);
        end procedure;

        -- No pause: a 0 after a 1, or idle
        procedure send_Y is
        begin
            rf_rx <= '1';
            rf_ticks(etu_v);
        end procedure;

        -- Send one bit
        procedure send_bit(bv : std_logic) is
        begin
            if to_X01(bv) = '1' then
                send_X;
                prev_one := true;
            else
                if prev_one then
                    send_Y;
                else
                    send_Z;
                end if;
                prev_one := false;
            end if;
        end procedure;

        -- Send one byte, low bit first, with odd parity
        procedure send_byte(
            bt          : std_logic_vector(7 downto 0);
            with_parity : boolean) is
            variable par : std_logic;
        begin
            for i in 0 to 7 loop
                send_bit(bt(i));
            end loop;
            if with_parity then
                par := nfc_parity(bt);
                if cfg_corrupt_parity and sent_v = cfg_parity_at then
                    par := not par;
                end if;
                send_bit(par);
                sent_v := sent_v + 1;
            end if;
        end procedure;

        -- Count modulation changes
        procedure count_edges(
            n   : natural;
            cnt : out natural) is
            variable c    : natural := 0;
            variable prev : std_logic;
        begin
            prev := to_X01(rf_txmod);
            for i in 1 to n loop
                wait until rising_edge(rf_clk_i);
                if to_X01(rf_txmod) /= prev then
                    c := c + 1;
                    prev := to_X01(rf_txmod);
                end if;
            end loop;
            cnt := c;
        end procedure;

        -- Decode one cell from its two halves
        procedure decode_cell(
            kind   : out natural;
            bitval : out std_logic) is
            variable e1 : natural;
            variable e2 : natural;
        begin
            count_edges(half_v, e1);
            count_edges(half_v, e2);
            if    e1 >= EDGE_THRESH and e2 <  EDGE_THRESH then
                kind := DCELL;
                bitval := '1';
            elsif e1 <  EDGE_THRESH and e2 >= EDGE_THRESH then
                kind := ECELL;
                bitval := '0';
            elsif e1 <  EDGE_THRESH and e2 <  EDGE_THRESH then
                kind := FCELL;
                bitval := '0';
            else
                kind := DCELL;
                bitval := '1';
            end if;
        end procedure;

        -- Working variables
        variable b        : std_logic_vector(7 downto 0);
        variable crc      : std_logic_vector(15 downto 0);
        variable kind     : natural;
        variable bv       : std_logic;
        variable fdt_v    : natural;
        variable saw      : boolean;
        variable rbytes   : nfc_byte_array(0 to NFC_MAX_BYTES - 1);
        variable bidx     : natural;
        variable nbits_v  : natural;
        variable par_ok   : boolean;
        variable crc_ok   : boolean;
        variable got_first : boolean;
        variable cur      : std_logic_vector(7 downto 0);
        variable byte_ok  : boolean;
        variable pv       : std_logic;
    begin
        rf_rx    <= '1';
        obs_busy <= '0';
        loop
            wait until to_X01(cfg_go) = '1';
            obs_busy <= '1';

            -- Take over the settings and clear the results
            etu_v   := cfg_etu;
            half_v := cfg_half;
            pause_v := cfg_pause;
            prev_one := false;
            sent_v := 0;
            obs_saw_response <= '0';
            obs_sof_ok <= '0';
            obs_nbytes <= 0;
            obs_nbits <= 0;
            obs_first_bit <= '0';
            obs_parity_ok <= '0';
            obs_crc_ok <= '0';
            obs_fdt_ticks <= 0;
            rbytes := (others => (others => '0'));

            -- Send the command, starting with the start symbol
            send_Z;
            prev_one := false;
            if cfg_short then
                b := cfg_bytes(0);

                -- Short frame: seven bits without parity
                for i in 0 to 6 loop
                    send_bit(b(i));
                end loop;
            else
                for j in 0 to cfg_nbytes - 1 loop
                    send_byte(cfg_bytes(j), true);
                end loop;
                if cfg_append_crc then
                    crc := nfc_crc_a(cfg_bytes, cfg_nbytes);
                    if cfg_corrupt_crc then
                        crc := crc xor x"0100";
                    end if;

                    -- CRC, low byte first
                    send_byte(crc(7 downto 0),  true);
                    send_byte(crc(15 downto 8), true);
                end if;
                if cfg_partial_bits > 0 then
                    -- Extra bits without parity
                    b := cfg_bytes(cfg_nbytes);
                    for i in 0 to cfg_partial_bits - 1 loop
                        send_bit(b(i));
                    end loop;
                end if;
            end if;

            -- End of the frame
            rf_rx <= '1';
            rf_ticks(2 * etu_v);

            -- Wait for the answer and measure the delay
            fdt_v := 0;
            saw := false;
            for i in 0 to FDT_GUARD loop
                exit when to_X01(rf_tx_en) = '1';
                wait until rising_edge(rf_clk_i);
                fdt_v := fdt_v + 1;
            end loop;
            saw := (to_X01(rf_tx_en) = '1');
            obs_saw_response <= to_sl(saw);
            obs_fdt_ticks    <= fdt_v;

            if saw then
                bidx := 0;
                nbits_v := 0;
                par_ok := true;
                crc_ok := false;
                got_first := false;

                -- Start cell
                decode_cell(kind, bv);
                obs_sof_ok <= to_sl(kind = DCELL);

                -- Answer bytes until the end cell
                loop
                    byte_ok := true;
                    for i in 0 to 7 loop
                        exit when to_X01(rf_tx_en) = '0';
                        decode_cell(kind, bv);
                        if kind = FCELL then
                            byte_ok := false;
                            exit;
                        end if;
                        cur(i) := bv;
                        nbits_v := nbits_v + 1;
                        if not got_first then
                            got_first := true;
                            obs_first_bit <= bv;
                        end if;
                    end loop;
                    exit when not byte_ok;
                    if cfg_resp_parity then
                        decode_cell(kind, pv);
                        if kind = FCELL then exit; end if;
                        if pv /= nfc_parity(cur) then par_ok := false; end if;
                    end if;
                    rbytes(bidx) := cur;
                    bidx := bidx + 1;
                    exit when bidx >= NFC_MAX_BYTES;
                    exit when to_X01(rf_tx_en) = '0';
                end loop;

                -- Check the CRC over the payload
                if bidx >= 2 then
                    crc := nfc_crc_a(rbytes, bidx - 2);
                    crc_ok := (rbytes(bidx - 2) = crc(7 downto 0)) and
                              (rbytes(bidx - 1) = crc(15 downto 8));
                end if;

                obs_bytes     <= rbytes;
                obs_nbytes    <= bidx;
                obs_nbits     <= nbits_v;
                obs_parity_ok <= to_sl(par_ok);
                obs_crc_ok    <= to_sl(crc_ok);
            end if;

            -- The count changes last, because the bench waits for it
            txn_v := txn_v + 1;
            obs_busy      <= '0';
            obs_txn_count <= txn_v;

                                      -- Do not wait for cfg_go to fall: it already has, and the wait would hang
        end loop;
    end process reader;

end architecture behavioral;
