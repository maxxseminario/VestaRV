-- VestaRV: pin multiplexer for the spare digital pads
-- Each of NPADS pads takes one function from its own menu of up to MAXMENU slots, chosen by a register nibble: code c
-- selects slot c-1, and 0 or a code past the menu disables the pad. en and wen are active-low.
-- Slot j of pad p is bit j * NPADS + p of the slot_* and policy vectors: POL_INONLY never drives, POL_OD drives low
-- only, POL_REN enables the resistor, SLOT_IDLE is the level an unselected input reads.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.pinmux_regs_pkg.all;

entity PINMUX is
    generic (
        -- Pad count and menu sizes
        NPADS          : natural;
        MAXMENU        : natural := 8;
        MENU_LEN       : std_logic_vector := "";

        -- Policy bits for each slot
        POL_INONLY     : std_logic_vector := "";
        POL_OD         : std_logic_vector := "";
        POL_REN        : std_logic_vector := "";
        SLOT_IDLE      : std_logic_vector := "";

        -- Pad control polarities
        PadOUTPosLogic : boolean := true;
        PadOENPosLogic : boolean := true;
        PadRENPosLogic : boolean := true
    );
    port (
        -- Reset
        resetn      : in  std_logic;

        -- Register bus
        clk_mem     : in  std_logic;
        en          : in  std_logic;
        wen         : in  std_logic_vector(3 downto 0);
        write_data  : in  std_logic_vector(31 downto 0);
        read_data   : out std_logic_vector(31 downto 0);
        addr_periph : in  std_logic_vector(7 downto 2);

        -- Pad side
        pmx_in      : in  std_logic_vector(NPADS - 1 downto 0);
        pmx_out_out : out std_logic_vector(NPADS - 1 downto 0);
        pmx_oen_out : out std_logic_vector(NPADS - 1 downto 0);
        pmx_ren_out : out std_logic_vector(NPADS - 1 downto 0);

        -- Peripheral side, one bit per slot and pad
        slot_out_in : in  std_logic_vector(NPADS * MAXMENU - 1 downto 0);
        slot_oen_in : in  std_logic_vector(NPADS * MAXMENU - 1 downto 0);
        slot_ren_in : in  std_logic_vector(NPADS * MAXMENU - 1 downto 0);
        slot_in_out : out std_logic_vector(NPADS * MAXMENU - 1 downto 0);

        -- Current selection of every pad
        PMXSEL_out  : out std_logic_vector(4 * NPADS - 1 downto 0)
    );
end PINMUX;

architecture behavioral of PINMUX is

    -- === Constants ===
    -- Register layout
    constant NINW : natural := (NPADS + 31) / 32;
    constant NSELW : natural := (NPADS + 7) / 8;
    constant W_PMXIN0 : natural := W_PMXCAP + 1;
    constant W_PMXCFG0 : natural := W_PMXIN0 + NINW;

    constant NW : natural := NWORDS(NPADS);
    subtype reg_arr_t is word_array(0 to NW - 1);

    -- Block revision
    constant PMX_REV : natural := 1;

    -- === Signal declarations ===
    signal regs_q    : reg_arr_t;
    signal hw_rd_s   : reg_arr_t;
    signal pmx_in_s2 : std_logic_vector(NPADS - 1 downto 0);
    signal sel       : std_logic_vector(4 * NPADS - 1 downto 0);
    signal pad_out   : std_logic_vector(NPADS - 1 downto 0);
    signal pad_oe    : std_logic_vector(NPADS - 1 downto 0);
    signal pad_re    : std_logic_vector(NPADS - 1 downto 0);

    -- === Functions ===
    -- Fills in a slot vector that was left empty
    function normSlots(
        v    : std_logic_vector;
        fill : std_logic) return std_logic_vector is
        variable r : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := (others => fill);
    begin
        if v'length = NPADS * MAXMENU then
            r := v;
        end if;
        return r;
    end function;

    -- Fills in menu lengths that were left empty
    function normMenuLen(v : std_logic_vector) return std_logic_vector is
        variable r : std_logic_vector(4 * NPADS - 1 downto 0) := (others => '0');
    begin
        if v'length = 4 * NPADS then
            r := v;
        else
            for p in 0 to NPADS - 1 loop
                r(4 * p + 3 downto 4 * p) := uint2slv(MAXMENU, 4);
            end loop;
        end if;
        return r;
    end function;

    -- Normalized generics
    constant MENU_LEN_N : std_logic_vector(4 * NPADS - 1 downto 0) := normMenuLen(MENU_LEN);
    constant INONLY_N   : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := normSlots(POL_INONLY, '0');
    constant OD_N       : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := normSlots(POL_OD, '0');
    constant PREN_N     : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := normSlots(POL_REN, '0');
    constant IDLE_N     : std_logic_vector(NPADS * MAXMENU - 1 downto 0) := normSlots(SLOT_IDLE, '1');

    -- Builds the capability word
    function capWord return word is
        variable r : word := (others => '0');
    begin
        r(PMXNPADS_MSB downto PMXNPADS_LSB) := uint2slv(NPADS, PMXNPADS_MSB - PMXNPADS_LSB + 1);
        r(PMXMENU_MSB  downto PMXMENU_LSB)  := uint2slv(MAXMENU, PMXMENU_MSB - PMXMENU_LSB + 1);
        r(PMXREV_MSB   downto PMXREV_LSB)   := uint2slv(PMX_REV, PMXREV_MSB - PMXREV_LSB + 1);
        return r;
    end function;

    constant CAP_WORD : word := capWord;

begin

    PMXSEL_out <= sel;

    -- === Generic checks ===
    assert NPADS >= 1 and NPADS <= 255
        report "PINMUX: NPADS must be 1 to 255 (PMXCAP.PMXNPADS is eight bits)"
        severity failure;
    assert MAXMENU >= 1 and MAXMENU <= 15
        report "PINMUX: MAXMENU must be 1 to 15 (a select field is one nibble)"
        severity failure;

    assert PMXSEL1_LSB - PMXSEL0_LSB = 4 and PMXSEL0_LSB = 0
        report "PINMUX: pinmux.rdl no longer packs one four-bit select field per pad"
        severity failure;

    -- === Pad selection ===
    -- Collects the select field of each pad
    gen_sel: for p in 0 to NPADS - 1 generate
        sel(4 * p + 3 downto 4 * p) <= regs_q(W_PMXCFG0 + (p / 8))(4 * (p mod 8) + 3 downto 4 * (p mod 8));
    end generate;

    -- Connects each pad to its selected slot
    pad_mux: process(
        sel,
        slot_out_in,
        slot_oen_in,
        slot_ren_in,
        pmx_in)
        variable code : natural range 0 to 15;
        variable len  : natural range 0 to 15;
        variable b    : natural;
    begin
        pad_out     <= (others => '0');
        pad_oe      <= (others => '0');
        pad_re      <= (others => '0');
        slot_in_out <= IDLE_N;
        for p in 0 to NPADS - 1 loop
            code := to_integer(unsigned(sel(4 * p + 3 downto 4 * p)));
            len  := to_integer(unsigned(MENU_LEN_N(4 * p + 3 downto 4 * p)));
            if code >= 1 and code <= len and code <= MAXMENU then
                b := (code - 1) * NPADS + p;
                slot_in_out(b) <= pmx_in(p);
                pad_re(p)      <= slot_ren_in(b) or PREN_N(b);
                if INONLY_N(b) = '0' then
                    if OD_N(b) = '1' then
                        pad_oe(p) <= not slot_out_in(b);
                    else
                        pad_out(p) <= slot_out_in(b);
                        pad_oe(p)  <= slot_oen_in(b);
                    end if;
                end if;
            end if;
        end loop;
    end process;

    -- Applies the pad control polarities
    pmx_out_out <= pad_out when PadOUTPosLogic else not pad_out;
    pmx_oen_out <= pad_oe  when PadOENPosLogic else not pad_oe;
    pmx_ren_out <= pad_re  when PadRENPosLogic else not pad_re;

    -- Pad inputs for register reads
    u_sync_pmx_in : entity work.sync
        generic map (
            WIDTH => NPADS,
            DEPTH => 2
        )
        port map (
            clk    => clk_mem,
            areset => resetn,
            d      => pmx_in,
            q      => pmx_in_s2
        );

    -- === Registers ===
    -- Register file
    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NW,
            RSTVAL      => RSTVAL(NPADS),
            IMPL        => IMPL(NPADS),
            W1C         => W1C(NPADS),
            WOSET       => WOSET(NPADS),
            WOT         => WOT(NPADS),
            PULSE       => PULSE(NPADS),
            RCLR        => RCLR(NPADS),
            HWOWN       => HWOWN(NPADS),
            STROBE_HOLD => false
        )
        port map (
            ClkMem      => clk_mem,
            resetn      => resetn,
            EnMemPeriph => en,
            WEn         => wen,
            MABPart     => addr_periph,
            wdata       => write_data,
            rdata_out   => read_data,
            regs        => regs_q,
            hw_rd       => hw_rd_s
        );

    -- Capability word and pad levels for register reads
    read_src: process(pmx_in_s2)
        variable lo : natural;
    begin
        hw_rd_s <= (others => (others => '0'));
        hw_rd_s(W_PMXCAP) <= CAP_WORD;
        for k in 0 to NINW - 1 loop
            lo := 32 * k;
            for b in 0 to 31 loop
                if lo + b <= NPADS - 1 then
                    hw_rd_s(W_PMXIN0 + k)(b) <= pmx_in_s2(lo + b);
                end if;
            end loop;
        end loop;
    end process;

end behavioral;
