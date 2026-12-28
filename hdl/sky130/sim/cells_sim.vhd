-- Simulation models of the sky130 cells and macros that hdl/sky130 instantiates, written from their published behaviour.
-- Simulation only: in synthesis the cells stay black boxes and the layout binds the real ones.

-- === Clock gate of sky130_fd_sc_hd ===
library ieee;
use ieee.std_logic_1164.all;

entity \sky130_fd_sc_hd__dlclkp_1\ is
    port (
        \CLK\  : in  std_logic;
        \GATE\ : in  std_logic;
        \GCLK\ : out std_logic
    );
end entity;

architecture sim of \sky130_fd_sc_hd__dlclkp_1\ is
    signal en_l : std_logic;
begin
    en_l     <= \GATE\ when \CLK\ = '0';
    \GCLK\ <= \CLK\ and en_l;
end architecture;

-- === OpenRAM macro, 512 words ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Takes its inputs at the rising edge; the output is undefined from there to the falling edge, which reads or writes
entity sky130_sram_2kbyte_1rw1r_32x512_8 is
    generic (
        T_HOLD : time := 1 ns;
        T_READ : time := 3 ns
    );
    port (
        clk0   : in  std_logic;
        csb0   : in  std_logic;
        web0   : in  std_logic;
        wmask0 : in  std_logic_vector(3 downto 0);
        addr0  : in  std_logic_vector(8 downto 0);
        din0   : in  std_logic_vector(31 downto 0);
        dout0  : out std_logic_vector(31 downto 0);
        clk1   : in  std_logic;
        csb1   : in  std_logic;
        addr1  : in  std_logic_vector(8 downto 0);
        dout1  : out std_logic_vector(31 downto 0)
    );
end entity;

architecture sim of sky130_sram_2kbyte_1rw1r_32x512_8 is
begin
    port0: process (clk0)
        type memory_t is array (0 to 511) of std_logic_vector(31 downto 0);
        variable mem  : memory_t;
        variable cs   : boolean := false;
        variable we   : boolean := false;
        variable mask : std_logic_vector(3 downto 0);
        variable adr  : natural;
        variable data : std_logic_vector(31 downto 0);
    begin
        if rising_edge(clk0) then
            cs   := csb0 = '0';
            we   := web0 = '0';
            mask := wmask0;
            data := din0;
            if cs then
                assert not is_x(addr0) report "sky130 SRAM: undefined address" severity error;
                adr := to_integer(unsigned(addr0));
            end if;
            dout0 <= (others => 'X') after T_HOLD;
        elsif falling_edge(clk0) and cs then
            if we then
                for b in 0 to 3 loop
                    if mask(b) = '1' then
                        mem(adr)(8*b + 7 downto 8*b) := data(8*b + 7 downto 8*b);
                    end if;
                end loop;
            else
                dout0 <= mem(adr) after T_READ;
            end if;
        end if;
    end process;

    -- The chip does not use the second port
    dout1 <= (others => 'X');
    assert csb1 = '1' or now = 0 ns report "sky130 SRAM: the model has no second port" severity failure;
end architecture;

-- === DFFRAM macro, 256 words ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Reads at the rising edge and writes through latches: address and enables pass while the clock is high, data while it is
-- low
entity \RAM256\ is
    port (
        \CLK\ : in  std_logic;
        \EN0\ : in  std_logic;
        \WE0\ : in  std_logic_vector(3 downto 0);
        \A0\  : in  std_logic_vector(7 downto 0);
        \Di0\ : in  std_logic_vector(31 downto 0);
        \Do0\ : out std_logic_vector(31 downto 0)
    );
end entity;

architecture sim of \RAM256\ is
begin
    ram: process (\CLK\, \EN0\, \WE0\, \A0\, \Di0\)
        type memory_t is array (0 to 255) of std_logic_vector(31 downto 0);
        variable mem  : memory_t;
        variable mask : std_logic_vector(3 downto 0) := "0000";
        variable adr  : natural := 0;
    begin
        if rising_edge(\CLK\) then
            \Do0\ <= (others => '0');
            if \EN0\ = '1' then
                assert not is_x(\A0\) report "DFFRAM: undefined address" severity error;
                \Do0\ <= mem(to_integer(unsigned(\A0\)));
            end if;
        end if;

        if \CLK\ = '1' then
            mask := \WE0\ and (3 downto 0 => \EN0\);
            if mask /= "0000" then
                adr := to_integer(unsigned(\A0\));
            end if;
        elsif \CLK\ = '0' then
            for b in 0 to 3 loop
                if mask(b) = '1' then
                    mem(adr)(8*b + 7 downto 8*b) := \Di0\(8*b + 7 downto 8*b);
                end if;
            end loop;
        end if;
    end process;
end architecture;
