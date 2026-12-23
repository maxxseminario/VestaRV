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
        pmp_cfg_flat  : in  std_logic_vector(127 downto 0);
        pmp_addr_flat : in  std_logic_vector(479 downto 0);
        f_addr        : in  std_logic_vector(31 downto 0);
        f_priv_m      : in  std_logic;
        f_grant       : out std_logic;
        d_addr        : in  std_logic_vector(31 downto 0);
        d_priv_m      : in  std_logic;
        d_read        : in  std_logic;
        d_write       : in  std_logic;
        d_grant       : out std_logic
    );
end entity pmp_unit;

architecture behave of pmp_unit is
    constant PMP_MAX_ENTRIES : integer := 16;

    subtype pmp_word_t is unsigned(29 downto 0);
    constant PMP_WORD_ZERO : pmp_word_t := (others => '0');

    function addr_of(
        flat : std_logic_vector(479 downto 0);
        i    : integer) return pmp_word_t is
    begin
        return unsigned(flat(30*i+29 downto 30*i));
    end function;

    function napot_dontcare(p : pmp_word_t) return pmp_word_t is
    begin
        return p xor (p + 1);
    end function;

    function pmp_match(
        cfgv : std_logic_vector(7 downto 0);
        hi,
        lo,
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
        need_r,
        need_w,
        need_x    : std_logic;
        entries   : integer) return std_logic is
        variable lo, hi        : pmp_word_t;
        variable cfgv, hit_cfg : std_logic_vector(7 downto 0) := (others => '0');
        variable hit           : boolean := false;
    begin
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

        if not hit then
            return priv_m;
        end if;
        if priv_m = '1' and hit_cfg(7) = '0' then
            return '1';
        end if;
        if (need_r = '1' and hit_cfg(0) = '0') or
           (need_w = '1' and hit_cfg(1) = '0') or
           (need_x = '1' and hit_cfg(2) = '0') then
            return '0';
        end if;
        return '1';
    end function;
begin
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
