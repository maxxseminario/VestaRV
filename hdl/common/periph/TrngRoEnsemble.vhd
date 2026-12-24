-- VestaRV: TRNG ring-oscillator ensemble, synthesis and gate flows only
-- The ring feedback loops are deliberate and hang an RTL simulator: elaborate TrngRoEnsemble_sim.vhd there instead, and
-- never list both files together.
-- Ring lengths must stay odd and pairwise coprime; the synthesis script holds the dont_touch and false-path
-- constraints.

library ieee;
use ieee.std_logic_1164.all;

entity TrngRoEnsemble is
    generic ( NRO : natural := 8 );
    port (
        -- Ring enable, ring select and sample clock
        enable : in  std_logic;
        sel    : in  std_logic_vector(3 downto 0);
        sclk   : in  std_logic;

        -- Raw random bit
        ro_raw : out std_logic
    );
end entity TrngRoEnsemble;

library ieee;
use ieee.std_logic_1164.all;

-- Inverter stage of a ring
entity trng_inv is
    port (
        a : in  std_logic;
        y : out std_logic
    );
end entity trng_inv;

architecture rtl of trng_inv is
begin
    y <= not a;
end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;

-- Gating stage of a ring
entity trng_nand is
    port (
        a : in  std_logic;
        b : in  std_logic;
        y : out std_logic
    );
end entity trng_nand;

architecture rtl of trng_nand is
begin
    y <= a nand b;
end architecture rtl;

architecture rtl of TrngRoEnsemble is

    -- === Constants ===
    -- Number of stages in each ring
    type stage_arr_t is array (0 to 7) of natural;
    constant RING_STAGES : stage_arr_t := (
        13,
        17,
        19,
        23,
        29,
        31,
        37,
        41
    );

    -- === Signal declarations ===
    signal ro_out       : std_logic_vector(NRO - 1 downto 0);
    signal ring_mask    : std_logic_vector(NRO - 1 downto 0);
    signal masked       : std_logic_vector(NRO - 1 downto 0);
    signal all_zero_sel : std_logic;

begin

    -- === Ring selection ===
    -- An empty selection turns every ring on
    all_zero_sel <= '1' when sel = "0000" else '0';

    -- Each select bit covers a pair of rings
    gen_mask_nro8: if NRO = 8 generate
        gen_mi8: for k in 0 to 3 generate
            ring_mask(2 * k)     <= all_zero_sel or sel(k);
            ring_mask(2 * k + 1) <= all_zero_sel or sel(k);
        end generate gen_mi8;
    end generate gen_mask_nro8;

    -- Each select bit covers one ring
    gen_mask_nro4: if NRO = 4 generate
        gen_mi4: for k in 0 to 3 generate
            ring_mask(k) <= all_zero_sel or sel(k);
        end generate gen_mi4;
    end generate gen_mask_nro4;

    -- === Ring oscillators ===
    gen_ring: for i in 0 to NRO - 1 generate
        signal stage_net : std_logic_vector(0 to RING_STAGES(i) - 1);
    begin
        -- Stage that starts and stops the ring
        nand0: entity work.trng_nand
            port map (
                a => enable,
                b => stage_net(RING_STAGES(i) - 1),
                y => stage_net(0)
            );

        -- Inverter chain
        gen_inv: for j in 0 to RING_STAGES(i) - 2 generate
            invj: entity work.trng_inv
                port map (
                    a => stage_net(j),
                    y => stage_net(j + 1)
                );
        end generate gen_inv;

        -- Ring output
        ro_out(i) <= stage_net(RING_STAGES(i) - 1);
    end generate gen_ring;

    -- === Output mixing ===
    -- Drops the rings that are not selected
    gen_masked: for i in 0 to NRO - 1 generate
        masked(i) <= ro_out(i) and ring_mask(i);
    end generate gen_masked;

    -- Combines the rings into one bit
    gen_xor8: if NRO = 8 generate
        ro_raw <= masked(0) xor masked(1) xor masked(2) xor masked(3) xor
                  masked(4) xor masked(5) xor masked(6) xor masked(7);
    end generate gen_xor8;

    gen_xor4: if NRO = 4 generate
        ro_raw <= masked(0) xor masked(1) xor masked(2) xor masked(3);
    end generate gen_xor4;

end architecture rtl;
