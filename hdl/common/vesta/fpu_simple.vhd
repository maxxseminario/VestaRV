-- VestaRV: single-cycle combinational Zfinx operations: sign injection, compare, min/max and classify
-- fp_s_flags is {NV,DZ,OF,UF,NX}; only NV can be raised here.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity fpu_simple is
    port (
        fp_s_op     : in  std_logic_vector(3 downto 0);
        fp_s_a      : in  std_logic_vector(31 downto 0);
        fp_s_b      : in  std_logic_vector(31 downto 0);
        fp_s_result : out std_logic_vector(31 downto 0);
        fp_s_flags  : out std_logic_vector(4 downto 0)
    );
end entity fpu_simple;

architecture rtl of fpu_simple is
    -- === Constants ===
    -- Canonical NaN and the two zeros
    constant QNAN  : std_logic_vector(31 downto 0) := x"7FC00000";
    constant PZERO : std_logic_vector(31 downto 0) := x"00000000";
    constant NZERO : std_logic_vector(31 downto 0) := x"80000000";
begin
    -- === Operation ===
    -- Examines the operands and selects the result
    simple_op_proc: process(
        fp_s_op,
        fp_s_a,
        fp_s_b)
        variable a         : std_logic_vector(31 downto 0);
        variable b         : std_logic_vector(31 downto 0);
        variable maga      : unsigned(30 downto 0);
        variable magb      : unsigned(30 downto 0);
        variable a_zero    : boolean;
        variable a_sub     : boolean;
        variable a_inf     : boolean;
        variable a_nan     : boolean;
        variable b_nan     : boolean;
        variable a_snan    : boolean;
        variable b_snan    : boolean;
        variable both_zero : boolean;
        variable num_eq    : boolean;
        variable a_lt      : boolean;
        variable cls       : integer range 0 to 9;
        variable res       : std_logic_vector(31 downto 0);
        variable nv        : std_logic;
    begin
        -- Operands and their magnitudes
        a    := fp_s_a;
        b    := fp_s_b;
        maga := unsigned(a(30 downto 0));
        magb := unsigned(b(30 downto 0));

        -- Kind of each operand
        a_zero := maga = 0;
        a_sub  := maga(30 downto 23) = 0 and not a_zero;
        a_inf  := maga(30 downto 23) = 255 and maga(22 downto 0) = 0;
        a_nan  := maga(30 downto 23) = 255 and maga(22 downto 0) /= 0;
        b_nan  := magb(30 downto 23) = 255 and magb(22 downto 0) /= 0;
        a_snan := a_nan and a(22) = '0';
        b_snan := b_nan and b(22) = '0';

        -- Ordering, with both zeros equal
        both_zero := a_zero and magb = 0;
        num_eq    := a = b or both_zero;
        if a(31) /= b(31) then
            a_lt := a(31) = '1' and not both_zero;
        elsif a(31) = '0' then
            a_lt := maga < magb;
        else
            a_lt := maga > magb;
        end if;

        -- Default result and invalid flag
        res := (others => '0');
        nv  := '0';
        case fp_s_op is
            -- Sign injection
            when FPSOP_FSGNJ =>
                res := b(31) & a(30 downto 0);
            when FPSOP_FSGNJN =>
                res := (not b(31)) & a(30 downto 0);
            when FPSOP_FSGNJX =>
                res := (a(31) xor b(31)) & a(30 downto 0);

            -- Comparisons
            when FPSOP_FEQ =>
                nv     := bool2sl(a_snan or b_snan);
                res(0) := bool2sl(num_eq and not (a_nan or b_nan));
            when FPSOP_FLT | FPSOP_FLE =>
                nv     := bool2sl(a_nan or b_nan);
                res(0) := bool2sl((a_lt or (num_eq and fp_s_op = FPSOP_FLE)) and not (a_nan or b_nan));

            -- Minimum and maximum: a number wins over a NaN
            when FPSOP_FMIN | FPSOP_FMAX =>
                nv := bool2sl(a_snan or b_snan);
                if a_nan and b_nan then
                    res := QNAN;
                elsif a_nan then
                    res := b;
                elsif b_nan then
                    res := a;
                elsif both_zero and a(31) /= b(31) then
                    if fp_s_op = FPSOP_FMIN then
                        res := NZERO;
                    else
                        res := PZERO;
                    end if;
                elsif a_lt = (fp_s_op = FPSOP_FMIN) then
                    res := a;
                else
                    res := b;
                end if;

            -- Classification
            when FPSOP_FCLASS =>
                -- Classes 0 to 7 run from -inf to +inf, symmetric about zero.
                if a_inf then
                    cls := 0;
                elsif a_sub then
                    cls := 2;
                elsif a_zero then
                    cls := 3;
                else
                    cls := 1;
                end if;
                if a_snan then
                    cls := 8;
                elsif a_nan then
                    cls := 9;
                elsif a(31) = '0' then
                    cls := 7 - cls;
                end if;
                res(cls) := '1';
            when others =>
                null;
        end case;

        fp_s_result <= res;
        fp_s_flags  <= nv & "0000";
    end process;
end rtl;
