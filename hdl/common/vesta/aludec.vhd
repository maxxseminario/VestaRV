-- VestaRV: ALU control decoder
-- Turns the ALU_op class plus funct3 and funct7 bit 5 into the ALU operation code.
library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity aludec is
    port (
        opb5        : in  std_logic;
        funct3      : in  std_logic_vector(2 downto 0);
        funct7b5    : in  std_logic;
        ALU_op      : in  std_logic_vector(1 downto 0);
        ALU_control : out std_logic_vector(4 downto 0)
    );
end entity aludec;

architecture behave of aludec is
begin
    process(opb5, funct3, funct7b5, ALU_op)
    begin
        case ALU_op is
            when "00" => ALU_control <= "00000";
            when "01" =>
                case funct3(2 downto 1) is
                    when BEQ_TOP_FN3    => ALU_control <= "00001";
                    when BCOMP_TOP_FN3  => ALU_control <= "00101";
                    when BCOMPU_TOP_FN3 => ALU_control <= "01001";
                    when others         => null;
                end case;
            when "11" => ALU_control <= "01010";
            when others =>
                case funct3 is
                    when ADD_FN3 =>
                        if (funct7b5 and opb5) = '1' then
                            ALU_control <= "00001";
                        else
                            ALU_control <= "00000";
                        end if;
                    when SLL_FN3  => ALU_control <= "00110";
                    when SLT_FN3  => ALU_control <= "00101";
                    when SLTU_FN3 => ALU_control <= "01001";
                    when XOR_FN3  => ALU_control <= "00100";
                    when SRL_FN3 =>
                        if funct7b5 = '1' then
                            ALU_control <= "01000";
                        else
                            ALU_control <= "00111";
                        end if;
                    when OR_FN3  => ALU_control <= "00011";
                    when AND_FN3 => ALU_control <= "00010";
                    when others  => null;
                end case;
        end case;
    end process;
end behave;
