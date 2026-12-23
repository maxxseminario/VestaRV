-- The ghdl --synth top for afe_stub: it only constrains the master port, which ghdl --synth cannot take unconstrained.

library ieee;
use ieee.std_logic_1164.all;

entity afe_stub_top is
    generic (
        OWNER_HART : natural := 1;
        MGMT_HART  : natural := 0;
        NREG       : natural := 16;
        MW         : natural := 3
    );
    port (
        clk    : in  std_logic;
        resetn : in  std_logic;
        en     : in  std_logic;
        we     : in  std_logic_vector(3 downto 0);
        addr   : in  std_logic_vector(3 downto 0);
        wdata  : in  std_logic_vector(31 downto 0);
        master : in  std_logic_vector(MW - 1 downto 0);
        rdata  : out std_logic_vector(31 downto 0);
        irq    : out std_logic
    );
end entity afe_stub_top;

architecture synth_top of afe_stub_top is
begin
    -- The stub with a fixed master width
    dut: entity work.afe_stub
        generic map (
            OWNER_HART => OWNER_HART,
            MGMT_HART  => MGMT_HART,
            NREG       => NREG
        )
        port map (
            clk    => clk,
            resetn => resetn,
            en     => en,
            we     => we,
            addr   => addr,
            wdata  => wdata,
            master => master,
            rdata  => rdata,
            irq    => irq
        );
end architecture synth_top;
