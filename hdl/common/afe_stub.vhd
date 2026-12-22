-- Digital register stub standing in for one analog front-end site or the shared EIS engine: 16 words.
-- Only OWNER_HART and MGMT_HART may access it: a denied read returns 0 and a denied write is dropped.
-- Word 7 (IF) is write-1-to-clear and drives irq; writing CTRL bit 0 = 1 sets IF bit 0 as a test hook.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity afe_stub is
    generic (
        OWNER_HART : natural := 0;
        MGMT_HART  : natural := 0;
        NREG       : natural := 16
    );
    port (
        clk    : in  std_logic;
        resetn : in  std_logic;
        en     : in  std_logic;
        we     : in  std_logic_vector(3 downto 0);
        addr   : in  std_logic_vector(3 downto 0);
        wdata  : in  std_logic_vector(31 downto 0);
        master : in  std_logic_vector;
        rdata  : out std_logic_vector(31 downto 0);
        irq    : out std_logic
    );
end entity;

architecture behav of afe_stub is
    constant W_CTRL : natural := 0;
    constant W_IF   : natural := 7;

    type reg_arr_t is array(0 to NREG-1) of std_logic_vector(31 downto 0);
    signal regs      : reg_arr_t;
    signal rdata_reg : std_logic_vector(31 downto 0);
begin
    assert NREG = 16
        report "afe_stub: NREG must be 16 (addr is 4 bits, one 64 B sub-slot)"
        severity failure;

    rdata <= rdata_reg;
    irq   <= '1' when regs(W_IF) /= x"00000000" else '0';

    afe_proc: process (clk, resetn)
        variable idx : integer range 0 to NREG-1;
    begin
        if resetn = '0' then
            regs      <= (others => (others => '0'));
            rdata_reg <= (others => '0');
        elsif rising_edge(clk) then
            if en = '1' then
                idx := conv_integer(addr);
                if conv_integer(master) = OWNER_HART or conv_integer(master) = MGMT_HART then
                    rdata_reg <= regs(idx);
                    for l in 0 to 3 loop
                        if we(l) = '1' then
                            if idx = W_IF then
                                for b in l*8 to l*8 + 7 loop
                                    if wdata(b) = '1' then
                                        regs(W_IF)(b) <= '0';
                                    end if;
                                end loop;
                            else
                                regs(idx)(l*8 + 7 downto l*8) <= wdata(l*8 + 7 downto l*8);
                            end if;
                        end if;
                    end loop;
                    if idx = W_CTRL and we(0) = '1' and wdata(0) = '1' then
                        regs(W_IF)(0) <= '1';
                    end if;
                else
                    rdata_reg <= (others => '0');
                end if;
            end if;
        end if;
    end process;
end architecture;
