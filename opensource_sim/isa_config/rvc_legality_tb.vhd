-- VestaRV: legality test of the compressed instructions
-- Compares every 16-bit encoding with the RISC-V specification, for every set of features
-- Reserved and custom encodings must trap, hints must not
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity rvc_legality_tb is
end entity;

architecture sim of rvc_legality_tb is
    -- === Constants and types ===
    -- What the specification says about an encoding
    type class_t is (LEGAL, HINT, CUSTOM, RESERVED);
    type class_count_t is array (class_t) of natural;

    -- One bit per feature; an encoding needs all the features in its set
    subtype set_t is std_logic_vector(6 downto 0);
    constant BASE  : set_t := "0000000";
    constant ZCB   : set_t := "0000001";
    constant ZCMOP : set_t := "0000010";
    constant ZCMP  : set_t := "0000100";
    constant ZCMT  : set_t := "0001000";
    constant MUL   : set_t := "0010000";
    constant ZBB   : set_t := "0100000";

    -- One encoding pattern
    type row_t is record
        bits  : std_logic_vector(15 downto 0);
        class : class_t;
        needs : set_t;
    end record;
    type table_t is array (natural range <>) of row_t;

    -- The first row that matches decides; an encoding with no row is reserved
    constant ENCODINGS : table_t := (
        -- Quadrant 0: c.addi4spn, reserved with a zero immediate, c.lw and c.sw
        ("00000000000---00", RESERVED, BASE),
        ("000-----------00", LEGAL, BASE),
        ("010-----------00", LEGAL, BASE),
        ("110-----------00", LEGAL, BASE),

        -- Zcb: c.lbu, c.lhu and c.lh, c.sb, c.sh
        ("100000--------00", LEGAL, ZCB),
        ("100001--------00", LEGAL, ZCB),
        ("100010--------00", LEGAL, ZCB),
        ("100011---0----00", LEGAL, ZCB),

        -- Quadrant 1: c.nop and c.addi, hints when the immediate says so
        ("0000000000000001", LEGAL, BASE),
        ("000-00000-----01", HINT, BASE),
        ("0000-----0000001", HINT, BASE),
        ("000-----------01", LEGAL, BASE),

        -- c.jal, and c.li with a hint for x0
        ("001-----------01", LEGAL, BASE),
        ("010-00000-----01", HINT, BASE),
        ("010-----------01", LEGAL, BASE),

        -- Zcmop: c.mop.1 to c.mop.15
        ("01100---10000001", LEGAL, ZCMOP),

        -- c.lui and c.addi16sp, reserved with a zero immediate, with a hint for x0
        ("0110-----0000001", RESERVED, BASE),
        ("011-00000-----01", HINT, BASE),
        ("011-----------01", LEGAL, BASE),

        -- c.srli and c.srai, custom with shamt[5] set, hint with a zero shamt
        ("10010---------01", CUSTOM, BASE),
        ("10000----0000001", HINT, BASE),
        ("10000---------01", LEGAL, BASE),

        -- c.andi, then c.sub, c.xor, c.or and c.and
        ("100-10--------01", LEGAL, BASE),
        ("100011--------01", LEGAL, BASE),

        -- c.mul, c.zext.b, c.sext.b, c.zext.h, c.sext.h and c.not, in this order
        ("100111---10---01", LEGAL, ZCB or MUL),
        ("100111---1100001", LEGAL, ZCB),
        ("100111---1100101", LEGAL, ZCB or ZBB),
        ("100111---1101001", LEGAL, ZCB or ZBB),
        ("100111---1101101", LEGAL, ZCB or ZBB),
        ("100111---1110101", LEGAL, ZCB),

        -- c.j, then c.beqz and c.bnez
        ("101-----------01", LEGAL, BASE),
        ("11------------01", LEGAL, BASE),

        -- Quadrant 2: c.slli, custom with shamt[5] set, hint with a zero shamt or x0
        ("0001----------10", CUSTOM, BASE),
        ("0000-----0000010", HINT, BASE),
        ("000000000-----10", HINT, BASE),
        ("0000----------10", LEGAL, BASE),

        -- c.lwsp, reserved with x0, and c.swsp
        ("010-00000-----10", RESERVED, BASE),
        ("010-----------10", LEGAL, BASE),
        ("110-----------10", LEGAL, BASE),

        -- c.jr, reserved with x0
        ("1000000000000010", RESERVED, BASE),
        ("1000-----0000010", LEGAL, BASE),

        -- c.mv, c.jalr and c.add, with a hint for x0
        ("100-00000-----10", HINT, BASE),
        ("100-----------10", LEGAL, BASE),

        -- Zcmt: cm.jt and cm.jalt
        ("101000--------10", LEGAL, ZCMT),

        -- Zcmp: cm.mvsa01 with two different registers, then cm.mva01s
        ("101011---01---10", LEGAL, ZCMP),
        ("101011---11---10", LEGAL, ZCMP),

        -- Zcmp: cm.push, cm.pop, cm.popretz and cm.popret, by register list
        ("10111--001----10", LEGAL, ZCMP),
        ("10111--01-----10", LEGAL, ZCMP)
    );

    -- === Functions ===
    -- Feature switches for one bit pattern
    function features(n : natural) return isa_t is
        constant s : set_t := std_logic_vector(to_unsigned(n, set_t'length));
    begin
        return (
            compressed => true,
            trapcsr    => true,
            zcb        => s(0) = '1',
            zimop      => s(1) = '1',
            zcmp       => s(2) = '1',
            zcmt       => s(3) = '1',
            mul        => s(4) = '1',
            bitmanip   => s(5) = '1',
            zbkb       => s(6) = '1',
            others     => true);
    end function;

    -- The specification's row for an encoding
    function lookup(c : std_logic_vector(15 downto 0)) return row_t is
    begin
        -- c.ebreak, and cm.mvsa01 with one register twice, which the table cannot tell apart
        if c = x"9002" then
            return (c, LEGAL, BASE);
        elsif std_match(c, "101011---01---10") and c(9 downto 7) = c(4 downto 2) then
            return (c, RESERVED, BASE);
        end if;
        for r in ENCODINGS'range loop
            if std_match(c, ENCODINGS(r).bits) then
                return ENCODINGS(r);
            end if;
        end loop;
        return (c, RESERVED, BASE);
    end function;

    -- === Signals ===
    -- Instruction under test, and the answer of each decoder pair
    signal instr      : std_logic_vector(31 downto 0) := x"00000001";
    signal trap       : std_logic_vector(0 to 127);
    signal compressed : std_logic_vector(0 to 127);
begin
    -- === Decoders under test ===
    -- One pair of decoders for each set of features
    gen_dut: for n in trap'range generate
        signal decoded : std_logic_vector(31 downto 0);
        signal rs2_0   : std_logic;
    begin
        rs2_0 <= bool2sl(decoded(24 downto 20) = "00000");

        -- Expands a compressed instruction
        c_dec_inst: entity work.c_dec
            generic map (isa => features(n))
            port map (
                resetn        => '1',
                instr_in      => instr,
                instr_out     => decoded,
                is_compressed => compressed(n)
            );

        -- Decodes the result
        maindec_inst: entity work.maindec
            generic map (isa => features(n))
            port map (
                resetn   => '1',
                op       => decoded(6 downto 0),
                funct3   => decoded(14 downto 12),
                funct7   => decoded(31 downto 25),
                imm12    => decoded(31 downto 20),
                mask     => "00",
                rs2_zero => rs2_0,
                trap     => trap(n)
            );
    end generate;

    -- === Test sequence ===
    -- Tries every encoding on all decoders
    main_proc: process
        variable c               : std_logic_vector(15 downto 0);
        variable row             : row_t;
        variable class_here      : class_t;
        variable wrong           : natural;
        variable first           : natural;
        variable wrong_encodings : natural := 0;
        variable seen            : class_count_t := (others => 0);
    begin
        for i in 0 to 65535 loop
            next when i mod 4 = 3;
            c     := std_logic_vector(to_unsigned(i, 16));
            instr <= x"FFFF" & c;
            wait for 1 ns;
            row   := lookup(c);

            -- Compare with what each decoder says
            wrong := 0;
            for n in trap'range loop
                class_here := row.class;
                if (row.needs and not std_logic_vector(to_unsigned(n, set_t'length))) /= BASE then
                    class_here := RESERVED;
                end if;
                seen(class_here) := seen(class_here) + 1;
                if trap(n) /= bool2sl(class_here = RESERVED or class_here = CUSTOM) or compressed(n) /= '1' then
                    if wrong = 0 then first := n; end if;
                    wrong := wrong + 1;
                end if;
            end loop;
            if wrong /= 0 then
                wrong_encodings := wrong_encodings + 1;
                report "0x" & to_hstring(c) & " (" & class_t'image(row.class) & ") wrong in " & integer'image(wrong) &
                       " feature sets, first " & to_string(std_logic_vector(to_unsigned(first, set_t'length))) &
                       ", where trap = " & std_logic'image(trap(first)) severity note;
            end if;
        end loop;

        -- Every class must have been tried
        for k in class_t loop
            assert seen(k) /= 0 report "no " & class_t'image(k) & " encoding was tried" severity failure;
        end loop;
        assert wrong_encodings = 0
            report integer'image(wrong_encodings) & " encodings are wrongly accepted or trapped" severity failure;
        report "every compressed encoding traps exactly when it is reserved or custom";
        wait;
    end process;
end architecture;
