-- Global LR/SC reservation table for the shared window, between mp_arbiter and the shared RAM.
-- Adjudicating in the arbiter's order is what stops two harts from both winning an SC.
-- lr_sc per master: "01" = LR read, "10" = SC write, "00" = plain. A failed SC is presented to the slave as a read.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;

entity resv_unit is
    generic (
        N          : natural := 4;
        ADDR_WIDTH : natural := 8
    );
    port (
        clk          : in  std_logic;
        resetn       : in  std_logic;
        lr_sc        : in  std_logic_vector(N*2-1 downto 0);
        gnt          : in  std_logic_vector(N-1 downto 0);
        s_en         : in  std_logic;
        s_we         : in  std_logic_vector(3 downto 0);
        s_addr       : in  std_logic_vector(ADDR_WIDTH-1 downto 0);
        s_we_gated   : out std_logic_vector(3 downto 0);
        sc_fail      : out std_logic_vector(N-1 downto 0);
        resv_valid_o : out std_logic_vector(N-1 downto 0)
    );
end entity;

architecture behav of resv_unit is
    type addr_arr is array (0 to N-1) of std_logic_vector(ADDR_WIDTH-1 downto 0);
    signal resv_addr  : addr_arr := (others => (others => '0'));
    signal resv_valid : std_logic_vector(N-1 downto 0) := (others => '0');
    signal sc_fail_r  : std_logic_vector(N-1 downto 0) := (others => '0');

    signal cur        : natural range 0 to N-1;
    signal cur_lr     : std_logic;
    signal cur_sc     : std_logic;
    signal sc_allowed : std_logic;
    signal is_write   : std_logic;
begin
    process (gnt)
        variable idx : natural range 0 to N-1;
    begin
        idx := 0;
        for i in 0 to N-1 loop
            if gnt(i) = '1' then
                idx := i;
            end if;
        end loop;
        cur <= idx;
    end process;

    cur_lr <= '1' when lr_sc((cur+1)*2-1 downto cur*2) = "01" else '0';
    cur_sc <= '1' when lr_sc((cur+1)*2-1 downto cur*2) = "10" else '0';

    is_write   <= '1' when s_we /= "0000" else '0';
    sc_allowed <= '1' when resv_valid(cur) = '1' and resv_addr(cur) = s_addr else '0';

    s_we_gated <= (others => '0') when (cur_sc = '1' and sc_allowed = '0')
                  else s_we;

    table: process (clk, resetn)
    begin
        if resetn = '0' then
            resv_valid <= (others => '0');
            resv_addr  <= (others => (others => '0'));
            sc_fail_r  <= (others => '0');
        elsif rising_edge(clk) then
            if s_en = '1' then
                if cur_sc = '1' then
                    sc_fail_r(cur)  <= not sc_allowed;
                    resv_valid(cur) <= '0';
                elsif is_write = '0' and cur_lr = '1' then
                    resv_valid(cur) <= '1';
                    resv_addr(cur)  <= s_addr;
                end if;
                -- Any committed write kills every matching reservation.
                if (cur_sc = '1' and sc_allowed = '1') or (cur_sc = '0' and is_write = '1') then
                    for i in 0 to N-1 loop
                        if resv_valid(i) = '1' and resv_addr(i) = s_addr then
                            resv_valid(i) <= '0';
                        end if;
                    end loop;
                end if;
            end if;
        end if;
    end process;

    sc_fail      <= sc_fail_r;
    resv_valid_o <= resv_valid;
end architecture;
