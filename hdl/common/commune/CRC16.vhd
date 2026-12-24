-- Combinational one-byte CRC16 step from CrcOld to CrcOut; the caller holds the running value.

library ieee;
use ieee.std_logic_1164.all;

entity CRC16 is
    generic (
        POLYNOMIAL : std_logic_vector(15 downto 0) := X"C857"
    );
    port (
        DataIn : in  std_logic_vector(7 downto 0);
        CrcOld : in  std_logic_vector(15 downto 0);
        CrcOut : out std_logic_vector(15 downto 0)
    );
end CRC16;

architecture behavioral of CRC16 is
begin
    -- CRC step for one byte
    crc_step_proc: process (CrcOld, DataIn)
        variable LFSR : std_logic_vector(15 downto 0);
    begin
        LFSR := (CrcOld(15 downto 8) xor DataIn) & CrcOld(7 downto 0);

        -- Shift and feedback for each bit
        for i in 0 to 7 loop
            if LFSR(15) = '1' then
                LFSR := (LFSR(14 downto 0) & '0') xor POLYNOMIAL;
            else
                LFSR := LFSR(14 downto 0) & '0';
            end if;
        end loop;

        CrcOut <= LFSR;
    end process;
end behavioral;
