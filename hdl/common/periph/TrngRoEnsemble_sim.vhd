-- VestaRV: TRNG ring-oscillator ensemble, behavioral model
-- A deterministic 32-bit Galois LFSR in place of the rings. Never list it together with TrngRoEnsemble.vhd, the real
-- architecture of the same entity.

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

architecture sim of TrngRoEnsemble is

    -- tb/trng_bfm_pkg.vhd repeats SEED and TAPS
    constant SEED : std_logic_vector(31 downto 0) := x"ACE1ACE1";
    constant TAPS : std_logic_vector(31 downto 0) := x"A3000000";

    -- Shift register standing in for the rings
    signal lfsr : std_logic_vector(31 downto 0) := SEED;

begin

    -- Restarts from the seed when disabled, else shifts
    lfsr_proc: process(enable, sclk)
    begin
        if enable = '0' then
            lfsr <= SEED xor (x"0000000" & sel);
        elsif rising_edge(sclk) then
            if lfsr(0) = '1' then
                lfsr <= ('0' & lfsr(31 downto 1)) xor TAPS;
            else
                lfsr <= '0' & lfsr(31 downto 1);
            end if;
        end if;
    end process lfsr_proc;

    -- Output bit
    ro_raw <= lfsr(0);

end architecture sim;
