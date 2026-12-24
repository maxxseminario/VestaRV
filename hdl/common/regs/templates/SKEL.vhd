-- VestaRV: skeleton peripheral, the smallest block on the register bus
-- One periph_regs instance with the tables of skel_regs_pkg, and one counter as the datapath
-- wr_pulse needs a free-running clk_mem; if en_mem gates it, use acc_hit or wr_hit (see REGFILE.md)

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.Constants.all;
use work.skel_regs_pkg.all;

entity SKEL is
    port (
        -- Register bus: en_mem and wen are active low, and addr_periph is a word slot
        clk_mem     : in  std_logic;
        resetn      : in  std_logic;
        en_mem      : in  std_logic;
        wen         : in  std_logic_vector(3 downto 0);
        addr_periph : in  std_logic_vector(7 downto 2);
        write_data  : in  std_logic_vector(31 downto 0);
        read_data   : out std_logic_vector(31 downto 0);

        -- Interrupt: the DONE flag, unmasked
        irq         : out std_logic
    );
end SKEL;

architecture rtl of SKEL is

    -- === Constants ===
    -- Clock edges that one pass takes
    constant PASS_CYCLES : natural := 4;

    -- === Signal declarations ===
    -- Stored registers: SKELxCR.EN and SKELxDR
    signal regs_q  : reg_arr_t;

    -- Read source for the bits that this block owns
    signal hw_rd_s : reg_arr_t;

    -- PULSE and W1C bits written with 1
    signal pulse_s : reg_arr_t;
    signal w1c_s   : reg_arr_t;

    -- Control fields and state of the pass
    signal en_s    : std_logic;
    signal go_s    : std_logic;
    signal busy_q  : std_logic;
    signal done_q  : std_logic;
    signal cnt     : natural range 0 to PASS_CYCLES;

begin

    -- === Datapath ===
    -- Control fields
    en_s <= regs_q(SLOT_CR)(EN_LSB);
    go_s <= pulse_s(SLOT_CR)(GO_LSB);

    -- This block owns both SKELxSR bits, so they are read through hw_rd
    hw_rd_s <= (
        SLOT_SR => (DONE_LSB => done_q, BUSY_LSB => busy_q, others => '0'),
        others  => (others => '0')
    );

    -- One pass per GO; the set comes after the clear, so a completion during a clear keeps DONE set
    pass_proc: process(clk_mem, resetn)
    begin
        if resetn = '0' then
            busy_q <= '0';
            done_q <= '0';
            cnt    <= 0;
        elsif rising_edge(clk_mem) then
            if w1c_s(SLOT_SR)(DONE_LSB) = '1' then
                done_q <= '0';
            end if;
            if go_s = '1' and en_s = '1' then
                busy_q <= '1';
                cnt    <= PASS_CYCLES;
            elsif busy_q = '1' then
                if cnt = 0 then
                    busy_q <= '0';
                    done_q <= '1';
                else
                    cnt <= cnt - 1;
                end if;
            end if;
        end if;
    end process;

    -- Interrupt level
    irq <= done_q;

    -- === Register file ===
    -- Stores the registers and decodes the bus
    u_regs: entity work.periph_regs
        generic map (
            NWORDS => NWORDS,
            RSTVAL => RSTVAL,
            IMPL   => IMPL,
            W1C    => W1C,
            WOSET  => WOSET,
            WOT    => WOT,
            PULSE  => PULSE,
            RCLR   => RCLR,
            HWOWN  => HWOWN
        )
        port map (
            ClkMem      => clk_mem,
            resetn      => resetn,
            EnMemPeriph => en_mem,
            WEn         => wen,
            MABPart     => addr_periph,
            wdata       => write_data,
            rdata_out   => read_data,
            regs        => regs_q,
            hw_rd       => hw_rd_s,

            -- Unused hooks stay open; the "Which hook" table in REGFILE.md says which one to take
            wr_pulse    => pulse_s,
            w1c_hit     => w1c_s
        );

end rtl;
