-- Xilinx 7-series architectures for ClkBufEn and ClkBuf; the local components avoid needing the unisim library.
-- A file list takes this file or ClockPrimitives_generic.vhd, never both.

library ieee;
use ieee.std_logic_1164.all;

architecture xilinx of ClkBufEn is
    -- Vendor clock buffer with enable
    component BUFGCE
        port (
            O  : out std_ulogic;
            CE : in  std_ulogic;
            I  : in  std_ulogic
        );
    end component;
begin
    -- Buffers the clock while enabled
    buf : BUFGCE
        port map (
            O  => ClkOut,
            CE => En,
            I  => ClkIn
        );
end xilinx;

library ieee;
use ieee.std_logic_1164.all;

architecture xilinx of ClkBuf is
    -- Vendor clock buffer
    component BUFG
        port (
            O : out std_ulogic;
            I : in  std_ulogic
        );
    end component;
begin
    -- Buffers the clock
    buf : BUFG
        port map (
            O => ClkOut,
            I => ClkIn
        );
end xilinx;
