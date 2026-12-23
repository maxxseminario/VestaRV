-- VestaRV: formal harness for pmp_unit, against an independently written reference.
-- pmp_unit decides NAPOT by masking and walks entries with a hit flag. The reference here computes each region as a byte range [base, base+size) from the Privileged spec's definition, counting trailing ones, so a shared misreading of the mask trick does not cancel.
-- Purely combinational: viol = 0 for all inputs is the claim. Jasper proves it; pmp_fv_tb drives random vectors through it under GHDL, which is SIMULATION.
-- Hart-count independent: one core's checker.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity pmp_fv is
    port (
        -- Protection entries
        cfg_flat  : in  std_logic_vector(127 downto 0);
        addr_flat : in  std_logic_vector(479 downto 0);

        -- Fetch access and data access
        f_addr    : in  std_logic_vector(31 downto 0);
        f_priv_m  : in  std_logic;
        d_addr    : in  std_logic_vector(31 downto 0);
        d_priv_m  : in  std_logic;
        d_read    : in  std_logic;
        d_write   : in  std_logic;
        -- 0 f16, 1 d16, 2 f8, 3 d8 disagree with the reference; 4 foff, 5 doff not stuck at grant.
        viol      : out std_logic_vector(5 downto 0);
        -- 0 a U-mode grant, 1 a U-mode deny, 2 entry 0 did not decide, 3 a locked entry constrained M.
        cov       : out std_logic_vector(3 downto 0)
    );
end entity;

architecture fv of pmp_fv is
    -- === Signal declarations ===
    -- Grants of the units under check
    signal f16, d16, f8, d8, foff, doff : std_logic;

    -- === Reference model ===
    -- Is byte address a inside entry i's region?  Everything is 34-bit byte math.
    function in_region(
        cfg : std_logic_vector(127 downto 0);
        adr : std_logic_vector(479 downto 0);
        i   : natural;
        a   : std_logic_vector(31 downto 0)) return boolean is
        variable mode : std_logic_vector(1 downto 0);
        variable p    : unsigned(29 downto 0);
        variable x    : unsigned(33 downto 0);
        variable lo, hi, base, size : unsigned(34 downto 0);
        variable t    : natural;
    begin
        mode := cfg(8*i+4 downto 8*i+3);
        p    := unsigned(adr(30*i+29 downto 30*i));
        x    := "00" & unsigned(a(31 downto 2)) & "00";
        hi   := "000" & p & "00";
        case mode is
            -- Range up to the address of the entry
            when "01" =>
                lo := (others => '0');
                if i > 0 then
                    lo := "000" & unsigned(adr(30*(i-1)+29 downto 30*(i-1))) & "00";
                end if;
                return ('0' & x) >= lo and ('0' & x) < hi;

            -- Single-word region
            when "10" =>
                return ('0' & x) >= hi and ('0' & x) < hi + 4;

            -- Power-of-two region
            when "11" =>
                -- Trailing ones of pmpaddr give a 2**(t+3)-byte region.
                t := 0;
                for b in 0 to 29 loop
                    exit when p(b) = '0';
                    t := t + 1;
                end loop;
                size := shift_left(to_unsigned(8, 35), t);
                base := hi and not (size - 1);
                return ('0' & x) >= base and ('0' & x) < base + size;
            when others =>
                return false;
        end case;
    end function;

    -- Decision of the first matching entry
    function grant(
        cfg   : std_logic_vector(127 downto 0);
        adr   : std_logic_vector(479 downto 0);
        a     : std_logic_vector(31 downto 0);
        m     : std_logic;
        r,
        w,
        x     : std_logic;
        count : natural) return std_logic is
        variable e : std_logic_vector(7 downto 0);
    begin
        for i in 0 to 15 loop
            if i < count and in_region(cfg, adr, i, a) then
                e := cfg(8*i+7 downto 8*i);

                -- An unlocked entry does not limit machine mode
                if m = '1' and e(7) = '0' then
                    return '1';
                end if;
                if (r = '1' and e(0) = '0') or (w = '1' and e(1) = '0')
                   or (x = '1' and e(2) = '0') then
                    return '0';
                end if;
                return '1';
            end if;
        end loop;
        return m;
    end function;

    -- The first entry misses and a later one matches
    function first_hit0(
        cfg : std_logic_vector(127 downto 0);
        adr : std_logic_vector(479 downto 0);
        a   : std_logic_vector(31 downto 0)) return boolean is
    begin
        if in_region(cfg, adr, 0, a) then
            return false;
        end if;
        for i in 1 to 15 loop
            if in_region(cfg, adr, i, a) then
                return true;
            end if;
        end loop;
        return false;
    end function;
begin
    -- === Units under check ===
    -- All entries
    dut16 : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => true,
            PMP_ENTRIES => 16
        )
        port map (
            cfg_flat,
            addr_flat,
            f_addr,
            f_priv_m,
            f16,
            d_addr,
            d_priv_m,
            d_read,
            d_write,
            d16
        );

    -- Half of the entries
    dut8 : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => true,
            PMP_ENTRIES => 8
        )
        port map (
            cfg_flat,
            addr_flat,
            f_addr,
            f_priv_m,
            f8,
            d_addr,
            d_priv_m,
            d_read,
            d_write,
            d8
        );

    -- Protection disabled
    dutoff : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => false,
            PMP_ENTRIES => 16
        )
        port map (
            cfg_flat,
            addr_flat,
            f_addr,
            f_priv_m,
            foff,
            d_addr,
            d_priv_m,
            d_read,
            d_write,
            doff
        );

    -- === Checks and coverage ===
    -- Entries 8..15 are not masked here for dut8: `count` is the whole statement of the truncation.
    viol(0) <= '1' when f16 /= grant(cfg_flat, addr_flat, f_addr, f_priv_m, '0', '0', '1', 16) else '0';
    viol(1) <= '1' when d16 /= grant(cfg_flat, addr_flat, d_addr, d_priv_m, d_read, d_write, '0', 16) else '0';
    viol(2) <= '1' when f8  /= grant(cfg_flat, addr_flat, f_addr, f_priv_m, '0', '0', '1', 8) else '0';
    viol(3) <= '1' when d8  /= grant(cfg_flat, addr_flat, d_addr, d_priv_m, d_read, d_write, '0', 8) else '0';
    viol(4) <= not foff;
    viol(5) <= not doff;

    -- Events that must be reached
    cov(0) <= '1' when d_priv_m = '0' and d16 = '1' else '0';
    cov(1) <= '1' when d_priv_m = '0' and d16 = '0' else '0';
    cov(2) <= '1' when first_hit0(cfg_flat, addr_flat, d_addr) else '0';
    cov(3) <= '1' when d_priv_m = '1' and d16 = '0' else '0';
end architecture;
