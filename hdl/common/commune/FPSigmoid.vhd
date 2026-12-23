-- Piecewise-quadratic fixed-point sigmoid approximation.

library ieee;
use ieee.std_logic_1164.all;
use work.fixed_float_types.all;
use work.fixed_pkg.all;

entity FPSigmoid is
    generic (
        X_M_BITS  : integer := 3;
        XY_N_BITS : integer := 15;
        RHO       : integer := 2
    );
    port (
        X : in  std_logic_vector(X_M_BITS + XY_N_BITS downto 0);
        Y : out std_logic_vector(XY_N_BITS downto 0)
    );
end FPSigmoid;

architecture behavioral of FPSigmoid is
    signal XSignBit     : std_logic;
    signal XOutOfRangeF : std_ulogic;
    signal XDomain      : std_logic_vector(1 downto 0);
    signal XSFixed      : sfixed(X_M_BITS downto -XY_N_BITS);
    signal XAbs         : sfixed(X_M_BITS + 1 downto -XY_N_BITS);
    signal XInRange     : sfixed(RHO downto -XY_N_BITS);
    signal YInt1        : sfixed(0 downto -XY_N_BITS);
    signal YInt2        : sfixed(1 downto -XY_N_BITS*2);
    signal YInt3        : sfixed(0 downto -XY_N_BITS);
    signal YOutTemp     : sfixed(0 downto -XY_N_BITS);
begin
    -- Sign and magnitude of the input
    XSFixed      <= to_sfixed(to_stdulogicvector(X), XSFixed'high, XSFixed'low);
    XSignBit     <= XSFixed(XSFixed'high);
    XAbs         <= abs(XSFixed);

    -- Range check and in-range magnitude
    XOutOfRangeF <= or_reduce(XAbs(XAbs'high downto RHO));
    XInRange     <= resize(XAbs, XInRange'high, XInRange'low);

    -- Quadratic piece of the curve
    YInt1        <= resize(scalb(XInRange, -RHO) + to_sfixed(-1, 0, -(XY_N_BITS+RHO)), YInt1'high, YInt1'low);
    YInt2        <= YInt1 * YInt1;
    YInt3        <= resize(scalb(YInt2, -1), YInt3'high, YInt3'low);

    -- Selects the result by sign and range
    XDomain      <= XSignBit & XOutOfRangeF;
    with XDomain select YOutTemp <=
        YInt3                                                when "10",
        resize(
            to_sfixed(1, YOutTemp'high + 1, YOutTemp'low) - YInt3,
            YOutTemp'high,
            YOutTemp'low)                  when "00",
        to_sfixed(1, YOutTemp'high, YOutTemp'low)            when "01",
        to_sfixed(0, YOutTemp'high, YOutTemp'low)            when others;
    Y <= to_slv(YOutTemp);
end behavioral;
