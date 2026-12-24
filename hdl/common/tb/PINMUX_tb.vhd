-- VestaRV: PINMUX testbench
-- Checks the pins, function inputs and registers of a small pin multiplexer
-- Pad 0 has the full menu and pads 1 and 2 a short one, so that refused codes can be tested

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.periph_tb_pkg.all;

entity PINMUX_tb is
end entity PINMUX_tb;

architecture sim of PINMUX_tb is

    -- === Constants and policy tables ===
    -- Clock period and size of the multiplexer
    constant PERIOD  : time    := 20 ns;
    constant NPADS   : natural := 12;
    constant MAXMENU : natural := 4;

    -- Word layout, which must match the one in PINMUX
    constant NINW     : natural := (NPADS + 31) / 32;
    constant NSELW    : natural := (NPADS + 7) / 8;
    constant W_CAP    : natural := 0;
    constant W_IN0    : natural := 1;
    constant W_CFG0   : natural := 1 + NINW;
    constant W_CFG1   : natural := W_CFG0 + 1;

    -- Bit of one slot of one pad, in the packing that PINMUX uses
    function sb_idx(
        j : natural;
        i : natural) return natural is
    begin
        return (j * NPADS) + i;
    end function;

    -- Menu length of each pad, shorter on pads 1 and 2
    function menuLen(v : natural) return std_logic_vector is
        variable r : std_logic_vector(4 * NPADS - 1 downto 0) := (others => '0');
    begin
        for p in 0 to NPADS - 1 loop
            r((4 * p) + 3 downto 4 * p) := std_logic_vector(to_unsigned(v, 4));
        end loop;
        r((4 * 1) + 3 downto 4 * 1) := "0010";
        r((4 * 2) + 3 downto 4 * 2) := "0001";
        return r;
    end function;

    -- Marks one slot on every pad
    function slotMask(j : natural) return std_logic_vector is
        variable r : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := (others => '0');
    begin
        for p in 0 to NPADS - 1 loop
            r(sb_idx(j, p)) := '1';
        end loop;
        return r;
    end function;

    -- Slot 2 is input-only and slot 3 is open-drain on every pad
    constant MENU_LEN_C : std_logic_vector(4 * NPADS - 1 downto 0) := menuLen(MAXMENU);
    constant INONLY_C   : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := slotMask(1);
    constant OD_C       : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := slotMask(2);

    -- Only the open-drain slot asks for the pull resistor
    constant PREN_C     : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := slotMask(2);

    -- The input-only and open-drain slots idle high, the others low
    constant IDLE_C     : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := slotMask(1) or slotMask(2);

    -- === Component declaration ===
    -- Component declaration, bound by default to the PINMUX entity
    component PINMUX
        generic
        (
            NPADS          : natural;
            MAXMENU        : natural := 8;
            MENU_LEN       : std_logic_vector := "";
            POL_INONLY     : std_logic_vector := "";
            POL_OD         : std_logic_vector := "";
            POL_REN        : std_logic_vector := "";
            SLOT_IDLE      : std_logic_vector := "";
            PadOUTPosLogic : boolean := true;
            PadOENPosLogic : boolean := true;
            PadRENPosLogic : boolean := true
        );
        port
        (
            resetn      : in  std_logic;
            clk_mem     : in  std_logic;
            en          : in  std_logic;
            wen         : in  std_logic_vector(3 downto 0);
            write_data  : in  std_logic_vector(31 downto 0);
            read_data   : out std_logic_vector(31 downto 0);
            addr_periph : in  std_logic_vector(7 downto 2);
            pmx_in      : in  std_logic_vector(NPADS - 1 downto 0);
            pmx_out_out : out std_logic_vector(NPADS - 1 downto 0);
            pmx_oen_out : out std_logic_vector(NPADS - 1 downto 0);
            pmx_ren_out : out std_logic_vector(NPADS - 1 downto 0);
            slot_out_in : in  std_logic_vector(NPADS * MAXMENU - 1 downto 0);
            slot_oen_in : in  std_logic_vector(NPADS * MAXMENU - 1 downto 0);
            slot_ren_in : in  std_logic_vector(NPADS * MAXMENU - 1 downto 0);
            slot_in_out : out std_logic_vector(NPADS * MAXMENU - 1 downto 0);
            PMXSEL_out  : out std_logic_vector(4 * NPADS - 1 downto 0)
        );
    end component;

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk     : std_logic := '0';
    signal clk_mem : std_logic;
    signal resetn  : std_logic := '0';

    -- Register bus
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);

    -- Pads and function slots
    signal pmx_in      : std_logic_vector(NPADS - 1 downto 0) := (others => '0');
    signal pmx_out     : std_logic_vector(NPADS - 1 downto 0);
    signal pmx_oen     : std_logic_vector(NPADS - 1 downto 0);
    signal pmx_ren     : std_logic_vector(NPADS - 1 downto 0);
    signal slot_out    : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := (others => '0');
    signal slot_oen    : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := (others => '0');
    signal slot_ren    : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := (others => '0');
    signal slot_in     : std_logic_vector(NPADS * MAXMENU - 1 downto 0);
    signal PMXSEL      : std_logic_vector(4 * NPADS - 1 downto 0);

    -- Tells the watchdog that the tests are done
    signal tb_done : boolean := false;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks ===
    -- Clocks
    clk     <= not clk after PERIOD / 2;
    clk_mem <= clk;

    -- === Device under test ===
    -- Pin multiplexer
    dut : PINMUX
        generic map (
            NPADS          => NPADS,
            MAXMENU        => MAXMENU,
            MENU_LEN       => MENU_LEN_C,
            POL_INONLY     => INONLY_C,
            POL_OD         => OD_C,
            POL_REN        => PREN_C,
            SLOT_IDLE      => IDLE_C,
            PadOUTPosLogic => true,
            PadOENPosLogic => true,
            PadRENPosLogic => true
        )
        port map (
            resetn      => resetn,
            clk_mem     => clk_mem,
            en          => pbus.en_mem,
            wen         => pbus.wen,
            write_data  => pbus.write_data,
            read_data   => read_data,
            addr_periph => pbus.addr_periph,
            pmx_in      => pmx_in,
            pmx_out_out => pmx_out,
            pmx_oen_out => pmx_oen,
            pmx_ren_out => pmx_ren,
            slot_out_in => slot_out,
            slot_oen_in => slot_oen,
            slot_ren_in => slot_ren,
            slot_in_out => slot_in,
            PMXSEL_out  => PMXSEL
        );

    -- === Test sequence ===
    -- Ends a run that hangs, with a warning so that the runner can tell it from a failed check
    watchdog : process
    begin
        wait for 20 ms;
        if not tb_done then
            report "PINMUX_TB FAIL (WATCHDOG TIMEOUT -- stimulus never finished)"
                severity warning;
            stop;
        end if;
        wait;
    end process watchdog;

    -- Runs every test group in order
    stim_proc : process

        variable rdw : std_logic_vector(31 downto 0);

        -- Applies reset
        procedure reset_pulse is
        begin
            resetn   <= '0';
            pbus     <= PERIPH_BUS_IDLE;
            pmx_in   <= (others => '0');
            slot_out <= (others => '0');
            slot_oen <= (others => '0');
            slot_ren <= (others => '0');
            wait for 6 * PERIOD;
            wait for 1 ns;
            resetn <= '1';
            wait for 4 * PERIOD;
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

        -- Selects a function for one pad and clears the other pads of that word
        procedure set_sel(
            pad  : in natural;
            code : in natural) is
            variable w : std_logic_vector(31 downto 0) := (others => '0');
        begin
            w((4 * (pad mod 8)) + 3 downto 4 * (pad mod 8)) :=
                std_logic_vector(to_unsigned(code, 4));
            bus_write(clk, pbus, W_CFG0 + (pad / 8), w);
            wait for 2 * PERIOD;
        end procedure;

        -- Drives one function slot of one pad
        procedure drive_slot(
            pad : in natural;
            j   : in natural;
            o   : in std_logic;
            oe  : in std_logic;
            ren : in std_logic) is
        begin
            slot_out(sb_idx(j, pad)) <= o;
            slot_oen(sb_idx(j, pad)) <= oe;
            slot_ren(sb_idx(j, pad)) <= ren;
            wait for 2 * PERIOD;
        end procedure;

    begin

        -- GROUP G1: after reset no pad drives or pulls
        report "=== GROUP G1: RESET DEFAULT IS HIGH-Z ===" severity note;
        reset_pulse;

        sb.check_slv("G1 PMXSEL all zero at reset", PMXSEL, (PMXSEL'range => '0'));
        sb.check_slv("G1 pmx_oen deasserted at reset", pmx_oen, (pmx_oen'range => '0'));
        sb.check_slv("G1 pmx_out low at reset", pmx_out, (pmx_out'range => '0'));
        sb.check_slv("G1 pmx_ren off at reset", pmx_ren, (pmx_ren'range => '0'));

        -- A zero select ignores every function
        slot_out <= (others => '1');
        slot_oen <= (others => '1');
        slot_ren <= (others => '1');
        wait for 4 * PERIOD;
        sb.check_slv(
            "G1 pmx_oen still deasserted with every slot driving",
            pmx_oen,
            (pmx_oen'range => '0'));
        sb.check_slv(
            "G1 pmx_ren still off with every slot asking",
            pmx_ren,
            (pmx_ren'range => '0'));
        slot_out <= (others => '0');
        slot_oen <= (others => '0');
        slot_ren <= (others => '0');
        wait for 2 * PERIOD;

        -- GROUP G2: capability register
        report "=== GROUP G2: PMXCAP ===" severity note;
        bus_read(clk, pbus, read_data, W_CAP, rdw);
        sb.check_slv(
            "G2 PMXCAP.PMXNPADS reads the pad count",
            rdw(7 downto 0),
            std_logic_vector(to_unsigned(NPADS, 8)));
        sb.check_slv(
            "G2 PMXCAP.PMXMENU reads the menu depth",
            rdw(11 downto 8),
            std_logic_vector(to_unsigned(MAXMENU, 4)));
        sb.check_slv(
            "G2 PMXCAP.PMXREV reads 1",
            rdw(15 downto 12),
            x"1");
        sb.check_slv("G2 PMXCAP reserved bits read 0", rdw(31 downto 16), x"0000");

        -- The capability register ignores writes
        bus_write(clk, pbus, W_CAP, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, W_CAP, rdw);
        sb.check_slv("G2 PMXCAP ignores a write",
                     rdw(15 downto 0),
                     x"1" & std_logic_vector(to_unsigned(MAXMENU, 4))
                          & std_logic_vector(to_unsigned(NPADS, 8)));

        -- GROUP G3: push-pull function
        report "=== GROUP G3: PUSH-PULL FUNCTION (SLOT 1) ===" severity note;
        drive_slot(0, 0, '1', '1', '0');
        set_sel(0, 1);
        sb.check_bit("G3 pad 0 drives high", pmx_out(0), '1');
        sb.check_bit("G3 pad 0 output enabled", pmx_oen(0), '1');
        sb.check_bit("G3 pad 0 pull stays off", pmx_ren(0), '0');
        drive_slot(0, 0, '0', '1', '0');
        sb.check_bit("G3 pad 0 follows the function low", pmx_out(0), '0');
        sb.check_bit("G3 pad 0 still enabled", pmx_oen(0), '1');

        -- The function's own enable releases the pad
        drive_slot(0, 0, '1', '0', '0');
        sb.check_bit(
            "G3 pad 0 released when the function deasserts its enable",
            pmx_oen(0),
            '0');

        -- The next pad does not change
        sb.check_bit("G3 pad 1 untouched", pmx_oen(1), '0');

        -- Only the selected slot sees the pad, the others see their idle level
        pmx_in(0) <= '1';
        wait for 2 * PERIOD;
        sb.check_bit("G3 slot 1 of pad 0 sees the pad high", slot_in(sb_idx(0, 0)), '1');
        pmx_in(0) <= '0';
        wait for 2 * PERIOD;
        sb.check_bit("G3 slot 1 of pad 0 sees the pad low", slot_in(sb_idx(0, 0)), '0');
        sb.check_bit(
            "G3 unselected idle-high slot 2 of pad 0 reads 1",
            slot_in(sb_idx(1, 0)),
            '1');
        sb.check_bit(
            "G3 unselected idle-low slot 4 of pad 0 reads 0",
            slot_in(sb_idx(3, 0)),
            '0');

        -- GROUP G4: input-only function, which never drives the pad
        report "=== GROUP G4: INPUT-ONLY FUNCTION (SLOT 2) ===" severity note;
        drive_slot(0, 1, '1', '1', '0');
        set_sel(0, 2);
        sb.check_bit("G4 pad 0 never drives on an input-only slot", pmx_oen(0), '0');
        sb.check_bit("G4 pad 0 output held low", pmx_out(0), '0');
        pmx_in(0) <= '1';
        wait for 2 * PERIOD;
        sb.check_bit("G4 slot 2 of pad 0 receives the pad", slot_in(sb_idx(1, 0)), '1');
        sb.check_bit("G4 slot 1 of pad 0 is back to its idle 0", slot_in(sb_idx(0, 0)), '0');

        -- The slot can still ask for the pull resistor
        drive_slot(0, 1, '1', '1', '1');
        sb.check_bit("G4 input-only slot can still ask for the pull", pmx_ren(0), '1');
        drive_slot(0, 1, '1', '1', '0');
        pmx_in(0) <= '0';
        wait for 2 * PERIOD;

        -- GROUP G5: open-drain function, which only drives low
        report "=== GROUP G5: OPEN-DRAIN FUNCTION (SLOT 3) ===" severity note;
        drive_slot(0, 2, '1', '0', '0');
        set_sel(0, 3);
        sb.check_bit("G5 pad 0 released on a function 1", pmx_oen(0), '0');
        sb.check_bit("G5 pad 0 pull enabled by policy", pmx_ren(0), '1');
        drive_slot(0, 2, '0', '0', '0');
        sb.check_bit("G5 pad 0 driven on a function 0", pmx_oen(0), '1');
        sb.check_bit("G5 pad 0 drives a low and never a high", pmx_out(0), '0');

        -- The function's own enable is ignored
        drive_slot(0, 2, '0', '1', '0');
        sb.check_bit("G5 open drain ignores the function enable", pmx_oen(0), '1');
        drive_slot(0, 2, '1', '1', '0');
        sb.check_bit("G5 open drain still releases on a 1", pmx_oen(0), '0');

        -- GROUP G6: select codes beyond the pad's menu are refused
        report "=== GROUP G6: REFUSED SELECT CODES ===" severity note;
        drive_slot(1, 2, '0', '1', '1');
        drive_slot(1, 3, '1', '1', '1');

        -- Codes 3 and 4 are past the menu of pad 1
        set_sel(1, 3);
        bus_read(clk, pbus, read_data, W_CFG0, rdw);
        sb.check_slv("G6 a refused code still reads back", rdw(7 downto 4), x"3");
        sb.check_bit("G6 pad 1 stays high-Z on a code past its menu", pmx_oen(1), '0');
        sb.check_bit("G6 pad 1 pull stays off on a refused code", pmx_ren(1), '0');
        sb.check_bit(
            "G6 slot 3 of pad 1 sees its idle, not the pad",
            slot_in(sb_idx(2, 1)),
            '1');
        set_sel(1, 4);
        sb.check_bit("G6 pad 1 stays high-Z at code 4 too", pmx_oen(1), '0');

        -- Code 2 is the last one of pad 1
        drive_slot(1, 1, '0', '0', '1');
        set_sel(1, 2);
        sb.check_bit(
            "G6 pad 1 accepts the last code of its menu",
            pmx_ren(1),
            '1');
        set_sel(1, 0);
        sb.check_bit("G6 code 0 disables pad 1 again", pmx_ren(1), '0');

        -- Pad 2 has one code only
        drive_slot(2, 0, '1', '1', '0');
        drive_slot(2, 1, '1', '1', '1');
        set_sel(2, 1);
        sb.check_bit("G6 pad 2 accepts its only code", pmx_oen(2), '1');
        set_sel(2, 2);
        sb.check_bit("G6 pad 2 refuses code 2", pmx_oen(2), '0');
        set_sel(2, 0);

        -- GROUP G7: packing of the select fields and the byte lanes
        report "=== GROUP G7: NIBBLE PACKING AND BYTE LANES ===" severity note;
        bus_write(clk, pbus, W_CFG0, x"12341234");
        wait for 2 * PERIOD;
        bus_read(clk, pbus, read_data, W_CFG0, rdw);
        sb.check_slv("G7 PMXCFG0 holds every nibble", rdw, x"12341234");
        sb.check_slv(
            "G7 pad 0 nibble is the low nibble of PMXCFG0",
            PMXSEL(3 downto 0),
            x"4");
        sb.check_slv(
            "G7 pad 7 nibble is the top nibble of PMXCFG0",
            PMXSEL((4 * 7) + 3 downto 4 * 7),
            x"1");

        -- One byte lane holds two pads
        bus_write_lanes(W_CFG0, "1101", x"0000AA00");
        wait for 2 * PERIOD;
        bus_read(clk, pbus, read_data, W_CFG0, rdw);
        sb.check_slv(
            "G7 a lane write reconfigures exactly two pads",
            rdw,
            x"1234AA34");

        -- Pad 11 is the last field of the second word
        bus_write(clk, pbus, W_CFG1, x"0000F000");
        wait for 2 * PERIOD;
        sb.check_slv(
            "G7 pad 11 is nibble 3 of PMXCFG1",
            PMXSEL((4 * 11) + 3 downto 4 * 11),
            x"F");
        sb.check_bit("G7 pad 11 is high-Z on the reserved code 15", pmx_oen(11), '0');
        drive_slot(11, 0, '1', '1', '0');
        bus_write(clk, pbus, W_CFG1, x"00001000");
        wait for 2 * PERIOD;
        sb.check_bit("G7 pad 11 takes slot 1 of its own menu", pmx_oen(11), '1');
        sb.check_bit("G7 pad 11 drives the level slot 1 asked for", pmx_out(11), '1');

        -- Clear both select words
        bus_write(clk, pbus, W_CFG0, x"00000000");
        bus_write(clk, pbus, W_CFG1, x"00000000");
        wait for 2 * PERIOD;

        -- GROUP G8: pad levels read through PMXIN
        report "=== GROUP G8: PMXIN ===" severity note;
        pmx_in <= "101010101010";
        wait for 6 * PERIOD;
        bus_read(clk, pbus, read_data, W_IN0, rdw);
        sb.check_slv(
            "G8 PMXIN0 reads the pad levels",
            rdw(NPADS - 1 downto 0),
            "101010101010");
        sb.check_slv(
            "G8 PMXIN0 bits above the pad count read 0",
            rdw(31 downto NPADS),
            (31 downto NPADS => '0'));

        -- The pads can be read while they are disabled
        sb.check_slv(
            "G8 every pad is disabled while PMXIN reads them",
            PMXSEL,
            (PMXSEL'range => '0'));
        pmx_in <= (others => '0');
        wait for 6 * PERIOD;
        bus_read(clk, pbus, read_data, W_IN0, rdw);
        sb.check_slv("G8 PMXIN0 follows the pads back down", rdw, x"00000000");

        -- PMXIN ignores writes
        bus_write(clk, pbus, W_IN0, x"FFFFFFFF");
        bus_read(clk, pbus, read_data, W_IN0, rdw);
        sb.check_slv("G8 PMXIN0 ignores a write", rdw, x"00000000");

        -- GROUP G9: a second reset releases every pad
        report "=== GROUP G9: RESET RETURNS EVERY PAD TO HIGH-Z ===" severity note;
        drive_slot(5, 0, '1', '1', '1');
        set_sel(5, 1);
        sb.check_bit("G9 pad 5 is driving before the reset", pmx_oen(5), '1');
        reset_pulse;
        sb.check_slv("G9 PMXSEL back to zero", PMXSEL, (PMXSEL'range => '0'));
        sb.check_slv("G9 every pad high-Z again", pmx_oen, (pmx_oen'range => '0'));
        bus_read(clk, pbus, read_data, W_CFG0, rdw);
        sb.check_slv("G9 PMXCFG0 reads 0 after the reset", rdw, x"00000000");

        -- Negative control: this check must fail, to prove that the scoreboard can
        report "=== GROUP G-NEG: NEGATIVE CONTROL ===" severity note;
        drive_slot(3, 0, '1', '1', '0');
        set_sel(3, 1);
        sb.check_bit(
            "NEGATIVE CONTROL: wrong expected pmx_oen on a driving pad (must FAIL)",
            pmx_oen(3),
            '0');

        -- Verdict: exactly one error, from the negative control
        wait for 1 us;
        sb.report_summary("PINMUX TB");

        if sb.errors = 1 then
            report LF & LF &
                "    ##################################################" & LF &
                "    ##   PINMUX_TB PASS (1 expected negative-control failure)" & LF &
                "    ##   PINMUX TB:  ALL CHECKS PASSED" & LF &
                "    ##################################################" & LF
                severity note;
        else
            report LF & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF &
                "    !!   PINMUX_TB FAIL (expected exactly 1 failure [negative control], got " &
                integer'image(sb.errors) & ")" & LF &
                "    !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!" & LF
                severity warning;
        end if;

        tb_done <= true;
        stop;
        wait;
    end process stim_proc;

end architecture sim;
