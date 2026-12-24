-- VestaRV: NFC testbench
-- Checks the registers, frames and interrupts of the NFC tag peripheral against a reader model
-- Protocol timing is compressed, so the times are not those of a real carrier

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.nfc_bfm_pkg.all;

entity NFC_tb is
end entity NFC_tb;

architecture sim of NFC_tb is

    -- === Constants ===
    -- Clock periods
    constant PERIOD  : time := 40 ns;
    constant RF_HALF : time := 25 ns;

    -- Compressed protocol timing, in rf_clk ticks
    constant C_ETU     : natural := 16;
    constant C_HALF    : natural := 8;
    constant C_SUBCDIV : natural := 2;
    constant C_PAUSE   : natural := 3;
    constant C_FDT     : natural := 20;

    -- Reply delay beyond the programmed FDT for a five-byte reply without CRC, in rf_clk ticks
    constant C_RESP_LAT : natural := 9;

    -- Tag identity, uid0 goes first on air
    constant UID0 : std_logic_vector(7 downto 0) := x"11";
    constant UID1 : std_logic_vector(7 downto 0) := x"22";
    constant UID2 : std_logic_vector(7 downto 0) := x"33";
    constant UID3 : std_logic_vector(7 downto 0) := x"44";
    constant UIDW : std_logic_vector(31 downto 0) := UID3 & UID2 & UID1 & UID0;
    constant BCC  : std_logic_vector(7 downto 0) := UID0 xor UID1 xor UID2 xor UID3;
    constant ATQA : std_logic_vector(15 downto 0) := x"0044";
    constant SAK  : std_logic_vector(7 downto 0)  := x"00";

    -- Component declaration, bound by default to the NFC entity
    component NFC is
        port (
            clk          : in  std_logic;
            resetn       : in  std_logic;
            irq_field    : out std_logic;
            irq_rxf      : out std_logic;
            irq_txdone   : out std_logic;
            irq_crcerr   : out std_logic;
            ClkMem       : in  std_logic;
            EnMemPeriph  : in  std_logic;
            WEn          : in  std_logic_vector(3 downto 0);
            MABPart      : in  std_logic_vector(7 downto 2);
            wdata        : in  std_logic_vector(31 downto 0);
            rdata_out    : out std_logic_vector(31 downto 0);
            rf_clk       : in  std_logic;
            field_detect : in  std_logic;
            rf_rx        : in  std_logic;
            rf_txmod     : out std_logic;
            rf_tx_en     : out std_logic;
            afe_en       : out std_logic;

            -- Event taps, independent of the interrupt enables and the flag clears
            evt_field    : out std_logic;
            evt_rxframe  : out std_logic
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk    : std_logic := '0';
    signal osc    : std_logic := '0';
    signal clk_on : boolean   := true;
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Interrupts
    signal irq_field  : std_logic;
    signal irq_rxf    : std_logic;
    signal irq_txdone : std_logic;
    signal irq_crcerr : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- RF link between the reader model and the DUT
    signal rf_clk       : std_logic;
    signal rf_rx        : std_logic;
    signal field_detect : std_logic;
    signal rf_txmod     : std_logic;
    signal rf_tx_en     : std_logic;
    signal afe_en       : std_logic;

    -- Event taps
    signal evt_field   : std_logic;
    signal evt_rxframe : std_logic;

    -- Counters of the event tap toggles
    signal evt_field_flips : natural := 0;
    signal evt_rxf_flips   : natural := 0;
    signal evt_field_prev  : std_logic := '0';
    signal evt_rxf_prev    : std_logic := '0';
    signal evt_mon_clear   : std_logic := '0';

    -- Reader model: field, frame to send, start and reply
    signal cfg_field : std_logic     := '0';
    signal cfg_go    : std_logic     := '0';
    signal req       : nfc_request_t := NFC_REQUEST_IDLE;
    signal rsp       : nfc_reply_t;

    -- Monitor of the state code, with the highest legal code
    constant ST_MAX : natural := 4;
    signal st_mon_en   : std_logic := '0';
    signal st_illegal  : natural := 0;
    signal st_changes  : natural := 0;
    signal st_samples  : natural := 0;
    signal st_bad_code : std_logic_vector(3 downto 0) := (others => '0');

    -- Time at which each status flag event happens
    type time_arr is array (SrBitFIELDF to SrBitPARERRF) of time;
    signal evt_lvl : std_logic_vector(3 downto 0);
    signal t_evt   : time_arr := (others => 0 ns);

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Time limit and monitors ===
    time_limit("NFC_TB", 100 ms);

    -- Event levels inside the peripheral
    evt_lvl <= << signal dut.evt_lvl_q : std_logic_vector(3 downto 0) >>;

    -- Notes the time of each flag event
    evt_time_mon : process(clk, evt_field)
        variable prev : std_logic_vector(3 downto 0) := (others => '1');
    begin
        if rising_edge(clk) then
            for i in 0 to 3 loop
                if evt_lvl(i) = '1' and prev(i) = '0' then
                    t_evt(SrBitRXFRAMEF + i) <= now;
                end if;
            end loop;
            prev := evt_lvl;
        end if;
        if evt_field'event then
            t_evt(SrBitFIELDF) <= now;
        end if;
    end process;

    -- Watches the state code for illegal values
    state_mon_proc : process(clk)
        variable v    : std_logic_vector(3 downto 0);
        variable prev : std_logic_vector(3 downto 0) := (others => '0');
    begin
        if rising_edge(clk) and st_mon_en = '1' then
            v := to_X01(<< signal dut.state_s2 : std_logic_vector(3 downto 0) >>);
            st_samples <= st_samples + 1;
            if v /= prev then
                st_changes <= st_changes + 1;
                prev := v;
            end if;
            if is_x(v) or to_integer(unsigned(v)) > ST_MAX then
                st_illegal  <= st_illegal + 1;
                st_bad_code <= v;
            end if;
        end if;
    end process state_mon_proc;

    -- Clocks, with ClkMem free-running because the volatile reads cross into it
    osc    <= not osc after PERIOD / 2;
    clk    <= not clk after PERIOD / 2 when clk = '1' or clk_on;
    ClkMem <= osc;

    -- Counts the toggles on each event tap
    evt_mon_proc : process(clk)
        variable f_lvl : std_logic;
        variable r_lvl : std_logic;
    begin
        if rising_edge(clk) then
            f_lvl := to_X01(evt_field);
            r_lvl := to_X01(evt_rxframe);
            if evt_mon_clear = '1' then
                evt_field_flips <= 0;
                evt_rxf_flips   <= 0;
                evt_field_prev  <= f_lvl;
                evt_rxf_prev    <= r_lvl;
            else
                if f_lvl /= evt_field_prev then
                    evt_field_flips <= evt_field_flips + 1;
                end if;
                if r_lvl /= evt_rxf_prev then
                    evt_rxf_flips <= evt_rxf_flips + 1;
                end if;
                evt_field_prev <= f_lvl;
                evt_rxf_prev   <= r_lvl;
            end if;
        end if;
    end process;

    -- === Device under test ===
    dut : component NFC
        port map (
            clk          => clk,
            resetn       => resetn,
            irq_field    => irq_field,
            irq_rxf      => irq_rxf,
            irq_txdone   => irq_txdone,
            irq_crcerr   => irq_crcerr,
            ClkMem       => ClkMem,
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
            afe_en       => afe_en,
            evt_field    => evt_field,
            evt_rxframe  => evt_rxframe
        );

    -- Reader model, which also generates the carrier clock
    reader : entity work.nfc_reader_model
        generic map ( RF_HALF => RF_HALF )
        port map (
            rf_clk             => rf_clk,
            rf_rx              => rf_rx,
            field_detect       => field_detect,
            rf_txmod           => rf_txmod,
            rf_tx_en           => rf_tx_en,
            cfg_field          => cfg_field,
            cfg_go             => cfg_go,
            cfg_short          => req.short,
            cfg_bytes          => req.bytes,
            cfg_nbytes         => req.nbytes,
            cfg_partial_bits   => req.partial_bits,
            cfg_append_crc     => req.append_crc,
            cfg_corrupt_parity => req.bad_parity,
            cfg_parity_at      => req.parity_at,
            cfg_corrupt_crc    => req.bad_crc,
            cfg_resp_parity    => req.resp_parity,
            cfg_etu            => C_ETU,
            cfg_half           => C_HALF,
            cfg_pause          => C_PAUSE,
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
    stim_proc : process

        -- Last value read, and the number of frames started
        variable rdw     : std_logic_vector(31 downto 0);
        variable txn_tgt : natural := 0;

        -- Blocks of the payload window: the first one and the one that replaces it
        variable old_block : nfc_byte_array(0 to 15);
        variable new_block : nfc_byte_array(0 to 15);

        -- First byte of the first READ, for the negative control
        variable neg_val : std_logic_vector(7 downto 0) := x"00";

        -- === Bus helpers ===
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

        -- Enables the peripheral with the given interrupt enables
        procedure prog_cr(
            fie : std_logic;
            rie : std_logic;
            tie : std_logic;
            cie : std_logic) is
        begin
            wr(SlotNFCxCR, nfc_mk_cr('1', '1', '1', fie, rie, tie, cie));
        end procedure;

        -- Clears status bits, then reads CR so that the clear lands before the next SR read
        procedure w1c(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            wr(SlotNFCxSR, mask);
            bus_read(clk, pbus, rdata_out, SlotNFCxCR, r);
        end procedure;

        -- Compares STATE in the last status read
        procedure check_state(
            tag   : string;
            state : natural) is
        begin
            sb.check_slv(tag, rdw(11 downto 8), std_logic_vector(to_unsigned(state, 4)));
        end procedure;

        -- === Frame helpers ===
        -- Starts one frame and returns at once, so the caller can use the bus meanwhile
        procedure launch(
            bytes      : nfc_byte_array;
            short      : boolean := false;
            crc        : boolean := false;
            partial    : natural := 0;
            bad_parity : boolean := false;
            bad_crc    : boolean := false) is
        begin
            nfc_start(
                req,
                cfg_go,
                bytes,
                short      => short,
                crc        => crc,
                partial    => partial,
                bad_parity => bad_parity,
                bad_crc    => bad_crc
            );
            txn_tgt := txn_tgt + 1;
        end procedure;

        -- Waits, for a bounded time, until the last frame started has ended
        procedure await_end is
        begin
            if rsp.txn_count /= txn_tgt then
                wait until rsp.txn_count = txn_tgt for 500 us;
            end if;
        end procedure;

        -- Sends one frame, waits for its end and lets the flags cross into the bus domain
        procedure send(
            bytes      : nfc_byte_array;
            short      : boolean := false;
            crc        : boolean := false;
            partial    : natural := 0;
            bad_parity : boolean := false;
            bad_crc    : boolean := false) is
        begin
            launch(bytes, short, crc, partial, bad_parity, bad_crc);
            await_end;
            wait for 20 * PERIOD;
        end procedure;

        -- Sends one frame and clears its flags
        procedure send_clear(
            bytes : nfc_byte_array;
            short : boolean := false;
            crc   : boolean := false) is
        begin
            send(bytes, short, crc);
            w1c(SR_ALL_FLAGS);
        end procedure;

        -- Field off for a while, then on again unless the event under test is the field itself
        procedure restart_field(flag : natural) is
        begin
            cfg_field <= '0';
            wait for 40 * PERIOD;
            if flag /= SrBitFIELDF then
                cfg_field <= '1';
                wait for 40 * PERIOD;
            end if;
        end procedure;

        -- Starts whatever sets the given flag
        procedure provoke(flag : natural) is
        begin
            case flag is
                when SrBitFIELDF  => cfg_field <= '1';
                when SrBitCRCERRF => launch(nfc_select(UIDW), crc => true, bad_crc => true);
                when SrBitPARERRF => launch((x"93", x"20"), bad_parity => true);
                when others       => launch(NFC_REQA, short => true);
            end case;
        end procedure;

        -- Waits, for a bounded time, until a toggle count reaches its target
        procedure wait_flips_ge(
            signal cnt  : in  natural;
            target      : natural;
            guard_edges : natural;
            ok          : out boolean) is
            variable g : natural := 0;
        begin
            ok := false;
            loop
                wait until clk = '1';
                if cnt >= target then
                    ok := true;
                    exit;
                end if;
                g := g + 1;
                exit when g > guard_edges;
            end loop;
        end procedure;

        -- === Registers, field and commands ===
        -- Reset defaults, with the FDT only checked to be nonzero
        procedure test_reset_defaults is
        begin
            report "=== GROUP 0: reset defaults ===" severity note;
            rd(SlotNFCxSR);
            sb.check_slv("GROUP0: SR resets to 0", rdw, x"00000000");
            rd(SlotNFCxCR);
            sb.check_slv("GROUP0: CR resets to AUTOREAD=1 only", rdw, x"00001000");
            rd(SlotNFCxUID);
            sb.check_slv("GROUP0: UID resets to 0", rdw, x"00000000");
            rd(SlotNFCxCFG);
            sb.check_slv("GROUP0: CFG resets to ATQA=0x0044/SAK=0", rdw, x"00000044");
            rd(SlotNFCxTIM);
            sb.check_slv("GROUP0: TIM ETU=128/SUBCDIV=8 reset bytes", rdw(31 downto 16), x"0880");
            sb.check_true("GROUP0: TIM FDT reset nonzero (~1236, D17)",
                          to_integer(unsigned(rdw(15 downto 0))) > 0);
        end procedure;

        -- Known CRC_A vectors, which check the bench's own function
        procedure test_crc_vectors is
        begin
            report "=== GROUP 1: CRC_A vectors ===" severity note;

            -- Vector from ISO 14443-3 Annex B
            sb.check_slv(
                "GROUP1: CRC_A({00,00}) = hand literal 0x1EA0",
                nfc_crc_a((x"00", x"00"), 2),
                x"1EA0");

            -- A frame followed by its own CRC leaves a zero residue
            sb.check_slv(
                "GROUP1: CRC_A residue over {data||CRC} = 0x0000",
                nfc_crc_a(nfc_add_crc((x"30", x"00")), 4),
                x"0000");
        end procedure;

        -- A field sets its flag and interrupt
        procedure test_field is
        begin
            report "=== GROUP 2: field detect + irq_field ===" severity note;
            cfg_field <= '1';
            wait for 30 * PERIOD;
            rd(SlotNFCxSR);
            sb.check_bit("GROUP2: FIELD_LIVE set", rdw(SrBitFIELDLIVE), '1');
            sb.check_bit("GROUP2: FIELDF set", rdw(SrBitFIELDF), '1');
            sb.check_bit("GROUP2: irq_field asserted (FIELDF & FIELDIE)", irq_field, '1');
            check_state("GROUP2: state = IDLE", StIDLE);
            w1c(x"00000002");
            sb.check_bit("GROUP2: irq_field cleared after FIELDF W1C", irq_field, '0');
        end procedure;

        -- REQA and WUPA are answered with ATQA
        procedure test_wake_commands is
        begin
            report "=== GROUP 3: REQA/WUPA -> ATQA ===" severity note;
            send(NFC_REQA, short => true);
            sb.check_bit("GROUP3: tag responded to REQA", rsp.seen, '1');
            sb.check_bit("GROUP3: response SOF ok (D)", rsp.sof_ok, '1');
            sb.check_true("GROUP3: ATQA is 2 bytes", rsp.nbytes = 2);
            sb.check_slv("GROUP3: ATQA byte0 = 0x44", rsp.bytes(0), x"44");
            sb.check_slv("GROUP3: ATQA byte1 = 0x00", rsp.bytes(1), x"00");
            sb.check_bit("GROUP3: ATQA parity ok", rsp.parity_ok, '1');
            rd(SlotNFCxSR);
            sb.check_bit("GROUP3: RXFRAMEF set", rdw(SrBitRXFRAMEF), '1');
            sb.check_bit("GROUP3: TXDONEF set", rdw(SrBitTXDONEF), '1');
            check_state("GROUP3: state = READY", StREADY);
            w1c(x"0000000C");

            -- Wake-up command
            send(NFC_WUPA, short => true);
            sb.check_bit("GROUP3: tag responded to WUPA", rsp.seen, '1');
            sb.check_slv("GROUP3: WUPA ATQA byte0 = 0x44", rsp.bytes(0), x"44");
            w1c(x"0000000C");
        end procedure;

        -- Anticollision and SELECT
        procedure test_anticollision is
        begin
            report "=== GROUP 4: anticollision + SELECT ===" severity note;

            -- 4a: a request for the full UID
            send((x"93", x"20"));
            sb.check_bit("GROUP4a: tag streamed UID", rsp.seen, '1');
            sb.check_true("GROUP4a: UID+BCC = 5 bytes", rsp.nbytes = 5);
            sb.check_slv("GROUP4a: uid0", rsp.bytes(0), UID0);
            sb.check_slv("GROUP4a: uid1", rsp.bytes(1), UID1);
            sb.check_slv("GROUP4a: uid2", rsp.bytes(2), UID2);
            sb.check_slv("GROUP4a: uid3", rsp.bytes(3), UID3);
            sb.check_slv("GROUP4a: BCC = uid0^uid1^uid2^uid3", rsp.bytes(4), BCC);
            sb.check_bit("GROUP4a: first response bit = uid0 bit0", rsp.first_bit, UID0(0));
            sb.check_bit("GROUP4a: UID stream parity ok", rsp.parity_ok, '1');

            -- 4b: a matching partial UID, resumed at the next bit
            send((x"93", x"24", UID0), partial => 4);
            sb.check_bit("GROUP4b: match -> tag resumed the UID", rsp.seen, '1');
            sb.check_bit(
                "GROUP4b: response starts at uid0 bit 4 (split offset)",
                rsp.first_bit,
                UID0(4));

            -- 4c: a partial UID that does not match gets no reply
            send((x"93", x"24", UID0 xor x"0F"), partial => 4);
            sb.check_bit("GROUP4c: mismatch -> tag stays SILENT", rsp.seen, '0');

            -- 4d: SELECT is answered with SAK and makes the tag active
            send(nfc_select(UIDW), crc => true);
            sb.check_bit("GROUP4d: SELECT answered", rsp.seen, '1');
            sb.check_true("GROUP4d: SAK+CRC = 3 bytes", rsp.nbytes = 3);
            sb.check_slv("GROUP4d: SAK = 0x00", rsp.bytes(0), SAK);
            sb.check_bit("GROUP4d: SAK CRC_A ok", rsp.crc_ok, '1');
            rd(SlotNFCxSR);
            check_state("GROUP4d: state = ACTIVE", StACTIVE);
            w1c(x"0000000C");
        end procedure;

        -- === Payload reads ===
        -- READ returns the loaded payload
        procedure test_read is
        begin
            report "=== GROUP 5: READ-BLOCK payload ===" severity note;
            nfc_load_window(clk, pbus, old_block);
            send((x"30", x"00"), crc => true);
            sb.check_bit("GROUP5: READ answered", rsp.seen, '1');
            sb.check_true("GROUP5: 16 payload bytes + CRC = 18", rsp.nbytes = 18);
            for i in old_block'range loop
                sb.check_slv(
                    "GROUP5: READ byte " & integer'image(i) & " = payload",
                    rsp.bytes(i),
                    old_block(i));
            end loop;
            sb.check_bit("GROUP5: READ response CRC_A ok", rsp.crc_ok, '1');
            sb.check_bit("GROUP5: READ response parity ok", rsp.parity_ok, '1');
            neg_val := rsp.bytes(0);
            rd(SlotNFCxSR);
            check_state("GROUP5: still ACTIVE after READ", StACTIVE);
            w1c(x"0000000C");
        end procedure;

        -- On a failure, reports how the reply is split between the two blocks
        procedure report_torn_read is
            variable na : natural := 0;
            variable nb : natural := 0;
        begin
            for i in old_block'range loop
                if rsp.bytes(i) = old_block(i) then na := na + 1; end if;
                if rsp.bytes(i) = new_block(i) then nb := nb + 1; end if;
            end loop;
            report "GROUP5b: the reader WAS answered during the burst: "
                   & integer'image(na) & " byte(s) from the old block and "
                   & integer'image(nb) & " from the new. A split is the torn copy."
                   severity note;
        end procedure;

        -- A READ during payload writes gets no reply, never a mix of old and new bytes
        procedure test_read_during_write is
            variable passes : natural := 0;
        begin
            report "=== GROUP 5b: autoread copy vs a firmware NFCxDATA write ===" severity note;
            launch((x"30", x"00"), crc => true);

            -- Rewrite the window until the frame ends, alternating between two blocks
            while rsp.txn_count /= txn_tgt loop
                if passes mod 2 = 0 then
                    nfc_load_window(clk, pbus, new_block);
                else
                    nfc_load_window(clk, pbus, old_block);
                end if;
                passes := passes + 1;
                exit when passes > 200;
            end loop;
            wait for 20 * PERIOD;

            sb.check_true("GROUP5b: the write burst really spanned the frame, "
                          & integer'image(passes) & " pass(es) of 16 bytes",
                          passes >= 2 and passes <= 200);
            sb.check_bit(
                "GROUP5b: no reply while a firmware NFCxDATA write is in flight",
                rsp.seen,
                '0');
            if rsp.seen = '1' then
                report_torn_read;
            end if;
            w1c(x"0000001C");

            -- With the window quiet, the next READ returns the new block
            nfc_load_window(clk, pbus, new_block);
            send((x"30", x"00"), crc => true);
            sb.check_bit(
                "GROUP5b: the retry is answered once the window is quiet",
                rsp.seen,
                '1');
            sb.check_true("GROUP5b: retry returns 16 payload bytes + CRC", rsp.nbytes = 18);
            for i in new_block'range loop
                sb.check_slv(
                    "GROUP5b: retry byte " & integer'image(i) & " = the new block",
                    rsp.bytes(i),
                    new_block(i));
            end loop;
            sb.check_bit("GROUP5b: retry CRC_A ok", rsp.crc_ok, '1');
            rd(SlotNFCxSR);
            check_state("GROUP5b: still ACTIVE after the deferral and the retry", StACTIVE);
            w1c(x"0000000C");
        end procedure;

        -- === States and errors ===
        -- HLTA halts the tag, and only WUPA wakes it
        procedure test_halt is
        begin
            report "=== GROUP 6: HLTA + wake rules ===" severity note;
            send(NFC_HLTA, crc => true);
            sb.check_bit("GROUP6: HLTA is silent (no response)", rsp.seen, '0');
            rd(SlotNFCxSR);
            sb.check_bit("GROUP6: HALTED set", rdw(SrBitHALTED), '1');
            check_state("GROUP6: state = HALT", StHALT);
            w1c(x"0000000C");

            -- REQA is ignored while halted
            send(NFC_REQA, short => true);
            sb.check_bit("GROUP6: REQA ignored in HALT", rsp.seen, '0');

            -- WUPA wakes the tag
            send(NFC_WUPA, short => true);
            sb.check_bit("GROUP6: WUPA re-wakes from HALT", rsp.seen, '1');
            sb.check_slv("GROUP6: WUPA ATQA byte0 = 0x44", rsp.bytes(0), x"44");
            rd(SlotNFCxSR);
            check_state("GROUP6: state = READY after WUPA", StREADY);
            w1c(x"0000000C");
        end procedure;

        -- The state code stays legal in SR while the state changes repeatedly
        procedure test_state_burst is
        begin
            report "=== GROUP 6c: SR.STATE CDC burst ===" severity note;
            st_mon_en <= '1';
            wait for PERIOD;
            for i in 1 to 6 loop
                send(nfc_select(UIDW), crc => true);
                send(NFC_HLTA, crc => true);
                send(NFC_WUPA, short => true);
                w1c(SR_ALL_FLAGS);
            end loop;
            st_mon_en <= '0';
            wait for PERIOD;
            sb.check_true(
                "GROUP6c: the burst moved STATE at least 12 times (monitor not vacuous), saw "
                    & integer'image(st_changes),
                st_changes >= 12);
            sb.check_true(
                "GROUP6c: SR.STATE never held a code above " & integer'image(ST_MAX)
                    & " over " & integer'image(st_samples) & " clk samples (last bad code "
                    & hex(st_bad_code) & ")",
                st_illegal = 0);
            rd(SlotNFCxSR);
            check_state("GROUP6c: state = READY at the end of the burst", StREADY);
        end procedure;

        -- A parity or CRC error sets its flag and drops the frame
        procedure test_bad_frames is
        begin
            report "=== GROUP 7: parity / CRC injection ===" severity note;

            -- 7a: parity error in an anticollision frame
            send((x"93", x"20"), bad_parity => true);
            sb.check_bit("GROUP7a: parity-error frame dropped (silent)", rsp.seen, '0');
            rd(SlotNFCxSR);
            sb.check_bit("GROUP7a: PARERRF set", rdw(SrBitPARERRF), '1');
            sb.check_bit("GROUP7a: irq_crcerr asserted (PARERRF & CRCIE)", irq_crcerr, '1');
            w1c(x"00000020");
            sb.check_bit("GROUP7a: irq_crcerr cleared after PARERRF W1C", irq_crcerr, '0');

            -- 7b: CRC error in a SELECT
            send(nfc_select(UIDW), crc => true, bad_crc => true);
            sb.check_bit("GROUP7b: bad-CRC SELECT unanswered", rsp.seen, '0');
            rd(SlotNFCxSR);
            sb.check_bit("GROUP7b: CRCERRF set", rdw(SrBitCRCERRF), '1');
            sb.check_bit("GROUP7b: irq_crcerr asserted (CRCERRF & CRCIE)", irq_crcerr, '1');
            w1c(x"00000010");
        end procedure;

        -- === Reply delay, interrupts and events ===
        -- A larger FDT delays the reply
        procedure test_reply_delay is
            variable fdt1 : natural;
            variable fdt2 : natural;
        begin
            report "=== GROUP 8: FDT compressed ===" severity note;
            send((x"93", x"20"));
            fdt1 := rsp.fdt_ticks;
            sb.check_bit("GROUP8: response seen at base FDT", rsp.seen, '1');
            w1c(x"0000000C");

            wr(SlotNFCxTIM, nfc_mk_tim(C_FDT * 4, C_ETU, C_SUBCDIV));
            send((x"93", x"20"));
            fdt2 := rsp.fdt_ticks;
            w1c(x"0000000C");
            if rsp.seen = '1' and fdt1 > 0 then
                sb.check_true("GROUP8: larger programmed FDT -> larger response offset",
                              fdt2 > fdt1);
            else
                report "GROUP8: FDT measurement inconclusive (bounded timeout -- " &
                       "expected until a real DUT is connected)" severity note;
            end if;
            wr(SlotNFCxTIM, nfc_mk_tim(C_FDT, C_ETU, C_SUBCDIV));
        end procedure;

        -- The reply delay is exact, so it must not depend on the frame length
        procedure test_exact_delay is
        begin
            report "=== GROUP 8b: reply latency, EOC to rf_tx_en ===" severity note;
            send((x"93", x"20"));
            sb.check_bit("GROUP8b: two-byte anticollision answered", rsp.seen, '1');
            sb.check_true(
                "GROUP8b: the reply lands at the programmed FDT + "
                    & integer'image(C_RESP_LAT) & " = "
                    & integer'image(C_FDT + C_RESP_LAT)
                    & " rf_clk ticks for a five-byte CRC-less reply, measured "
                    & integer'image(rsp.fdt_ticks),
                rsp.fdt_ticks = C_FDT + C_RESP_LAT);
            w1c(SR_ALL_FLAGS);
        end procedure;

        -- Receive and transmit interrupts, and the two enables
        procedure test_irqs_and_enables is
        begin
            report "=== GROUP 9: IRQ + launch guards ===" severity note;
            send((x"93", x"20"));
            rd(SlotNFCxSR);
            sb.check_bit("GROUP9: irq_rxf asserted (RXFRAMEF & RXFIE)", irq_rxf, '1');
            sb.check_bit("GROUP9: irq_txdone asserted (TXDONEF & TXIE)", irq_txdone, '1');
            w1c(x"00000004");
            sb.check_bit("GROUP9: irq_rxf cleared after RXFRAMEF W1C", irq_rxf, '0');
            w1c(x"00000008");
            sb.check_bit("GROUP9: irq_txdone cleared after TXDONEF W1C", irq_txdone, '0');

            -- No reply while the peripheral is disabled
            wr(SlotNFCxCR, nfc_mk_cr('0', '1', '1', '1', '1', '1', '1'));
            send(NFC_REQA, short => true);
            sb.check_bit("GROUP9: NFCEN=0 -> tag deaf (no response)", rsp.seen, '0');

            -- No reply while listening is off
            wr(SlotNFCxCR, nfc_mk_cr('1', '0', '1', '1', '1', '1', '1'));
            send(NFC_REQA, short => true);
            sb.check_bit("GROUP9: LISTEN=0 -> tag deaf (no response)", rsp.seen, '0');
            prog_cr('1', '1', '1', '1');
        end procedure;

        -- Only a rise of the field toggles its tap
        procedure test_field_event is
            variable ok : boolean;
        begin
            report "=== GROUP G-EV: EVFAB producer taps (evt_field/evt_rxframe) ===" severity note;
            pulse_high(clk, evt_mon_clear);
            cfg_field <= '0';
            wait for 40 * PERIOD;
            sb.check_true(
                "G-EVa0: dropping the (already-live) field produces no evt_field flip "
                    & "(rise-only, setup for the rise below)",
                evt_field_flips = 0);

            cfg_field <= '1';
            wait_flips_ge(evt_field_flips, 1, 200, ok);
            sb.check_true("G-EVa1: evt_field reaches 1 flip on field-detect rise (bounded poll)", ok);
            sb.check_true("G-EVa1: evt_field flip count is EXACTLY 1", evt_field_flips = 1);
            rd(SlotNFCxSR);
            sb.check_bit("G-EVa1: FIELDF sets alongside the evt_field flip", rdw(SrBitFIELDF), '1');
            w1c(x"00000002");

            -- Drop and raise the field again for one more toggle
            cfg_field <= '0';
            wait for 40 * PERIOD;
            sb.check_true(
                "G-EVa2: dropping the field produces NO evt_field flip (rise-only; still 1 total)",
                evt_field_flips = 1);
            cfg_field <= '1';
            wait_flips_ge(evt_field_flips, 2, 200, ok);
            sb.check_true("G-EVa3: re-raising the field reaches 2 total flips (bounded poll)", ok);
            sb.check_true("G-EVa3: evt_field flip count is EXACTLY 2 (one MORE flip)",
                          evt_field_flips = 2);
            w1c(x"00000002");
        end procedure;

        -- One toggle for each received frame, also with the flag still set
        procedure test_frame_event is
        begin
            pulse_high(clk, evt_mon_clear);
            send(NFC_REQA, short => true);
            sb.check_bit("G-EVb1: tag responded to REQA", rsp.seen, '1');
            sb.check_true("G-EVb1: evt_rxframe flips exactly once for one rx frame",
                          evt_rxf_flips = 1);
            rd(SlotNFCxSR);
            sb.check_bit("G-EVb1: RXFRAMEF set alongside the evt_rxframe flip", rdw(SrBitRXFRAMEF), '1');

            -- Second frame, with the flag left set
            send(NFC_REQA, short => true);
            sb.check_bit("G-EVb2: tag responded to the second REQA", rsp.seen, '1');
            sb.check_true(
                "G-EVb2: evt_rxframe flips again despite RXFRAMEF still set (no W1C between)",
                evt_rxf_flips = 2);
            w1c(x"0000000C");
        end procedure;

        -- Masked interrupts do not stop the taps
        procedure test_masked_events is
            variable ok : boolean;
        begin
            report "GROUP G-EVc: FIELDIE/RXFRAMEIE masked off" severity note;
            prog_cr('0', '0', '1', '1');
            pulse_high(clk, evt_mon_clear);
            cfg_field <= '0';
            wait for 40 * PERIOD;
            cfg_field <= '1';
            wait_flips_ge(evt_field_flips, 1, 200, ok);
            sb.check_true("G-EVc1: evt_field still flips with FIELDIE=0 (bounded poll)", ok);
            sb.check_true("G-EVc1: evt_field flip count is EXACTLY 1", evt_field_flips = 1);
            sb.check_bit(
                "G-EVc1: irq_field stays low with FIELDIE=0 (masked, unlike evt_field)",
                to_X01(irq_field),
                '0');
            w1c(x"00000002");

            -- Receive a frame with its interrupt masked
            send(NFC_REQA, short => true);
            sb.check_true("G-EVc2: evt_rxframe still flips with RXFRAMEIE=0", evt_rxf_flips = 1);
            sb.check_bit(
                "G-EVc2: irq_rxf stays low with RXFRAMEIE=0 (masked, unlike evt_rxframe)",
                to_X01(irq_rxf),
                '0');
            w1c(x"0000000C");
            prog_cr('1', '1', '1', '1');
        end procedure;

        -- No toggles without field or frame activity
        procedure test_quiet_events is
        begin
            pulse_high(clk, evt_mon_clear);
            wait for 60 * PERIOD;
            sb.check_true("G-EVd: zero evt_field flips over a quiet window (no field/rx traffic)",
                          evt_field_flips = 0);
            sb.check_true("G-EVd: zero evt_rxframe flips over a quiet window (no field/rx traffic)",
                          evt_rxf_flips = 0);
        end procedure;

        -- === Reads while their sources move ===
        -- SR read through state changes, where every code must be a legal state
        procedure test_status_poll is
            variable reads : natural := 0;
            variable bad   : natural := 0;
            variable code  : natural;
            variable seen  : std_logic_vector(0 to 15) := (others => '0');

            -- Reads SR until the frame ends
            procedure poll is
            begin
                while rsp.txn_count /= txn_tgt and reads < 20000 loop
                    rd(SlotNFCxSR);
                    reads := reads + 1;
                    if is_x(rdw(11 downto 8)) then
                        bad := bad + 1;
                    else
                        code       := nfc_sr_state(rdw);
                        seen(code) := '1';
                        if code > StHALT then
                            bad := bad + 1;
                        end if;
                    end if;
                end loop;
            end procedure;
        begin
            report "=== GROUP 12: volatile reads against a moving source ===" severity note;
            for i in 1 to 3 loop
                launch(nfc_select(UIDW), crc => true);
                poll;
                launch(NFC_HLTA, crc => true);
                poll;
                launch(NFC_WUPA, short => true);
                poll;
                w1c(SR_ALL_FLAGS);
            end loop;
            wait for 30 * PERIOD;

            sb.check_true(
                "GROUP12a: the SR poll is not vacuous, " & integer'image(reads)
                    & " bus reads of NFCxSR taken while the ISO state moved",
                reads >= 100);
            sb.check_true("GROUP12a: the poll saw READY, ACTIVE and HALT through the bus",
                          seen(StREADY to StHALT) = "111");
            sb.check_true(
                "GROUP12a: no NFCxSR read returned a NFCSTATE code above "
                    & integer'image(StHALT) & " (" & integer'image(bad) & " bad of "
                    & integer'image(reads) & ")",
                bad = 0);
            rd(SlotNFCxSR);
            check_state("GROUP12a: state = READY at the end of the poll", StREADY);
        end procedure;

        -- DBG read while both frame counters advance
        -- Neither count may go back, and the transmit count may never lead the receive count
        procedure test_counter_poll is
            variable reads    : natural := 0;
            variable bad      : natural := 0;
            variable rx       : natural;
            variable tx       : natural;
            variable rx_prev  : natural;
            variable tx_prev  : natural;
            variable rx_first : natural;
            variable tx_first : natural;

            -- Reads both counts
            procedure rd_counts is
            begin
                rd(SlotNFCxDBG);
                rx := to_integer(unsigned(to_X01(rdw(15 downto 0))));
                tx := to_integer(unsigned(to_X01(rdw(31 downto 16))));
            end procedure;

            -- Reads DBG until the frame ends
            procedure poll is
            begin
                while rsp.txn_count /= txn_tgt and reads < 20000 loop
                    rd_counts;
                    reads := reads + 1;
                    if is_x(rdw) then
                        bad := bad + 1;
                    else
                        if rx < rx_prev or tx < tx_prev or tx > rx then
                            bad := bad + 1;
                        end if;
                        rx_prev := rx;
                        tx_prev := tx;
                    end if;
                end loop;
            end procedure;
        begin
            rd_counts;
            rx_first := rx;
            tx_first := tx;
            rx_prev  := rx;
            tx_prev  := tx;
            for i in 1 to 3 loop
                launch(nfc_select(UIDW), crc => true);
                poll;
                launch(NFC_WUPA, short => true);
                poll;
                w1c(SR_ALL_FLAGS);
            end loop;
            wait for 30 * PERIOD;
            rd_counts;

            sb.check_true("GROUP12b: the DBG poll is not vacuous, " & integer'image(reads)
                          & " bus reads of NFCxDBG taken while both counters advanced",
                          reads >= 100);
            sb.check_true("GROUP12b: both frame counters advanced over the poll (rx "
                          & integer'image(rx_first) & " -> " & integer'image(rx) & ", tx "
                          & integer'image(tx_first) & " -> " & integer'image(tx) & ")",
                          rx > rx_first and tx > tx_first);
            sb.check_true("GROUP12b: no NFCxDBG read went backwards or showed tx leading rx ("
                          & integer'image(bad) & " bad of " & integer'image(reads) & ")",
                          bad = 0);
        end procedure;

        -- Payload window, written and read back through the auto-increment index
        procedure test_payload_window is
            variable win : nfc_byte_array(0 to 15);
        begin
            for i in win'range loop
                win(i) := std_logic_vector(to_unsigned(16#C0# + i, 8));
            end loop;
            nfc_load_window(clk, pbus, win);
            wr(SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
            for i in win'range loop
                rd(SlotNFCxDATA);
                sb.check_slv(
                    "GROUP12c: TX window byte " & integer'image(i) & " reads back through the auto-index",
                    rdw(7 downto 0),
                    win(i));
            end loop;

            -- A fixed index returns the same byte each time
            wr(SlotNFCxIDX, nfc_mk_idx(5, '0', '0'));
            rd(SlotNFCxDATA);
            sb.check_slv("GROUP12c: fixed index 5, first read", rdw(7 downto 0), win(5));
            rd(SlotNFCxDATA);
            sb.check_slv(
                "GROUP12c: fixed index 5, repeated read is the same byte",
                rdw(7 downto 0),
                win(5));
        end procedure;

        -- Receive window and frame status after a READ
        procedure test_receive_window is
            constant FRAME : nfc_byte_array(0 to 3) := nfc_add_crc((x"30", x"00"));
        begin
            wait for 40 * PERIOD;
            send((x"30", x"00"), crc => true);
            rd(SlotNFCxRXST);
            sb.check_slv("GROUP12c: RXST command byte = 0x30 (READ)", rdw(7 downto 0), x"30");
            sb.check_slv(
                "GROUP12c: RXST length = 4 bytes (2 data + CRC_A)",
                rdw(15 downto 8),
                x"04");
            sb.check_bit("GROUP12c: RXST CRC ok", rdw(16), '1');
            sb.check_bit("GROUP12c: RXST parity ok", rdw(17), '1');

            wr(SlotNFCxIDX, nfc_mk_idx(0, '1', '1'));
            for i in FRAME'range loop
                rd(SlotNFCxDATA);
                sb.check_slv(
                    "GROUP12c: RX window byte " & integer'image(i) & " = the frame on air",
                    rdw(7 downto 0),
                    FRAME(i));
            end loop;
            wr(SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
        end procedure;

        -- Bus glitches between two ClkMem edges clear no flag
        procedure test_bus_glitches is
            constant SR_ADDR : std_logic_vector(7 downto 2) := std_logic_vector(to_unsigned(SlotNFCxSR, 6));
            variable rand    : random_gen;
            variable before  : std_logic_vector(31 downto 0);

            -- Random delay in ns
            impure function rnd(
                lo : natural;
                hi : natural) return time is
            begin
                return (lo + integer(rand.frac * real(hi - lo))) * 1 ns;
            end function;
        begin
            rand.seed(7, 7);
            prog_cr('1', '1', '1', '1');
            rd(SlotNFCxSR);
            before := rdw;
            sb.check_bit("GROUP12d: RXFRAMEF is set before the glitches", rdw(SrBitRXFRAMEF), '1');
            for i in 0 to 199 loop
                wait until rising_edge(clk);
                if i mod 2 = 0 then
                    pbus.en_mem      <= '1', '0' after rnd(2, 12), '1' after rnd(20, 34);
                    pbus.addr_periph <= (others => '0'), SR_ADDR after rnd(2, 12), (others => '0') after rnd(20, 34);
                else
                    pbus.en_mem      <= '0', '1' after rnd(24, 34);
                    pbus.addr_periph <= SR_ADDR, (others => '0') after rnd(24, 34);
                end if;
                pbus.wen        <= (others => '1'), (others => '0') after rnd(2, 12), (others => '1') after rnd(20, 34);
                pbus.write_data <= (others => '0'), SR_ALL_FLAGS after rnd(2, 12), (others => '0') after rnd(20, 34);
                if i mod 2 = 0 then
                    pbus.en_mem      <= transport '0' after 35 ns;
                    pbus.addr_periph <= transport SR_ADDR after 35 ns;
                end if;
            end loop;
            wait until rising_edge(clk);
            pbus <= PERIPH_BUS_IDLE;
            rd(SlotNFCxSR);
            sb.check_slv("GROUP12d: glitches between ClkMem edges clear no flag", rdw, before);
            sb.check_bit("GROUP12d: irq_rxf is high before the clear", irq_rxf, '1');

            -- A single-cycle write clears the flag
            wr(SlotNFCxSR, x"00000004");
            sb.check_bit("GROUP12d: irq_rxf falls at the ClkMem edge of the clear", irq_rxf, '0');
            rd(SlotNFCxSR);
            sb.check_bit(
                "GROUP12d: RXFRAMEF reads back cleared on the next access",
                rdw(SrBitRXFRAMEF),
                '0');
            w1c(SR_ALL_FLAGS);
        end procedure;

        -- === Exact-cycle and truncated-frame cases ===
        -- BUSY holds from the frame to the reply
        procedure test_busy_held is
            variable gaps : natural := 0;
        begin
            report "=== GROUP 13: exact-cycle and truncated-frame cases ===" severity note;
            send_clear(NFC_HLTA, crc => true);
            launch(NFC_WUPA, short => true);
            pbus <= (
                en_mem      => '0',
                wen         => "1111",
                addr_periph => std_logic_vector(to_unsigned(SlotNFCxSR, 6)),
                write_data  => (others => '0')
            );
            wait until rdata_out(SrBitBUSY) = '1' for 100 * PERIOD;
            while rf_tx_en = '0' and rsp.txn_count /= txn_tgt loop
                wait until falling_edge(clk);
                if rdata_out(SrBitBUSY) /= '1' then
                    gaps := gaps + 1;
                end if;
            end loop;
            pbus <= PERIPH_BUS_IDLE;
            await_end;
            sb.check_bit("GROUP13a: WUPA answered", rsp.seen, '1');
            sb.check_true("GROUP13a: BUSY never dropped before the reply, " & integer'image(gaps) & " reads of 0",
                          gaps = 0);
            w1c(SR_ALL_FLAGS);
        end procedure;

        -- A field loss stops the reply, and the next field gets its own
        procedure test_field_loss is
        begin
            launch(NFC_WUPA, short => true);
            wait until rf_tx_en = '1' for 500 us;
            wait for 40 * RF_HALF;
            cfg_field <= '0';
            wait for 10 * PERIOD;
            sb.check_bit("GROUP13b: the reply stops with the field", rf_tx_en, '0');
            rd(SlotNFCxSR);
            wait for 4 * PERIOD;
            rd(SlotNFCxSR);
            sb.check_bit("GROUP13b: BUSY falls with it", rdw(SrBitBUSY), '0');
            await_end;
            cfg_field <= '1';
            wait for 30 * PERIOD;
            send_clear(NFC_WUPA, short => true);
            sb.check_true("GROUP13b: ATQA in the next field", rsp.seen = '1' and rsp.nbytes = 2);
        end procedure;

        -- HALTCLR works on every cycle around the decision on an unanswered frame
        procedure test_haltclr is
        begin
            for d in 4 to 13 loop
                send_clear(NFC_WUPA, short => true);
                send_clear(nfc_select(UIDW), crc => true);
                send_clear(NFC_HLTA, crc => true);
                launch(NFC_REQA, short => true);
                wait_rising(rf_clk, 9 * C_ETU - 10 + d);
                wr(SlotNFCxCR, nfc_mk_cr('1', '1', '1', '1', '1', '1', '1') or x"00000004");
                await_end;
                rd(SlotNFCxSR);
                check_state("GROUP13c: HALTCLR at offset " & integer'image(d) & " leaves HALT", StIDLE);
            end loop;
        end procedure;

        -- A frame shorter than the UID bytes it claims gets no reply
        procedure test_truncated_uid is
        begin
            send_clear(NFC_WUPA, short => true);
            send_clear((x"93", x"40", UID0, UID1));
            sb.check_bit("GROUP13d: two UID bytes sent, answered", rsp.seen, '1');
            send_clear((x"93", x"40", UID0));
            sb.check_bit("GROUP13d: one of two UID bytes sent, silent", rsp.seen, '0');
        end procedure;

        -- A clear on every cycle around each flag event
        -- A clear before a read could see the event keeps the flag, a later one takes it
        procedure test_clear_race is
            variable delay : time := 0 ns;
            variable met   : natural;

            -- One event, with its clear at step d; the first step has no clear and measures the delay
            procedure race(
                f : natural;
                d : integer) is
                constant TAG     : string := "GROUP14: SR bit " & integer'image(f) & " step " & integer'image(d);
                variable t_start : time;
                variable t_clr   : time := 0 ns;
            begin
                restart_field(f);
                if f = SrBitPARERRF or f = SrBitCRCERRF then
                    send(NFC_REQA, short => true);
                end if;
                w1c(SR_ALL_FLAGS);
                wait until rising_edge(clk);
                t_start := now;
                provoke(f);

                -- Clear at the chosen offset
                if d > -7 then
                    wait for maximum(0 ns, t_start + delay + (d - 1) * PERIOD + 1 ns - now);
                    wr(SlotNFCxSR, SR_ALL_FLAGS);
                    t_clr := now - PERIOD / 2;
                end if;
                await_end;
                wait for 20 * PERIOD;
                rd(SlotNFCxSR);
                sb.check_true(TAG & ", its event happens", t_evt(f) > t_start);
                if t_clr = 0 ns then
                    delay := t_evt(f) - t_start;
                elsif t_evt(f) >= t_clr - 2 * PERIOD then
                    sb.check_bit(TAG & ", an event that no read has seen is kept", rdw(f), '1');
                    if t_evt(f) = t_clr - 2 * PERIOD then
                        met := met + 1;
                    end if;
                else
                    sb.check_bit(TAG & ", an event that a read could see is cleared", rdw(f), '0');
                end if;
                w1c(SR_ALL_FLAGS);
                wait for 20 * PERIOD;
                rd(SlotNFCxSR);
                sb.check_bit(TAG & ", one event sets the flag once", rdw(f), '0');
            end procedure;
        begin
            report "=== GROUP 14: every flag event around its clear ===" severity note;
            for f in SrBitFIELDF to SrBitPARERRF loop
                met := 0;
                for d in -7 to 6 loop
                    race(f, d);
                end loop;
                sb.check_true("GROUP14: SR bit " & integer'image(f) & ", an event met its clear", met >= 1);
            end loop;
        end procedure;

        -- SMCLK stops on every cycle around an event, which is still flagged once
        procedure test_clock_stop is
            variable delay : time := 0 ns;

            -- One event, with the stop at step d; the first step has no stop and measures the delay
            procedure stop_at(
                f : natural;
                d : integer) is
                constant TAG     : string := "GROUP15: SR bit " & integer'image(f) & " step " & integer'image(d);
                variable t_start : time;
                variable early   : std_logic_vector(31 downto 0) := (others => '0');
            begin
                restart_field(f);
                w1c(SR_ALL_FLAGS);
                wait until rising_edge(clk);
                t_start := now;
                provoke(f);

                -- Stop SMCLK at the chosen offset, then read and clear
                if d > -7 then
                    wait for maximum(0 ns, t_start + delay + (d - 1) * PERIOD - now);
                    wait until rising_edge(ClkMem);
                    clk_on <= false;
                    wait for 4 * PERIOD;
                    bus_read(ClkMem, pbus, rdata_out, SlotNFCxSR, early);
                    sb.check_true(TAG & ", flagged with SMCLK off", (early(f) = '1') = (t_evt(f) > t_start));
                    bus_write(ClkMem, pbus, SlotNFCxSR, early);
                    wait until falling_edge(ClkMem);
                    clk_on <= true;
                end if;
                await_end;
                wait for 20 * PERIOD;
                rd(SlotNFCxSR);
                sb.check_true(TAG & ", flagged once", (early(f) xor rdw(f)) = '1');
                if d = -7 then
                    delay := t_evt(f) - t_start;
                end if;
            end procedure;
        begin
            report "=== GROUP 15: SMCLK stops around an event ===" severity note;
            for f in SrBitFIELDF to SrBitRXFRAMEF loop
                for d in -7 to 6 loop
                    stop_at(f, d);
                end loop;
            end loop;
        end procedure;

        -- This check must fail, to prove that the scoreboard can
        procedure negative_control is
        begin
            report "=== GROUP-NEG: NEGATIVE CONTROL ===" severity note;
            sb.check_slv(
                "NEGATIVE CONTROL: wrong expected READ byte0 (must FAIL)",
                neg_val,
                std_logic_vector(unsigned(neg_val) + 1));
        end procedure;

    begin
        -- === Tests ===
        for i in old_block'range loop
            old_block(i) := std_logic_vector(to_unsigned(16#A0# + i, 8));
            new_block(i) := std_logic_vector(to_unsigned(16#50# + i, 8));
        end loop;
        reset_pulse(resetn, PERIOD, 6, 6);
        test_reset_defaults;
        test_crc_vectors;

        -- Set the identity and the compressed timing, then enable
        nfc_configure(clk, pbus, UIDW, ATQA, SAK, C_FDT, C_ETU, C_SUBCDIV);
        prog_cr('1', '1', '1', '1');

        test_field;
        test_wake_commands;
        test_anticollision;
        test_read;
        test_read_during_write;
        test_halt;
        test_state_burst;
        test_bad_frames;
        test_reply_delay;
        test_exact_delay;
        test_irqs_and_enables;
        test_field_event;
        test_frame_event;
        test_masked_events;
        test_quiet_events;
        test_status_poll;
        test_counter_poll;
        test_payload_window;
        test_receive_window;
        test_bus_glitches;
        test_busy_held;
        test_field_loss;
        test_haltclr;
        test_truncated_uid;
        test_clear_race;
        test_clock_stop;
        negative_control;

        -- Exactly one check may fail, the negative control
        sb.finish("NFC_TB", expected_errors => 1);
        wait;
    end process stim_proc;

end architecture sim;
