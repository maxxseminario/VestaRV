-- VestaRV: NFC controller
-- ISO/IEC 14443-3 Type A tag emulation: the digital protocol engine only, the RF front end being off-die behind the
-- rf_* pins. EnMemPeriph and WEn are active-low.
-- nfc_regs_block holds the registers on ClkMem and clk. The rest runs on rf_clk: nfc_rx decodes a frame, the protocol
-- in this file chooses the reply, and nfc_tx sends it.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.nfc_pkg.all;

entity NFC is
    port (
        -- Clock and reset
        clk          : in  std_logic;
        resetn       : in  std_logic;

        -- Interrupts
        irq_field    : out std_logic;
        irq_rxf      : out std_logic;
        irq_txdone   : out std_logic;
        irq_crcerr   : out std_logic;

        -- Register bus
        ClkMem       : in  std_logic;
        EnMemPeriph  : in  std_logic;
        WEn          : in  std_logic_vector(3 downto 0);
        MABPart      : in  std_logic_vector(7 downto 2);
        wdata        : in  std_logic_vector(31 downto 0);
        rdata_out    : out std_logic_vector(31 downto 0);

        -- RF front end
        rf_clk       : in  std_logic;
        field_detect : in  std_logic;
        rf_rx        : in  std_logic;
        rf_txmod     : out std_logic;
        rf_tx_en     : out std_logic;
        afe_en       : out std_logic;

        -- Event fabric
        evt_field    : out std_logic;
        evt_rxframe  : out std_logic
    );
end NFC;

architecture behavioral of NFC is

    -- === Types ===
    -- Tag states of the protocol
    type iso_t is (
        POWER_OFF,
        ISO_IDLE,
        ISO_READY,
        ISO_ACTIVE,
        ISO_HALT
    );
    signal iso_state : iso_t;

    -- Steps from a received frame to its reply
    type act_t is (
        ACT_LISTEN,
        ACT_PARSE,
        ACT_DECIDE,
        ACT_FDT,
        ACT_COMPOSE,
        ACT_TX,
        ACT_TXWAIT
    );
    signal act : act_t;

    -- Source of the reply bytes
    type rsrc_t is (
        RS_ATQA,
        RS_UID,
        RS_SAK,
        RS_PAY
    );

    -- Reply and next state chosen for a frame
    type decision_t is record
        reply  : std_logic;
        src    : rsrc_t;
        len    : natural range 0 to 32;
        start  : natural range 0 to 4;
        split  : std_logic;
        splitb : natural range 0 to 7;
        appcrc : std_logic;
        crcerr : std_logic;
        state  : iso_t;
    end record;
    constant DEC_NONE : decision_t := (
        reply  => '0',
        src    => RS_ATQA,
        len    => 0,
        start  => 0,
        split  => '0',
        splitb => 0,
        appcrc => '0',
        crcerr => '0',
        state  => POWER_OFF
    );

    -- === Signal declarations ===
    -- Settings from the registers
    signal nfcen        : std_logic;
    signal listen_bit   : std_logic;
    signal autoread_bit : std_logic;
    signal cfg_uid      : std_logic_vector(31 downto 0);
    signal cfg_atqa     : std_logic_vector(15 downto 0);
    signal cfg_sak      : std_logic_vector(7 downto 0);
    signal cfg_fdt      : std_logic_vector(15 downto 0);
    signal cfg_etu      : std_logic_vector(7 downto 0);
    signal cfg_subcdiv  : std_logic_vector(7 downto 0);

    -- Requests, field and payload byte from the registers
    signal field_live   : std_logic;
    signal halt_req_tgl : std_logic;
    signal pay_wr_tgl   : std_logic;
    signal pay_byte     : std_logic_vector(7 downto 0);

    -- Control in the RF clock
    signal nfcen_r1   : std_logic;
    signal nfcen_r2   : std_logic;
    signal listen_r1  : std_logic;
    signal listen_r2  : std_logic;
    signal field_r1   : std_logic;
    signal field_r2   : std_logic;
    signal halt_r1    : std_logic;
    signal halt_r2    : std_logic;
    signal halt_rprev : std_logic;
    signal halt_pulse : std_logic;

    -- Event levels, status and toggles for the registers
    signal rf_rxframe_lvl : std_logic;
    signal rf_txdone_lvl  : std_logic;
    signal rf_crcerr_lvl  : std_logic;
    signal rf_parerr_lvl  : std_logic;
    signal rf_evt_lvl     : std_logic_vector(3 downto 0);
    signal rf_busy        : std_logic;
    signal rf_halted      : std_logic;
    signal rf_state       : std_logic_vector(3 downto 0);
    signal rx_pub_ev      : std_logic;
    signal dbg_ev         : std_logic;
    signal rx_pub_tgl     : std_logic;
    signal dbg_tgl        : std_logic;
    signal nfcen_rprev    : std_logic;
    signal rx_frame_count : std_logic_vector(15 downto 0);
    signal tx_frame_count : std_logic_vector(15 downto 0);

    -- Received frame
    signal rx_active   : std_logic;
    signal rx_soc      : std_logic;
    signal rx_eoc      : std_logic;
    signal t_etu_half  : std_logic_vector(15 downto 0);
    signal rxbuf_mem   : nfc_bytes_t(0 to 8);
    signal rx_nbytes   : natural range 0 to 255;
    signal rx_win      : std_logic_vector(8 downto 0);
    signal last_rx_bit : std_logic;
    signal is_short    : std_logic;
    signal shortval    : std_logic_vector(6 downto 0);
    signal rx_cmd      : std_logic_vector(7 downto 0);
    signal rx_len      : std_logic_vector(7 downto 0);
    signal rx_crcok    : std_logic;
    signal rx_parok    : std_logic;

    -- Settings held for the current frame
    signal t_uid      : std_logic_vector(31 downto 0);
    signal t_atqa     : std_logic_vector(15 downto 0);
    signal t_sak      : std_logic_vector(7 downto 0);
    signal t_fdt      : std_logic_vector(15 downto 0);
    signal t_autoread : std_logic;
    signal bcc_s      : std_logic_vector(7 downto 0);

    -- Frame decision
    signal dec        : decision_t;
    signal ac_match   : std_logic;
    signal sel_match  : std_logic;
    signal ac_nfull   : natural range 0 to 4;
    signal ac_rbits   : natural range 0 to 7;
    signal respond    : std_logic;
    signal fdt_cnt    : std_logic_vector(16 downto 0);
    signal fdt_done   : std_logic;
    signal reply_drop : std_logic;
    signal do_respond : std_logic;
    signal next_state : iso_t;

    -- Reply
    signal resp_src    : rsrc_t;
    signal resp_len    : natural range 0 to 32;
    signal resp_start  : natural range 0 to 32;
    signal resp_split  : std_logic;
    signal resp_splitb : natural range 0 to 7;
    signal resp_appcrc : std_logic;
    signal byte_ptr    : natural range 0 to 31;
    signal src_byte    : std_logic_vector(7 downto 0);

    -- Transmitter
    signal compose_go   : std_logic;
    signal composing    : std_logic;
    signal compose_done : std_logic;
    signal tx_start     : std_logic;
    signal tx_active    : std_logic;
    signal tx_done      : std_logic;

    -- Payload copy
    signal pay_copy  : std_logic;
    signal pay_mark  : std_logic;
    signal pay_dirty : std_logic;
    signal pay_busy  : std_logic;
    signal pay_wait  : natural range 0 to 7;
    signal pay_wr_s2 : std_logic_vector(0 downto 0);
    signal paybuf    : nfc_bytes_t(0 to 15);
    signal pay_ptr   : natural range 0 to 63;
    signal pay_wi    : natural range 0 to 15;

begin

    -- === Registers, receiver and transmitter ===
    -- Registers, flags, interrupts and payload window
    u_regs_block: entity work.nfc_regs_block
        port map (
            clk            => clk,
            rf_clk         => rf_clk,
            resetn         => resetn,
            irq_field      => irq_field,
            irq_rxf        => irq_rxf,
            irq_txdone     => irq_txdone,
            irq_crcerr     => irq_crcerr,
            ClkMem         => ClkMem,
            EnMemPeriph    => EnMemPeriph,
            WEn            => WEn,
            MABPart        => MABPart,
            wdata          => wdata,
            rdata_out      => rdata_out,
            evt_field      => evt_field,
            evt_rxframe    => evt_rxframe,
            field_detect   => field_detect,
            afe_en         => afe_en,
            field_live     => field_live,
            nfcen          => nfcen,
            listen_bit     => listen_bit,
            autoread_bit   => autoread_bit,
            halt_req_tgl   => halt_req_tgl,
            pay_wr_tgl     => pay_wr_tgl,
            cfg_uid        => cfg_uid,
            cfg_atqa       => cfg_atqa,
            cfg_sak        => cfg_sak,
            cfg_fdt        => cfg_fdt,
            cfg_etu        => cfg_etu,
            cfg_subcdiv    => cfg_subcdiv,
            pay_ptr        => pay_ptr,
            pay_byte       => pay_byte,
            rf_evt_lvl     => rf_evt_lvl,
            rf_busy        => rf_busy,
            rf_halted      => rf_halted,
            rf_state       => rf_state,
            rx_pub_tgl     => rx_pub_tgl,
            rxbuf_mem      => rxbuf_mem,
            rx_cmd         => rx_cmd,
            rx_len         => rx_len,
            rx_crcok       => rx_crcok,
            rx_parok       => rx_parok,
            dbg_tgl        => dbg_tgl,
            rx_frame_count => rx_frame_count,
            tx_frame_count => tx_frame_count
        );

    -- Receive decoder
    u_rx: entity work.nfc_rx
        port map (
            rf_clk      => rf_clk,
            resetn      => resetn,
            nfcen_r2    => nfcen_r2,
            field_r2    => field_r2,
            rf_rx       => rf_rx,
            cfg_etu     => cfg_etu,
            rx_active   => rx_active,
            rx_soc      => rx_soc,
            rx_eoc      => rx_eoc,
            t_etu_half  => t_etu_half,
            rxbuf_mem   => rxbuf_mem,
            rx_nbytes   => rx_nbytes,
            rx_win      => rx_win,
            last_rx_bit => last_rx_bit,
            is_short    => is_short,
            shortval    => shortval,
            rx_cmd      => rx_cmd,
            rx_len      => rx_len,
            rx_crcok    => rx_crcok,
            rx_parok    => rx_parok
        );

    -- Transmit encoder
    u_tx: entity work.nfc_tx
        port map (
            rf_clk       => rf_clk,
            resetn       => resetn,
            nfcen_r2     => nfcen_r2,
            field_r2     => field_r2,
            cfg_subcdiv  => cfg_subcdiv,
            t_etu_half   => t_etu_half,
            resp_len     => resp_len,
            resp_start   => resp_start,
            resp_split   => resp_split,
            resp_splitb  => resp_splitb,
            resp_appcrc  => resp_appcrc,
            byte_ptr     => byte_ptr,
            src_byte     => src_byte,
            compose_go   => compose_go,
            composing    => composing,
            compose_done => compose_done,
            tx_start     => tx_start,
            tx_active    => tx_active,
            tx_done      => tx_done,
            rf_txmod     => rf_txmod,
            rf_tx_en     => rf_tx_en
        );

    -- === Clock domain crossing ===
    -- Brings the control bits and field level to the RF clock
    rfsync: process(rf_clk, resetn)
    begin
        if resetn = '0' then
            nfcen_r1   <= '0';
            nfcen_r2   <= '0';
            listen_r1  <= '0';
            listen_r2  <= '0';
            field_r1   <= '0';
            field_r2   <= '0';
            halt_r1    <= '0';
            halt_r2    <= '0';
            halt_rprev <= '0';
        elsif rising_edge(rf_clk) then
            nfcen_r1   <= nfcen;
            nfcen_r2   <= nfcen_r1;
            listen_r1  <= listen_bit;
            listen_r2  <= listen_r1;
            field_r1   <= field_live;
            field_r2   <= field_r1;
            halt_r1    <= halt_req_tgl;
            halt_r2    <= halt_r1;
            halt_rprev <= halt_r2;
        end if;
    end process;
    halt_pulse <= halt_r2 xor halt_rprev;

    -- Brings the payload write toggle to the RF clock
    u_sync_pay_wr_tgl : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => rf_clk,
            areset => resetn,
            d(0)   => pay_wr_tgl,
            q      => pay_wr_s2
        );

    -- Tells the register clock about new frames and counts
    rf_pub_proc: process(rf_clk, resetn)
    begin
        if resetn = '0' then
            rx_pub_tgl  <= '0';
            dbg_tgl     <= '0';
            nfcen_rprev <= '0';
        elsif rising_edge(rf_clk) then
            nfcen_rprev <= nfcen_r2;
            if rx_pub_ev = '1' or (nfcen_rprev = '1' and nfcen_r2 = '0') then
                rx_pub_tgl <= not rx_pub_tgl;
            end if;
            if dbg_ev = '1' or (nfcen_rprev = '1' and nfcen_r2 = '0') then
                dbg_tgl <= not dbg_tgl;
            end if;
        end if;
    end process;

    -- === Status to the registers ===
    -- Event levels
    rf_evt_lvl <= rf_parerr_lvl & rf_crcerr_lvl & rf_txdone_lvl & rf_rxframe_lvl;

    -- Busy, halted and tag state from the protocol core
    rf_busy   <= '1' when rx_active = '1' or rx_eoc = '1' or tx_active = '1' or act /= ACT_LISTEN else '0';
    rf_halted <= '1' when iso_state = ISO_HALT else '0';
    rf_state  <= x"0" when iso_state = POWER_OFF else
                 x"1" when iso_state = ISO_IDLE  else
                 x"2" when iso_state = ISO_READY else
                 x"3" when iso_state = ISO_ACTIVE else x"4";

    -- === Reply bytes ===
    -- Check byte of the tag identity
    bcc_s <= t_uid(7 downto 0) xor t_uid(15 downto 8) xor t_uid(23 downto 16) xor t_uid(31 downto 24);

    -- Selects the reply byte
    src_byte_mux: process(
        resp_src,
        byte_ptr,
        t_atqa,
        t_sak,
        t_uid,
        bcc_s,
        paybuf)
    begin
        case resp_src is
            when RS_ATQA =>
                if byte_ptr = 0 then
                    src_byte <= t_atqa(7 downto 0);
                else
                    src_byte <= t_atqa(15 downto 8);
                end if;
            when RS_UID =>
                case byte_ptr is
                    when 0      => src_byte <= t_uid(7 downto 0);
                    when 1      => src_byte <= t_uid(15 downto 8);
                    when 2      => src_byte <= t_uid(23 downto 16);
                    when 3      => src_byte <= t_uid(31 downto 24);
                    when others => src_byte <= bcc_s;
                end case;
            when RS_SAK =>
                src_byte <= t_sak;
            when others =>
                if byte_ptr <= 15 then
                    src_byte <= paybuf(byte_ptr);
                else
                    src_byte <= (others => '0');
                end if;
        end case;
    end process;

    -- === Protocol ===
    -- Holds the settings from the start of each frame
    cfg_latch: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            t_uid      <= (others => '0');
            t_atqa     <= x"0044";
            t_sak      <= x"00";
            t_fdt      <= x"04D4";
            t_autoread <= '1';
        elsif rising_edge(rf_clk) then
            if rx_soc = '1' then
                t_uid      <= cfg_uid;
                t_atqa     <= cfg_atqa;
                t_sak      <= cfg_sak;
                t_fdt      <= cfg_fdt;
                t_autoread <= autoread_bit;
            end if;
        end if;
    end process;

    -- The UID bits a reader already knows, as claimed by the frame's NVB byte.
    anticoll: process(
        rxbuf_mem,
        rx_nbytes,
        rx_win,
        t_uid)
        variable nvb     : std_logic_vector(7 downto 0);
        variable tailref : std_logic_vector(7 downto 0);
        variable bytecnt : natural;
        variable nvbits  : natural;
        variable nfull   : natural range 0 to 4;
        variable rbits   : natural range 0 to 7;
    begin
        nvb     := rxbuf_mem(1);
        bytecnt := slv2uint(nvb(7 downto 4));
        nvbits  := 0;
        if bytecnt >= 2 then
            nvbits := (bytecnt - 2) * 8 + slv2uint(nvb(3 downto 0));
        end if;
        if nvbits > 32 then
            nvbits := 32;
        end if;
        nfull := nvbits / 8;
        rbits := nvbits mod 8;

        ac_match <= bool2sl(rx_nbytes = bytecnt);
        for b in 0 to 3 loop
            if b < nfull and rxbuf_mem(2 + b) /= t_uid(8*b + 7 downto 8*b) then
                ac_match <= '0';
            end if;
        end loop;
        case nfull is
            when 0      => tailref := t_uid(7 downto 0);
            when 1      => tailref := t_uid(15 downto 8);
            when 2      => tailref := t_uid(23 downto 16);
            when others => tailref := t_uid(31 downto 24);
        end case;
        for j in 0 to 6 loop
            if j < rbits and rx_win(j) /= tailref(j) then
                ac_match <= '0';
            end if;
        end loop;
        ac_nfull <= nfull;
        ac_rbits <= rbits;
    end process;

    -- Select command with the full tag identity
    sel_match <= bool2sl(rxbuf_mem(2) = t_uid(7 downto 0) and rxbuf_mem(3) = t_uid(15 downto 8)
                         and rxbuf_mem(4) = t_uid(23 downto 16) and rxbuf_mem(5) = t_uid(31 downto 24)
                         and rxbuf_mem(6) = bcc_s and rx_nbytes = 9);

    -- What the received frame asks for; registered in ACT_DECIDE.
    decide: process(
        iso_state,
        halt_pulse,
        is_short,
        shortval,
        rx_parok,
        rx_crcok,
        rx_cmd,
        rx_nbytes,
        rxbuf_mem,
        sel_match,
        ac_match,
        ac_nfull,
        ac_rbits,
        t_autoread)
    begin
        dec <= DEC_NONE;
        dec.state <= iso_state;
        if halt_pulse = '1' and iso_state = ISO_HALT then
            dec.state <= ISO_IDLE;
        end if;

        -- Short frame
        if is_short = '1' then
            -- REQA, or WUPA which also wakes a halted tag
            if ((shortval = "0100110" or shortval = "1010010") and (iso_state = ISO_IDLE or iso_state = ISO_READY))
               or (shortval = "1010010" and iso_state = ISO_HALT) then
                dec.reply <= '1';
                dec.src   <= RS_ATQA;
                dec.len   <= 2;
                dec.state <= ISO_READY;
            end if;
        elsif rx_parok = '1' then
            if iso_state = ISO_READY and rx_cmd = x"93" and rx_nbytes >= 2 then
                if rxbuf_mem(1) /= x"70" then
                    if ac_match = '1' then
                        dec.reply  <= '1';
                        dec.src    <= RS_UID;
                        dec.len    <= 5;
                        dec.start  <= ac_nfull;
                        dec.split  <= bool2sl(ac_rbits /= 0);
                        dec.splitb <= ac_rbits;
                    end if;
                elsif rx_crcok = '0' then
                    dec.crcerr <= '1';
                elsif sel_match = '1' then
                    dec.reply  <= '1';
                    dec.src    <= RS_SAK;
                    dec.len    <= 1;
                    dec.appcrc <= '1';
                    dec.state  <= ISO_ACTIVE;
                end if;
            elsif iso_state = ISO_ACTIVE and (rx_cmd = x"30" or rx_cmd = x"50") then
                if rx_crcok = '0' then
                    dec.crcerr <= '1';
                elsif rx_cmd = x"30" and t_autoread = '1' then
                    dec.reply  <= '1';
                    dec.src    <= RS_PAY;
                    dec.len    <= 16;
                    dec.appcrc <= '1';
                elsif rx_cmd = x"50" and rxbuf_mem(1) = x"00" then
                    dec.state <= ISO_HALT;
                end if;
            end if;
        end if;
    end process;

    -- Reply permission, end of the frame delay and dropped replies
    respond    <= dec.reply and listen_r2;
    fdt_done   <= bool2sl(field_r2 = '1' and act = ACT_FDT and unsigned(fdt_cnt) = 0 and pay_wait = 0
                          and pay_busy = '0');
    reply_drop <= pay_copy and pay_dirty;

    -- Steps of the reply composer
    compose_go <= fdt_done and not reply_drop;
    composing  <= bool2sl(act = ACT_COMPOSE);

    -- Moves from a received frame to its reply and the next tag state
    bfsm: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            iso_state  <= POWER_OFF;
            next_state <= POWER_OFF;
            act        <= ACT_LISTEN;
            do_respond <= '0';
            tx_start   <= '0';
            fdt_cnt    <= (others => '0');
        elsif rising_edge(rf_clk) then
            tx_start <= '0';
            if field_r2 = '0' then
                iso_state <= POWER_OFF;
                act       <= ACT_LISTEN;
            else
                if iso_state = POWER_OFF or (halt_pulse = '1' and iso_state = ISO_HALT) then
                    iso_state <= ISO_IDLE;
                end if;

                case act is
                    -- Wait for a frame and let the decision settle
                    when ACT_LISTEN =>
                        if rx_eoc = '1' then
                            act <= ACT_PARSE;
                        end if;

                    when ACT_PARSE =>
                        act <= ACT_DECIDE;

                    -- Reply after the frame delay, or just change state
                    when ACT_DECIDE =>
                        do_respond <= respond;
                        next_state <= dec.state;
                        if respond = '1' then
                            act     <= ACT_FDT;
                            fdt_cnt <= '0' & t_fdt;
                            if last_rx_bit = '1' then
                                fdt_cnt <= std_logic_vector(resize(unsigned(t_fdt), 17) + unsigned(t_etu_half));
                            end if;
                        else
                            act       <= ACT_LISTEN;
                            iso_state <= dec.state;
                        end if;

                    -- Wait out the frame delay
                    when ACT_FDT =>
                        if unsigned(fdt_cnt) /= 0 then
                            fdt_cnt <= std_logic_vector(unsigned(fdt_cnt) - 1);
                        end if;
                        if fdt_done = '1' then
                            act <= ACT_COMPOSE;
                            if reply_drop = '1' then
                                act        <= ACT_LISTEN;
                                do_respond <= '0';
                                iso_state  <= next_state;
                            end if;
                        end if;

                    -- Compose and send the reply
                    when ACT_COMPOSE =>
                        if compose_done = '1' then
                            act <= ACT_TX;
                        end if;

                    when ACT_TX =>
                        tx_start <= '1';
                        act      <= ACT_TXWAIT;

                    when ACT_TXWAIT =>
                        if tx_done = '1' then
                            iso_state <= next_state;
                            act       <= ACT_LISTEN;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- Holds the reply that was decided
    resp_regs: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            resp_src    <= RS_ATQA;
            resp_len    <= 0;
            resp_start  <= 0;
            resp_split  <= '0';
            resp_splitb <= 0;
            resp_appcrc <= '0';
        elsif rising_edge(rf_clk) then
            if field_r2 = '1' and act = ACT_DECIDE then
                if dec.reply = '1' then
                    resp_src <= dec.src;
                    resp_len <= dec.len;
                end if;
                resp_start  <= dec.start;
                resp_split  <= dec.split;
                resp_splitb <= dec.splitb;
                resp_appcrc <= dec.appcrc;
            end if;
        end if;
    end process;

    -- The event levels hold until the next frame starts, so clk sees each one as a single edge.
    rf_events: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            rf_rxframe_lvl <= '0';
            rf_txdone_lvl  <= '0';
            rf_crcerr_lvl  <= '0';
            rf_parerr_lvl  <= '0';
            rx_frame_count <= (others => '0');
            tx_frame_count <= (others => '0');
            rx_pub_ev      <= '0';
            dbg_ev         <= '0';
        elsif rising_edge(rf_clk) then
            rx_pub_ev <= '0';
            dbg_ev    <= '0';
            if rx_soc = '1' then
                rf_rxframe_lvl <= '0';
                rf_txdone_lvl  <= '0';
                rf_crcerr_lvl  <= '0';
                rf_parerr_lvl  <= '0';
            end if;
            if field_r2 = '1' then
                if act = ACT_PARSE then
                    rf_rxframe_lvl <= '1';
                    rx_frame_count <= std_logic_vector(unsigned(rx_frame_count) + 1);
                    rx_pub_ev      <= '1';
                    dbg_ev         <= '1';
                    if is_short = '0' and rx_parok = '0' then
                        rf_parerr_lvl <= '1';
                    end if;
                end if;
                if act = ACT_DECIDE and dec.crcerr = '1' then
                    rf_crcerr_lvl <= '1';
                end if;
                if act = ACT_TXWAIT and tx_done = '1' then
                    rf_txdone_lvl  <= '1';
                    tx_frame_count <= std_logic_vector(unsigned(tx_frame_count) + 1);
                    dbg_ev         <= '1';
                end if;
            end if;
        end if;
    end process;

    -- Copies the addressed payload block under the frame delay. A firmware write to the window from the start of the
    -- copy until pay_wait has run out marks it dirty, and the reply is dropped.
    pay_stage: process(
        rf_clk,
        resetn,
        nfcen_r2)
    begin
        if resetn = '0' or nfcen_r2 = '0' then
            pay_copy  <= '0';
            pay_mark  <= '0';
            pay_dirty <= '0';
            pay_busy  <= '0';
            pay_wait  <= 0;
            pay_ptr   <= 0;
            pay_wi    <= 0;
            paybuf    <= (others => (others => '0'));
        elsif rising_edge(rf_clk) then
            if field_r2 = '1' then
                if pay_copy = '1' then
                    if pay_wr_s2(0) /= pay_mark then
                        pay_dirty <= '1';
                    end if;
                    pay_mark <= pay_wr_s2(0);
                end if;

                case act is
                    when ACT_PARSE =>
                        pay_busy <= '0';

                    when ACT_DECIDE =>
                        pay_copy <= '0';
                        if dec.reply = '1' and dec.src = RS_PAY then
                            pay_copy  <= '1';
                            pay_mark  <= pay_wr_s2(0);
                            pay_dirty <= '0';
                            pay_busy  <= '1';
                            pay_wait  <= 4;
                            pay_ptr   <= slv2uint(rxbuf_mem(1)(3 downto 0)) * 4;
                            pay_wi    <= 0;
                        end if;

                    when ACT_FDT =>
                        if pay_busy = '1' then
                            paybuf(pay_wi) <= pay_byte;
                            pay_ptr        <= (pay_ptr + 1) mod 64;
                            if pay_wi = 15 then
                                pay_busy <= '0';
                            else
                                pay_wi <= pay_wi + 1;
                            end if;
                        elsif pay_wait /= 0 then
                            pay_wait <= pay_wait - 1;
                        end if;
                        if fdt_done = '1' and reply_drop = '1' then
                            pay_copy <= '0';
                        end if;

                    when others =>
                        null;
                end case;
            end if;
        end if;
    end process;

end behavioral;
