-- Isolation clamps: each output of a switchable hart passes while the hart is on, and is held at 0 while iso_en of that
-- hart is 1. The values equal those of a hart in reset.
-- Combinational and always on: it belongs to the always-on logic, not to the power domain of a hart.
-- Harts are 1 to NHARTS-1. Hart 0 is never switched off, so it has no bits here. All vectors have one field per hart,
-- at the same position as on the shared bus.

library ieee;
use ieee.std_logic_1164.all;

entity tile_isolation is
    generic (
        NHARTS : positive := 5;
        SH_AW  : positive := 16
    );
    port (
        -- Isolation enable of each hart
        iso_en         : in  std_logic_vector(NHARTS-1 downto 1);

        -- From the harts; an input that a chip does not use keeps its default
        tile_req       : in  std_logic_vector(NHARTS-1 downto 1);
        tile_we        : in  std_logic_vector(NHARTS*4-1 downto 4);
        tile_addr      : in  std_logic_vector(NHARTS*SH_AW-1 downto SH_AW);
        tile_wdata     : in  std_logic_vector(NHARTS*32-1 downto 32);
        tile_lrsc      : in  std_logic_vector(NHARTS*2-1 downto 2);
        tile_lock      : in  std_logic_vector(NHARTS-1 downto 1);
        tile_a0        : in  std_logic_vector(NHARTS*32-1 downto 32);
        tile_halted    : in  std_logic_vector(NHARTS-1 downto 1) := (others => '0');
        tile_tcm_rdata : in  std_logic_vector(NHARTS*32-1 downto 32) := (others => '0');
        tile_tcm_done  : in  std_logic_vector(NHARTS-1 downto 1) := (others => '0');

        -- To the always-on logic
        arb_req        : out std_logic_vector(NHARTS-1 downto 1);
        arb_we         : out std_logic_vector(NHARTS*4-1 downto 4);
        arb_addr       : out std_logic_vector(NHARTS*SH_AW-1 downto SH_AW);
        arb_wdata      : out std_logic_vector(NHARTS*32-1 downto 32);
        arb_lrsc       : out std_logic_vector(NHARTS*2-1 downto 2);
        arb_lock       : out std_logic_vector(NHARTS-1 downto 1);
        a0             : out std_logic_vector(NHARTS*32-1 downto 32);
        dbg_halted     : out std_logic_vector(NHARTS-1 downto 1);
        tcm_ext_rdata  : out std_logic_vector(NHARTS*32-1 downto 32);
        tcm_ext_done   : out std_logic_vector(NHARTS-1 downto 1)
    );
end entity;

architecture rtl of tile_isolation is
begin

    -- The clamps of one hart
    harts: for h in 1 to NHARTS-1 generate
        arb_req(h) <= tile_req(h) when iso_en(h) = '0' else '0';
        arb_we(h*4+3 downto h*4) <= tile_we(h*4+3 downto h*4) when iso_en(h) = '0' else (others => '0');
        arb_addr((h+1)*SH_AW-1 downto h*SH_AW) <= tile_addr((h+1)*SH_AW-1 downto h*SH_AW) when iso_en(h) = '0'
            else (others => '0');
        arb_wdata(h*32+31 downto h*32) <= tile_wdata(h*32+31 downto h*32) when iso_en(h) = '0' else (others => '0');
        arb_lrsc(h*2+1 downto h*2) <= tile_lrsc(h*2+1 downto h*2) when iso_en(h) = '0' else (others => '0');
        arb_lock(h) <= tile_lock(h) when iso_en(h) = '0' else '0';
        a0(h*32+31 downto h*32) <= tile_a0(h*32+31 downto h*32) when iso_en(h) = '0' else (others => '0');

        -- Debug and tightly coupled memory
        dbg_halted(h) <= tile_halted(h) when iso_en(h) = '0' else '0';
        tcm_ext_rdata(h*32+31 downto h*32) <= tile_tcm_rdata(h*32+31 downto h*32) when iso_en(h) = '0'
            else (others => '0');
        tcm_ext_done(h) <= tile_tcm_done(h) when iso_en(h) = '0' else '0';
    end generate;

end architecture;
