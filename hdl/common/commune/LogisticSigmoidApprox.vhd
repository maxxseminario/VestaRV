-- Combinational logistic sigmoid approximation, Q16.15 input to unsigned Q0.15 output.
-- Only the positive half is evaluated; sigmoid(-x) = 1 - sigmoid(x) gives the rest, and magnitudes past 4.0 saturate.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity LogisticSigmoidApprox is
    port (
        InputQ16_15 : in  slv(31 downto 0);
        OutputQ0_15 : out slv(15 downto 0)
    );
end LogisticSigmoidApprox;

architecture behavioral of LogisticSigmoidApprox is
    signal NegativeInput   : slv(31 downto 0);
    signal InputIsNegative : sl;
    signal OutOfRangeTest  : slv(30 downto 17);
    signal OutOfRange      : sl;
    signal Sel             : slv(1 downto 0);
    signal OutputInteger   : integer range 0 to 32767;

    signal X : slv(16 downto 0);
    signal a : integer range 0 to 32767;
    signal b : integer range 16383 to 1073692672;
    signal Z : integer range 0 to 32767;
begin
    InputIsNegative <= InputQ16_15(31);
    NegativeInput <= int2slv(-slv2int(InputQ16_15), 32);
    OutOfRangeTest <= InputQ16_15(30 downto 17) when InputIsNegative = '0' else NegativeInput(30 downto 17);
    OutOfRange <= or_reduct(OutOfRangeTest);
    X <= InputQ16_15(16 downto 0) when InputIsNegative = '0' else NegativeInput(16 downto 0);

    a <= 32767 - slv2uint(X(16 downto 2));
    b <= a * a + 16383;
    Z <= slv2uint(uint2slv(b, 31)(30 downto 16));

    Sel <= InputIsNegative & OutOfRange;
    with Sel select OutputInteger <=
        32767 - Z when "00",
        32767     when "01",
        Z         when "10",
        0         when others;

    OutputQ0_15 <= "0" & uint2slv(OutputInteger, 15);
end behavioral;
