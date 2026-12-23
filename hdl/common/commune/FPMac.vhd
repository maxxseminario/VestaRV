-- Fixed-point multiply-accumulate.

library ieee;
use ieee.std_logic_1164.all;
use work.fixed_float_types.all;
use work.fixed_pkg.all;

entity FPMac is
    generic (
        A_M_BITS   : integer;
        B_M_BITS   : integer;
        ACC_M_BITS : integer;
        N_BITS     : integer
    );
    port (
        Clk    : in  std_logic;
        ResetN : in  std_logic;
        A      : in  std_logic_vector(A_M_BITS + N_BITS downto 0);
        B      : in  std_logic_vector(B_M_BITS + N_BITS downto 0);
        Y      : out std_logic_vector(ACC_M_BITS + N_BITS downto 0);
        YAcc   : out std_logic_vector(ACC_M_BITS + N_BITS downto 0)
    );
end FPMac;

architecture behavioral of FPMac is
    signal YInt    : sfixed(ACC_M_BITS downto -N_BITS);
    signal YAccInt : std_logic_vector(ACC_M_BITS + N_BITS downto 0);
begin
    -- Adds the product to the stored sum
    YInt <= resize(
        to_sfixed(to_stdulogicvector(YAccInt), ACC_M_BITS, -N_BITS)
            + to_sfixed(to_stdulogicvector(A), A_M_BITS, -N_BITS)
            * to_sfixed(to_stdulogicvector(B), B_M_BITS, -N_BITS),
        YInt'high,
        YInt'low);

    -- New sum and stored sum
    Y    <= to_slv(YInt);
    YAcc <= YAccInt;

    -- Accumulator register
    MAC_ACC: process (Clk, ResetN)
    begin
        if ResetN = '0' then
            YAccInt <= (others => '0');
        elsif rising_edge(Clk) then
            YAccInt <= to_slv(YInt);
        end if;
    end process;
end behavioral;
