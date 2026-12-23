-- FPGA clock-buffer entities: ClkBufEn has a glitch-free enable, ClkBuf is plain.
-- The architectures are in ClockPrimitives_generic.vhd and ClockPrimitives_xilinx.vhd; a file list takes exactly one.

library ieee;
use ieee.std_logic_1164.all;

-- Clock buffer with enable
entity ClkBufEn is
    port (
        ClkIn  : in  std_logic;
        En     : in  std_logic;
        ClkOut : out std_logic
    );
end ClkBufEn;

library ieee;
use ieee.std_logic_1164.all;

-- Plain clock buffer
entity ClkBuf is
    port (
        ClkIn  : in  std_logic;
        ClkOut : out std_logic
    );
end ClkBuf;
