-- Shared memory-mapped register file: address decode, byte-lane writes, registered read mux, write-1 arms and access
-- strobes.
-- Each peripheral instantiates it with the tables of its generated <block>_regs_pkg; see hdl/common/regs/REGFILE.md.
-- It stores only the IMPL bits; flags set by hardware stay in the peripheral.

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity periph_regs is
    generic (
        NWORDS          : natural;
        WORD_BASE       : natural := 0;

        -- Bit tables of the block
        RSTVAL          : word_array;
        IMPL            : word_array;
        W1C             : word_array;
        WOSET           : word_array;
        WOT             : word_array;
        PULSE           : word_array;
        RCLR            : word_array;
        HWOWN           : word_array;
        HWALIAS         : word_array := (0 to 0 => (others => '0'));
        RSTVAL_OR       : word_array := (0 to 0 => (others => '0'));

        -- Options of each word
        RDTHRU          : std_logic_vector := "";
        WIDEWR          : std_logic_vector := "";
        FULLWR          : std_logic_vector := "";

        -- Strobe and read timing
        STROBE_HOLD     : boolean := false;
        REGISTERED_READ : boolean := true
    );
    port (
        ClkMem      : in  std_logic;
        resetn      : in  std_logic;

        -- Peripheral bus
        EnMemPeriph : in  std_logic;
        WEn         : in  std_logic_vector(3 downto 0);
        MABPart     : in  std_logic_vector(7 downto 2);
        wdata       : in  word;
        rdata_out   : out word;

        -- Stored words
        regs        : out word_array(0 to NWORDS-1);

        -- Hardware access to the words
        wr_inhibit  : in  std_logic_vector(0 to NWORDS-1) := (others => '0');
        hw_rd       : in  word_array(0 to NWORDS-1) := (others => (others => '0'));
        hw_we       : in  word_array(0 to NWORDS-1) := (others => (others => '0'));
        hw_wdata    : in  word_array(0 to NWORDS-1) := (others => (others => '0'));
        hw_set      : in  word_array(0 to NWORDS-1) := (others => (others => '0'));
        hw_clr      : in  word_array(0 to NWORDS-1) := (others => (others => '0'));

        -- Access hits and strobes
        acc_hit     : out std_logic_vector(0 to NWORDS-1);
        rd_hit      : out std_logic_vector(0 to NWORDS-1);
        wr_hit      : out std_logic_vector(0 to NWORDS-1);
        rd_strobe   : out std_logic_vector(0 to NWORDS-1);
        wr_strobe   : out std_logic_vector(0 to NWORDS-1);

        -- Write-one and read-to-clear actions
        wr_pulse    : out word_array(0 to NWORDS-1);
        w1c_hit     : out word_array(0 to NWORDS-1);
        woset_hit   : out word_array(0 to NWORDS-1);
        wot_hit     : out word_array(0 to NWORDS-1);
        rd_clr      : out word_array(0 to NWORDS-1)
    );
end entity periph_regs;

architecture rtl of periph_regs is
    -- === Constants and tables ===
    -- Whole-word masks
    constant ZERO32 : word := (others => '0');
    constant ONES32 : word := (others => '1');

    -- Aligns an option to the word index
    function norm(v : std_logic_vector) return std_logic_vector is
        variable r : std_logic_vector(0 to NWORDS-1) := (others => '0');
    begin
        if v'length = NWORDS then
            for i in r'range loop
                r(i) := v(v'low + i);
            end loop;
        end if;
        return r;
    end function;

    -- Aligns a table to the word index
    function norm(t : word_array) return word_array is
        variable r : word_array(0 to NWORDS-1) := (others => (others => '0'));
    begin
        if t'length = NWORDS then
            for i in r'range loop
                r(i) := t(t'low + i);
            end loop;
        end if;
        return r;
    end function;

    -- Aligned options
    constant RDTHRU_N : std_logic_vector(0 to NWORDS-1) := norm(RDTHRU);
    constant WIDEWR_N : std_logic_vector(0 to NWORDS-1) := norm(WIDEWR);
    constant FULLWR_N : std_logic_vector(0 to NWORDS-1) := norm(FULLWR);

    -- Aligned tables
    constant RSTOR_N : word_array(0 to NWORDS-1) := norm(RSTVAL_OR);
    constant ALIAS_N : word_array(0 to NWORDS-1) := norm(HWALIAS);
    constant RST_N   : word_array(0 to NWORDS-1) := norm(RSTVAL);
    constant IMPL_N  : word_array(0 to NWORDS-1) := norm(IMPL);
    constant W1C_N   : word_array(0 to NWORDS-1) := norm(W1C);
    constant WOSET_N : word_array(0 to NWORDS-1) := norm(WOSET);
    constant WOT_N   : word_array(0 to NWORDS-1) := norm(WOT);
    constant PULSE_N : word_array(0 to NWORDS-1) := norm(PULSE);
    constant RCLR_N  : word_array(0 to NWORDS-1) := norm(RCLR);
    constant HWOWN_N : word_array(0 to NWORDS-1) := norm(HWOWN);

    -- Reset values, with those added by the instance
    function rstEff return word_array is
        variable r : word_array(0 to NWORDS-1);
    begin
        for i in r'range loop
            r(i) := RST_N(i) or RSTOR_N(i);
        end loop;
        return r;
    end function;

    constant RST_EFF : word_array(0 to NWORDS-1) := rstEff;

    -- Bits that hardware may change
    function hookMask return word_array is
        variable r : word_array(0 to NWORDS-1);
    begin
        for i in r'range loop
            r(i) := IMPL_N(i) and (HWOWN_N(i) or ALIAS_N(i));
        end loop;
        return r;
    end function;

    constant HOOK_N : word_array(0 to NWORDS-1) := hookMask;

    -- Bits with a write-one action in any word
    function actAny return word is
        variable r : word := (others => '0');
    begin
        for i in 0 to NWORDS-1 loop
            r := r or W1C_N(i) or WOSET_N(i) or WOT_N(i) or PULSE_N(i);
        end loop;
        return r;
    end function;

    constant ACT_ANY : word := actAny;

    -- === Signal declarations ===
    -- Address decode and read data
    signal slot     : natural range 0 to 63;
    signal sel_hit  : std_logic_vector(0 to NWORDS-1);
    signal wr_hit_i : std_logic_vector(0 to NWORDS-1);
    signal rd_hit_i : std_logic_vector(0 to NWORDS-1);
    signal lane_en  : word;
    signal any_lane : std_logic;
    signal all_lane : std_logic;
    signal rd_comb  : word;

    -- Storage and next values
    signal stored : word_array(0 to NWORDS-1);
    signal wmask  : word_array(0 to NWORDS-1);
    signal sw_nxt : word_array(0 to NWORDS-1);
    signal we_m   : word_array(0 to NWORDS-1);
    signal set_m  : word_array(0 to NWORDS-1);
    signal clr_m  : word_array(0 to NWORDS-1);
    signal nxt_w  : word_array(0 to NWORDS-1);
    signal rdsrc  : word_array(0 to NWORDS-1);

    -- Strobes
    signal strobe_clr : std_logic;
    signal rd_q       : std_logic_vector(0 to NWORDS-1);
    signal wr_q       : std_logic_vector(0 to NWORDS-1);
    signal sw1_q      : word;
    signal wr_any     : std_logic;
begin
    -- === Checks ===
    -- Checks the table sizes and the slot
    assert RSTVAL'length = NWORDS and IMPL'length = NWORDS and W1C'length = NWORDS
       and WOSET'length = NWORDS and WOT'length = NWORDS and PULSE'length = NWORDS
       and RCLR'length = NWORDS and HWOWN'length = NWORDS
        report "periph_regs: a table is not NWORDS rows long"
        severity failure;
    assert RDTHRU'length = 0 or RDTHRU'length = NWORDS
        report "periph_regs: RDTHRU must be the null vector or NWORDS bits"
        severity failure;
    assert WIDEWR'length = 0 or WIDEWR'length = NWORDS
        report "periph_regs: WIDEWR must be the null vector or NWORDS bits"
        severity failure;
    assert FULLWR'length = 0 or FULLWR'length = NWORDS
        report "periph_regs: FULLWR must be the null vector or NWORDS bits"
        severity failure;
    assert RSTVAL_OR'length = 0 or RSTVAL_OR'length = 1 or RSTVAL_OR'length = NWORDS
        report "periph_regs: RSTVAL_OR must be left at its default or carry NWORDS rows"
        severity failure;
    assert HWALIAS'length = 0 or HWALIAS'length = 1 or HWALIAS'length = NWORDS
        report "periph_regs: HWALIAS must be left at its default or carry NWORDS rows"
        severity failure;
    assert WORD_BASE + NWORDS <= 64
        report "periph_regs: the window runs past the 64-word peripheral slot"
        severity failure;
    ovrchk: for i in 0 to NWORDS-1 generate
        assert (RSTOR_N(i) and not IMPL_N(i)) = ZERO32
            report "periph_regs: RSTVAL_OR sets a bit outside IMPL, which holds no "
                 & "software flop; the generic reset would not be readable"
            severity failure;
    end generate;

    -- === Address decode ===
    -- Addressed word
    slot <= slv2uint(MABPart) when EnMemPeriph = '0' else WORD_BASE;

    -- Whether any or all byte lanes are written
    any_lane <= not (WEn(0) and WEn(1) and WEn(2) and WEn(3));
    all_lane <= not (WEn(0) or  WEn(1) or  WEn(2) or  WEn(3));

    -- Written byte lanes as a bit mask
    lane_en(7 downto 0)   <= (others => not WEn(0));
    lane_en(15 downto 8)  <= (others => not WEn(1));
    lane_en(23 downto 16) <= (others => not WEn(2));
    lane_en(31 downto 24) <= (others => not WEn(3));

    -- Read and write hits of each word
    dec: for i in 0 to NWORDS-1 generate
        sel_hit(i) <= '1' when EnMemPeriph = '0' and slot = WORD_BASE + i else '0';
        wide: if FULLWR_N(i) = '0' generate
            wr_hit_i(i) <= sel_hit(i) and any_lane and not wr_inhibit(i);
        end generate wide;
        fullw: if FULLWR_N(i) = '1' generate
            wr_hit_i(i) <= sel_hit(i) and all_lane and not wr_inhibit(i);
        end generate fullw;
        rd_hit_i(i) <= sel_hit(i) and not any_lane;
    end generate;

    -- === Read path ===
    -- Value each word returns: stored bits, hardware bits or both
    rdmux: for i in 0 to NWORDS-1 generate
        thru: if RDTHRU_N(i) = '1' or IMPL_N(i) = ZERO32 generate
            rdsrc(i) <= hw_rd(i);
        end generate thru;
        full: if RDTHRU_N(i) = '0' and IMPL_N(i) = ONES32 generate
            rdsrc(i) <= stored(i);
        end generate full;
        part: if RDTHRU_N(i) = '0' and IMPL_N(i) /= ZERO32 and IMPL_N(i) /= ONES32 generate
            rdsrc(i) <= (stored(i) and IMPL_N(i)) or (hw_rd(i) and not IMPL_N(i));
        end generate part;
    end generate;

    -- Selects the addressed word
    read_mux: process (slot, rdsrc)
    begin
        rd_comb <= (others => '0');
        for i in 0 to NWORDS-1 loop
            if slot = WORD_BASE + i then
                rd_comb <= rdsrc(i);
            end if;
        end loop;
    end process;

    -- Registered read data
    rdreg: if REGISTERED_READ generate
        read_proc: process (ClkMem)
        begin
            if rising_edge(ClkMem) then
                rdata_out <= rd_comb;
            end if;
        end process;
    end generate rdreg;

    -- Unregistered read data
    rdcomb: if not REGISTERED_READ generate
        rdata_out <= rd_comb;
    end generate rdcomb;

    -- === Storage ===
    -- Next value of each word
    nxt: for i in 0 to NWORDS-1 generate
        -- Bits written by the CPU
        gen_lane: if WIDEWR_N(i) = '0' generate
            wmask(i) <= lane_en when wr_hit_i(i) = '1' else ZERO32;
        end generate gen_lane;
        gen_wide: if WIDEWR_N(i) = '1' generate
            wmask(i) <= ONES32 when wr_hit_i(i) = '1' else ZERO32;
        end generate gen_wide;

        sw_nxt(i) <= (stored(i) and not wmask(i)) or (wdata and wmask(i));

        -- Adds the hardware writes, sets and clears
        hooked: if HOOK_N(i) /= ZERO32 generate
            we_m(i)  <= hw_we(i)  and HOOK_N(i);
            set_m(i) <= hw_set(i) and HOOK_N(i);
            clr_m(i) <= hw_clr(i) and HOOK_N(i);
            -- Hardware beats the CPU, and clear beats set.
            nxt_w(i) <= ((sw_nxt(i) and not we_m(i)) or (hw_wdata(i) and we_m(i)) or set_m(i)) and not clr_m(i);
        end generate hooked;
        swonly: if HOOK_N(i) = ZERO32 generate
            nxt_w(i) <= sw_nxt(i);
        end generate swonly;
    end generate;

    -- Only an implemented bit gets a process: ghdl --synth does not delete a flop whose D is its reset value.
    store: for i in 0 to NWORDS-1 generate
        bits: for b in 0 to 31 generate
            held: if IMPL_N(i)(b) = '1' generate
                store_proc: process (ClkMem, resetn)
                begin
                    if resetn = '0' then
                        stored(i)(b) <= RST_EFF(i)(b);
                    elsif rising_edge(ClkMem) then
                        stored(i)(b) <= nxt_w(i)(b);
                    end if;
                end process;
            end generate held;

            tied: if IMPL_N(i)(b) = '0' generate
                stored(i)(b) <= RST_EFF(i)(b);
            end generate tied;
        end generate bits;
    end generate store;

    -- Stored words to the peripheral
    regs <= stored;

    -- === Strobes and actions ===
    -- Clears the strobes on reset, or after the access if they are held
    strobe_clr <= '1' when resetn = '0' or (STROBE_HOLD and EnMemPeriph = '1') else '0';

    wr_any <= '0' when wr_hit_i = (wr_hit_i'range => '0') else '1';

    -- Read and write strobe of each word
    strobe_proc: process (ClkMem, strobe_clr)
    begin
        if strobe_clr = '1' then
            rd_q <= (others => '0');
            wr_q <= (others => '0');
        elsif rising_edge(ClkMem) then
            if not STROBE_HOLD then
                rd_q <= (others => '0');
                wr_q <= (others => '0');
            end if;
            for i in 0 to NWORDS-1 loop
                if rd_hit_i(i) = '1' then rd_q(i) <= '1'; end if;
                if wr_hit_i(i) = '1' then wr_q(i) <= '1'; end if;
            end loop;
        end if;
    end process;

    -- Remembers which bits were written as one
    act: for b in 0 to 31 generate
        live: if ACT_ANY(b) = '1' generate
            sw1_proc: process (ClkMem, strobe_clr)
            begin
                if strobe_clr = '1' then
                    sw1_q(b) <= '0';
                elsif rising_edge(ClkMem) then
                    if not STROBE_HOLD then
                        sw1_q(b) <= '0';
                    end if;
                    if wr_any = '1' then
                        sw1_q(b) <= lane_en(b) and wdata(b);
                    end if;
                end if;
            end process;
        end generate live;

        dead: if ACT_ANY(b) = '0' generate
            sw1_q(b) <= '0';
        end generate dead;
    end generate act;

    -- Hit and strobe outputs
    acc_hit   <= sel_hit;
    rd_hit    <= rd_hit_i;
    wr_hit    <= wr_hit_i;
    rd_strobe <= rd_q;
    wr_strobe <= wr_q;

    -- Write-one and read-to-clear outputs
    arms: for i in 0 to NWORDS-1 generate
        p1: if PULSE_N(i) /= ZERO32 generate
            wr_pulse(i) <= (PULSE_N(i) and sw1_q) when wr_q(i) = '1' else ZERO32;
        end generate p1;
        p0: if PULSE_N(i) = ZERO32 generate wr_pulse(i) <= ZERO32; end generate p0;

        c1: if W1C_N(i) /= ZERO32 generate
            w1c_hit(i) <= (W1C_N(i) and sw1_q) when wr_q(i) = '1' else ZERO32;
        end generate c1;
        c0: if W1C_N(i) = ZERO32 generate w1c_hit(i) <= ZERO32; end generate c0;

        s1: if WOSET_N(i) /= ZERO32 generate
            woset_hit(i) <= (WOSET_N(i) and sw1_q) when wr_q(i) = '1' else ZERO32;
        end generate s1;
        s0: if WOSET_N(i) = ZERO32 generate woset_hit(i) <= ZERO32; end generate s0;

        t1: if WOT_N(i) /= ZERO32 generate
            wot_hit(i) <= (WOT_N(i) and sw1_q) when wr_q(i) = '1' else ZERO32;
        end generate t1;
        t0: if WOT_N(i) = ZERO32 generate wot_hit(i) <= ZERO32; end generate t0;

        r1: if RCLR_N(i) /= ZERO32 generate
            rd_clr(i) <= RCLR_N(i) when rd_q(i) = '1' else ZERO32;
        end generate r1;
        r0: if RCLR_N(i) = ZERO32 generate rd_clr(i) <= ZERO32; end generate r0;
    end generate;

    -- Hidden from synthesis, which would build the logic of the assertion condition.
    -- pragma translate_off
    hwchk: for i in 0 to NWORDS-1 generate
        assert or_reduct((hw_we(i) or hw_set(i) or hw_clr(i)) and not HOOK_N(i)) /= '1'
            report "periph_regs: a hardware hook drives a bit that is not "
                 & "software storage (IMPL) and is neither hardware owned (HWOWN) "
                 & "nor declared an alias (HWALIAS); the .rdl and the RTL disagree "
                 & "about who owns it"
            severity error;
    end generate;
    -- pragma translate_on
end architecture rtl;
