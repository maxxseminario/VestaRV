-- VestaRV: I2C master clock-stretch testbench
-- The I2C master reads from and writes to a slave model that can hold SCL low at any clock of any byte.
-- Checks the data, the acknowledge bits the slave sees, the clock count, and the START and STOP on the wire.
-- I2CMNR must report a NACK from the slave, and not the one with which the master ends a read.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.constants.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;

entity I2C_stretch_tb is
end entity I2C_stretch_tb;

architecture sim of I2C_stretch_tb is

    -- === Constants and types ===
    constant PERIOD : time                         := 100 ns;
    constant ADDR   : std_logic_vector(6 downto 0) := "1000010";

    -- Bytes that the slave sends, and bytes that the master writes
    type byte_arr is array (natural range <>) of std_logic_vector(7 downto 0);
    constant RD_DATA : byte_arr(1 to 4) := (x"A5", x"3C", x"81", x"7E");
    constant WR_DATA : byte_arr(1 to 4) := (x"C3", x"5A", x"18", x"E7");

    -- Values of hold_byte that select every byte or none
    constant EVERY : integer := -1;
    constant NEVER : integer := -2;

    -- What the master sends after the last byte of a read
    type ending_t is (END_STOP, END_RESTART);

    -- === Signal declarations ===
    -- Clock, reset and register bus
    signal smclk     : std_logic    := '0';
    signal resetn    : std_logic    := '0';
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal rdata_out : std_logic_vector(31 downto 0);

    -- Open-drain pins
    signal SDA_IN, SDA_DIR : std_logic;
    signal SCL_IN, SCL_DIR : std_logic;
    signal slv_sda_low     : std_logic := '0';
    signal slv_scl_low     : std_logic := '0';

    -- Where the slave holds SCL, and for how long after the master lets go
    signal hold_byte : integer := NEVER;
    signal hold_bit  : natural := 8;
    signal hold_time : time    := 0 ns;
    signal hold_req  : boolean := false;

    -- Byte that the slave does not acknowledge
    signal nack_byte : integer := NEVER;

    -- What the slave model saw since reset
    signal n_start, n_stop, n_clk, n_byte, n_hold : natural                   := 0;
    signal slv_rx                                 : byte_arr(0 to 15)         := (others => x"00");
    signal slv_ack                                : std_logic_vector(0 to 15) := (others => 'U');
    signal min_high                               : time                      := time'high;

    -- Check counter
    shared variable sb : scoreboard;

begin

    -- === Clock, bus and device under test ===
    smclk  <= not smclk after PERIOD / 2;
    SDA_IN <= '0' when SDA_DIR = '1' or slv_sda_low = '1' else '1';
    SCL_IN <= '0' when SCL_DIR = '1' or slv_scl_low = '1' else '1';

    dut : entity work.I2C
        generic map (
            PCLK_HZ    => 10000000,
            SCL_MAX_HZ => 164000
        )
        port map (
            smclk       => smclk,
            resetn      => resetn,
            irq_str     => open,
            irq_spr     => open,
            irq_msts    => open,
            irq_msps    => open,
            irq_marb    => open,
            irq_mtxe    => open,
            irq_mnr     => open,
            irq_mxc     => open,
            irq_sa      => open,
            irq_stxe    => open,
            irq_sovf    => open,
            irq_snr     => open,
            irq_sxc     => open,
            ClkMem      => smclk,
            EnMemPeriph => pbus.en_mem,
            WEn         => pbus.wen,
            MABPart     => pbus.addr_periph,
            wdata       => pbus.write_data,
            rdata_out   => rdata_out,
            SDA_IN      => SDA_IN,
            SDA_OUT     => open,
            SDA_DIR     => SDA_DIR,
            SDA_REN_in  => '0',
            SDA_REN     => open,
            SCL_IN      => SCL_IN,
            SCL_OUT     => open,
            SCL_DIR     => SCL_DIR,
            SCL_REN_in  => '0',
            SCL_REN     => open
        );

    -- === Slave model ===
    -- Answers any address, and follows only what is on the wire
    slave_proc : process(resetn, SCL_IN, SDA_IN)
        variable active, first, reading : boolean := false;
        variable bits, bytes            : natural := 0;
        variable shift                  : std_logic_vector(7 downto 0);
        variable ack                    : std_logic;
        variable t_rise                 : time := 0 ns;
    begin
        if resetn = '0' then
            active      := false;
            bytes       := 0;
            slv_sda_low <= '0';
            n_start     <= 0;
            n_stop      <= 0;
            n_clk       <= 0;
            n_byte      <= 0;
            slv_rx      <= (others => x"00");
            slv_ack     <= (others => 'U');
            min_high    <= time'high;

        -- START or repeated START
        elsif falling_edge(SDA_IN) and SCL_IN = '1' and not SCL_IN'event then
            n_start <= n_start + 1;
            active  := true;
            first   := true;
            reading := false;
            bits    := 0;

        -- STOP
        elsif rising_edge(SDA_IN) and SCL_IN = '1' and not SCL_IN'event then
            n_stop      <= n_stop + 1;
            active      := false;
            slv_sda_low <= '0';

        -- Sample a bit
        elsif rising_edge(SCL_IN) and active then
            n_clk  <= n_clk + 1;
            t_rise := now;
            if bits < 8 then
                shift := shift(6 downto 0) & SDA_IN;
            else
                ack := SDA_IN;
            end if;

        -- Drive the next bit
        elsif falling_edge(SCL_IN) and active then
            if first then
                first := false;
            else
                if now - t_rise < min_high then
                    min_high <= now - t_rise;
                end if;
                bits := bits + 1;
            end if;
            if bits = 9 then
                slv_rx(bytes)  <= shift;
                slv_ack(bytes) <= ack;
                if not reading then
                    reading := shift = ADDR & '1';
                elsif ack = '1' then
                    reading := false;
                end if;
                bits   := 0;
                bytes  := bytes + 1;
                n_byte <= bytes;
            end if;
            if bits = 8 then
                slv_sda_low <= '0' when reading or nack_byte = bytes else '1';
            elsif reading then
                slv_sda_low <= not RD_DATA(bytes)(7 - bits);
            else
                slv_sda_low <= '0';
            end if;
            if (hold_byte = EVERY or hold_byte = bytes) and hold_bit = bits then
                hold_req <= not hold_req;
            end if;
        end if;
    end process;

    -- Holds SCL low until some time after the master has let go of it
    hold_proc : process
    begin
        wait on hold_req;
        slv_scl_low <= '1';
        n_hold      <= n_hold + 1;
        wait until SCL_DIR = '0';
        wait for hold_time;
        slv_scl_low <= '0';
    end process;

    -- === Tests ===
    -- Ends a run that hangs
    watchdog_proc : process
    begin
        wait for 100 ms;
        report "I2C STRETCH TB: watchdog expired" severity failure;
    end process;

    stim_proc : process
        variable rdw  : std_logic_vector(31 downto 0);
        variable div  : natural;
        variable held : natural;

        -- Waits for a status flag and clears it
        procedure wait_flag(
            tag  : in string;
            flag : in natural) is
            variable r : std_logic_vector(31 downto 0) := (others => '0');
        begin
            for i in 1 to 3000 loop
                bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, r);
                exit when r(flag) = '1';
            end loop;
            if r(flag) /= '1' then
                sb.check_true(tag & ": I2CxSR bit " & integer'image(flag) & " is set in time", false);
            end if;
            r       := (others => '0');
            r(flag) := '1';
            bus_write(smclk, pbus, RegSlotI2CxSR, r);
        end procedure;

        -- Gives the master a command
        procedure command(bit_no : in natural) is
            variable w : std_logic_vector(31 downto 0) := (others => '0');
        begin
            w(bit_no) := '1';
            bus_write(smclk, pbus, RegSlotI2CxFCR, w);
        end procedure;

        -- Sends one byte
        procedure send(
            tag : in string;
            d   : in std_logic_vector(7 downto 0)) is
        begin
            bus_write(smclk, pbus, RegSlotI2CxMTX, x"000000" & d);
            wait_flag(tag, I2CMXC_LSB);
        end procedure;

        -- Checks whether the master saw a NACK, and clears the flag
        procedure check_nack(
            tag : in string;
            exp : in std_logic) is
        begin
            bus_read(smclk, pbus, rdata_out, RegSlotI2CxSR, rdw);
            sb.check_bit(tag & ": I2CMNR", rdw(I2CMNR_LSB), exp);
            rdw             := (others => '0');
            rdw(I2CMNR_LSB) := '1';
            bus_write(smclk, pbus, RegSlotI2CxSR, rdw);
        end procedure;

        -- Resets both sides and sends a START
        procedure open_bus(
            tag   : in string;
            hbyte : in integer;
            hbit  : in natural;
            htime : in time) is
            variable w : std_logic_vector(31 downto 0) := (others => '0');
        begin
            resetn    <= '0';
            hold_byte <= hbyte;
            hold_bit  <= hbit;
            hold_time <= htime;
            wait for 4 * PERIOD;
            resetn <= '1';
            wait for 4 * PERIOD;
            w(I2CMEN_LSB)                     := '1';
            w(I2CMDIV_MSB downto I2CMDIV_LSB) := std_logic_vector(to_unsigned(div, 4));
            bus_write(smclk, pbus, RegSlotI2CxCR, w);
            command(I2CMST_LSB);
            wait_flag(tag, I2CMSTS_LSB);
        end procedure;

        -- Sends a STOP and checks the whole transfer on the wire
        procedure close_bus(
            tag    : in string;
            starts : in natural;
            bytes  : in natural) is
        begin
            command(I2CMSP_LSB);
            wait_flag(tag, I2CMSPS_LSB);
            wait for hold_time + 40 * PERIOD;
            sb.check_true(tag & ": START count " & integer'image(n_start), n_start = starts);
            sb.check_true(tag & ": STOP count " & integer'image(n_stop), n_stop = 1);
            sb.check_true(tag & ": byte count " & integer'image(n_byte), n_byte = bytes);
            sb.check_true(tag & ": clock count " & integer'image(n_clk), n_clk = 9 * bytes + starts);
            sb.check_true(tag & ": shortest SCL high " & time'image(min_high), min_high >= PERIOD * 2 ** div);
            sb.check_true(tag & ": bus is free", SDA_IN = '1' and SCL_IN = '1');
        end procedure;

        -- Reads n bytes, with a hold at one clock of the chosen bytes
        procedure read_case(
            n      : in positive;
            ending : in ending_t;
            hbyte  : in integer;
            hbit   : in natural;
            htime  : in time) is
            constant TAG : string := "read " & integer'image(n) & " " & ending_t'image(ending)
                                     & " div " & integer'image(div) & " hold byte " & integer'image(hbyte)
                                     & " bit " & integer'image(hbit) & " " & time'image(htime);
        begin
            open_bus(TAG, hbyte, hbit, htime);
            send(TAG, ADDR & '1');
            for i in 1 to n loop
                command(I2CMRB_LSB);
                wait_flag(TAG, I2CMXC_LSB);
                bus_read(smclk, pbus, rdata_out, RegSlotI2CxMRX, rdw);
                sb.check_slv(TAG & ": byte " & integer'image(i), rdw(7 downto 0), RD_DATA(i));
            end loop;
            if ending = END_RESTART then
                command(I2CMST_LSB);
                wait_flag(TAG, I2CMSTS_LSB);
                send(TAG, ADDR & '0');
                send(TAG, WR_DATA(1));
                close_bus(TAG, 2, n + 3);
                sb.check_slv(TAG & ": byte written after the restart", slv_rx(n + 2), WR_DATA(1));
            else
                close_bus(TAG, 1, n + 1);
            end if;
            check_nack(TAG, '0');
            for i in 1 to n loop
                sb.check_bit(TAG & ": acknowledge " & integer'image(i), slv_ack(i), bool2sl(i = n));
            end loop;
        end procedure;

        -- Writes n bytes, with a hold at one clock of the chosen bytes
        procedure write_case(
            n     : in positive;
            hbyte : in integer;
            hbit  : in natural;
            htime : in time) is
            constant TAG : string := "write " & integer'image(n) & " div " & integer'image(div)
                                     & " hold byte " & integer'image(hbyte)
                                     & " bit " & integer'image(hbit) & " " & time'image(htime);
        begin
            open_bus(TAG, hbyte, hbit, htime);
            send(TAG, ADDR & '0');
            for i in 1 to n loop
                send(TAG, WR_DATA(i));
            end loop;
            close_bus(TAG, 1, n + 1);
            for i in 1 to n loop
                sb.check_slv(TAG & ": byte " & integer'image(i), slv_rx(i), WR_DATA(i));
            end loop;
        end procedure;

        -- The slave answers byte n of a write with a NACK
        procedure nack_case(n : in natural) is
            constant TAG : string := "slave NACK of byte " & integer'image(n) & " div " & integer'image(div);
        begin
            nack_byte <= n;
            open_bus(TAG, NEVER, 8, 0 ns);
            send(TAG, ADDR & '0');
            check_nack(TAG, bool2sl(n = 0));
            for i in 1 to n loop
                send(TAG, WR_DATA(i));
                check_nack(TAG, bool2sl(i = n));
            end loop;
            close_bus(TAG, 1, n + 1);
            check_nack(TAG, '0');
            nack_byte <= NEVER;
        end procedure;
    begin
        for d in 0 to 1 loop
            div  := 1 + 2 * d;
            held := n_hold;

            -- No hold
            read_case(1, END_STOP, NEVER, 8, 0 ns);
            read_case(4, END_STOP, NEVER, 8, 0 ns);
            read_case(2, END_RESTART, NEVER, 8, 0 ns);
            write_case(3, NEVER, 8, 0 ns);
            sb.check_true("no hold was made", n_hold = held);

            -- A NACK from the slave
            nack_case(0);
            nack_case(2);

            -- Hold in the address acknowledge, in the data bits and in the write acknowledge
            read_case(2, END_STOP, 0, 8, 7130 ns);
            for b in 0 to 7 loop
                read_case(2, END_STOP, 1, b, 7130 ns);
            end loop;
            write_case(2, EVERY, 3, 7130 ns);
            write_case(2, EVERY, 8, 7130 ns);

            -- Hold in the acknowledge that the master sends
            for i in 1 to 4 loop
                read_case(1, END_STOP, 1, 8, i * 1730 ns);
                read_case(1, END_RESTART, 1, 8, i * 1730 ns);
                read_case(4, END_STOP, i, 8, 7130 ns);
                read_case(4, END_STOP, EVERY, 8, i * 1730 ns);
                read_case(3, END_RESTART, EVERY, 8, i * 1730 ns);
            end loop;
            sb.check_true("holds were made", n_hold > held);
        end loop;

        sb.report_summary("I2C STRETCH TB");
        stop;
        wait;
    end process;

end architecture sim;
