-- VestaRV: UART bus-functional model
-- Receives a frame from the TX pin and sends a frame to the RX pin of the UART peripheral
-- bit_period is the length of one UART bit

library ieee;
use ieee.std_logic_1164.all;

package uart_bfm_pkg is

    -- === Frame procedures ===
    -- Receives one frame, with or without a parity bit
    procedure uart_capture_tx(
        constant bit_period : in  time;
        signal tx           : in  std_logic;
        parity_en           : in  boolean;
        data_o              : out std_logic_vector(7 downto 0);
        parity_o            : out std_logic;
        stop_o              : out std_logic);

    -- Sends one frame from a falling edge of clk; psel is 1 for odd parity, the last two plant errors
    procedure uart_drive_rx(
        constant bit_period : in  time;
        signal clk          : in  std_logic;
        signal rx           : out std_logic;
        data                : in  std_logic_vector(7 downto 0);
        parity_en           : in  boolean   := false;
        psel                : in  std_logic := '0';
        corrupt_parity      : in  boolean   := false;
        good_stop           : in  boolean   := true);

end package uart_bfm_pkg;

package body uart_bfm_pkg is

    -- === Frame procedures ===
    -- Samples each data bit in the middle of its bit time
    procedure uart_capture_tx(
        constant bit_period : in  time;
        signal tx           : in  std_logic;
        parity_en           : in  boolean;
        data_o              : out std_logic_vector(7 downto 0);
        parity_o            : out std_logic;
        stop_o              : out std_logic) is
        variable d : std_logic_vector(7 downto 0);
    begin
        -- Wait for the start bit, then for the middle of the first data bit
        wait until tx = '0';
        wait for bit_period + bit_period / 2;
        for i in 0 to 7 loop
            d(i) := tx;
            wait for bit_period;
        end loop;

        -- Parity and stop bit
        if parity_en then
            parity_o := tx;
            wait for bit_period;
        else
            parity_o := '0';
        end if;
        stop_o := tx;
        data_o := d;

        -- Let the flags of the peripheral settle before the caller reads them
        wait for 2 * bit_period;
    end procedure;

    -- Sends one frame, with an optional parity or stop error
    procedure uart_drive_rx(
        constant bit_period : in  time;
        signal clk          : in  std_logic;
        signal rx           : out std_logic;
        data                : in  std_logic_vector(7 downto 0);
        parity_en           : in  boolean   := false;
        psel                : in  std_logic := '0';
        corrupt_parity      : in  boolean   := false;
        good_stop           : in  boolean   := true) is
        variable p : std_logic;
    begin
        -- Parity bit, from the parity select and all data bits
        p := psel;
        for i in 0 to 7 loop
            p := p xor data(i);
        end loop;
        if corrupt_parity then
            p := not p;
        end if;

        -- Start bit
        wait until clk = '0';
        rx <= '0';
        wait for bit_period;

        -- Data bits, lowest first
        for i in 0 to 7 loop
            rx <= data(i);
            wait for bit_period;
        end loop;

        -- Parity bit
        if parity_en then
            rx <= p;
            wait for bit_period;
        end if;

        -- Stop bit, low for a framing error
        if good_stop then
            rx <= '1';
        else
            rx <= '0';
        end if;
        wait for bit_period;

        -- Back to idle, with time for the receive flag to settle
        rx <= '1';
        wait for 2 * bit_period;
    end procedure;

end package body uart_bfm_pkg;
