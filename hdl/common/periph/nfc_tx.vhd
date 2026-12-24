-- VestaRV: transmitter of the NFC controller
-- Counts a reply's bits and folds its CRC, then sends it as Manchester code on the subcarrier, all on rf_clk.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.nfc_pkg.all;

entity nfc_tx is
    port (
        -- Clock, reset, enable and field, in the RF clock
        rf_clk       : in  std_logic;
        resetn       : in  std_logic;
        nfcen_r2     : in  std_logic;
        field_r2     : in  std_logic;

        -- Subcarrier and half bit period
        cfg_subcdiv  : in  std_logic_vector(7 downto 0);
        t_etu_half   : in  std_logic_vector(15 downto 0);

        -- Reply length, first byte, bits already known to the reader, and CRC
        resp_len     : in  natural range 0 to 32;
        resp_start   : in  natural range 0 to 32;
        resp_split   : in  std_logic;
        resp_splitb  : in  natural range 0 to 7;
        resp_appcrc  : in  std_logic;

        -- Reply byte asked for
        byte_ptr     : out natural range 0 to 31;
        src_byte     : in  std_logic_vector(7 downto 0);

        -- Composer, then transmission
        compose_go   : in  std_logic;
        composing    : in  std_logic;
        compose_done : out std_logic;
        tx_start     : in  std_logic;
        tx_active    : out std_logic;
        tx_done      : out std_logic;

        -- RF front end
        rf_txmod     : out std_logic;
        rf_tx_en     : out std_logic
    );
end entity nfc_tx;

architecture rtl of nfc_tx is

    -- === Functions ===
    -- Shifts a byte right by a variable amount
    function shr8(
        b : std_logic_vector(7 downto 0);
        n : natural) return std_logic_vector is
        variable r : std_logic_vector(7 downto 0) := (others => '0');
    begin
        for j in 0 to 7 loop
            if j + n <= 7 then
                r(j) := b(j + n);
            end if;
        end loop;
        return r;
    end function;

    -- === Types ===
    -- Reply composer steps
    type cmp_t is (
        CMP_BYTES,
        CMP_CRCLO,
        CMP_CRCHI,
        CMP_FIN
    );

    -- Transmitter phases
    type txph_t is (
        TXP_IDLE,
        TXP_SOF,
        TXP_DATA,
        TXP_EOF,
        TXP_DONE
    );
    type tfeed_t is (
        TF_BYTES,
        TF_CRCHI,
        TF_DONE
    );

    -- === Signal declarations ===
    -- Reply composer
    signal cmp_ph  : cmp_t;
    signal cmp_k   : natural range 0 to 32;
    signal cmp_wr  : natural range 0 to 511;
    signal crc_cmp : std_logic_vector(15 downto 0);

    -- Transmitter
    signal txph      : txph_t;
    signal subc_lvl  : std_logic;
    signal tx_modnow : std_logic;
    signal tx_sh     : std_logic_vector(8 downto 0);
    signal tx_grp    : natural range 0 to 9;
    signal tx_bptr   : natural range 0 to 31;
    signal tx_fph    : tfeed_t;
    signal tx_nbits  : natural range 0 to 512;
    signal tx_bidx   : natural range 0 to 511;
    signal tx_half   : natural range 0 to 1;
    signal tx_tick   : std_logic_vector(15 downto 0);
    signal t_subc    : std_logic_vector(7 downto 0);
    signal subc_cnt  : std_logic_vector(7 downto 0);

begin

    -- === Reply composer ===
    -- Byte asked for by the composer or the transmitter
    byte_ptr <= cmp_k when composing = '1' else tx_bptr;

    -- Counts the reply's bits and folds its CRC, one byte per cycle on purpose: composing in parallel costs an order of
    -- magnitude more area.
    compose: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            cmp_ph   <= CMP_BYTES;
            cmp_k    <= 0;
            cmp_wr   <= 0;
            crc_cmp  <= (others => '0');
            tx_nbits <= 0;
        elsif rising_edge(rf_clk) then
            if compose_go = '1' then
                cmp_ph  <= CMP_BYTES;
                cmp_k   <= resp_start;
                cmp_wr  <= 0;
                crc_cmp <= x"6363";
            elsif field_r2 = '1' and composing = '1' then
                case cmp_ph is
                    when CMP_BYTES =>
                        if cmp_k < resp_len then
                            cmp_k <= cmp_k + 1;
                            if cmp_k = resp_start and resp_split = '1' then
                                cmp_wr <= cmp_wr + (8 - resp_splitb);
                            else
                                cmp_wr <= cmp_wr + 9;
                            end if;
                            if resp_appcrc = '1' then
                                crc_cmp <= crc_a_byte(crc_cmp, src_byte);
                            end if;
                        elsif resp_appcrc = '1' then
                            cmp_ph <= CMP_CRCLO;
                        else
                            cmp_ph <= CMP_FIN;
                        end if;
                    when CMP_CRCLO =>
                        cmp_wr <= cmp_wr + 9;
                        cmp_ph <= CMP_CRCHI;
                    when CMP_CRCHI =>
                        cmp_wr <= cmp_wr + 9;
                        cmp_ph <= CMP_FIN;
                    when CMP_FIN =>
                        tx_nbits <= cmp_wr;
                end case;
            end if;
        end if;
    end process;

    -- All bits and the CRC of the reply are counted
    compose_done <= bool2sl(cmp_ph = CMP_FIN);

    -- === Transmitter ===
    -- Sends the reply bits with parity and checksum
    tx_encode: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            txph      <= TXP_IDLE;
            tx_active <= '0';
            tx_done   <= '0';
            tx_bidx   <= 0;
            tx_half   <= 0;
            tx_tick   <= (others => '0');
            subc_cnt  <= (others => '0');
            subc_lvl  <= '0';
            t_subc    <= x"08";
            tx_sh     <= (others => '0');
            tx_grp    <= 0;
            tx_bptr   <= 0;
            tx_fph    <= TF_BYTES;
        elsif rising_edge(rf_clk) then
            tx_done <= '0';
            case txph is
                -- Wait for a reply and load its first byte
                when TXP_IDLE =>
                    tx_active <= '0';
                    tx_bptr   <= resp_start;
                    if tx_start = '1' then
                        t_subc    <= cfg_subcdiv;
                        tx_bidx   <= 0;
                        tx_half   <= 0;
                        tx_tick   <= (others => '0');
                        subc_cnt  <= (others => '0');
                        subc_lvl  <= '0';
                        tx_active <= '1';
                        txph      <= TXP_SOF;
                        if resp_split = '1' then
                            tx_sh  <= '0' & shr8(src_byte, resp_splitb);
                            tx_grp <= 8 - resp_splitb;
                        else
                            tx_sh  <= with_parity(src_byte);
                            tx_grp <= 9;
                        end if;
                        tx_bptr <= resp_start + 1;
                        tx_fph  <= TF_BYTES;
                    end if;

                -- Make the subcarrier and step through the bits
                when TXP_SOF | TXP_DATA | TXP_EOF =>
                    if unsigned(subc_cnt) = unsigned(t_subc) - 1 then
                        subc_cnt <= (others => '0');
                        subc_lvl <= not subc_lvl;
                    else
                        subc_cnt <= std_logic_vector(unsigned(subc_cnt) + 1);
                    end if;
                    if unsigned(tx_tick) = unsigned(t_etu_half) - 1 then
                        tx_tick  <= (others => '0');
                        subc_cnt <= (others => '0');
                        subc_lvl <= '0';
                        tx_half  <= 1 - tx_half;
                        if tx_half = 1 then
                            case txph is
                                when TXP_SOF =>
                                    if tx_nbits = 0 then
                                        txph <= TXP_EOF;
                                    else
                                        tx_bidx <= 0;
                                        txph    <= TXP_DATA;
                                    end if;
                                when TXP_DATA =>
                                    if tx_bidx = tx_nbits - 1 then
                                        txph <= TXP_EOF;
                                    else
                                        tx_bidx <= tx_bidx + 1;
                                        if tx_grp > 1 then
                                            tx_sh  <= '0' & tx_sh(8 downto 1);
                                            tx_grp <= tx_grp - 1;
                                        else
                                            tx_grp <= 9;
                                            if tx_fph = TF_BYTES and tx_bptr < resp_len then
                                                tx_sh   <= with_parity(src_byte);
                                                tx_bptr <= tx_bptr + 1;
                                            elsif tx_fph = TF_BYTES then
                                                tx_sh  <= with_parity(crc_cmp(7 downto 0));
                                                tx_fph <= TF_CRCHI;
                                            else
                                                tx_sh  <= with_parity(crc_cmp(15 downto 8));
                                                tx_fph <= TF_DONE;
                                            end if;
                                        end if;
                                    end if;
                                when others =>
                                    txph <= TXP_DONE;
                            end case;
                        end if;
                    else
                        tx_tick <= std_logic_vector(unsigned(tx_tick) + 1);
                    end if;

                -- Report the end of the frame
                when TXP_DONE =>
                    tx_active <= '0';
                    tx_done   <= '1';
                    txph      <= TXP_IDLE;
            end case;
            if field_r2 = '0' then
                txph      <= TXP_IDLE;
                tx_active <= '0';
            end if;
        end if;
    end process;

    -- Subcarrier in the first half of a one or the second half of a zero
    tx_modnow <= '1' when (txph = TXP_SOF  and tx_half = 0) or
                          (txph = TXP_DATA and tx_half = 0 and tx_sh(0) = '1') or
                          (txph = TXP_DATA and tx_half = 1 and tx_sh(0) = '0') else '0';
    rf_txmod <= subc_lvl when tx_modnow = '1' else '0';
    rf_tx_en <= '1' when txph = TXP_SOF or txph = TXP_DATA or txph = TXP_EOF else '0';

end architecture rtl;
