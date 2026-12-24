-- VestaRV: compressed-instruction decoder
-- Expands a 16-bit RVC, Zcb, Zimop, Zcmp or Zcmt encoding into its 32-bit equivalent; reserved ones become an illegal
-- instruction.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity c_dec is
    generic (
        isa : isa_t
    );
    port (
        resetn        : in  std_logic;
        instr_in      : in  std_logic_vector(ILEN-1 downto 0);
        instr_out     : out std_logic_vector(ILEN-1 downto 0);
        is_compressed : out std_logic
    );
end entity c_dec;

architecture rtl of c_dec is
    -- === Constants ===
    -- Common field values
    constant BASE_FN7 : std_logic_vector(6 downto 0) := "0000000";
    constant ALT_FN7  : std_logic_vector(6 downto 0) := "0100000";
    constant X0       : std_logic_vector(4 downto 0) := "00000";
    constant RA       : std_logic_vector(4 downto 0) := "00001";
    constant SP       : std_logic_vector(4 downto 0) := "00010";
    constant ILLEGAL  : std_logic_vector(ILEN-1 downto 0) := (others => '0');

    -- === Instruction builders ===
    -- Builds an R-type instruction
    function r_type(
        fn7  : std_logic_vector(6 downto 0);
        src2 : std_logic_vector(4 downto 0);
        src1 : std_logic_vector(4 downto 0);
        fn3  : std_logic_vector(2 downto 0);
        dest : std_logic_vector(4 downto 0)) return std_logic_vector is
    begin
        return fn7 & src2 & src1 & fn3 & dest & R_OPCODE;
    end function;

    -- Builds an I-type instruction
    function i_type(
        imm12  : std_logic_vector(11 downto 0);
        src1   : std_logic_vector(4 downto 0);
        fn3    : std_logic_vector(2 downto 0);
        dest   : std_logic_vector(4 downto 0);
        opcode : std_logic_vector(6 downto 0)) return std_logic_vector is
    begin
        return imm12 & src1 & fn3 & dest & opcode;
    end function;

    -- Builds an S-type instruction
    function s_type(
        imm12 : std_logic_vector(11 downto 0);
        src2  : std_logic_vector(4 downto 0);
        src1  : std_logic_vector(4 downto 0);
        fn3   : std_logic_vector(2 downto 0)) return std_logic_vector is
    begin
        return imm12(11 downto 5) & src2 & src1 & fn3 & imm12(4 downto 0) & S_OPCODE;
    end function;

    -- Builds a B-type instruction that compares with x0
    function b_type(
        imm13 : std_logic_vector(12 downto 0);
        src1  : std_logic_vector(4 downto 0);
        fn3   : std_logic_vector(2 downto 0)) return std_logic_vector is
    begin
        return imm13(12) & imm13(10 downto 5) & X0 & src1 & fn3 & imm13(4 downto 1) & imm13(11) & B_OPCODE;
    end function;

    -- Builds a J-type instruction
    function j_type(
        imm21 : std_logic_vector(20 downto 0);
        dest  : std_logic_vector(4 downto 0)) return std_logic_vector is
    begin
        return imm21(20) & imm21(10 downto 1) & imm21(11) & imm21(19 downto 12) & dest & J_OPCODE;
    end function;

    -- Wraps a Zcmp or Zcmt encoding for the core's sequencer
    function zcm(
        sub : std_logic_vector(2 downto 0);
        c   : std_logic_vector(15 downto 0)) return std_logic_vector is
    begin
        return c & '0' & sub & X0 & ZCM_SENTINEL_OP;
    end function;

    -- === Extension decoders ===
    -- Zcb byte and halfword loads and stores
    function zcb_load_store(c : std_logic_vector(15 downto 0)) return std_logic_vector is
        constant rs1_p : std_logic_vector(4 downto 0) := "01" & c(9 downto 7);
        constant rd_p  : std_logic_vector(4 downto 0) := "01" & c(4 downto 2);
    begin
        case c(12 downto 10) is
            when "000" =>
                return i_type("0000000000" & c(5) & c(6), rs1_p, "100", rd_p, I_LOAD_OPCODE);
            when "001" =>
                if c(6) = '0' then
                    return i_type("0000000000" & c(5) & '0', rs1_p, "101", rd_p, I_LOAD_OPCODE);
                end if;
                return i_type("0000000000" & c(5) & '0', rs1_p, "001", rd_p, I_LOAD_OPCODE);
            when "010" =>
                return s_type("0000000000" & c(5) & c(6), rd_p, rs1_p, "000");
            when "011" =>
                if c(6) = '0' then
                    return s_type("0000000000" & c(5) & '0', rd_p, rs1_p, "001");
                end if;
            when others =>
                null;
        end case;
        return ILLEGAL;
    end function;

    -- Zcb multiply, sign and zero extension, and not
    function zcb_alu(c : std_logic_vector(15 downto 0)) return std_logic_vector is
        constant rs1_p : std_logic_vector(4 downto 0) := "01" & c(9 downto 7);
        constant rd_p  : std_logic_vector(4 downto 0) := "01" & c(4 downto 2);
    begin
        if c(12) & c(6 downto 5) = "110" then
            return r_type(MULT_FN7, rd_p, rs1_p, MUL_FN3, rs1_p);
        elsif c(12) & c(6 downto 5) = "111" then
            case c(4 downto 2) is
                when "000"  => return i_type(x"0FF", rs1_p, AND_FN3, rs1_p, I_ARITH_OPCODE);
                when "001"  => return i_type(SEXT_B_IMM12, rs1_p, "001", rs1_p, I_ARITH_OPCODE);
                when "010"  =>
                    if isa.bitmanip then
                        return r_type(ZEXT_FN7, X0, rs1_p, "100", rs1_p);
                    end if;
                when "011"  => return i_type(SEXT_H_IMM12, rs1_p, "001", rs1_p, I_ARITH_OPCODE);
                when "101"  => return i_type(x"FFF", rs1_p, XOR_FN3, rs1_p, I_ARITH_OPCODE);
                when others => null;
            end case;
        end if;
        return ILLEGAL;
    end function;

    -- Zcmp push, pop and register-pair moves
    function zcmp_expand(c : std_logic_vector(15 downto 0)) return std_logic_vector is
    begin
        if c(12 downto 10) = "011" then
            case c(6 downto 5) is
                when "01"   =>
                    if c(9 downto 7) /= c(4 downto 2) then
                        return zcm(ZCM_SUB_MVSA01, c);
                    end if;
                when "11"   => return zcm(ZCM_SUB_MVA01S, c);
                when others => null;
            end case;
        elsif c(12 downto 11) = "11" and c(8) = '0' and unsigned(c(7 downto 4)) >= 4 then
            case c(10 downto 9) is
                when "00"   => return zcm(ZCM_SUB_PUSH, c);
                when "01"   => return zcm(ZCM_SUB_POP, c);
                when "10"   => return zcm(ZCM_SUB_POPRETZ, c);
                when others => return zcm(ZCM_SUB_POPRET, c);
            end case;
        end if;
        return ILLEGAL;
    end function;
begin
    -- === Decoder ===
    -- Expands the instruction by quadrant and funct3
    decompress_proc: process(instr_in, resetn)
        variable c        : std_logic_vector(15 downto 0);
        variable key      : std_logic_vector(4 downto 0);
        variable rd       : std_logic_vector(4 downto 0);
        variable rs2      : std_logic_vector(4 downto 0);
        variable rd_p     : std_logic_vector(4 downto 0);
        variable rs1_p    : std_logic_vector(4 downto 0);
        variable imm_ci   : std_logic_vector(11 downto 0);
        variable imm_4spn : std_logic_vector(11 downto 0);
        variable imm_16sp : std_logic_vector(11 downto 0);
        variable imm_lsw  : std_logic_vector(11 downto 0);
        variable imm_cj   : std_logic_vector(20 downto 0);
        variable imm_cb   : std_logic_vector(12 downto 0);
        variable dec      : std_logic_vector(ILEN-1 downto 0);
    begin
        -- Fields of the compressed encoding
        c     := instr_in(15 downto 0);
        key   := c(1 downto 0) & c(15 downto 13);
        rd    := c(11 downto 7);
        rs2   := c(6 downto 2);
        rs1_p := "01" & c(9 downto 7);
        rd_p  := "01" & c(4 downto 2);

        -- Immediates of each compressed format
        imm_ci   := (11 downto 5 => c(12)) & c(6 downto 2);
        imm_4spn := "00" & c(10 downto 7) & c(12 downto 11) & c(5) & c(6) & "00";
        imm_16sp := (11 downto 9 => c(12)) & c(4 downto 3) & c(5) & c(2) & c(6) & "0000";
        imm_lsw  := "00000" & c(5) & c(12 downto 10) & c(6) & "00";
        imm_cj   := (20 downto 11 => c(12)) & c(8) & c(10 downto 9) & c(6) & c(7) & c(2) & c(11) &
                    c(5 downto 3) & '0';
        imm_cb   := (12 downto 8 => c(12)) & c(6 downto 5) & c(2) & c(11 downto 10) & c(4 downto 3) & '0';

        -- Anything not decoded below stays illegal
        dec := ILLEGAL;
        case key is
            -- Quadrant 0: stack address, loads and stores
            when "00000" =>
                if unsigned(imm_4spn) /= 0 then
                    dec := i_type(imm_4spn, SP, ADD_FN3, rd_p, I_ARITH_OPCODE);
                end if;
            when "00010" =>
                dec := i_type(imm_lsw, rs1_p, "010", rd_p, I_LOAD_OPCODE);
            when "00110" =>
                dec := s_type(imm_lsw, rd_p, rs1_p, "010");
            when "00100" =>
                if isa.zcb then
                    dec := zcb_load_store(c);
                end if;

            -- Quadrant 1: immediates, arithmetic, jumps and branches
            when "01000" =>
                dec := i_type(imm_ci, rd, ADD_FN3, rd, I_ARITH_OPCODE);
            when "01001" =>
                dec := j_type(imm_cj, RA);
            when "01010" =>
                dec := i_type(imm_ci, X0, ADD_FN3, rd, I_ARITH_OPCODE);
            when "01011" =>
                if rd = SP then
                    if unsigned(imm_16sp) /= 0 then
                        dec := i_type(imm_16sp, SP, ADD_FN3, SP, I_ARITH_OPCODE);
                    end if;
                elsif unsigned(imm_ci) /= 0 then
                    dec := (31 downto 17 => c(12)) & c(6 downto 2) & rd & U_LUI_OPCODE;
                elsif isa.zimop and c(11) = '0' and c(7) = '1' then
                    dec := x"00000013";
                end if;
            when "01100" =>
                -- Shifts keep shamt[5], which the main decoder traps
                case c(11 downto 10) is
                    when "00" =>
                        dec := i_type(BASE_FN7(6 downto 1) & c(12) & rs2, rs1_p, SRL_FN3, rs1_p, I_ARITH_OPCODE);
                    when "01" =>
                        dec := i_type(ALT_FN7(6 downto 1) & c(12) & rs2, rs1_p, SRL_FN3, rs1_p, I_ARITH_OPCODE);
                    when "10" =>
                        dec := i_type(imm_ci, rs1_p, AND_FN3, rs1_p, I_ARITH_OPCODE);
                    when others =>
                        case c(12) & c(6 downto 5) is
                            when "000" =>
                                dec := r_type(ALT_FN7, rd_p, rs1_p, ADD_FN3, rs1_p);
                            when "001" =>
                                dec := r_type(BASE_FN7, rd_p, rs1_p, XOR_FN3, rs1_p);
                            when "010" =>
                                dec := r_type(BASE_FN7, rd_p, rs1_p, OR_FN3, rs1_p);
                            when "011" =>
                                dec := r_type(BASE_FN7, rd_p, rs1_p, AND_FN3, rs1_p);
                            when others =>
                                if isa.zcb then
                                    dec := zcb_alu(c);
                                end if;
                        end case;
                end case;
            when "01101" =>
                dec := j_type(imm_cj, X0);
            when "01110" =>
                dec := b_type(imm_cb, rs1_p, "000");
            when "01111" =>
                dec := b_type(imm_cb, rs1_p, "001");

            -- Quadrant 2: shift, stack loads and stores, moves and register jumps
            when "10000" =>
                dec := i_type(BASE_FN7(6 downto 1) & c(12) & rs2, rd, SLL_FN3, rd, I_ARITH_OPCODE);
            when "10010" =>
                if rd /= X0 then
                    dec := i_type("0000" & c(3 downto 2) & c(12) & c(6 downto 4) & "00", SP, "010", rd, I_LOAD_OPCODE);
                end if;
            when "10100" =>
                if rs2 /= X0 then
                    if c(12) = '0' then
                        dec := r_type(BASE_FN7, rs2, X0, ADD_FN3, rd);
                    else
                        dec := r_type(BASE_FN7, rs2, rd, ADD_FN3, rd);
                    end if;
                elsif rd /= X0 then
                    dec := i_type(x"000", rd, "000", "0000" & c(12), I_JALR_OPCODE);
                elsif c(12) = '1' then
                    dec := x"00100073";
                end if;
            when "10101" =>
                if isa.zcmt and c(12 downto 10) = "000" then
                    dec := zcm(ZCM_SUB_TABJUMP, c);
                elsif isa.zcmp then
                    dec := zcmp_expand(c);
                end if;
            when "10110" =>
                dec := s_type("0000" & c(8 downto 7) & c(12 downto 9) & "00", rs2, SP, "010");
            when others =>
                null;
        end case;

        -- Full-size instructions pass through unchanged
        if resetn = '0' then
            instr_out     <= (others => '0');
            is_compressed <= '0';
        elsif c(1 downto 0) /= "11" then
            instr_out     <= dec;
            is_compressed <= '1';
        else
            instr_out     <= instr_in;
            is_compressed <= '0';
        end if;
    end process;
end rtl;
