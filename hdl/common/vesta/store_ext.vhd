-- VestaRV: store-data replication
-- Copies the stored byte or halfword into every lane, so the write enables alone select what reaches memory.
library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

entity store_ext is
    port (
        funct3        : in  std_logic_vector(2 downto 0);
        read_data     : in  std_logic_vector(XLEN-1 downto 0);
        extended_data : out std_logic_vector(XLEN-1 downto 0)
    );
end entity store_ext;

architecture Behavioral of store_ext is
    signal byte_data : std_logic_vector(7 downto 0);
    signal half_data : std_logic_vector(15 downto 0);
begin
    -- Low byte and halfword of the source
    byte_data <= read_data(7 downto 0);
    half_data <= read_data(15 downto 0);

    -- Replicated data for the store width
    with funct3 select
        extended_data <= byte_data & byte_data & byte_data & byte_data when "000",
                         half_data & half_data                         when "001",
                         read_data                                     when others;
end Behavioral;
