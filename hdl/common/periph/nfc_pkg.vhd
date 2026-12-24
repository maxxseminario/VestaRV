-- VestaRV: byte array type and byte functions shared by the parts of the NFC controller

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;

package nfc_pkg is

    -- Received frame, payload and reply buffers
    type nfc_bytes_t is array (natural range <>) of std_logic_vector(7 downto 0);

    -- Adds one byte to the Type A checksum
    function crc_a_byte(
        crc_in : std_logic_vector(15 downto 0);
        b      : std_logic_vector(7 downto 0)) return std_logic_vector;

    -- Byte with its odd parity bit
    function with_parity(b : std_logic_vector(7 downto 0)) return std_logic_vector;

end package nfc_pkg;

package body nfc_pkg is

    -- Adds one byte to the Type A checksum
    function crc_a_byte(
        crc_in : std_logic_vector(15 downto 0);
        b      : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable c : std_logic_vector(15 downto 0);
    begin
        c := crc_in;
        c(7 downto 0) := c(7 downto 0) xor b;
        for i in 0 to 7 loop
            if c(0) = '1' then
                c := ('0' & c(15 downto 1)) xor x"8408";
            else
                c := '0' & c(15 downto 1);
            end if;
        end loop;
        return c;
    end function;

    -- Byte with its odd parity bit
    function with_parity(b : std_logic_vector(7 downto 0)) return std_logic_vector is
    begin
        return odd_parity(b) & b;
    end function;

end package body nfc_pkg;
