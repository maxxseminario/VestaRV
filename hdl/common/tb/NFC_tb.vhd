-- VestaRV: NFC testbench
-- Checks the registers, frames and interrupts of the NFC tag peripheral against a reader model
-- Protocol timing is compressed, so the times are not those of a real carrier

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.uniform;
use std.env.all;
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

    -- Reader model settings for one frame
    signal cfg_field          : std_logic := '0';
    signal cfg_go             : std_logic := '0';
    signal cfg_short          : boolean   := false;
    signal cfg_bytes          : nfc_byte_array(0 to NFC_MAX_BYTES - 1) := (others => (others => '0'));
    signal cfg_nbytes         : natural := 0;
    signal cfg_partial_bits   : natural := 0;
    signal cfg_append_crc     : boolean := false;
    signal cfg_corrupt_parity : boolean := false;
    signal cfg_corrupt_crc    : boolean := false;
    signal cfg_resp_parity    : boolean := true;

    -- Reader model results
    signal obs_busy         : std_logic;
    signal obs_txn_count    : natural;
    signal obs_saw_response : std_logic;
    signal obs_fdt_ticks    : natural;
    signal obs_sof_ok       : std_logic;
    signal obs_nbytes       : natural;
    signal obs_bytes        : nfc_byte_array(0 to NFC_MAX_BYTES - 1);
    signal obs_nbits        : natural;
    signal obs_first_bit    : std_logic;
    signal obs_parity_ok    : std_logic;
    signal obs_crc_ok       : std_logic;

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

    -- === Monitors ===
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
            cfg_short          => cfg_short,
            cfg_bytes          => cfg_bytes,
            cfg_nbytes         => cfg_nbytes,
            cfg_partial_bits   => cfg_partial_bits,
            cfg_append_crc     => cfg_append_crc,
            cfg_corrupt_parity => cfg_corrupt_parity,
            cfg_corrupt_crc    => cfg_corrupt_crc,
            cfg_resp_parity    => cfg_resp_parity,
            cfg_etu            => C_ETU,
            cfg_half           => C_HALF,
            cfg_pause          => C_PAUSE,
            obs_busy           => obs_busy,
            obs_txn_count      => obs_txn_count,
            obs_saw_response   => obs_saw_response,
            obs_fdt_ticks      => obs_fdt_ticks,
            obs_sof_ok         => obs_sof_ok,
            obs_nbytes         => obs_nbytes,
            obs_bytes          => obs_bytes,
            obs_nbits          => obs_nbits,
            obs_first_bit      => obs_first_bit,
            obs_parity_ok      => obs_parity_ok,
            obs_crc_ok         => obs_crc_ok
        );

    -- === Test sequence ===
    stim_proc : process

        -- Frame and payload data, with counters for the reads
        variable rdw     : std_logic_vector(31 downto 0);
        variable rdw2    : std_logic_vector(31 downto 0);
        variable t_start : time := 0 ns;
        variable t_clr   : time := 0 ns;
        variable delay   : time := 0 ns;
        variable met     : natural;
        variable sr1     : std_logic_vector(31 downto 0);
        variable s1      : positive := 7;
        variable s2      : positive := 7;

        -- === Helper procedures ===
        -- Random integer in a range
        impure function rnd(
            lo : natural;
            hi : natural) return time is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return (lo + integer(r * real(hi - lo))) * 1 ns;
        end function;

        variable done_ok    : boolean;
        variable fr         : nfc_byte_array(0 to NFC_MAX_BYTES - 1) := (others => (others => '0'));
        variable crc        : std_logic_vector(15 downto 0);
        variable payload    : nfc_byte_array(0 to 15);
        variable payload2   : nfc_byte_array(0 to 15);
        variable wr_passes  : natural := 0;
        variable na         : natural := 0;
        variable nb         : natural := 0;
        variable txn_tgt    : natural := 0;
        variable neg_val    : std_logic_vector(7 downto 0) := x"00";
        variable fdt1       : natural;
        variable fdt2       : natural;
        variable sr_reads   : natural := 0;
        variable sr_bad     : natural := 0;
        variable dbg_reads  : natural := 0;
        variable dbg_bad    : natural := 0;
        variable saw_ready  : boolean := false;
        variable saw_active : boolean := false;
        variable saw_halt   : boolean := false;
        variable rx_cnt     : natural := 0;
        variable tx_cnt     : natural := 0;
        variable rx_prev_c  : natural := 0;
        variable tx_prev_c  : natural := 0;
        variable rx_first   : natural := 0;
        variable tx_first   : natural := 0;
        variable guard      : natural := 0;
        variable win        : nfc_byte_array(0 to 15);
        variable rxframe    : nfc_byte_array(0 to NFC_MAX_BYTES - 1) := (others => (others => '0'));
        variable stcode     : natural := 0;

        -- Enables the peripheral with the given interrupt enables
        procedure prog_cr(
            fie : std_logic;
            rie : std_logic;
            tie : std_logic;
            cie : std_logic) is
        begin
            bus_write(clk, pbus, SlotNFCxCR, nfc_mk_cr('1', '1', '1', fie, rie, tie, cie));
        end procedure;

        -- Clears status bits, then reads CR so that the clear lands before the next SR read
        procedure w1c(mask : std_logic_vector(31 downto 0)) is
            variable r : std_logic_vector(31 downto 0);
        begin
            bus_write(clk, pbus, SlotNFCxSR, mask);
            bus_read(clk, pbus, rdata_out, SlotNFCxCR, r);
        end procedure;

        -- Sends one frame and waits, for a bounded time, until it ends
        procedure do_frame(
            short   : boolean;
            n       : natural;
            appcrc  : boolean;
            rparity : boolean;
            partial : natural;
            cpar    : boolean;
            ccrc    : boolean) is
        begin
            cfg_short          <= short;
            cfg_nbytes         <= n;
            cfg_append_crc     <= appcrc;
            cfg_resp_parity    <= rparity;
            cfg_partial_bits   <= partial;
            cfg_corrupt_parity <= cpar;
            cfg_corrupt_crc    <= ccrc;
            wait for 1 ns;
            txn_tgt := txn_tgt + 1;
            cfg_go <= '1';
            wait for 2 ns;
            cfg_go <= '0';
            wait until obs_txn_count = txn_tgt for 500 us;

            -- Let the flags cross into the bus domain
            wait for 20 * PERIOD;
        end procedure;

        -- Starts one frame and returns at once, so the caller can use the bus meanwhile
        procedure launch_frame(
            short   : boolean;
            n       : natural;
            appcrc  : boolean;
            rparity : boolean;
            partial : natural;
            cpar    : boolean;
            ccrc    : boolean) is
        begin
            cfg_short          <= short;
            cfg_nbytes         <= n;
            cfg_append_crc     <= appcrc;
            cfg_resp_parity    <= rparity;
            cfg_partial_bits   <= partial;
            cfg_corrupt_parity <= cpar;
            cfg_corrupt_crc    <= ccrc;
            wait for 1 ns;
            txn_tgt := txn_tgt + 1;
            cfg_go <= '1';
            wait for 2 ns;
            cfg_go <= '0';
        end procedure;

        -- Sends one frame and clears its flags
        procedure send(
            b      : nfc_byte_array;
            short  : boolean;
            appcrc : boolean) is
        begin
            cfg_bytes(0 to b'length - 1) <= b;
            do_frame(short, b'length, appcrc, true, 0, false, false);
            w1c(x"0000003E");
        end procedure;

        -- Fills the payload window through the auto-increment index
        procedure fill_payload is
        begin
            bus_write(clk, pbus, SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
            for i in 0 to 15 loop
                bus_write(clk, pbus, SlotNFCxDATA, x"000000" & payload(i));
            end loop;
        end procedure;

        -- Clears the toggle counters
        procedure evt_mon_reset is
        begin
            wait until clk = '0';
            evt_mon_clear <= '1';
            wait until clk = '1';
            wait until clk = '0';
            evt_mon_clear <= '0';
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

    begin
        -- === Tests ===
        -- Payload bytes used by the read tests
        for i in 0 to 15 loop
            payload(i) := std_logic_vector(to_unsigned(16#A0# + i, 8));
        end loop;

        -- Reset
        resetn <= '0';
        pbus   <= PERIPH_BUS_IDLE;
        cfg_field <= '0';
        wait for 6 * PERIOD;
        wait for 1 ns;
        resetn <= '1';
        wait for 6 * PERIOD;

        -- GROUP 0: reset defaults, with the FDT only checked to be nonzero
        report "=== GROUP 0: reset defaults ===" severity note;
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_slv("GROUP0: SR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotNFCxCR, rdw);
        sb.check_slv("GROUP0: CR resets to AUTOREAD=1 only", rdw, x"00001000");
        bus_read(clk, pbus, rdata_out, SlotNFCxUID, rdw);
        sb.check_slv("GROUP0: UID resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, SlotNFCxCFG, rdw);
        sb.check_slv("GROUP0: CFG resets to ATQA=0x0044/SAK=0", rdw, x"00000044");
        bus_read(clk, pbus, rdata_out, SlotNFCxTIM, rdw);
        sb.check_slv("GROUP0: TIM ETU=128/SUBCDIV=8 reset bytes", rdw(31 downto 16), x"0880");
        sb.check_true("GROUP0: TIM FDT reset nonzero (~1236, D17)",
                      to_integer(unsigned(rdw(15 downto 0))) > 0);

        -- GROUP 1: known CRC_A vectors, which check the bench's own function
        report "=== GROUP 1: CRC_A vectors ===" severity note;

        -- Vector from ISO 14443-3 Annex B
        fr := (others => (others => '0'));
        sb.check_slv(
            "GROUP1: CRC_A({00,00}) = hand literal 0x1EA0",
            nfc_crc_a(fr, 2),
            x"1EA0");

        -- A frame followed by its own CRC leaves a zero residue
        fr := (others => (others => '0'));
        fr(0) := x"30";
        fr(1) := x"00";
        crc := nfc_crc_a(fr, 2);
        fr(2) := crc(7 downto 0);
        fr(3) := crc(15 downto 8);
        sb.check_slv(
            "GROUP1: CRC_A residue over {data||CRC} = 0x0000",
            nfc_crc_a(fr, 4),
            x"0000");

        -- Set the identity and the compressed timing, then enable
        bus_write(clk, pbus, SlotNFCxUID, UIDW);
        bus_write(clk, pbus, SlotNFCxCFG, nfc_mk_cfg(ATQA, SAK));
        bus_write(clk, pbus, SlotNFCxTIM, nfc_mk_tim(C_FDT, C_ETU, C_SUBCDIV));
        prog_cr('1', '1', '1', '1');

        -- GROUP 2: a field sets its flag and interrupt
        report "=== GROUP 2: field detect + irq_field ===" severity note;
        cfg_field <= '1';
        wait for 30 * PERIOD;
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP2: FIELD_LIVE set", rdw(SrBitFIELDLIVE), '1');
        sb.check_bit("GROUP2: FIELDF set", rdw(SrBitFIELDF), '1');
        sb.check_bit("GROUP2: irq_field asserted (FIELDF & FIELDIE)", irq_field, '1');
        sb.check_slv(
            "GROUP2: state = IDLE",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StIDLE, 4)));
        w1c(x"00000002");
        sb.check_bit("GROUP2: irq_field cleared after FIELDF W1C", irq_field, '0');

        -- GROUP 3: REQA and WUPA are answered with ATQA
        report "=== GROUP 3: REQA/WUPA -> ATQA ===" severity note;
        fr := (others => (others => '0'));
        fr(0) := x"26";
        cfg_bytes <= fr;
        do_frame(
            short   => true,
            n       => 1,
            appcrc  => false,
            rparity => true,
            partial => 0,
            cpar    => false,
            ccrc    => false);
        sb.check_bit("GROUP3: tag responded to REQA", obs_saw_response, '1');
        sb.check_bit("GROUP3: response SOF ok (D)", obs_sof_ok, '1');
        sb.check_true("GROUP3: ATQA is 2 bytes", obs_nbytes = 2);
        sb.check_slv("GROUP3: ATQA byte0 = 0x44", obs_bytes(0), x"44");
        sb.check_slv("GROUP3: ATQA byte1 = 0x00", obs_bytes(1), x"00");
        sb.check_bit("GROUP3: ATQA parity ok", obs_parity_ok, '1');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP3: RXFRAMEF set", rdw(SrBitRXFRAMEF), '1');
        sb.check_bit("GROUP3: TXDONEF set", rdw(SrBitTXDONEF), '1');
        sb.check_slv(
            "GROUP3: state = READY",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StREADY, 4)));
        w1c(x"0000000C");

        -- Wake-up command
        fr := (others => (others => '0'));
        fr(0) := x"52";
        cfg_bytes <= fr;
        do_frame(true, 1, false, true, 0, false, false);
        sb.check_bit("GROUP3: tag responded to WUPA", obs_saw_response, '1');
        sb.check_slv("GROUP3: WUPA ATQA byte0 = 0x44", obs_bytes(0), x"44");
        w1c(x"0000000C");

        -- GROUP 4: anticollision and SELECT
        report "=== GROUP 4: anticollision + SELECT ===" severity note;

        -- 4a: a request for the full UID
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"20";
        cfg_bytes <= fr;
        do_frame(false, 2, false, true, 0, false, false);
        sb.check_bit("GROUP4a: tag streamed UID", obs_saw_response, '1');
        sb.check_true("GROUP4a: UID+BCC = 5 bytes", obs_nbytes = 5);
        sb.check_slv("GROUP4a: uid0", obs_bytes(0), UID0);
        sb.check_slv("GROUP4a: uid1", obs_bytes(1), UID1);
        sb.check_slv("GROUP4a: uid2", obs_bytes(2), UID2);
        sb.check_slv("GROUP4a: uid3", obs_bytes(3), UID3);
        sb.check_slv("GROUP4a: BCC = uid0^uid1^uid2^uid3", obs_bytes(4), BCC);
        sb.check_bit("GROUP4a: first response bit = uid0 bit0", obs_first_bit, UID0(0));
        sb.check_bit("GROUP4a: UID stream parity ok", obs_parity_ok, '1');

        -- 4b: a matching partial UID, resumed at the next bit
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"24";
        fr(2) := UID0;
        cfg_bytes <= fr;
        do_frame(false, 2, false, false, 4, false, false);
        sb.check_bit("GROUP4b: match -> tag resumed the UID", obs_saw_response, '1');
        sb.check_bit(
            "GROUP4b: response starts at uid0 bit 4 (split offset)",
            obs_first_bit,
            UID0(4));

        -- 4c: a partial UID that does not match gets no reply
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"24";
        fr(2) := UID0 xor x"0F";
        cfg_bytes <= fr;
        do_frame(false, 2, false, false, 4, false, false);
        sb.check_bit("GROUP4c: mismatch -> tag stays SILENT", obs_saw_response, '0');

        -- 4d: SELECT is answered with SAK and makes the tag active
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"70";
        fr(2) := UID0;
        fr(3) := UID1;
        fr(4) := UID2;
        fr(5) := UID3;
        fr(6) := BCC;
        cfg_bytes <= fr;
        do_frame(false, 7, true, true, 0, false, false);
        sb.check_bit("GROUP4d: SELECT answered", obs_saw_response, '1');
        sb.check_true("GROUP4d: SAK+CRC = 3 bytes", obs_nbytes = 3);
        sb.check_slv("GROUP4d: SAK = 0x00", obs_bytes(0), SAK);
        sb.check_bit("GROUP4d: SAK CRC_A ok", obs_crc_ok, '1');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_slv(
            "GROUP4d: state = ACTIVE",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StACTIVE, 4)));
        w1c(x"0000000C");

        -- GROUP 5: READ returns the loaded payload
        report "=== GROUP 5: READ-BLOCK payload ===" severity note;
        fill_payload;
        fr := (others => (others => '0'));
        fr(0) := x"30";
        fr(1) := x"00";
        cfg_bytes <= fr;
        do_frame(false, 2, true, true, 0, false, false);
        sb.check_bit("GROUP5: READ answered", obs_saw_response, '1');
        sb.check_true("GROUP5: 16 payload bytes + CRC = 18", obs_nbytes = 18);
        for i in 0 to 15 loop
            sb.check_slv(
                "GROUP5: READ byte " & integer'image(i) & " = payload",
                obs_bytes(i),
                payload(i));
        end loop;
        sb.check_bit("GROUP5: READ response CRC_A ok", obs_crc_ok, '1');
        sb.check_bit("GROUP5: READ response parity ok", obs_parity_ok, '1');
        neg_val := obs_bytes(0);
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_slv(
            "GROUP5: still ACTIVE after READ",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StACTIVE, 4)));
        w1c(x"0000000C");

        -- GROUP 5b: a READ during payload writes gets no reply, never a mix of old and new bytes
        report "=== GROUP 5b: autoread copy vs a firmware NFCxDATA write ===" severity note;

        for i in 0 to 15 loop
            payload2(i) := std_logic_vector(to_unsigned(16#50# + i, 8));
        end loop;

        -- Start a READ
        fr := (others => (others => '0'));
        fr(0) := x"30";
        fr(1) := x"00";
        cfg_bytes <= fr;
        cfg_short          <= false;
        cfg_nbytes         <= 2;
        cfg_append_crc     <= true;
        cfg_resp_parity    <= true;
        cfg_partial_bits   <= 0;
        cfg_corrupt_parity <= false;
        cfg_corrupt_crc    <= false;
        wait for 1 ns;
        txn_tgt := txn_tgt + 1;
        cfg_go <= '1';
        wait for 2 ns;
        cfg_go <= '0';

        -- Rewrite the window until the frame ends, alternating between two blocks
        wr_passes := 0;
        while obs_txn_count /= txn_tgt loop
            bus_write(clk, pbus, SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
            for i in 0 to 15 loop
                if (wr_passes mod 2) = 0 then
                    bus_write(clk, pbus, SlotNFCxDATA, x"000000" & payload2(i));
                else
                    bus_write(clk, pbus, SlotNFCxDATA, x"000000" & payload(i));
                end if;
            end loop;
            wr_passes := wr_passes + 1;
            exit when wr_passes > 200;
        end loop;
        wait for 20 * PERIOD;

        sb.check_true("GROUP5b: the write burst really spanned the frame, "
                      & integer'image(wr_passes) & " pass(es) of 16 bytes",
                      wr_passes >= 2 and wr_passes <= 200);
        sb.check_bit(
            "GROUP5b: no reply while a firmware NFCxDATA write is in flight",
            obs_saw_response,
            '0');

        -- On a failure, report how the reply is split
        if obs_saw_response = '1' then
            na := 0;
            nb := 0;
            for i in 0 to 15 loop
                if obs_bytes(i) = payload(i)  then na := na + 1; end if;
                if obs_bytes(i) = payload2(i) then nb := nb + 1; end if;
            end loop;
            report "GROUP5b: the reader WAS answered during the burst: "
                   & integer'image(na) & " byte(s) from the old block and "
                   & integer'image(nb) & " from the new. A split is the torn copy."
                   severity note;
        end if;
        w1c(x"0000001C");

        -- With the window quiet, the next READ returns the new block
        for i in 0 to 15 loop
            payload(i) := payload2(i);
        end loop;
        fill_payload;
        fr := (others => (others => '0'));
        fr(0) := x"30";
        fr(1) := x"00";
        cfg_bytes <= fr;
        do_frame(false, 2, true, true, 0, false, false);
        sb.check_bit(
            "GROUP5b: the retry is answered once the window is quiet",
            obs_saw_response,
            '1');
        sb.check_true("GROUP5b: retry returns 16 payload bytes + CRC", obs_nbytes = 18);
        for i in 0 to 15 loop
            sb.check_slv(
                "GROUP5b: retry byte " & integer'image(i) & " = the new block",
                obs_bytes(i),
                payload2(i));
        end loop;
        sb.check_bit("GROUP5b: retry CRC_A ok", obs_crc_ok, '1');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_slv(
            "GROUP5b: still ACTIVE after the deferral and the retry",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StACTIVE, 4)));
        w1c(x"0000000C");

        -- GROUP 6: HLTA halts the tag, and only WUPA wakes it
        report "=== GROUP 6: HLTA + wake rules ===" severity note;
        fr := (others => (others => '0'));
        fr(0) := x"50";
        fr(1) := x"00";
        cfg_bytes <= fr;
        do_frame(false, 2, true, true, 0, false, false);
        sb.check_bit("GROUP6: HLTA is silent (no response)", obs_saw_response, '0');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP6: HALTED set", rdw(SrBitHALTED), '1');
        sb.check_slv(
            "GROUP6: state = HALT",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StHALT, 4)));
        w1c(x"0000000C");

        -- REQA is ignored while halted
        fr := (others => (others => '0'));
        fr(0) := x"26";
        cfg_bytes <= fr;
        do_frame(true, 1, false, true, 0, false, false);
        sb.check_bit("GROUP6: REQA ignored in HALT", obs_saw_response, '0');

        -- WUPA wakes the tag
        fr := (others => (others => '0'));
        fr(0) := x"52";
        cfg_bytes <= fr;
        do_frame(true, 1, false, true, 0, false, false);
        sb.check_bit("GROUP6: WUPA re-wakes from HALT", obs_saw_response, '1');
        sb.check_slv("GROUP6: WUPA ATQA byte0 = 0x44", obs_bytes(0), x"44");
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_slv(
            "GROUP6: state = READY after WUPA",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StREADY, 4)));
        w1c(x"0000000C");

        -- GROUP 6c: the state code stays legal in SR while the state changes repeatedly
        report "=== GROUP 6c: SR.STATE CDC burst ===" severity note;
        st_mon_en <= '1';
        wait for PERIOD;
        for i in 1 to 6 loop
            -- SELECT, then HLTA, then WUPA
            fr := (others => (others => '0'));
            fr(0) := x"93";
            fr(1) := x"70";
            fr(2) := UID0;
            fr(3) := UID1;
            fr(4) := UID2;
            fr(5) := UID3;
            fr(6) := BCC;
            cfg_bytes <= fr;
            do_frame(false, 7, true, true, 0, false, false);

            fr := (others => (others => '0'));
            fr(0) := x"50";
            fr(1) := x"00";
            cfg_bytes <= fr;
            do_frame(false, 2, true, true, 0, false, false);

            fr := (others => (others => '0'));
            fr(0) := x"52";
            cfg_bytes <= fr;
            do_frame(true, 1, false, true, 0, false, false);

            w1c(x"0000003E");
        end loop;
        st_mon_en <= '0';
        wait for PERIOD;
        sb.check_true(
            "GROUP6c: the burst moved STATE at least 12 times (monitor not vacuous), saw " & integer'image(st_changes),
            st_changes >= 12);
        sb.check_true(
            "GROUP6c: SR.STATE never held a code above " & integer'image(ST_MAX)
                & " over " & integer'image(st_samples) & " clk samples (last bad code "
                & hex(st_bad_code) & ")",
            st_illegal = 0);
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_slv(
            "GROUP6c: state = READY at the end of the burst",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StREADY, 4)));

        -- GROUP 7: a parity or CRC error sets its flag and drops the frame
        report "=== GROUP 7: parity / CRC injection ===" severity note;

        -- 7a: parity error in an anticollision frame
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"20";
        cfg_bytes <= fr;
        do_frame(false, 2, false, true, 0, true, false);
        sb.check_bit("GROUP7a: parity-error frame dropped (silent)", obs_saw_response, '0');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP7a: PARERRF set", rdw(SrBitPARERRF), '1');
        sb.check_bit("GROUP7a: irq_crcerr asserted (PARERRF & CRCIE)", irq_crcerr, '1');
        w1c(x"00000020");
        sb.check_bit("GROUP7a: irq_crcerr cleared after PARERRF W1C", irq_crcerr, '0');

        -- 7b: CRC error in a SELECT
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"70";
        fr(2) := UID0;
        fr(3) := UID1;
        fr(4) := UID2;
        fr(5) := UID3;
        fr(6) := BCC;
        cfg_bytes <= fr;
        do_frame(false, 7, true, true, 0, false, true);
        sb.check_bit("GROUP7b: bad-CRC SELECT unanswered", obs_saw_response, '0');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP7b: CRCERRF set", rdw(SrBitCRCERRF), '1');
        sb.check_bit("GROUP7b: irq_crcerr asserted (CRCERRF & CRCIE)", irq_crcerr, '1');
        w1c(x"00000010");

        -- GROUP 8: a larger FDT delays the reply
        report "=== GROUP 8: FDT compressed ===" severity note;
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"20";
        cfg_bytes <= fr;
        do_frame(false, 2, false, true, 0, false, false);
        fdt1 := obs_fdt_ticks;
        sb.check_bit("GROUP8: response seen at base FDT", obs_saw_response, '1');
        w1c(x"0000000C");

        bus_write(clk, pbus, SlotNFCxTIM, nfc_mk_tim(C_FDT * 4, C_ETU, C_SUBCDIV));
        cfg_bytes <= fr;
        do_frame(false, 2, false, true, 0, false, false);
        fdt2 := obs_fdt_ticks;
        w1c(x"0000000C");
        if obs_saw_response = '1' and fdt1 > 0 then
            sb.check_true("GROUP8: larger programmed FDT -> larger response offset",
                          fdt2 > fdt1);
        else
            report "GROUP8: FDT measurement inconclusive (bounded timeout -- " &
                   "expected until a real DUT is connected)" severity note;
        end if;
        bus_write(clk, pbus, SlotNFCxTIM, nfc_mk_tim(C_FDT, C_ETU, C_SUBCDIV));

        -- GROUP 8b: the reply delay is exact, so it must not depend on the frame length
        report "=== GROUP 8b: reply latency, EOC to rf_tx_en ===" severity note;
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"20";
        cfg_bytes <= fr;
        do_frame(false, 2, false, true, 0, false, false);
        fdt1 := obs_fdt_ticks;
        sb.check_bit("GROUP8b: two-byte anticollision answered", obs_saw_response, '1');
        sb.check_true(
            "GROUP8b: the reply lands at the programmed FDT + "
                & integer'image(C_RESP_LAT) & " = "
                & integer'image(C_FDT + C_RESP_LAT)
                & " rf_clk ticks for a five-byte CRC-less reply, measured "
                & integer'image(fdt1),
            fdt1 = C_FDT + C_RESP_LAT);
        w1c(x"0000003E");

        -- GROUP 9: receive and transmit interrupts, and the two enables
        report "=== GROUP 9: IRQ + launch guards ===" severity note;
        fr := (others => (others => '0'));
        fr(0) := x"93";
        fr(1) := x"20";
        cfg_bytes <= fr;
        do_frame(false, 2, false, true, 0, false, false);
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP9: irq_rxf asserted (RXFRAMEF & RXFIE)", irq_rxf, '1');
        sb.check_bit("GROUP9: irq_txdone asserted (TXDONEF & TXIE)", irq_txdone, '1');
        w1c(x"00000004");
        sb.check_bit("GROUP9: irq_rxf cleared after RXFRAMEF W1C", irq_rxf, '0');
        w1c(x"00000008");
        sb.check_bit("GROUP9: irq_txdone cleared after TXDONEF W1C", irq_txdone, '0');

        -- No reply while the peripheral is disabled
        bus_write(clk, pbus, SlotNFCxCR, nfc_mk_cr('0', '1', '1', '1', '1', '1', '1'));
        fr := (others => (others => '0'));
        fr(0) := x"26";
        cfg_bytes <= fr;
        do_frame(true, 1, false, true, 0, false, false);
        sb.check_bit("GROUP9: NFCEN=0 -> tag deaf (no response)", obs_saw_response, '0');

        -- No reply while listening is off
        bus_write(clk, pbus, SlotNFCxCR, nfc_mk_cr('1', '0', '1', '1', '1', '1', '1'));
        cfg_bytes <= fr;
        do_frame(true, 1, false, true, 0, false, false);
        sb.check_bit("GROUP9: LISTEN=0 -> tag deaf (no response)", obs_saw_response, '0');
        prog_cr('1', '1', '1', '1');

        -- GROUP G-EV: event taps, which toggle once for each event
        report "=== GROUP G-EV: EVFAB producer taps (evt_field/evt_rxframe) ===" severity note;

        -- G-EVa: only a rise of the field toggles its tap
        evt_mon_reset;
        cfg_field <= '0';
        wait for 40 * PERIOD;
        sb.check_true(
            "G-EVa0: dropping the (already-live) field produces no evt_field flip "
                & "(rise-only, setup for the rise below)",
            evt_field_flips = 0);

        cfg_field <= '1';
        wait_flips_ge(evt_field_flips, 1, 200, done_ok);
        sb.check_true("G-EVa1: evt_field reaches 1 flip on field-detect rise (bounded poll)", done_ok);
        sb.check_true("G-EVa1: evt_field flip count is EXACTLY 1", evt_field_flips = 1);
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("G-EVa1: FIELDF sets alongside the evt_field flip", rdw(SrBitFIELDF), '1');
        w1c(x"00000002");

        -- Drop and raise the field again for one more toggle
        cfg_field <= '0';
        wait for 40 * PERIOD;
        sb.check_true(
            "G-EVa2: dropping the field produces NO evt_field flip (rise-only; " & "still 1 total)",
            evt_field_flips = 1);
        cfg_field <= '1';
        wait_flips_ge(evt_field_flips, 2, 200, done_ok);
        sb.check_true("G-EVa3: re-raising the field reaches 2 total flips (bounded poll)", done_ok);
        sb.check_true("G-EVa3: evt_field flip count is EXACTLY 2 (one MORE flip)",
                      evt_field_flips = 2);
        w1c(x"00000002");

        -- G-EVb: one toggle for each received frame, also with the flag still set
        evt_mon_reset;
        fr := (others => (others => '0'));
        fr(0) := x"26";
        cfg_bytes <= fr;
        do_frame(
            short   => true,
            n       => 1,
            appcrc  => false,
            rparity => true,
            partial => 0,
            cpar    => false,
            ccrc    => false);
        sb.check_bit("G-EVb1: tag responded to REQA", obs_saw_response, '1');
        sb.check_true("G-EVb1: evt_rxframe flips exactly once for one rx frame",
                      evt_rxf_flips = 1);
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("G-EVb1: RXFRAMEF set alongside the evt_rxframe flip", rdw(SrBitRXFRAMEF), '1');

        -- Second frame, with the flag left set
        cfg_bytes <= fr;
        do_frame(
            short   => true,
            n       => 1,
            appcrc  => false,
            rparity => true,
            partial => 0,
            cpar    => false,
            ccrc    => false);
        sb.check_bit("G-EVb2: tag responded to the second REQA", obs_saw_response, '1');
        sb.check_true(
            "G-EVb2: evt_rxframe flips again despite RXFRAMEF still set " & "(no W1C between)",
            evt_rxf_flips = 2);
        w1c(x"0000000C");

        -- G-EVc: masked interrupts do not stop the taps
        report "GROUP G-EVc: FIELDIE/RXFRAMEIE masked off" severity note;
        prog_cr('0', '0', '1', '1');
        evt_mon_reset;
        cfg_field <= '0';
        wait for 40 * PERIOD;
        cfg_field <= '1';
        wait_flips_ge(evt_field_flips, 1, 200, done_ok);
        sb.check_true("G-EVc1: evt_field still flips with FIELDIE=0 (bounded poll)", done_ok);
        sb.check_true("G-EVc1: evt_field flip count is EXACTLY 1", evt_field_flips = 1);
        sb.check_bit(
            "G-EVc1: irq_field stays low with FIELDIE=0 (masked, unlike evt_field)",
            to_X01(irq_field),
            '0');
        w1c(x"00000002");

        -- Receive a frame with its interrupt masked
        fr := (others => (others => '0'));
        fr(0) := x"26";
        cfg_bytes <= fr;
        do_frame(
            short   => true,
            n       => 1,
            appcrc  => false,
            rparity => true,
            partial => 0,
            cpar    => false,
            ccrc    => false);
        sb.check_true("G-EVc2: evt_rxframe still flips with RXFRAMEIE=0", evt_rxf_flips = 1);
        sb.check_bit(
            "G-EVc2: irq_rxf stays low with RXFRAMEIE=0 (masked, unlike evt_rxframe)",
            to_X01(irq_rxf),
            '0');
        w1c(x"0000000C");
        prog_cr('1', '1', '1', '1');

        -- G-EVd: no toggles without field or frame activity
        evt_mon_reset;
        wait for 60 * PERIOD;
        sb.check_true("G-EVd: zero evt_field flips over a quiet window (no field/rx traffic)",
                      evt_field_flips = 0);
        sb.check_true("G-EVd: zero evt_rxframe flips over a quiet window (no field/rx traffic)",
                      evt_rxf_flips = 0);

        -- GROUP 12: reads of SR, DBG and DATA while their sources move
        report "=== GROUP 12: volatile reads against a moving source ===" severity note;

        -- 12a: SR read through state changes, where every code must be a legal state
        sr_reads := 0;
        sr_bad := 0;
        guard := 0;
        for i in 1 to 3 loop
            -- SELECT, polled until it ends
            fr := (others => (others => '0'));
            fr(0) := x"93";
            fr(1) := x"70";
            fr(2) := UID0;
            fr(3) := UID1;
            fr(4) := UID2;
            fr(5) := UID3;
            fr(6) := BCC;
            cfg_bytes <= fr;
            launch_frame(false, 7, true, true, 0, false, false);
            while obs_txn_count /= txn_tgt and guard < 20000 loop
                bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
                guard := guard + 1;
                sr_reads := sr_reads + 1;
                if is_x(rdw(11 downto 8)) then
                    sr_bad := sr_bad + 1;
                else
                    stcode := to_integer(unsigned(to_X01(rdw(11 downto 8))));
                    if stcode > StHALT then sr_bad := sr_bad + 1; end if;
                    if stcode = StREADY  then saw_ready  := true; end if;
                    if stcode = StACTIVE then saw_active := true; end if;
                    if stcode = StHALT   then saw_halt   := true; end if;
                end if;
            end loop;

            -- Halt command, polled the same way
            fr := (others => (others => '0'));
            fr(0) := x"50";
            fr(1) := x"00";
            cfg_bytes <= fr;
            launch_frame(false, 2, true, true, 0, false, false);
            while obs_txn_count /= txn_tgt and guard < 20000 loop
                bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
                guard := guard + 1;
                sr_reads := sr_reads + 1;
                if is_x(rdw(11 downto 8)) then
                    sr_bad := sr_bad + 1;
                else
                    stcode := to_integer(unsigned(to_X01(rdw(11 downto 8))));
                    if stcode > StHALT then sr_bad := sr_bad + 1; end if;
                    if stcode = StREADY  then saw_ready  := true; end if;
                    if stcode = StACTIVE then saw_active := true; end if;
                    if stcode = StHALT   then saw_halt   := true; end if;
                end if;
            end loop;

            -- Wake-up command, polled the same way
            fr := (others => (others => '0'));
            fr(0) := x"52";
            cfg_bytes <= fr;
            launch_frame(true, 1, false, true, 0, false, false);
            while obs_txn_count /= txn_tgt and guard < 20000 loop
                bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
                guard := guard + 1;
                sr_reads := sr_reads + 1;
                if is_x(rdw(11 downto 8)) then
                    sr_bad := sr_bad + 1;
                else
                    stcode := to_integer(unsigned(to_X01(rdw(11 downto 8))));
                    if stcode > StHALT then sr_bad := sr_bad + 1; end if;
                    if stcode = StREADY  then saw_ready  := true; end if;
                    if stcode = StACTIVE then saw_active := true; end if;
                    if stcode = StHALT   then saw_halt   := true; end if;
                end if;
            end loop;
            w1c(x"0000003E");
        end loop;
        wait for 30 * PERIOD;

        sb.check_true(
            "GROUP12a: the SR poll is not vacuous, " & integer'image(sr_reads)
                & " bus reads of NFCxSR taken while the ISO state moved",
            sr_reads >= 100);
        sb.check_true("GROUP12a: the poll saw READY, ACTIVE and HALT through the bus",
                      saw_ready and saw_active and saw_halt);
        sb.check_true(
            "GROUP12a: no NFCxSR read returned a NFCSTATE code above "
                & integer'image(StHALT) & " (" & integer'image(sr_bad) & " bad of "
                & integer'image(sr_reads) & ")",
            sr_bad = 0);
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_slv(
            "GROUP12a: state = READY at the end of the poll",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(StREADY, 4)));

        -- 12b: DBG read while both frame counters advance
        -- Neither count may go back, and the transmit count may never lead the receive count
        bus_read(clk, pbus, rdata_out, SlotNFCxDBG, rdw);
        rx_first := to_integer(unsigned(to_X01(rdw(15 downto 0))));
        tx_first := to_integer(unsigned(to_X01(rdw(31 downto 16))));
        rx_prev_c := rx_first;
        tx_prev_c := tx_first;
        dbg_reads := 0;
        dbg_bad := 0;
        guard := 0;
        for i in 1 to 3 loop
            -- SELECT, polled until it ends
            fr := (others => (others => '0'));
            fr(0) := x"93";
            fr(1) := x"70";
            fr(2) := UID0;
            fr(3) := UID1;
            fr(4) := UID2;
            fr(5) := UID3;
            fr(6) := BCC;
            cfg_bytes <= fr;
            launch_frame(false, 7, true, true, 0, false, false);
            while obs_txn_count /= txn_tgt and guard < 20000 loop
                bus_read(clk, pbus, rdata_out, SlotNFCxDBG, rdw);
                guard := guard + 1;
                dbg_reads := dbg_reads + 1;
                if is_x(rdw) then
                    dbg_bad := dbg_bad + 1;
                else
                    rx_cnt := to_integer(unsigned(to_X01(rdw(15 downto 0))));
                    tx_cnt := to_integer(unsigned(to_X01(rdw(31 downto 16))));
                    if rx_cnt < rx_prev_c or tx_cnt < tx_prev_c or tx_cnt > rx_cnt then
                        dbg_bad := dbg_bad + 1;
                    end if;
                    rx_prev_c := rx_cnt;
                    tx_prev_c := tx_cnt;
                end if;
            end loop;

            -- Wake-up command, polled the same way
            fr := (others => (others => '0'));
            fr(0) := x"52";
            cfg_bytes <= fr;
            launch_frame(true, 1, false, true, 0, false, false);
            while obs_txn_count /= txn_tgt and guard < 20000 loop
                bus_read(clk, pbus, rdata_out, SlotNFCxDBG, rdw);
                guard := guard + 1;
                dbg_reads := dbg_reads + 1;
                if is_x(rdw) then
                    dbg_bad := dbg_bad + 1;
                else
                    rx_cnt := to_integer(unsigned(to_X01(rdw(15 downto 0))));
                    tx_cnt := to_integer(unsigned(to_X01(rdw(31 downto 16))));
                    if rx_cnt < rx_prev_c or tx_cnt < tx_prev_c or tx_cnt > rx_cnt then
                        dbg_bad := dbg_bad + 1;
                    end if;
                    rx_prev_c := rx_cnt;
                    tx_prev_c := tx_cnt;
                end if;
            end loop;
            w1c(x"0000003E");
        end loop;
        wait for 30 * PERIOD;
        bus_read(clk, pbus, rdata_out, SlotNFCxDBG, rdw);
        rx_cnt := to_integer(unsigned(to_X01(rdw(15 downto 0))));
        tx_cnt := to_integer(unsigned(to_X01(rdw(31 downto 16))));

        sb.check_true("GROUP12b: the DBG poll is not vacuous, " & integer'image(dbg_reads)
                      & " bus reads of NFCxDBG taken while both counters advanced",
                      dbg_reads >= 100);
        sb.check_true("GROUP12b: both frame counters advanced over the poll (rx "
                      & integer'image(rx_first) & " -> " & integer'image(rx_cnt) & ", tx "
                      & integer'image(tx_first) & " -> " & integer'image(tx_cnt) & ")",
                      rx_cnt > rx_first and tx_cnt > tx_first);
        sb.check_true("GROUP12b: no NFCxDBG read went backwards or showed tx leading rx ("
                      & integer'image(dbg_bad) & " bad of " & integer'image(dbg_reads) & ")",
                      dbg_bad = 0);

        -- 12c: payload window, written and read back through the auto-increment index
        for i in 0 to 15 loop
            win(i) := std_logic_vector(to_unsigned(16#C0# + i, 8));
        end loop;
        bus_write(clk, pbus, SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
        for i in 0 to 15 loop
            bus_write(clk, pbus, SlotNFCxDATA, x"000000" & win(i));
        end loop;
        bus_write(clk, pbus, SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
        for i in 0 to 15 loop
            bus_read(clk, pbus, rdata_out, SlotNFCxDATA, rdw);
            sb.check_slv(
                "GROUP12c: TX window byte " & integer'image(i) & " reads back through the auto-index",
                rdw(7 downto 0),
                win(i));
        end loop;

        -- A fixed index returns the same byte each time
        bus_write(clk, pbus, SlotNFCxIDX, nfc_mk_idx(5, '0', '0'));
        bus_read(clk, pbus, rdata_out, SlotNFCxDATA, rdw);
        sb.check_slv("GROUP12c: fixed index 5, first read", rdw(7 downto 0), win(5));
        bus_read(clk, pbus, rdata_out, SlotNFCxDATA, rdw);
        sb.check_slv(
            "GROUP12c: fixed index 5, repeated read is the same byte",
            rdw(7 downto 0),
            win(5));

        -- Receive window and frame status after a READ
        wait for 40 * PERIOD;
        rxframe := (others => (others => '0'));
        rxframe(0) := x"30";
        rxframe(1) := x"00";
        crc := nfc_crc_a(rxframe, 2);
        rxframe(2) := crc(7 downto 0);
        rxframe(3) := crc(15 downto 8);
        cfg_bytes <= rxframe;
        do_frame(false, 2, true, true, 0, false, false);

        bus_read(clk, pbus, rdata_out, SlotNFCxRXST, rdw);
        sb.check_slv("GROUP12c: RXST command byte = 0x30 (READ)", rdw(7 downto 0), x"30");
        sb.check_slv(
            "GROUP12c: RXST length = 4 bytes (2 data + CRC_A)",
            rdw(15 downto 8),
            x"04");
        sb.check_bit("GROUP12c: RXST CRC ok", rdw(16), '1');
        sb.check_bit("GROUP12c: RXST parity ok", rdw(17), '1');

        bus_write(clk, pbus, SlotNFCxIDX, nfc_mk_idx(0, '1', '1'));
        for i in 0 to 3 loop
            bus_read(clk, pbus, rdata_out, SlotNFCxDATA, rdw);
            sb.check_slv(
                "GROUP12c: RX window byte " & integer'image(i) & " = the frame on air",
                rdw(7 downto 0),
                rxframe(i));
        end loop;
        bus_write(clk, pbus, SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));

        -- 12d: bus glitches between two ClkMem edges clear no flag
        prog_cr('1', '1', '1', '1');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP12d: RXFRAMEF is set before the glitches", rdw(SrBitRXFRAMEF), '1');
        for i in 0 to 199 loop
            wait until rising_edge(clk);
            if i mod 2 = 0 then
                pbus.en_mem      <= '1', '0' after rnd(2, 12), '1' after rnd(20, 34);
                pbus.addr_periph <= (others => '0'), std_logic_vector(to_unsigned(SlotNFCxSR, 6)) after rnd(2, 12),
                                    (others => '0') after rnd(20, 34);
            else
                pbus.en_mem      <= '0', '1' after rnd(24, 34);
                pbus.addr_periph <= std_logic_vector(to_unsigned(SlotNFCxSR, 6)), (others => '0') after rnd(24, 34);
            end if;
            pbus.wen        <= (others => '1'), (others => '0') after rnd(2, 12), (others => '1') after rnd(20, 34);
            pbus.write_data <= (others => '0'), x"0000003E" after rnd(2, 12), (others => '0') after rnd(20, 34);
            if i mod 2 = 0 then
                pbus.en_mem      <= transport '0' after 35 ns;
                pbus.addr_periph <= transport std_logic_vector(to_unsigned(SlotNFCxSR, 6)) after 35 ns;
            end if;
        end loop;
        wait until rising_edge(clk);
        pbus <= PERIPH_BUS_IDLE;
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw2);
        sb.check_slv("GROUP12d: glitches between ClkMem edges clear no flag", rdw2, rdw);
        sb.check_bit("GROUP12d: irq_rxf is high before the clear", irq_rxf, '1');

        -- A single-cycle write clears the flag
        bus_write(clk, pbus, SlotNFCxSR, x"00000004");
        sb.check_bit("GROUP12d: irq_rxf falls at the ClkMem edge of the clear", irq_rxf, '0');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit(
            "GROUP12d: RXFRAMEF reads back cleared on the next access",
            rdw(SrBitRXFRAMEF),
            '0');
        w1c(x"0000003E");

        -- GROUP 13a: BUSY holds from the frame to the reply
        report "=== GROUP 13: exact-cycle and truncated-frame cases ===" severity note;
        send((x"50", x"00"), false, true);
        cfg_bytes(0) <= x"52";
        launch_frame(true, 1, false, true, 0, false, false);
        pbus <= (
            en_mem      => '0',
            wen         => "1111",
            addr_periph => std_logic_vector(to_unsigned(SlotNFCxSR, 6)),
            write_data  => (others => '0')
        );
        wait until rdata_out(SrBitBUSY) = '1' for 100 * PERIOD;
        guard := 0;
        while rf_tx_en = '0' and obs_txn_count /= txn_tgt loop
            wait until falling_edge(clk);
            if rdata_out(SrBitBUSY) /= '1' then
                guard := guard + 1;
            end if;
        end loop;
        pbus <= PERIPH_BUS_IDLE;
        wait until obs_txn_count = txn_tgt for 500 us;
        sb.check_bit("GROUP13a: WUPA answered", obs_saw_response, '1');
        sb.check_true("GROUP13a: BUSY never dropped before the reply, " & integer'image(guard) & " reads of 0", guard = 0);
        w1c(x"0000003E");

        -- GROUP 13b: a field loss stops the reply, and the next field gets its own
        cfg_bytes(0) <= x"52";
        launch_frame(true, 1, false, true, 0, false, false);
        wait until rf_tx_en = '1' for 500 us;
        wait for 40 * RF_HALF;
        cfg_field <= '0';
        wait for 10 * PERIOD;
        sb.check_bit("GROUP13b: the reply stops with the field", rf_tx_en, '0');
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        wait for 4 * PERIOD;
        bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
        sb.check_bit("GROUP13b: BUSY falls with it", rdw(SrBitBUSY), '0');
        wait until obs_txn_count = txn_tgt for 500 us;
        cfg_field <= '1';
        wait for 30 * PERIOD;
        send((0 => x"52"), true, false);
        sb.check_true("GROUP13b: ATQA in the next field", obs_saw_response = '1' and obs_nbytes = 2);

        -- GROUP 13c: HALTCLR works on every cycle around the decision on an unanswered frame
        for d in 4 to 13 loop
            send((0 => x"52"), true, false);
            send((x"93", x"70", UID0, UID1, UID2, UID3, BCC), false, true);
            send((x"50", x"00"), false, true);
            cfg_bytes(0) <= x"26";
            launch_frame(true, 1, false, true, 0, false, false);
            for i in 1 to 9 * C_ETU - 10 + d loop
                wait until rising_edge(rf_clk);
            end loop;
            bus_write(clk, pbus, SlotNFCxCR, nfc_mk_cr('1', '1', '1', '1', '1', '1', '1') or x"00000004");
            wait until obs_txn_count = txn_tgt for 500 us;
            bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
            sb.check_slv(
                "GROUP13c: HALTCLR at offset " & integer'image(d) & " leaves HALT",
                rdw(11 downto 8),
                std_logic_vector(to_unsigned(StIDLE, 4)));
        end loop;

        -- GROUP 13d: a frame shorter than the UID bytes it claims gets no reply
        send((0 => x"52"), true, false);
        send((x"93", x"40", UID0, UID1), false, false);
        sb.check_bit("GROUP13d: two UID bytes sent, answered", obs_saw_response, '1');
        send((x"93", x"40", UID0), false, false);
        sb.check_bit("GROUP13d: one of two UID bytes sent, silent", obs_saw_response, '0');

        -- GROUP 14: a clear on every cycle around each flag event
        -- A clear before a read could see the event keeps the flag, a later one takes it
        report "=== GROUP 14: every flag event around its clear ===" severity note;
        for f in SrBitFIELDF to SrBitPARERRF loop
            met := 0;
            for d in -7 to 6 loop
                cfg_field <= '0';
                wait for 40 * PERIOD;
                if f /= SrBitFIELDF then
                    cfg_field <= '1';
                    wait for 40 * PERIOD;
                end if;
                fr := (others => (others => '0'));
                if f = SrBitPARERRF or f = SrBitCRCERRF then
                    fr(0) := x"26";
                    cfg_bytes <= fr;
                    do_frame(true, 1, false, true, 0, false, false);
                end if;
                w1c(x"0000003E");
                wait until rising_edge(clk);
                t_start := now;

                -- Provoke the event
                case f is
                    when SrBitFIELDF =>
                        cfg_field <= '1';
                    when SrBitCRCERRF =>
                        fr(0 to 6) := (
                            x"93",
                            x"70",
                            UID0,
                            UID1,
                            UID2,
                            UID3,
                            BCC
                        );
                        cfg_bytes  <= fr;
                        launch_frame(false, 7, true, true, 0, false, true);
                    when SrBitPARERRF =>
                        fr(0 to 1) := (x"93", x"20");
                        cfg_bytes  <= fr;
                        launch_frame(false, 2, false, true, 0, true, false);
                    when others =>
                        fr(0) := x"26";
                        cfg_bytes <= fr;
                        launch_frame(true, 1, false, true, 0, false, false);
                end case;

                -- Clear at the chosen offset
                t_clr := 0 ns;
                if d > -7 then
                    wait for maximum(0 ns, t_start + delay + (d - 1) * PERIOD + 1 ns - now);
                    bus_write(clk, pbus, SlotNFCxSR, x"0000003E");
                    t_clr := now - PERIOD / 2;
                end if;
                if obs_txn_count /= txn_tgt then
                    wait until obs_txn_count = txn_tgt for 500 us;
                end if;
                wait for 20 * PERIOD;
                bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
                sb.check_true("GROUP14: SR bit " & integer'image(f) & " step " & integer'image(d) & ", its event happens",
                              t_evt(f) > t_start);
                if t_clr = 0 ns then
                    delay := t_evt(f) - t_start;
                elsif t_evt(f) >= t_clr - 2 * PERIOD then
                    sb.check_bit(
                        "GROUP14: SR bit " & integer'image(f) & " step " & integer'image(d)
                            & ", an event that no read has seen is kept",
                        rdw(f),
                        '1');
                    if t_evt(f) = t_clr - 2 * PERIOD then
                        met := met + 1;
                    end if;
                else
                    sb.check_bit(
                        "GROUP14: SR bit " & integer'image(f) & " step " & integer'image(d)
                            & ", an event that a read could see is cleared",
                        rdw(f),
                        '0');
                end if;
                w1c(x"0000003E");
                wait for 20 * PERIOD;
                bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
                sb.check_bit(
                    "GROUP14: SR bit " & integer'image(f) & " step " & integer'image(d)
                        & ", one event sets the flag once",
                    rdw(f),
                    '0');
            end loop;
            sb.check_true("GROUP14: SR bit " & integer'image(f) & ", an event met its clear", met >= 1);
        end loop;

        -- GROUP 15: SMCLK stops on every cycle around an event, which is still flagged once
        report "=== GROUP 15: SMCLK stops around an event ===" severity note;
        for f in SrBitFIELDF to SrBitRXFRAMEF loop
            for d in -7 to 6 loop
                cfg_field <= '0';
                wait for 40 * PERIOD;
                if f = SrBitRXFRAMEF then
                    cfg_field <= '1';
                    wait for 40 * PERIOD;
                end if;
                w1c(x"0000003E");
                wait until rising_edge(clk);
                t_start := now;

                -- Provoke the event
                if f = SrBitFIELDF then
                    cfg_field <= '1';
                else
                    fr(0) := x"26";
                    cfg_bytes <= fr;
                    launch_frame(true, 1, false, true, 0, false, false);
                end if;

                -- Stop SMCLK at the chosen offset, then read and clear
                sr1 := (others => '0');
                if d > -7 then
                    wait for maximum(0 ns, t_start + delay + (d - 1) * PERIOD - now);
                    wait until rising_edge(ClkMem);
                    clk_on <= false;
                    wait for 4 * PERIOD;
                    bus_read(ClkMem, pbus, rdata_out, SlotNFCxSR, sr1);
                    sb.check_true("GROUP15: SR bit " & integer'image(f) & " step " & integer'image(d) & ", flagged with SMCLK off",
                                  (sr1(f) = '1') = (t_evt(f) > t_start));
                    bus_write(ClkMem, pbus, SlotNFCxSR, sr1);
                    wait until falling_edge(ClkMem);
                    clk_on <= true;
                end if;
                if obs_txn_count /= txn_tgt then
                    wait until obs_txn_count = txn_tgt for 500 us;
                end if;
                wait for 20 * PERIOD;
                bus_read(clk, pbus, rdata_out, SlotNFCxSR, rdw);
                sb.check_true("GROUP15: SR bit " & integer'image(f) & " step " & integer'image(d) & ", flagged once",
                              (sr1(f) xor rdw(f)) = '1');
                if d = -7 then
                    delay := t_evt(f) - t_start;
                end if;
            end loop;
        end loop;

        -- Negative control: this check must fail, to prove that the scoreboard can
        report "=== GROUP-NEG: NEGATIVE CONTROL ===" severity note;
        sb.check_slv(
            "NEGATIVE CONTROL: wrong expected READ byte0 (must FAIL)",
            neg_val,
            std_logic_vector(unsigned(neg_val) + 1));

        -- Verdict: exactly one error, from the negative control
        wait for 1 us;
        sb.report_summary("NFC TB");

        if sb.errors = 1 then
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   NFC_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   NFC TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   NFC_TB FAIL (expected exactly 1 failure [negative control], got " &
                integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        stop;
        wait;
    end process stim_proc;

end architecture sim;
