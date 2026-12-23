-- Clock-domain-crossing synchroniser: DEPTH flops per bit, no logic between stages, active-low async reset.
-- WIDTH is a bundle of independent chains: never use it for a multi-bit binary bus.

library ieee;
use ieee.std_logic_1164.all;

entity sync is
    generic (
        WIDTH   : positive := 1;
        DEPTH   : positive := 2;
        RST_VAL : std_logic_vector := ""
    );
    port (
        clk    : in  std_logic;
        areset : in  std_logic;
        d      : in  std_logic_vector(WIDTH - 1 downto 0);
        q      : out std_logic_vector(WIDTH - 1 downto 0)
    );
end entity sync;

architecture rtl of sync is
    -- === Reset value ===
    -- Positional, whatever the caller's bounds: a bare literal binds ascending.
    function normRst(v : std_logic_vector) return std_logic_vector is
        variable r : std_logic_vector(WIDTH - 1 downto 0) := (others => '0');
    begin
        if v'length = WIDTH then
            r := v;
        end if;
        return r;
    end function;

    constant RST_EFF : std_logic_vector(WIDTH - 1 downto 0) := normRst(RST_VAL);

    -- === Signal declarations ===
    -- Synchronizer stages
    type stage_arr is array (natural range <>) of std_logic_vector(WIDTH - 1 downto 0);

    signal stage : stage_arr(0 to DEPTH - 1);

    -- Keeps tools from changing the stages
    attribute ASYNC_REG  : string;
    attribute DONT_TOUCH : string;
    attribute KEEP       : string;

    attribute ASYNC_REG  of stage : signal is "TRUE";
    attribute DONT_TOUCH of stage : signal is "true";
    attribute KEEP       of stage : signal is "true";
begin
    -- === Synchronizer ===
    -- Checks the generics
    assert DEPTH >= 2
        report "sync: DEPTH must be at least 2, got " & integer'image(DEPTH)
        severity failure;

    assert RST_VAL'length = 0 or RST_VAL'length = WIDTH
        report "sync: RST_VAL must be null or WIDTH bits, got "
               & integer'image(RST_VAL'length) & " for WIDTH "
               & integer'image(WIDTH)
        severity failure;

    -- Chain of flops
    chain : process (clk, areset)
    begin
        if areset = '0' then
            stage <= (others => RST_EFF);
        elsif rising_edge(clk) then
            stage(0) <= d;
            for i in 1 to DEPTH - 1 loop
                stage(i) <= stage(i - 1);
            end loop;
        end if;
    end process chain;

    q <= stage(DEPTH - 1);
end architecture rtl;
