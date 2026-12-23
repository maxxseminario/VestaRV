-- VestaRV: legality sweep of the OP and OP-IMM opcodes
-- Every funct7 and funct3 with three rs2 values, and every imm12 and funct3, against a table written from the RISC-V specifications,
-- for all 256 combinations of the features that add encodings there: anything not listed must trap.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity decode_legality_tb is
end entity;

architecture sim of decode_legality_tb is
    -- === Constants and types ===
    -- Opcodes under test
    constant OP     : std_logic_vector(6 downto 0) := "0110011";
    constant OP_IMM : std_logic_vector(6 downto 0) := "0010011";

    -- One bit per feature; a row is legal when any feature in its set is on. ANY is the base ISA.
    subtype set_t is std_logic_vector(8 downto 0);
    constant ANY    : set_t := "100000000";
    constant MUL    : set_t := "000000001";
    constant DIV    : set_t := "000000010";
    constant ZB     : set_t := "000000100";  -- isa.bitmanip: Zba, Zbb, Zbc, Zbs
    constant ZICOND : set_t := "000001000";
    constant ZBKB   : set_t := "000010000";
    constant ZBKC   : set_t := "000100000";
    constant ZBKX   : set_t := "001000000";
    constant ZKN    : set_t := "010000000";  -- isa.zkn: Zknd, Zkne, Zknh

    -- One legal encoding and the features that allow it
    type row_t is record
        opcode : std_logic_vector(6 downto 0);
        hi     : std_logic_vector(11 downto 0);  -- funct7 & rs2, or imm12
        funct3 : std_logic_vector(2 downto 0);
        any_of : set_t;
    end record;
    type table_t is array (natural range <>) of row_t;

    -- Every legal encoding of the two opcodes
    constant LEGAL : table_t := (
        (OP, "0000000-----", "---", ANY),             -- add sll slt sltu xor srl or and
        (OP, "0100000-----", "000", ANY),             -- sub
        (OP, "0100000-----", "101", ANY),             -- sra
        (OP, "0000001-----", "0--", MUL),             -- mul mulh mulhsu mulhu
        (OP, "0000001-----", "1--", DIV),             -- div divu rem remu
        (OP, "0010000-----", "010", ZB),              -- sh1add
        (OP, "0010000-----", "100", ZB),              -- sh2add
        (OP, "0010000-----", "110", ZB),              -- sh3add
        (OP, "0100000-----", "111", ZB or ZBKB),      -- andn
        (OP, "0100000-----", "110", ZB or ZBKB),      -- orn
        (OP, "0100000-----", "100", ZB or ZBKB),      -- xnor
        (OP, "0110000-----", "001", ZB or ZBKB),      -- rol
        (OP, "0110000-----", "101", ZB or ZBKB),      -- ror
        (OP, "0000101-----", "1--", ZB),              -- min minu max maxu
        (OP, "000010000000", "100", ZB),              -- zext.h
        (OP, "0000101-----", "001", ZB or ZBKC),      -- clmul
        (OP, "0000101-----", "011", ZB or ZBKC),      -- clmulh
        (OP, "0000101-----", "010", ZB),              -- clmulr
        (OP, "0100100-----", "001", ZB),              -- bclr
        (OP, "0100100-----", "101", ZB),              -- bext
        (OP, "0110100-----", "001", ZB),              -- binv
        (OP, "0010100-----", "001", ZB),              -- bset
        (OP, "0000111-----", "101", ZICOND),          -- czero.eqz
        (OP, "0000111-----", "111", ZICOND),          -- czero.nez
        (OP, "0000100-----", "100", ZBKB),            -- pack
        (OP, "0000100-----", "111", ZBKB),            -- packh
        (OP, "0010100-----", "010", ZBKX),            -- xperm4
        (OP, "0010100-----", "100", ZBKX),            -- xperm8
        (OP, "--10001-----", "000", ZKN),             -- aes32esi
        (OP, "--10011-----", "000", ZKN),             -- aes32esmi
        (OP, "--10101-----", "000", ZKN),             -- aes32dsi
        (OP, "--10111-----", "000", ZKN),             -- aes32dsmi
        (OP, "010100------", "000", ZKN),             -- sha512sum0r sha512sum1r
        (OP, "010101------", "000", ZKN),             -- sha512sig0l sha512sig1l
        (OP, "010111------", "000", ZKN),             -- sha512sig0h sha512sig1h

        (OP_IMM, "------------", "000", ANY),         -- addi
        (OP_IMM, "------------", "01-", ANY),         -- slti sltiu
        (OP_IMM, "------------", "100", ANY),         -- xori
        (OP_IMM, "------------", "11-", ANY),         -- ori andi
        (OP_IMM, "0000000-----", "001", ANY),         -- slli
        (OP_IMM, "0000000-----", "101", ANY),         -- srli
        (OP_IMM, "0100000-----", "101", ANY),         -- srai
        (OP_IMM, x"600", "001", ZB),                  -- clz
        (OP_IMM, x"601", "001", ZB),                  -- ctz
        (OP_IMM, x"602", "001", ZB),                  -- cpop
        (OP_IMM, x"604", "001", ZB),                  -- sext.b
        (OP_IMM, x"605", "001", ZB),                  -- sext.h
        (OP_IMM, x"287", "101", ZB),                  -- orc.b
        (OP_IMM, x"698", "101", ZB or ZBKB),          -- rev8
        (OP_IMM, "0110000-----", "101", ZB or ZBKB),  -- rori
        (OP_IMM, "0100100-----", "001", ZB),          -- bclri
        (OP_IMM, "0100100-----", "101", ZB),          -- bexti
        (OP_IMM, "0110100-----", "001", ZB),          -- binvi
        (OP_IMM, "0010100-----", "001", ZB),          -- bseti
        (OP_IMM, x"687", "101", ZBKB),                -- brev8
        (OP_IMM, x"08F", "001", ZBKB),                -- zip
        (OP_IMM, x"08F", "101", ZBKB),                -- unzip
        (OP_IMM, "0001000000--", "001", ZKN)
    );  -- sha256sum0 sha256sum1 sha256sig0 sha256sig1

    -- === Signals and helper ===
    signal instr : std_logic_vector(31 downto 0) := x"00000013";
    signal trap  : std_logic_vector(0 to 255);
    signal rs2_0 : std_logic;

    -- Feature switches for one bit pattern
    function features(n : natural) return isa_t is
        constant s : set_t := std_logic_vector(to_unsigned(n, set_t'length));
    begin
        return (
            mul      => s(0) = '1',
            div      => s(1) = '1',
            bitmanip => s(2) = '1',
            zicond   => s(3) = '1',
            zbkb     => s(4) = '1',
            zbkc     => s(5) = '1',
            zbkx     => s(6) = '1',
            zkn      => s(7) = '1',
            others   => false);
    end function;
begin
    -- === Decoders under test ===
    rs2_0 <= bool2sl(instr(24 downto 20) = "00000");

    -- One decoder for each set of features
    gen_dut: for n in trap'range generate
        dut: entity work.maindec
            generic map (isa => features(n))
            port map (
                resetn   => '1',
                op       => instr(6 downto 0),
                funct3   => instr(14 downto 12),
                funct7   => instr(31 downto 25),
                imm12    => instr(31 downto 20),
                mask     => "00",
                rs2_zero => rs2_0,
                trap     => trap(n)
            );
    end generate;

    -- === Test sequence ===
    -- Tries every encoding on all decoders
    process
        variable any_of : set_t;
        variable legal_here : boolean;
        variable wrong, wrong_encodings : natural := 0;
        variable first  : natural;
    begin
        for imm in 0 to 1 loop
            for hi in 0 to 4095 loop
                -- No R-type encoding here tells one non-zero rs2 from another.
                next when imm = 0 and hi mod 32 /= 0 and hi mod 32 /= 1 and hi mod 32 /= 31;
                for f3 in 0 to 7 loop
                    instr(31 downto 20) <= std_logic_vector(to_unsigned(hi, 12));
                    instr(14 downto 12) <= std_logic_vector(to_unsigned(f3, 3));
                    if imm = 1 then
                        instr(6 downto 0) <= OP_IMM;
                    else
                        instr(6 downto 0) <= OP;
                    end if;
                    wait for 1 ns;

                    -- Find the features that allow this encoding
                    any_of := (others => '0');
                    for r in LEGAL'range loop
                        if LEGAL(r).opcode = instr(6 downto 0) and
                           std_match(LEGAL(r).hi, instr(31 downto 20)) and
                           std_match(LEGAL(r).funct3, instr(14 downto 12)) then
                            any_of := any_of or LEGAL(r).any_of;
                        end if;
                    end loop;

                    -- Compare with what each decoder says
                    wrong := 0;
                    for n in trap'range loop
                        legal_here := (any_of and ("1" & std_logic_vector(to_unsigned(n, 8)))) /= "000000000";
                        if (trap(n) = '0') /= legal_here then
                            if wrong = 0 then first := n; end if;
                            wrong := wrong + 1;
                        end if;
                    end loop;
                    if wrong /= 0 then
                        wrong_encodings := wrong_encodings + 1;
                        report "0x" & to_hstring(instr) & " wrong in " & integer'image(wrong) &
                               " feature sets, first " & to_string(std_logic_vector(to_unsigned(first, 8))) &
                               ", where trap = " & std_logic'image(trap(first)) severity note;
                    end if;
                end loop;
            end loop;
        end loop;
        assert wrong_encodings = 0
            report integer'image(wrong_encodings) & " encodings are wrongly accepted or trapped" severity failure;
        report "every OP and OP-IMM encoding traps exactly when its feature is off";
        wait;
    end process;
end architecture;
