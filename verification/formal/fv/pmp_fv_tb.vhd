-- VestaRV: random vectors through pmp_fv under GHDL. SIMULATION.
-- Biased, because uniform addresses almost never land in a region: entries are drawn around one small base, and the probe address sits on or next to a boundary.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity pmp_fv_tb is
    generic (
        VECTORS : natural := 200000;
        SEED    : positive := 1
    );
end entity;

architecture tb of pmp_fv_tb is
    -- === Signal declarations ===
    -- PMP settings and accesses
    signal cfg_flat  : std_logic_vector(127 downto 0) := (others => '0');
    signal addr_flat : std_logic_vector(479 downto 0) := (others => '0');
    signal f_addr, d_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal f_priv_m, d_priv_m, d_read, d_write : std_logic := '0';

    -- Results of the property block
    signal viol : std_logic_vector(5 downto 0);
    signal cov  : std_logic_vector(3 downto 0);
begin
    -- === Device under test ===
    -- PMP unit with its properties
    dut : entity work.pmp_fv
        port map (
            cfg_flat,
            addr_flat,
            f_addr,
            f_priv_m,
            d_addr,
            d_priv_m,
            d_read,
            d_write,
            viol,
            cov
        );

    -- === Test sequence ===
    -- Applies random settings and accesses and counts the results
    stim : process
        variable s1 : positive := SEED + 101;
        variable s2 : positive := SEED + 211;
        variable r  : real;

        -- Random number below a limit
        impure function rnd(n : natural) return natural is
        begin
            uniform(s1, s2, r);
            return integer(floor(r * real(n)));
        end function;

        -- Random bit
        impure function rbit return std_logic is
        begin
            if rnd(2) = 1 then return '1'; end if;
            return '0';
        end function;
        variable cfg : std_logic_vector(127 downto 0);
        variable adr : std_logic_vector(479 downto 0);
        variable w   : natural;
        variable a   : unsigned(31 downto 0);
        variable c   : natural;
        variable k   : natural;
        variable fires : natural := 0;
        type cnt_t is array (0 to 3) of natural;
        variable hit : cnt_t := (others => 0);
    begin
        for n in 1 to VECTORS loop
            cfg := (others => '0');
            adr := (others => '0');

            -- Random entries
            c := 1 + rnd(16);
            for i in 0 to 15 loop
                if i < c then
                    cfg(8*i+4 downto 8*i+3) := std_logic_vector(to_unsigned(rnd(4), 2));
                    cfg(8*i+2) := rbit;
                    cfg(8*i+1) := rbit;
                    cfg(8*i) := rbit;
                    if rnd(4) = 0 then cfg(8*i+7) := '1'; end if;
                end if;
                -- Word addresses near 0x400, with a run of trailing ones for NAPOT; rarely the extremes.
                w := 16#400# + rnd(64);
                k := rnd(6);
                adr(30*i+29 downto 30*i) := std_logic_vector(to_unsigned(w, 30));
                for b in 0 to 5 loop
                    if b < k then adr(30*i+b) := '1'; end if;
                end loop;
                adr(30*i+k) := '0';
                if rnd(64) = 0 then adr(30*i+29 downto 30*i) := (others => '1'); end if;
                if rnd(64) = 0 then adr(30*i+29 downto 30*i) := (others => '0'); end if;
            end loop;
            cfg_flat <= cfg;
            addr_flat <= adr;

            -- Random accesses near the entries
            a := to_unsigned((16#400# + rnd(96)) * 4, 32);
            if rnd(32) = 0 then a := (others => '1'); end if;
            d_addr <= std_logic_vector(a);
            f_addr <= std_logic_vector(a + to_unsigned(4 * rnd(3), 32));
            d_priv_m <= rbit;
            f_priv_m <= rbit;
            k := rnd(3);
            d_read  <= '1' when k /= 1 else '0';
            d_write <= '1' when k /= 0 else '0';
            wait for 10 ns;

            -- Count violations and covered cases
            for b in viol'range loop
                if viol(b) = '1' then
                    fires := fires + 1;
                    if fires < 40 then report "FV VIOL " & integer'image(b) severity warning; end if;
                end if;
            end loop;
            for b in 0 to 3 loop
                if cov(b) = '1' then hit(b) := hit(b) + 1; end if;
            end loop;
        end loop;
        for b in 0 to 3 loop
            report "FV COV " & integer'image(b) & " = " & integer'image(hit(b)) severity note;
        end loop;
        report "FV END fires=" & integer'image(fires) & " env=0" severity note;
        wait;
    end process;
end architecture;
