-- VestaRV: RISC-V physical memory protection (Smpmp) match, priority and permission decode
-- Combinational; csr_unit owns the pmpcfg/pmpaddr storage, WARL and locks.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity pmp_unit is
    generic (
        ENABLE_PMP  : boolean := false;
        PMP_ENTRIES : integer := 16
    );
    port (
        -- PMP registers as flat vectors
        pmp_cfg_flat  : in  std_logic_vector(127 downto 0);
        pmp_addr_flat : in  std_logic_vector(479 downto 0);

        -- Fetch check
        f_addr        : in  std_logic_vector(31 downto 0);
        f_priv_m      : in  std_logic;
        f_grant       : out std_logic;

        -- Data access check
        d_addr        : in  std_logic_vector(31 downto 0);
        d_priv_m      : in  std_logic;
        d_read        : in  std_logic;
        d_write       : in  std_logic;
        d_grant       : out std_logic
    );
end entity pmp_unit;

architecture behave of pmp_unit is
    -- === Constants and types ===
    -- Size of the register vectors
    constant PMP_MAX_ENTRIES : integer := 16;

    -- Word addresses, as the address registers hold them
    subtype pmp_word_t is unsigned(29 downto 0);
    constant PMP_WORD_ZERO : pmp_word_t := (others => '0');

    -- === Functions ===
    -- Address register of one entry
    function addr_of(
        flat : std_logic_vector(479 downto 0);
        i    : integer) return pmp_word_t is
    begin
        return unsigned(flat(30*i+29 downto 30*i));
    end function;

    -- Address bits that a NAPOT entry ignores
    function napot_dontcare(p : pmp_word_t) return pmp_word_t is
    begin
        return p xor (p + 1);
    end function;

    -- Whether an address falls in an entry
    function pmp_match(
        cfgv : std_logic_vector(7 downto 0);
        hi   : pmp_word_t;
        lo   : pmp_word_t;
        a    : pmp_word_t) return boolean is
    begin
        case cfgv(4 downto 3) is
            when PMP_A_TOR =>
                return (a >= lo) and (a < hi);
            when PMP_A_NA4 =>
                return a = hi;
            when PMP_A_NAPOT =>
                return ((a xor hi) and not napot_dontcare(hi)) = PMP_WORD_ZERO;
            when others =>
                return false;
        end case;
    end function;

    -- The lowest-numbered match decides alone; an unlocked entry never constrains M.
    function pmp_check(
        cfg_flat  : std_logic_vector(127 downto 0);
        addr_flat : std_logic_vector(479 downto 0);
        byte_addr : std_logic_vector(31 downto 0);
        priv_m    : std_logic;
        need_r    : std_logic;
        need_w    : std_logic;
        need_x    : std_logic;
        entries   : integer) return std_logic is
        variable lo      : pmp_word_t;
        variable hi      : pmp_word_t;
        variable cfgv    : std_logic_vector(7 downto 0) := (others => '0');
        variable hit_cfg : std_logic_vector(7 downto 0) := (others => '0');
        variable hit     : boolean := false;
    begin
        -- Find the first matching entry
        for i in 0 to PMP_MAX_ENTRIES-1 loop
            if i < entries and not hit then
                cfgv := cfg_flat(8*i+7 downto 8*i);
                hi   := addr_of(addr_flat, i);
                if i = 0 then
                    lo := PMP_WORD_ZERO;
                else
                    lo := addr_of(addr_flat, i-1);
                end if;
                if pmp_match(cfgv, hi, lo, unsigned(byte_addr(31 downto 2))) then
                    hit     := true;
                    hit_cfg := cfgv;
                end if;
            end if;
        end loop;

        -- Without a match only machine mode passes
        if not hit then
            return priv_m;
        end if;
        if priv_m = '1' and hit_cfg(7) = '0' then
            return '1';
        end if;

        -- Permissions of the matching entry
        if (need_r = '1' and hit_cfg(0) = '0') or
           (need_w = '1' and hit_cfg(1) = '0') or
           (need_x = '1' and hit_cfg(2) = '0') then
            return '0';
        end if;
        return '1';
    end function;
begin
    -- === Checks ===
    -- Instruction fetch
    f_grant <= '1' when not ENABLE_PMP else
               pmp_check(
                   pmp_cfg_flat,
                   pmp_addr_flat,
                   f_addr,
                   f_priv_m,
                   '0',
                   '0',
                   '1',
                   PMP_ENTRIES);

    -- Data access
    d_grant <= '1' when not ENABLE_PMP else
               pmp_check(
                   pmp_cfg_flat,
                   pmp_addr_flat,
                   d_addr,
                   d_priv_m,
                   d_read,
                   d_write,
                   '0',
                   PMP_ENTRIES);
end behave;
