-- Random test of the NFC peripheral: reader frames, register traffic and disturbances
-- A tag model predicts each undisturbed exchange; after a disturbance the tag must recover
-- A failure prints the seed, episode and step that reproduce it

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.nfc_bfm_pkg.all;

entity NFC_rand_tb is
    generic (
        SEED     : positive := 1;
        EPISODES : positive := 12;
        STEPS    : positive := 25
    );
end entity NFC_rand_tb;

architecture sim of NFC_rand_tb is

    -- === Types ===
    -- Line symbols of the reader code
    type sym_t is (
        SX,
        SY,
        SZ
    );
    type sym_vec is array (natural range <>) of sym_t;

    -- Expected effect of one frame: reply bits, next state and event flags
    type expect_t is record
        reply : boolean;
        bits  : std_logic_vector(0 to 191);
        n     : natural;
        state : natural;
        flags : std_logic_vector(5 downto 1);
        rxst  : std_logic_vector(17 downto 0);
        pay   : boolean;
    end record;

    -- === Signal declarations ===
    -- Clocks and pins of the device under test
    signal h_clk     : time      := 20 ns;
    signal h_mem     : time      := 20 ns;
    signal h_rf      : time      := 20 ns;
    signal clk       : std_logic := '0';
    signal ClkMem    : std_logic := '0';
    signal rf_clk    : std_logic := '0';
    signal resetn    : std_logic := '0';
    signal field     : std_logic := '0';
    signal rf_rx     : std_logic := '1';
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);
    signal irq       : std_logic_vector(4 downto 1);
    signal rf_txmod  : std_logic;
    signal rf_tx_en  : std_logic;
    signal afe_en    : std_logic;
    signal evt_field : std_logic;
    signal evt_rx    : std_logic;

    -- Line timing of the current episode
    signal etu   : positive := 16;
    signal pause : positive := 3;
    signal subc  : positive := 2;

    -- Frame handed to the sender
    signal syms     : sym_vec(0 to 399) := (others => SY);
    signal sym_n    : natural   := 0;
    signal snd_go   : std_logic := '0';
    signal snd_stop : std_logic := '0';
    signal snd_busy : std_logic := '0';

    -- What the capture process saw of the replies
    signal cap_n     : natural := 0;
    signal cap_ticks : natural := 0;
    signal cap_bad   : natural := 0;
    signal cap_mods  : std_logic_vector(0 to 511) := (others => '0');

    -- Results of the background monitors
    signal poll_on   : std_logic := '0';
    signal busy_gaps : natural   := 0;
    signal evt_rx_n  : natural   := 0;
    signal dark_tx   : natural   := 0;

begin

    -- === Clocks ===
    -- Free-running clocks, with a random ratio in each episode
    clk    <= not clk after h_clk;
    ClkMem <= not ClkMem after h_mem;
    rf_clk <= not rf_clk after h_rf;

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
            ClkMem       => ClkMem,
            EnMemPeriph  => pbus.en_mem,
            WEn          => pbus.wen,
            MABPart      => pbus.addr_periph,
            wdata        => pbus.write_data,
            rdata_out    => rdata_out,
            rf_clk       => rf_clk,
            field_detect => field,
            rf_rx        => rf_rx,
            rf_txmod     => rf_txmod,
            rf_tx_en     => rf_tx_en,
            afe_en       => afe_en,
            evt_field    => evt_field,
            evt_rxframe  => evt_rx
        );

    -- === Reader and monitors ===
    -- Plays the symbols as pauses of the carrier
    sender : process
    begin
        rf_rx    <= '1';
        snd_busy <= '0';
        wait on snd_go;
        snd_busy <= '1';
        frame : for i in 0 to sym_n - 1 loop
            for t in 0 to etu - 1 loop
                if (syms(i) = SZ and t < pause)
                   or (syms(i) = SX and t >= etu / 2 and t < etu / 2 + pause) then
                    rf_rx <= '0';
                else
                    rf_rx <= '1';
                end if;
                wait until rising_edge(rf_clk);
                exit frame when snd_stop = '1';
            end loop;
        end loop;
    end process;

    -- Records each half bit of a reply and checks the subcarrier
    capture : process (rf_clk)
        variable t    : natural := 0;
        variable h    : natural := 0;
        variable ph   : natural := 0;
        variable mods : std_logic_vector(0 to 511) := (others => '0');
        variable want : std_logic;
    begin
        if falling_edge(rf_clk) then
            if rf_tx_en = '1' then
                h  := (t / (etu / 2)) mod 512;
                ph := t mod (etu / 2);
                if ph = 0 then
                    mods(h) := '0';
                elsif ph = subc then
                    mods(h) := rf_txmod;
                end if;
                want := '0';
                if (ph / subc) mod 2 = 1 then
                    want := mods(h);
                end if;
                if rf_txmod /= want then
                    cap_bad <= cap_bad + 1;
                end if;
                t := t + 1;
            else
                if rf_txmod /= '0' or rf_tx_en /= '0' then
                    cap_bad <= cap_bad + 1;
                end if;
                if t > 0 then
                    cap_ticks <= t;
                    cap_mods  <= mods;
                    cap_n     <= cap_n + 1;
                    t         := 0;
                end if;
            end if;
        end if;
    end process;

    -- Counts BUSY dropping while a status read is held
    busy_mon : process (ClkMem)
    begin
        if falling_edge(ClkMem) and poll_on = '1' and rdata_out(SrBitBUSY) /= '1' then
            busy_gaps <= busy_gaps + 1;
        end if;
    end process;

    -- Counts receive event edges
    evt_mon : process (evt_rx)
    begin
        if evt_rx'event and resetn = '1' then
            evt_rx_n <= evt_rx_n + 1;
        end if;
    end process;

    -- Counts transmission without a field, once the loss has crossed the clocks
    dark_mon : process (
        rf_clk,
        clk,
        field)
        variable nc : natural := 0;
        variable nr : natural := 0;
    begin
        if field /= '0' then
            nc := 0;
            nr := 0;
        else
            if rising_edge(clk) and nc < 4 then
                nc := nc + 1;
            end if;
            if rising_edge(rf_clk) and nc = 4 then
                if nr < 4 then
                    nr := nr + 1;
                elsif rf_tx_en = '1' then
                    dark_tx <= dark_tx + 1;
                end if;
            end if;
        end if;
    end process;

    -- === Test sequence ===
    -- Runs the random episodes and the model that predicts them
    stim : process
        variable s1     : positive;
        variable s2     : positive;
        variable ep     : natural := 0;
        variable stp    : natural := 0;
        variable errs   : natural := 0;
        variable frames : natural := 0;
        variable rdw    : std_logic_vector(31 downto 0);

        -- The tag as software and the reader see it
        variable uid    : std_logic_vector(31 downto 0);
        variable uid_nx : std_logic_vector(31 downto 0);
        variable atqa   : std_logic_vector(15 downto 0);
        variable sak    : std_logic_vector(7 downto 0);
        variable fdt    : natural;
        variable mem    : nfc_byte_array(0 to 63);
        variable mem2   : nfc_byte_array(0 to 63);
        variable st     : natural;
        variable flags  : std_logic_vector(5 downto 1);
        variable rxc    : natural;
        variable txc    : natural;

        -- The frame being sent
        variable fb    : nfc_byte_array(0 to 39);
        variable fn    : natural;
        variable ftail : natural;
        variable fpar  : integer;
        variable ex    : expect_t;
        variable ex2   : expect_t;

        -- === Helper procedures ===
        -- Boolean to std_logic
        function bool2sl(b : boolean) return std_logic is
        begin
            if b then
                return '1';
            end if;
            return '0';
        end function;

        -- Random integer in a range
        impure function rnd(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(floor(r * real(hi - lo + 1)));
        end function;

        -- True with the given percentage
        impure function chance(pct : natural) return boolean is
        begin
            return rnd(1, 100) <= pct;
        end function;

        -- Random byte
        impure function rbyte return std_logic_vector is
        begin
            return std_logic_vector(to_unsigned(rnd(0, 255), 8));
        end function;

        -- Bytes of the frame being sent, for messages
        impure function frame_img return string is
            variable s : string(1 to 2 * 40) := (others => ' ');
        begin
            for i in 0 to minimum(fn, 39) loop
                s(2 * i + 1 to 2 * i + 2) := hex(fb(i));
            end loop;
            return "frame " & s(1 to 2 * minimum(fn, 39) + 2) & "/" & integer'image(ftail)
                   & " bits of the last byte, parity error at " & integer'image(fpar);
        end function;

        -- Counts a failure and prints how to reproduce it
        procedure check(
            ok  : boolean;
            msg : string) is
        begin
            if not ok then
                errs := errs + 1;
                report "NFC_RAND_TB FAIL SEED=" & integer'image(SEED) & " episode " & integer'image(ep)
                       & " step " & integer'image(stp) & ": " & msg & "; " & frame_img severity warning;
            end if;
        end procedure;

        -- Expected value of the debug register from the two frame counts
        impure function dbg(
            tx : natural;
            rx : natural) return std_logic_vector is
        begin
            return std_logic_vector(to_unsigned(tx, 16) & to_unsigned(rx, 16));
        end function;

        -- Waits a number of rf_clk ticks
        procedure ticks(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(rf_clk);
            end loop;
        end procedure;

        -- Waits until any level or state change has reached the bus
        procedure settle is
        begin
            wait for 32 * (h_clk + h_mem + h_rf);
        end procedure;

        -- Register write
        procedure wr(
            slot : natural;
            d    : std_logic_vector(31 downto 0)) is
        begin
            bus_write(ClkMem, pbus, slot, d);
        end procedure;

        -- Register read into rdw
        procedure rd(slot : natural) is
        begin
            bus_read(ClkMem, pbus, rdata_out, slot, rdw);
        end procedure;

        -- Control register write
        procedure cr(
            en      : std_logic;
            listen  : std_logic;
            haltclr : std_logic) is
            variable v : std_logic_vector(31 downto 0) := nfc_mk_cr(en, listen, '1', '1', '1', '1', '1');
        begin
            v(CrBitHALTCLR) := haltclr;
            wr(SlotNFCxCR, v);
        end procedure;

        -- Encodes the frame and starts the sender
        procedure launch(eoc_iso : boolean) is
            variable n    : natural := 1;
            variable last : std_logic := '0';

            -- Appends one bit in the line code
            procedure put(b : std_logic) is
            begin
                if b = '1' then
                    syms(n) <= SX;
                elsif last = '1' then
                    syms(n) <= SY;
                else
                    syms(n) <= SZ;
                end if;
                last := b;
                n    := n + 1;
            end procedure;
        begin
            syms(0) <= SZ;
            for i in 0 to fn - 1 loop
                for j in 0 to 7 loop
                    put(fb(i)(j));
                end loop;
                put(nfc_parity(fb(i)) xor bool2sl(i = fpar));
            end loop;
            for j in 0 to ftail - 1 loop
                put(fb(fn)(j));
            end loop;

            -- ISO end of frame is a zero, the plain form just stops; a lone byte needs the ISO form
            if eoc_iso or (fn = 1 and ftail = 0) then
                put('0');
            end if;
            syms(n)     <= SY;
            syms(n + 1) <= SY;
            sym_n       <= n + 2;
            wait for 0 ns;
            frames := frames + 1;
            snd_go <= not snd_go;
            wait until snd_busy = '1';
        end procedure;

        -- Appends a CRC, good or damaged
        procedure put_crc(good : boolean) is
            variable c : std_logic_vector(15 downto 0) := nfc_crc_a(fb, fn);
            variable k : natural;
        begin
            if not good then
                k    := rnd(0, 15);
                c(k) := not c(k);
            end if;
            fb(fn)     := c(7 downto 0);
            fb(fn + 1) := c(15 downto 8);
            fn         := fn + 2;
        end procedure;

        -- Kinds of frame the reader sends
        type cmd_t is (
            REQA,
            WUPA,
            ANTI,
            SEL,
            RDBLK,
            HLTA,
            JUNK
        );

        -- Builds a frame; pct_bad is the chance of damage
        procedure mk(
            c       : cmd_t;
            pct_bad : natural) is
            variable k : natural;
        begin
            fb    := (others => (others => '0'));
            fn    := 0;
            ftail := 0;
            fpar  := -1;
            case c is
                when REQA =>
                    ftail := 7;
                    fb(0) := x"26";
                when WUPA =>
                    ftail := 7;
                    fb(0) := x"52";
                when ANTI =>
                    k     := rnd(0, 32);
                    fb(0) := x"93";
                    fb(1) := std_logic_vector(to_unsigned(2 + k / 8, 4) & to_unsigned(k mod 8, 4));
                    for i in 0 to 3 loop
                        fb(2 + i) := uid(8 * i + 7 downto 8 * i);
                    end loop;
                    fn    := 2 + k / 8;
                    ftail := k mod 8;
                    if chance(pct_bad) and k > 0 then
                        k := rnd(0, k - 1);
                        fb(2 + k / 8)(k mod 8) := not fb(2 + k / 8)(k mod 8);
                    elsif chance(pct_bad) then
                        -- Sometimes shorter than its length field says
                        fn := rnd(1, fn);
                    end if;
                when SEL =>
                    fb(0) := x"93";
                    fb(1) := x"70";
                    for i in 0 to 3 loop
                        fb(2 + i) := uid(8 * i + 7 downto 8 * i);
                    end loop;
                    if chance(pct_bad / 2) then
                        fb(rnd(2, 5)) := rbyte;
                    end if;
                    fb(6) := nfc_bcc(fb(2), fb(3), fb(4), fb(5));
                    fn    := 7;
                    put_crc(not chance(pct_bad));
                when RDBLK =>
                    fb(0) := x"30";
                    fb(1) := rbyte;
                    fn    := 2;
                    put_crc(not chance(pct_bad));
                when HLTA =>
                    fb(0) := x"50";
                    fn    := 2;
                    put_crc(not chance(pct_bad));
                when JUNK =>
                    fn    := rnd(0, 6);
                    if chance(25) then
                        fn := rnd(7, 25);
                    end if;
                    for i in 0 to fn loop
                        fb(i) := rbyte;
                    end loop;
                    ftail := rnd(0, 7);
                    if fn = 0 and ftail = 0 then
                        ftail := 1;
                    end if;
                    if fn >= 2 and chance(50) then
                        put_crc(true);
                    end if;
            end case;
            if fn > 0 and chance(pct_bad / 2) then
                fpar := rnd(0, fn - 1);
            end if;
        end procedure;

        -- Works out what the tag must do with the current frame
        procedure predict is
            variable crcok : boolean;
            variable hit   : boolean;
            variable claim : natural;
            variable k     : natural;
            variable tail  : std_logic_vector(7 downto 0) := (others => '0');
            variable c     : std_logic_vector(15 downto 0);
            variable rb    : nfc_byte_array(0 to 31);

            -- Adds the reply from byte first to last; bit split starts the first byte
            procedure answer(
                first   : natural;
                last    : natural;
                split   : natural;
                next_st : natural) is
            begin
                ex.reply    := true;
                ex.state    := next_st;
                ex.flags(SrBitTXDONEF) := '1';
                for i in first to last loop
                    for j in 0 to 7 loop
                        if i > first or j >= split then
                            ex.bits(ex.n) := rb(i)(j);
                            ex.n          := ex.n + 1;
                        end if;
                    end loop;
                    if i > first or split = 0 then
                        ex.bits(ex.n) := nfc_parity(rb(i));
                        ex.n          := ex.n + 1;
                    end if;
                end loop;
            end procedure;

            -- Appends the CRC to a reply
            procedure add_crc(n : natural) is
            begin
                c         := nfc_crc_a(rb, n);
                rb(n)     := c(7 downto 0);
                rb(n + 1) := c(15 downto 8);
            end procedure;
        begin
            ex := (
                reply => false,
                bits  => (others => '0'),
                n     => 0,
                state => st,
                flags => "00010",
                rxst  => (others => '0'),
                pay   => false
            );
            for j in 0 to ftail - 1 loop
                tail(j) := fb(fn)(j);
            end loop;

            if fn = 0 then
                ex.rxst := "10" & x"00" & tail;
                if tail = x"52" or (tail = x"26" and st /= StHALT) then
                    if st /= StACTIVE then
                        rb(0) := atqa(7 downto 0);
                        rb(1) := atqa(15 downto 8);
                        answer(0, 1, 0, StREADY);
                    end if;
                end if;
                return;
            end if;

            -- CRC and parity of the received frame
            crcok := false;
            if fn >= 2 then
                crcok := nfc_crc_a(fb, fn - 2) = fb(fn - 1) & fb(fn - 2);
            end if;
            ex.rxst := bool2sl(fpar < 0) & bool2sl(crcok) & std_logic_vector(to_unsigned(fn, 8)) & fb(0);
            if fpar >= 0 then
                ex.flags(SrBitPARERRF) := '1';
                return;
            end if;

            -- Select
            if st = StREADY and fb(0) = x"93" and fn >= 2 and fb(1) = x"70" then
                if not crcok then
                    ex.flags(SrBitCRCERRF) := '1';
                elsif fn = 9 and fb(5) & fb(4) & fb(3) & fb(2) = uid and fb(6) = nfc_bcc(fb(2), fb(3), fb(4), fb(5)) then
                    rb(0) := sak;
                    add_crc(1);
                    answer(0, 2, 0, StACTIVE);
                end if;
            elsif st = StREADY and fb(0) = x"93" and fn >= 2 then
                -- Anticollision
                claim := to_integer(unsigned(fb(1)(7 downto 4)));
                k     := to_integer(unsigned(fb(1)(3 downto 0)));
                hit   := claim = fn and claim >= 2 and claim <= 6 and k <= 7;
                for i in 0 to 3 loop
                    rb(i) := uid(8 * i + 7 downto 8 * i);
                    if hit and i < claim - 2 and fb(2 + i) /= rb(i) then
                        hit := false;
                    end if;
                end loop;
                rb(4) := nfc_bcc(rb(0), rb(1), rb(2), rb(3));
                if hit then
                    for j in 0 to k - 1 loop
                        if tail(j) /= rb(claim - 2)(j) then
                            hit := false;
                        end if;
                    end loop;
                end if;
                if hit then
                    answer(claim - 2, 4, k, StREADY);
                end if;
            elsif st = StACTIVE and (fb(0) = x"30" or fb(0) = x"50") then
                if not crcok then
                    -- Read and halt
                    ex.flags(SrBitCRCERRF) := '1';
                elsif fb(0) = x"30" then
                    for i in 0 to 15 loop
                        rb(i) := mem((to_integer(unsigned(fb(1)(3 downto 0))) * 4 + i) mod 64);
                    end loop;
                    add_crc(16);
                    answer(0, 17, 0, StACTIVE);
                    ex.pay := true;
                elsif fb(1) = x"00" then
                    ex.state := StHALT;
                end if;
            end if;
        end procedure;

        -- Compares the captured reply with the expected one
        impure function reply_is(e : expect_t) return boolean is
        begin
            if cap_ticks /= (e.n + 2) * etu or cap_mods(0 to 1) /= "10"
               or cap_mods(2 * e.n + 2 to 2 * e.n + 3) /= "00" then
                return false;
            end if;
            for i in 0 to e.n - 1 loop
                if cap_mods(2 * i + 2) /= e.bits(i) or cap_mods(2 * i + 3) /= not e.bits(i) then
                    return false;
                end if;
            end loop;
            return true;
        end function;

        -- Clears every event flag
        procedure clear_flags is
        begin
            wr(SlotNFCxSR, x"0000003E");
            flags := (others => '0');
        end procedure;

        -- Compares the registers with the model, with nothing in flight
        procedure check_regs(msg : string) is
            variable irqs : std_logic_vector(4 downto 1);
        begin
            settle;
            rd(SlotNFCxSR);
            check(rdw(SrBitBUSY) = '0', msg & ": BUSY stuck");
            check(rdw(5 downto 1) = flags,
                  msg & ": flags " & bin(rdw(5 downto 1)) & ", expected " & bin(flags));
            check(to_integer(unsigned(rdw(11 downto 8))) = st,
                  msg & ": STATE " & hex(rdw(11 downto 8)) & ", expected " & integer'image(st));
            check(rdw(SrBitHALTED) = bool2sl(st = StHALT), msg & ": HALTED");
            irqs := (flags(5) or flags(4)) & flags(3 downto 1);
            check(irq = irqs, msg & ": interrupt lines " & bin(irq));
            rd(SlotNFCxDBG);
            check(rdw = dbg(txc, rxc),
                  msg & ": DBG " & hex(rdw) & ", expected " & hex(dbg(txc, rxc)));
        end procedure;

        -- Checks the received frame as software reads it
        procedure check_rx is
            variable k : natural;
        begin
            rd(SlotNFCxRXST);
            check(rdw(17 downto 0) = ex.rxst, "RXST " & hex(rdw) & ", expected " & hex(ex.rxst));
            k := rnd(0, 63);
            wr(SlotNFCxIDX, nfc_mk_idx(k, '1', '1'));

            -- The write is ignored, but the index moves
            wr(SlotNFCxDATA, x"000000FF");
            for i in 1 to 4 loop
                rd(SlotNFCxDATA);
                k := (k + 1) mod 64;
                if k < fn and k <= 8 then
                    check(rdw = x"000000" & fb(k), "receive window byte " & integer'image(k));
                else
                    check(rdw = x"00000000", "receive window past the frame reads " & hex(rdw));
                end if;
            end loop;
        end procedure;

        -- Random payload accesses through the index, which wraps at the end
        procedure window_op(writes : boolean) is
            variable k : natural := rnd(0, 63);
        begin
            if chance(30) then
                k := rnd(60, 63);
            end if;
            wr(SlotNFCxIDX, nfc_mk_idx(k, '1', '0'));
            for i in 1 to rnd(1, 6) loop
                if writes and chance(60) then
                    mem(k) := rbyte;
                    wr(SlotNFCxDATA, x"000000" & mem(k));
                else
                    rd(SlotNFCxDATA);
                    check(rdw = x"000000" & mem(k), "payload window byte " & integer'image(k));
                end if;
                k := (k + 1) mod 64;
            end loop;
            rd(SlotNFCxIDX);
            check(rdw = nfc_mk_idx(k, '1', '0'), "IDX after auto-increment");
        end procedure;

        -- One undisturbed exchange; traffic is none, a held status read, or random accesses
        procedure xact(
            traffic : natural;
            msg     : string) is
            variable n0 : natural;
            variable g0 : natural;
            variable b0 : natural;
        begin
            predict;
            n0 := cap_n;
            g0 := busy_gaps;
            b0 := cap_bad;
            launch(chance(50));
            if traffic = 1 and ex.reply then
                pbus <= (
                    en_mem      => '0',
                    wen         => "1111",
                    addr_periph => std_logic_vector(to_unsigned(SlotNFCxSR, 6)),
                    write_data  => (others => '0')
                );
                wait for 10 * (h_clk + h_mem + h_rf);
                poll_on <= '1';
            elsif traffic = 2 then
                wait for 10 * (h_clk + h_mem + h_rf);
                for i in 1 to rnd(1, 8) loop
                    exit when snd_busy = '0';
                    case rnd(0, 3) is
                        when 0 =>
                            window_op(not ex.pay);

                        -- An identity written now belongs to the next frame
                        when 1 =>
                            uid_nx := rbyte & rbyte & rbyte & rbyte;
                            wr(SlotNFCxUID, uid_nx);
                        when 2 =>
                            wr(SlotNFCxSR, x"00000000");
                        when others =>
                            rd(SlotNFCxSR);
                            check(to_integer(unsigned(rdw(11 downto 8))) = st,
                                  msg & ": STATE moved before the frame ended");
                    end case;
                    ticks(rnd(0, 60));
                end loop;
            end if;

            -- Wait for the reply, or make sure that there is none
            if ex.reply then
                if cap_n = n0 then
                    if rf_tx_en /= '1' then
                        wait until rf_tx_en = '1' for (sym_n * etu + fdt + 100) * 2 * h_rf;
                    end if;
                    if rf_tx_en = '1' then
                        wait until rf_tx_en = '0' for 200 * etu * 2 * h_rf;
                    end if;
                    poll_on <= '0';
                    ticks(1);
                    wait until falling_edge(rf_clk);
                    wait for 0 ns;
                    wait for 0 ns;
                end if;
                check(cap_n = n0 + 1, msg & ": no complete reply");
                if cap_n = n0 + 1 then
                    check(
                        reply_is(ex),
                        msg & ": wrong reply, " & integer'image(cap_ticks) & " ticks, expected "
                            & integer'image((ex.n + 2) * etu));
                end if;
                txc := (txc + 1) mod 65536;
            else
                if snd_busy = '1' then
                    wait until snd_busy = '0';
                end if;
                ticks(fdt + etu + 50);
                check(cap_n = n0 and rf_tx_en = '0', msg & ": reply where none is due");
            end if;
            poll_on <= '0';
            pbus    <= PERIPH_BUS_IDLE;
            check(busy_gaps = g0, msg & ": BUSY read 0 between the frame and its reply");
            check(cap_bad = b0, msg & ": bad subcarrier");
            rxc   := (rxc + 1) mod 65536;
            st    := ex.state;
            flags := flags or ex.flags;
            uid   := uid_nx;
            ticks(2 * etu);
        end procedure;

        -- Changes the tag identity
        procedure set_uid(v : std_logic_vector(31 downto 0)) is
        begin
            uid    := v;
            uid_nx := v;
            wr(SlotNFCxUID, v);
        end procedure;

        -- Takes the model state from the registers, with nothing in flight
        procedure resync_model(msg : string) is
        begin
            rd(SlotNFCxSR);
            check(rdw(SrBitBUSY) = '0', msg & ": BUSY stuck");
            st := to_integer(unsigned(rdw(11 downto 8)));
            check(st >= StIDLE and st <= StHALT, msg & ": STATE " & integer'image(st) & " with the field on");
            check(rdw(SrBitFIELDLIVE) = '1', msg & ": FIELDLIVE");
            rd(SlotNFCxDBG);
            rxc := to_integer(unsigned(rdw(15 downto 0)));
            txc := to_integer(unsigned(rdw(31 downto 16)));
            clear_flags;
        end procedure;

        -- Waits for the end of whatever a disturbance left behind
        procedure resync(msg : string) is
            variable quiet : natural := 0;
            variable n     : natural := 0;
        begin
            if snd_busy = '1' then
                wait until snd_busy = '0';
            end if;
            while quiet < fdt + 3 * etu + 60 and n < 800 * etu + 4 * fdt loop
                ticks(1);
                n     := n + 1;
                quiet := quiet + 1;
                if rf_tx_en = '1' then
                    quiet := 0;
                end if;
            end loop;
            check(rf_tx_en = '0', msg & ": transmission never ends");
            settle;
            resync_model(msg);
        end procedure;

        -- Sends a frame, as a disable can leave old values in the debug and receive registers
        procedure republish is
        begin
            mk(WUPA, 0);
            launch(true);
            resync("frame after a disable");
        end procedure;

        -- A normal wake-up from any state
        procedure recover(msg : string) is
        begin
            if st = StACTIVE then
                mk(HLTA, 0);
                xact(0, msg & ", HLTA");
            end if;
            mk(WUPA, 0);
            xact(1, msg & ", WUPA");
            check_regs(msg);
        end procedure;

        -- Brings the tag to a given state
        procedure goto_state(s : natural) is
        begin
            if s = StHALT and st = StHALT then
                return;
            end if;
            if st = StACTIVE and s /= StACTIVE then
                mk(HLTA, 0);
                xact(0, "to HALT");
                if s = StHALT then
                    return;
                end if;
            end if;
            if st /= StACTIVE and st /= StREADY then
                mk(WUPA, 0);
                xact(0, "to READY");
            end if;
            if s = StREADY then
                return;
            end if;
            if st = StREADY then
                mk(SEL, 0);
                xact(0, "to ACTIVE");
            end if;
            if s = StHALT then
                mk(HLTA, 0);
                xact(0, "to HALT");
            end if;
        end procedure;

        -- Approximate ticks from the launch to the end of the frame
        impure function eoc_ticks return natural is
        begin
            return sym_n * etu;
        end function;

        -- === Disturbances ===
        -- Breaks an exchange at a random point and checks the recovery
        procedure disturb is
            variable kind   : natural;
            variable d      : natural;
            variable len    : natural;
            variable n0     : natural;
            variable k      : natural;
            variable halted : boolean;
        begin
            kind := rnd(0, 5);
            mk(cmd_t'val(rnd(0, 6)), 10);
            if kind = 2 then
                goto_state(StHALT);
                mk(cmd_t'val(rnd(0, 6)), 10);
            elsif kind = 3 then
                goto_state(StACTIVE);
                mk(RDBLK, 0);
            end if;
            halted := fn >= 2 and fb(0) = x"50";
            predict;
            n0 := cap_n;
            launch(chance(50));
            if chance(60) then
                d := eoc_ticks - minimum(eoc_ticks, etu) + rnd(0, etu + 20);
            elsif ex.reply then
                d := rnd(0, eoc_ticks + fdt + (ex.n + 3) * etu + 40);
            else
                d := rnd(0, eoc_ticks);
            end if;
            ticks(d);
            wait for rnd(0, 99) * (2 * h_rf / 100);
            len := rnd(1, 12);
            if chance(50) then
                len := rnd(20, 300);
            end if;
            case kind is
                -- Field lost, sometimes only for a moment
                when 0 =>
                    field <= '0';
                    if chance(70) then
                        snd_stop <= '1';
                    end if;
                    ticks(len);
                    if len >= 20 then
                        wait for 10 * (h_clk + h_rf);
                    end if;
                    field <= '1';
                    if len >= 20 and snd_stop = '1' then
                        wait for 10 * (h_clk + h_rf);
                        snd_stop <= '0';
                        settle;
                        resync_model("field loss");
                        mk(WUPA, 0);
                        xact(1, "first frame after a field loss");
                        check_regs("first frame after a field loss");
                    end if;

                -- Disabled, then enabled again
                when 1 =>
                    cr('0', '1', '0');
                    ticks(len);
                    if len >= 20 then
                        settle;
                        check(rf_tx_en = '0', "transmitting while disabled");
                    end if;
                    cr('1', '1', '0');

                -- Halt clear against a frame
                when 2 =>
                    cr('1', '1', '1');

                -- A payload byte written during a read
                when 3 =>
                    mem2 := mem;
                    ex2  := ex;
                    k    := (to_integer(unsigned(fb(1)(3 downto 0))) * 4 + rnd(0, 15)) mod 64;
                    wr(SlotNFCxIDX, nfc_mk_idx(k, '0', '0'));
                    mem(k) := rbyte;
                    wr(SlotNFCxDATA, x"000000" & mem(k));
                    predict;

                -- The reader talks over the reply
                when 4 =>
                    if snd_busy = '1' then
                        wait until snd_busy = '0';
                    end if;
                    mk(cmd_t'val(rnd(0, 6)), 10);
                    launch(chance(50));

                -- Disarmed for a moment
                when others =>
                    cr('1', '0', '0');
                    ticks(len);
                    cr('1', '1', '0');
            end case;
            resync("disturbance " & integer'image(kind));
            if kind = 1 then
                republish;
            end if;
            snd_stop <= '0';
            if kind = 2 then
                check(st /= StHALT or halted, "HALTCLR lost");
            elsif kind = 3 and cap_n = n0 + 1 then
                check(reply_is(ex) or reply_is(ex2), "READ reply is neither the old block nor the new one");
            end if;
            recover("after disturbance " & integer'image(kind));
        end procedure;

        -- Halt clear at every tick around the end of an unanswered frame
        procedure sweep_haltclr is
        begin
            for d in 0 to etu + 12 loop
                stp := 1000 + d;
                goto_state(StHALT);
                mk(REQA, 0);
                launch(true);
                ticks(eoc_ticks - etu + d);
                cr('1', '1', '1');
                resync("HALTCLR sweep");
                check(st /= StHALT, "HALTCLR lost at offset " & integer'image(d));
            end loop;
        end procedure;

        -- Field lost in a read reply and back at once; the next frame gets its own reply
        procedure sweep_field is
        begin
            for d in 0 to 7 loop
                stp := 3000 + d;
                goto_state(StACTIVE);
                mk(RDBLK, 0);
                predict;
                launch(true);
                wait until rf_tx_en = '1' for 1 ms;
                ticks(rnd(0, (ex.n + 2) * etu - 1));
                field <= '0';
                wait for 10 * (h_clk + h_rf);
                field <= '1';
                settle;
                resync_model("field sweep");
                check(st = StIDLE, "STATE after a field loss");
                mk(WUPA, 0);
                xact(1, "first frame after a field loss");
                check_regs("first frame after a field loss");
            end loop;
        end procedure;

        -- Disable at every tick around the end of a frame and of its reply
        procedure sweep_disable is
            variable old_rxst : std_logic_vector(17 downto 0);
        begin
            for d in 0 to 2 * etu + 24 loop
                stp := 2000 + d;
                goto_state(StREADY);
                old_rxst := ex.rxst;
                mk(WUPA, 0);
                predict;
                launch(true);
                if d <= etu + 12 then
                    ticks(eoc_ticks - etu + d);
                else
                    wait until rf_tx_en = '1' for 1 ms;
                    ticks((ex.n + 2) * etu + d - etu - 18);
                end if;
                cr('0', '1', '0');
                settle;
                rd(SlotNFCxRXST);
                check(rdw = x"00000000" or rdw(17 downto 0) = ex.rxst or rdw(17 downto 0) = old_rxst,
                      "RXST after disable is torn: " & hex(rdw));
                rd(SlotNFCxDBG);
                check(
                    rdw = x"00000000" or rdw = dbg(txc, rxc) or rdw = dbg(txc, rxc + 1) or rdw = dbg(txc + 1, rxc + 1),
                    "DBG after disable is torn: " & hex(rdw));
                cr('1', '1', '0');
                settle;
                resync("disable sweep");
                check(st = StIDLE, "STATE after re-enable");
                republish;
            end loop;
        end procedure;

        -- Clears one flag while others arrive; only that flag may change
        procedure w1c_race is
            variable k : natural := rnd(1, 5);
            variable m : std_logic_vector(31 downto 0) := (others => '0');
        begin
            mk(cmd_t'val(rnd(0, 6)), 30);
            predict;
            m(k) := '1';
            launch(chance(50));
            ticks(eoc_ticks - etu + rnd(0, etu + 30));
            wr(SlotNFCxSR, m);
            if snd_busy = '1' then
                wait until snd_busy = '0';
            end if;
            if ex.reply then
                wait until rf_tx_en = '1' for (fdt + 60) * 2 * h_rf;
                if rf_tx_en = '1' then
                    wait until rf_tx_en = '0';
                end if;
            end if;
            ticks(fdt + 2 * etu);
            settle;
            rd(SlotNFCxSR);
            flags    := flags or ex.flags;
            flags(k) := rdw(k);
            check(
                rdw(5 downto 1) = flags,
                "W1C of bit " & integer'image(k) & " left flags " & bin(rdw(5 downto 1)) & ", expected " & bin(flags));
            rxc := rxc + 1;
            if ex.reply then
                txc := txc + 1;
            end if;
            st := ex.state;
        end procedure;

        variable e0  : natural;
        variable fr0 : natural;
    begin
        -- === Tests ===
        -- Seed the random generator
        s1 := SEED;
        s2 := 1 + (SEED * 7919) mod 2147480000;
        for i in 1 to 10 loop
            e0 := rnd(0, 1);
        end loop;

        -- One episode: random clocks, timing and tag identity
        for e in 1 to EPISODES loop
            ep     := e;
            stp    := 0;
            resetn <= '0';
            field  <= '0';
            h_rf   <= rnd(2000, 5000) * 10 ps;
            h_clk  <= rnd(500, 4000) * 10 ps;
            wait for 1 ps;
            h_mem  <= h_clk;
            if chance(70) then
                h_mem <= rnd(500, 6000) * 10 ps;
            end if;
            etu   <= 2 * rnd(6, 12);
            wait for 0 ns;
            pause <= rnd(2, etu / 2 - 3);
            subc  <= rnd(1, 3);
            wait for 1 us;
            resetn <= '1';
            settle;
            atqa := rbyte & rbyte;
            sak  := rbyte;
            fdt  := rnd(0, 40);
            st   := StIDLE;
            rxc  := 0;
            txc  := 0;
            set_uid(rbyte & rbyte & rbyte & rbyte);
            wr(SlotNFCxCFG, nfc_mk_cfg(atqa, sak));
            wr(SlotNFCxTIM, nfc_mk_tim(fdt, etu, subc));
            wr(SlotNFCxIDX, nfc_mk_idx(0, '1', '0'));
            for i in 0 to 63 loop
                mem(i) := rbyte;
                wr(SlotNFCxDATA, x"000000" & mem(i));
            end loop;
            cr('1', '1', '0');
            field <= '1';
            settle;
            flags := "00001";
            check_regs("field on");
            clear_flags;

            -- Random steps within the episode
            for s in 1 to STEPS loop
                stp := s;
                case rnd(0, 9) is
                    -- Random frame
                    when 0 to 4 =>
                        mk(cmd_t'val(rnd(0, 6)), 25);
                        xact(rnd(0, 2), "random frame");
                        check_regs("random frame");
                        check_rx;
                        if chance(70) then
                            clear_flags;
                        end if;

                    -- Frames back to back, with the registers checked at the end
                    when 5 =>
                        settle;
                        e0  := evt_rx_n;
                        fr0 := frames;
                        for i in 1 to rnd(2, 5) loop
                            mk(cmd_t'val(rnd(0, 6)), 10);
                            xact(0, "back-to-back frame");
                        end loop;
                        check_regs("back-to-back frames");
                        check(evt_rx_n - e0 = frames - fr0, "evt_rxframe did not flip once per frame");

                    -- Walk to a random state
                    when 6 =>
                        goto_state(rnd(StREADY, StHALT));
                        check_regs("state walk");

                    -- Clear race and payload access
                    when 7 =>
                        w1c_race;
                        check_regs("W1C race");
                        window_op(true);

                    -- Disturbance
                    when others =>
                        disturb;
                end case;
                check(dark_tx = 0, "transmitting without a field for " & integer'image(dark_tx) & " ticks");
                exit when errs > 0;
            end loop;
            exit when errs > 0;

            -- One delay sweep, chosen by the episode
            case e mod 4 is
                when 1      => sweep_haltclr;
                when 2      => sweep_disable;
                when 3      => sweep_field;
                when others => null;
            end case;
            check(dark_tx = 0, "transmitting without a field for " & integer'image(dark_tx) & " ticks");
            exit when errs > 0;
        end loop;

        -- Final verdict
        if errs = 0 then
            report "NFC_RAND_TB PASS SEED=" & integer'image(SEED) & ", " & integer'image(frames) & " frames"
                severity note;
        else
            report "NFC_RAND_TB FAILED SEED=" & integer'image(SEED) severity error;
        end if;
        stop;
        wait;
    end process;

end architecture sim;
