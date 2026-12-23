-- VestaRV: 32-entry architectural register file, shadow-bank IRQ variant
-- Two asynchronous read ports, one synchronous write port, and a side channel that reads and writes the stack pointer
-- (x2) directly.
library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity regfile is
    port (
        clk      : in  std_logic;
        resetn   : in  std_logic;
        we3      : in  std_logic;
        a1       : in  std_logic_vector(4 downto 0);
        a2       : in  std_logic_vector(4 downto 0);
        a3       : in  std_logic_vector(4 downto 0);
        wd3      : in  std_logic_vector(XLEN-1 downto 0);
        rd1      : out std_logic_vector(XLEN-1 downto 0);
        rd2      : out std_logic_vector(XLEN-1 downto 0);

        -- Stack pointer side channel
        sp_in    : in  std_logic_vector(XLEN-1 downto 0);
        sp_out   : out std_logic_vector(XLEN-1 downto 0);
        sp_write : in  std_logic;

        -- Register a0, brought out
        a0       : out std_logic_vector(XLEN-1 downto 0)
    );
end entity regfile;

architecture behav of regfile is
    type reg_array is array (0 to 31) of std_logic_vector(XLEN-1 downto 0);
    signal registers : reg_array;
begin
    -- Writes rd and the stack pointer
    reg_wr: process(clk, resetn)
    begin
        if resetn = '0' then
            registers <= (others => (others => '0'));
        elsif rising_edge(clk) then
            if we3 = '1' and a3 /= "00000" then
                registers(0) <= (others => '0');
                registers(slv2uint(a3)) <= wd3;
            end if;
            if sp_write = '1' then
                registers(2) <= sp_in;
            end if;
        end if;
    end process;

    -- Read ports and fixed register outputs
    rd1    <= registers(slv2uint(a1));
    rd2    <= registers(slv2uint(a2));
    sp_out <= registers(2);
    a0     <= registers(10);
end architecture behav;
