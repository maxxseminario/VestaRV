-- VestaRV: optional ALU units
-- One combinational unit per extension, or per pair of extensions that share its operations.
-- Each drives zero unless op is one of its own, so alu can OR the results.

-- === Multiply, minimum and maximum, conditional zero ===
-- M: multiplier
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_mul is
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_mul;

architecture rtl of alu_mul is
begin
    -- Low or high half of the product, for each signedness
    mul_proc: process(
        a,
        b,
        op)
        variable product : std_logic_vector(2*XLEN-1 downto 0);
    begin
        result <= (others => '0');
        case op is
            when "0001100" =>
                product := std_logic_vector(signed(a) * signed(b));
                result  <= product(XLEN-1 downto 0);
            when "0001101" =>
                product := std_logic_vector(signed(a) * signed(b));
                result  <= product(2*XLEN-1 downto XLEN);
            when "0001110" =>
                product := std_logic_vector(unsigned(a) * unsigned(b));
                result  <= product(2*XLEN-1 downto XLEN);
            when "0001111" =>
                product := std_logic_vector(resize(signed(a) * signed('0' & b), 2*XLEN));
                result  <= product(2*XLEN-1 downto XLEN);
            when others =>
                null;
        end case;
    end process;
end architecture rtl;

-- A and Zbb: minimum and maximum
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_minmax is
    generic (
        AMO : boolean;
        ZBB : boolean);
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_minmax;

architecture rtl of alu_minmax is
    signal enabled : boolean;

    -- Chooses between two values
    function pick(
        cond : boolean;
        x    : std_logic_vector(XLEN-1 downto 0);
        y    : std_logic_vector(XLEN-1 downto 0)) return std_logic_vector is
    begin
        if cond then
            return x;
        end if;
        return y;
    end function;
begin
    -- The AMO codes need the A extension, the rest need Zbb
    enabled <= AMO when op(6 downto 2) = "00101" else ZBB;

    -- Signed and unsigned minimum and maximum
    minmax_proc: process(
        a,
        b,
        op,
        enabled)
    begin
        result <= (others => '0');
        if enabled then
            case op is
                when "0010100" | "0011110" => result <= pick(signed(a) < signed(b), a, b);
                when "0010101" | "0100000" => result <= pick(signed(a) > signed(b), a, b);
                when "0010110" | "0011111" => result <= pick(unsigned(a) < unsigned(b), a, b);
                when "0010111" | "0100001" => result <= pick(unsigned(a) > unsigned(b), a, b);
                when others                => null;
            end case;
        end if;
    end process;
end architecture rtl;

-- Zicond: conditional zero
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_zicond is
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_zicond;

architecture rtl of alu_zicond is
    constant ZERO : std_logic_vector(XLEN-1 downto 0) := (others => '0');
begin
    -- Passes a through, or gives zero when the condition on b says so
    result <= a when (op = "0110011" and b /= ZERO) or (op = "0110100" and b = ZERO) else ZERO;
end architecture rtl;

-- === Bit manipulation ===
-- Zba, Zbs and the part of Zbb that Zbkb lacks
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_bitmanip is
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_bitmanip;

architecture rtl of alu_bitmanip is
    -- Shift, then add, for address arithmetic
    function sh_add(
        x : std_logic_vector(XLEN-1 downto 0);
        y : std_logic_vector(XLEN-1 downto 0);
        n : natural) return std_logic_vector is
    begin
        return std_logic_vector(shift_left(unsigned(x), n) + unsigned(y));
    end function;

    -- Number of zeros above the highest set bit
    function count_leading_zeros(input : std_logic_vector(XLEN-1 downto 0)) return integer is
    begin
        for i in 0 to XLEN-1 loop
            if input(XLEN-1-i) = '1' then
                return i;
            end if;
        end loop;
        return XLEN;
    end function;

    -- Number of zeros below the lowest set bit
    function count_trailing_zeros(input : std_logic_vector(XLEN-1 downto 0)) return integer is
    begin
        for i in 0 to XLEN-1 loop
            if input(i) = '1' then
                return i;
            end if;
        end loop;
        return XLEN;
    end function;

    -- A word with only the indexed bit set
    function onehot(index : std_logic_vector(SHAMT_W-1 downto 0)) return std_logic_vector is
        variable r : std_logic_vector(XLEN-1 downto 0) := (others => '0');
    begin
        r(to_integer(unsigned(index))) := '1';
        return r;
    end function;
begin
    -- Selects the bit-manipulation operation
    bitmanip_proc: process(
        a,
        b,
        op)
    begin
        result <= (others => '0');
        case op is
            -- Zba: shift and add
            when "0011000" => result <= sh_add(a, b, 1);
            when "0011001" => result <= sh_add(a, b, 2);
            when "0011010" => result <= sh_add(a, b, 3);

            -- Zbb: bit counts, extensions and orc.b
            when "0100100" => result <= std_logic_vector(to_unsigned(count_leading_zeros(a), XLEN));
            when "0100101" => result <= std_logic_vector(to_unsigned(count_trailing_zeros(a), XLEN));
            when "0100110" => result <= std_logic_vector(to_unsigned(count_ones(a), XLEN));
            when "0100111" => result <= (XLEN-1 downto 8 => a(7)) & a(7 downto 0);
            when "0101000" => result <= (XLEN-1 downto 16 => a(15)) & a(15 downto 0);
            when "0101001" => result <= (XLEN-1 downto 16 => '0') & a(15 downto 0);
            when "0101010" =>
                for i in 0 to XLEN_BYTES-1 loop
                    if a(i*8+7 downto i*8) /= x"00" then
                        result(i*8+7 downto i*8) <= (others => '1');
                    end if;
                end loop;

            -- Zbs: single-bit clear, extract, invert and set
            when "0101100" => result    <= a and not onehot(b(SHAMT_W-1 downto 0));
            when "0101101" => result(0) <= a(to_integer(unsigned(b(SHAMT_W-1 downto 0))));
            when "0101110" => result    <= a xor onehot(b(SHAMT_W-1 downto 0));
            when "0101111" => result    <= a or onehot(b(SHAMT_W-1 downto 0));
            when others    => null;
        end case;
    end process;
end architecture rtl;

-- Zbb and Zbkb: rotates, logic with a complement, byte reversal
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_zbb_zbkb is
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_zbb_zbkb;

architecture rtl of alu_zbb_zbkb is
begin
    -- Selects the logic, rotate or byte-reverse operation
    logic_rotate_proc: process(
        a,
        b,
        op)
    begin
        result <= (others => '0');
        case op is
            when "0011011" => result <= a and not b;
            when "0011100" => result <= a or not b;
            when "0011101" => result <= not (a xor b);
            when "0100010" =>
                result <= std_logic_vector(rotate_left(unsigned(a), to_integer(unsigned(b(SHAMT_W-1 downto 0)))));
            when "0100011" =>
                result <= std_logic_vector(rotate_right(unsigned(a), to_integer(unsigned(b(SHAMT_W-1 downto 0)))));
            when "0101011" =>
                for i in 0 to XLEN_BYTES-1 loop
                    result(XLEN-1-i*8 downto XLEN-8-i*8) <= a(i*8+7 downto i*8);
                end loop;
            when others =>
                null;
        end case;
    end process;
end architecture rtl;

-- Zbkb: pack, bit reversal in bytes, zip
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_zbkb is
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_zbkb;

architecture rtl of alu_zbkb is
begin
    -- Selects the pack, bit-reverse or zip operation
    pack_proc: process(
        a,
        b,
        op)
    begin
        result <= (others => '0');
        case op is
            when "0110101" => result <= b(15 downto 0) & a(15 downto 0);
            when "0110110" => result <= x"0000" & b(7 downto 0) & a(7 downto 0);
            when "0110111" =>
                for i in 0 to 31 loop
                    result(i) <= a(8*(i/8) + 7 - i mod 8);
                end loop;

            -- Interleaves the two halves
            when "0111000" =>
                for i in 0 to 15 loop
                    result(2*i)   <= a(i);
                    result(2*i+1) <= a(i+16);
                end loop;

            -- Undoes the interleave
            when "0111001" =>
                for i in 0 to 15 loop
                    result(i)    <= a(2*i);
                    result(i+16) <= a(2*i+1);
                end loop;
            when others =>
                null;
        end case;
    end process;
end architecture rtl;

-- === Carry-less multiply and crossbar ===
-- Zbc and Zbkc: carry-less multiply; only Zbc has clmulr
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_clmul is
    generic (
        CLMULR : boolean
    );
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_clmul;

architecture rtl of alu_clmul is
    -- Full carry-less product
    function clmul_64(
        op1 : std_logic_vector(XLEN-1 downto 0);
        op2 : std_logic_vector(XLEN-1 downto 0)) return std_logic_vector is
        variable product : std_logic_vector(2*XLEN-1 downto 0);
        variable temp    : std_logic_vector(2*XLEN-1 downto 0);
    begin
        product := (others => '0');
        for i in 0 to XLEN-1 loop
            if op2(i) = '1' then
                temp := (others => '0');
                temp(i+XLEN-1 downto i) := op1;
                product := product xor temp;
            end if;
        end loop;
        return product;
    end function;
begin
    -- Low, high or reversed part of the product
    clmul_proc: process(
        a,
        b,
        op)
        variable product : std_logic_vector(2*XLEN-1 downto 0);
    begin
        result <= (others => '0');
        case op is
            when "0110000" =>
                product := clmul_64(a, b);
                result  <= product(XLEN-1 downto 0);
            when "0110001" =>
                product := clmul_64(a, b);
                result  <= product(2*XLEN-1 downto XLEN);
            when "0110010" =>
                if CLMULR then
                    product := clmul_64(a, b);
                    result  <= product(2*XLEN-2 downto XLEN-1);
                end if;
            when others =>
                null;
        end case;
    end process;
end architecture rtl;

-- Zbkx: crossbar permutation; an out-of-range index selects zero
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_zbkx is
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_zbkx;

architecture rtl of alu_zbkx is
begin
    -- Each byte or nibble of b picks the lane of a to copy
    xperm_proc: process(
        a,
        b,
        op)
    begin
        result <= (others => '0');
        case op is
            when "0111010" =>
                for i in 0 to 3 loop
                    for k in 0 to 3 loop
                        if unsigned(b(i*8+7 downto i*8)) = k then
                            result(i*8+7 downto i*8) <= a(k*8+7 downto k*8);
                        end if;
                    end loop;
                end loop;
            when "0111011" =>
                for i in 0 to 7 loop
                    for k in 0 to 7 loop
                        if unsigned(b(i*4+3 downto i*4)) = k then
                            result(i*4+3 downto i*4) <= a(k*4+3 downto k*4);
                        end if;
                    end loop;
                end loop;
            when others =>
                null;
        end case;
    end process;
end architecture rtl;
