-- VestaRV: TRNG testbench
-- Checks the TRNG peripheral with its entropy source model, against a separate reference model
-- The reference uses only what the bench commanded, and does not model the health alarm

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;
use work.trng_bfm_pkg.all;

entity TRNG_tb is
    -- Number of ring oscillators, 4 or 8
    generic ( NRO_G : natural := 8 );
end entity TRNG_tb;

architecture sim of TRNG_tb is

    -- === Constants ===
    -- Clock period
    constant PERIOD : time := 20 ns;

    -- === Component declarations ===
    -- Component declaration, bound by default to the TRNG entity
    component TRNG is
        generic ( NRO : natural := 8 );
        port (
            clk         : in  std_logic;
            resetn      : in  std_logic;
            irq_trng    : out std_logic;
            ClkMem      : in  std_logic;
            EnMemPeriph : in  std_logic;
            WEn         : in  std_logic_vector(3 downto 0);
            MABPart     : in  std_logic_vector(7 downto 2);
            wdata       : in  std_logic_vector(31 downto 0);
            rdata_out   : out std_logic_vector(31 downto 0);
            ro_enable   : out std_logic;
            ro_sel      : out std_logic_vector(3 downto 0);
            ro_sclk     : out std_logic;
            ro_raw      : in  std_logic;
            evt_drdy    : out std_logic
        );
    end component;

    -- Entropy source, connected beside the peripheral
    component TrngRoEnsemble is
        generic ( NRO : natural := 8 );
        port (
            enable : in  std_logic;
            sel    : in  std_logic_vector(3 downto 0);
            sclk   : in  std_logic;
            ro_raw : out std_logic
        );
    end component;

    -- Binding of the entropy source to its simulation model
    for u_ro : TrngRoEnsemble use entity work.TrngRoEnsemble(sim);

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk    : std_logic := '0';
    signal ClkMem : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Interrupt
    signal irq_trng : std_logic;

    -- Event tap
    signal evt_drdy : std_logic;

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Wires between the entropy source and the peripheral
    signal ro_enable_w : std_logic;
    signal ro_sel_w    : std_logic_vector(3 downto 0);
    signal ro_sclk_w   : std_logic;
    signal ro_raw_natural : std_logic;
    signal ro_raw_to_dut  : std_logic;

    -- Override that makes the source stick at one value
    signal g5_force_en  : std_logic := '0';
    signal g5_force_val : std_logic := '0';

    -- Stops the clock and the watchdog at the end
    signal tb_done : boolean := false;

    -- Pass and fail counts
    shared variable sb : scoreboard;

    -- Settings that the reference model follows
    signal ref_en    : std_logic := '0';
    signal ref_sel   : std_logic_vector(3 downto 0) := (others => '0');
    signal ref_decim : std_logic_vector(3 downto 0) := (others => '0');

    -- Copy of the source generator and its synchronizer
    signal ref_lfsr : std_logic_vector(31 downto 0) := (others => '0');
    signal ref_s1   : std_logic := '0';
    signal ref_s2   : std_logic := '0';
    signal ref_sync : std_logic := '0';

    -- Copy of the sample divider
    signal ref_decim_reload : std_logic_vector(15 downto 0) := (others => '0');
    signal ref_samp_cnt     : std_logic_vector(15 downto 0) := (others => '0');
    signal ref_sample_tick  : std_logic := '0';

    -- Copy of the word assembler
    signal ref_asm_reg : std_logic_vector(31 downto 0) := (others => '0');
    signal ref_asm_cnt : natural range 0 to 32 := 0;
    signal ref_word       : std_logic_vector(31 downto 0) := (others => '0');
    signal ref_word_valid : std_logic := '0';

    -- Read handshake into the reference model
    signal ref_dr_read_req     : std_logic := '0';
    signal ref_consume_pending : std_logic := '0';
    signal ref_consume_tgl     : std_logic := '0';
    signal rc1                 : std_logic := '0';
    signal rc2                 : std_logic := '0';
    signal rcprev              : std_logic := '0';
    signal ref_consume_pulse   : std_logic := '0';

begin

    -- === Clocks ===
    -- Clocks, with the bus clock gated by the select
    clk    <= not clk after PERIOD / 2;
    ClkMem <= clk when pbus.en_mem = '0' else '0';

    -- Source output, or the stuck value
    ro_raw_to_dut <= g5_force_val when g5_force_en = '1' else ro_raw_natural;

    -- === Device under test and entropy source ===
    -- TRNG peripheral
    dut : component TRNG
        generic map ( NRO => NRO_G )
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_trng    => irq_trng,
            ClkMem      => ClkMem,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            ro_enable   => ro_enable_w,
            ro_sel      => ro_sel_w,
            ro_sclk     => ro_sclk_w,
            ro_raw      => ro_raw_to_dut,
            evt_drdy    => evt_drdy
        );

    -- Entropy source model
    u_ro : component TrngRoEnsemble
        generic map ( NRO => NRO_G )
        port map (
            enable => ro_enable_w,
            sel    => ro_sel_w,
            sclk   => ro_sclk_w,
            ro_raw => ro_raw_natural
        );

    -- === Watchdog ===
    -- Stops the bench with a failure if the test sequence hangs
    watchdog : process
    begin
        wait for 60 ms;
        if not tb_done then
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   TRNG_TB FAIL (WATCHDOG TIMEOUT -- stimulus never finished)" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
            stop;
        end if;
        wait;
    end process;

    -- === Reference model ===
    -- Follows the bench's own settings and reads, never a signal inside the peripheral
    -- Same generator as the entropy source model, with a new seed while disabled
    ref_lfsr_proc: process(ref_en, clk)
    begin
        if ref_en = '0' then
            ref_lfsr <= trng_seed_perturbed(ref_sel);
        elsif rising_edge(clk) then
            ref_lfsr <= trng_ref_lfsr_step(ref_lfsr);
        end if;
    end process ref_lfsr_proc;

    -- Synchronizer of the raw bit
    ref_cdc: process(resetn, clk)
    begin
        if resetn = '0' then
            ref_s1 <= '0';
            ref_s2 <= '0';
        elsif rising_edge(clk) then
            ref_s1 <= ref_lfsr(0);
            ref_s2 <= ref_s1;
        end if;
    end process ref_cdc;
    ref_sync <= ref_s2;

    -- Sample period for each decimation setting
    ref_decim_lut: process(ref_decim)
    begin
        case ref_decim is
            when "0000" => ref_decim_reload <= x"0000";
            when "0001" => ref_decim_reload <= x"0001";
            when "0010" => ref_decim_reload <= x"0003";
            when "0011" => ref_decim_reload <= x"0007";
            when "0100" => ref_decim_reload <= x"000F";
            when "0101" => ref_decim_reload <= x"001F";
            when "0110" => ref_decim_reload <= x"003F";
            when "0111" => ref_decim_reload <= x"007F";
            when "1000" => ref_decim_reload <= x"00FF";
            when "1001" => ref_decim_reload <= x"01FF";
            when "1010" => ref_decim_reload <= x"03FF";
            when "1011" => ref_decim_reload <= x"07FF";
            when "1100" => ref_decim_reload <= x"0FFF";
            when "1101" => ref_decim_reload <= x"1FFF";
            when "1110" => ref_decim_reload <= x"3FFF";
            when "1111" => ref_decim_reload <= x"7FFF";
            when others => ref_decim_reload <= x"0000";
        end case;
    end process ref_decim_lut;

    -- Sample divider
    ref_decimator: process(resetn, clk)
    begin
        if resetn = '0' then
            ref_samp_cnt    <= (others => '0');
            ref_sample_tick <= '0';
        elsif rising_edge(clk) then
            if ref_en = '1' then
                if ref_samp_cnt = x"0000" then
                    ref_samp_cnt    <= ref_decim_reload;
                    ref_sample_tick <= '1';
                else
                    ref_samp_cnt    <= std_logic_vector(unsigned(ref_samp_cnt) - 1);
                    ref_sample_tick <= '0';
                end if;
            else
                ref_samp_cnt    <= ref_decim_reload;
                ref_sample_tick <= '0';
            end if;
        end if;
    end process ref_decimator;

    -- Word assembler, which waits while a finished word has not been read
    ref_assembler: process(resetn, clk)
    begin
        if resetn = '0' then
            ref_asm_reg    <= (others => '0');
            ref_asm_cnt    <= 0;
            ref_word       <= (others => '0');
            ref_word_valid <= '0';
        elsif rising_edge(clk) then

            if ref_asm_cnt = 32 then
                if ref_word_valid = '0' then
                    ref_word       <= ref_asm_reg;
                    ref_word_valid <= '1';
                    ref_asm_cnt    <= 0;
                end if;
            elsif ref_sample_tick = '1' then
                if ref_asm_cnt = 31 then
                    if ref_word_valid = '0' then
                        ref_word       <= ref_asm_reg(30 downto 0) & ref_sync;
                        ref_word_valid <= '1';
                        ref_asm_cnt    <= 0;
                    else
                        ref_asm_reg <= ref_asm_reg(30 downto 0) & ref_sync;
                        ref_asm_cnt <= 32;
                    end if;
                else
                    ref_asm_reg <= ref_asm_reg(30 downto 0) & ref_sync;
                    ref_asm_cnt <= ref_asm_cnt + 1;
                end if;
            end if;

            if ref_consume_pulse = '1' then
                ref_word_valid <= '0';
            end if;

        end if;
    end process ref_assembler;

    -- A read of a ready word starts its removal
    ref_consume_mirror: process(resetn, clk)
    begin
        if resetn = '0' then
            ref_consume_pending <= '0';
            ref_consume_tgl     <= '0';
        elsif rising_edge(clk) then
            if ref_consume_pending = '1' and ref_word_valid = '0' then
                ref_consume_pending <= '0';
            end if;
            if ref_dr_read_req = '1' then
                if ref_word_valid = '1' and ref_consume_pending = '0' then
                    ref_consume_pending <= '1';
                    ref_consume_tgl     <= not ref_consume_tgl;
                end if;
            end if;
        end if;
    end process ref_consume_mirror;

    -- Synchronizer and edge detector for the read
    ref_consume_cdc: process(resetn, clk)
    begin
        if resetn = '0' then
            rc1 <= '0';
            rc2 <= '0';
            rcprev <= '0';
        elsif rising_edge(clk) then
            rc1 <= ref_consume_tgl;
            rc2 <= rc1;
            rcprev <= rc2;
        end if;
    end process ref_consume_cdc;
    ref_consume_pulse <= '1' when (rc2 /= rcprev) else '0';

    -- === Test sequence ===
    -- Runs every test group in order
    stim_proc : process
        variable rdw      : std_logic_vector(31 downto 0);
        variable exp_word : std_logic_vector(31 downto 0);
        variable ok       : boolean;
        variable quiet_ok : boolean;

        -- Writes the control register and the reference settings in the same cycle
        procedure set_cr(
            en     : std_logic;
            drdyie : std_logic;
            almie  : std_logic;
            rosel  : std_logic_vector(3 downto 0);
            decim  : std_logic_vector(3 downto 0)) is
        begin
            bus_write(clk, pbus, TRNG_SLOT_CR, trng_mk_cr(en, drdyie, almie, rosel, decim));
            ref_en    <= en;
            ref_sel   <= rosel;
            ref_decim <= decim;
        end procedure;

        -- Writes the cutoff of the health test
        procedure write_ht(rctc : std_logic_vector(7 downto 0)) is
        begin
            bus_write(clk, pbus, TRNG_SLOT_HT, (31 downto 8 => '0') & rctc);
        end procedure;

        -- Writes chosen byte lanes, where bus_write always drives all of them
        procedure bus_write_lanes(
            slot  : in natural;
            lanes : in std_logic_vector(3 downto 0);
            data  : in std_logic_vector(31 downto 0)) is
        begin
            wait until clk = '0';
            pbus.addr_periph <= std_logic_vector(to_unsigned(slot, 6));
            pbus.write_data  <= data;
            pbus.wen         <= lanes;
            pbus.en_mem      <= '0';
            wait until clk = '1';
            wait until clk = '0';
            pbus.en_mem <= '1';
            pbus.wen    <= (others => '1');
        end procedure;

        -- Clears the alarm and waits until the clear has crossed
        procedure w1c_almf is
        begin
            bus_write(clk, pbus, TRNG_SLOT_SR, x"00000002");
            wait for 6 * PERIOD;
        end procedure;

        -- Reads the data word and tells the reference model in the same cycle
        procedure read_dr(data : out std_logic_vector(31 downto 0)) is
        begin
            wait until clk = '0';
            pbus.addr_periph <= std_logic_vector(to_unsigned(TRNG_SLOT_DR, 6));
            pbus.en_mem      <= '0';
            ref_dr_read_req  <= '1';
            wait until clk = '1';
            wait until clk = '0';
            data := rdata_out;
            pbus.en_mem     <= '1';
            ref_dr_read_req <= '0';
        end procedure;

        -- Resets the chip, the only way to clear the run length of the health test
        procedure do_reset is
        begin
            resetn      <= '0';
            pbus        <= PERIPH_BUS_IDLE;
            g5_force_en <= '0';
            ref_en      <= '0';
            wait for 12 * PERIOD;
            wait for 1 ns;
            resetn <= '1';
            wait for 8 * PERIOD;
        end procedure;

    begin
        -- === Tests ===
        -- Reset
        resetn <= '0';
        pbus   <= PERIPH_BUS_IDLE;
        wait for 12 * PERIOD;
        wait for 1 ns;
        resetn <= '1';
        wait for 8 * PERIOD;

        report "=== TRNG_TB: NRO_G = " & integer'image(NRO_G) & " ===" severity note;

        -- GROUP G0: reset defaults
        report "=== GROUP G0: reset defaults ===" severity note;
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_CR, rdw);
        sb.check_slv("G0: CR resets to 0", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_slv("G0: SR resets to 0 (DRDY/ALMF/RUN all 0 at reset)", rdw, x"00000000");
        read_dr(rdw);
        sb.check_slv("G0: DR empty read #1 returns 0", rdw, x"00000000");
        read_dr(rdw);
        sb.check_slv("G0: DR empty read #2 returns 0 (repeatable, no side effect)", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_HT, rdw);
        sb.check_slv("G0: HT resets to 0 (RCTC=0, RUNLEN=0)", rdw, x"00000000");
        bus_read(clk, pbus, rdata_out, 4, rdw);
        sb.check_slv("G0: slot 4 (>=4) reads 0", rdw, x"00000000");
        sb.check_bit("G0: irq_trng = 0 out of reset", to_X01(irq_trng), '0');

        -- GROUP G-LANE: byte lanes and reserved bits, with the generator off
        report "=== GROUP G-LANE: byte lanes and reserved bits ===" severity note;

        -- A control write takes effect as a whole word, whichever lane it uses
        bus_write_lanes(TRNG_SLOT_CR, "1110", x"00000FF6");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_CR, rdw);
        sb.check_slv(
            "G-LANE: a lane-0 CR write moves TRNGDECIM at 11:8 too (WIDEWR)",
            rdw,
            x"00000FF6");
        bus_write(clk, pbus, TRNG_SLOT_CR, x"00000008");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_CR, rdw);
        sb.check_slv(
            "G-LANE: CR bit 3 is reserved, holds no flop and reads 0",
            rdw,
            x"00000000");

        -- The cutoff follows lane 0 only
        bus_write_lanes(TRNG_SLOT_HT, "1110", x"0000005A");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_HT, rdw);
        sb.check_slv("G-LANE: a lane-0 HT write moves TRNGRCTC", rdw, x"0000005A");
        bus_write_lanes(TRNG_SLOT_HT, "1101", x"00FF0000");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_HT, rdw);
        sb.check_slv(
            "G-LANE: HT ignores lane 1, which holds no stored bit " & "(TRNGRUNLEN is read-only)",
            rdw,
            x"0000005A");

        -- The other lanes of the control register write the whole word too
        bus_write_lanes(TRNG_SLOT_CR, "1101", x"00000226");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_CR, rdw);
        sb.check_slv(
            "G-LANE: a lane-1 CR write moves the whole word (WIDEWR; " & "the old decode dropped it)",
            rdw,
            x"00000226");
        bus_write_lanes(TRNG_SLOT_CR, "1011", x"00000000");
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_CR, rdw);
        sb.check_slv(
            "G-LANE: a lane-2 CR write also moves the whole word (WIDEWR)",
            rdw,
            x"00000000");

        -- GROUP G1: a word is ready after enough samples
        report "=== GROUP G1: harvest / DRDY ===" severity note;
        set_cr('1', '1', '0', "0000", "0000");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G1: DRDY sets after 32 decimated samples (bounded)", ok);
        sb.check_bit(
            "G1: reference model's word_valid also true (independent timing match)",
            to_X01(ref_word_valid),
            '1');
        sb.check_bit("G1: irq_trng asserts (DRDY & DRDYIE)", to_X01(irq_trng), '1');
        exp_word := ref_word;
        read_dr(rdw);
        sb.check_slv("G1: harvested word matches the independent LFSR replay", rdw, exp_word);

        -- GROUP G2: a read removes the word, and an early read returns zero
        report "=== GROUP G2: read-consume + blind window ===" severity note;
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit(
            "G2: DRDY=0 immediately after the consuming DR read (blind window closed)",
            to_X01(rdw(TRNG_SR_DRDY)),
            '0');
        read_dr(rdw);
        sb.check_slv("G2: DR read while DRDY=0 returns 0, no spurious consume", rdw, x"00000000");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G2: next word still assembles after the empty read (bounded)", ok);
        exp_word := ref_word;
        read_dr(rdw);
        sb.check_slv("G2: next word delivered intact (matches replay)", rdw, exp_word);
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit("G2: DRDY=0 again after the second consume", to_X01(rdw(TRNG_SR_DRDY)), '0');

        -- GROUP G3: decimation
        report "=== GROUP G3: decimation ===" severity note;
        set_cr('1', '1', '0', "0000", "0001");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G3: DECIM=1 word assembles (bounded)", ok);
        exp_word := ref_word;
        read_dr(rdw);
        sb.check_slv("G3: DECIM=1 word matches the decimated replay", rdw, exp_word);

        set_cr('1', '1', '0', "0000", "0010");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G3: DECIM=2 word assembles (bounded)", ok);
        exp_word := ref_word;
        read_dr(rdw);
        sb.check_slv("G3: DECIM=2 word matches the decimated replay", rdw, exp_word);

        -- GROUP G4: ring select, which takes effect at the next enable
        report "=== GROUP G4: ROSEL plumbing ===" severity note;
        set_cr('0', '1', '0', "0000", "0000");
        wait for 4 * PERIOD;
        set_cr('1', '1', '0', "0001", "0000");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G4: word assembles under the new ROSEL (bounded)", ok);
        exp_word := ref_word;
        read_dr(rdw);
        sb.check_slv(
            "G4: word matches the replay using the SAME new sel (forwarding proven)",
            rdw,
            exp_word);

        -- GROUP G5: health alarm on a stuck source
        report "=== GROUP G5: health alarm / RCT ===" severity note;

        -- Reset first, because only a reset clears the run length
        do_reset;
        write_ht(x"08");
        g5_force_en  <= '1';
        g5_force_val <= '0';
        wait for 2 ns;
        set_cr('1', '0', '1', "0000", "0000");

        trng_wait_flag(clk, pbus, rdata_out, TRNG_SR_ALMF, '1', ok);
        sb.check_true("G5: ALMF sets on a stuck run reaching RCTC=8 (bounded)", ok);
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit("G5: RUN drops once ALMF is set (auto-halt)", to_X01(rdw(TRNG_SR_RUN)), '0');
        sb.check_bit(
            "G5: DRDY never asserted (halted before a word could complete)",
            to_X01(rdw(TRNG_SR_DRDY)),
            '0');
        sb.check_bit("G5: irq_trng asserts (ALMF & ALMIE)", to_X01(irq_trng), '1');
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_HT, rdw);

        -- A sample already on its way can still count, so the length may pass the cutoff by one
        sb.check_true("G5: RUNLEN reached at least the RCTC=8 cutoff before freezing",
                      unsigned(rdw(TRNG_HT_RUNLEN_LO + 5 downto TRNG_HT_RUNLEN_LO)) >= 8);

        -- Release the source and restore the cutoff first, or the alarm would return at once
        g5_force_en <= '0';
        write_ht(x"00");
        w1c_almf;
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit("G5: ALMF clears via W1C", to_X01(rdw(TRNG_SR_ALMF)), '0');
        sb.check_bit("G5: RUN resumes once ALMF clears (EN still 1)", to_X01(rdw(TRNG_SR_RUN)), '1');
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G5: harvesting resumes on the next healthy run (bounded)", ok);

        -- Drain the word unchecked, since the reference does not follow an alarm
        read_dr(rdw);

        -- The default cutoff is higher, so a short stuck run does not trip it
        do_reset;
        write_ht(x"00");
        g5_force_en  <= '1';
        g5_force_val <= '1';
        wait for 2 ns;
        set_cr('1', '0', '1', "0000", "0000");
        wait for 10 * PERIOD;
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit(
            "G5: RCTC=0(=>32) has NOT tripped after only 10 stuck samples",
            to_X01(rdw(TRNG_SR_ALMF)),
            '0');
        trng_wait_flag(clk, pbus, rdata_out, TRNG_SR_ALMF, '1', ok);
        sb.check_true("G5: RCTC=0(=>32) DOES trip once the run reaches 32 (bounded)", ok);

        g5_force_en <= '0';
        w1c_almf;

        -- GROUP G6: the shared interrupt and its two enables
        report "=== GROUP G6: IRQ demux / W1C ===" severity note;
        do_reset;
        write_ht(x"00");
        set_cr('1', '1', '1', "0000", "0000");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G6: a legitimate word arrives from the real source (bounded)", ok);

        -- Leave the word unread and add an alarm, which must not disturb it
        write_ht(x"08");
        g5_force_en  <= '1';
        g5_force_val <= '0';
        trng_wait_flag(clk, pbus, rdata_out, TRNG_SR_ALMF, '1', ok);
        sb.check_true("G6: ALMF also sets on top of the pending word (bounded)", ok);
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit("G6: DRDY still pending (untouched by the alarm)", to_X01(rdw(TRNG_SR_DRDY)), '1');
        sb.check_bit("G6: ALMF pending too", to_X01(rdw(TRNG_SR_ALMF)), '1');
        sb.check_bit("G6: irq_trng high (both sources, both IE)", to_X01(irq_trng), '1');

        -- Release the source and restore the cutoff first, or the alarm would return at once
        g5_force_en <= '0';
        write_ht(x"00");
        w1c_almf;
        sb.check_bit(
            "G6: irq_trng still high after W1C ALMF (DRDY source remains)",
            to_X01(irq_trng),
            '1');
        read_dr(rdw);
        sb.check_bit(
            "G6: irq_trng drops once the DRDY source is consumed too",
            to_X01(irq_trng),
            '0');

        -- Mask both interrupts, then enable one again
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G6: a fresh word arrives for the masking check (bounded)", ok);
        set_cr('1', '0', '0', "0000", "0000");
        wait for 2 * PERIOD;
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit("G6: DRDY still pending under the mask", to_X01(rdw(TRNG_SR_DRDY)), '1');
        sb.check_bit("G6: irq_trng masked by DRDYIE=0/ALMIE=0", to_X01(irq_trng), '0');
        set_cr('1', '1', '0', "0000", "0000");
        wait for 2 * PERIOD;
        sb.check_bit("G6: irq_trng resumes once unmasked", to_X01(irq_trng), '1');
        read_dr(rdw);

        -- GROUP G7: the ring count is one of the two supported values
        report "=== GROUP G7: NRO shape (elaborated at NRO_G) ===" severity note;
        sb.check_true("G7: NRO_G is a proven shape (4 or 8)", (NRO_G = 4) or (NRO_G = 8));

        -- GROUP G-EV: event tap, which follows the ready flag and ignores the interrupt enable
        report "=== GROUP G-EV: EVFAB producer tap (evt_drdy) ===" severity note;
        do_reset;
        write_ht(x"00");
        sb.check_bit("G-EV a0: evt_drdy = 0 out of reset (no word ready)", to_X01(evt_drdy), '0');

        -- G-EV-a: the tap rises with a ready word and falls when it is read
        set_cr('1', '1', '0', "0000", "0000");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G-EV a1: word assembles (bounded)", ok);
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit("G-EV a2: SR.DRDY reads 1", to_X01(rdw(TRNG_SR_DRDY)), '1');
        sb.check_bit(
            "G-EV a3: evt_drdy = 1 at the same observation point SR.DRDY reads 1",
            to_X01(evt_drdy),
            '1');
        read_dr(rdw);
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit(
            "G-EV a4: SR.DRDY = 0 immediately after the consuming DR read (blind window)",
            to_X01(rdw(TRNG_SR_DRDY)),
            '0');
        sb.check_bit(
            "G-EV a5: evt_drdy = 0 at the same post-consume observation point",
            to_X01(evt_drdy),
            '0');

        -- G-EV-b: the tap still rises with the interrupt masked
        set_cr('1', '0', '0', "0000", "0000");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G-EV b1: word assembles under DRDYIE=0 (bounded)", ok);
        bus_read(clk, pbus, rdata_out, TRNG_SLOT_SR, rdw);
        sb.check_bit("G-EV b2: SR.DRDY reads 1 even though DRDYIE=0", to_X01(rdw(TRNG_SR_DRDY)), '1');
        sb.check_bit(
            "G-EV b3: evt_drdy = 1 under DRDYIE=0 (pre-IE tap, undisturbed by the mask)",
            to_X01(evt_drdy),
            '1');
        sb.check_bit(
            "G-EV b4: irq_trng stays 0 (DRDYIE=0 masks the IRQ, never evt_drdy)",
            to_X01(irq_trng),
            '0');

        -- G-EV-c: the tap stays low with the generator off
        read_dr(rdw);
        set_cr('0', '0', '0', "0000", "0000");
        quiet_ok := true;
        for i in 1 to 40 loop
            wait until rising_edge(clk);
            if to_X01(evt_drdy) /= '0' then
                quiet_ok := false;
            end if;
        end loop;
        sb.check_true(
            "G-EV c1: evt_drdy stays 0 over a bounded 40-clk quiet window " & "(halted, consumed)",
            quiet_ok);

        -- Negative control: this check must fail, to prove that the scoreboard can
        report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;

        -- Uses a ring select whose word has bit 31 clear, or the failure report would overflow
        do_reset;
        write_ht(x"00");
        set_cr('0', '0', '0', "0001", "0000");
        wait for 4 * PERIOD;
        set_cr('1', '1', '0', "0001", "0000");
        trng_wait_drdy(clk, pbus, rdata_out, ok);
        sb.check_true("G-NEG setup: word assembles (bounded)", ok);
        read_dr(rdw);
        sb.check_slv(
            "NEGATIVE CONTROL: wrong expected entropy word (must FAIL)",
            rdw,
            x"00000000");

        -- Verdict: exactly one error, from the negative control
        wait for 1 us;
        sb.report_summary("TRNG TB");

        if sb.errors = 1 then
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   TRNG_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   TRNG TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   TRNG_TB FAIL (expected exactly 1 failure [negative control], got " &
                integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        tb_done <= true;
        stop;
        wait;
    end process stim_proc;

end architecture sim;
