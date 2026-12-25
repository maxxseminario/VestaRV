-- VestaRV: UART receive edge testbench
-- Moves the frames through a whole clock period in fine steps, at the highest baud rate and with a slow sender
-- The netlist of the UART gives each flop its own input delay, so flops that share the pin can disagree

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity UART_rx_skew_tb is
    generic (
        BAUD_DIV : natural := 0;
        BIT_PS   : integer := 5000;
        STEP_PS  : natural := 100
    );
end entity UART_rx_skew_tb;

architecture sim of UART_rx_skew_tb is

    -- === Constants ===
    -- Clock, bit time of the sender and phase step
    constant PERIOD     : time := 40 ns;
    constant BIT_PERIOD : time := 16 * (BAUD_DIV + 1) * PERIOD + BIT_PS * 1 ps;
    constant STEP       : time := STEP_PS * 1 ps;

    -- Bytes of one burst, sent without a gap
    type byte_arr is array (natural range <>) of std_logic_vector(7 downto 0);
    constant DATA : byte_arr(0 to 2) := (x"A5", x"00", x"FF");

    -- === Signal declarations ===
    -- Clock, reset, register bus and receive pin
    signal clk       : std_logic    := '0';
    signal resetn    : std_logic    := '0';
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);
    signal RX_IN     : std_logic    := '1';

    -- Last bytes read, all bytes read, and bytes with a framing or overflow flag
    signal got   : byte_arr(DATA'range) := (others => x"00");
    signal n_got : natural              := 0;
    signal n_err : natural              := 0;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clock, time limit and device under test ===
    clock_gen(clk, PERIOD);
    time_limit("UART_RX_SKEW_TB", 200 ms);

    -- UART peripheral
    dut : entity work.UART
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_rc      => open,
            irq_te      => open,
            irq_tc      => open,
            clk_mem     => clk,
            en_mem      => pbus.en_mem,
            wen         => pbus.wen,
            addr_periph => pbus.addr_periph,
            write_data  => pbus.write_data,
            read_data   => read_data,
            TX_OUT      => open,
            TX_DIR      => open,
            TX_REN      => open,
            RX_IN       => RX_IN,
            RX_OUT      => open,
            RX_DIR      => open,
            RX_REN      => open,
            evt_rx      => open
        );

    -- === Test sequence ===
    -- Reads every byte that arrives
    read_proc : process
        variable sr : std_logic_vector(31 downto 0);
        variable rx : std_logic_vector(31 downto 0);
    begin
        wait until resetn = '1';
        bus_write(clk, pbus, RegSlotUARTxBR, std_logic_vector(to_unsigned(BAUD_DIV, 32)));
        bus_write(clk, pbus, RegSlotUARTxCR, x"00000020");
        loop
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, sr);
            if sr(RCIF_LSB) = '1' then
                bus_read(clk, pbus, read_data, RegSlotUARTxRX, rx);
                got   <= got(1 to got'high) & rx(7 downto 0);
                n_got <= n_got + 1;
                if sr(FEF_LSB) = '1' or sr(OVF_LSB) = '1' then
                    n_err <= n_err + 1;
                end if;
            end if;
        end loop;
    end process;

    -- Sends one burst at each phase of the clock and compares it with the bytes read
    stim_proc : process
        variable n_bad  : natural := 0;
        variable n_miss : integer := 0;
        variable n_flag : natural := 0;
    begin
        wait for 4 * PERIOD;
        resetn <= '1';
        wait for 20 * PERIOD;

        -- One burst at each phase
        for p in 0 to PERIOD / STEP - 1 loop
            wait for p * STEP;
            for i in DATA'range loop
                RX_IN <= '0';
                wait for BIT_PERIOD;
                for b in 0 to 7 loop
                    RX_IN <= DATA(i)(b);
                    wait for BIT_PERIOD;
                end loop;
                RX_IN <= '1';
                wait for BIT_PERIOD;
            end loop;
            wait for 12 * BIT_PERIOD - p * STEP;
            if got /= DATA or n_got /= DATA'length * (p + 1) - n_miss or n_err /= n_flag then
                n_bad  := n_bad + 1;
                n_miss := DATA'length * (p + 1) - n_got;
                n_flag := n_err;
                report "FAIL: burst at phase " & time'image(p * STEP) severity note;
            end if;
        end loop;
        sb.check_true("bursts with an error: " & integer'image(n_bad), n_bad = 0);

        -- Verdict
        sb.finish("UART_RX_SKEW_TB");
        wait;
    end process;

end architecture sim;
