-- VestaRV: programs for the benches that run code on a core
-- RISC-V instruction encodings, a program image to fill, and random wait states of its memory

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package prog_tb_pkg is

    -- === Words and program image ===
    subtype word_t is std_logic_vector(31 downto 0);
    subtype half_t is std_logic_vector(15 downto 0);
    type image_t is array (natural range <>) of half_t;

    -- Number as a vector of w bits, unsigned and signed
    function u(
        v : natural;
        w : natural) return std_logic_vector;
    function s(
        v : integer;
        w : natural) return std_logic_vector;

    -- Adds instructions of 16, 32 or 64 bits at byte address pc, and moves pc behind them
    procedure append(
        variable code : inout image_t;
        variable pc   : inout natural;
        i             : in    std_logic_vector);

    -- Word at a byte address; the image repeats
    function fetch(
        image : image_t;
        a     : natural) return word_t;

    -- === Instruction formats ===
    -- Branches and jumps take the distance in bytes
    function rtype(
        f7     : natural;
        rs2    : natural;
        rs1    : natural;
        f3     : natural;
        rd     : natural;
        opcode : natural := 16#33#) return word_t;
    function itype(
        imm    : integer;
        rs1    : natural;
        f3     : natural;
        rd     : natural;
        opcode : natural := 16#13#) return word_t;
    function branch(
        f3     : natural;
        rs1    : natural;
        rs2    : natural;
        offset : integer) return word_t;
    function jump(offset : integer) return word_t;

    -- === Instructions ===
    function lui(
        rd  : natural;
        imm : natural) return word_t;
    function addi(
        rd  : natural;
        rs1 : natural;
        imm : integer) return word_t;
    function lw(
        rd  : natural;
        rs1 : natural;
        imm : integer) return word_t;
    function sw(
        rs2 : natural;
        rs1 : natural;
        imm : integer) return word_t;

    -- CSR access of any kind, plain write and plain read
    function csr(
        addr : natural;
        rs1  : natural;
        f3   : natural;
        rd   : natural) return word_t;
    function csrw(
        addr : natural;
        rs1  : natural) return word_t;
    function csrr(
        rd   : natural;
        addr : natural) return word_t;

    -- Loads any word, with lui and addi
    function li(
        rd : natural;
        v  : word_t) return std_logic_vector;
    function li(
        rd : natural;
        v  : natural) return std_logic_vector;

    -- Instructions without operands
    constant NOP16  : half_t := x"0001";
    constant ECALL  : word_t := x"00000073";
    constant EBREAK : word_t := x"00100073";
    constant FENCE  : word_t := x"0000000F";
    constant WFI    : word_t := x"10500073";
    constant MRET   : word_t := x"30200073";
    constant DRET   : word_t := x"7B200073";

    -- === Memory ===
    -- Counts down the wait states of a bus access, then draws those of the next one
    -- A load of 0 gives none; call it once per clock
    procedure next_stall(
        variable rand  : inout random_gen;
        variable busy  : inout boolean;
        signal stall_n : inout natural;
        s_en           : in    std_logic;
        load           : in    natural);

end package prog_tb_pkg;

package body prog_tb_pkg is

    -- === Words and program image ===
    -- Natural to vector
    function u(
        v : natural;
        w : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(v, w));
    end function;

    -- Integer to vector
    function s(
        v : integer;
        w : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_signed(v, w));
    end function;

    -- Low halfword first
    procedure append(
        variable code : inout image_t;
        variable pc   : inout natural;
        i             : in    std_logic_vector) is
        constant bits : std_logic_vector(i'length - 1 downto 0) := i;
    begin
        for k in 0 to i'length / 16 - 1 loop
            code(pc / 2) := bits(16 * k + 15 downto 16 * k);
            pc := pc + 2;
        end loop;
    end procedure;

    -- One word of the image
    function fetch(
        image : image_t;
        a     : natural) return word_t is
        constant low : natural := a / 4 * 2 mod image'length;
    begin
        return image(low + 1) & image(low);
    end function;

    -- === Instruction formats ===
    -- Register format
    function rtype(
        f7     : natural;
        rs2    : natural;
        rs1    : natural;
        f3     : natural;
        rd     : natural;
        opcode : natural := 16#33#) return word_t is
    begin
        return u(f7, 7) & u(rs2, 5) & u(rs1, 5) & u(f3, 3) & u(rd, 5) & u(opcode, 7);
    end function;

    -- Immediate format
    function itype(
        imm    : integer;
        rs1    : natural;
        f3     : natural;
        rd     : natural;
        opcode : natural := 16#13#) return word_t is
    begin
        return s(imm, 12) & u(rs1, 5) & u(f3, 3) & u(rd, 5) & u(opcode, 7);
    end function;

    -- Conditional branch
    function branch(
        f3     : natural;
        rs1    : natural;
        rs2    : natural;
        offset : integer) return word_t is
        constant i : std_logic_vector(12 downto 0) := s(offset, 13);
    begin
        return i(12) & i(10 downto 5) & u(rs2, 5) & u(rs1, 5) & u(f3, 3) & i(4 downto 1) & i(11) & u(16#63#, 7);
    end function;

    -- Jump without a link
    function jump(offset : integer) return word_t is
        constant i : std_logic_vector(20 downto 0) := s(offset, 21);
    begin
        return i(20) & i(10 downto 1) & i(11) & i(19 downto 12) & u(16#6F#, 12);
    end function;

    -- === Instructions ===
    -- Upper 20 bits
    function lui(
        rd  : natural;
        imm : natural) return word_t is
    begin
        return u(imm, 20) & u(rd, 5) & u(16#37#, 7);
    end function;

    -- Add of a constant
    function addi(
        rd  : natural;
        rs1 : natural;
        imm : integer) return word_t is
    begin
        return itype(imm, rs1, 0, rd);
    end function;

    -- Load word
    function lw(
        rd  : natural;
        rs1 : natural;
        imm : integer) return word_t is
    begin
        return itype(imm, rs1, 2, rd, 16#03#);
    end function;

    -- Store word
    function sw(
        rs2 : natural;
        rs1 : natural;
        imm : integer) return word_t is
        constant i : std_logic_vector(11 downto 0) := s(imm, 12);
    begin
        return i(11 downto 5) & u(rs2, 5) & u(rs1, 5) & "010" & i(4 downto 0) & u(16#23#, 7);
    end function;

    -- CSR access
    function csr(
        addr : natural;
        rs1  : natural;
        f3   : natural;
        rd   : natural) return word_t is
    begin
        return u(addr, 12) & u(rs1, 5) & u(f3, 3) & u(rd, 5) & u(16#73#, 7);
    end function;

    -- CSR write
    function csrw(
        addr : natural;
        rs1  : natural) return word_t is
    begin
        return csr(addr, rs1, 1, 0);
    end function;

    -- CSR read
    function csrr(
        rd   : natural;
        addr : natural) return word_t is
    begin
        return csr(addr, 0, 2, rd);
    end function;

    -- The upper part makes up for the sign of the lower one
    function li(
        rd : natural;
        v  : word_t) return std_logic_vector is
        constant hi : unsigned(31 downto 0) := unsigned(v) + 16#800#;
    begin
        return addi(rd, rd, to_integer(signed(v(11 downto 0)))) & lui(rd, to_integer(hi(31 downto 12)));
    end function;

    -- Word given as a number
    function li(
        rd : natural;
        v  : natural) return std_logic_vector is
    begin
        return li(rd, u(v, 32));
    end function;

    -- === Memory ===
    -- Wait states of one access after another
    procedure next_stall(
        variable rand  : inout random_gen;
        variable busy  : inout boolean;
        signal stall_n : inout natural;
        s_en           : in    std_logic;
        load           : in    natural) is
    begin
        if (s_en = '1' or busy) and stall_n > 0 then
            busy    := true;
            stall_n <= stall_n - 1;
        elsif s_en = '1' or busy then
            busy := false;
            if load > 0 and rand.int(0, 3) < load then
                stall_n <= rand.int(0, 4 * load);
            end if;
        end if;
    end procedure;

end package body prog_tb_pkg;
