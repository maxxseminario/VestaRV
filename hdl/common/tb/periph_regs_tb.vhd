-- VestaRV: periph_regs testbench
-- Checks every register type, byte lane, strobe and read path of the shared register file
-- All instances share one bus and one table

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.periph_tb_pkg.all;

entity periph_regs_tb is
end entity periph_regs_tb;

architecture sim of periph_regs_tb is

    -- === Constants ===
    -- Clock period and table size
    constant PERIOD : time := 20 ns;
    constant NW     : natural := 7;

    subtype tab_t is word_array(0 to NW-1);

    -- One word for each kind of register: storage, flags, commands, read-consume,
    -- hardware read, wide storage, and storage that takes only full-word writes
    constant W_CTRL  : natural := 0;
    constant W_FLAGS : natural := 1;
    constant W_CMD   : natural := 2;
    constant W_DATA  : natural := 3;
    constant W_VAL   : natural := 4;
    constant W_WIDE  : natural := 5;
    constant W_PASS  : natural := 6;

    -- Reset values, implemented bits and write actions
    constant T_RSTVAL : tab_t := (x"00001234", x"00000000", x"00000000",
                                  x"00000000", x"00000000", x"00000000", x"00000000");
    constant T_IMPL   : tab_t := (x"0000FFFF", x"00000000", x"00000000",
                                  x"00000000", x"FFFFFFFF", x"FFFFFFFF", x"FFFFFFFF");
    constant T_W1C    : tab_t := (x"00000000", x"0000000F", x"00000000",
                                  x"00000000", x"00000000", x"00000000", x"00000000");
    constant T_WOSET  : tab_t := (x"00000000", x"00000000", x"00000010",
                                  x"00000000", x"00000000", x"00000000", x"00000000");
    constant T_WOT    : tab_t := (x"00000000", x"00000000", x"00000020",
                                  x"00000000", x"00000000", x"00000000", x"00000000");
    constant T_PULSE  : tab_t := (x"00000000", x"00000000", x"00000003",
                                  x"00000000", x"00000000", x"00000000", x"00000000");
    constant T_RCLR   : tab_t := (x"00000000", x"00000000", x"00000000",
                                  x"FFFFFFFF", x"00000000", x"00000000", x"00000000");
    constant T_HWOWN  : tab_t := (x"00000003", x"000000FF", x"00000000",
                                  x"FFFFFFFF", x"FFFFFFFF", x"00000000", x"00000000");

    -- One word reads the hardware value and is written whole from any lane
    constant T_RDTHRU : std_logic_vector(0 to NW-1) := "0000100";
    constant T_WIDEWR : std_logic_vector(0 to NW-1) := "0000100";

    -- A stored bit that hardware may also change, through an alias word
    constant T_HWALIAS : tab_t := (
        W_CTRL => x"00000004",
        others => (others => '0')
    );

    -- One word whose reset value also takes a bit pattern from the instance
    constant T_RSTOR  : tab_t := (
        W_WIDE => x"000000F0",
        others => (others => '0')
    );

    -- One word takes only full-word writes
    constant T_FULLWR : std_logic_vector(0 to NW-1) := "0000001";

    constant ZEROW : word := (others => '0');

    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Register bus
    signal en_n  : std_logic := '1';
    signal wen   : std_logic_vector(3 downto 0) := (others => '1');
    signal addr  : std_logic_vector(7 downto 2) := (others => '0');
    signal wdata : word := (others => '0');

    -- Hardware side, driven by the bench
    signal hw_rd    : tab_t := (others => (others => '0'));
    signal hw_we    : tab_t := (others => (others => '0'));
    signal hw_wdata : tab_t := (others => (others => '0'));
    signal hw_set   : tab_t := (others => (others => '0'));
    signal hw_clr   : tab_t := (others => (others => '0'));

    -- Outputs of the instance with one-cycle strobes
    signal p_rdata : word;
    signal p_regs  : tab_t;
    signal p_acc   : std_logic_vector(0 to NW-1);
    signal p_rdh   : std_logic_vector(0 to NW-1);
    signal p_wrh   : std_logic_vector(0 to NW-1);
    signal p_rds   : std_logic_vector(0 to NW-1);
    signal p_wrs   : std_logic_vector(0 to NW-1);
    signal p_pulse : tab_t;
    signal p_w1c   : tab_t;
    signal p_woset : tab_t;
    signal p_wot   : tab_t;
    signal p_rdclr : tab_t;

    -- Outputs of the instance with held strobes
    signal h_rdata : word;
    signal h_regs  : tab_t;
    signal h_rds   : std_logic_vector(0 to NW-1);
    signal h_wrs   : std_logic_vector(0 to NW-1);
    signal h_pulse : tab_t;
    signal h_w1c   : tab_t;
    signal h_woset : tab_t;
    signal h_wot   : tab_t;
    signal h_rdclr : tab_t;

    -- Read data of the instance with a direct read path
    signal c_rdata : word;

    -- Blocks writes to single words
    signal inh : std_logic_vector(0 to NW-1) := (others => '0');

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clock and time limit ===
    clock_gen(clk, PERIOD);
    time_limit("PERIPH_REGS_TB", 1 ms);

    -- === Devices under test ===
    -- Register bank with one-cycle strobes
    dut_p : entity work.periph_regs
        generic map (
            NWORDS      => NW,
            RSTVAL      => T_RSTVAL,
            RSTVAL_OR   => T_RSTOR,
            IMPL        => T_IMPL,
            W1C         => T_W1C,
            WOSET       => T_WOSET,
            WOT         => T_WOT,
            PULSE       => T_PULSE,
            RCLR        => T_RCLR,
            HWOWN       => T_HWOWN,
            HWALIAS     => T_HWALIAS,
            RDTHRU      => T_RDTHRU,
            WIDEWR      => T_WIDEWR,
            FULLWR      => T_FULLWR,
            STROBE_HOLD => false
        )
        port map (
            ClkMem      => clk,
            resetn      => resetn,
            EnMemPeriph => en_n,
            WEn         => wen,
            MABPart     => addr,
            wdata       => wdata,
            rdata_out   => p_rdata,
            regs        => p_regs,
            wr_inhibit  => inh,
            hw_rd       => hw_rd,
            hw_we       => hw_we,
            hw_wdata    => hw_wdata,
            hw_set      => hw_set,
            hw_clr      => hw_clr,
            acc_hit     => p_acc,
            rd_hit      => p_rdh,
            wr_hit      => p_wrh,
            rd_strobe   => p_rds,
            wr_strobe   => p_wrs,
            wr_pulse    => p_pulse,
            w1c_hit     => p_w1c,
            woset_hit   => p_woset,
            wot_hit     => p_wot,
            rd_clr      => p_rdclr
        );

    -- Same bank with strobes held while selected
    dut_h : entity work.periph_regs
        generic map (
            NWORDS      => NW,
            RSTVAL      => T_RSTVAL,
            RSTVAL_OR   => T_RSTOR,
            IMPL        => T_IMPL,
            W1C         => T_W1C,
            WOSET       => T_WOSET,
            WOT         => T_WOT,
            PULSE       => T_PULSE,
            RCLR        => T_RCLR,
            HWOWN       => T_HWOWN,
            HWALIAS     => T_HWALIAS,
            RDTHRU      => T_RDTHRU,
            WIDEWR      => T_WIDEWR,
            FULLWR      => T_FULLWR,
            STROBE_HOLD => true
        )
        port map (
            ClkMem      => clk,
            resetn      => resetn,
            EnMemPeriph => en_n,
            WEn         => wen,
            MABPart     => addr,
            wdata       => wdata,
            rdata_out   => h_rdata,
            regs        => h_regs,
            wr_inhibit  => inh,
            hw_rd       => hw_rd,
            hw_we       => hw_we,
            hw_wdata    => hw_wdata,
            hw_set      => hw_set,
            hw_clr      => hw_clr,
            rd_strobe   => h_rds,
            wr_strobe   => h_wrs,
            wr_pulse    => h_pulse,
            w1c_hit     => h_w1c,
            woset_hit   => h_woset,
            wot_hit     => h_wot,
            rd_clr      => h_rdclr
        );

    -- Same bank with a direct read path
    dut_c : entity work.periph_regs
        generic map (
            NWORDS          => NW,
            RSTVAL          => T_RSTVAL,
            RSTVAL_OR       => T_RSTOR,
            IMPL            => T_IMPL,
            W1C             => T_W1C,
            WOSET           => T_WOSET,
            WOT             => T_WOT,
            PULSE           => T_PULSE,
            RCLR            => T_RCLR,
            HWOWN           => T_HWOWN,
            HWALIAS         => T_HWALIAS,
            RDTHRU          => T_RDTHRU,
            WIDEWR          => T_WIDEWR,
            FULLWR          => T_FULLWR,
            STROBE_HOLD     => false,
            REGISTERED_READ => false
        )
        port map (
            ClkMem      => clk,
            resetn      => resetn,
            EnMemPeriph => en_n,
            WEn         => wen,
            MABPart     => addr,
            wdata       => wdata,
            rdata_out   => c_rdata,
            regs        => open,
            wr_inhibit  => inh,
            hw_rd       => hw_rd,
            hw_we       => hw_we,
            hw_wdata    => hw_wdata,
            hw_set      => hw_set,
            hw_clr      => hw_clr,
            rd_strobe   => open,
            wr_strobe   => open,
            wr_pulse    => open,
            w1c_hit     => open,
            woset_hit   => open,
            wot_hit     => open,
            rd_clr      => open
        );

    -- === Test sequence ===
    -- Runs every test group in order
    stim : process

        -- Waits until just after the next rising edge
        procedure next_edge is
        begin
            wait until clk = '1';
            wait for 1 ns;
        end procedure;

        -- Table with one word set
        function one_word(
            slot : natural;
            data : word) return tab_t is
            variable t : tab_t := (others => ZEROW);
        begin
            t(slot) := data;
            return t;
        end function;

        -- Selects a word for a read, or for a write to the enabled lanes
        procedure select_word(
            slot  : natural;
            lanes : std_logic_vector(3 downto 0) := "1111";
            data  : word := ZEROW) is
        begin
            wait until clk = '0';
            addr  <= std_logic_vector(to_unsigned(slot, 6));
            wdata <= data;
            wen   <= lanes;
            en_n  <= '0';
        end procedure;

        -- One bus access, sampled just after the capture edge while still selected
        procedure access_word(
            slot  : natural;
            lanes : std_logic_vector(3 downto 0) := "1111";
            data  : word := ZEROW) is
        begin
            select_word(slot, lanes, data);
            next_edge;
        end procedure;

        -- Deselects the peripheral
        procedure release_bus is
        begin
            wait until clk = '0';
            en_n <= '1';
            wen  <= (others => '1');
        end procedure;

        -- One complete write
        procedure wr(
            slot  : natural;
            lanes : std_logic_vector(3 downto 0);
            data  : word) is
        begin
            access_word(slot, lanes, data);
            release_bus;
        end procedure;

        -- One complete read, checked after the release
        procedure check_reg(
            tag  : string;
            slot : natural;
            exp  : word) is
            variable got : word;
        begin
            access_word(slot);
            got := p_rdata;
            release_bus;
            sb.check_slv(tag, got, exp);
        end procedure;

        -- Raises hardware bits of one word for one clock
        procedure pulse_hook(
            signal hook : out tab_t;
            slot        : natural;
            data        : word) is
        begin
            hook <= one_word(slot, data);
            next_edge;
            hook <= (others => ZEROW);
        end procedure;

        -- Group 1: reset values and read sources
        procedure test_reset_values is
        begin
            report "=== GROUP 1: reset, IMPL mask, read source ===" severity note;
            check_reg("CTRL reads its reset word", W_CTRL, x"00001234");
            check_reg("RSTVAL_OR: WIDE resets to the OR of the table and the generic", W_WIDE, x"000000F0");
            check_reg("FLAGS holds no flop and reads hw_rd", W_FLAGS, x"000000A5");
            check_reg("DATA holds no flop and reads hw_rd", W_DATA, x"DEADBEEF");
            check_reg("VAL is RDTHRU and reads hw_rd, not its storage", W_VAL, x"CAFEBABE");
            access_word(7);
            sb.check_slv("a slot past the window reads 0", p_rdata, ZEROW);
            release_bus;
        end procedure;

        -- Group 2: storage, byte lanes and missing bits
        procedure test_storage is
        begin
            report "=== GROUP 2: storage and byte lanes ===" severity note;
            wr(W_WIDE, "0000", x"11223344");
            check_reg("WIDE takes a four-lane write", W_WIDE, x"11223344");

            wr(W_WIDE, "1110", x"AABBCCDD");
            check_reg("lane 0 alone moves bits 7:0", W_WIDE, x"112233DD");
            wr(W_WIDE, "1101", x"AABBCCDD");
            check_reg("lane 1 alone moves bits 15:8", W_WIDE, x"1122CCDD");
            wr(W_WIDE, "1011", x"AABBCCDD");
            check_reg("lane 2 alone moves bits 23:16", W_WIDE, x"11BBCCDD");
            wr(W_WIDE, "0111", x"AABBCCDD");
            check_reg("lane 3 alone moves bits 31:24", W_WIDE, x"AABBCCDD");

            wr(W_CTRL, "0000", x"FFFFFFFF");
            check_reg("a write outside IMPL is dropped and those bits read 0", W_CTRL, x"0000FFFF");

            wr(W_FLAGS, "0000", x"FFFFFFFF");
            check_reg("a word with IMPL = 0 stores nothing", W_FLAGS, x"000000A5");
        end procedure;

        -- Group 3: a write to any lane fills the word, but reads come from hardware
        procedure test_wide_and_read_through is
        begin
            report "=== GROUP 3: WIDEWR and RDTHRU storage ===" severity note;
            wr(W_VAL, "1110", x"0F0E0D0C");
            sb.check_slv("WIDEWR: one enabled lane writes all 32 bits", p_regs(W_VAL), x"0F0E0D0C");
            check_reg("RDTHRU: the read still comes from hw_rd", W_VAL, x"CAFEBABE");
        end procedure;

        -- Group 4: write-one bits raise their signals and store nothing
        procedure test_write_one_bits is
        begin
            report "=== GROUP 4: W1C / WOSET / WOT / PULSE arms ===" severity note;
            access_word(W_FLAGS, "1110", x"0000000F");
            sb.check_slv("W1C arms the bits a 1 was written to", p_w1c(W_FLAGS), x"0000000F");
            sb.check_bit("a W1C write raises wr_strobe", p_wrs(W_FLAGS), '1');
            release_bus;

            access_word(W_FLAGS, "1110", x"00000005");
            sb.check_slv("W1C arms only the bits carrying a 1", p_w1c(W_FLAGS), x"00000005");
            release_bus;

            -- A disabled byte lane
            access_word(W_FLAGS, "1101", x"FFFFFFFF");
            sb.check_slv("a disabled lane arms nothing", p_w1c(W_FLAGS), ZEROW);
            release_bus;

            access_word(W_FLAGS);
            sb.check_slv("a read arms no W1C bit", p_w1c(W_FLAGS), ZEROW);
            sb.check_bit("a read raises rd_strobe", p_rds(W_FLAGS), '1');
            sb.check_bit("a read does not raise wr_strobe", p_wrs(W_FLAGS), '0');
            release_bus;

            -- The one-shot command bits
            access_word(W_CMD, "1110", x"00000033");
            sb.check_slv("PULSE strobes the singlepulse bits",  p_pulse(W_CMD), x"00000003");
            sb.check_slv("WOSET arms its own bit only",         p_woset(W_CMD), x"00000010");
            sb.check_slv("WOT arms its own bit only",           p_wot(W_CMD),   x"00000020");
            release_bus;
        end procedure;

        -- Group 5: a read raises the consume signal
        procedure test_read_clear is
        begin
            report "=== GROUP 5: onread = rclr ===" severity note;
            access_word(W_DATA);
            sb.check_slv("a read arms rd_clr on an rclr word", p_rdclr(W_DATA), x"FFFFFFFF");
            release_bus;
            access_word(W_DATA, "1110", x"FFFFFFFF");
            sb.check_slv("a write does not arm rd_clr", p_rdclr(W_DATA), ZEROW);
            release_bus;
        end procedure;

        -- Group 6: hardware set, clear and write
        procedure test_hardware_hooks is
        begin
            report "=== GROUP 6: hw_set / hw_clr / hw_we ===" severity note;
            wr(W_CTRL, "0000", x"00000000");
            pulse_hook(hw_set, W_CTRL, x"00000001");
            check_reg("hw_set sets a stored bit", W_CTRL, x"00000001");

            pulse_hook(hw_clr, W_CTRL, x"00000001");
            check_reg("hw_clr clears a stored bit", W_CTRL, ZEROW);

            hw_we    <= one_word(W_CTRL, x"00000003");
            hw_wdata <= one_word(W_CTRL, x"00000002");
            next_edge;
            hw_we <= (others => ZEROW);
            check_reg("hw_we writes the bits it enables", W_CTRL, x"00000002");

            -- A hardware clear wins over a write in the same cycle
            hw_clr <= one_word(W_CTRL, x"00000002");
            access_word(W_CTRL, "0000", x"00000003");
            hw_clr <= (others => ZEROW);
            release_bus;
            check_reg("hw_clr beats a coincident CPU write", W_CTRL, x"00000001");
        end procedure;

        -- Group 7: strobe length while the select is held
        procedure test_strobe_hold is
        begin
            report "=== GROUP 7: STROBE_HOLD ===" severity note;
            select_word(W_CMD, "1110", x"00000003");
            next_edge;
            sb.check_bit("pulse mode: wr_strobe is up on the capture edge", p_wrs(W_CMD), '1');
            sb.check_bit("hold mode: wr_strobe is up on the capture edge",  h_wrs(W_CMD), '1');
            next_edge;
            sb.check_bit("pulse mode: still up while the select is held", p_wrs(W_CMD), '1');
            sb.check_bit("hold mode: still up while the select is held",  h_wrs(W_CMD), '1');
            release_bus;
            wait for 1 ns;
            sb.check_bit("hold mode: retires asynchronously on deselect", h_wrs(W_CMD), '0');
            sb.check_bit("pulse mode: survives the deselect until the next edge", p_wrs(W_CMD), '1');
            next_edge;
            sb.check_bit("pulse mode: retires on the next ClkMem edge", p_wrs(W_CMD), '0');
        end procedure;

        -- Group 8: reset restores all values
        procedure test_reset_again is
        begin
            report "=== GROUP 8: reset ===" severity note;
            wr(W_WIDE, "0000", x"5A5A5A5A");
            reset_pulse(resetn, PERIOD, 2, 2);
            check_reg("reset returns WIDE to its reset word, generic included", W_WIDE, x"000000F0");
            check_reg("reset returns CTRL to its reset word", W_CTRL, x"00001234");
        end procedure;

        -- Group 8b: hardware access to an alias bit
        procedure test_hardware_alias is
        begin
            report "=== GROUP 8b: HWALIAS ===" severity note;
            wr(W_CTRL, "0000", x"00000000");
            pulse_hook(hw_set, W_CTRL, x"00000004");
            check_reg("HWALIAS: a bit outside HWOWN takes the hook once it is aliased", W_CTRL, x"00000004");
            pulse_hook(hw_clr, W_CTRL, x"00000004");
            check_reg("HWALIAS: and the same bit takes the clear", W_CTRL, ZEROW);

            -- Back to the reset value, which a later group needs
            wr(W_CTRL, "0000", x"00001234");
        end procedure;

        -- Group 9: full-word writes only
        procedure test_full_word_writes is
        begin
            report "=== GROUP 9: FULLWR ===" severity note;
            wr(W_PASS, "1110", x"2ABBCCDD");
            check_reg("FULLWR: a one-lane write is dropped whole", W_PASS, ZEROW);
            access_word(W_PASS, "1110", x"2ABBCCDD");
            sb.check_bit("FULLWR: a partial write raises no wr_strobe", p_wrs(W_PASS), '0');
            sb.check_bit("FULLWR: a partial write is not a read either", p_rds(W_PASS), '0');
            release_bus;
            wr(W_PASS, "0000", x"2ABBCCDD");
            check_reg("FULLWR: a four-lane write stores all 32 bits", W_PASS, x"2ABBCCDD");
            access_word(W_PASS, "0000", x"12345678");
            sb.check_bit("FULLWR: a four-lane write raises wr_strobe", p_wrs(W_PASS), '1');
            release_bus;
            check_reg("FULLWR: and stored the second four-lane write", W_PASS, x"12345678");

            -- The next word still takes a single lane
            wr(W_WIDE, "0000", x"00000000");
            wr(W_WIDE, "1110", x"000000AB");
            check_reg("FULLWR is per word: WIDE still takes one lane", W_WIDE, x"000000AB");
        end procedure;

        -- Group 10: blocked writes
        procedure test_write_inhibit is
        begin
            report "=== GROUP 10: wr_inhibit ===" severity note;
            inh <= (
                W_WIDE => '1',
                others => '0'
            );
            wait until clk = '1';
            wr(W_WIDE, "0000", x"5EADC0DE");
            check_reg("wr_inhibit: the write is refused", W_WIDE, x"000000AB");
            access_word(W_WIDE, "0000", x"5EADC0DE");
            sb.check_bit("wr_inhibit: an inhibited write raises no wr_strobe", p_wrs(W_WIDE), '0');
            sb.check_bit("wr_inhibit: and is not a read either", p_rds(W_WIDE), '0');
            release_bus;
            access_word(W_WIDE);
            sb.check_bit("wr_inhibit: a read of the same word is unaffected", p_rds(W_WIDE), '1');
            sb.check_slv("wr_inhibit: and returns the stored word", p_rdata, x"000000AB");
            release_bus;

            -- A blocked write raises no signals either
            inh <= (
                W_FLAGS => '1',
                others  => '0'
            );
            wait until clk = '1';
            access_word(W_FLAGS, "1110", x"0000000F");
            sb.check_slv("wr_inhibit: the W1C arm is suppressed with the write", p_w1c(W_FLAGS), ZEROW);
            release_bus;
            inh <= (others => '0');
            wait until clk = '1';
            access_word(W_FLAGS, "1110", x"0000000F");
            sb.check_slv("wr_inhibit released: the W1C arm arms again", p_w1c(W_FLAGS), x"0000000F");
            release_bus;
            wr(W_WIDE, "0000", x"5EADC0DE");
            check_reg("wr_inhibit released: the write lands", W_WIDE, x"5EADC0DE");
        end procedure;

        -- Group 11: direct read path against the registered one
        procedure test_read_paths is
            variable rd : word;
        begin
            report "=== GROUP 11: REGISTERED_READ ===" severity note;
            wr(W_WIDE, "0000", x"40FFEE01");
            select_word(W_WIDE);
            wait for PERIOD / 4;
            sb.check_slv("combinational read: the word is on the bus BEFORE the capture edge", c_rdata, x"40FFEE01");
            rd := c_rdata;
            next_edge;
            sb.check_slv("registered read: the SAME word one edge later", p_rdata, rd);
            sb.check_slv("combinational read: unchanged across the capture edge", c_rdata, rd);
            release_bus;
            next_edge;
            sb.check_slv("combinational read: collapses to word 0 on deselect", c_rdata, x"00001234");
            sb.check_slv("registered read: holds word 0 on deselect too", p_rdata, x"00001234");
        end procedure;

        -- Group 12: hit outputs, which must be up before the capture edge
        procedure test_hit_outputs is
        begin
            report "=== GROUP 12: rd_hit / wr_hit ===" severity note;
            select_word(W_WIDE);
            wait for PERIOD / 4;
            sb.check_bit("rd_hit is up on a read BEFORE the capture edge", p_rdh(W_WIDE), '1');
            sb.check_bit("wr_hit stays down on a read",                   p_wrh(W_WIDE), '0');
            sb.check_bit("acc_hit is up in either direction",             p_acc(W_WIDE), '1');
            sb.check_bit("the registered rd_strobe is still down",        p_rds(W_WIDE), '0');
            sb.check_bit("a neighbouring word is not hit",                p_rdh(W_CTRL), '0');
            next_edge;
            sb.check_bit("rd_hit holds across the capture edge",     p_rdh(W_WIDE), '1');
            sb.check_bit("and the registered strobe has caught up",  p_rds(W_WIDE), '1');
            release_bus;
            next_edge;

            -- A write to one byte lane
            access_word(W_WIDE, "1110", x"000000C3");
            sb.check_bit("wr_hit is up on a one-lane write", p_wrh(W_WIDE), '1');
            sb.check_bit("rd_hit stays down on a write",     p_rdh(W_WIDE), '0');
            release_bus;

            -- Negative control: accesses that are neither a read nor a write
            access_word(W_PASS, "1110", x"11111111");
            sb.check_bit("negative control: a FULLWR partial write raises acc_hit", p_acc(W_PASS), '1');
            sb.check_bit("negative control: but not wr_hit", p_wrh(W_PASS), '0');
            sb.check_bit("negative control: and not rd_hit either", p_rdh(W_PASS), '0');
            release_bus;
            access_word(W_PASS, "0000", x"0BADF00D");
            sb.check_bit("FULLWR: the four-lane write does raise wr_hit", p_wrh(W_PASS), '1');
            release_bus;

            -- The same with a blocked write
            inh <= (
                W_WIDE => '1',
                others => '0'
            );
            wait until clk = '1';
            access_word(W_WIDE, "0000", x"5EADC0DE");
            sb.check_bit("negative control: an inhibited write raises acc_hit", p_acc(W_WIDE), '1');
            sb.check_bit("negative control: but not wr_hit", p_wrh(W_WIDE), '0');
            sb.check_bit("negative control: and not rd_hit either", p_rdh(W_WIDE), '0');
            release_bus;
            inh <= (others => '0');
            wait until clk = '1';

            -- Nothing hits once deselected
            wait until clk = '0';
            wait for 1 ns;
            sb.check_bit("deselected: acc_hit is down", p_acc(W_WIDE), '0');
            sb.check_bit("deselected: rd_hit is down",  p_rdh(W_WIDE), '0');
            sb.check_bit("deselected: wr_hit is down",  p_wrh(W_WIDE), '0');
        end procedure;

        -- Group 13: a read returns one whole value, taken at the clock edge inside the select
        procedure test_snapshot_edge is
        begin
            report "=== GROUP 13: the snapshot edge and word coherence ===" severity note;
            hw_rd(W_FLAGS) <= x"0000FFFF";
            wait until clk = '1';

            -- The source changes just before the capture edge
            select_word(W_FLAGS);
            wait for PERIOD / 4;
            hw_rd(W_FLAGS) <= x"7FFF0000";
            next_edge;
            sb.check_slv(
                "a source that moves between select and the capture edge is returned WHOLE at its new value",
                p_rdata,
                x"7FFF0000");

            -- The source changes after the capture edge
            hw_rd(W_FLAGS) <= x"05A5A5A5";
            wait for PERIOD / 4;
            sb.check_slv("a source that moves AFTER the capture edge does not reach this read", p_rdata, x"7FFF0000");
            release_bus;
            hw_rd(W_FLAGS) <= x"000000A5";
            wait until clk = '1';
            wait until clk = '0';

            -- Two reads without releasing the select each return their own word
            wr(W_CTRL, "0000", x"00005678");
            wr(W_WIDE, "0000", x"1234ABCD");
            select_word(W_CTRL);
            wait until clk = '1';
            wait until clk = '0';
            addr <= std_logic_vector(to_unsigned(W_WIDE, 6));
            wait for 1 ns;
            sb.check_slv("back-to-back: the first word stands while the second is addressed", p_rdata, x"00005678");
            next_edge;
            sb.check_slv("back-to-back: the second word arrives one ClkMem edge later", p_rdata, x"1234ABCD");
            release_bus;

            -- When idle, the read register holds the first word
            next_edge;
            sb.check_slv("deselected, the read register reloads WORD_BASE on the next edge", p_rdata, x"00005678");
        end procedure;

    begin
        hw_rd <= (
            W_FLAGS => x"000000A5",
            W_DATA  => x"DEADBEEF",
            W_VAL   => x"CAFEBABE",
            others  => ZEROW
        );
        reset_pulse(resetn, PERIOD, 4, 2);
        test_reset_values;
        test_storage;
        test_wide_and_read_through;
        test_write_one_bits;
        test_read_clear;
        test_hardware_hooks;
        test_strobe_hold;
        test_reset_again;
        test_hardware_alias;
        test_full_word_writes;
        test_write_inhibit;
        test_read_paths;
        test_hit_outputs;
        test_snapshot_edge;

        -- Verdict
        wait for 2 * PERIOD;
        sb.finish("PERIPH_REGS_TB");
        wait;
    end process stim;

end architecture sim;