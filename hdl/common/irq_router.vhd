-- Interrupt router: per-hart enable rows, one registered meip wire per hart, and PLIC-style claim/complete at word 512.
-- A claim read returns the lowest pending enabled source and masks it from every hart until any hart completes it.
-- The two CLINT sources never route here: msip and mtip have their own wires.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.irq_router_regs_pkg.all;

entity irq_router is
    generic (
        NHARTS   : natural := 4;
        NUM_SRCS : natural := 85;

        -- Sources that have their own wires
        CLINT_SIP : natural := 83;
        CLINT_TIP : natural := 84;
        ADDR_W   : natural := 10;
        MW       : natural := 2
    );
    port (
        clk          : in  std_logic;
        resetn       : in  std_logic;

        -- Shared bus access
        en           : in  std_logic;
        we           : in  std_logic_vector(3 downto 0);
        addr         : in  std_logic_vector(ADDR_W-1 downto 0);
        wdata        : in  std_logic_vector(31 downto 0);
        rdata        : out std_logic_vector(31 downto 0);
        master       : in  std_logic_vector(MW-1 downto 0);

        -- Interrupt sources and lines to the harts
        irq_in       : in  std_logic_vector(NUM_SRCS-1 downto 0);
        meip_out     : out std_logic_vector(NHARTS-1 downto 0);

        -- Watchdog routing and completion
        wdt_routed   : out std_logic;
        wdt_complete : out std_logic
    );
end entity;

architecture behav of irq_router is
    -- === Signal declarations ===
    -- Enable words of each hart
    constant NUM_EN_WORDS : natural := (NUM_SRCS + 31) / 32;
    type en_words_t is array(0 to NHARTS*NUM_EN_WORDS-1) of std_logic_vector(31 downto 0);
    signal en_words  : en_words_t;
    signal rdata_reg : std_logic_vector(31 downto 0);

    -- Claimed sources and registered outputs
    signal in_service : std_logic_vector(NUM_SRCS-1 downto 0);
    signal meip_r     : std_logic_vector(NHARTS-1 downto 0);
    signal wdt_cpl_r  : std_logic;

    -- === Constants and functions ===
    -- Claim and completion values
    constant CLAIM_NONE  : std_logic_vector(31 downto 0) := (others => '1');
    constant CPL_HI_ZERO : std_logic_vector(31 downto 7) := (others => '0');

    -- Merges the written byte lanes into a word
    function lane_merge(
        cur   : std_logic_vector(31 downto 0);
        wd    : std_logic_vector(31 downto 0);
        lanes : std_logic_vector(3 downto 0))
        return std_logic_vector is
        variable r : std_logic_vector(31 downto 0);
    begin
        r := cur;
        for l in 0 to 3 loop
            if lanes(l) = '1' then
                r((l+1)*8-1 downto l*8) := wd((l+1)*8-1 downto l*8);
            end if;
        end loop;
        return r;
    end function;

    -- One word of a status vector
    function status_word(
        vec  : std_logic_vector;
        word : natural)
        return std_logic_vector is
        variable r : std_logic_vector(31 downto 0) := (others => '0');
    begin
        for b in 0 to 31 loop
            if word*32 + b <= vec'high then
                r(b) := vec(word*32 + b);
            end if;
        end loop;
        return r;
    end function;

    -- A log2 tree on purpose: a serial priority loop here misses timing at the cold slow corner.
    constant PRIO_LV : natural := 7;
    type prio_idx_t is array(0 to 2**PRIO_LV - 1) of std_logic_vector(PRIO_LV-1 downto 0);
    procedure lowest_set(
        vec   : in  std_logic_vector;
        found : out std_logic;
        idx   : out std_logic_vector(PRIO_LV-1 downto 0)) is
        variable v  : std_logic_vector(2**PRIO_LV - 1 downto 0);
        variable ix : prio_idx_t;
        variable t  : std_logic_vector(PRIO_LV-1 downto 0);
    begin
        v := (others => '0');
        for i in 0 to 2**PRIO_LV - 1 loop
            if i <= vec'high and i >= vec'low then
                v(i) := vec(i);
            end if;
            ix(i) := (others => '0');
        end loop;
        for lvl in 0 to PRIO_LV-1 loop
            for k in 0 to 2**(PRIO_LV-1-lvl) - 1 loop
                if v(2*k) = '1' then
                    t := ix(2*k);
                else
                    t := ix(2*k+1);
                    t(lvl) := '1';
                end if;
                v(k)  := v(2*k) or v(2*k+1);
                ix(k) := t;
            end loop;
        end loop;
        found := v(0);
        idx   := ix(0);
    end procedure;
begin
    -- === Outputs ===
    -- Registered outputs
    rdata        <= rdata_reg;
    meip_out     <= meip_r;
    wdt_complete <= wdt_cpl_r;

    -- The watchdog is enabled for some hart
    wdt_routed_proc: process (en_words)
        variable v : std_logic;
    begin
        v := '0';
        for h in 0 to NHARTS-1 loop
            v := v or en_words(h*NUM_EN_WORDS)(0);
        end loop;
        wdt_routed <= v;
    end process;

    -- === Checks ===
    -- Checks the generics against the register layout
    assert 2**ADDR_W > W_INSVCX
        report "irq_router: ADDR_W too small for the M19 CLAIM block"
        severity failure;
    assert 4*NHARTS <= W_CLAIM
        report "irq_router: NHARTS rows collide with the CLAIM block"
        severity failure;
    assert NUM_SRCS <= 127
        report "irq_router: COMPLETE bounds check assumes 7-bit source IDs"
        severity failure;

    -- Checks the sources with their own wires
    assert CLINT_SIP < NUM_SRCS and CLINT_TIP < NUM_SRCS and CLINT_SIP /= CLINT_TIP
        report "irq_router: CLINT_SIP/CLINT_TIP must be distinct source IDs below NUM_SRCS, " &
               "associated from MemoryMap's IRQB_CLINT_MSIP/IRQB_CLINT_MTIP"
        severity failure;

    -- === Interrupt lines ===
    -- Raises the line of a hart while an enabled source is pending
    meip_proc: process (clk, resetn)
        variable v : std_logic;
    begin
        if resetn = '0' then
            meip_r <= (others => '0');
        elsif rising_edge(clk) then
            for h in 0 to NHARTS-1 loop
                v := '0';
                for i in 0 to NUM_SRCS-1 loop
                    if i /= CLINT_SIP and i /= CLINT_TIP then
                        v := v or (irq_in(i) and en_words(h*NUM_EN_WORDS + i/32)(i mod 32)
                                   and not in_service(i));
                    end if;
                end loop;
                meip_r(h) <= v;
            end loop;
        end if;
    end process;

    -- === Register access ===
    -- Enable rows, claim, complete and status
    router_proc: process (clk, resetn)
        variable widx   : integer range 0 to 2**ADDR_W - 1;
        variable hidx   : integer range 0 to 2**ADDR_W / 4;
        variable wsub   : integer range 0 to 3;
        variable rd     : std_logic_vector(31 downto 0);
        variable wv     : std_logic_vector(31 downto 0);
        variable cid    : integer range 0 to 2**PRIO_LV - 1;
        variable mst    : integer range 0 to 2**MW - 1;
        variable pend   : std_logic_vector(NUM_SRCS-1 downto 0);
        variable pfound : std_logic;
        variable pidx   : std_logic_vector(PRIO_LV-1 downto 0);
    begin
        if resetn = '0' then
            en_words   <= (others => (others => '0'));
            in_service <= (others => '0');
            rdata_reg  <= (others => '0');
            wdt_cpl_r  <= '0';
        elsif rising_edge(clk) then
            wdt_cpl_r <= '0';
            if en = '1' then
                -- Splits the address into row and word
                widx := to_integer(unsigned(addr));
                hidx := widx / 4;
                wsub := widx mod 4;
                rd   := (others => '0');

                -- Enable rows
                if widx < W_CLAIM then
                    if hidx < NHARTS and wsub < NUM_EN_WORDS then
                        rd := en_words(hidx*NUM_EN_WORDS + wsub);
                        if we /= "0000" then
                            wv := lane_merge(en_words(hidx*NUM_EN_WORDS + wsub), wdata, we);
                            if wsub = NUM_EN_WORDS-1 then
                                wv(31 downto NUM_SRCS-32*(NUM_EN_WORDS-1)) := (others => '0');
                            end if;
                            en_words(hidx*NUM_EN_WORDS + wsub) <= wv;
                        end if;
                    end if;
                elsif widx = W_CLAIM then
                    if we = "0000" then
                        -- Claim: returns the lowest pending source of this hart
                        mst  := to_integer(unsigned(master));
                        pend := (others => '0');
                        if mst < NHARTS then
                            for i in 0 to NUM_SRCS-1 loop
                                if i /= CLINT_SIP and i /= CLINT_TIP then
                                    pend(i) := irq_in(i) and en_words(mst*NUM_EN_WORDS + i/32)(i mod 32)
                                               and not in_service(i);
                                end if;
                            end loop;
                        end if;
                        lowest_set(pend, pfound, pidx);
                        if pfound = '1' then
                            cid := to_integer(unsigned(pidx));
                            in_service(cid) <= '1';
                            rd := std_logic_vector(resize(unsigned(pidx), 32));
                        else
                            rd := CLAIM_NONE;
                        end if;
                    elsif wdata(31 downto 7) = CPL_HI_ZERO then
                        -- Complete: the source may interrupt again
                        cid := to_integer(unsigned(wdata(6 downto 0)));
                        if cid < NUM_SRCS then
                            in_service(cid) <= '0';
                        end if;

                        -- Tells the watchdog that its interrupt is complete
                        if cid = 0 then
                            wdt_cpl_r <= '1';
                        end if;
                    end if;
                else
                    -- Pending and in-service status
                    case widx is
                        when W_PENDL  => rd := status_word(irq_in, 0);
                        when W_PENDM  => rd := status_word(irq_in, 1);
                        when W_PENDU  => rd := status_word(irq_in, 2);
                        when W_PENDX  => rd := status_word(irq_in, 3);
                        when W_INSVCL => rd := status_word(in_service, 0);
                        when W_INSVCM => rd := status_word(in_service, 1);
                        when W_INSVCU => rd := status_word(in_service, 2);
                        when W_INSVCX => rd := status_word(in_service, 3);
                        when others   => null;
                    end case;
                end if;
                rdata_reg <= rd;
            end if;
        end if;
    end process;
end architecture;
