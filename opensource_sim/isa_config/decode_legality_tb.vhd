-- Legality sweep of the OP and OP-IMM opcodes against a table from the specifications
-- Any encoding not listed must trap, for every combination of features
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

    -- One bit per feature; a row is legal when any feature of its set is on
    subtype set_t is std_logic_vector(8 downto 0);
    constant ANY    : set_t := "100000000";
    constant MUL    : set_t := "000000001";
    constant DIV    : set_t := "000000010";
    constant ZB     : set_t := "000000100";
    constant ZICOND : set_t := "000001000";
    constant ZBKB   : set_t := "000010000";
    constant ZBKC   : set_t := "000100000";
    constant ZBKX   : set_t := "001000000";
    constant ZKN    : set_t := "010000000";

    -- One legal encoding and the features that allow it
    -- Field hi is funct7 and rs2, or imm12
    type row_t is record
        opcode : std_logic_vector(6 downto 0);
        hi     : std_logic_vector(11 downto 0);
        funct3 : std_logic_vector(2 downto 0);
        any_of : set_t;
    end record;
    type table_t is array (natural range <>) of row_t;

    -- === Legal encodings ===
    -- Base register instructions
    constant LEGAL : table_t := (
        (OP, "0000000-----", "---", ANY),
        (OP, "0100000-----", "000", ANY),
        (OP, "0100000-----", "101", ANY),

        -- Multiply and divide
        (OP, "0000001-----", "0--", MUL),
        (OP, "0000001-----", "1--", DIV),

        -- Address shift-and-add
        (OP, "0010000-----", "010", ZB),
        (OP, "0010000-----", "100", ZB),
        (OP, "0010000-----", "110", ZB),

        -- Logic with negate, and rotates
        (OP, "0100000-----", "111", ZB or ZBKB),
        (OP, "0100000-----", "110", ZB or ZBKB),
        (OP, "0100000-----", "100", ZB or ZBKB),
        (OP, "0110000-----", "001", ZB or ZBKB),
        (OP, "0110000-----", "101", ZB or ZBKB),

        -- Minimum, maximum and zero extension
        (OP, "0000101-----", "1--", ZB),
        (OP, "000010000000", "100", ZB),

        -- Carry-less multiply
        (OP, "0000101-----", "001", ZB or ZBKC),
        (OP, "0000101-----", "011", ZB or ZBKC),
        (OP, "0000101-----", "010", ZB),

        -- Single-bit instructions
        (OP, "0100100-----", "001", ZB),
        (OP, "0100100-----", "101", ZB),
        (OP, "0110100-----", "001", ZB),
        (OP, "0010100-----", "001", ZB),

        -- Conditional zero
        (OP, "0000111-----", "101", ZICOND),
        (OP, "0000111-----", "111", ZICOND),

        -- Pack
        (OP, "0000100-----", "100", ZBKB),
        (OP, "0000100-----", "111", ZBKB),

        -- Crossbar permutation
        (OP, "0010100-----", "010", ZBKX),
        (OP, "0010100-----", "100", ZBKX),

        -- AES
        (OP, "--10001-----", "000", ZKN),
        (OP, "--10011-----", "000", ZKN),
        (OP, "--10101-----", "000", ZKN),
        (OP, "--10111-----", "000", ZKN),

        -- SHA-512
        (OP, "010100------", "000", ZKN),
        (OP, "010101------", "000", ZKN),
        (OP, "010111------", "000", ZKN),

        -- Base immediate instructions
        (OP_IMM, "------------", "000", ANY),
        (OP_IMM, "------------", "01-", ANY),
        (OP_IMM, "------------", "100", ANY),
        (OP_IMM, "------------", "11-", ANY),
        (OP_IMM, "0000000-----", "001", ANY),
        (OP_IMM, "0000000-----", "101", ANY),
        (OP_IMM, "0100000-----", "101", ANY),

        -- Bit counts, sign extension and byte operations
        (OP_IMM, x"600", "001", ZB),
        (OP_IMM, x"601", "001", ZB),
        (OP_IMM, x"602", "001", ZB),
        (OP_IMM, x"604", "001", ZB),
        (OP_IMM, x"605", "001", ZB),
        (OP_IMM, x"287", "101", ZB),
        (OP_IMM, x"698", "101", ZB or ZBKB),

        -- Rotate and single-bit immediates
        (OP_IMM, "0110000-----", "101", ZB or ZBKB),
        (OP_IMM, "0100100-----", "001", ZB),
        (OP_IMM, "0100100-----", "101", ZB),
        (OP_IMM, "0110100-----", "001", ZB),
        (OP_IMM, "0010100-----", "001", ZB),

        -- Bit reversal in bytes and interleaving
        (OP_IMM, x"687", "101", ZBKB),
        (OP_IMM, x"08F", "001", ZBKB),
        (OP_IMM, x"08F", "101", ZBKB),

        -- SHA-256
        (OP_IMM, "0001000000--", "001", ZKN)
    );

    -- === Signals and helper ===
    -- Instruction under test and the trap of each decoder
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
    -- Zero check of rs2, an input of the decoder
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
    main_proc: process
        variable any_of          : set_t;
        variable legal_here      : boolean;
        variable wrong           : natural := 0;
        variable wrong_encodings : natural := 0;
        variable first           : natural;
    begin
        for imm in 0 to 1 loop
            for hi in 0 to 4095 loop
                -- Three values of rs2 are enough for register encodings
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
                        if trap(n) /= bool2sl(not legal_here) then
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
