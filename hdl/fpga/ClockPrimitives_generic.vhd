-- Vendor-neutral architectures for ClkBufEn and ClkBuf, for GHDL and non-Xilinx flows.
-- A file list takes this file or ClockPrimitives_xilinx.vhd, never both.

library ieee;
use ieee.std_logic_1164.all;

architecture inferred of ClkBufEn is
    signal EnReg : std_logic := '0';
begin
    -- Latches the enable while the clock is low
    en_latch_proc: process (ClkIn, En)
    begin
        if ClkIn = '0' then
            EnReg <= En;
        end if;
    end process;

    -- Gated clock
    ClkOut <= EnReg and ClkIn;
end inferred;

library ieee;
use ieee.std_logic_1164.all;

architecture inferred of ClkBuf is
begin
    ClkOut <= ClkIn;
end inferred;
