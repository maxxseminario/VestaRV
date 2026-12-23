-- VestaRV: branch-condition evaluator
-- The ALU subtracts for beq/bne and runs slt/sltu for the rest, so every condition is Zero or its inverse.
library ieee;
use ieee.std_logic_1164.all;

entity branch_valid is
    port (
        Zero           : in  std_logic;
        funct3         : in  std_logic_vector(2 downto 0);
        brnch_cond_met : out std_logic
    );
end entity branch_valid;

architecture behave of branch_valid is
begin
    -- Decides whether the branch is taken
    with funct3 select
        brnch_cond_met <= Zero     when "000" | "101" | "111",
                          not Zero when "001" | "100" | "110",
                          '0'      when others;
end behave;
