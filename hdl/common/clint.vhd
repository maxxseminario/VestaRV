-- CLINT: per-hart software interrupts and a shared 64-bit mtime with one mtimecmp per hart, behind mp_arbiter.
-- Word map: 0..NHARTS-1 = msip; MTIME_W, +1 = mtime lo/hi; CMP_W+2h, +1 = mtimecmp[h] lo/hi.
-- msip and mtip are levels: an ISR must clear msip or advance mtimecmp before iret.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;
use work.clint_regs_pkg.all;

entity clint is
    generic (
        NHARTS : natural := 4;
        ADDR_W : natural := 4
    );
    port (
        clk    : in  std_logic;
        resetn : in  std_logic;

        -- Shared bus access
        en     : in  std_logic;
        we     : in  std_logic_vector(3 downto 0);
        addr   : in  std_logic_vector(ADDR_W-1 downto 0);
        wdata  : in  std_logic_vector(31 downto 0);
        rdata  : out std_logic_vector(31 downto 0);

        -- Interrupt levels to the harts
        msip   : out std_logic_vector(NHARTS-1 downto 0);
        mtip   : out std_logic_vector(NHARTS-1 downto 0)
    );
end entity;

architecture behav of clint is
    -- === Constants ===
    -- Register layout
    constant MTIME_W : natural := ((4*NHARTS + 15) / 16) * 4;
    constant CMP_W   : natural := MTIME_W + 4;
    constant NW      : natural := NWORDS(NHARTS, MTIME_W, CMP_W);
    subtype  reg_arr_t is word_array(0 to NW-1);

    -- === Signal declarations ===
    -- Register file
    signal regs_q     : reg_arr_t;
    signal hw_we_s    : reg_arr_t;
    signal hw_wdata_s : reg_arr_t;
    signal wr_hit_s   : std_logic_vector(0 to NW-1);

    -- Timer count and timer interrupts
    signal mtime      : std_logic_vector(63 downto 0);
    signal mtime_next : std_logic_vector(63 downto 0);
    signal mtime_wr   : std_logic;
    signal mtip_reg   : std_logic_vector(NHARTS-1 downto 0);

    -- Bus signals for the register file
    signal en_n       : std_logic;
    signal wen_n      : std_logic_vector(3 downto 0);
    signal mab        : std_logic_vector(7 downto 2);
begin
    -- === Checks ===
    -- Checks the layout against the address width and the slot
    assert 2**ADDR_W >= CMP_W + 2*NHARTS
        report "clint: ADDR_W too small for NHARTS (see the layout formula)"
        severity failure;
    assert CMP_W + 2*NHARTS <= 64
        report "clint: the register file outgrows periph_regs' 64-word slot (NHARTS > 20)"
        severity failure;

    -- === Bus adapter ===
    -- Active-low enables for the register file
    en_n  <= not en;
    wen_n <= not we;

    -- Extends the word address for the register file
    mab_ext: process (addr)
    begin
        mab <= (others => '0');
        mab(ADDR_W+1 downto 2) <= addr;
    end process;

    -- === Interrupts and timer ===
    -- Software interrupt levels
    msip_out: for h in 0 to NHARTS-1 generate
        msip(h) <= regs_q(MSIP0_WORD + h)(CLINTMSIPH0_LSB);
    end generate;

    -- Timer interrupt levels
    mtip <= mtip_reg;

    -- Current and next timer count
    mtime      <= regs_q(MTIME_W + 1) & regs_q(MTIME_W);
    mtime_next <= slv(unsigned(mtime) + 1);
    mtime_wr   <= wr_hit_s(MTIME_W) or wr_hit_s(MTIME_W + 1);

    -- A write to either half costs one tick: pre-adding it would lose or duplicate the carry between the halves.
    tick_proc: process (mtime_wr, mtime_next)
    begin
        hw_we_s    <= (others => (others => '0'));
        hw_wdata_s <= (others => (others => '0'));
        hw_wdata_s(MTIME_W)     <= mtime_next(31 downto 0);
        hw_wdata_s(MTIME_W + 1) <= mtime_next(63 downto 32);
        if mtime_wr = '0' then
            hw_we_s(MTIME_W)     <= (others => '1');
            hw_we_s(MTIME_W + 1) <= (others => '1');
        end if;
    end process;

    -- Compares the timer with the compare value of each hart
    cmp_proc: process (clk, resetn)
    begin
        if resetn = '0' then
            mtip_reg <= (others => '0');
        elsif rising_edge(clk) then
            for h in 0 to NHARTS-1 loop
                mtip_reg(h) <= bool2sl(unsigned(mtime) >=
                                       unsigned(slv'(regs_q(CMP_W + 2*h + 1) & regs_q(CMP_W + 2*h))));
            end loop;
        end if;
    end process;

    -- === Register file ===
    -- Stores msip, mtime and mtimecmp
    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NW,
            RSTVAL      => RSTVAL(NHARTS, MTIME_W, CMP_W),
            IMPL        => IMPL(NHARTS, MTIME_W, CMP_W),
            W1C         => W1C(NHARTS, MTIME_W, CMP_W),
            WOSET       => WOSET(NHARTS, MTIME_W, CMP_W),
            WOT         => WOT(NHARTS, MTIME_W, CMP_W),
            PULSE       => PULSE(NHARTS, MTIME_W, CMP_W),
            RCLR        => RCLR(NHARTS, MTIME_W, CMP_W),
            HWOWN       => HWOWN(NHARTS, MTIME_W, CMP_W)
        )
        port map (
            ClkMem      => clk,
            resetn      => resetn,
            EnMemPeriph => en_n,
            WEn         => wen_n,
            MABPart     => mab,
            wdata       => wdata,
            rdata_out   => rdata,
            regs        => regs_q,
            hw_we       => hw_we_s,
            hw_wdata    => hw_wdata_s,
            wr_hit      => wr_hit_s
        );
end architecture;
