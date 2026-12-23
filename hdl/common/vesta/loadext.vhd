-- VestaRV: load-data alignment and extension
-- Selects the addressed byte or halfword and extends it per funct3.
library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity loadext is
    port (
        clk           : in  std_logic;
        funct3        : in  std_logic_vector(2 downto 0);
        mask          : in  std_logic_vector(1 downto 0);
        read_data     : in  std_logic_vector(XLEN-1 downto 0);
        extended_data : out std_logic_vector(XLEN-1 downto 0)
    );
end entity loadext;

architecture Behavioral of loadext is
    signal byte_data    : std_logic_vector(7 downto 0);
    signal half_data    : std_logic_vector(15 downto 0);
    signal mask_latched : std_logic_vector(1 downto 0);
begin
    -- The data returns one cycle after its address.
    latch_mask: process(clk)
    begin
        if rising_edge(clk) then
            mask_latched <= mask;
        end if;
    end process;

    -- Addressed byte and halfword
    with mask_latched select
        byte_data <= read_data(7 downto 0)   when "00",
                     read_data(15 downto 8)  when "01",
                     read_data(23 downto 16) when "10",
                     read_data(31 downto 24) when "11",
                     (others => '0')         when others;

    half_data <= read_data(15 downto 0) when mask_latched(1) = '0' else read_data(31 downto 16);

    -- Sign or zero extension
    with funct3 select
        extended_data <= (XLEN-1 downto 8 => byte_data(7)) & byte_data    when "000",
                         (XLEN-1 downto 16 => half_data(15)) & half_data  when "001",
                         (XLEN-1 downto 8 => '0') & byte_data             when "100",
                         (XLEN-1 downto 16 => '0') & half_data            when "101",
                         read_data                                        when others;
end Behavioral;
