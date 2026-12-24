-- VestaRV: Zkn scalar cryptography unit
-- AES-32 round steps and the SHA-256 and SHA-512 sigma functions; drives zero unless op is one of its own.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu_zkn is
    port (
        a      : in  std_logic_vector(XLEN-1 downto 0);
        b      : in  std_logic_vector(XLEN-1 downto 0);
        op     : in  std_logic_vector(6 downto 0);
        bs     : in  std_logic_vector(1 downto 0);
        result : out std_logic_vector(XLEN-1 downto 0));
end entity alu_zkn;

architecture rtl of alu_zkn is
    -- === Types and tables ===
    subtype xword is std_logic_vector(XLEN-1 downto 0);
    type aes_sbox_t is array (0 to 255) of std_logic_vector(7 downto 0);

    -- AES forward S-box
    constant AES_SBOX_FWD : aes_sbox_t := (
        x"63", x"7c", x"77", x"7b", x"f2", x"6b", x"6f", x"c5", x"30", x"01", x"67", x"2b", x"fe", x"d7", x"ab", x"76",
        x"ca", x"82", x"c9", x"7d", x"fa", x"59", x"47", x"f0", x"ad", x"d4", x"a2", x"af", x"9c", x"a4", x"72", x"c0",
        x"b7", x"fd", x"93", x"26", x"36", x"3f", x"f7", x"cc", x"34", x"a5", x"e5", x"f1", x"71", x"d8", x"31", x"15",
        x"04", x"c7", x"23", x"c3", x"18", x"96", x"05", x"9a", x"07", x"12", x"80", x"e2", x"eb", x"27", x"b2", x"75",
        x"09", x"83", x"2c", x"1a", x"1b", x"6e", x"5a", x"a0", x"52", x"3b", x"d6", x"b3", x"29", x"e3", x"2f", x"84",
        x"53", x"d1", x"00", x"ed", x"20", x"fc", x"b1", x"5b", x"6a", x"cb", x"be", x"39", x"4a", x"4c", x"58", x"cf",
        x"d0", x"ef", x"aa", x"fb", x"43", x"4d", x"33", x"85", x"45", x"f9", x"02", x"7f", x"50", x"3c", x"9f", x"a8",
        x"51", x"a3", x"40", x"8f", x"92", x"9d", x"38", x"f5", x"bc", x"b6", x"da", x"21", x"10", x"ff", x"f3", x"d2",
        x"cd", x"0c", x"13", x"ec", x"5f", x"97", x"44", x"17", x"c4", x"a7", x"7e", x"3d", x"64", x"5d", x"19", x"73",
        x"60", x"81", x"4f", x"dc", x"22", x"2a", x"90", x"88", x"46", x"ee", x"b8", x"14", x"de", x"5e", x"0b", x"db",
        x"e0", x"32", x"3a", x"0a", x"49", x"06", x"24", x"5c", x"c2", x"d3", x"ac", x"62", x"91", x"95", x"e4", x"79",
        x"e7", x"c8", x"37", x"6d", x"8d", x"d5", x"4e", x"a9", x"6c", x"56", x"f4", x"ea", x"65", x"7a", x"ae", x"08",
        x"ba", x"78", x"25", x"2e", x"1c", x"a6", x"b4", x"c6", x"e8", x"dd", x"74", x"1f", x"4b", x"bd", x"8b", x"8a",
        x"70", x"3e", x"b5", x"66", x"48", x"03", x"f6", x"0e", x"61", x"35", x"57", x"b9", x"86", x"c1", x"1d", x"9e",
        x"e1", x"f8", x"98", x"11", x"69", x"d9", x"8e", x"94", x"9b", x"1e", x"87", x"e9", x"ce", x"55", x"28", x"df",
        x"8c", x"a1", x"89", x"0d", x"bf", x"e6", x"42", x"68", x"41", x"99", x"2d", x"0f", x"b0", x"54", x"bb", x"16"
    );

    -- AES inverse S-box
    constant AES_SBOX_INV : aes_sbox_t := (
        x"52", x"09", x"6a", x"d5", x"30", x"36", x"a5", x"38", x"bf", x"40", x"a3", x"9e", x"81", x"f3", x"d7", x"fb",
        x"7c", x"e3", x"39", x"82", x"9b", x"2f", x"ff", x"87", x"34", x"8e", x"43", x"44", x"c4", x"de", x"e9", x"cb",
        x"54", x"7b", x"94", x"32", x"a6", x"c2", x"23", x"3d", x"ee", x"4c", x"95", x"0b", x"42", x"fa", x"c3", x"4e",
        x"08", x"2e", x"a1", x"66", x"28", x"d9", x"24", x"b2", x"76", x"5b", x"a2", x"49", x"6d", x"8b", x"d1", x"25",
        x"72", x"f8", x"f6", x"64", x"86", x"68", x"98", x"16", x"d4", x"a4", x"5c", x"cc", x"5d", x"65", x"b6", x"92",
        x"6c", x"70", x"48", x"50", x"fd", x"ed", x"b9", x"da", x"5e", x"15", x"46", x"57", x"a7", x"8d", x"9d", x"84",
        x"90", x"d8", x"ab", x"00", x"8c", x"bc", x"d3", x"0a", x"f7", x"e4", x"58", x"05", x"b8", x"b3", x"45", x"06",
        x"d0", x"2c", x"1e", x"8f", x"ca", x"3f", x"0f", x"02", x"c1", x"af", x"bd", x"03", x"01", x"13", x"8a", x"6b",
        x"3a", x"91", x"11", x"41", x"4f", x"67", x"dc", x"ea", x"97", x"f2", x"cf", x"ce", x"f0", x"b4", x"e6", x"73",
        x"96", x"ac", x"74", x"22", x"e7", x"ad", x"35", x"85", x"e2", x"f9", x"37", x"e8", x"1c", x"75", x"df", x"6e",
        x"47", x"f1", x"1a", x"71", x"1d", x"29", x"c5", x"89", x"6f", x"b7", x"62", x"0e", x"aa", x"18", x"be", x"1b",
        x"fc", x"56", x"3e", x"4b", x"c6", x"d2", x"79", x"20", x"9a", x"db", x"c0", x"fe", x"78", x"cd", x"5a", x"f4",
        x"1f", x"dd", x"a8", x"33", x"88", x"07", x"c7", x"31", x"b1", x"12", x"10", x"59", x"27", x"80", x"ec", x"5f",
        x"60", x"51", x"7f", x"a9", x"19", x"b5", x"4a", x"0d", x"2d", x"e5", x"7a", x"9f", x"93", x"c9", x"9c", x"ef",
        x"a0", x"e0", x"3b", x"4d", x"ae", x"2a", x"f5", x"b0", x"c8", x"eb", x"bb", x"3c", x"83", x"53", x"99", x"61",
        x"17", x"2b", x"04", x"7e", x"ba", x"77", x"d6", x"26", x"e1", x"69", x"14", x"63", x"55", x"21", x"0c", x"7d"
    );

    -- === Functions ===
    -- Rotate and shift helpers
    function rotr(
        x : xword;
        n : natural) return std_logic_vector is
    begin
        return std_logic_vector(rotate_right(unsigned(x), n));
    end function;

    function shr(
        x : xword;
        n : natural) return std_logic_vector is
    begin
        return std_logic_vector(shift_right(unsigned(x), n));
    end function;

    function shl(
        x : xword;
        n : natural) return std_logic_vector is
    begin
        return std_logic_vector(shift_left(unsigned(x), n));
    end function;

    -- Doubles a byte in the AES field
    function aes_xtime(bin : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable r : std_logic_vector(7 downto 0) := bin(6 downto 0) & '0';
    begin
        if bin(7) = '1' then
            r := r xor x"1b";
        end if;
        return r;
    end function;

    -- Multiplies a byte by a small factor in the AES field
    function aes_gfmul(
        x : std_logic_vector(7 downto 0);
        y : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable acc : std_logic_vector(7 downto 0) := (others => '0');
        variable tmp : std_logic_vector(7 downto 0) := x;
    begin
        for i in 0 to 3 loop
            if y(i) = '1' then
                acc := acc xor tmp;
            end if;
            tmp := aes_xtime(tmp);
        end loop;
        return acc;
    end function;

    -- Constant-time by design: combinational, no data-dependent latency.
    function aes32_datapath(
        a_in    : std_logic_vector(31 downto 0);
        b_in    : std_logic_vector(31 downto 0);
        bsel    : std_logic_vector(1 downto 0);
        decrypt : boolean;
        mix     : boolean) return std_logic_vector is
        variable shamt  : integer := 8 * to_integer(unsigned(bsel));
        variable bshift : std_logic_vector(31 downto 0) := shr(b_in, shamt);
        variable index  : integer := to_integer(unsigned(bshift(7 downto 0)));
        variable so     : std_logic_vector(7 downto 0);
        variable x32    : std_logic_vector(31 downto 0);
    begin
        if decrypt then
            so := AES_SBOX_INV(index);
        else
            so := AES_SBOX_FWD(index);
        end if;

        -- Apply the column mix, except in the final round
        if not mix then
            x32 := x"000000" & so;
        elsif decrypt then
            x32 := aes_gfmul(so, x"b") & aes_gfmul(so, x"d") & aes_gfmul(so, x"9") & aes_gfmul(so, x"e");
        else
            x32 := aes_gfmul(so, x"3") & so & so & aes_gfmul(so, x"2");
        end if;
        return a_in xor std_logic_vector(rotate_left(unsigned(x32), shamt));
    end function;
begin
    -- === Operation select ===
    -- AES round step, or one of the SHA functions
    zkn_proc: process(
        a,
        b,
        bs,
        op)
    begin
        result <= (others => '0');
        case op is
            when "0111100" | "0111101" | "0111110" | "0111111" =>
                result <= aes32_datapath(a, b, bs, op(1) = '1', op(0) = '1');

            -- SHA-256 functions
            when "1000000" => result <= rotr(a, 7) xor rotr(a, 18) xor shr(a, 3);
            when "1000001" => result <= rotr(a, 17) xor rotr(a, 19) xor shr(a, 10);
            when "1000010" => result <= rotr(a, 2) xor rotr(a, 13) xor rotr(a, 22);
            when "1000011" => result <= rotr(a, 6) xor rotr(a, 11) xor rotr(a, 25);

            -- SHA-512 functions, one half of the wide result at a time
            when "1000100" =>
                result <= shr(a, 1) xor shr(a, 7) xor shr(a, 8) xor shl(b, 31) xor shl(b, 25) xor shl(b, 24);
            when "1000101" =>
                result <= shr(a, 1) xor shr(a, 7) xor shr(a, 8) xor shl(b, 31) xor shl(b, 24);
            when "1000110" =>
                result <= shl(a, 3) xor shr(a, 6) xor shr(a, 19) xor shr(b, 29) xor shl(b, 26) xor shl(b, 13);
            when "1000111" =>
                result <= shl(a, 3) xor shr(a, 6) xor shr(a, 19) xor shr(b, 29) xor shl(b, 13);
            when "1001000" =>
                result <= shl(a, 25) xor shl(a, 30) xor shr(a, 28) xor shr(b, 7) xor shr(b, 2) xor shl(b, 4);
            when "1001001" =>
                result <= shl(a, 23) xor shr(a, 14) xor shr(a, 18) xor shr(b, 9) xor shl(b, 18) xor shl(b, 14);
            when others =>
                null;
        end case;
    end process;
end architecture rtl;
