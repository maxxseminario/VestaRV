-- VestaRV: the chip on a small board, for the benches of its debug ports
-- Holds the clocks, the pads and the boot flash; the bench drives reset and the debug ports

library ieee;
use ieee.std_logic_1164.all;

library work;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;
use work.dbg_bfm_pkg.all;

entity dbg_board is
    generic (
        -- Boot image
        TEST_FILE : string(1 to 29)
    );
    port (
        -- System clock and reset
        mclk   : out std_logic := '0';
        resetn : in  std_logic;

        -- High once the chip has read its flash, which shows that it booted
        boot_seen : out std_logic := '0';

        -- Debug module port
        dmi_req : in  dmi_req_t := DMI_REQ_IDLE;
        dmi_rsp : out dmi_rsp_t;

        -- JTAG pins, with the TAP in reset by default
        jtag  : in  jtag_t := JTAG_IDLE;
        trstn : in  std_logic := '0';
        tdo   : out std_logic
    );
end entity;

architecture sim of dbg_board is

    -- Clock periods
    constant HFXT_PERIOD : time := (0.5 sec) / 24000000 * 2;
    constant LFXT_PERIOD : time := (0.5 sec) / 32768 * 2;

    -- Slow clock
    signal clk_lfxt : std_logic := '0';

    -- Reset pad and port 1
    signal resetn_pad : std_logic;
    signal resetn_in  : std_logic;
    signal resetn_out : std_logic;
    signal resetn_dir : std_logic;
    signal resetn_ren : std_logic;
    signal prt1       : std_logic_vector(7 downto 0);
    signal prt1_in    : std_logic_vector(7 downto 0);
    signal prt1_out   : std_logic_vector(7 downto 0);
    signal prt1_dir   : std_logic_vector(7 downto 0);
    signal prt1_ren   : std_logic_vector(7 downto 0);

    -- Boot flash
    signal spi_miso       : std_logic;
    signal flash_awake    : std_logic;
    signal boot_done_flag : std_logic := '0';
    signal cs_flash       : std_logic;

begin

    -- === Clocks and pads ===
    -- Both crystals
    clock_gen(mclk, HFXT_PERIOD);
    clock_gen(clk_lfxt, LFXT_PERIOD);

    resetn_pad <= resetn;

    -- Pads for the reset pin and GPIO port 1
    reset_pad: entity work.PDUW16SDGZ_G
        port map (
            I   => resetn_out,
            OEN => resetn_dir,
            REN => resetn_ren,
            PAD => resetn_pad,
            C   => resetn_in
        );

    pad_prt1_gen: for i in 7 downto 0 generate
        pad_p1: entity work.PDUW16SDGZ_G
            port map (
                I   => prt1_out(i),
                OEN => prt1_dir(i),
                REN => prt1_ren(i),
                PAD => prt1(i),
                C   => prt1_in(i)
            );
    end generate;

    -- Board wiring of the port 1 pins
    prt1(pnum_gpio0_hfxt) <= mclk;
    prt1(pnum_gpio0_lfxt) <= clk_lfxt;
    prt1(pnum_gpio0_miso) <= spi_miso when flash_awake = '1' else 'Z';
    -- Boot from flash
    prt1(7)               <= '1' when boot_done_flag = '0' else 'Z';

    -- === Boot flash ===
    -- The boot ends when the flash model goes back to sleep
    boot_done_proc : process(resetn, flash_awake)
    begin
        if resetn = '0' then
            boot_done_flag <= '0';
        elsif falling_edge(flash_awake) then
            boot_done_flag <= '1';
        end if;
    end process;

    -- The flash is selected only while booting
    cs_flash <= prt1(pnum_gpio0_cs_flash) when boot_done_flag = '0' else '1';

    -- Notes that the chip read its flash
    boot_seen_proc : process(mclk)
    begin
        if rising_edge(mclk) then
            if flash_awake = '1' then
                boot_seen <= '1';
            end if;
        end if;
    end process;

    -- Flash model
    flash : entity work.serial_flash
        generic map (
            ProgramAddress       => 16#0000#,
            RamSizeBytes         => 16#8100#,
            SwapBytesIn32BitWord => false
        )
        port map (
            CSb           => cs_flash,
            SPCLK         => prt1(pnum_gpio0_spi_clk),
            MOSI          => prt1(pnum_gpio0_mosi),
            MISO          => spi_miso,
            mem_reset     => not resetn,
            awake         => flash_awake,
            RAM_FILE_PATH => TEST_FILE
        );

    -- === Device under test ===
    -- The chip itself, not a component, so a missing debug port stops the build
    dut : entity work.MCU
        port map (
            resetn_in     => resetn_in,
            resetn_out    => resetn_out,
            resetn_dir    => resetn_dir,
            resetn_ren    => resetn_ren,
            prt1_in       => prt1_in,
            prt1_out      => prt1_out,
            prt1_dir      => prt1_dir,
            prt1_ren      => prt1_ren,
            prt2_in       => (others => '0'),
            prt2_out      => open,
            prt2_dir      => open,
            prt2_ren      => open,
            prt3_in       => (others => '0'),
            prt3_out      => open,
            prt3_dir      => open,
            prt3_ren      => open,
            prt4_in       => (others => '0'),
            prt4_out      => open,
            prt4_dir      => open,
            prt4_ren      => open,
            prt5_in       => (others => '0'),
            prt5_out      => open,
            prt5_dir      => open,
            prt5_ren      => open,
            prt6_in       => (others => '0'),
            prt6_out      => open,
            prt6_dir      => open,
            prt6_ren      => open,
            dmi_req_valid => dmi_req.valid,
            dmi_req_op    => dmi_req.op,
            dmi_req_addr  => dmi_req.addr,
            dmi_req_data  => dmi_req.data,
            dmi_req_ready => dmi_rsp.ready,
            dmi_rsp_valid => dmi_rsp.valid,
            dmi_rsp_data  => dmi_rsp.data,
            dmi_rsp_op    => dmi_rsp.op,
            tck           => jtag.tck,
            tms           => jtag.tms,
            tdi           => jtag.tdi,
            tdo           => tdo,
            trstn         => trstn
        );

end architecture;
