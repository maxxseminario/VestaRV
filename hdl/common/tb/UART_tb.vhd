-- VestaRV: UART testbench
-- Drives the registers and the RX pin, and checks TX, flags, interrupts and the event tap
-- The bus clock must never stop, because the flags cross into it

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;
use work.uart_bfm_pkg.all;

entity UART_tb is
end entity UART_tb;

architecture sim of UART_tb is

    -- === Constants ===
    -- Clock and bit timing
    constant CLK_PERIOD : time    := 50 ns;
    constant BAUD_DIV   : integer := 1;
    constant BIT_PERIOD : time    := 16 * (BAUD_DIV + 1) * CLK_PERIOD;

    -- Control settings: enable, parity on, odd parity, then RX, TE and TC interrupts
    constant CR_EN_NOPAR  : std_logic_vector(5 downto 0) := "100000";
    constant CR_EN_RXIE   : std_logic_vector(5 downto 0) := "100100";
    constant CR_EN_TXIE   : std_logic_vector(5 downto 0) := "100011";
    constant CR_EN_EVEN   : std_logic_vector(5 downto 0) := "110000";
    constant CR_EN_ODD    : std_logic_vector(5 downto 0) := "111000";

    -- === Signal declarations ===
    -- Clocks and reset
    signal clk         : std_logic := '0';
    signal clk_mem     : std_logic := '0';
    signal resetn      : std_logic := '0';

    -- Interrupts
    signal irq_rc      : std_logic;
    signal irq_te      : std_logic;
    signal irq_tc      : std_logic;

    -- Register bus
    signal pbus        : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data   : std_logic_vector(31 downto 0);

    -- Pad interface
    signal TX_OUT      : std_logic;
    signal TX_DIR      : std_logic;
    signal TX_REN      : std_logic;
    signal RX_IN       : std_logic := '1';
    signal RX_OUT      : std_logic;
    signal RX_DIR      : std_logic;
    signal RX_REN      : std_logic;

    -- Event for each received byte
    signal evt_rx : std_logic;

    -- Event monitor: pulse starts, high samples, and whether irq_rc was ever high
    signal evt_rx_starts    : natural := 0;
    signal evt_rx_highs     : natural := 0;
    signal evt_rx_prev      : std_logic := '0';
    signal evt_mon_clear    : std_logic := '0';
    signal irq_rc_seen_high : boolean := false;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clocks, time limit and monitor ===
    clock_gen(clk, CLK_PERIOD);
    time_limit("UART_TB", 10 ms);
    clk_mem <= clk;

    -- Counts event pulses in the current window
    evt_mon_proc : process(clk_mem)
        variable r_lvl : std_logic;
    begin
        if rising_edge(clk_mem) then
            r_lvl := to_X01(evt_rx);
            if evt_mon_clear = '1' then
                -- Start a new window
                evt_rx_starts    <= 0;
                evt_rx_highs     <= 0;
                evt_rx_prev      <= r_lvl;
                irq_rc_seen_high <= false;
            else
                -- Count high samples and pulse starts
                if r_lvl = '1' then
                    evt_rx_highs <= evt_rx_highs + 1;
                    if evt_rx_prev /= '1' then
                        evt_rx_starts <= evt_rx_starts + 1;
                    end if;
                end if;
                evt_rx_prev <= r_lvl;
                if to_X01(irq_rc) = '1' then
                    irq_rc_seen_high <= true;
                end if;
            end if;
        end if;
    end process;

    -- === Device under test ===
    -- UART
    dut : entity work.UART
        port map (
            clk         => clk,
            resetn      => resetn,
            irq_rc      => irq_rc,
            irq_te      => irq_te,
            irq_tc      => irq_tc,
            clk_mem     => clk_mem,
            en_mem      => pbus.en_mem,
            wen         => pbus.wen,
            addr_periph => pbus.addr_periph,
            write_data  => pbus.write_data,
            read_data   => read_data,
            TX_OUT      => TX_OUT,
            TX_DIR      => TX_DIR,
            TX_REN      => TX_REN,
            RX_IN       => RX_IN,
            RX_OUT      => RX_OUT,
            RX_DIR      => RX_DIR,
            RX_REN      => RX_REN,
            evt_rx      => evt_rx
        );

    -- === Test sequence ===
    -- Main test
    stim_proc : process

        variable rdw      : std_logic_vector(31 downto 0);
        variable cap_data : std_logic_vector(7 downto 0);
        variable cap_par  : std_logic;
        variable cap_stop : std_logic;

        -- Register write of a short value
        procedure bus_write_small(
            slot : in natural;
            val  : in std_logic_vector) is
            variable w : std_logic_vector(31 downto 0) := (others => '0');
        begin
            w(val'length - 1 downto 0) := val;
            bus_write(clk, pbus, slot, w);
        end procedure;

        -- Sends one byte and captures it at the TX pin
        procedure transmit(
            d         : in std_logic_vector(7 downto 0);
            parity_en : in boolean := false) is
        begin
            bus_write_small(RegSlotUARTxTX, d);
            uart_capture_tx(BIT_PERIOD, TX_OUT, parity_en, cap_data, cap_par, cap_stop);
        end procedure;

        -- Turns the UART off and on again
        procedure restart(cr : in std_logic_vector(5 downto 0)) is
        begin
            bus_write_small(RegSlotUARTxCR, "000000");
            wait for 2 * CLK_PERIOD;
            bus_write_small(RegSlotUARTxCR, cr);
        end procedure;

        -- Reads RX to clear its flags; the next access, not to RX, ends the clear pulse
        procedure drain_rx is
        begin
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            bus_read(clk, pbus, read_data, RegSlotUARTxCR, rdw);
        end procedure;

        -- Group 1: reset and idle state
        procedure test_reset_values is
        begin
            report "=== GROUP 1: reset & idle state ===" severity note;
            sb.check_bit("TX pad idle high",              TX_OUT, '1');
            sb.check_bit("TX_DIR drives output",          TX_DIR, '1');
            sb.check_bit("TX_REN pull disabled",          TX_REN, '0');
            sb.check_bit("RX_DIR is input",               RX_DIR, '0');
            sb.check_bit("RX_REN pull disabled",          RX_REN, '0');
            sb.check_bit("RX_OUT unused low",             RX_OUT, '0');
            sb.check_bit("irq_rc deasserted at reset",    irq_rc, '0');
            sb.check_bit("irq_te deasserted at reset",    irq_te, '0');
            sb.check_bit("irq_tc deasserted at reset",    irq_tc, '0');

            bus_read(clk, pbus, read_data, RegSlotUARTxCR, rdw);
            sb.check_slv("CR resets to 0", rdw(5 downto 0), "000000");
            bus_read(clk, pbus, read_data, RegSlotUARTxBR, rdw);
            sb.check_slv("BR resets to 0", rdw(11 downto 0), x"000");
            bus_read(clk, pbus, read_data, RegSlotUARTxTX, rdw);
            sb.check_slv("TX reg resets to 0", rdw(7 downto 0), x"00");
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX reg resets to 0", rdw(7 downto 0), x"00");
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_slv("SR resets to 0", rdw(7 downto 0), x"00");
        end procedure;

        -- Group 2: registers
        procedure test_registers is
        begin
            report "=== GROUP 2: register read / write ===" severity note;
            bus_write_small(RegSlotUARTxBR, std_logic_vector(to_unsigned(BAUD_DIV, 12)));
            bus_read(clk, pbus, read_data, RegSlotUARTxBR, rdw);
            sb.check_slv(
                "BR readback",
                rdw(11 downto 0),
                std_logic_vector(to_unsigned(BAUD_DIV, 12)));

            bus_write_small(RegSlotUARTxBR, x"ABC");
            bus_read(clk, pbus, read_data, RegSlotUARTxBR, rdw);
            sb.check_slv("BR readback (12-bit pattern)", rdw(11 downto 0), x"ABC");

            bus_write_small(RegSlotUARTxCR, CR_EN_RXIE);
            bus_read(clk, pbus, read_data, RegSlotUARTxCR, rdw);
            sb.check_slv("CR readback honours 6-bit field", rdw(5 downto 0), CR_EN_RXIE);
            sb.check_slv("CR upper bits read as 0", rdw(31 downto 6), (31 downto 6 => '0'));

            -- Byte lanes and unused bits
            bus_write_small(RegSlotUARTxBR, x"000");
            bus_write_lanes(clk, pbus, RegSlotUARTxBR, "1110", x"000000FF");
            bus_read(clk, pbus, read_data, RegSlotUARTxBR, rdw);
            sb.check_slv("BR lane 0 alone moves bits 7:0", rdw(11 downto 0), x"0FF");
            bus_write_lanes(clk, pbus, RegSlotUARTxBR, "1101", x"00000A00");
            bus_read(clk, pbus, read_data, RegSlotUARTxBR, rdw);
            sb.check_slv("BR lane 1 alone moves bits 11:8", rdw(11 downto 0), x"AFF");
            bus_write_lanes(clk, pbus, RegSlotUARTxBR, "1011", x"FFFF0000");
            bus_read(clk, pbus, read_data, RegSlotUARTxBR, rdw);
            sb.check_slv("BR ignores lane 2, which holds no BR bit", rdw(11 downto 0), x"AFF");

            bus_write_small(RegSlotUARTxCR, "000000");
            bus_write(clk, pbus, RegSlotUARTxCR, x"FFFFFFC0");
            bus_read(clk, pbus, read_data, RegSlotUARTxCR, rdw);
            sb.check_slv("CR drops a write to bits 31:6", rdw, x"00000000");

            bus_write(clk, pbus, RegSlotUARTxRX, x"FFFFFFFF");
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX is read-only: a write stores nothing", rdw, x"00000000");

            -- Set the bit rate and turn the UART off
            bus_write_small(RegSlotUARTxBR, std_logic_vector(to_unsigned(BAUD_DIV, 12)));
            bus_write_small(RegSlotUARTxCR, "000000");
            wait for 2 * CLK_PERIOD;
        end procedure;

        -- Group 3: transmit without parity
        procedure test_transmit is
        begin
            report "=== GROUP 3: TX 8N1 ===" severity note;
            bus_write_small(RegSlotUARTxCR, CR_EN_NOPAR);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("TX not busy before write", rdw(6), '0');

            transmit(x"55");
            sb.check_slv("TX byte 0x55 on the wire", cap_data, x"55");
            sb.check_bit("TX stop bit high (0x55)",  cap_stop, '1');

            -- Flags after a byte
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("TX empty flag after send",    rdw(1), '1');
            sb.check_bit("TX complete flag after send", rdw(0), '1');
            sb.check_bit("TX busy cleared after send",  rdw(6), '0');

            transmit(x"A3");
            sb.check_slv("TX byte 0xA3 on the wire", cap_data, x"A3");
            sb.check_bit("TX stop bit high (0xA3)",  cap_stop, '1');

            -- Only the low byte of a TX write is stored and sent
            bus_write(clk, pbus, RegSlotUARTxTX, x"FFFFFF5A");
            uart_capture_tx(BIT_PERIOD, TX_OUT, false, cap_data, cap_par, cap_stop);
            sb.check_slv("TX byte 0x5A on the wire from a 0xFFFFFF5A write", cap_data, x"5A");
            bus_read(clk, pbus, read_data, RegSlotUARTxTX, rdw);
            sb.check_slv("TX stores 8 bits and drops the rest", rdw, x"0000005A");
        end procedure;

        -- Group 4: TX interrupts and how their flags clear
        procedure test_transmit_interrupts is
        begin
            report "=== GROUP 4: TX interrupts ===" severity note;
            bus_write_small(RegSlotUARTxCR, CR_EN_TXIE);
            transmit(x"0F");
            sb.check_slv("TX byte 0x0F (irq cfg)", cap_data, x"0F");
            sb.check_bit("irq_te asserted (UTEIF & TEIE)", irq_te, '1');
            sb.check_bit("irq_tc asserted (UTCIF & TCIE)", irq_tc, '1');

            -- Clear both flags
            bus_write_small(RegSlotUARTxSR, "011");
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("TX complete flag cleared", rdw(0), '0');
            sb.check_bit("TX empty flag cleared",    rdw(1), '0');
            sb.check_bit("irq_tc deasserted after clear", irq_tc, '0');
            sb.check_bit("irq_te deasserted after clear", irq_te, '0');
        end procedure;

        -- Group 5: receive without parity
        procedure test_receive is
        begin
            report "=== GROUP 5: RX 8N1 ===" severity note;
            bus_write_small(RegSlotUARTxCR, CR_EN_NOPAR);
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"3C");

            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("RX complete flag set",   rdw(2), '1');
            sb.check_bit("no parity error (8N1)",  rdw(4), '0');
            sb.check_bit("no framing error (8N1)", rdw(5), '0');

            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX byte 0x3C received", rdw(7 downto 0), x"3C");

            -- Reading RX clears its flags
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("RCIF cleared by RX read", rdw(2), '0');

            -- A second byte
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"96");
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX byte 0x96 received", rdw(7 downto 0), x"96");
        end procedure;

        -- Group 6: RX interrupt
        procedure test_receive_interrupt is
        begin
            report "=== GROUP 6: RX interrupt ===" severity note;
            bus_write_small(RegSlotUARTxCR, CR_EN_RXIE);
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"5A");
            sb.check_bit("irq_rc asserted (RCIF & CIE)", irq_rc, '1');
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX byte 0x5A received", rdw(7 downto 0), x"5A");
            -- The flag clears one clock after the RX read
            wait for 2 * CLK_PERIOD;
            sb.check_bit("irq_rc deasserted after RX read", irq_rc, '0');
        end procedure;

        -- Group 7: framing error from a low stop bit
        procedure test_framing_error is
        begin
            report "=== GROUP 7: framing error ===" severity note;
            bus_write_small(RegSlotUARTxCR, CR_EN_NOPAR);
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"7E", good_stop => false);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("framing error flag set", rdw(5), '1');
            -- Reading RX clears the flag
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("framing error cleared by RX read", rdw(5), '0');
        end procedure;

        -- Group 8: parity
        procedure test_parity is
        begin
            report "=== GROUP 8: parity ===" severity note;

            -- Send with even parity, for a parity bit of 0 and then of 1
            bus_write_small(RegSlotUARTxCR, CR_EN_EVEN);
            transmit(x"C5", parity_en => true);
            sb.check_slv("TX(even) data 0xC5", cap_data, x"C5");
            sb.check_bit("TX(even) parity bit for 0xC5", cap_par, '0');
            sb.check_bit("TX(even) stop bit",  cap_stop, '1');

            transmit(x"07", parity_en => true);
            sb.check_slv("TX(even) data 0x07", cap_data, x"07");
            sb.check_bit("TX(even) parity bit for 0x07", cap_par, '1');

            -- Receive with correct even parity
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"07", parity_en => true);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("RX(even) good parity -> PEF=0", rdw(4), '0');
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX(even) data 0x07", rdw(7 downto 0), x"07");

            -- Receive with wrong even parity, after a restart of the UART
            restart(CR_EN_EVEN);
            wait for 2 * CLK_PERIOD;
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"07", parity_en => true, corrupt_parity => true);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("RX(even) bad parity -> PEF=1", rdw(4), '1');
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("PEF cleared by RX read", rdw(4), '0');

            -- Receive with correct odd parity
            bus_write_small(RegSlotUARTxCR, CR_EN_ODD);
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"3C", parity_en => true, psel => '1');
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("RX(odd) good parity -> PEF=0", rdw(4), '0');
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX(odd) data 0x3C", rdw(7 downto 0), x"3C");
        end procedure;

        -- Group 9: overflow
        procedure test_overflow is
        begin
            report "=== GROUP 9: RX overflow ===" severity note;

            -- Two unread bytes set the overflow flag
            restart(CR_EN_NOPAR);
            drain_rx;
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"11");
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"22");
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("overflow flag set on unread 2nd byte", rdw(3), '1');
            sb.check_bit("RCIF still set during overflow",       rdw(2), '1');
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("overflow cleared by RX read", rdw(3), '0');

            -- One byte after a transmission does not set it
            bus_write_small(RegSlotUARTxCR, CR_EN_NOPAR);
            transmit(x"5A");
            bus_read(clk, pbus, read_data, RegSlotUARTxCR, rdw);
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"33");
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("no false overflow after TX + single RX", rdw(3), '0');
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("RX data 0x33 readable", rdw(7 downto 0), x"33");
        end procedure;

        -- Group 10: idle outputs when disabled
        procedure test_disable is
        begin
            report "=== GROUP 10: disable behaviour ===" severity note;
            bus_write_small(RegSlotUARTxCR, "000000");
            wait for 4 * CLK_PERIOD;
            sb.check_bit("TX idle high when disabled", TX_OUT, '1');
            sb.check_bit("irq_rc low when disabled",   irq_rc, '0');
            sb.check_bit("irq_te low when disabled",   irq_te, '0');
            sb.check_bit("irq_tc low when disabled",   irq_tc, '0');
        end procedure;

        -- Group EV: one event for each received byte, with or without the interrupt
        procedure test_events is
            type byte_arr is array (natural range <>) of std_logic_vector(7 downto 0);
            constant FRAMES : byte_arr(1 to 3) := (x"11", x"22", x"33");
        begin
            report "=== GROUP EV: EVFAB tap (evt_rx) ===" severity note;

            -- Three bytes, each read in time
            restart(CR_EN_NOPAR);
            drain_rx;
            pulse_high(clk_mem, evt_mon_clear);

            for i in FRAMES'range loop
                uart_drive_rx(BIT_PERIOD, clk, RX_IN, FRAMES(i));
                bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
                sb.check_bit(
                    "EV-a" & integer'image(i) & ": RCIF set after frame " & integer'image(i)
                        & " (unchanged by the tap)",
                    rdw(2),
                    '1');
                bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
                sb.check_slv(
                    "EV-a" & integer'image(i) & ": RX byte 0x" & hex(FRAMES(i)) & " received",
                    rdw(7 downto 0),
                    FRAMES(i));
                if i < FRAMES'high then
                    bus_read(clk, pbus, read_data, RegSlotUARTxCR, rdw);
                end if;
            end loop;

            sb.check_true("EV-a4: evt_rx pulses exactly 3 times for 3 received frames",
                          evt_rx_starts = 3);
            sb.check_true("EV-a5: every evt_rx pulse is exactly one clk_mem wide (highs = starts)",
                          evt_rx_highs = evt_rx_starts);

            -- With the RX interrupt off: the event still comes, the interrupt never does
            restart(CR_EN_NOPAR);
            drain_rx;
            pulse_high(clk_mem, evt_mon_clear);
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"44");
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit(
                "EV-b1: RCIF still sets with CIE=0 (RCIF is IRQ-enable-independent)",
                rdw(2),
                '1');
            sb.check_true("EV-b2: evt_rx pulses exactly once despite CIE=0 (pre-mask tap)",
                          evt_rx_starts = 1 and evt_rx_highs = 1);
            sb.check_true("EV-b3: irq_rc never asserted while CIE=0 (masked, unlike evt_rx)",
                          not irq_rc_seen_high);
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            sb.check_slv("EV-b4: RX byte 0x44 received", rdw(7 downto 0), x"44");
            bus_read(clk, pbus, read_data, RegSlotUARTxCR, rdw);

            -- Overflow: the second byte also gives an event
            restart(CR_EN_NOPAR);
            drain_rx;
            pulse_high(clk_mem, evt_mon_clear);
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"55");
            uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"66");
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit(
                "EV-c1: overflow flag set on unread 2nd byte (unchanged by the tap)",
                rdw(3),
                '1');
            sb.check_bit(
                "EV-c2: RCIF still set during overflow (unchanged by the tap)",
                rdw(2),
                '1');
            sb.check_true(
                "EV-c3: evt_rx pulses TWICE (fires again on the overrun set, even though RCIF was already 1)",
                evt_rx_starts = 2);
            sb.check_true("EV-c4: both evt_rx pulses are exactly one clk_mem wide",
                          evt_rx_highs = 2);
            bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
            bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
            sb.check_bit("EV-c5: overflow cleared by RX read (unchanged by the tap)", rdw(3), '0');

            -- No event without a received byte
            pulse_high(clk_mem, evt_mon_clear);
            wait for 40 * CLK_PERIOD;
            sb.check_true("EV-d1: evt_rx never pulses during a quiet window (no RX traffic)",
                          evt_rx_starts = 0 and evt_rx_highs = 0);
        end procedure;

        -- Group 11: RX reads around the arrival of the next byte never lose a byte
        procedure test_read_against_arrival is
        begin
            report "=== GROUP 11: an RX read around the arrival of the next byte ===" severity note;
            for d in 0 to 40 loop
                uart_drive_rx(BIT_PERIOD, clk, RX_IN, x"A5");
                wait until clk = '0';
                RX_IN <= '0';
                for b in 0 to 7 loop
                    wait for BIT_PERIOD;
                    RX_IN <= '1' when b >= 2 and b <= 5 else '0';
                end loop;
                wait for BIT_PERIOD;
                RX_IN <= '1';
                wait for d * CLK_PERIOD;
                bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
                wait for (60 - d) * CLK_PERIOD;
                cap_data := rdw(7 downto 0);
                bus_read(clk, pbus, read_data, RegSlotUARTxSR, rdw);
                if cap_data = x"A5" then
                    sb.check_slv("GROUP11 step " & integer'image(d) & ": RCIF without OVF", rdw(3 downto 2), "01");
                    bus_read(clk, pbus, read_data, RegSlotUARTxRX, rdw);
                    sb.check_slv("GROUP11: the second byte", rdw(7 downto 0), x"3C");
                    wait for 4 * CLK_PERIOD;
                else
                    sb.check_slv("GROUP11 step " & integer'image(d) & ": the second byte", cap_data, x"3C");
                    sb.check_slv("GROUP11: neither RCIF nor OVF", rdw(3 downto 2), "00");
                end if;
            end loop;
        end procedure;

    begin
        -- Reset
        RX_IN <= '1';
        pbus  <= PERIPH_BUS_IDLE;
        reset_pulse(resetn, CLK_PERIOD, 4, 4);

        -- Tests; most need the settings that the one before leaves
        test_reset_values;
        test_registers;
        test_transmit;
        test_transmit_interrupts;
        test_receive;
        test_receive_interrupt;
        test_framing_error;
        test_parity;
        test_overflow;
        test_disable;
        test_events;
        test_read_against_arrival;

        -- Final verdict
        wait for 1 us;
        sb.finish("UART_TB");
        wait;
    end process;

end architecture sim;