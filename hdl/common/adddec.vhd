-- Hart address decoder: the private TCM at 0x08000-0x0BFFF and, when enabled, extended flash.
-- Every other address belongs to the shared window, which hart_tile claims with sh_sel; no enable asserts for it here.

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;
use work.MemoryMap.all;

entity adddec is
    generic (
        ENABLE_FLASH_EXTENDED_MEM : boolean := false;
        SH_AW                     : natural := 15
    );
    port (
        clk           : in  std_logic;
        resetn        : in  std_logic;

        -- Core bus and write data
        wen           : in  std_logic_vector(3 downto 0);
        data_addr     : in  std_logic_vector(31 downto 0);
        write_word    : in  std_logic_vector(31 downto 0);
        mask          : out std_logic_vector(1 downto 0);
        write_data    : out std_logic_vector(31 downto 0);
        read_data     : out std_logic_vector(31 downto 0);

        -- Addresses and write enables to the memories
        mem_addr      : out std_logic_vector(11 downto 0);
        addr_periph   : out std_logic_vector(7 downto 2);
        mab_out       : out std_logic_vector(31 downto 0);
        wen_fe        : out std_logic_vector(3 downto 0);
        GWEN          : out std_logic;

        -- Block enables and gated clocks
        mem_en        : out std_logic_vector(2 downto 0);
        mem_en_periph : out std_logic_vector(15 downto 0);
        clk_mem       : out std_logic_vector(2 downto 0);
        clk_periph    : out std_logic_vector(15 downto 0);
        mem_en_flash  : out std_logic;
        clk_mem_flash : out std_logic;

        -- Read data from the memories
        mem_dout      : in  word_array(0 to 2);
        periph_dout   : in  word_array(0 to 15);
        flash_dout    : in  std_logic_vector(31 downto 0)
    );
end adddec;

architecture Behavioral of adddec is
    -- === Constants ===
    constant FLASH_ZERO : std_logic_vector(31 downto SH_AW+2) := (others => '0');
    constant ZEROS32    : std_logic_vector(31 downto 0) := (others => '0');

    -- === Signal declarations ===
    -- Address decode
    signal is_flash_access    : std_logic;
    signal tcm_upper_zero     : std_logic;
    signal mem_en_sig         : std_logic_vector(2 downto 0);
    signal mem_en_flash_sig   : std_logic;

    -- Block that answers the read
    signal mem_sel_int        : std_logic_vector(2 downto 0);
    signal mem_sel_periph_int : std_logic_vector(15 downto 0);
    signal mem_sel_flash_int  : std_logic;

    -- Read data path
    signal flash_dout_reg     : std_logic_vector(31 downto 0);
    signal out_buff           : std_logic_vector(31 downto 0);
begin
    -- === Address decode ===
    -- The strict complement of the sh_sel window: an address claimed by both decoders deadlocks the core.
    gen_flash_detect: if ENABLE_FLASH_EXTENDED_MEM generate
        is_flash_access <= '1' when data_addr(31 downto SH_AW+2) /= FLASH_ZERO else '0';
    end generate;

    gen_no_flash_detect: if not ENABLE_FLASH_EXTENDED_MEM generate
        is_flash_access <= '0';
    end generate;

    -- Generated because the slice is null, and illegal, below SH_AW = 16.
    gen_tcm_qual: if SH_AW >= 16 generate
        tcm_upper_zero <= '1' when data_addr(SH_AW+1 downto 17) = ZEROS32(SH_AW+1 downto 17) else '0';
    end generate;

    gen_tcm_qual_none: if SH_AW < 16 generate
        tcm_upper_zero <= '1';
    end generate;

    -- Private TCM enable, active low
    process (
        data_addr,
        is_flash_access,
        tcm_upper_zero)
    begin
        mem_en_sig <= (others => '1');
        if is_flash_access = '0' and tcm_upper_zero = '1' and data_addr(16 downto 14) = "010" then
            mem_en_sig(MemSlotRAM0) <= '0';
        end if;
    end process;

    -- Flash enable, active low
    mem_en_flash_sig <= not is_flash_access;

    -- === Access registers ===
    -- These registers need their reset: an X here reaches the RAM pins through the clock gates and corrupts the arrays.
    process (clk, resetn)
    begin
        if resetn = '0' then
            mem_en        <= (others => '1');
            mem_en_periph <= (others => '1');
            mab_out       <= (others => '0');
            mem_addr      <= (others => '0');
            addr_periph   <= (others => '0');
            wen_fe        <= (others => '1');
        elsif falling_edge(clk) then
            mem_en        <= mem_en_sig;
            mem_en_periph <= (others => '1');
            mab_out       <= data_addr;
            mem_addr      <= data_addr(13 downto 2);
            addr_periph   <= data_addr(7 downto 2);
            wen_fe        <= wen;
        end if;
    end process;

    -- Remembers which memory answers the read
    process (clk, resetn)
    begin
        if resetn = '0' then
            mem_sel_int        <= (others => '1');
            mem_sel_periph_int <= (others => '1');
            mem_sel_flash_int  <= '1';
            flash_dout_reg     <= (others => '0');
        elsif rising_edge(clk) then
            mem_sel_int        <= mem_en_sig;
            mem_sel_periph_int <= (others => '1');
            if ENABLE_FLASH_EXTENDED_MEM then
                mem_sel_flash_int <= mem_en_flash_sig;
                flash_dout_reg    <= flash_dout;
            end if;
        end if;
    end process;

    -- === Read data mux ===
    -- Word returned to the core, with flash
    gen_flash_mux: if ENABLE_FLASH_EXTENDED_MEM generate
        out_buff <= nop                   when resetn = '0' else
                    flash_dout_reg        when mem_sel_flash_int = '0' else
                    mem_dout(MemSlotRAM0) when mem_sel_int = "101" else
                    (others => '1');
    end generate;

    -- Word returned to the core, without flash
    gen_no_flash_mux: if not ENABLE_FLASH_EXTENDED_MEM generate
        out_buff <= nop                   when resetn = '0' else
                    mem_dout(MemSlotRAM0) when mem_sel_int = "101" else
                    (others => '1');
    end generate;

    -- === Clock gates ===
    -- One gated clock per memory
    gen_cg_mem: for i in 0 to 2 generate
        cg_mem: entity work.ClkGate
            port map (
                ClkIn  => clk,
                En     => not mem_en(i),
                ClkOut => clk_mem(i)
            );
    end generate gen_cg_mem;

    -- One gated clock per peripheral slot
    gen_cg_periph: for i in 0 to 15 generate
        cg_periph: entity work.ClkGate
            port map (
                ClkIn  => clk,
                En     => not mem_en_periph(i),
                ClkOut => clk_periph(i)
            );
    end generate gen_cg_periph;

    -- Flash enable and gated clock
    gen_flash_clk: if ENABLE_FLASH_EXTENDED_MEM generate
        mem_en_flash <= mem_en_flash_sig;
        cg_flash: entity work.ClkGate
            port map (
                ClkIn  => not clk,
                En     => not mem_en_flash_sig,
                ClkOut => clk_mem_flash
            );
    end generate;

    -- Flash port tied off
    gen_no_flash_clk: if not ENABLE_FLASH_EXTENDED_MEM generate
        mem_en_flash  <= '1';
        clk_mem_flash <= '0';
    end generate;

    -- === Write data and outputs ===
    -- Holds the written byte lanes for the memories
    mem_cntrl: process (clk, resetn)
    begin
        if resetn = '0' then
            write_data <= (others => '0');
        elsif falling_edge(clk) then
            for b in 0 to 3 loop
                if wen(b) = '0' then
                    write_data(8*b + 7 downto 8*b) <= write_word(8*b + 7 downto 8*b);
                end if;
            end loop;
        end if;
    end process;

    -- Global write enable, read data and byte offset
    GWEN      <= '0' when wen_fe /= "1111" else '1';
    read_data <= out_buff;
    mask      <= data_addr(1 downto 0);
end Behavioral;
