-- Hardware mutex bank: reading a free mutex returns 0 and claims it, else returns the holder's hartid+1.
-- A write of 0 releases whoever holds it; a nonzero write is ignored, so ownership cannot be forged.
-- Never LR/SC or AMO a mutex: a failed SC arrives as a read and would claim it.

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;
use work.mutex_bank_regs_pkg.all;

entity mutex_bank is
    generic (
        NMUTEX : natural := 16;
        AW     : natural := 4;
        MW     : natural := 2
    );
    port (
        clk    : in  std_logic;
        resetn : in  std_logic;

        -- Shared bus access
        en     : in  std_logic;
        we     : in  std_logic_vector(3 downto 0);
        addr   : in  std_logic_vector(AW-1 downto 0);
        wdata  : in  std_logic_vector(31 downto 0);
        master : in  std_logic_vector(MW-1 downto 0);
        rdata  : out std_logic_vector(31 downto 0)
    );
end entity;

architecture behav of mutex_bank is
    -- === Constants ===
    -- Register layout and owner field
    constant NW         : natural := NWORDS(NMUTEX, MW);
    subtype  reg_arr_t is word_array(0 to NW-1);
    constant OWNER_MASK : word := IMPL(NMUTEX, MW)(0);
    constant OWNER_FREE : std_logic_vector(MW downto 0) := (others => '0');
    constant ALL_WIDE   : std_logic_vector(0 to NW-1) := (others => '1');

    -- === Signal declarations ===
    -- Register file
    signal regs_q     : reg_arr_t;
    signal hw_we_s    : reg_arr_t;
    signal hw_wdata_s : reg_arr_t;
    signal rd_hit_s   : std_logic_vector(0 to NW-1);
    signal inhib_s    : std_logic_vector(0 to NW-1);

    -- Owner written by a claim
    signal own_new    : word;

    -- Bus signals for the register file
    signal en_n       : std_logic;
    signal wen_n      : std_logic_vector(3 downto 0);
    signal mab        : std_logic_vector(7 downto 2);
begin
    -- === Checks ===
    -- Checks the bank size
    assert 2**AW = NMUTEX
        report "mutex_bank: NMUTEX must equal 2**AW (exact word alias)"
        severity failure;
    assert AW <= 6
        report "mutex_bank: the bank outgrows periph_regs' 64-word slot"
        severity failure;

    -- === Bus adapter ===
    -- Active-low enables for the register file
    en_n  <= not en;
    wen_n <= not we;

    -- Extends the word address for the register file
    mab_ext: process (addr)
    begin
        mab <= (others => '0');
        mab(AW+1 downto 2) <= addr;
    end process;

    -- === Claim and release ===
    -- Accepts only a write of zero
    inhib_s <= (others => '0') when wdata = x"00000000" else (others => '1');
    -- The arbiter serializes accesses, and the read returns the owner from before the claim.
    own_new <= uint2slv(slv2uint(master) + 1, 32);

    -- A read of a free mutex makes the reader its owner
    claim_proc: process (
        rd_hit_s,
        regs_q,
        own_new,
        addr)
        variable idx : integer range 0 to NMUTEX-1;
    begin
        hw_we_s    <= (others => (others => '0'));
        hw_wdata_s <= (others => own_new);
        idx := slv2uint(addr);
        if rd_hit_s(idx) = '1' and regs_q(idx)(MW downto 0) = OWNER_FREE then
            hw_we_s(idx) <= OWNER_MASK;
        end if;
    end process;

    -- === Register file ===
    -- Stores the owner of each mutex
    u_regs: entity work.periph_regs
        generic map (
            NWORDS      => NW,
            RSTVAL      => RSTVAL(NMUTEX, MW),
            IMPL        => IMPL(NMUTEX, MW),
            W1C         => W1C(NMUTEX, MW),
            WOSET       => WOSET(NMUTEX, MW),
            WOT         => WOT(NMUTEX, MW),
            PULSE       => PULSE(NMUTEX, MW),
            RCLR        => RCLR(NMUTEX, MW),
            HWOWN       => HWOWN(NMUTEX, MW),
            WIDEWR      => ALL_WIDE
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
            wr_inhibit  => inhib_s,
            hw_we       => hw_we_s,
            hw_wdata    => hw_wdata_s,
            rd_hit      => rd_hit_s
        );
end architecture;
